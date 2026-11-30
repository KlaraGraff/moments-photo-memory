import CoreGraphics
import Foundation
import MomentsCore
import SwiftData
import Vision

/// Hides "screen images" that Apple Photos did not mark as screenshots: an
/// order page saved from a shopping app, a screenshot forwarded through a chat
/// app, a stitched long screenshot, a saved receipt. `ScreenImageJudge` (in
/// MomentsCore) decides which photos are looked at and what counts.
///
/// A hidden photo is marked `isScreenshot`, so every page that leaves
/// screenshots out leaves it out too. Nothing is deleted, and nothing leaves
/// the Mac: the classifier runs on a thumbnail already on disk, never one
/// downloaded from iCloud.
enum ScreenImageSweep {
    typealias Observations = [(identifier: String, confidence: Float)]

    /// What one pass did.
    struct Outcome: Equatable {
        var checked = 0
        var hidden: [String] = []
    }

    /// Photos to look at, oldest first, with what is needed to load them.
    nonisolated static func pending(container: ModelContainer, checks: ScreenImageChecks) -> [PhotoStackAnalyzer.PendingPhoto] {
        let context = ModelContext(container)
        let videoKind = MediaKind.video.rawValue
        let descriptor = FetchDescriptor<MediaItem>(
            predicate: #Predicate<MediaItem> { $0.isScreenshot == false && $0.deletedAt == nil && $0.kindRaw != videoKind },
            sortBy: [SortDescriptor(\.id)]
        )
        guard let items = try? context.fetch(descriptor) else { return [] }
        var result: [PendingPhoto] = []
        for item in items {
            // The cheap checks first, so the relationships of the many photos
            // with a location are never read.
            guard !checks.hasChecked(item.id),
                  ScreenImageJudge.shouldCheck(facts(of: item, readingRelationships: false)),
                  ScreenImageJudge.shouldCheck(facts(of: item, readingRelationships: true)) else { continue }
            result.append(PendingPhoto(id: item.id, photosLocalIdentifier: item.photosLocalIdentifier, bookmark: item.originalBookmarkData))
        }
        return result
    }

    typealias PendingPhoto = PhotoStackAnalyzer.PendingPhoto

    nonisolated static func facts(of item: MediaItem, readingRelationships: Bool) -> ScreenImageJudge.Facts {
        ScreenImageJudge.Facts(
            isVideo: item.kind == .video,
            isScreenshot: item.isScreenshot,
            isDeleted: item.deletedAt != nil,
            latitude: item.latitude,
            longitude: item.longitude,
            hasPlace: readingRelationships && (item.place != nil || !item.placeOverrides.isEmpty),
            hasPersonalTouch: readingRelationships && (!item.memories.isEmpty || !item.favorites.isEmpty || !item.mediaTags.isEmpty),
            isOwnedHere: RecentlyDeleted.canDelete(item),
            hasLocalImage: item.photosLocalIdentifier != nil || item.originalBookmarkData != nil
        )
    }

    /// Looks at every photo not checked yet and hides the screen images.
    /// Results are saved every `batchSize` photos, so a quit loses at most
    /// one batch. `load` and `classify` are swapped out by tests.
    nonisolated static func run(
        container: ModelContainer,
        checks: ScreenImageChecks,
        batchSize: Int = 25,
        load: @Sendable (PendingPhoto) async -> CGImage? = { await PhotoStackAnalyzer.loadImage($0) },
        classify: @Sendable (CGImage) -> Observations = { observations(for: $0) }
    ) async -> Outcome {
        let pending = pending(container: container, checks: checks)
        var outcome = Outcome()
        var batch: [String: Bool] = [:]
        for photo in pending {
            if Task.isCancelled { break }
            // A photo whose picture is not on this Mac is tried again next time.
            guard let image = await load(photo) else { continue }
            batch[photo.id] = ScreenImageJudge.isScreenImage(classify(image))
            if batch.count >= batchSize {
                outcome.hidden += apply(batch, container: container, checks: checks)
                outcome.checked += batch.count
                batch = [:]
            }
        }
        if !batch.isEmpty {
            outcome.hidden += apply(batch, container: container, checks: checks)
            outcome.checked += batch.count
        }
        return outcome
    }

