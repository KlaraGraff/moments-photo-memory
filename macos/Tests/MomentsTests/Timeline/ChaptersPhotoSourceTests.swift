import Foundation
import SwiftData
import XCTest
@testable import Moments

/// The Chapters build reads its photos from the photo replica's records and
/// builds the same shelf and chapters the models give: on the first read,
/// right after saves (records waiting), once they are read, and for a photo
/// the replica holds no record for. Synthetic data, in-memory stores.
@MainActor
final class ChaptersPhotoSourceTests: XCTestCase {
    private let base: Date = Date(timeIntervalSince1970: 1_715_947_200)
    private var container: ModelContainer?
    private var wasEnabled: Bool = false

    override func setUp() async throws {
        wasEnabled = PhotoReplica.isEnabled
        PhotoReplica.isEnabled = true
    }

    override func tearDown() async throws {
        PagePrebuilder.shared.cancel()
        PhotoReplica.isEnabled = wasEnabled
        container = nil
    }

    /// Three trips, photos in none, screenshots and videos, corrected and
    /// missing dates, photos without a place, own and partner memories (some
    /// with the same time), and a chapter with members.
    private func makeStore() throws -> (LibraryStore, ModelContext) {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context: ModelContext = container.mainContext
        let trips: [Trip] = (0..<3).map { (index: Int) -> Trip in
            Trip(id: "trip-\(index)", name: "Synthetic trip \(index)")
        }
        for trip in trips { context.insert(trip) }
        for index in 0..<240 {
            let hasPlace: Bool = index % 5 != 4
            let dayKey: String? = index % 6 == 0 ? "2024-05-\(String(format: "%02d", 10 + index % 9))" : nil
            let photo: MediaItem = MediaItem(
                id: "photo-\(String(format: "%03d", index))",
                captureDate: index % 23 == 0 ? nil : base.addingTimeInterval(Double(index / 4) * 5_400),
                latitude: hasPlace ? 0.001 * Double(index % 30) : nil,
                longitude: hasPlace ? 0.002 * Double(index % 20) : nil,
                kind: index % 13 == 0 ? .video : .photo,
                isScreenshot: index % 31 == 7,
                title: "Synthetic \(index)",
                localDayKey: dayKey,
                userCorrectedCaptureDateUTC: index % 11 == 0 ? base.addingTimeInterval(-86_400 * Double(index % 4)) : nil
            )
            context.insert(photo)
            // Runs of 40 in a trip, the rest in none.
            let run: Int = index / 40
            if run < 3 {
                photo.trip = trips[run]
                photo.tripID = trips[run].id
            }
            for line in 0..<(index % 4) {
                let memory: Memory = Memory(
                    id: "memory-\(index)-\(line)",
                    text: line == 2 ? "" : "Synthetic memory \(index) \(line)",
                    author: line == 1 ? .partner : .me,
                    authorAccountID: line == 1 ? "partner-account" : MomentsAccount.localID,
                    createdAt: base.addingTimeInterval(Double(line == 1 ? 0 : line)),
                    updatedAt: base.addingTimeInterval(Double(index)),
                    mediaItem: photo
                )
                context.insert(memory)
            }
        }
        let group: UserGroup = UserGroup(id: "group-synthetic", name: "Synthetic event", kind: .chapter)
        context.insert(group)
        for index in stride(from: 100, to: 130, by: 3) {
            context.insert(UserGroupItem(id: "member-\(index)", groupID: group.id, mediaID: "photo-\(String(format: "%03d", index))"))
        }
        try context.save()
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        return (store, context)
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Every built chapter as its photos in page order, by id, with its name.
    private static func shape(_ result: ChaptersBuildResult) -> [String: [TimelineItemSnapshot]] {
        var shape: [String: [TimelineItemSnapshot]] = [:]
        for trip in result.document.trips { shape["shelf:" + trip.id + ":" + trip.name] = trip.orderedItems }
        for (id, trip) in result.chapterDocs { shape["chapter:" + id + ":" + trip.name] = trip.orderedItems }
        return shape
    }

    /// The inputs from the replica against the page's own read of the
    /// models: the same photos in the same order, the same trips, and the
    /// same shelf and chapters built from them.
    private func assertSameAsModels(
        _ store: LibraryStore,
        _ context: ModelContext,
        _ label: String,
        waitForCurrent: Duration = .zero,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let calendar: Calendar = Calendar(identifier: .gregorian)
        let fromReplica: ChaptersBuildInputs? = await TripsScreen.buildInputsFromReplica(
            key: 1,
            store: store,
            context: context,
            calendar: calendar,
            waitForCurrent: waitForCurrent
        )
        XCTAssertEqual(ChaptersPhotoSource.lastAnswered, true, label, file: file, line: line)
        let replica: ChaptersBuildInputs = try XCTUnwrap(fromReplica, label, file: file, line: line)
        let models: ChaptersBuildInputs = TripsScreen.buildInputs(
            key: 2,
            store: store,
            rows: TripsScreen.chaptersRows(context: context),
            calendar: calendar
        )
        XCTAssertFalse(models.sourceItems.isEmpty, label, file: file, line: line)
        XCTAssertEqual(replica.sourceItems, models.sourceItems, label, file: file, line: line)
        // A trip's own list also names its screenshots, which the build
        // never shows; the photos it shows are the same.
        let shown: Set<String> = Set(models.sourceItems.map(\.id))
        XCTAssertEqual(replica.sourceTrips.count, models.sourceTrips.count, label, file: file, line: line)
        for (mine, theirs) in zip(replica.sourceTrips, models.sourceTrips) {
            XCTAssertEqual(mine.id, theirs.id, label, file: file, line: line)
            XCTAssertEqual(mine.name, theirs.name, label, file: file, line: line)
            XCTAssertEqual(mine.startDate, theirs.startDate, label, file: file, line: line)
            XCTAssertEqual(mine.endDate, theirs.endDate, label, file: file, line: line)
            XCTAssertEqual(Set(mine.itemIDs), Set(theirs.itemIDs).intersection(shown), label, file: file, line: line)
        }
        XCTAssertEqual(replica.chapterSources.map(\.id), models.chapterSources.map(\.id), label, file: file, line: line)
        let built: ChaptersBuildResult = await TripsScreen.build(replica)
        let expected: ChaptersBuildResult = await TripsScreen.build(models)
        XCTAssertEqual(Self.shape(built), Self.shape(expected), label, file: file, line: line)
        XCTAssertFalse(built.document.trips.isEmpty, label, file: file, line: line)
    }

    func testReplicaInputsBuildTheSameChaptersAsTheModels() async throws {
        let (store, context) = try makeStore()
        let ready: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        try await assertSameAsModels(store, context, "first read")

        // A photo moved to another trip, a corrected date, a new memory and
        // a place taken away.
        let models: [MediaItem] = store.regularItems
        let trips: [Trip] = try context.fetch(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.id)]))
        models[5].trip = trips[2]
        models[5].tripID = trips[2].id
        models[9].userCorrectedCaptureDateUTC = base.addingTimeInterval(-3_600)
        context.insert(Memory(id: "memory-new", text: "A new synthetic line", createdAt: base, updatedAt: base, mediaItem: models[12]))
        models[14].latitude = nil
        models[14].longitude = nil
        try context.save()

        // Right after the save the replica is behind: without a wait it
        // does not answer, and the page reads the models.
        let early: ChaptersBuildInputs? = await TripsScreen.buildInputsFromReplica(
            key: 3,
            store: store,
            context: context,
            calendar: Calendar(identifier: .gregorian),
            waitForCurrent: .zero
        )
        XCTAssertNil(early, "a replica still reading the save does not answer")
        XCTAssertEqual(ChaptersPhotoSource.lastAnswered, false)

        // Waiting, it catches up and gives what the models give now.
        try await assertSameAsModels(store, context, "after the save", waitForCurrent: .seconds(5))
    }

    /// Two live rows with one id: the replica holds no record it can trust
    /// for that id, so that photo is read from the models, as before.
    func testAPhotoWithoutARecordIsReadFromItsModel() async throws {
        let (store, context) = try makeStore()
        let twin: MediaItem = MediaItem(
            id: "photo-050",
            captureDate: base.addingTimeInterval(7_200),
            latitude: 0.01,
            longitude: 0.01,
            title: "Synthetic twin"
        )
        context.insert(twin)
        try context.save()
        let ready: Bool = await waitUntil { store.photoReplica.isCurrent && store.regularIDs.filter { (id: String) -> Bool in id == "photo-050" }.count == 2 }
        XCTAssertTrue(ready)
        XCTAssertNil(store.photoReplica.record(for: "photo-050"))
        try await assertSameAsModels(store, context, "two rows with one id")
    }

    /// The replica off: nothing is answered, and the page's own read runs.
    func testReplicaOffAnswersNothing() async throws {
        PhotoReplica.isEnabled = false
        let (store, context) = try makeStore()
        let inputs: ChaptersBuildInputs? = await TripsScreen.buildInputsFromReplica(
            key: 1,
            store: store,
            context: context,
            calendar: Calendar(identifier: .gregorian),
            waitForCurrent: .milliseconds(100)
        )
        XCTAssertNil(inputs)
    }

    /// A trip renamed during the read: the rows fetched before it no longer
    /// describe the library, so nothing is answered.
    func testAChapterSaveDuringTheReadAnswersNothing() async throws {
        let (store, context) = try makeStore()
        let ready: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        var asked = 0
        let before: Int = store.chapterSourcesRevision
        let inputs: ChaptersBuildInputs? = await TripsScreen.buildInputsFromReplica(
            key: 1,
            store: store,
            context: context,
            calendar: Calendar(identifier: .gregorian),
            waitForCurrent: .zero,
            isStillWanted: { () -> Bool in
                asked += 1
                if asked == 1, let trip = try? context.fetch(FetchDescriptor<Trip>()).first {
                    trip.name = "Renamed synthetic trip"
                    try? context.save()
                }
                return true
            }
        )
        XCTAssertGreaterThan(asked, 0)
        XCTAssertNotEqual(store.chapterSourcesRevision, before, "the rename was noted by the store")
        XCTAssertNil(inputs, "a trip saved during the read ends it")
        // Which check ends it depends on timing: the replica holding the
        // trip table back until it is read again, or the trips' revision
        // moving after the photos were read. Either way nothing is answered.
    }

    /// The trips and chapters are read off the main thread after the photos:
    /// a build no longer wanted once that read is back answers nothing. The
    /// last question is the one asked after it.
    func testABuildNoLongerWantedAfterTheRowReadAnswersNothing() async throws {
        let (store, context) = try makeStore()
        let ready: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        let calendar = Calendar(identifier: .gregorian)
        var asked = 0
        let answered: ChaptersBuildInputs? = await TripsScreen.buildInputsFromReplica(
            key: 1,
            store: store,
            context: context,
            calendar: calendar,
            waitForCurrent: .zero,
            isStillWanted: { () -> Bool in
                asked += 1
                return true
            }
        )
        XCTAssertNotNil(answered, "wanted throughout, it answers")
        let questions: Int = asked
        XCTAssertGreaterThan(questions, 0)

        asked = 0
        let dropped: ChaptersBuildInputs? = await TripsScreen.buildInputsFromReplica(
            key: 1,
            store: store,
            context: context,
            calendar: calendar,
            waitForCurrent: .zero,
            isStillWanted: { () -> Bool in
                asked += 1
                return asked < questions
            }
        )
        XCTAssertEqual(asked, questions, "asked as often as before")
        XCTAssertNil(dropped, "no longer wanted after the row read: nothing answered")
    }

    /// The pre-builder reads the photos from the replica too, and fills the
    /// page's cache under the page's own key.
    func testPrebuildReadsTheReplica() async throws {
        let (store, context) = try makeStore()
        let ready: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        await PagePrebuilder.shared.prebuild(context: context, store: store)
        XCTAssertEqual(ChaptersPhotoSource.lastAnswered, true)
        let key: Int = TripsScreen.buildKey(store: store, calendar: Calendar.autoupdatingCurrent)
        let cached: ChaptersBuildResult = try XCTUnwrap(TripsScreen.cachedBuild(key: key))
        let models: ChaptersBuildInputs = TripsScreen.buildInputs(
            key: key,
            store: store,
            rows: TripsScreen.chaptersRows(context: context),
            calendar: Calendar.autoupdatingCurrent
        )
        let expected: ChaptersBuildResult = await TripsScreen.build(models)
        XCTAssertEqual(Self.shape(cached), Self.shape(expected))
    }
}
