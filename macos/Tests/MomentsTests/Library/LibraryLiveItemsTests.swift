import Foundation
import SwiftData
import XCTest
@testable import Moments

/// `LibraryStore.liveItems()`, the snapshot a Library regroup pass looks its
/// photos up in off the main thread: it answers as `liveItem(id:)` does, and
/// `liveItemsGeneration` moves whenever that answer could change. It stays
/// put for an edit that keeps every model, so the pass's lookups are still
/// used while an import's follow-up saves come in.
@MainActor
final class LibraryLiveItemsTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    /// Kept for the length of a test, so its main context stays valid.
    private var container: ModelContainer?

    private func makeStore(photoCount: Int) throws -> (context: ModelContext, store: LibraryStore, photos: [MediaItem]) {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context: ModelContext = container.mainContext
        var photos: [MediaItem] = []
        for index in 0..<photoCount {
            let date: Date = base.addingTimeInterval(TimeInterval(index * 60))
            let photo: MediaItem = MediaItem(id: "photo-\(index)", captureDate: date)
            context.insert(photo)
            photos.append(photo)
        }
        try context.save()
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        return (context, store, photos)
    }

    private func saveAndWait(_ context: ModelContext, _ store: LibraryStore) async throws -> Bool {
        let refreshes: Int = store.refreshCount
        try context.save()
        return await waitUntil(timeout: 3, every: 50) { () -> Bool in store.refreshCount > refreshes }
    }

    private func waitUntil(timeout: TimeInterval, every milliseconds: Int, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(milliseconds))
        }
        return condition()
    }

    /// The snapshot finds, for each id, the very model the store finds.
    private func assertSnapshotAnswersAsTheStore(_ store: LibraryStore, ids: [String], _ label: String) {
        let snapshot: LibraryLiveItems = store.liveItems()
        XCTAssertEqual(snapshot.generation, store.liveItemsGeneration, label)
        for id in ids {
            XCTAssertTrue(snapshot.item(id: id) === store.liveItem(id: id), "\(label): \(id)")
        }
    }

    func testTheGenerationMovesWithThePhotosFoundAndOnlyThen() async throws {
        let setup = try makeStore(photoCount: 5)
        let context: ModelContext = setup.context
        let store: LibraryStore = setup.store
        var ids: [String] = setup.photos.map { (photo: MediaItem) -> String in photo.id }
        assertSnapshotAnswersAsTheStore(store, ids: ids, "start")

        // A corrected date moves the photo in the lists but keeps every model.
        var generation: Int = store.liveItemsGeneration
        setup.photos[2].userCorrectedCaptureDateUTC = base.addingTimeInterval(-86_400)
        let redated: Bool = try await saveAndWait(context, store)
        XCTAssertTrue(redated, "the save must be applied")
        XCTAssertEqual(store.liveItemsGeneration, generation, "a date edit keeps every model, so a pass's lookups still hold")
        assertSnapshotAnswersAsTheStore(store, ids: ids, "after a date edit")

        // A new photo is found from then on.
        let added: MediaItem = MediaItem(id: "photo-added", captureDate: base.addingTimeInterval(30))
        context.insert(added)
        let inserted: Bool = try await saveAndWait(context, store)
        XCTAssertTrue(inserted, "the save must be applied")
        XCTAssertNotEqual(store.liveItemsGeneration, generation, "an insert changes what is found")
        ids.append(added.id)
        XCTAssertTrue(store.liveItems().item(id: added.id) === added)
        assertSnapshotAnswersAsTheStore(store, ids: ids, "after an insert")

        // A deleted photo is not.
        generation = store.liveItemsGeneration
        context.delete(setup.photos[0])
        let deleted: Bool = try await saveAndWait(context, store)
        XCTAssertTrue(deleted, "the save must be applied")
        XCTAssertNotEqual(store.liveItemsGeneration, generation, "a delete changes what is found")
        XCTAssertNil(store.liveItems().item(id: "photo-0"))
        assertSnapshotAnswersAsTheStore(store, ids: ids, "after a delete")
        withExtendedLifetime(container) {}
    }

    /// A batch too big for one apply removes its photos in its first slice
    /// and sets the id map again only after its last. In between the map
    /// still holds a removed photo; the snapshot must not find it, and the
    /// generation moves at the removal and again at the rebuild.
    func testAPhotoRemovedInASlicedBatchIsNotFoundBeforeTheRebuild() async throws {
        let setup = try makeStore(photoCount: 5)
        let context: ModelContext = setup.context
        let store: LibraryStore = setup.store
        let ids: [String] = setup.photos.map { (photo: MediaItem) -> String in photo.id }
        let removedID: String = "photo-3"
        let generation: Int = store.liveItemsGeneration

        context.delete(setup.photos[3])
        // Several slices, so the window between them is wide enough to see.
        for index in 0..<(LibraryStore.maximumBatchSize * 3) {
            context.insert(MediaItem(id: "extra-\(index)", captureDate: base.addingTimeInterval(TimeInterval(10_000 + index))))
        }
        try context.save()
        let pending: Bool = await waitUntil(timeout: 5, every: 1) { () -> Bool in store.isRemovedPendingRebuild(removedID) }
        XCTAssertTrue(pending, "the batch was not applied in slices")
        XCTAssertNotNil(store.itemsByID[removedID], "the id map is set again only after the last slice")
        XCTAssertNotEqual(store.liveItemsGeneration, generation, "a removal ahead of the rebuild moves the generation")
        XCTAssertNil(store.liveItems().item(id: removedID))
        assertSnapshotAnswersAsTheStore(store, ids: ids, "mid-batch")
        let midBatch: Int = store.liveItemsGeneration

        let settled: Bool = await waitUntil(timeout: 10, every: 20) { () -> Bool in !store.isRemovedPendingRebuild(removedID) }
        XCTAssertTrue(settled, "the batch must finish")
        XCTAssertNotEqual(store.liveItemsGeneration, midBatch, "the rebuild moves it again")
        XCTAssertNil(store.liveItems().item(id: removedID))
        assertSnapshotAnswersAsTheStore(store, ids: ids + ["extra-0", "extra-\(LibraryStore.maximumBatchSize * 3 - 1)"], "after the batch")
        withExtendedLifetime(container) {}
    }
}
