// How fast Apple Photos hands out the 64-pixel thumbnails an import
// fingerprints: one request at a time (as imports did) against several at
// once (as they do now). Reads thumbnails only; prints timings only. Nothing
// is written, and no photo, name or identifier is printed.
//
//   swift scripts/photos_thumbnail_timing.swift [photos per round, default 400] [requests at once, default 8]
//
// Terminal asks once for access to Photos. Four rounds over four different
// sets of photos (one at a time, at once, one at a time, at once), so a
// thumbnail Photos made in one round never speeds up another.
import AppKit
import Foundation
import Photos

let perRound: Int = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 400
let atOnce: Int = Int(CommandLine.arguments.dropFirst(2).first ?? "") ?? 8

/// Photos answers some requests on the main thread, so the main thread
/// keeps its run loop turning while waiting rather than blocking.
func waitOnMainRunLoop(until isDone: () -> Bool) {
    while !isDone() { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return set }
    func raise() { lock.lock(); set = true; lock.unlock() }
}

let authorized = Flag()
var status: PHAuthorizationStatus = .notDetermined
PHPhotoLibrary.requestAuthorization(for: .readWrite) { granted in
    status = granted
    authorized.raise()
}
waitOnMainRunLoop { authorized.isSet }
guard status == .authorized || status == .limited else {
    print("No access to Photos (status \(status.rawValue)).")
    exit(1)
}

let options = PHFetchOptions()
options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
options.fetchLimit = perRound * 4
let result: PHFetchResult<PHAsset> = PHAsset.fetchAssets(with: options)
var assets: [PHAsset] = []
result.enumerateObjects { asset, _, _ in assets.append(asset) }
guard assets.count >= 4 else {
    print("Too few photos (\(assets.count)).")
    exit(1)
}
let roundSize: Int = assets.count / 4

let manager = PHImageManager.default()

/// As the import asks: the final image, never from iCloud, fast resize.
func thumbnail(_ asset: PHAsset) async -> Bool {
    await withCheckedContinuation { continuation in
        let request = PHImageRequestOptions()
        request.deliveryMode = .highQualityFormat
        request.resizeMode = .fast
        request.isNetworkAccessAllowed = false
        request.isSynchronous = false
        let lock = NSLock()
        var resumed = false
        manager.requestImage(for: asset, targetSize: CGSize(width: 64, height: 64), contentMode: .aspectFit, options: request) { image, info in
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
            let isCancelled = (info?[PHImageCancelledKey] as? Bool) == true
            let failed = info?[PHImageErrorKey] != nil
            let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) == true
            guard !isDegraded || isCancelled || failed || isInCloud else { return }
            lock.lock()
            defer { lock.unlock() }
            guard !resumed else { return }
            resumed = true
            continuation.resume(returning: image != nil)
        }
    }
}

func oneAtATime(_ batch: ArraySlice<PHAsset>) async -> Int {
    var got = 0
    for asset in batch where await thumbnail(asset) { got += 1 }
    return got
}

func severalAtOnce(_ batch: ArraySlice<PHAsset>) async -> Int {
    let list: [PHAsset] = Array(batch)
    return await withTaskGroup(of: Bool.self) { group in
        var next = 0
        var done = 0
        var got = 0
        while done < list.count {
            while next < list.count, next - done < atOnce {
                let asset: PHAsset = list[next]
                next += 1
                group.addTask { await thumbnail(asset) }
            }
            guard let ok = await group.next() else { break }
            if ok { got += 1 }
            done += 1
        }
        return got
    }
}

let finished = Flag()
Task {
    var lines: [String] = []
    for round in 0..<4 {
        let batch: ArraySlice<PHAsset> = assets[(round * roundSize)..<((round + 1) * roundSize)]
        let concurrent: Bool = round % 2 == 1
        let started: Date = Date()
        let got: Int = concurrent ? await severalAtOnce(batch) : await oneAtATime(batch)
        let seconds: Double = Date().timeIntervalSince(started)
        let label: String = concurrent ? "\(atOnce) at once" : "one at a time"
        lines.append(String(format: "round %d, %@: %d photos, %d thumbnails, %.2f s, %.1f ms per photo", round + 1, label, batch.count, got, seconds, seconds * 1_000 / Double(batch.count)))
    }
    print((["PHOTOS-THUMBNAIL-TIMING-BEGIN"] + lines + ["PHOTOS-THUMBNAIL-TIMING-END"]).joined(separator: "\n"))
    finished.raise()
}
waitOnMainRunLoop { finished.isSet }
