import Foundation
import SwiftData
import XCTest
@testable import Moments

/// A save on another thread never waits for the main thread. The store's
/// save observer used to be registered on the main queue, so `save()` on a
/// background context waited inside until the main thread had run it: while
/// the main thread was held up (a long job, or MapKit waiting on its own
/// render queue), every import, face-scan and place-name save stood still,
/// holding its context. Synthetic photos, in-memory stores only.
@MainActor
final class LibraryStoreSaveObserverTests: XCTestCase {
    /// Kept for the length of a test, so its main context stays valid.
    private var container: ModelContainer?

    /// The main thread is held (a semaphore wait) while another thread
    /// saves: the save ends anyway, and the store takes it in once the main
    /// thread is free.
    func testABackgroundSaveEndsWhileTheMainThreadIsHeld() throws {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let store: LibraryStore = LibraryStore()
        store.start(context: container.mainContext)
        XCTAssertNil(store.itemsByID["saved-elsewhere"])

        let saved: DispatchSemaphore = DispatchSemaphore(value: 0)
        let outcome: SaveOutcome = SaveOutcome()
        DispatchQueue.global(qos: .utility).async {
            let context: ModelContext = ModelContext(container)
            context.insert(MediaItem(id: "saved-elsewhere", captureDate: Date(timeIntervalSince1970: 1_700_000_000)))
            do {
                try context.save()
            } catch {
                outcome.failed = true
            }
            saved.signal()
        }
        // Held here: nothing the main queue was given runs meanwhile.
        let ended: Bool = saved.wait(timeout: .now() + 10) == .success
        XCTAssertTrue(ended, "the background save waited for the main thread")
        XCTAssertFalse(outcome.failed)

        // Free again: the store takes the save in.
        let deadline: Date = Date().addingTimeInterval(10)
        while store.itemsByID["saved-elsewhere"] == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertNotNil(store.itemsByID["saved-elsewhere"], "the store took the background save in")
    }

    /// A save of another container (each test builds its own) is not taken
    /// in, from the main thread or from another thread.
    func testASaveOfAnotherContainerIsNotTakenIn() throws {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let store: LibraryStore = LibraryStore()
        store.start(context: container.mainContext)
        let refreshes: Int = store.refreshCount

        let other: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        other.mainContext.insert(MediaItem(id: "other-main", captureDate: Date(timeIntervalSince1970: 1_700_000_000)))
        try other.mainContext.save()
        let saved: DispatchSemaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            let context: ModelContext = ModelContext(other)
            context.insert(MediaItem(id: "other-background", captureDate: Date(timeIntervalSince1970: 1_700_000_060)))
            try? context.save()
            saved.signal()
        }
        XCTAssertEqual(saved.wait(timeout: .now() + 10), .success)
        RunLoop.main.run(until: Date().addingTimeInterval(1))

        XCTAssertNil(store.itemsByID["other-main"])
        XCTAssertNil(store.itemsByID["other-background"])
        XCTAssertEqual(store.refreshCount, refreshes, "nothing was applied")
    }
}

/// Written by the saving thread, read after it signalled.
private final class SaveOutcome: @unchecked Sendable {
    var failed = false
}
