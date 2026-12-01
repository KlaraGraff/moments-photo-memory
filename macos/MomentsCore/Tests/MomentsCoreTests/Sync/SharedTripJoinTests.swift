import Foundation
import XCTest
@testable import MomentsCore

/// Synthetic places near 0,0: her home at 0,0 and his trip about 80 km away.
private enum JoinFixtures {
    static let home = GeoPoint(latitude: 0, longitude: 0)
    static let away = GeoPoint(latitude: 0.5, longitude: 0.5)
    static let awayNearby = GeoPoint(latitude: 0.55, longitude: 0.5)
    static let midnight: TimeInterval = 1_699_920_000

    /// `day` 0 is the first day of his trip.
    static func date(day: Int, hour: Double) -> Date {
        Date(timeIntervalSince1970: midnight + Double(day) * 86_400 + hour * 3_600)
    }

    static func dayKey(_ day: Int) -> String {
        String(format: "2023-11-%02d", 14 + day)
    }

    static func photo(
        _ id: String,
        day: Int,
        hour: Double = 12,
        at location: GeoPoint? = away,
        trip: String? = nil,
        hash: String? = nil
    ) -> JoinPhoto {
        JoinPhoto(
            id: id,
            captureDate: date(day: day, hour: hour),
            dayKey: dayKey(day),
            location: location,
            tripID: trip,
            pixelWidth: 4032,
            pixelHeight: 3024,
            perceptualHash: hash
        )
    }

    /// His shared trip: two photos a day on days 0 to 2, away from home.
    static func histrip(_ id: String = "t1", days: ClosedRange<Int> = 0...2, at location: GeoPoint? = away) -> SharedTripPhotos {
        var photos: [JoinPhoto] = []
        for day in days {
            photos.append(photo("\(id)-h\(day)a", day: day, hour: 10, at: location, trip: id, hash: "00000000000000ff"))
            photos.append(photo("\(id)-h\(day)b", day: day, hour: 16, at: location, trip: id, hash: "0000000000ff0000"))
        }
        return SharedTripPhotos(tripID: id, photos: photos)
    }
}

final class SharedTripJoinPlannerTests: XCTestCase {
    private let planner = SharedTripJoinPlanner()

    private func suggestion(_ shared: [SharedTripPhotos], _ mine: [JoinPhoto], declined: [String: Set<String>] = [:]) -> [JoinSuggestion] {
        planner.suggestions(shared: shared, mine: mine, declined: declined)
    }

