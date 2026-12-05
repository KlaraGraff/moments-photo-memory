import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// New photo rows another context saved are registered from the photo
/// replica's records when it has read them, with a placeholder model each,
/// instead of a fetch of every new row's values on the main thread; the
/// store then lists exactly what a fresh full fetch lists. When the replica
/// has not read them, the rows are fetched as before. Synthetic data,
/// in-memory stores only.
@MainActor
final class LibraryStoreRecordsTests: XCTestCase {
    private let base: Date = Date(timeIntervalSince1970: 1_700_000_000)
    /// Kept for the length of a test, so its main context stays valid.
    private var container: ModelContainer?
    private var wasEnabled: Bool = false
    private var tookRecords: Bool = true

    override func setUp() async throws {
        wasEnabled = PhotoReplica.isEnabled
        tookRecords = LibraryStore.takesNewRowsFromRecords
        PhotoReplica.isEnabled = true
        LibraryStore.takesNewRowsFromRecords = true
    }

    override func tearDown() async throws {
        PhotoReplica.isEnabled = wasEnabled
        LibraryStore.takesNewRowsFromRecords = tookRecords
        container = nil
    }

    private func makeContext() throws -> ModelContext {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        return container.mainContext
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// A library to start from: a few photos, two places (one under the
    /// other) and a chapter.
    private func seed(_ context: ModelContext) throws {
        let city: Place = Place(id: "place-city", name: "Synthetic City", kind: .city)
        let area: Place = Place(id: "place-area", name: "Synthetic Area", kind: .area, parent: city)
        context.insert(city)
        context.insert(area)
        context.insert(Trip(id: "trip-a", name: "Synthetic Trip A"))
        for index in 0..<20 {
            context.insert(MediaItem(id: "old-\(index)", captureDate: base.addingTimeInterval(Double(index) * 600)))
        }
        try context.save()
    }

    /// An import's save from its own context: `count` photos with every
    /// field the store hashes and sorts by set in some of them, a trashed
    /// one, screenshots, a video, a photo with no date, two rows that share
    /// a string id, and favorites in the same save.
    private func importPhotos(_ count: Int, into container: ModelContainer, prefix: String = "new") throws {
        let other: ModelContext = ModelContext(container)
        let places: [Place] = try other.fetch(FetchDescriptor<Place>())
        let trips: [Trip] = try other.fetch(FetchDescriptor<Trip>())
        for index in 0..<count {
            let seconds: TimeInterval = Double(index) * 997 + 30
            let photo: MediaItem = MediaItem(
                id: index == 7 ? "\(prefix)-6" : "\(prefix)-\(index)",
                captureDate: index == 3 ? nil : base.addingTimeInterval(seconds),
                latitude: index % 4 == 0 ? 35 + Double(index) / 1_000 : nil,
                longitude: index % 4 == 0 ? 139 + Double(index) / 1_000 : nil,
                kind: index % 23 == 5 ? .video : .photo,
                isScreenshot: index % 9 == 4,
                tripID: index % 5 == 0 ? "trip-a" : nil,
                localDayKey: index % 3 == 0 ? "2023-11-\(10 + index % 9)" : nil,
                userCorrectedCaptureDateUTC: index % 11 == 1 ? base.addingTimeInterval(-86_400) : nil
            )
            other.insert(photo)
            if !places.isEmpty { photo.place = index % 6 == 0 ? nil : places[index % places.count] }
            if index % 5 == 0 { photo.trip = trips.first }
            if index % 2 == 0 { photo.perceptualHash = String(format: "%016llx", UInt64(index) &* 0x9E37_79B9_7F4A_7C15) }
            if index == 2 { photo.deletedAt = base.addingTimeInterval(9_000) }
            if index % 13 == 6 { photo.setFavorite(true, context: other) }
        }
        try other.save()
    }

    /// The store lists exactly what a fresh full fetch of the same context
    /// lists, and its models read the values saved.
    private func assertMatchesAFreshFetch(_ store: LibraryStore, _ context: ModelContext, file: StaticString = #filePath, line: UInt = #line) throws {
        let fresh: LibraryStore = LibraryStore()
        fresh.start(context: context)
        XCTAssertEqual(store.measures, fresh.measures, "signature", file: file, line: line)
        XCTAssertEqual(store.items.map(\.persistentModelID), fresh.items.map(\.persistentModelID), "live list", file: file, line: line)
        XCTAssertEqual(store.regularItems.map(\.persistentModelID), fresh.regularItems.map(\.persistentModelID), "regular list", file: file, line: line)
        XCTAssertEqual(store.screenshotItems.map(\.persistentModelID), fresh.screenshotItems.map(\.persistentModelID), "screenshots", file: file, line: line)
        XCTAssertEqual(store.deletedItems.map(\.persistentModelID), fresh.deletedItems.map(\.persistentModelID), "trash", file: file, line: line)
        XCTAssertEqual(store.stackFieldsKey, fresh.stackFieldsKey, "stack key", file: file, line: line)
        XCTAssertEqual(store.regularEffectiveDates(), fresh.regularEffectiveDates(), "effective dates", file: file, line: line)
        XCTAssertEqual(
            store.liveStackPhotos().map(\.id), fresh.liveStackPhotos().map(\.id), "stack photos", file: file, line: line
        )
        XCTAssertEqual(Set(store.itemsByID.keys), Set(fresh.itemsByID.keys), "ids", file: file, line: line)

        // The values saved, read in a context of their own.
        let reference: ModelContext = ModelContext(try XCTUnwrap(container))
        let saved: [MediaItem] = try reference.fetch(FetchDescriptor<MediaItem>())
        var byRow: [PersistentIdentifier: MediaItem] = [:]
        for photo in saved { byRow[photo.persistentModelID] = photo }
        for photo in store.items + store.deletedItems {
            let expected: MediaItem? = byRow[photo.persistentModelID]
            XCTAssertNotNil(expected, "\(photo.id) is not in the store", file: file, line: line)
            guard let expected else { continue }
            XCTAssertEqual(photo.id, expected.id, file: file, line: line)
            XCTAssertEqual(photo.effectiveCaptureDate, expected.effectiveCaptureDate, "date of \(photo.id)", file: file, line: line)
            XCTAssertEqual(photo.place?.id, expected.place?.id, "place of \(photo.id)", file: file, line: line)
            XCTAssertEqual(photo.isFavorite, expected.isFavorite, "favorite of \(photo.id)", file: file, line: line)
        }
    }

    /// The replica has read the new rows when the store applies them: every
    /// one is registered from its record, and the result is a fresh fetch's.
    func testNewRowsTheReplicaReadAreRegisteredFromTheirRecords() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        let refreshesBefore: Int = store.refreshCount
        let fetchedBefore: Int = LibraryStore.newModelsFetched
        try importPhotos(120, into: try XCTUnwrap(container))
        let read: Bool = await waitUntil { store.photoReplica.photosAreCurrent && store.photoReplica.answersRecords }
        XCTAssertTrue(read, "the replica never read the new rows")
        XCTAssertEqual(store.refreshCount, refreshesBefore, "the store applied while held")
        store.holdsApplies = false

        let listed: Bool = await waitUntil { store.items.count + store.deletedItems.count == 140 }
        XCTAssertTrue(listed, "the store never listed the new rows")
        XCTAssertEqual(store.photosFromRecords, 120, "every new row should come from its record")
        XCTAssertEqual(store.recordReadMismatches, 0, "a record read differs from its model")
        XCTAssertEqual(LibraryStore.newModelsFetched - fetchedBefore, 0, "no new photo row should be fetched")
        XCTAssertEqual(store.fullFetchCount, 1)
        try assertMatchesAFreshFetch(store, context)

        // A later save to one of them is a known row: fetched by row, as before.
        let other: ModelContext = ModelContext(try XCTUnwrap(container))
        let id: String = "new-10"
        let found: [MediaItem] = try other.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == id }))
        let photo: MediaItem = try XCTUnwrap(found.first)
        photo.captureDate = base.addingTimeInterval(-50_000)
        try other.save()
        let moved: Bool = await waitUntil { store.items.prefix(2).map(\.id) == ["new-3", id] }
        XCTAssertTrue(moved, "the changed date never reached the store")
        XCTAssertEqual(store.photosFromRecords, 120)
        try assertMatchesAFreshFetch(store, context)
    }

    /// A big import applied in slices takes its records slice by slice.
    func testABigBatchTakesItsRecordsInSlices() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        try importPhotos(1_400, into: try XCTUnwrap(container))
        let read: Bool = await waitUntil { store.photoReplica.photosAreCurrent && store.photoReplica.answersRecords }
        XCTAssertTrue(read, "the replica never read the new rows")
        store.holdsApplies = false

        let listed: Bool = await waitUntil { store.items.count + store.deletedItems.count == 1_420 }
        XCTAssertTrue(listed, "the store never listed the new rows")
        XCTAssertEqual(store.photosFromRecords, 1_400)
        XCTAssertEqual(store.recordReadMismatches, 0)
        XCTAssertEqual(store.photoListPatchMismatches, 0)
        try assertMatchesAFreshFetch(store, context)
    }

    /// Rows the replica has not read yet are fetched, as before.
    func testRowsTheReplicaHasNotReadAreFetched() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.photoReplica.holdsReads = true
        defer { store.photoReplica.holdsReads = false }
        let fetchedBefore: Int = LibraryStore.newModelsFetched
        try importPhotos(60, into: try XCTUnwrap(container))
        let listed: Bool = await waitUntil { store.items.count + store.deletedItems.count == 80 }
        XCTAssertTrue(listed, "the store never listed the new rows")
        XCTAssertEqual(store.photosFromRecords, 0, "no record was current")
        XCTAssertEqual(LibraryStore.newModelsFetched - fetchedBefore, 60)
        try assertMatchesAFreshFetch(store, context)
    }

    /// Switched off, every new row is fetched even when the replica has it.
    func testSwitchedOffEveryNewRowIsFetched() async throws {
        LibraryStore.takesNewRowsFromRecords = false
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        let fetchedBefore: Int = LibraryStore.newModelsFetched
        try importPhotos(40, into: try XCTUnwrap(container))
        let read: Bool = await waitUntil { store.photoReplica.photosAreCurrent && store.photoReplica.answersRecords }
        XCTAssertTrue(read, "the replica never read the new rows")
        store.holdsApplies = false
        let listed: Bool = await waitUntil { store.items.count + store.deletedItems.count == 60 }
        XCTAssertTrue(listed, "the store never listed the new rows")
        XCTAssertEqual(store.photosFromRecords, 0)
        XCTAssertEqual(LibraryStore.newModelsFetched - fetchedBefore, 40)
        try assertMatchesAFreshFetch(store, context)
    }

    /// A new row deleted again before the store applies its insert is never
    /// registered, from a record or otherwise (the delete joins the same
    /// batch, so this guards the order of removals and records).
    func testANewRowDeletedBeforeTheApplyStaysOut() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        try importPhotos(30, into: try XCTUnwrap(container))
        let read: Bool = await waitUntil { store.photoReplica.photosAreCurrent && store.photoReplica.answersRecords }
        XCTAssertTrue(read, "the replica never read the new rows")
        let other: ModelContext = ModelContext(try XCTUnwrap(container))
        let id: String = "new-12"
        for photo in try other.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == id })) {
            other.delete(photo)
        }
        try other.save()
        store.holdsApplies = false

        let listed: Bool = await waitUntil { store.items.count + store.deletedItems.count == 49 }
        XCTAssertTrue(listed, "the store should list every new row but the deleted one")
        XCTAssertNil(store.itemsByID[id])
        XCTAssertEqual(store.recordReadMismatches, 0)
        try assertMatchesAFreshFetch(store, context)
    }

    /// A new row saved again after the replica read it, and not read since,
    /// has a record older than the batch: it is fetched, the others come
    /// from their records.
    func testANewRowSavedAgainSinceItsReadIsFetched() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        let fetchedBefore: Int = LibraryStore.newModelsFetched
        try importPhotos(30, into: try XCTUnwrap(container))
        let read: Bool = await waitUntil { store.photoReplica.photosAreCurrent && store.photoReplica.answersRecords }
        XCTAssertTrue(read, "the replica never read the new rows")
        store.photoReplica.holdsReads = true
        defer { store.photoReplica.holdsReads = false }
        let other: ModelContext = ModelContext(try XCTUnwrap(container))
        let id: String = "new-4"
        let found: [MediaItem] = try other.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == id }))
        let photo: MediaItem = try XCTUnwrap(found.first)
        photo.perceptualHash = "00000000000000ff"
        photo.captureDate = base.addingTimeInterval(-90_000)
        try other.save()
        store.holdsApplies = false

        let listed: Bool = await waitUntil { store.items.count + store.deletedItems.count == 50 }
        XCTAssertTrue(listed, "the store never listed the new rows")
        XCTAssertEqual(store.photosFromRecords, 29, "the row saved again must not come from its old record")
        XCTAssertEqual(LibraryStore.newModelsFetched - fetchedBefore, 1)
        XCTAssertEqual(store.recordReadMismatches, 0)
        XCTAssertEqual(store.items.prefix(2).map(\.id), ["new-3", id], "a nil date first, then the moved photo")
        try assertMatchesAFreshFetch(store, context)
    }

    /// A new row the main context already holds a model of (a page fetched
    /// it before the store applied its insert) is fetched, so the model it
    /// holds takes the values saved since, not left with older ones.
    func testANewRowTheMainContextAlreadyHoldsIsFetched() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        let fetchedBefore: Int = LibraryStore.newModelsFetched
        try importPhotos(30, into: try XCTUnwrap(container))
        let id: String = "new-5"
        // A page's own fetch on the main context reads the row now.
        let held: [MediaItem] = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == id }))
        let model: MediaItem = try XCTUnwrap(held.first)
        XCTAssertNotNil(model.captureDate)
        // Then the import's context changes it, and the replica reads that.
        let other: ModelContext = ModelContext(try XCTUnwrap(container))
        let found: [MediaItem] = try other.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == id }))
        try XCTUnwrap(found.first).captureDate = base.addingTimeInterval(-70_000)
        try other.save()
        let read: Bool = await waitUntil { store.photoReplica.photosAreCurrent && store.photoReplica.answersRecords }
        XCTAssertTrue(read, "the replica never read the new rows")
        store.holdsApplies = false

        let listed: Bool = await waitUntil { store.items.count + store.deletedItems.count == 50 }
        XCTAssertTrue(listed, "the store never listed the new rows")
        XCTAssertEqual(store.photosFromRecords, 29, "the held row must be fetched")
        XCTAssertEqual(LibraryStore.newModelsFetched - fetchedBefore, 1)
        XCTAssertEqual(store.recordReadMismatches, 0)
        XCTAssertTrue(store.itemsByID[id] === model)
        XCTAssertEqual(model.captureDate, base.addingTimeInterval(-70_000))
        XCTAssertEqual(store.items.prefix(2).map(\.id), ["new-3", id], "a nil date first, then the moved photo")
        try assertMatchesAFreshFetch(store, context)
    }

    // MARK: Faces

    /// A face scan's save from its own context: `count` faces on the seeded
    /// photos, some named, some with rejected people, with `prefix` ids.
    private func scanFaces(_ count: Int, into container: ModelContainer, prefix: String = "face") throws {
        let other: ModelContext = ModelContext(container)
        for index in 0..<count {
            let face: FaceObservation = FaceObservation(
                id: "\(prefix)-\(index)",
                mediaID: "old-\(index % 20)",
                rect: (x: 0.05 + Double(index % 5) * 0.15, y: 0.2, w: 0.1, h: 0.1),
                embedding: Data([UInt8(index % 251), 2, 3]),
                cropData: Data([UInt8(index % 251), 5]),
                quality: 0.3 + Double(index % 7) / 10,
                personID: index % 4 == 0 ? "person-\(index % 3)" : nil
            )
            face.clusterID = index % 4 == 0 ? nil : "pending-\(index % 9)"
            if index % 10 == 3 { face.rejectedPersonIDs = "person-1,person-2" }
            other.insert(face)
        }
        try other.save()
    }

    /// The faces the store lists match a fresh full fetch's, fact by fact.
    private func assertFacesMatchAFreshFetch(_ store: LibraryStore, _ context: ModelContext, file: StaticString = #filePath, line: UInt = #line) {
        let fresh: LibraryStore = LibraryStore()
        fresh.start(context: context)
        XCTAssertEqual(store.measures, fresh.measures, "signature", file: file, line: line)
        XCTAssertEqual(store.faces.map(\.persistentModelID), fresh.faces.map(\.persistentModelID), "face list", file: file, line: line)
        let storeAll: [PersistentIdentifier] = store.faces(where: { (_: FaceFacts) -> Bool in true }).map(\.persistentModelID)
        let freshAll: [PersistentIdentifier] = fresh.faces(where: { (_: FaceFacts) -> Bool in true }).map(\.persistentModelID)
        XCTAssertEqual(storeAll, freshAll, "faces by facts", file: file, line: line)
        for person in ["person-0", "person-1", "person-2"] {
            XCTAssertEqual(
                Set(store.faces(mergingFrom: person).map(\.id)), Set(fresh.faces(mergingFrom: person).map(\.id)),
                "faces named or rejected for \(person)", file: file, line: line
            )
        }
        XCTAssertEqual(store.personIDsByPhoto(cached: false), fresh.personIDsByPhoto(cached: false), "people by photo", file: file, line: line)
        for index in 0..<20 {
            XCTAssertEqual(
                store.faces(inPhoto: "old-\(index)").map(\.id), fresh.faces(inPhoto: "old-\(index)").map(\.id),
                "faces in old-\(index)", file: file, line: line
            )
        }
    }

    /// New faces the replica has read are registered from their records.
    func testNewFacesTheReplicaReadAreRegisteredFromTheirRecords() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        let fetchedBefore: Int = LibraryStore.newModelsFetched
        try scanFaces(700, into: try XCTUnwrap(container))
        let read: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(read, "the replica never read the new faces")
        store.holdsApplies = false

        let listed: Bool = await waitUntil { store.faces.count == 700 }
        XCTAssertTrue(listed, "the store never listed the new faces")
        XCTAssertEqual(store.facesFromRecords, 700, "every new face should come from its record")
        XCTAssertEqual(store.faceRecordMismatches, 0, "a face record differs from its model")
        XCTAssertEqual(LibraryStore.newModelsFetched - fetchedBefore, 0, "no new face row should be fetched")
        assertFacesMatchAFreshFetch(store, context)

        // A later save to one of them is a known row: fetched by row.
        let other: ModelContext = ModelContext(try XCTUnwrap(container))
        let id: String = "face-5"
        let found: [FaceObservation] = try other.fetch(FetchDescriptor<FaceObservation>(predicate: #Predicate<FaceObservation> { $0.id == id }))
        try XCTUnwrap(found.first).personID = "person-9"
        // The walks read a face saved but not applied yet from its model, so
        // they see the name at once: wait for the batch itself.
        let refreshesBefore: Int = store.refreshCount
        try other.save()
        let applied: Bool = await waitUntil { store.refreshCount > refreshesBefore }
        XCTAssertTrue(applied, "the rename was never applied")
        XCTAssertEqual(store.faces(mergingFrom: "person-9").map(\.id), [id])
        XCTAssertEqual(store.facesFromRecords, 700)
        assertFacesMatchAFreshFetch(store, context)
    }

    /// A new face saved again after the replica read it, while that read is
    /// not in, is fetched; so is one the main context already holds.
    func testNewFacesWithOlderRecordsOrHeldModelsAreFetched() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        let fetchedBefore: Int = LibraryStore.newModelsFetched
        try scanFaces(40, into: try XCTUnwrap(container))
        let read: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(read, "the replica never read the new faces")
        // The main context holds one of them.
        let heldID: String = "face-8"
        let held: [FaceObservation] = try context.fetch(FetchDescriptor<FaceObservation>(predicate: #Predicate<FaceObservation> { $0.id == heldID }))
        let heldModel: FaceObservation = try XCTUnwrap(held.first)
        // Another is saved again; its read is held.
        store.photoReplica.holdsReads = true
        defer { store.photoReplica.holdsReads = false }
        let other: ModelContext = ModelContext(try XCTUnwrap(container))
        let savedID: String = "face-6"
        let found: [FaceObservation] = try other.fetch(FetchDescriptor<FaceObservation>(predicate: #Predicate<FaceObservation> { $0.id == savedID }))
        try XCTUnwrap(found.first).personID = "person-7"
        try other.save()
        store.holdsApplies = false

        let listed: Bool = await waitUntil { store.faces.count == 40 }
        XCTAssertTrue(listed, "the store never listed the new faces")
        XCTAssertEqual(store.facesFromRecords, 38, "the face saved again and the held face must be fetched")
        XCTAssertEqual(LibraryStore.newModelsFetched - fetchedBefore, 2)
        XCTAssertEqual(store.faceRecordMismatches, 0)
        XCTAssertTrue(store.face(id: heldID) === heldModel)
        XCTAssertEqual(store.faces(mergingFrom: "person-7").map(\.id), [savedID])
        assertFacesMatchAFreshFetch(store, context)
    }

    /// Before the faces are read (the replica held), new faces are fetched.
    func testFacesTheReplicaHasNotReadAreFetched() async throws {
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.photoReplica.holdsReads = true
        defer { store.photoReplica.holdsReads = false }
        let fetchedBefore: Int = LibraryStore.newModelsFetched
        try scanFaces(50, into: try XCTUnwrap(container))
        let listed: Bool = await waitUntil { store.faces.count == 50 }
        XCTAssertTrue(listed, "the store never listed the new faces")
        XCTAssertEqual(store.facesFromRecords, 0)
        XCTAssertEqual(LibraryStore.newModelsFetched - fetchedBefore, 50)
        assertFacesMatchAFreshFetch(store, context)
    }

    /// Placeholder faces a later save changed (the face scan grouping the
    /// faces it just added) are loaded in one fetch when a walk reads them
    /// before that save is applied, and the walk sees the saved values.
    func testChangedPlaceholderFacesAreLoadedTogetherForAWalk() async throws {
        // The test host's record check reads every placeholder's model as it
        // is registered; off here, so the faces stay unread until the walk.
        let checked: Bool = LibraryStore.checksRecordReads
        LibraryStore.checksRecordReads = false
        defer { LibraryStore.checksRecordReads = checked }
        let context: ModelContext = try makeContext()
        try seed(context)
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let ready: Bool = await waitUntil { store.photoReplica.isReady && store.photoReplica.isCurrent }
        XCTAssertTrue(ready, "the replica never read the library")

        store.holdsApplies = true
        try scanFaces(60, into: try XCTUnwrap(container))
        let read: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(read, "the replica never read the new faces")
        store.holdsApplies = false
        let listed: Bool = await waitUntil { store.faces.count == 60 }
        XCTAssertTrue(listed, "the store never listed the new faces")
        XCTAssertEqual(store.facesFromRecords, 60)

        // The scan groups them; the store has not applied that yet.
        store.holdsApplies = true
        let other: ModelContext = ModelContext(try XCTUnwrap(container))
        for face in try other.fetch(FetchDescriptor<FaceObservation>()) {
            face.clusterID = "grouped-\(face.id.hasSuffix("1") ? "a" : "b")"
        }
        try other.save()
        await Task.yield()
        let loadsBefore: Int = store.placeholderFaceLoads
        let grouped: [FaceObservation] = store.faces(where: { (facts: FaceFacts) -> Bool in facts.clusterID?.hasPrefix("grouped-") == true })
        XCTAssertEqual(grouped.count, 60, "the walk should see the saved clusters")
        XCTAssertEqual(store.placeholderFaceLoads - loadsBefore, 1, "the changed placeholders should load in one go")
        // Loaded once: a second walk fetches nothing more.
        _ = store.faces(where: { (_: FaceFacts) -> Bool in true })
        XCTAssertEqual(store.placeholderFaceLoads - loadsBefore, 1)
        let refreshesBefore: Int = store.refreshCount
        store.holdsApplies = false
        let applied: Bool = await waitUntil { store.refreshCount > refreshesBefore }
        XCTAssertTrue(applied, "the grouping save was never applied")
        assertFacesMatchAFreshFetch(store, context)
    }
}
