import Foundation
import SwiftData
import XCTest
@testable import Moments

/// The photo replica gives the search the same values the models give, read
/// off the main thread, follows every save, and never answers for a photo
/// it has not read since the photo changed. Synthetic data, in-memory
/// stores only.
@MainActor
final class PhotoReplicaTests: XCTestCase {
    private let base: Date = Date(timeIntervalSince1970: 1_715_947_200)
    /// Kept for the length of a test, so its main context stays valid.
    private var container: ModelContainer?
    private var wasEnabled: Bool = false

    override func setUp() async throws {
        wasEnabled = PhotoReplica.isEnabled
        PhotoReplica.isEnabled = true
        LibrarySearchIndex.reset()
    }

    override func tearDown() async throws {
        PhotoReplica.isEnabled = wasEnabled
        LibrarySearchIndex.reset()
        container = nil
    }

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

    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Every case the names and days have rules for: a named city, an area
    /// under it, a spot with only a placeholder name under the area, a
    /// renamed place, a photo's own override (and another person's, which
    /// does not count), a blank override, a corrected date, a recorded local
    /// day, a trip relation that differs from the stored trip id, no place.
    @discardableResult
    private func makeLibrary(context: ModelContext, count: Int = 240) throws -> [MediaItem] {
        let city: Place = Place(id: "place-city", name: "Synthetic City", kind: .city)
        let area: Place = Place(id: "place-area", name: "Unknown area", kind: .area, parent: city)
        let spot: Place = Place(id: "place-spot-0a1b2c", name: "Spot 0a1b2c", kind: .spot, parent: area)
        let renamed: Place = Place(id: "place-renamed", name: "Synthetic Old Name", kind: .area, parent: city)
        let harbour: Place = Place(id: "place-harbour", name: "Synthetic Harbour", kind: .city)
        for place in [city, area, spot, renamed, harbour] { context.insert(place) }
        context.insert(PlaceOverride(nameOverride: "Synthetic New Name", place: renamed))
        let tripA: Trip = Trip(id: "trip-a", name: "Synthetic Trip A")
        let tripB: Trip = Trip(id: "trip-b", name: "Synthetic Trip B")
        context.insert(tripA)
        context.insert(tripB)
        let places: [Place?] = [city, area, spot, renamed, harbour, nil]
        var photos: [MediaItem] = []
        for index in 0..<count {
            let photo: MediaItem = MediaItem(
                id: "photo-\(index)",
                captureDate: base.addingTimeInterval(Double(index) * 3_600 * 7),
                tripID: index % 5 == 0 ? tripA.id : nil,
                localDayKey: index % 3 == 0 ? "2024-05-\(10 + index % 9)" : nil,
                userCorrectedCaptureDateUTC: index % 11 == 0 ? base.addingTimeInterval(-86_400 * 40) : nil
            )
            context.insert(photo)
            photo.place = places[index % places.count]
            if index % 5 == 0 { photo.trip = index % 10 == 0 ? tripA : tripB }
            if index % 7 == 0 {
                context.insert(PlaceOverride(mediaID: photo.id, nameOverride: index % 14 == 0 ? "Synthetic Corner \(index)" : "   ", mediaItem: photo))
            }
            if index % 13 == 0 {
                context.insert(PlaceOverride(mediaID: photo.id, accountID: "synthetic-partner", nameOverride: "Theirs", mediaItem: photo))
            }
            photos.append(photo)
        }
        try context.save()
        return photos
    }

    private func assertRecordsMatchModels(_ store: LibraryStore, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for photo in store.items {
            guard let record = store.photoReplica.record(for: photo.id) else {
                XCTFail("\(label): no record for \(photo.id)", file: file, line: line)
                continue
            }
            XCTAssertEqual(record.effectivePlaceName, photo.effectivePlaceName, "\(label): \(photo.id)", file: file, line: line)
            XCTAssertEqual(record.displayPlaceName, photo.displayPlaceName, "\(label): \(photo.id)", file: file, line: line)
            XCTAssertEqual(record.namedPlace, photo.namedPlace, "\(label): \(photo.id)", file: file, line: line)
            XCTAssertEqual(record.dayKey, PhotoNoteDay.key(for: photo), "\(label): \(photo.id)", file: file, line: line)
            XCTAssertTrue(LibrarySearchIndex.fieldsMatch(photo, record, calendar: calendar), "\(label): \(photo.id)", file: file, line: line)
        }
    }