    func testHerTripOnTheSameDaysAndPlaceJoinsWholeEvenADayEarly() {
        var mine: [JoinPhoto] = (0...2).map { (day: Int) -> JoinPhoto in
            JoinFixtures.photo("her-\(day)", day: day, at: JoinFixtures.awayNearby, trip: "her-trip")
        }
        mine.append(JoinFixtures.photo("her-early", day: -1, at: JoinFixtures.awayNearby, trip: "her-trip"))
        let found: [JoinSuggestion] = suggestion([JoinFixtures.histrip()], mine)

        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.tripID, "t1")
        XCTAssertEqual(found.first?.photoIDs, ["her-early", "her-0", "her-1", "her-2"], "oldest first, the early day included")
        XCTAssertEqual(found.first?.emptiedTripIDs, ["her-trip"])
        XCTAssertEqual(found.first?.newPhotoCount, 4)
    }

    func testHerPhotosAtHomeWhileHeTravelledAloneAreNotOffered() {
        let mine: [JoinPhoto] = (0...2).map { (day: Int) -> JoinPhoto in
            JoinFixtures.photo("home-\(day)", day: day, at: JoinFixtures.home)
        }
        XCTAssertEqual(suggestion([JoinFixtures.histrip()], mine), [])
    }

    func testPhotosOnOtherDaysAreNotOffered() {
        let mine: [JoinPhoto] = [JoinFixtures.photo("later", day: 5, at: JoinFixtures.away)]
        XCTAssertEqual(suggestion([JoinFixtures.histrip()], mine), [])
    }

    func testAPhotoWithoutAPlaceBorrowsOneFromHerPhotoAnHourAway() {
        let mine: [JoinPhoto] = [
            JoinFixtures.photo("placed", day: 1, hour: 11, at: JoinFixtures.away),
            JoinFixtures.photo("borrowing", day: 1, hour: 10, at: nil),
            JoinFixtures.photo("alone", day: 2, hour: 22, at: nil)
        ]
        let found: [JoinSuggestion] = suggestion([JoinFixtures.histrip()], mine)
        XCTAssertEqual(found.first?.photoIDs, ["borrowing", "placed"], "a photo in no trip with no place nearby in time is not offered")
    }

    func testPhotosWithoutAPlaceGoWithMostOfHerTrip() {
        let mine: [JoinPhoto] = [
            JoinFixtures.photo("a", day: 0, hour: 9, at: JoinFixtures.away, trip: "her-trip"),
            JoinFixtures.photo("b", day: 0, hour: 10, at: JoinFixtures.away, trip: "her-trip"),
            JoinFixtures.photo("c", day: 0, hour: 11, at: JoinFixtures.away, trip: "her-trip"),
            JoinFixtures.photo("d", day: 2, hour: 9, at: nil, trip: "her-trip"),
            JoinFixtures.photo("e", day: 2, hour: 10, at: nil, trip: "her-trip")
        ]
        let found: [JoinSuggestion] = suggestion([JoinFixtures.histrip()], mine)
        XCTAssertEqual(found.first?.photoIDs, ["a", "b", "c", "d", "e"])
        XCTAssertEqual(found.first?.emptiedTripIDs, ["her-trip"])
    }

    func testOnlyTheMatchingPartOfAMostlyDifferentTripJoins() {
        var mine: [JoinPhoto] = [
            JoinFixtures.photo("same-1", day: 1, at: JoinFixtures.away, trip: "long-trip"),
            JoinFixtures.photo("same-2", day: 2, at: JoinFixtures.away, trip: "long-trip")
        ]
        for day in 4...11 {
            mine.append(JoinFixtures.photo("other-\(day)", day: day, at: JoinFixtures.away, trip: "long-trip"))
        }
        let found: [JoinSuggestion] = suggestion([JoinFixtures.histrip()], mine)
        XCTAssertEqual(found.first?.photoIDs, ["same-1", "same-2"])
        XCTAssertEqual(found.first?.emptiedTripIDs, [], "her longer trip keeps its other days")
    }

    func testPhotosSheTurnedDownAreNotOfferedAgainButNewOnesAre() {
        let first: [JoinPhoto] = (0...2).map { (day: Int) -> JoinPhoto in
            JoinFixtures.photo("her-\(day)", day: day, trip: "her-trip")
        }
        let declined: [String: Set<String>] = ["t1": Set(first.map(\.id))]
        XCTAssertEqual(suggestion([JoinFixtures.histrip()], first, declined: declined), [])

        let later: [JoinPhoto] = first + [JoinFixtures.photo("her-new", day: 1, hour: 18)]
        let found: [JoinSuggestion] = suggestion([JoinFixtures.histrip()], later, declined: declined)
        XCTAssertEqual(found.first?.photoIDs, ["her-new"])
    }

    func testPhotosAlreadyInASharedTripAreLeftAlone() {
        let mine: [JoinPhoto] = [JoinFixtures.photo("joined", day: 1, trip: "t1")]
        XCTAssertEqual(suggestion([JoinFixtures.histrip()], mine), [])
    }

    func testAPhotoGoesToTheSharedTripClosestInTime() {
        let first: SharedTripPhotos = JoinFixtures.histrip("t1", days: 0...1)
        let second: SharedTripPhotos = JoinFixtures.histrip("t2", days: 1...2)
        let mine: [JoinPhoto] = [
            JoinFixtures.photo("morning", day: 0, hour: 11),
            JoinFixtures.photo("evening", day: 2, hour: 17)
        ]
        let found: [JoinSuggestion] = suggestion([first, second], mine)
        let byTrip: [String: [String]] = Dictionary(uniqueKeysWithValues: found.map { ($0.tripID, $0.photoIDs) })
        XCTAssertEqual(byTrip, ["t1": ["morning"], "t2": ["evening"]])
    }

    func testATripWithNoPlacesOffersNothing() {
        // His camera had no GPS: where he was is unknown, so her photos at
        // home on those days, in a trip or not, are not offered.
        let mine: [JoinPhoto] = [
            JoinFixtures.photo("loose", day: 1, at: JoinFixtures.home),
            JoinFixtures.photo("in-trip", day: 1, hour: 13, at: JoinFixtures.home, trip: "her-trip"),
            JoinFixtures.photo("no-place", day: 1, hour: 14, at: nil, trip: "her-trip")
        ]
        XCTAssertEqual(suggestion([JoinFixtures.histrip(at: nil)], mine), [])
    }

    func testATripWithoutPlacesDoesNotTakeHerPhotosFromOneWithPlaces() {
        // His second trip on the same days has no places and a photo closer
        // in time to her photo without a place: that photo still goes with
        // the rest of her trip to the trip that has places.
        let placeless = SharedTripPhotos(tripID: "t2", photos: [JoinFixtures.photo("t2-a", day: 1, hour: 18, at: nil, trip: "t2")])
        let mine: [JoinPhoto] = [
            JoinFixtures.photo("a", day: 1, hour: 12, at: JoinFixtures.awayNearby, trip: "her-trip"),
            JoinFixtures.photo("b", day: 1, hour: 18, at: nil, trip: "her-trip")
        ]
        let found: [JoinSuggestion] = suggestion([JoinFixtures.histrip(), placeless], mine)
        XCTAssertEqual(found.map(\.tripID), ["t1"])
        XCTAssertEqual(found.first?.photoIDs, ["a", "b"])
        XCTAssertEqual(found.first?.emptiedTripIDs, ["her-trip"])
    }

    func testWithNoPlaceOfHisWithinHalfADayAllOfThemCount() {
        // His only placed photo is two days earlier: it still says where he was.
        let his = SharedTripPhotos(tripID: "t1", photos: [
            JoinFixtures.photo("t1-a", day: 0, hour: 10, at: JoinFixtures.away, trip: "t1"),
            JoinFixtures.photo("t1-b", day: 2, hour: 16, at: nil, trip: "t1")
        ])
        let mine: [JoinPhoto] = [
            JoinFixtures.photo("near", day: 2, hour: 12, at: JoinFixtures.awayNearby),
            JoinFixtures.photo("home", day: 2, hour: 13, at: JoinFixtures.home)
        ]
        let found: [JoinSuggestion] = suggestion([his], mine)
        XCTAssertEqual(found.first?.photoIDs, ["near"])
    }

    func testOnlyHisPhotosWithinHalfADayCountWhenThereAreAny() {
        // At home that morning, away by the evening: her photo at home at
        // 21:00 is compared with his evening photo, not his morning one.
        let his = SharedTripPhotos(tripID: "t1", photos: [
            JoinFixtures.photo("t1-a", day: 0, hour: 8, at: JoinFixtures.home, trip: "t1"),
            JoinFixtures.photo("t1-b", day: 1, hour: 20, at: JoinFixtures.away, trip: "t1")
        ])
        let mine: [JoinPhoto] = [JoinFixtures.photo("late", day: 1, hour: 21, at: JoinFixtures.home)]
        XCTAssertEqual(suggestion([his], mine), [])
    }

    func testAPhotoBorrowsThePlaceOfHerNearestPhotoEitherSide() {
        // Many photos of hers at home in the morning, one more at home at
        // 10:00 and one away at 12:42: the nearest in time lends its place,
        // whichever side it is on.
        var mine: [JoinPhoto] = (0..<40).map { (index: Int) -> JoinPhoto in
            JoinFixtures.photo("home-\(index)", day: 1, hour: 6 + Double(index) * 0.05, at: JoinFixtures.home)
        }
        mine.append(JoinFixtures.photo("home-late", day: 1, hour: 10, at: JoinFixtures.home))
        mine.append(JoinFixtures.photo("away", day: 1, hour: 12.7, at: JoinFixtures.away))
        mine.append(JoinFixtures.photo("borrowing", day: 1, hour: 12, at: nil))
        mine.append(JoinFixtures.photo("at-home", day: 1, hour: 10.33, at: nil))
        let found: [JoinSuggestion] = suggestion([JoinFixtures.histrip()], mine)
        XCTAssertEqual(found.first?.photoIDs, ["borrowing", "away"], "the one at 10:20 borrows home, 20 minutes before, and stays out")
    }

    func testAPhotoTooFarInTimeFromAnyPlaceBorrowsNone() {
        let mine: [JoinPhoto] = [
            JoinFixtures.photo("away", day: 1, hour: 8, at: JoinFixtures.away),
            JoinFixtures.photo("late", day: 1, hour: 11.5, at: nil)
        ]
        let found: [JoinSuggestion] = suggestion([JoinFixtures.histrip()], mine)
        XCTAssertEqual(found.first?.photoIDs, ["away"], "3.5 hours is past the window")
    }

    func testAStoppedSearchOffersNothing() async {
        let planner = self.planner
        let mine: [JoinPhoto] = (0...2).map { (day: Int) -> JoinPhoto in
            JoinFixtures.photo("her-\(day)", day: day, trip: "her-trip")
        }
        let task = Task { () -> [JoinSuggestion] in
            withUnsafeCurrentTask { $0?.cancel() }
            return planner.suggestions(shared: [JoinFixtures.histrip()], mine: mine)
        }
        let found: [JoinSuggestion] = await task.value
        XCTAssertEqual(found, [])
    }

    func testThePhotoBothOfThemHaveIsNamed() {
        let his: SharedTripPhotos = JoinFixtures.histrip()
        let kept: JoinPhoto = his.photos[2]
        var copy: JoinPhoto = JoinFixtures.photo("her-copy", day: 1, hour: 10, at: JoinFixtures.away, trip: "her-trip", hash: "00000000000000fc")
        copy.captureDate = kept.captureDate.addingTimeInterval(0.4)
        let mine: [JoinPhoto] = [copy, JoinFixtures.photo("her-own", day: 1, hour: 12, trip: "her-trip", hash: "ffff000000000000")]
        let found: [JoinSuggestion] = suggestion([his], mine)
        XCTAssertEqual(found.first?.samePhotos, ["her-copy": kept.id])
        XCTAssertEqual(found.first?.newPhotoCount, 1)
    }
}

