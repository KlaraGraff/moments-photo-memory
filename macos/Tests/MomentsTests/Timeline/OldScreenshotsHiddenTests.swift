import Foundation
import SwiftData
import XCTest
@testable import Moments

/// Screenshots imported before screenshots were skipped on import stay in the
/// store, but no chapter, map or count shows them.
@MainActor
final class OldScreenshotsHiddenTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    private var container: ModelContainer?

    private func makeLibrary() throws -> (ModelContext, LibraryStore, Trip) {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context = container.mainContext
        let trip = Trip(id: "synthetic-trip", name: "Synthetic trip", startDate: base, endDate: base.addingTimeInterval(3_600))
        context.insert(trip)
        for index in 0..<3 {
            let photo = MediaItem(id: "synthetic-photo-\(index)", captureDate: base.addingTimeInterval(Double(index) * 60), tripID: trip.id, trip: trip)
            context.insert(photo)
        }
        let screenshot = MediaItem(id: "synthetic-old-shot", captureDate: base.addingTimeInterval(30), isScreenshot: true, tripID: trip.id, trip: trip)
        context.insert(screenshot)
        try context.save()
        let store = LibraryStore()
        store.start(context: context)
        return (context, store, trip)
    }

    func testChaptersAreBuiltWithoutOldScreenshots() async throws {
        let (context, store, trip) = try makeLibrary()
        let groups: [UserGroup] = try context.fetch(FetchDescriptor<UserGroup>())
        let members: [UserGroupItem] = try context.fetch(FetchDescriptor<UserGroupItem>())
        let memories: [Memory] = try context.fetch(FetchDescriptor<Memory>())

        let whole: ChaptersBuildInputs = TripsScreen.buildInputs(
            key: 1,
            store: store,
            trips: [trip],
            chapterGroups: groups,
            groupItems: members,
            memories: [],
            calendar: Calendar.autoupdatingCurrent
        )
        let sliced: ChaptersBuildInputs? = await TripsScreen.buildInputsSliced(
            key: 2,
            store: store,
            trips: [trip],
            chapterGroups: groups,
            groupItems: members,
            memories: memories,
            calendar: Calendar.autoupdatingCurrent
        )

        let expected: Set<String> = ["synthetic-photo-0", "synthetic-photo-1", "synthetic-photo-2"]
        XCTAssertEqual(Set(whole.sourceItems.map(\.id)), expected)
        XCTAssertEqual(Set((sliced?.sourceItems ?? []).map(\.id)), expected)

        let built: ChaptersBuildResult = await TripsScreen.build(whole)
        let docs: [TimelineTrip] = built.document.trips + Array(built.chapterDocs.values)
        let shown: [String] = docs.flatMap { (doc: TimelineTrip) -> [String] in doc.orderedItems.map(\.id) }
        XCTAssertTrue(shown.contains("synthetic-photo-1"))
        XCTAssertFalse(shown.contains("synthetic-old-shot"))
    }

    func testATripCountsOnlyThePhotosItShows() throws {
        let (_, store, trip) = try makeLibrary()
        XCTAssertEqual(trip.items.count, 4)
        XCTAssertEqual(trip.shownItemCount, 3)
        // The screenshot is still in the store: nothing was deleted.
        XCTAssertEqual(store.screenshotItems.map(\.id), ["synthetic-old-shot"])
        XCTAssertNil(store.screenshotItems.first?.deletedAt)
    }
}
