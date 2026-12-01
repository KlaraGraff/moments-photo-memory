import Foundation
import MomentsCore
import XCTest
@testable import Moments

/// A long stay as a chapter: which photos it holds, which trips hang under
/// it, and when it gives way to a trip someone made. Synthetic places and
/// dates only.
final class LongStayChaptersTests: XCTestCase {
    private let stayPlace = GeoPoint(latitude: 48.86, longitude: 2.35)
    private let homePlace = GeoPoint(latitude: 52.52, longitude: 13.40)
    private let outingPlace = GeoPoint(latitude: 50.08, longitude: 14.44)
    /// 2026-09-01 10:00 UTC.
    private let base = Date(timeIntervalSince1970: 1_788_256_800)

    func testAStayHoldsItsOwnPhotosAndListsTheTripsMadeFromIt() throws {
        var unsorted: [TimelineItemSnapshot] = (0..<20).map { (index: Int) -> TimelineItemSnapshot in
            snapshot("stay-\(index)", day: index * 3, at: stayPlace)
        }
        // On the stay's days: a photo without a place taken here, one that
        // arrived from the other person's Mac, and one of theirs at home.
        unsorted.append(snapshot("plain", day: 10, at: nil))
        unsorted.append(snapshot("theirs-plain", day: 11, at: nil))
        unsorted.append(snapshot("theirs-home", day: 12, at: homePlace))
        // Home, after the stay.
        unsorted.append(snapshot("home-after", day: 70, at: homePlace))
        let outing: [TimelineItemSnapshot] = [
            snapshot("outing-1", day: 20, at: outingPlace, tripID: "outing"),
            snapshot("outing-2", day: 21, at: outingPlace, tripID: "outing")
        ]
        let later: [TimelineItemSnapshot] = [snapshot("later-1", day: 90, at: outingPlace, tripID: "later")]
        let document: TimelineDocument = TimelineBuilder(calendar: calendar).build(
            items: unsorted + outing + later,
            trips: [
                TimelineSourceTrip(id: "outing", name: "Outing", itemIDs: ["outing-1", "outing-2"], startDate: date(day: 20), endDate: date(day: 21)),
                TimelineSourceTrip(id: "later", name: "Later", itemIDs: ["later-1"], startDate: date(day: 90), endDate: date(day: 90))
            ]
        )
        let stay = TripSegmenter.Stay(
            centre: stayPlace,
            photoIDs: (0..<20).map { (index: Int) -> String in "stay-\(index)" },
            firstDate: date(day: 0),
            lastDate: date(day: 57),
            looksLikeTravel: false
        )

        let chapters: [LongStayChapter] = LongStayFinder.chapters(
            stays: [stay],
            names: ["Paris"],
            document: document,
            receivedIDs: ["theirs-plain", "theirs-home"],
            radiusMeters: 50_000,
            calendar: calendar
        )

        XCTAssertEqual(chapters.count, 1)
        let chapter: LongStayChapter = try XCTUnwrap(chapters.first)
        XCTAssertTrue(LongStayChapter.isStay(chapter.id))
        XCTAssertEqual(chapter.trip.id, chapter.id)
        XCTAssertTrue(chapter.trip.name.hasPrefix("Paris · "), chapter.trip.name)
        let expected: Set<String> = Set((0..<20).map { (index: Int) -> String in "stay-\(index)" } + ["plain"])
        XCTAssertEqual(Set(chapter.trip.orderedItems.map(\.id)), expected)
        XCTAssertEqual(chapter.outings.map(\.id), ["outing"])
        XCTAssertEqual(chapter.outings.first?.photoCount, 2)
        XCTAssertEqual(chapter.weeks.count, 9)
        XCTAssertTrue(chapter.weeks[2].hasOuting)
        XCTAssertFalse(chapter.looksLikeTravel)
    }

    func testAStayWhosePhotosAreInATripGivesWayToTheTrip() {
        let photos: [TimelineItemSnapshot] = (0..<10).map { (index: Int) -> TimelineItemSnapshot in
            snapshot("stay-\(index)", day: index * 4, at: stayPlace, tripID: index < 6 ? "made" : nil)
        }
        let document: TimelineDocument = TimelineBuilder(calendar: calendar).build(
            items: photos,
            trips: [TimelineSourceTrip(id: "made", name: "Made by hand", itemIDs: (0..<6).map { (index: Int) -> String in "stay-\(index)" })]
        )
        let stay = TripSegmenter.Stay(
            centre: stayPlace,
            photoIDs: photos.map(\.id),
            firstDate: date(day: 0),
            lastDate: date(day: 36),
            looksLikeTravel: true
        )

        let chapters: [LongStayChapter] = LongStayFinder.chapters(
            stays: [stay],
            names: ["Paris"],
            document: document,
            receivedIDs: [],
            radiusMeters: 50_000,
            calendar: calendar
        )

        XCTAssertTrue(chapters.isEmpty)
    }

    // MARK: Helpers

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private func date(day: Int) -> Date {
        base.addingTimeInterval(Double(day) * 86_400)
    }

    private func snapshot(_ id: String, day: Int, at place: GeoPoint?, tripID: String? = nil) -> TimelineItemSnapshot {
        TimelineItemSnapshot(
            id: id,
            date: date(day: day),
            latitude: place?.latitude,
            longitude: place?.longitude,
            tripID: tripID
        )
    }
}
