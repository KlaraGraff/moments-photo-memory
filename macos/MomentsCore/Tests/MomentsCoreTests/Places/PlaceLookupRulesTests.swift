import Foundation
import XCTest
@testable import MomentsCore

final class NauticalTimeZoneTests: XCTestCase {
    func testHoursFollowFifteenDegreeBands() {
        XCTAssertEqual(NauticalTimeZone.hoursFromUTC(longitude: 0), 0)
        XCTAssertEqual(NauticalTimeZone.hoursFromUTC(longitude: 7.4), 0)
        XCTAssertEqual(NauticalTimeZone.hoursFromUTC(longitude: 7.6), 1)
        XCTAssertEqual(NauticalTimeZone.hoursFromUTC(longitude: 121), 8)
        XCTAssertEqual(NauticalTimeZone.hoursFromUTC(longitude: -74), -5)
        XCTAssertEqual(NauticalTimeZone.hoursFromUTC(longitude: 180), 12)
        XCTAssertEqual(NauticalTimeZone.hoursFromUTC(longitude: -180), -12)
        XCTAssertEqual(NauticalTimeZone.hoursFromUTC(longitude: .nan), 0)
    }

    func testIdentifiersAreRealZonesWithTheRightOffset() throws {
        let reference = Date(timeIntervalSince1970: 1_767_225_600)
        for longitude in stride(from: -180.0, through: 180.0, by: 7.5) {
            let identifier: String = NauticalTimeZone.identifier(longitude: longitude)
            let zone: TimeZone = try XCTUnwrap(TimeZone(identifier: identifier), identifier)
            let expected: Int = NauticalTimeZone.hoursFromUTC(longitude: longitude) * 3_600
            XCTAssertEqual(zone.secondsFromGMT(for: reference), expected, identifier)
        }
    }

    func testEtcNamesCountTheOtherWayRound() {
        XCTAssertEqual(NauticalTimeZone.identifier(longitude: 120), "Etc/GMT-8")
        XCTAssertEqual(NauticalTimeZone.identifier(longitude: -75), "Etc/GMT+5")
        XCTAssertEqual(NauticalTimeZone.identifier(longitude: 1), "Etc/GMT")
    }
}

final class NearbyLookupAnswersTests: XCTestCase {
    func testAnAnswerWithinTheRadiusIsReused() {
        var answers = NearbyLookupAnswers<String>()
        answers.insert("first", at: GeoPoint(latitude: 0.10, longitude: 0.10))
        // About 1.1 km north.
        XCTAssertEqual(answers.value(near: GeoPoint(latitude: 0.11, longitude: 0.10)), "first")
    }

    func testAnAnswerBeyondTheRadiusIsNot() {
        var answers = NearbyLookupAnswers<String>()
        answers.insert("first", at: GeoPoint(latitude: 0.10, longitude: 0.10))
        // About 4.4 km east.
        XCTAssertNil(answers.value(near: GeoPoint(latitude: 0.10, longitude: 0.14)))
        // About 5.5 km north.
        XCTAssertNil(answers.value(near: GeoPoint(latitude: 0.15, longitude: 0.10)))
    }

    func testTheClosestAnswerWins() {
        var answers = NearbyLookupAnswers<String>()
        answers.insert("far", at: GeoPoint(latitude: 0.10, longitude: 0.12))
        answers.insert("near", at: GeoPoint(latitude: 0.10, longitude: 0.105))
        XCTAssertEqual(answers.value(near: GeoPoint(latitude: 0.10, longitude: 0.10)), "near")
        XCTAssertEqual(answers.count, 2)
    }

    func testTheRadiusCanBeChosen() {
        var answers = NearbyLookupAnswers<Int>(radiusMeters: 500)
        answers.insert(1, at: GeoPoint(latitude: 0, longitude: 0.001))
        XCTAssertEqual(answers.value(near: GeoPoint(latitude: 0, longitude: 0)), 1)
        XCTAssertNil(answers.value(near: GeoPoint(latitude: 0, longitude: 0.02)))
    }
}

final class TripDateRefreshTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_767_225_600)

    private func at(hours: Double) -> Date {
        base.addingTimeInterval(hours * 3_600)
    }

    func testBoundsOnThePhotosFollowThem() {
        let result = TripDateRefresh.bounds(
            start: at(hours: 0),
            end: at(hours: 10),
            oldPhotos: (at(hours: 0), at(hours: 10)),
            newPhotos: (at(hours: -9), at(hours: 1))
        )
        XCTAssertEqual(result.start, at(hours: -9))
        XCTAssertEqual(result.end, at(hours: 1))
    }

    func testABoundSetWiderStaysWhileThePhotosFit() {
        let result = TripDateRefresh.bounds(
            start: at(hours: -24),
            end: at(hours: 48),
            oldPhotos: (at(hours: 0), at(hours: 10)),
            newPhotos: (at(hours: -9), at(hours: 1))
        )
        XCTAssertEqual(result.start, at(hours: -24))
        XCTAssertEqual(result.end, at(hours: 48))
    }

    func testABoundSetWiderWidensWhenAPhotoMovesPastIt() {
        let result = TripDateRefresh.bounds(
            start: at(hours: -2),
            end: at(hours: 12),
            oldPhotos: (at(hours: 0), at(hours: 10)),
            newPhotos: (at(hours: -9), at(hours: 20))
        )
        XCTAssertEqual(result.start, at(hours: -9))
        XCTAssertEqual(result.end, at(hours: 20))
    }

    func testMissingDatesAreFilledAndNoPhotosChangeNothing() {
        let filled = TripDateRefresh.bounds(start: nil, end: nil, oldPhotos: nil, newPhotos: (at(hours: 1), at(hours: 2)))
        XCTAssertEqual(filled.start, at(hours: 1))
        XCTAssertEqual(filled.end, at(hours: 2))
        let kept = TripDateRefresh.bounds(start: at(hours: 1), end: at(hours: 2), oldPhotos: nil, newPhotos: nil)
        XCTAssertEqual(kept.start, at(hours: 1))
        XCTAssertEqual(kept.end, at(hours: 2))
    }
}
