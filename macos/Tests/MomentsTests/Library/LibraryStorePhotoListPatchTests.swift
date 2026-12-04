import Foundation
import SwiftData
import XCTest
@testable import Moments

/// A save that moves a few photos in the store's lists (trashed, restored,
/// a date changed, added, removed, turned into a screen image) patches the
/// lists in place instead of sorting every photo again, and the lists come
/// out exactly as a full sort of every photo would have them. Synthetic
/// photos, in-memory stores only.
@MainActor
final class LibraryStorePhotoListPatchTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    /// Kept for the length of a test, so its main context stays valid.
    private var container: ModelContainer?
    private var checked = true

    override func setUp() async throws {
        #if DEBUG
        checked = LibraryStore.checksPhotoListPatches
        // Every patch is also checked against a full sort, inside the store.
        LibraryStore.checksPhotoListPatches = true
        #endif
    }

    override func tearDown() async throws {
        #if DEBUG
        LibraryStore.checksPhotoListPatches = checked
        #endif
    }

    /// 30 photos: two share each capture date (ties sort by id), every
    /// seventh is a screen image, and photos 25 to 29 are in the trash.
    private func makeStore() throws -> (context: ModelContext, store: LibraryStore, photos: [MediaItem]) {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context: ModelContext = container.mainContext
        var photos: [MediaItem] = []
        for index in 0..<30 {
            let date: Date = base.addingTimeInterval(TimeInterval((index / 2) * 60))
            let photo: MediaItem = MediaItem(id: String(format: "photo-%02d", 29 - index), captureDate: date)
            photo.isScreenshot = index % 7 == 3
            if index >= 25 { photo.deletedAt = base.addingTimeInterval(TimeInterval(1_000 + index % 2)) }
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
        return await waitUntil(timeout: 3) { () -> Bool in store.refreshCount > refreshes }
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// The store's lists as string ids, against a store that sorted every
    /// photo of the same context from scratch.
    private func assertListsAsAFullSort(_ store: LibraryStore, _ context: ModelContext, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let fresh: LibraryStore = LibraryStore()
        fresh.start(context: context)
        let ids: ([MediaItem]) -> [String] = { (items: [MediaItem]) -> [String] in items.map { (item: MediaItem) -> String in item.id } }
        XCTAssertEqual(ids(store.items), ids(fresh.items), "items: \(message)", file: file, line: line)
        XCTAssertEqual(ids(store.regularItems), ids(fresh.regularItems), "regular: \(message)", file: file, line: line)
        XCTAssertEqual(ids(store.screenshotItems), ids(fresh.screenshotItems), "screen images: \(message)", file: file, line: line)
        XCTAssertEqual(ids(store.deletedItems), ids(fresh.deletedItems), "trash: \(message)", file: file, line: line)
        XCTAssertEqual(store.itemIDs, fresh.itemIDs, "item ids: \(message)", file: file, line: line)
        XCTAssertEqual(store.regularIDs, fresh.regularIDs, "regular ids: \(message)", file: file, line: line)
        XCTAssertEqual(store.screenshotIDs, fresh.screenshotIDs, "screen image ids: \(message)", file: file, line: line)
        XCTAssertEqual(Set(store.itemsByID.keys), Set(fresh.itemsByID.keys), "id map: \(message)", file: file, line: line)
        for (id, item) in store.itemsByID {
            XCTAssertTrue(item === fresh.itemsByID[id], "id map holds the same model for \(id): \(message)", file: file, line: line)
        }
    }

    func testEditsPatchTheListsAsAFullSortWould() async throws {
        let setup = try makeStore()
        let store: LibraryStore = setup.store
        let photos: [MediaItem] = setup.photos
        assertListsAsAFullSort(store, setup.context, "as built")
        #if DEBUG
        var patches: Int = store.photoListPatchCount
        #endif

        // Trashed: two live photos, one a screen image.
        photos[4].deletedAt = base.addingTimeInterval(2_000)
        photos[3].deletedAt = base.addingTimeInterval(2_000)
        var applied: Bool = try await saveAndWait(setup.context, store)
        XCTAssertTrue(applied)
        assertListsAsAFullSort(store, setup.context, "after trashing")
        #if DEBUG
        XCTAssertGreaterThan(store.photoListPatchCount, patches, "patched, not sorted again")
        patches = store.photoListPatchCount
        #endif

        // Restored: one from the trash.
        photos[26].deletedAt = nil
        applied = try await saveAndWait(setup.context, store)
        XCTAssertTrue(applied)
        assertListsAsAFullSort(store, setup.context, "after restoring")

        // Dates moved: to the start, the end, and onto another photo's date.
        photos[10].captureDate = base.addingTimeInterval(-500)
        photos[11].captureDate = base.addingTimeInterval(99_000)
        photos[12].captureDate = base.addingTimeInterval(TimeInterval(2 * 60))
        applied = try await saveAndWait(setup.context, store)
        XCTAssertTrue(applied)
        assertListsAsAFullSort(store, setup.context, "after moving dates")

        // A screen image turned regular, and one turned into a screen image.
        photos[17].isScreenshot = false
        photos[18].isScreenshot = true
        applied = try await saveAndWait(setup.context, store)
        XCTAssertTrue(applied)
        assertListsAsAFullSort(store, setup.context, "after the screen-image flags moved")

        // Added and removed.
        setup.context.insert(MediaItem(id: "photo-new-a", captureDate: base.addingTimeInterval(90)))
        setup.context.insert(MediaItem(id: "photo-new-b", captureDate: nil))
        setup.context.delete(photos[20])
        setup.context.delete(photos[27])
        applied = try await saveAndWait(setup.context, store)
        XCTAssertTrue(applied)
        assertListsAsAFullSort(store, setup.context, "after adding and removing")
        #if DEBUG
        XCTAssertGreaterThan(store.photoListPatchCount, patches, "every edit patched")
        #endif
    }

    /// A new row with an id another live photo has: which one the id map
    /// keeps depends on the order, so every photo is sorted again, and the
    /// lists still come out as a full sort has them.
    func testASecondRowWithOneIdSortsEverythingAgain() async throws {
        let setup = try makeStore()
        let store: LibraryStore = setup.store
        #if DEBUG
        let patches: Int = store.photoListPatchCount
        #endif
        setup.context.insert(MediaItem(id: setup.photos[5].id, captureDate: base.addingTimeInterval(-60)))
        let applied: Bool = try await saveAndWait(setup.context, store)
        XCTAssertTrue(applied)
        #if DEBUG
        XCTAssertEqual(store.photoListPatchCount, patches, "not patched")
        #endif
        assertListsAsAFullSort(store, setup.context, "after a second row with one id")
    }
}
