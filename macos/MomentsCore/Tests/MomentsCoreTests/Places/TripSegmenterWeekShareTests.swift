import Foundation
import XCTest
@testable import MomentsCore

/// Rules version 6: a usual place holds a fair share of the weeks, and far
/// places that are only stays or separate visits stay out of the counts.
final class TripSegmenterWeekShareTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)
    private let home = GeoPoint(latitude: 52.52, longitude: 13.40)
    /// About 70 km from home: just past the 50 km line.
    private let nearTown = GeoPoint(latitude: 52.40, longitude: 14.42)
    private let hamburg = GeoPoint(latitude: 53.55, longitude: 9.99)
    private let rome = GeoPoint(latitude: 41.90, longitude: 12.50)
    private let munich = GeoPoint(latitude: 48.14, longitude: 11.58)

    /// Someone who rarely takes photos at home and many on each visit to a
    /// town 70 km away: the town holds more photo days than home, but only a
    /// few weeks, so it is a frequent place and every visit is a trip.
    func testAFrequentPlaceWithMorePhotoDaysThanASparseHomeStaysAway() {
        let visitStarts: [Int] = [20, 75, 130, 190, 250, 310]
        var homeStops: [PhotoStop] = []
        for day in stride(from: 0, to: 365, by: 9) {
            let duringVisit: Bool = visitStarts.contains { (start: Int) -> Bool in (start..<(start + 5)).contains(day) }
            guard !duringVisit else { continue }
            homeStops.append(stop("home-\(day)", day: day, hour: 12, at: home))
        }
        var visits: [[String]] = []
        var visitStops: [PhotoStop] = []
        for start in visitStarts {
            var ids: [String] = []
            for day in start..<(start + 5) {
                for index in 0..<6 {
                    let item: PhotoStop = stop("visit-\(day)-\(index)", day: day, hour: 9 + Double(index), at: nearTown)
                    visitStops.append(item)
                    ids.append(item.id)
                }
            }
            visits.append(ids)
        }
        let result: TripSegmenter.Result = TripSegmenter().segment(homeStops + visitStops)

        XCTAssertEqual(result.trips, visits, "each visit is its own trip")
        XCTAssertTrue(result.atUsualPlaceIDs.isSuperset(of: Set(homeStops.map { (item: PhotoStop) -> String in item.id })))
        XCTAssertEqual(result.frequentPlaces.count, 1, "the town is one frequent place")
    }

    /// Two homes, two weeks each in turn for a year, and one trip: both homes
    /// are usual places, so the year is daily life, and the trip stays one trip.
    func testTwoHomesAlternatingEveryTwoWeeksStayUsualPlaces() {
        let tripDays: Range<Int> = 120..<130
        var firstHomeStops: [PhotoStop] = []
        var secondHomeStops: [PhotoStop] = []
        var tripStops: [PhotoStop] = []
        for day in 0..<365 {
            if tripDays.contains(day) {
                for index in 0..<8 {
                    tripStops.append(stop("trip-\(day)-\(index)", day: day, hour: 9 + Double(index) * 1.5, at: rome))
                }
                continue
            }
            let first: Bool = (day / 14) % 2 == 0
            for index in 0..<4 {
                let place: GeoPoint = first ? home : hamburg
                let item: PhotoStop = stop((first ? "first-" : "second-") + "\(day)-\(index)", day: day, hour: 9 + Double(index) * 4, at: place)
                if first { firstHomeStops.append(item) } else { secondHomeStops.append(item) }
            }
        }
        let result: TripSegmenter.Result = TripSegmenter().segment(firstHomeStops + secondHomeStops + tripStops)
        let firstIDs: Set<String> = Set(firstHomeStops.map { (item: PhotoStop) -> String in item.id })
        let secondIDs: Set<String> = Set(secondHomeStops.map { (item: PhotoStop) -> String in item.id })

        XCTAssertTrue(result.atUsualPlaceIDs.isSuperset(of: firstIDs), "the first home is daily life")
        XCTAssertTrue(result.atUsualPlaceIDs.isSuperset(of: secondIDs), "the second home is daily life")
        XCTAssertEqual(result.trips, [tripStops.map { (item: PhotoStop) -> String in item.id }])
        XCTAssertTrue(result.frequentPlaces.isEmpty, "a home is no frequent place")
    }

    /// Someone who takes few photos moves to a new city: the new home's photo
    /// days are a few days apart with no day at the old home between them,
    /// so they are no separate visits and the new home stays daily life.
    func testASparseNewHomeAfterAMoveIsNoFrequentPlace() {
        var oldHomeStops: [PhotoStop] = []
        for day in stride(from: 0, to: 220, by: 3) {
            oldHomeStops.append(stop("old-\(day)", day: day, hour: 12, at: home))
        }
        var newHomeStops: [PhotoStop] = []
        for day in stride(from: 222, to: 330, by: 4) {
            newHomeStops.append(stop("new-\(day)", day: day, hour: 11, at: munich))
            newHomeStops.append(stop("new-\(day)-b", day: day, hour: 15, at: munich))
        }
        let result: TripSegmenter.Result = TripSegmenter().segment(oldHomeStops + newHomeStops)

        XCTAssertTrue(result.trips.isEmpty, "a move makes no trips")
        XCTAssertTrue(result.atUsualPlaceIDs.isSuperset(of: Set(newHomeStops.map { (item: PhotoStop) -> String in item.id })))
        XCTAssertTrue(result.frequentPlaces.isEmpty)
    }

    private func stop(_ id: String, day: Int, hour: Double, at place: GeoPoint) -> PhotoStop {
        let seconds: Double = Double(day) * 86_400 + hour * 3_600
        return PhotoStop(id: id, date: origin.addingTimeInterval(seconds), coordinate: place)
    }
}
