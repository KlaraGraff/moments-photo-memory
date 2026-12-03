import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// Sharing's kept copy of the library: after the first whole read, a save in
/// another context is read back row by row, and the copy always equals a
/// fresh whole read. Synthetic data and in-memory stores only.
@MainActor
final class SyncLibrarySnapshotTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    /// Held for the whole test: a ModelContext whose container is released crashes.
    private var container: ModelContainer?

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    func testSavesInAnotherContextAreReadAgainRowByRow() throws {
        let (main, syncContext) = try makeContexts()
        let item = try seed(main)
        let snapshot = SyncLibrarySnapshot()
        try assertMatchesWholeRead(snapshot, syncContext)
        XCTAssertEqual(snapshot.wholeReads, 1)

        // A memory written: the case the copy is for.
        let memory = Memory(id: "mem-new", text: "New synthetic words", authorAccountID: SyncAccountMap.localAlias, createdAt: t0, updatedAt: t0, mediaItem: item)
        try save(main, into: snapshot) { main.insert(memory) }
        try assertMatchesWholeRead(snapshot, syncContext)

        // The same memory edited: the sync context read it before, and must
        // not hand back the old words.
        try save(main, into: snapshot) {
            memory.text = "Edited synthetic words"
            memory.updatedAt = self.t0.addingTimeInterval(60)
        }
        try assertMatchesWholeRead(snapshot, syncContext)

        // A favorite, a photo moved to a new trip, a comment deleted.
        try save(main, into: snapshot) {
            main.insert(Favorite(isFavorite: true, changedAt: self.t0, mediaItem: item))
        }
        try assertMatchesWholeRead(snapshot, syncContext)
        try save(main, into: snapshot) {
            let trip = Trip(id: "t2", name: "Second synthetic trip", startDate: self.t0, endDate: self.t0.addingTimeInterval(86_400), updatedAt: self.t0)
            main.insert(trip)
            item.trip = trip
            item.updatedAt = self.t0.addingTimeInterval(120)
        }
        try assertMatchesWholeRead(snapshot, syncContext)
        let comments: [Comment] = try main.fetch(FetchDescriptor<Comment>())
        try save(main, into: snapshot) {
            for comment in comments { main.delete(comment) }
        }
        try assertMatchesWholeRead(snapshot, syncContext)

        XCTAssertEqual(snapshot.wholeReads, 1, "Each of these saves names its rows: no whole read")
        XCTAssertGreaterThan(snapshot.rowsReread, 0)
    }

    func testDeletingAPhotoOrATagMatchesAWholeRead() throws {
        let (main, syncContext) = try makeContexts()
        let item = try seed(main)
        let snapshot = SyncLibrarySnapshot()
        try assertMatchesWholeRead(snapshot, syncContext)
        // The photo's memory, tag link and the like go with it (or lose
        // their link): every row that changed is named by the save.
        try save(main, into: snapshot) { main.delete(item) }
        try assertMatchesWholeRead(snapshot, syncContext)
        let tags: [Tag] = try main.fetch(FetchDescriptor<Tag>())
        try save(main, into: snapshot) {
            for tag in tags { main.delete(tag) }
        }
        try assertMatchesWholeRead(snapshot, syncContext)
        XCTAssertEqual(snapshot.wholeReads, 1)
    }

    func testTheOrderIsTheSameFromPassToPass() throws {
        let (main, syncContext) = try makeContexts()
        _ = try seed(main)
        // Two places sharing an id: the scope keeps the first, so it must be
        // the same one each time.
        main.insert(Place(id: "p-spot", name: "Synthetic Spot twin", kind: .spot, latitude: 0.02, longitude: 0.03, updatedAt: t0))
        try main.save()
        let snapshot = SyncLibrarySnapshot()
        let first: [String] = try snapshot.read(in: syncContext).records.map(\.digest)
        snapshot.invalidate()
        let second: [String] = try snapshot.read(in: syncContext).records.map(\.digest)
        XCTAssertEqual(first, second)
    }

    func testDeletingATripOrAnUnknownSaveReadsWhole() throws {
        let (main, syncContext) = try makeContexts()
        _ = try seed(main)
        let snapshot = SyncLibrarySnapshot()
        try assertMatchesWholeRead(snapshot, syncContext)

        let trips: [Trip] = try main.fetch(FetchDescriptor<Trip>())
        try save(main, into: snapshot) {
            for trip in trips { main.delete(trip) }
        }
        try assertMatchesWholeRead(snapshot, syncContext)
        XCTAssertEqual(snapshot.wholeReads, 2, "A deleted trip can change photos the save does not name")

        snapshot.note(.unknown)
        try assertMatchesWholeRead(snapshot, syncContext)
        XCTAssertEqual(snapshot.wholeReads, 3)

        snapshot.invalidate()
        try assertMatchesWholeRead(snapshot, syncContext)
        XCTAssertEqual(snapshot.wholeReads, 4)
    }

    func testNothingNotedReadsNothing() throws {
        let (main, syncContext) = try makeContexts()
        _ = try seed(main)
        let snapshot = SyncLibrarySnapshot()
        _ = try snapshot.read(in: syncContext)
        let again = try snapshot.read(in: syncContext)
        XCTAssertFalse(again.wasWhole)
        XCTAssertEqual(snapshot.wholeReads, 1)
        XCTAssertEqual(snapshot.rowsReread, 0)
    }

    func testChangesMergeLaterOverEarlier() throws {
        let (main, _) = try makeContexts()
        let item = try seed(main)
        let id: PersistentIdentifier = item.persistentModelID
        var changes = SyncLocalChanges(saved: [id])
        changes.merge(SyncLocalChanges(deleted: [id]))
        XCTAssertTrue(changes.saved.isEmpty)
        XCTAssertEqual(changes.deleted, [id])
        changes.merge(.unknown)
        XCTAssertFalse(changes.isKnown)
        XCTAssertFalse(changes.isEmpty)
        changes.merge(SyncLocalChanges(saved: [id]))
        XCTAssertFalse(changes.isKnown, "Once unknown, a merged batch stays unknown")
    }

    func testTheSaveFilterListsOnlySyncedRows() throws {
        let (main, _) = try makeContexts()
        let item = try seed(main)
        let captured = Captured()
        let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: main, queue: nil) { note in
            captured.userInfo = note.userInfo
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        main.insert(FaceObservation(id: "f1", mediaID: "m1", rect: (0.1, 0.1, 0.2, 0.2), embedding: Data(), cropData: Data(), quality: 1))
        item.title = "Renamed"
        try main.save()
        let changes: SyncLocalChanges = SyncSaveFilter.changes(in: captured.userInfo)
        XCTAssertTrue(changes.isKnown)
        XCTAssertEqual(changes.saved, [item.persistentModelID])
        XCTAssertTrue(changes.deleted.isEmpty)
        XCTAssertFalse(SyncSaveFilter.changes(in: nil).isKnown)
        XCTAssertFalse(SyncSaveFilter.changes(in: ["invalidatedAll": [String]()]).isKnown)
    }

    // MARK: Helpers

    private func makeContexts() throws -> (ModelContext, ModelContext) {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let syncContext = ModelContext(container)
        syncContext.autosaveEnabled = false
        return (container.mainContext, syncContext)
    }

    @discardableResult
    private func seed(_ context: ModelContext) throws -> MediaItem {
        let city = Place(id: "p-city", name: "Synthetic City", kind: .city, latitude: 0.01, longitude: 0.02, updatedAt: t0)
        let spot = Place(id: "p-spot", name: "Synthetic Spot", kind: .spot, latitude: 0.011, longitude: 0.021, parent: city, updatedAt: t0)
        let trip = Trip(id: "t1", name: "Synthetic trip", startDate: t0, endDate: t0.addingTimeInterval(86_400), updatedAt: t0)
        let item = MediaItem(
            id: "m1", captureDate: t0, latitude: 0.011, longitude: 0.021, width: 4000, height: 3000,
            title: "Synthetic photo", place: spot, trip: trip, updatedAt: t0, localDayKey: "2023-11-14"
        )
        let other = MediaItem(id: "m2", captureDate: t0.addingTimeInterval(60), place: spot, trip: trip, updatedAt: t0)
        let memory = Memory(id: "mem1", text: "Synthetic words", authorAccountID: SyncAccountMap.localAlias, createdAt: t0, updatedAt: t0, mediaItem: item)
        let comment = Comment(id: "c1", memoryID: "mem1", text: "Synthetic comment", createdAt: t0, updatedAt: t0)
        let tag = Tag(id: "tg1", displayName: "Beach", updatedAt: t0)
        let join = MediaTag(id: "m1:tg1", updatedAt: t0, mediaItem: item, tag: tag)
        for model in [city, spot] as [Place] { context.insert(model) }
        context.insert(trip)
        context.insert(item)
        context.insert(other)
        context.insert(memory)
        context.insert(comment)
        context.insert(tag)
        context.insert(join)
        try context.save()
        return item
    }

    /// Makes a change in `context`, saves, and notes the save's rows the way
    /// `SharingController` hands them on.
    private func save(_ context: ModelContext, into snapshot: SyncLibrarySnapshot, _ change: () -> Void) throws {
        let captured = Captured()
        let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: nil) { note in
            captured.userInfo = note.userInfo
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        change()
        try context.save()
        let changes: SyncLocalChanges = SyncSaveFilter.changes(in: captured.userInfo)
        XCTAssertTrue(changes.isKnown, "The save should list its rows")
        snapshot.note(changes)
    }

    private func assertMatchesWholeRead(_ snapshot: SyncLibrarySnapshot, _ context: ModelContext, file: StaticString = #filePath, line: UInt = #line) throws {
        let kept: [SyncRecord] = try snapshot.read(in: context).records
        // A context of its own, so nothing it read earlier can be reused.
        guard let container else { return XCTFail("no container", file: file, line: line) }
        let fresh: [SyncRecord] = try SyncModelCoding.allRecords(in: ModelContext(container))
        let keptDigests: [String] = kept.map { (record: SyncRecord) -> String in record.digest }.sorted()
        let freshDigests: [String] = fresh.map { (record: SyncRecord) -> String in record.digest }.sorted()
        XCTAssertEqual(keptDigests, freshDigests, "The kept copy differs from a whole read", file: file, line: line)
        XCTAssertEqual(kept.count, fresh.count, file: file, line: line)
    }
}

/// The save is posted on this thread, before `save()` returns.
private final class Captured: @unchecked Sendable {
    var userInfo: [AnyHashable: Any]?
}
