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

    /// Someone who works at a site 70 km away for some weeks, Monday to
    /// Friday, home every weekend: the site is like a second home, so the
    /// work weeks are daily life, not one trip each, and no frequent place.
    func testAWeeklyCommuteToAFarWorkSiteIsNoTrip() {
        let cases: [(libraryDays: Int, firstWeek: Int, weeks: Int)] = [
            (libraryDays: 3 * 365, firstWeek: 60, weeks: 26),
            (libraryDays: 365, firstWeek: 20, weeks: 13),
            (libraryDays: 2 * 365, firstWeek: 40, weeks: 19)
        ]
        for entry in cases {
            let workDays: Range<Int> = (entry.firstWeek * 7)..<((entry.firstWeek + entry.weeks) * 7)
            var homeStops: [PhotoStop] = []
            var workStops: [PhotoStop] = []
            for day in 0..<entry.libraryDays {
                let weekday: Int = day % 7
                if workDays.contains(day), weekday < 5 {
                    workStops.append(stop("work-\(day)-a", day: day, hour: 9, at: nearTown))
                    workStops.append(stop("work-\(day)-b", day: day, hour: 17, at: nearTown))
                } else if workDays.contains(day) || day % 3 == 0 {
                    homeStops.append(stop("home-\(day)", day: day, hour: 12, at: home))
                }
            }
            let result: TripSegmenter.Result = TripSegmenter().segment(homeStops + workStops)
            let label: String = "\(entry.weeks) weeks in \(entry.libraryDays) days"

            XCTAssertTrue(result.trips.isEmpty, "\(label): \(result.trips.count) trips")
            XCTAssertTrue(result.atUsualPlaceIDs.isSuperset(of: Set(workStops.map { (item: PhotoStop) -> String in item.id })), label)
            XCTAssertTrue(result.frequentPlaces.isEmpty, label)
        }
    }

    /// The same commute, Monday to Friday, for half a year with a two-week
    /// holiday every seven or eight weeks: still daily life, no trip per
    /// stretch of work weeks. (A single week off never leaves a whole week
    /// of the finder's, which runs Thursday to Wednesday, without photos.)
    func testACommuteWithATwoWeekHolidayNowAndThenIsNoTrip() {
        // 1 January 1970 was a Thursday, so this day of the test is a Monday.
        let firstDay: Int = 285
        XCTAssertEqual(Int((origin.timeIntervalSince1970 + Double(firstDay) * 86_400 + 9 * 3_600) / 86_400) % 7, 4)
        for everyWeeks in [7, 8] {
            var homeStops: [PhotoStop] = []
            var workStops: [PhotoStop] = []
            for day in 0..<(2 * 365) {
                let offset: Int = day - firstDay
                let inWork: Bool = offset >= 0 && offset < 26 * 7
                let holiday: Bool = inWork && (offset / 7) % everyWeeks >= everyWeeks - 2
                if inWork, !holiday, offset % 7 < 5 {
                    workStops.append(stop("work-\(day)-a", day: day, hour: 9, at: nearTown))
                    workStops.append(stop("work-\(day)-b", day: day, hour: 17, at: nearTown))
                } else if inWork || day % 3 == 0 {
                    homeStops.append(stop("home-\(day)", day: day, hour: 12, at: home))
                }
            }
            let result: TripSegmenter.Result = TripSegmenter().segment(homeStops + workStops)
            let label: String = "a two-week holiday every \(everyWeeks) weeks"

            XCTAssertTrue(result.trips.isEmpty, "\(label): \(result.trips.count) trips")
            XCTAssertTrue(result.frequentPlaces.isEmpty, label)
        }
    }

    /// A second home 250 km away, one week in every four for a year, photos
    /// every day at both: both are daily life.
    func testASecondHomeOneWeekInFourStaysDailyLife() {
        var homeStops: [PhotoStop] = []
        var secondStops: [PhotoStop] = []
        for day in 0..<365 {
            if (day / 7) % 4 == 3 {
                secondStops.append(stop("second-\(day)-a", day: day, hour: 10, at: hamburg))
                secondStops.append(stop("second-\(day)-b", day: day, hour: 16, at: hamburg))
            } else {
                homeStops.append(stop("home-\(day)-a", day: day, hour: 10, at: home))
                homeStops.append(stop("home-\(day)-b", day: day, hour: 16, at: home))
            }
        }
        let result: TripSegmenter.Result = TripSegmenter().segment(homeStops + secondStops)

        XCTAssertTrue(result.trips.isEmpty, "\(result.trips.count) trips")
        XCTAssertTrue(result.frequentPlaces.isEmpty)
    }

    private func stop(_ id: String, day: Int, hour: Double, at place: GeoPoint) -> PhotoStop {
        let seconds: Double = Double(day) * 86_400 + hour * 3_600
        return PhotoStop(id: id, date: origin.addingTimeInterval(seconds), coordinate: place)
    }
}