final class SamePhotoMatcherTests: XCTestCase {
    private let matcher = SamePhotoMatcher()
    private let moment: Date = JoinFixtures.date(day: 1, hour: 18)

    private func shot(_ id: String, hash: String?, at location: GeoPoint? = JoinFixtures.away, seconds: Double = 0) -> JoinPhoto {
        JoinPhoto(id: id, captureDate: moment.addingTimeInterval(seconds), location: location, pixelWidth: 4032, pixelHeight: 3024, perceptualHash: hash)
    }

    func testTheSamePictureFromTheOtherLibraryIsTheSame() {
        let his: JoinPhoto = shot("his", hash: "0f0f0f0f0f0f0f0f")
        let hers: JoinPhoto = shot("hers", hash: "0f0f0f0f0f0f0f0e", seconds: 0.5)
        XCTAssertEqual(matcher.reason(hers, his), .lookAlike)
    }

    func testTwoPhonesInTheSameSecondAreNotTheSamePhoto() {
        // Same moment, same phone model, same spot, a different picture.
        let his: JoinPhoto = shot("his", hash: "0f0f0f0f0f0f0f0f")
        let hers: JoinPhoto = shot("hers", hash: "0f0f0f0ff0f0f0f0")
        XCTAssertNil(matcher.reason(hers, his))
    }

