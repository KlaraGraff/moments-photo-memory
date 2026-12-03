import AppKit
import Foundation
import QuartzCore
import SwiftData
import XCTest
@testable import Moments

/// The old and the new way of each small lookup and decode, timed side by
/// side on one machine and one synthetic library: the viewer finding a photo
/// and its neighbours, a face correction checking the old person's faces,
/// undo and the correction log finding their photos, removing a folder
/// source, decoding a face crop and a partner's preview, and asking whether
/// a partner's preview is on disk, and reading every face at launch.
/// Each pair also checks both ways agree.
///
/// Only when asked: `MOMENTS_LOOKUP_TIMING_COUNT=<photos>` (xcodebuild passes
/// `TEST_RUNNER_MOMENTS_LOOKUP_TIMING_COUNT` through), as the manual macOS
/// run's `lookup_timing_count` does. Everything is generated and lives in a
/// temporary folder; the user's store is never touched.
@MainActor
final class LookupTimingTests: XCTestCase {
    private var lines: [String] = []

    func testOldAndNewLookupsOnASyntheticLibrary() async throws {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        guard let count = Int(environment["MOMENTS_LOOKUP_TIMING_COUNT"] ?? ""), count > 0 else {
            throw XCTSkip("Set MOMENTS_LOOKUP_TIMING_COUNT to time the lookups")
        }
        let folder: URL = FileManager.default.temporaryDirectory.appending(path: "moments-lookup-timing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeURL: URL = folder.appending(path: "Moments.store")
        let built: String = try await Self.makeLibrary(count: count, at: storeURL)
        try await Self.markFolderSource(storeURL: storeURL, every: 25)

        // Opened again, as at launch, with the store holding every photo
        // and face, as the running app does.
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let context: ModelContext = container.mainContext
        let store = LibraryStore()
        store.start(context: context)
        let faces: [FaceObservation] = try context.fetch(FetchDescriptor<FaceObservation>())
        let ids: [String] = store.itemIDs
        lines = ["library: \(built); \(ids.count) live photos, \(faces.count) faces"]

        try timeViewer(ids: ids, store: store, context: context)
        try timeFaceCorrection(faces: faces, context: context)
        try timeUndoAndLog(ids: ids, context: context)
        try timeSourceRemoval(context: context)
        try await timeFaceCrops(faces: faces)
        try await timePartnerPreview(folder: folder)
        try timePreviewPresence(folder: folder)
        try await timeLaunchFaceRead(storeURL: storeURL, store: store, container: container)

        let report: String = (["LOOKUP-TIMING-BEGIN (\(count) photos; median of 5, milliseconds)"] + lines + ["LOOKUP-TIMING-END"]).joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
        withExtendedLifetime(container) {}
    }

    // MARK: 1-2 Viewer

    /// Twenty page turns; each finds the open photo and both neighbours.
    private func timeViewer(ids: [String], store: LibraryStore, context: ModelContext) throws {
        let start: Int = ids.count / 2
        let turns: [String] = Array(ids[start..<min(start + 22, ids.count)])
        let old: Double = median {
            for index in 1..<(turns.count - 1) {
                for id in [turns[index], turns[index + 1], turns[index - 1]] {
                    var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
                    descriptor.fetchLimit = 1
                    _ = try? context.fetch(descriptor).first
                }
            }
        }
        let new: Double = median {
            for index in 1..<(turns.count - 1) {
                for id in [turns[index], turns[index + 1], turns[index - 1]] {
                    _ = store.liveItem(id: id)
                }
            }
        }
        for id in turns {
            var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            XCTAssertTrue(try context.fetch(descriptor).first === store.liveItem(id: id))
        }
        record("1-2 viewer, 20 page turns (3 lookups each)", old: old, new: new)
    }

    // MARK: 1-3 Faces

    private func timeFaceCorrection(faces: [FaceObservation], context: ModelContext) throws {
        let face: FaceObservation = try XCTUnwrap(faces.first { $0.personID != nil })
        let personID: String = try XCTUnwrap(face.personID)
        let faceID: String = face.id
        var oldAnswer = false
        let old: Double = median {
            let observations: [FaceObservation] = (try? context.fetch(FetchDescriptor<FaceObservation>())) ?? []
            oldAnswer = observations.contains { (other: FaceObservation) -> Bool in other !== face && other.personID == personID }
        }
        var newAnswer = false
        let new: Double = median {
            newAnswer = FaceCorrection.hasOtherFaces(personID: personID, than: faceID, context: context)
        }
        XCTAssertEqual(oldAnswer, newAnswer)
        record("1-3 face moved: does the old person keep a face", old: old, new: new)
    }

    // MARK: 1-4 Undo, the correction log, notes

    private func timeUndoAndLog(ids: [String], context: ModelContext) throws {
        // An undo that puts 500 photos back in their trips.
        let moved: [String: String?] = Dictionary(uniqueKeysWithValues: ids.prefix(500).map { ($0, String?.none) })
        var oldIDs: Set<String> = []
        let old: Double = median {
            let items: [MediaItem] = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
            oldIDs = Set(items.filter { (item: MediaItem) -> Bool in moved[item.id] != nil }.map(\.id))
        }
        var newIDs: Set<String> = []
        let new: Double = median {
            newIDs = Set(ChunkedFetch.items(withIDs: moved.keys, context: context).map(\.id))
        }
        XCTAssertEqual(oldIDs, newIDs)
        record("1-4 undo: find 500 moved photos", old: old, new: new)

        // The largest chapter, as the correction log reads it.
        let rows: [UserGroupItem] = try context.fetch(FetchDescriptor<UserGroupItem>())
        let byGroup: [String: [UserGroupItem]] = Dictionary(grouping: rows, by: \.groupID)
        let biggest: [UserGroupItem] = try XCTUnwrap(byGroup.values.max { $0.count < $1.count })
        let inside: Set<String> = Set(biggest.map(\.mediaID))
        var oldChapter: Set<String> = []
        let oldLog: Double = median {
            let all: [MediaItem] = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
            oldChapter = Set(all.filter { (item: MediaItem) -> Bool in inside.contains(item.id) && item.deletedAt == nil }.map(\.id))
        }
        var newChapter: Set<String> = []
        let newLog: Double = median {
            newChapter = Set(ChunkedFetch.items(withIDs: inside, context: context).filter { (item: MediaItem) -> Bool in item.deletedAt == nil }.map(\.id))
        }
        XCTAssertEqual(oldChapter, newChapter)
        record("1-4 correction log: a chapter of \(inside.count) photos", old: oldLog, new: newLog)

        // Undo finding 200 chapter rows.
        let rowIDs: [String] = biggest.prefix(200).map(\.id)
        let wanted: Set<String> = Set(rowIDs)
        var oldRows = 0
        let oldMemberships: Double = median {
            let all: [UserGroupItem] = (try? context.fetch(FetchDescriptor<UserGroupItem>())) ?? []
            oldRows = all.filter { (row: UserGroupItem) -> Bool in wanted.contains(row.id) }.count
        }
        var newRows = 0
        let newMemberships: Double = median {
            newRows = ChunkedFetch.memberships(withIDs: rowIDs, context: context).count
        }
        XCTAssertEqual(oldRows, newRows)
        record("1-4 undo: find 200 chapter rows (of \(rows.count))", old: oldMemberships, new: newMemberships)
    }

    // MARK: 1-4 Removing a folder source

    private func timeSourceRemoval(context: ModelContext) throws {
        let id: String = Self.benchSourceID
        var oldIDs: Set<String> = []
        let old: Double = median {
            let all: [MediaItem] = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
            oldIDs = Set(all.filter { (item: MediaItem) -> Bool in item.importSourceIDs.contains(id) }.map(\.id))
        }
        var newIDs: Set<String> = []
        let new: Double = median {
            let mentioning = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.importSourceIDsRaw?.contains(id) ?? false })
            let candidates: [MediaItem] = (try? context.fetch(mentioning)) ?? []
            newIDs = Set(candidates.filter { (item: MediaItem) -> Bool in item.importSourceIDs.contains(id) }.map(\.id))
        }
        XCTAssertFalse(oldIDs.isEmpty)
        XCTAssertEqual(oldIDs, newIDs)
        record("1-4 remove a folder source of \(oldIDs.count) photos", old: old, new: new)
    }

    // MARK: 1-7 Face crops

    /// The main thread's share for 200 crops: making the image and drawing
    /// it once at the people row's size. The background decode is timed too.
    private func timeFaceCrops(faces: [FaceObservation]) async throws {
        let crops: [Data] = faces.prefix(200).map(\.cropData)
        XCTAssertFalse(crops.isEmpty)
        let oldBackground: CFTimeInterval = CACurrentMediaTime()
        let pngs: [Data] = await Task.detached { () -> [Data] in
            crops.compactMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        }.value
        let oldBackgroundMS: Double = (CACurrentMediaTime() - oldBackground) * 1_000
        let newBackground: CFTimeInterval = CACurrentMediaTime()
        let decoded: [CGImage] = await Task.detached { () -> [CGImage] in
            crops.compactMap { ImageDecoding.image(from: $0) }
        }.value
        let newBackgroundMS: Double = (CACurrentMediaTime() - newBackground) * 1_000
        XCTAssertEqual(pngs.count, decoded.count)
        let old: Double = median {
            for png in pngs {
                guard let image = NSImage(data: png) else { continue }
                Self.draw(image, side: 36)
            }
        }
        let new: Double = median {
            for cgImage in decoded {
                let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                Self.draw(image, side: 36)
            }
        }
        record("1-7 200 face crops, main thread", old: old, new: new)
        lines.append(String(format: "1-7 200 face crops, background decode (once) | %.2f | %.2f", oldBackgroundMS, newBackgroundMS))
    }

    // MARK: 1-8 Partner previews

    private func timePartnerPreview(folder: URL) async throws {
        let url: URL = folder.appending(path: "partner-preview.jpg")
        try Self.syntheticJPEG(width: 1_600, height: 1_200).write(to: url)
        let old: Double = median {
            guard let image = NSImage(contentsOf: url) else { return }
            Self.draw(image, side: 800)
        }
        var images: [CGImage] = []
        for _ in 0..<5 {
            let cgImage: CGImage? = await Task.detached { ImageDecoding.image(at: url) }.value
            images.append(try XCTUnwrap(cgImage))
        }
        var next = 0
        let new: Double = median {
            let cgImage: CGImage = images[next % images.count]
            next += 1
            let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            Self.draw(image, side: 800)
        }
        record("1-8 open a partner's photo (1600x1200 preview), main thread", old: old, new: new)
    }

    /// 2,000 cell refreshes asking whether a partner's preview is on disk.
    private func timePreviewPresence(folder: URL) throws {
        let previews = SharedPreviewFiles(folder: folder.appending(path: "previews", directoryHint: .isDirectory))
        let mediaIDs: [String] = (0..<200).map { "timing-partner-\(UUID().uuidString)-\($0)" }
        for (index, mediaID) in mediaIDs.enumerated() where index % 2 == 0 {
            _ = try previews.write(Data([0xFF, 0xD8, 0xFF]), mediaID: mediaID)
        }
        var oldFound = 0
        let old: Double = median {
            oldFound = 0
            for _ in 0..<10 {
                for mediaID in mediaIDs {
                    // As before: the folder worked out, the file named, the disk asked.
                    _ = SharedPreviewFiles.standard
                    let url: URL = previews.url(mediaID: mediaID)
                    if FileManager.default.fileExists(atPath: url.path) { oldFound += 1 }
                }
            }
        }
        var newFound = 0
        let new: Double = median {
            newFound = 0
            for _ in 0..<10 {
                for mediaID in mediaIDs where SharedPreviewFiles.presence.url(mediaID: mediaID, in: previews) != nil {
                    newFound += 1
                }
            }
        }
        XCTAssertEqual(oldFound, newFound)
        record("1-8 2,000 cell refreshes: is the partner's preview here", old: old, new: new)
    }

    // MARK: 1-9 Faces at launch

    /// The store's face read at launch: every face with its embedding and
    /// crop, against every face without them. Real crops are 112-pixel JPEGs
    /// of a face; the synthetic ones are flat 64-pixel squares, so each face
    /// first gets a crop of a real crop's size. Each read is in a container
    /// of its own, as at launch, so no row is served from an earlier read.
    private func timeLaunchFaceRead(storeURL: URL, store: LibraryStore, container storeContainer: ModelContainer) async throws {
        let crops: [Data] = try (0..<8).map { (seed: Int) -> Data in try Self.noisyJPEG(side: 112, seed: UInt64(seed + 1)) }
        let cropBytes: Int = crops.reduce(0) { $0 + $1.count } / crops.count
        let writer: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        try await Task.detached(priority: .utility) { () throws -> Void in
            let context = ModelContext(writer)
            context.autosaveEnabled = false
            let faces: [FaceObservation] = try context.fetch(FetchDescriptor<FaceObservation>(sortBy: [SortDescriptor(\.id)]))
            for (index, face) in faces.enumerated() { face.cropData = crops[index % crops.count] }
            try context.save()
        }.value

        func read(listed: Bool) throws -> (ms: Double, megabytes: Double, count: Int) {
            let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
            let context = ModelContext(container)
            var descriptor = FetchDescriptor<FaceObservation>()
            if listed { descriptor.propertiesToFetch = FaceBlobs.listedProperties }
            let before: Double = Self.footprintMegabytes()
            let started: CFTimeInterval = CACurrentMediaTime()
            let faces: [FaceObservation] = try context.fetch(descriptor)
            // What the store reads of every face while it builds its tables.
            var touched = 0
            for face in faces where face.personID != nil || face.clusterID != nil || face.confirmed || !face.mediaID.isEmpty {
                touched &+= face.assignmentSource.count
            }
            let ms: Double = (CACurrentMediaTime() - started) * 1_000
            let megabytes: Double = Self.footprintMegabytes() - before
            withExtendedLifetime((container, faces, touched)) {}
            return (ms, megabytes, faces.count)
        }
        // Without first: memory once taken is not always given back, which
        // would flatter whichever ran second.
        var newRuns: [(ms: Double, megabytes: Double, count: Int)] = []
        var oldRuns: [(ms: Double, megabytes: Double, count: Int)] = []
        for _ in 0..<6 { newRuns.append(try read(listed: true)) }
        for _ in 0..<6 { oldRuns.append(try read(listed: false)) }
        XCTAssertEqual(newRuns.last?.count, oldRuns.last?.count)
        func middle(_ values: [Double]) -> Double { Array(values.dropFirst()).sorted()[2] }
        record("1-9 launch: read every face (\(oldRuns.last?.count ?? 0) faces, \(cropBytes / 1_024) KB crops)",
               old: middle(oldRuns.map(\.ms)), new: middle(newRuns.map(\.ms)))
        lines.append(String(format: "1-9 launch: memory taken by that read, MB | %.1f | %.1f",
                            middle(oldRuns.map(\.megabytes)), middle(newRuns.map(\.megabytes))))

        // What the read leaves for later: each person's sample embeddings,
        // now one batched read when the viewer's face menu first asks.
        let container: ModelContainer = storeContainer
        var sampleIDs: [String: [String]] = [:]
        for face in store.faces {
            guard let personID = face.personID, sampleIDs[personID, default: []].count < LibraryStore.faceSampleSize else { continue }
            sampleIDs[personID, default: []].append(face.id)
        }
        let allSampleIDs: [String] = sampleIDs.values.flatMap { $0 }
        var found = 0
        let batch: Double = median {
            found = FaceBlobs.embeddings(of: allSampleIDs, container: container).count
        }
        XCTAssertEqual(found, allSampleIDs.count)
        lines.append(String(format: "1-9 later: sample embeddings for %d people (%d faces), one batch | - | %.2f", sampleIDs.count, allSampleIDs.count, batch))
        let crop: Double = median {
            for faceID in allSampleIDs.prefix(50) { _ = FaceBlobs.crop(of: faceID, container: container) }
        }
        lines.append(String(format: "1-9 later: 50 face crops read by id, off the main thread | - | %.2f", crop))
    }

    // MARK: Helpers

    /// This process's memory footprint, as Activity Monitor counts it.
    private static func footprintMegabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { (pointer: UnsafeMutablePointer<task_vm_info_data_t>) -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { (raw: UnsafeMutablePointer<integer_t>) -> kern_return_t in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// A JPEG of noise, which compresses about as badly as a real face.
    private static func noisyJPEG(side: Int, seed: UInt64) throws -> Data {
        var state: UInt64 = seed &* 0x9E37_79B9_7F4A_7C15
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for index in 0..<(side * side) {
            for channel in 0..<3 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                pixels[index * 4 + channel] = UInt8(truncatingIfNeeded: state >> 56)
            }
        }
        let space: CGColorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let provider: CGDataProvider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image: CGImage = try XCTUnwrap(CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.86]))
    }


    private func record(_ name: String, old: Double, new: Double) {
        lines.append(String(format: "%@ | %.2f | %.2f", name, old, new))
    }

    /// Milliseconds, the median of five runs after one warm-up.
    private func median(_ work: () -> Void) -> Double {
        work()
        var times: [Double] = []
        for _ in 0..<5 {
            let started: CFTimeInterval = CACurrentMediaTime()
            work()
            times.append((CACurrentMediaTime() - started) * 1_000)
        }
        return times.sorted()[times.count / 2]
    }

    private static func draw(_ image: NSImage, side: CGFloat) {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func syntheticJPEG(width: Int, height: Int) throws -> Data {
        let space: CGColorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context: CGContext = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for band in 0..<16 {
            let hue: CGFloat = CGFloat(band) / 16
            context.setFillColor(NSColor(calibratedHue: hue, saturation: 0.5, brightness: 0.8, alpha: 1).cgColor)
            context.fill(CGRect(x: band * width / 16, y: 0, width: width / 16 + 1, height: height))
        }
        let image: CGImage = try XCTUnwrap(context.makeImage())
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]))
    }

    private static let benchSourceID = "timing-folder-source"

    /// Every `every`-th photo also came from one folder source, next to a
    /// second source whose id contains the first.
    private static func markFolderSource(storeURL: URL, every: Int) async throws {
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let sourceID: String = benchSourceID
        try await Task.detached(priority: .utility) { () throws -> Void in
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let items: [MediaItem] = try context.fetch(FetchDescriptor<MediaItem>(sortBy: [SortDescriptor(\.id)]))
            for (index, item) in items.enumerated() {
                if index % every == 0 {
                    item.importSourceIDsRaw = sourceID
                } else if index % every == 1 {
                    item.importSourceIDsRaw = sourceID + "-other"
                }
            }
            try context.save()
        }.value
    }

    /// The synthetic library the page probe uses, in an on-disk store.
    private static func makeLibrary(count: Int, at storeURL: URL) async throws -> String {
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        typealias Shape = (assets: [PhotosAssetDescriptor], lookalikes: [String: String])
        let shape: Shape = await Task.detached { () -> Shape in
            SyntheticLibraryShape(count: count).make()
        }.value
        let importer = PhotosImporter(
            source: SyntheticPhotosSource(assets: shape.assets, lookalikes: shape.lookalikes),
            geocoder: SyntheticGeocoder(),
            geocodeCache: ImportGeocodeCache(fileURL: nil)
        )
        let summary: ImportSummary = try await importer.importPhotos(selection: .all, container: container)
        let traces: String = try await Task.detached(priority: .utility) { () throws -> String in
            try StressLibrary.addUseTraces(container: container)
        }.value
        return "imported \(summary.importedCount), \(traces)"
    }
}
