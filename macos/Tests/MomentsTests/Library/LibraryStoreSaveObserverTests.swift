import Foundation
import SwiftData
import XCTest
@testable import Moments

/// A save on another thread never waits for the main thread. The store's
/// save observer used to be registered on the main queue, so `save()` on a
/// background context waited inside until the main thread had run it: while
/// the main thread was held up (a long job, for example), every import,
/// face-scan and place-name save stood still, holding its context.
/// Synthetic photos, in-memory stores only.
@MainActor
final class LibraryStoreSaveObserverTests: XCTestCase {
    /// Kept for the length of a test, so its main context stays valid.
    private var container: ModelContainer?

    private func makeStore() throws -> (container: ModelContainer, store: LibraryStore) {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let store: LibraryStore = LibraryStore()
        store.start(context: container.mainContext)
        return (container, store)
    }

    /// Lets the main queue run until `condition` holds, or `timeout` passes.
    private func spin(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }

    /// The main thread is held (a semaphore wait) while another thread
    /// saves: the save ends anyway, and the store takes it in once the main
    /// thread is free.
    func testABackgroundSaveEndsWhileTheMainThreadIsHeld() throws {
        let setup = try makeStore()
        let container: ModelContainer = setup.container
        let store: LibraryStore = setup.store
        XCTAssertNil(store.itemsByID["saved-elsewhere"])

        let saved: DispatchSemaphore = DispatchSemaphore(value: 0)
        let outcome: SaveOutcome = SaveOutcome()
        DispatchQueue.global(qos: .userInitiated).async {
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
        let taken: Bool = spin(timeout: 10) { () -> Bool in store.itemsByID["saved-elsewhere"] != nil }
        XCTAssertTrue(taken, "the store took the background save in")
    }

    /// A save made on the main thread is taken in inside `save()`, as before.
    func testASaveOnTheMainThreadIsTakenInAtOnce() throws {
        let setup = try makeStore()
        let store: LibraryStore = setup.store
        let before: Int = store.writtenTextRevision
        setup.container.mainContext.insert(CollectionMemory(scope: .day, scopeKey: "2023-11-14", text: "Synthetic day"))
        try setup.container.mainContext.save()
        XCTAssertNotEqual(store.writtenTextRevision, before, "noted before save() returned")
    }

    /// A background save, then back on the main actor: the store has noted
    /// it already, because its note was queued on the main queue first.
    func testABackgroundSaveIsNotedBeforeTheMainActorResumes() async throws {
        let setup = try makeStore()
        let container: ModelContainer = setup.container
        let store: LibraryStore = setup.store
        let before: Int = store.writtenTextRevision
        try await Task.detached(priority: .userInitiated) { () throws -> Void in
            let context: ModelContext = ModelContext(container)
            context.insert(CollectionMemory(scope: .day, scopeKey: "2023-11-15", text: "Synthetic day"))
            try context.save()
        }.value
        XCTAssertNotEqual(store.writtenTextRevision, before, "noted before the main actor resumed")
    }

    /// Saves of another container (each test builds its own), from the main
    /// thread and from another thread, are not taken in; a save of the
    /// store's own container after them is.
    func testASaveOfAnotherContainerIsNotTakenIn() throws {
        let setup = try makeStore()
        let container: ModelContainer = setup.container
        let store: LibraryStore = setup.store
        let writtenBefore: Int = store.writtenTextRevision

        let other: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        other.mainContext.insert(MediaItem(id: "other-main", captureDate: Date(timeIntervalSince1970: 1_700_000_000)))
        other.mainContext.insert(CollectionMemory(scope: .day, scopeKey: "2023-11-14", text: "Elsewhere"))
        try other.mainContext.save()
        let saved: DispatchSemaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let foreign: ModelContext = ModelContext(other)
            foreign.insert(MediaItem(id: "other-background", captureDate: Date(timeIntervalSince1970: 1_700_000_060)))
            try? foreign.save()
            // Then one of the store's own container, taken in after them.
            let own: ModelContext = ModelContext(container)
            own.insert(MediaItem(id: "own-background", captureDate: Date(timeIntervalSince1970: 1_700_000_120)))
            try? own.save()
            saved.signal()
        }
        XCTAssertEqual(saved.wait(timeout: .now() + 10), .success)
        let taken: Bool = spin(timeout: 10) { () -> Bool in store.itemsByID["own-background"] != nil }
        XCTAssertTrue(taken, "the store's own save is taken in")

        XCTAssertNil(store.itemsByID["other-main"])
        XCTAssertNil(store.itemsByID["other-background"])
        XCTAssertEqual(store.writtenTextRevision, writtenBefore, "another container's memory moved nothing")
    }
}

/// Written by the saving thread, read after it signalled.
private final class SaveOutcome: @unchecked Sendable {
    var failed = false
}
