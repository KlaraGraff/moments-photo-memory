import Foundation
import SwiftData
import XCTest
@testable import Moments

/// The trips and chapters a Chapters build from the photo replica reads are
/// fetched off the main thread (`TripsScreen.chaptersRowValues`), in a
/// context of their own. They must say exactly what the main context's rows
/// say: the same trips in the same order with their shown names and dates,
/// and the same chapters with the same member photos. Synthetic data,
/// in-memory stores.
@MainActor
final class ChaptersRowValuesTests: XCTestCase {
    private let base: Date = Date(timeIntervalSince1970: 1_715_947_200)
    private var container: ModelContainer?

    override func tearDown() async throws {
        container = nil
    }

    /// Trips with and without a person's own name and dates, a chapter with
    /// members (one taken out), an empty chapter, and a burst group, whose
    /// rows are not a chapter's.
    private func makeContext() throws -> ModelContext {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context: ModelContext = container.mainContext
        for index in 0..<6 {
            let trip = Trip(
                id: "trip-\(index)",
                name: "Synthetic trip \(index)",
                startDate: index % 2 == 0 ? base.addingTimeInterval(Double(index) * 86_400) : nil,
                endDate: index % 3 == 0 ? base.addingTimeInterval(Double(index + 2) * 86_400) : nil,
                overrideName: index == 1 ? "  Own name  " : (index == 4 ? "   " : nil)
            )
            context.insert(trip)
        }
        let event = UserGroup(id: "group-event", name: "Synthetic event", kind: .chapter)
        context.insert(event)
        let empty = UserGroup(id: "group-empty", name: "Synthetic empty chapter", kind: .chapter)
        context.insert(empty)
        let burst = UserGroup(id: "group-burst", name: "Synthetic burst", kind: .stack)
        context.insert(burst)
        for index in 0..<8 {
            context.insert(UserGroupItem(id: "event-\(index)", groupID: event.id, mediaID: "photo-\(index)", excluded: index == 3))
            context.insert(UserGroupItem(id: "burst-\(index)", groupID: burst.id, mediaID: "photo-\(index)"))
        }
        try context.save()
        return context
    }

    func testOffMainRowsSayWhatTheMainContextRowsSay() async throws {
        let context: ModelContext = try makeContext()
        let read: (values: TripsScreen.ChaptersRowValues, seconds: Double) = await TripsScreen.chaptersRowValues(
            container: context.container,
            priority: .userInitiated
        )
        let rows: TripsScreen.ChaptersRows = TripsScreen.chaptersRows(context: context, includesMemories: false)

        XCTAssertEqual(read.values.trips.map(\.id), rows.trips.map(\.id), "the same trips, in the same order")
        for (value, trip) in zip(read.values.trips, rows.trips) {
            XCTAssertEqual(value.name, trip.effectiveName, trip.id)
            XCTAssertEqual(value.startDate, trip.startDate, trip.id)
            XCTAssertEqual(value.endDate, trip.endDate, trip.id)
        }
        let names: [String: String] = Dictionary(uniqueKeysWithValues: read.values.trips.map { (trip: TripsScreen.ChaptersRowValues.TripValues) -> (String, String) in (trip.id, trip.name) })
        XCTAssertEqual(names["trip-1"], "Own name", "a person's own name, trimmed")
        XCTAssertEqual(names["trip-4"], "Synthetic trip 4", "a blank own name leaves the trip's name")

        // The chapters only, never the burst; their members without the one
        // taken out.
        XCTAssertEqual(Set(read.values.chapterSources.map(\.id)), ["chapter.group-event", "chapter.group-empty"])
        let sources: [String: TripsScreen.ChapterSource] = Dictionary(uniqueKeysWithValues: read.values.chapterSources.map { (source: TripsScreen.ChapterSource) -> (String, TripsScreen.ChapterSource) in (source.id, source) })
        XCTAssertEqual(Set(sources["chapter.group-event"]?.mediaIDs ?? []), Set(["photo-0", "photo-1", "photo-2", "photo-4", "photo-5", "photo-6", "photo-7"]))
        XCTAssertEqual(sources["chapter.group-empty"]?.mediaIDs ?? ["not empty"], [])
        XCTAssertEqual(sources["chapter.group-event"]?.name, "Synthetic event")
    }

    /// A trip renamed and saved after the first read: the next read off the
    /// main thread sees the saved name.
    func testASavedRenameIsReadNextTime() async throws {
        let context: ModelContext = try makeContext()
        let trip: Trip = try XCTUnwrap(context.fetch(FetchDescriptor<Trip>(predicate: #Predicate<Trip> { $0.id == "trip-2" })).first)
        trip.name = "Renamed synthetic trip"
        try context.save()
        let read: (values: TripsScreen.ChaptersRowValues, seconds: Double) = await TripsScreen.chaptersRowValues(
            container: context.container,
            priority: .userInitiated
        )
        let renamed: TripsScreen.ChaptersRowValues.TripValues? = read.values.trips.first { (value: TripsScreen.ChaptersRowValues.TripValues) -> Bool in value.id == "trip-2" }
        XCTAssertEqual(renamed?.name, "Renamed synthetic trip")
    }
}