    func testRecordsGiveWhatTheModelsGive() async throws {
        let context: ModelContext = try makeContext()
        try makeLibrary(context: context)
        let store: LibraryStore = makeStore(context: context)

        let ready: Bool = await waitUntil { () -> Bool in store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the first full read never came in")
        assertRecordsMatchModels(store, "after the first read")
    }

    /// A renamed place, a new and a removed override, a moved photo and a
    /// deleted one each reach the records, without a full read.
    func testEverySaveReachesTheRecords() async throws {
        let context: ModelContext = try makeContext()
        let photos: [MediaItem] = try makeLibrary(context: context, count: 60)
        let store: LibraryStore = makeStore(context: context)
        var ready: Bool = await waitUntil { () -> Bool in store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        #if DEBUG
        let fullReads: Int = store.photoReplica.fullReads
        #endif

        let city: Place = try XCTUnwrap(try context.fetch(FetchDescriptor<Place>(predicate: #Predicate<Place> { $0.id == "place-city" })).first)
        city.name = "Synthetic City, renamed"
        try context.save()
        ready = await waitUntil { () -> Bool in store.photoReplica.record(for: "photo-6")?.effectivePlaceName == "Synthetic City, renamed" }
        XCTAssertTrue(ready, "a renamed place must reach its photos")
        assertRecordsMatchModels(store, "after a place rename")

        let plain: MediaItem = photos[4]
        context.insert(PlaceOverride(mediaID: plain.id, nameOverride: "Synthetic Bench", mediaItem: plain))
        try context.save()
        ready = await waitUntil { () -> Bool in store.photoReplica.record(for: plain.id)?.effectivePlaceName == "Synthetic Bench" }
        XCTAssertTrue(ready, "a new override must reach its photo")
        assertRecordsMatchModels(store, "after a new override")

        let overridden: MediaItem = photos[14]
        for override in overridden.placeOverrides { context.delete(override) }
        try context.save()
        ready = await waitUntil { () -> Bool in
            store.photoReplica.isCurrent && store.photoReplica.record(for: overridden.id)?.overrideRows.isEmpty == true
        }
        XCTAssertTrue(ready, "a removed override must reach its photo")
        assertRecordsMatchModels(store, "after a removed override")

        let harbour: Place = try XCTUnwrap(try context.fetch(FetchDescriptor<Place>(predicate: #Predicate<Place> { $0.id == "place-harbour" })).first)
        context.insert(PlaceOverride(nameOverride: "Synthetic Harbour, as we call it", place: harbour))
        try context.save()
        ready = await waitUntil { () -> Bool in store.photoReplica.record(for: "photo-10")?.namedPlace == "Synthetic Harbour, as we call it" }
        XCTAssertTrue(ready, "a place's own override must reach the photos under it")
        assertRecordsMatchModels(store, "after a place's own override")

        photos[2].place = harbour
        photos[2].userCorrectedCaptureDateUTC = base.addingTimeInterval(86_400 * 3)
        try context.save()
        ready = await waitUntil { () -> Bool in store.photoReplica.record(for: photos[2].id)?.dateWasCorrected == true }
        XCTAssertTrue(ready, "a moved and redated photo must be read again")
        assertRecordsMatchModels(store, "after a moved photo")

        let gone: String = photos[3].id
        context.delete(photos[3])
        try context.save()
        ready = await waitUntil { () -> Bool in store.photoReplica.isCurrent && store.photoReplica.record(for: gone) == nil }
        XCTAssertTrue(ready, "a deleted photo leaves the records")
        #if DEBUG
        XCTAssertEqual(store.photoReplica.fullReads, fullReads, "saves are read row by row, not by a full read")
        #endif
    }

    /// Between a save and its read, the photo is answered with nil, so the
    /// search reads the model: never an older value.
    func testAPhotoWaitingToBeReadIsNotAnswered() async throws {
        let context: ModelContext = try makeContext()
        let photos: [MediaItem] = try makeLibrary(context: context, count: 20)
        let store: LibraryStore = makeStore(context: context)
        let ready: Bool = await waitUntil { () -> Bool in store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        XCTAssertNotNil(store.photoReplica.record(for: photos[1].id))

        var changes: SavedChanges = SavedChanges()
        changes.updated = [photos[1].persistentModelID]
        changes.isKnown = true
        store.photoReplica.noteSave(changes)

        XCTAssertNil(store.photoReplica.record(for: photos[1].id), "a photo waiting to be read again is not answered")
        XCTAssertNotNil(store.photoReplica.record(for: photos[2].id), "the others still are")
        let readAgain: Bool = await waitUntil { () -> Bool in store.photoReplica.record(for: photos[1].id) != nil }
        XCTAssertTrue(readAgain)

        var unknown: SavedChanges = SavedChanges()
        unknown.isKnown = false
        store.photoReplica.noteSave(unknown)
        XCTAssertNil(store.photoReplica.record(for: photos[2].id), "after a save that said nothing, no photo is answered until all are read")
    }

    /// The search reads its photos from the records once they are in, and
    /// finds exactly what it finds from the models.
    func testTheSearchFindsTheSameFromTheRecords() async throws {
        let context: ModelContext = try makeContext()
        try makeLibrary(context: context, count: 120)
        let store: LibraryStore = makeStore(context: context)
        let ready: Bool = await waitUntil { () -> Bool in store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        // The same library through a store whose replica is off: the search
        // reads the models there, as before.
        PhotoReplica.isEnabled = false
        let modelStore: LibraryStore = makeStore(context: context)
        PhotoReplica.isEnabled = true

        let queries: [String] = ["synthetic", "corner", "harbour", "new name", "2024-05", "May 2024", "theirs", "city", "trip a", "Synthetic Trip B"]
        for query in queries {
            LibrarySearchIndex.reset()
            let fromRecords: Set<String>? = LibrarySearchIndex.matchingIDs(
                query: query, store: store, people: [], personIndex: [:], context: context, calendar: calendar
            )
            #if DEBUG
            LibrarySearchIndex.finishReading()
            XCTAssertEqual(LibrarySearchIndex.photosFromReplica, LibrarySearchIndex.photosRead, "\(query): every photo read from the records")
            #endif
            let afterRecords: Set<String>? = LibrarySearchIndex.matchingIDs(
                query: query, store: store, people: [], personIndex: [:], context: context, calendar: calendar
            )

            LibrarySearchIndex.reset()
            _ = LibrarySearchIndex.matchingIDs(query: query, store: modelStore, people: [], personIndex: [:], context: context, calendar: calendar)
            #if DEBUG
            LibrarySearchIndex.finishReading()
            XCTAssertEqual(LibrarySearchIndex.photosFromReplica, 0, "\(query): no photo read from records with the replica off")
            #endif
            let afterModels: Set<String>? = LibrarySearchIndex.matchingIDs(
                query: query, store: modelStore, people: [], personIndex: [:], context: context, calendar: calendar
            )
            XCTAssertEqual(afterRecords, afterModels, "\(query): the same photos from the records as from the models")
            XCTAssertNotNil(fromRecords, query)

            // And what the Library shows matches its own word search, except
            // where the index also knows a photo's stored chapter (one that
            // differs from its chapter relation), which that search does not
            // read: a difference from before the replica.
            if !query.lowercased().contains("trip") {
                let criteria: LibraryFilterCriteria = LibraryFilterCriteria(searchText: query)
                let old: Set<String> = Set(LibraryFilterEngine.filteredItems(store.items, by: criteria, calendar: calendar).map(\.id))
                let shown: Set<String> = Set(LibraryFilterEngine.filteredItems(store.items, by: criteria, calendar: calendar, searchMatches: afterRecords).map(\.id))
                XCTAssertEqual(shown, old, query)
            }
        }
    }

    /// The change log holds at most so many ids: asked from before what it
    /// let go, it says anything may have changed.
    func testTheChangeLogLetsGoPastItsLimit() async throws {
        let context: ModelContext = try makeContext()
        let photos: [MediaItem] = try makeLibrary(context: context, count: 30)
        let store: LibraryStore = makeStore(context: context)
        let replica: PhotoReplica = store.photoReplica
        var ready: Bool = await waitUntil { () -> Bool in replica.isCurrent }
        XCTAssertTrue(ready)
        let limit: Int = PhotoReplica.changeLogLimit
        PhotoReplica.changeLogLimit = 3
        defer { PhotoReplica.changeLogLimit = limit }

        let from: Int = replica.generation
        var middle: Int = from
        for index in 1...4 {
            let corrected: Date = base.addingTimeInterval(Double(index) * 86_400 * 3)
            photos[index].userCorrectedCaptureDateUTC = corrected
            try context.save()
            let id: String = photos[index].id
            ready = await waitUntil { () -> Bool in replica.isCurrent && replica.record(for: id)?.effectiveCaptureDate == corrected }
            XCTAssertTrue(ready, "photo \(index) reached the records")
            if index == 2 {
                XCTAssertEqual(replica.changedIDs(since: from), [photos[1].id, photos[2].id], "within the limit")
                middle = replica.generation
            }
        }
        XCTAssertNil(replica.changedIDs(since: from), "past the limit, anything may have changed")
        XCTAssertEqual(replica.changedIDs(since: middle), [photos[3].id, photos[4].id], "what is still kept is answered")
    }

    #if DEBUG
    /// A save from another context on another thread (as an import or the
    /// face scan makes) while a read is held reaches the records, and the
    /// photo is not answered from then until its new record is in.
    func testASaveFromAnotherContextDuringAReadReachesTheRecords() async throws {
        let context: ModelContext = try makeContext()
        let photos: [MediaItem] = try makeLibrary(context: context, count: 30)
        let store: LibraryStore = makeStore(context: context)
        let replica: PhotoReplica = store.photoReplica
        var ready: Bool = await waitUntil { () -> Bool in replica.isCurrent }
        XCTAssertTrue(ready)

        replica.holdsReads = true
        let held: Int = replica.heldReads
        photos[3].userCorrectedCaptureDateUTC = base.addingTimeInterval(86_400 * 2)
        try context.save()
        ready = await waitUntil { () -> Bool in replica.heldReads > held }
        XCTAssertTrue(ready, "the first read must be held")

        let container: ModelContainer = context.container
        let id: String = photos[4].id
        let corrected: Date = base.addingTimeInterval(-86_400 * 9)
        try await Task.detached { () throws -> Void in
            let background: ModelContext = ModelContext(container)
            let descriptor: FetchDescriptor<MediaItem> = FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == id })
            guard let photo = try background.fetch(descriptor).first else { return }
            photo.userCorrectedCaptureDateUTC = corrected
            try background.save()
        }.value
        ready = await waitUntil { () -> Bool in replica.record(for: id) == nil }
        XCTAssertTrue(ready, "once the save is noted, the photo is not answered while its read waits")
        replica.holdsReads = false

        ready = await waitUntil { () -> Bool in replica.isCurrent && replica.record(for: id)?.effectiveCaptureDate == corrected }
        XCTAssertTrue(ready, "the other context's save must reach the records")
        XCTAssertNotNil(replica.record(for: photos[3].id))
    }

    /// A new override on a place with more photos under it than a partial
    /// read takes: they are read in one full read, with the new name.
    func testANewOverrideOnABigPlaceIsReadAsAWhole() async throws {
        let context: ModelContext = try makeContext()
        try makeLibrary(context: context, count: 60)
        let store: LibraryStore = makeStore(context: context)
        let replica: PhotoReplica = store.photoReplica
        var ready: Bool = await waitUntil { () -> Bool in replica.isCurrent }
        XCTAssertTrue(ready)
        let threshold: Int = PhotoReplica.fullReadThreshold
        PhotoReplica.fullReadThreshold = 5
        defer { PhotoReplica.fullReadThreshold = threshold }
        let fullReads: Int = replica.fullReads

        let harbour: Place = try XCTUnwrap(try context.fetch(FetchDescriptor<Place>(predicate: #Predicate<Place> { $0.id == "place-harbour" })).first)
        context.insert(PlaceOverride(nameOverride: "Synthetic Harbour, as we call it", place: harbour))
        try context.save()
        ready = await waitUntil { () -> Bool in
            replica.isCurrent && replica.record(for: "photo-4")?.displayPlaceName == "Synthetic Harbour, as we call it"
        }
        XCTAssertTrue(ready, "the override must reach the photos under the place")
        XCTAssertGreaterThan(replica.fullReads, fullReads, "more photos than a partial read takes are read as a whole")
        assertRecordsMatchModels(store, "after a big place's override")
    }

    /// A place renamed while a photo just moved to it is being read: the
    /// read may hold the old name, and the old links did not tie the photo
    /// to that place, so the photo must be read once more after it.
    func testAPlaceSavedWhileAMovedPhotoIsReadReachesIt() async throws {
        let context: ModelContext = try makeContext()
        let photos: [MediaItem] = try makeLibrary(context: context, count: 30)
        let store: LibraryStore = makeStore(context: context)
        var ready: Bool = await waitUntil { () -> Bool in store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        let harbour: Place = try XCTUnwrap(try context.fetch(FetchDescriptor<Place>(predicate: #Predicate<Place> { $0.id == "place-harbour" })).first)

        store.photoReplica.holdsReads = true
        let held: Int = store.photoReplica.heldReads
        photos[2].place = harbour
        try context.save()
        ready = await waitUntil { () -> Bool in store.photoReplica.heldReads > held }
        XCTAssertTrue(ready, "the moved photo's read must be held")
        harbour.name = "Synthetic Harbour, renamed"
        try context.save()
        store.photoReplica.holdsReads = false

        ready = await waitUntil { () -> Bool in
            store.photoReplica.isCurrent && store.photoReplica.record(for: photos[2].id)?.effectivePlaceName == "Synthetic Harbour, renamed"
        }
        XCTAssertTrue(ready, "the rename must reach the photo that moved there during the read")
        assertRecordsMatchModels(store, "after a rename during a read")
    }

    /// A full read started because many photos changed answers every
    /// other photo while it runs, and afterwards says which photos it
    /// changed, so the search reads only those again.
    func testAFullReadForManyChangesStillAnswersTheOthers() async throws {
        let context: ModelContext = try makeContext()
        let photos: [MediaItem] = try makeLibrary(context: context, count: 60)
        let store: LibraryStore = makeStore(context: context)
        var ready: Bool = await waitUntil { () -> Bool in store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        let threshold: Int = PhotoReplica.fullReadThreshold
        PhotoReplica.fullReadThreshold = 5
        defer { PhotoReplica.fullReadThreshold = threshold }
        let fullReads: Int = store.photoReplica.fullReads
        let from: Int = store.photoReplica.generation

        store.photoReplica.holdsReads = true
        let held: Int = store.photoReplica.heldReads
        let changed: [MediaItem] = Array(photos[20..<30])
        for photo in changed { photo.userCorrectedCaptureDateUTC = base.addingTimeInterval(-86_400 * 400) }
        try context.save()
        ready = await waitUntil { () -> Bool in store.photoReplica.heldReads > held }
        XCTAssertTrue(ready, "the read must be held")
        for photo in changed { XCTAssertNil(store.photoReplica.record(for: photo.id), "a changed photo waits for the read") }
        XCTAssertNotNil(store.photoReplica.record(for: photos[1].id), "an unchanged photo is still answered during the full read")
        store.photoReplica.holdsReads = false

        ready = await waitUntil { () -> Bool in store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        XCTAssertEqual(store.photoReplica.fullReads, fullReads + 1)
        XCTAssertEqual(store.photoReplica.changedIDs(since: from), Set(changed.map(\.id)), "the full read says which photos it changed")
        assertRecordsMatchModels(store, "after a full read for many changes")

        // A save that says nothing: no photo is answered until the read is in,
        // and the read finds nothing changed.
        let before: Int = store.photoReplica.generation
        store.photoReplica.noteUnknownSave()
        XCTAssertNil(store.photoReplica.record(for: photos[1].id))
        ready = await waitUntil { () -> Bool in store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        XCTAssertEqual(store.photoReplica.changedIDs(since: before), [], "nothing changed")
        XCTAssertNotNil(store.photoReplica.record(for: photos[1].id))
    }

    /// A place renamed and a place's own override added while the first
    /// full read is in flight reach every photo under them.
    func testSavesDuringTheFirstFullReadReachTheRecords() async throws {
        let context: ModelContext = try makeContext()
        try makeLibrary(context: context, count: 60)
        PhotoReplica.isEnabled = true
        let store: LibraryStore = LibraryStore()
        store.photoReplica.holdsReads = true
        store.start(context: context)
        var ready: Bool = await waitUntil { () -> Bool in store.photoReplica.heldReads > 0 }
        XCTAssertTrue(ready, "the first full read must be held")

        let harbour: Place = try XCTUnwrap(try context.fetch(FetchDescriptor<Place>(predicate: #Predicate<Place> { $0.id == "place-harbour" })).first)
        harbour.name = "Synthetic Harbour, renamed"
        let city: Place = try XCTUnwrap(try context.fetch(FetchDescriptor<Place>(predicate: #Predicate<Place> { $0.id == "place-city" })).first)
        context.insert(PlaceOverride(nameOverride: "Synthetic City, as we call it", place: city))
        try context.save()
        store.photoReplica.holdsReads = false

        ready = await waitUntil { () -> Bool in
            store.photoReplica.isCurrent
                && store.photoReplica.record(for: "photo-10")?.effectivePlaceName == "Synthetic Harbour, renamed"
        }
        XCTAssertTrue(ready, "saves during the first read must reach the records")
        assertRecordsMatchModels(store, "after saves during the first read")
    }
    #endif
}