    func testWithoutAPictureHashTimeSizeAndPlaceAreNotEnough() {
        XCTAssertNil(matcher.reason(shot("hers", hash: nil), shot("his", hash: "0f0f0f0f0f0f0f0f")))
    }

    func testAMatchingPictureFarAwayIsNotTheSame() {
        let his: JoinPhoto = shot("his", hash: "0f0f0f0f0f0f0f0f")
        let hers: JoinPhoto = shot("hers", hash: "0f0f0f0f0f0f0f0f", at: JoinFixtures.home)
        XCTAssertNil(matcher.reason(hers, his))
    }

    func testTheSameFileOrRecordIsTheSame() {
        var his: JoinPhoto = shot("his", hash: nil, seconds: 3600)
        var hers: JoinPhoto = shot("hers", hash: nil)
        his.fileChecksum = "checksum-1"
        hers.fileChecksum = "checksum-1"
        XCTAssertEqual(matcher.reason(hers, his), .sameFile)
        XCTAssertEqual(matcher.reason(shot("m1", hash: nil), shot("m1", hash: nil, seconds: 99)), .sameFile)
    }

    func testARotatedCopyIsStillTheSame() {
        let his: JoinPhoto = shot("his", hash: "0f0f0f0f0f0f0f0f")
        var hers: JoinPhoto = shot("hers", hash: "0f0f0f0f0f0f0f0f")
        hers.pixelWidth = 3024
        hers.pixelHeight = 4032
        XCTAssertEqual(matcher.reason(hers, his), .lookAlike)
    }

    func testVideosMatchByLengthAndPlace() {
        var his: JoinPhoto = shot("his", hash: nil)
        his.isVideo = true
        his.duration = 12.3
        var hers: JoinPhoto = his
        hers.id = "hers"
        hers.duration = 12.1
        XCTAssertEqual(matcher.reason(hers, his), .lookAlike)
        hers.location = nil
        XCTAssertNil(matcher.reason(hers, his), "no picture and no place: kept apart")
    }

    func testEachPhotoPairsAtMostOnceClosestFirst() {
        let his: JoinPhoto = shot("his", hash: "0f0f0f0f0f0f0f0f")
        let close: JoinPhoto = shot("close", hash: "0f0f0f0f0f0f0f0f", seconds: 0.1)
        let looser: JoinPhoto = shot("looser", hash: "0f0f0f0f0f0f0f03", seconds: 0.6)
        let pairs: [String: String] = matcher.pairs([looser, close], in: [his])
        XCTAssertEqual(pairs, ["close": "his"])
    }
}
