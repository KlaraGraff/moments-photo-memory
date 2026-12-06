import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// The stack model gets its photos key from the store's running per-photo sum
/// when a page passes exactly the store's live photos, so a first visit does
/// not hash every photo on the main thread. These tests prove the two keys
/// agree, and that a subset never takes the shortcut.
@MainActor
final class PhotoStackKeyTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    /// Kept for the length of a test, so its main context stays valid.
    private var container: ModelContainer?

    private func makeContext() throws -> ModelContext {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        return container.mainContext
    }

    private func makeStore(context: ModelContext) -> LibraryStore {
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        return store
    }

    /// The model under test: no analysis file, so nothing is read from disk.
    private func makeStacks() -> PhotoStackModel {
        PhotoStackModel(analysis: PhotoStackAnalysisStore(fileURL: nil))
    }

    private func key(of items: [MediaItem]) -> Int {
        PhotoStackModel.key(of: items)
    }

    private func insertSyntheticPhotos(_ context: ModelContext) throws -> [MediaItem] {
        var items: [MediaItem] = []
        for index in 0..<6 {
            let item: MediaItem = MediaItem(
                id: "stack-key-\(index)",
                captureDate: base.addingTimeInterval(Double(index)),
                kind: .photo,
                perceptualHash: String(format: "%016llx", UInt64(index))
            )
            context.insert(item)
            items.append(item)
        }
        let video: MediaItem = MediaItem(
            id: "stack-key-video",
            captureDate: base.addingTimeInterval(1.5),
            kind: .video,
            perceptualHash: "0000000000000000"
        )
        context.insert(video)
        items.append(video)
        let screen: MediaItem = MediaItem(
            id: "stack-key-screen",
            captureDate: base.addingTimeInterval(2.5),
            kind: .photo,
            isScreenshot: true,
            perceptualHash: "0000000000000000"
        )
        context.insert(screen)
        items.append(screen)
        try context.save()
        return items
    }

    /// (a) The key the store keeps as a running sum equals the key hashed from
    /// the store's own photo list, before and after inserts, edits and deletes.
    func testStoreKeyEqualsHashedKeyForTheWholeLiveSet() throws {
        let context: ModelContext = try makeContext()
        _ = try insertSyntheticPhotos(context)
        let store: LibraryStore = makeStore(context: context)
        let stacks: PhotoStackModel = makeStacks()

        XCTAssertEqual(key(of: store.items), store.stackFieldsKey, "start: the keys must agree")

        let first: PhotoStackIndex = stacks.update(
            items: store.items,
            decisions: [],
            photosKey: store.stackFieldsKey,
            photoCount: store.items.count
        )
        XCTAssertEqual(first.stacks.count, 1, "the burst must fold on the store key")
        XCTAssertNil(first.stack(containing: "stack-key-video"))
        XCTAssertNil(first.stack(containing: "stack-key-screen"))

        // Insert: a new photo between the burst's shots.
        let inserted: MediaItem = MediaItem(
            id: "stack-key-inserted",
            captureDate: base.addingTimeInterval(3.5),
            kind: .photo,
            perceptualHash: "0000000000000003"
        )
        context.insert(inserted)
        try context.save()
        store.refreshNow()
        XCTAssertEqual(key(of: store.items), store.stackFieldsKey, "after insert: the keys must agree")

        // Edit the capture date.
        inserted.captureDate = base.addingTimeInterval(600)
        try context.save()
        store.refreshNow()
        XCTAssertEqual(key(of: store.items), store.stackFieldsKey, "after a date edit: the keys must agree")

        // Edit the perceptual hash.
        inserted.perceptualHash = "FFFFFFFFFFFFFFFF"
        try context.save()
        store.refreshNow()
        XCTAssertEqual(key(of: store.items), store.stackFieldsKey, "after a hash edit: the keys must agree")

        // Edit the screenshot flag.
        inserted.isScreenshot = true
        try context.save()
        store.refreshNow()
        XCTAssertEqual(key(of: store.items), store.stackFieldsKey, "after a screenshot edit: the keys must agree")

        // Delete: the photo moves to Recently Deleted and leaves `items`.
        inserted.deletedAt = base.addingTimeInterval(1_000)
        try context.save()
        store.refreshNow()
        XCTAssertEqual(store.deletedItems.count, 1)
        XCTAssertEqual(key(of: store.items), store.stackFieldsKey, "after a delete: the keys must agree")
        withExtendedLifetime(container) {}
    }

    /// The store's own sum also covers Recently Deleted, so the page's key has
    /// to be taken over the live photos only; a delete then moves it.
    func testStoreKeyMovesWhenAPhotoIsDeleted() throws {
        let context: ModelContext = try makeContext()
        _ = try insertSyntheticPhotos(context)
        let store: LibraryStore = makeStore(context: context)
        let before: Int = store.stackFieldsKey
        let photo: MediaItem = try XCTUnwrap(store.items.first)
        photo.deletedAt = base.addingTimeInterval(1_000)
        try context.save()
        store.refreshNow()
        XCTAssertNotEqual(store.stackFieldsKey, before, "a delete must move the stack key")
        XCTAssertEqual(key(of: store.items), store.stackFieldsKey)
        withExtendedLifetime(container) {}
    }

    /// (b) A subset is hashed, never given the full set's store key: the
    /// stack the full set produced must be gone, not kept.
    func testSubsetNeverTakesTheStoreKey() throws {
        let context: ModelContext = try makeContext()
        _ = try insertSyntheticPhotos(context)
        let store: LibraryStore = makeStore(context: context)
        let stacks: PhotoStackModel = makeStacks()

        let full: PhotoStackIndex = stacks.update(
            items: store.items,
            decisions: [],
            waits: true,
            photosKey: store.stackFieldsKey,
            photoCount: store.items.count
        )
        XCTAssertEqual(full.stacks.count, 1)

        let subset: [MediaItem] = store.items.filter { (item: MediaItem) -> Bool in
            item.id == "stack-key-video"
        }
        XCTAssertLessThan(subset.count, store.items.count)
        let afterSubset: PhotoStackIndex = stacks.update(
            items: subset,
            decisions: [],
            waits: true,
            photosKey: store.stackFieldsKey,
            photoCount: store.items.count
        )
        XCTAssertTrue(afterSubset.isEmpty, "a subset must be hashed, so the burst is gone")
        withExtendedLifetime(container) {}
    }

    /// Handed the store's list after the first detection, the model puts
    /// it together once, off the main thread, and folds the same stacks as
    /// from the photos' models.
    func testTheStoreListPutTogetherOffTheMainThreadFoldsTheSame() async throws {
        let context: ModelContext = try makeContext()
        _ = try insertSyntheticPhotos(context)
        let store: LibraryStore = makeStore(context: context)
        let stacks: PhotoStackModel = makeStacks()
        let fromModels: PhotoStackIndex = makeStacks().update(items: store.items, decisions: [], waits: true)
        XCTAssertFalse(fromModels.stacks.isEmpty, "the fixture folds a stack")

        // A first detection on another list, so the next runs in the background.
        let video: [MediaItem] = store.items.filter { (item: MediaItem) -> Bool in item.id == "stack-key-video" }
        _ = stacks.update(items: video, decisions: [], waits: true)
        let before: Int = stacks.generation
        let calls: StoreListCalls = StoreListCalls()
        let list: @Sendable () -> [StackPhoto] = store.liveStackPhotoList()
        _ = stacks.update(
            items: store.items,
            decisions: [],
            photosKey: store.stackFieldsKey,
            photoCount: store.items.count,
            storePhotos: { () -> [StackPhoto] in
                calls.started(onMainThread: Thread.isMainThread)
                defer { calls.finished() }
                return list()
            }
        )
        XCTAssertEqual(calls.threads, [], "not put together in the update itself")
        let detected: Bool = await waitUntil(timeout: 5) { () -> Bool in stacks.generation != before }
        XCTAssertTrue(detected, "detected again in the background")
        XCTAssertEqual(calls.threads, [false], "put together once, off the main thread")
        XCTAssertEqual(Self.members(stacks.index), Self.members(fromModels))
        withExtendedLifetime(container) {}
    }

    /// Photos handed in while the store's list is still being put together
    /// win: the list, once ready, is not kept, so a later detection folds
    /// the photos handed in last.
    func testPhotosHandedInWhileTheStoreListIsPutTogetherWin() async throws {
        let context: ModelContext = try makeContext()
        _ = try insertSyntheticPhotos(context)
        let store: LibraryStore = makeStore(context: context)
        let analysis: PhotoStackAnalysisStore = PhotoStackAnalysisStore(fileURL: nil)
        let stacks: PhotoStackModel = PhotoStackModel(analysis: analysis)
        let few: [MediaItem] = store.items.filter { (item: MediaItem) -> Bool in
            ["stack-key-0", "stack-key-1", "stack-key-2"].contains(item.id)
        }
        let expected: PhotoStackIndex = makeStacks().update(items: few, decisions: [], waits: true)
        let full: PhotoStackIndex = makeStacks().update(items: store.items, decisions: [], waits: true)
        XCTAssertFalse(expected.stacks.isEmpty, "the few photos fold a stack")
        XCTAssertNotEqual(Self.members(expected), Self.members(full), "the two lists fold differently")

        let video: [MediaItem] = store.items.filter { (item: MediaItem) -> Bool in item.id == "stack-key-video" }
        _ = stacks.update(items: video, decisions: [], waits: true)
        let calls: StoreListCalls = StoreListCalls()
        let list: @Sendable () -> [StackPhoto] = store.liveStackPhotoList()
        _ = stacks.update(
            items: store.items,
            decisions: [],
            photosKey: store.stackFieldsKey,
            photoCount: store.items.count,
            storePhotos: { () -> [StackPhoto] in
                calls.started(onMainThread: Thread.isMainThread)
                defer { calls.finished() }
                // Slow, so the next update comes while it runs.
                Thread.sleep(forTimeInterval: 0.3)
                return list()
            }
        )
        // While the list is being put together, a page hands in fewer photos.
        let building: Bool = await waitUntil(timeout: 5) { () -> Bool in calls.threads.count == 1 }
        XCTAssertTrue(building, "the store's list is being put together")
        _ = stacks.update(items: few, decisions: [])
        let folded: Bool = await waitUntil(timeout: 5) { () -> Bool in Self.members(stacks.index) == Self.members(expected) }
        XCTAssertTrue(folded, "the photos handed in last are folded")
        let built: Bool = await waitUntil(timeout: 5) { () -> Bool in calls.finishedCount > 0 }
        XCTAssertTrue(built, "the store's list was put together meanwhile")
        try? await Task.sleep(for: .milliseconds(200))

        // A new analysis result detects again on the photos the model kept.
        analysis.merge(["stack-key-elsewhere": PhotoStackAnalysis(featurePrint: nil, quality: StackQuality(sharpness: 1))])
        stacks.analysisChanged()
        let refolded: Bool = await waitUntil(timeout: 1) { () -> Bool in Self.members(stacks.index) != Self.members(expected) }
        XCTAssertFalse(refolded, "the store's list, ready after newer photos came, must not be kept")
        withExtendedLifetime(container) {}
    }

    private static func members(_ index: PhotoStackIndex) -> [String] {
        index.stacks.values.map { (stack: PhotoStack) -> String in stack.memberIDs.joined(separator: ",") }.sorted()
    }

    /// The store's own list of stack photos is the list the model would read
    /// from the store's photos itself, after inserts, edits and deletes, and
    /// folds the same way.
    func testStorePhotosMatchWhatTheModelWouldRead() async throws {
        let context: ModelContext = try makeContext()
        _ = try insertSyntheticPhotos(context)
        let store: LibraryStore = makeStore(context: context)

        func expected() -> [StackPhoto] {
            store.items.compactMap { (item: MediaItem) -> StackPhoto? in
                guard item.kind != .video, !item.isScreenshot else { return nil }
                return StackPhoto(
                    id: item.id,
                    captureDate: item.effectiveCaptureDate,
                    perceptualHash: StackPhoto.hash(fromHex: item.perceptualHash)
                )
            }
        }
        func members(_ index: PhotoStackIndex) -> [String] {
            index.stacks.values.map { (stack: PhotoStack) -> String in stack.memberIDs.joined(separator: ",") }.sorted()
        }
        func check(_ label: String) {
            XCTAssertEqual(store.liveStackPhotos(), expected(), label)
            let fromStore: PhotoStackIndex = makeStacks().update(
                items: store.items,
                decisions: [],
                waits: true,
                photosKey: store.stackFieldsKey,
                photoCount: store.items.count,
                storePhotos: store.liveStackPhotoList()
            )
            let fromModels: PhotoStackIndex = makeStacks().update(items: store.items, decisions: [], waits: true)
            XCTAssertEqual(members(fromStore), members(fromModels), label)
            let modelDates: [Date?] = store.regularItems.map { (item: MediaItem) -> Date? in item.effectiveCaptureDate }
            XCTAssertEqual(store.regularEffectiveDates(), modelDates, "\(label): dates line up with the regular photos")
        }

        check("start")
        let fullFetches: Int = store.fullFetchCount
        var refreshes: Int = store.refreshCount
        XCTAssertEqual(store.liveStackPhotos().count, 6, "the video and the screenshot are left out")

        let inserted: MediaItem = MediaItem(
            id: "stack-key-inserted",
            captureDate: base.addingTimeInterval(3.5),
            kind: .photo,
            perceptualHash: "0000000000000003"
        )
        context.insert(inserted)
        refreshes = store.refreshCount
        try context.save()
        let applied1: Bool = await waitUntil(timeout: 3) { () -> Bool in store.refreshCount > refreshes }
        XCTAssertTrue(applied1, "the save must be applied")
        XCTAssertEqual(store.fullFetchCount, fullFetches, "applied save by save, not by a full fetch")
        check("after an insert")
        XCTAssertTrue(store.liveStackPhotos().contains { (photo: StackPhoto) -> Bool in photo.id == "stack-key-inserted" })

        let moved: MediaItem = try XCTUnwrap(store.itemsByID["stack-key-5"])
        moved.perceptualHash = "FFFFFFFFFFFFFFFF"
        refreshes = store.refreshCount
        try context.save()
        let applied2: Bool = await waitUntil(timeout: 3) { () -> Bool in store.refreshCount > refreshes }
        XCTAssertTrue(applied2, "the save must be applied")
        XCTAssertEqual(store.fullFetchCount, fullFetches, "applied save by save, not by a full fetch")
        check("after a hash edit")

        let redated: MediaItem = try XCTUnwrap(store.itemsByID["stack-key-4"])
        redated.userCorrectedCaptureDateUTC = base.addingTimeInterval(-86_400)
        refreshes = store.refreshCount
        try context.save()
        let appliedDate: Bool = await waitUntil(timeout: 3) { () -> Bool in store.refreshCount > refreshes }
        XCTAssertTrue(appliedDate, "the save must be applied")
        XCTAssertEqual(store.fullFetchCount, fullFetches, "applied save by save, not by a full fetch")
        check("after a corrected date")

        inserted.isScreenshot = true
        refreshes = store.refreshCount
        try context.save()
        let applied3: Bool = await waitUntil(timeout: 3) { () -> Bool in store.refreshCount > refreshes }
        XCTAssertTrue(applied3, "the save must be applied")
        XCTAssertEqual(store.fullFetchCount, fullFetches, "applied save by save, not by a full fetch")
        check("after a screenshot edit")

        let trashed: MediaItem = try XCTUnwrap(store.itemsByID["stack-key-1"])
        trashed.deletedAt = base.addingTimeInterval(1_000)
        refreshes = store.refreshCount
        try context.save()
        let applied4: Bool = await waitUntil(timeout: 3) { () -> Bool in store.refreshCount > refreshes }
        XCTAssertTrue(applied4, "the save must be applied")
        XCTAssertEqual(store.fullFetchCount, fullFetches, "applied save by save, not by a full fetch")
        check("after a delete")
        XCTAssertFalse(store.liveStackPhotos().contains { (photo: StackPhoto) -> Bool in photo.id == "stack-key-1" })

        // A full refresh reads the same list.
        store.refreshNow()
        check("after a full refresh")
        withExtendedLifetime(container) {}
    }

    /// Polls every 50 ms, like the app's settle timer would.
    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}

/// Where and how often a test's store-list closure ran.
private final class StoreListCalls: @unchecked Sendable {
    private let lock: NSLock = NSLock()
    private var startedOnMain: [Bool] = []
    private var finishes: Int = 0

    func started(onMainThread: Bool) {
        lock.lock()
        startedOnMain.append(onMainThread)
        lock.unlock()
    }

    func finished() {
        lock.lock()
        finishes += 1
        lock.unlock()
    }

    /// For each call, whether it ran on the main thread.
    var threads: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return startedOnMain
    }

    var finishedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return finishes
    }
}