    /// Marks the screen images of one batch and records the whole batch as
    /// checked. Returns the ids hidden.
    nonisolated static func apply(_ batch: [String: Bool], container: ModelContainer, checks: ScreenImageChecks) -> [String] {
        let screenIDs = batch.filter(\.value).map(\.key).sorted()
        var hidden: [String] = []
        if !screenIDs.isEmpty {
            let context = ModelContext(container)
            let ids = screenIDs
            let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { ids.contains($0.id) })
            let items = (try? context.fetch(descriptor)) ?? []
            let now = Date.now
            for item in items {
                // Looked at again: the person may have written on it or
                // starred it while it was being classified.
                guard ScreenImageJudge.shouldCheck(facts(of: item, readingRelationships: true)) else { continue }
                item.isScreenshot = true
                item.updatedAt = now
                item.updatedBy = MomentsAccount.localID
                hidden.append(item.id)
            }
            guard (try? context.save()) != nil else { return [] }
        }
        checks.record(checked: Array(batch.keys), hidden: hidden)
        try? checks.save()
        return hidden
    }

    /// Runs Vision's on-device classifier and returns its labels.
    nonisolated static func observations(for image: CGImage) -> Observations {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        return (request.results ?? []).map { (observation: VNClassificationObservation) -> (identifier: String, confidence: Float) in
            (identifier: observation.identifier, confidence: observation.confidence)
        }
    }
}

/// Which photos have been looked at, and which of them were hidden, in a
/// small file next to the other caches. The hidden list is what a future
/// "show them again" would read. Checks made under older rules are dropped,
/// so those photos are looked at again.
final class ScreenImageChecks: @unchecked Sendable {
    private struct Stored: Codable {
        var rulesVersion: Int
        var checked: [String]
        var hidden: [String]
    }

    private let lock = NSLock()
    private var checked: Set<String>
    private var hidden: Set<String>
    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        let stored = Self.read(from: fileURL)
        if let stored, stored.rulesVersion == ScreenImageJudge.rulesVersion {
            checked = Set(stored.checked)
        } else {
            checked = []
        }
        // Hidden photos stay listed whatever the rules version.
        hidden = Set(stored?.hidden ?? [])
    }

    func hasChecked(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return checked.contains(id)
    }

    var hiddenIDs: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return hidden
    }

    func record(checked ids: [String], hidden newlyHidden: [String]) {
        lock.lock()
        checked.formUnion(ids)
        hidden.formUnion(newlyHidden)
        lock.unlock()
    }

    func save() throws {
        lock.lock()
        let stored = Stored(rulesVersion: ScreenImageJudge.rulesVersion, checked: checked.sorted(), hidden: hidden.sorted())
        lock.unlock()
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(stored).write(to: fileURL, options: .atomic)
    }

    private static func read(from url: URL) -> Stored? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: data)
    }

    static var defaultFileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Moments", directoryHint: .isDirectory)
            .appending(path: "Analysis", directoryHint: .isDirectory)
            .appending(path: "screen-images-v1.json")
    }
}

/// Starts the sweep at launch and after each import, one pass at a time, in
/// the background at utility priority.
@MainActor
final class ScreenImageSweeper {
    static let shared = ScreenImageSweeper()

    private var task: Task<Void, Never>?
    private var runAgain = false
    private lazy var checks = ScreenImageChecks(fileURL: ScreenImageChecks.defaultFileURL)

    func start(container: ModelContainer) {
        #if DEBUG
        // Tests never classify the library or write into Application Support.
        let arguments = ProcessInfo.processInfo.arguments
        if UnitTestHostDelegate.isUnitTestHost
            || arguments.contains("-MomentsUITesting")
            || arguments.contains("-MomentsUITestStoreDirectory") {
            return
        }
        #endif
        guard task == nil else {
            runAgain = true
            return
        }
        let checks = self.checks
        task = Task { [weak self] in
            _ = await Task.detached(priority: .utility) {
                await ScreenImageSweep.run(container: container, checks: checks)
            }.value
            guard let self else { return }
            self.task = nil
            if self.runAgain, !Task.isCancelled {
                self.runAgain = false
                self.start(container: container)
            }
        }
    }
}
