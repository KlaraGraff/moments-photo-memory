import Foundation
import XCTest
@testable import MomentsCore

/// Long stays (`TripSegmenter.Result.stays`): a stay away that was daily life
/// there and ended with coming back, and how it shows (`LongStayLayout`).
final class TripSegmenterStayTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)
    private let home = GeoPoint(latitude: 52.52, longitude: 13.40)
    private let lisbon = GeoPoint(latitude: 38.72, longitude: -9.14)
    private let paris = GeoPoint(latitude: 48.86, longitude: 2.35)
    private let rome = GeoPoint(latitude: 41.90, longitude: 12.50)
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return calendar
    }

    // MARK: - Finding stays

    /// An exchange term in Paris (few weekday photos, busy weekends) with
    /// three outings: one stay, its photos daily life, the outings trips
    /// inside its days.
    func testAnExchangeTermIsAStayWithItsOutings() throws {
        let scenario: SyntheticScenario = try XCTUnwrap(scenario(named: "exchange-semester"))
        let result: TripSegmenter.Result = TripSegmenter().segment(scenario.photos.map(\.stop))

        XCTAssertEqual(result.stays.count, 1)
        let stay: TripSegmenter.Stay = try XCTUnwrap(result.stays.first)
        XCTAssertFalse(stay.looksLikeTravel)
        XCTAssertTrue(result.atUsualPlaceIDs.isSuperset(of: Set(stay.photoIDs)))
        // Every photo of the term's days that is no outing belongs to the
        // stay, with or without a location (the term is days 120 to 209).
        let parisIDs: [String] = scenario.photos
            .filter { (photo: SyntheticPhoto) -> Bool in
                let day: Int = Int((photo.date.timeIntervalSince(SyntheticLibrary.baseDate) / 86_400).rounded(.down))
                return photo.truthTrip == nil && (120..<210).contains(day)
            }
            .map(\.id)
        let missing: Set<String> = Set(parisIDs).subtracting(stay.photoIDs)
        let extra: Set<String> = Set(stay.photoIDs).subtracting(parisIDs)
        XCTAssertTrue(missing.isEmpty, "\(missing.count) Paris photos left out: \(missing.sorted().prefix(5))")
        XCTAssertTrue(extra.isEmpty, "\(extra.count) other photos in the stay: \(extra.sorted().prefix(5))")
        let trips: [(id: String, start: Date, end: Date)] = tripSpans(result, scenario: scenario)
        let outings: [String] = LongStayLayout.outings(from: stay.firstDate, to: stay.lastDate, among: trips, calendar: utc)
        XCTAssertEqual(outings.count, 3, "Prague, Vienna and Copenhagen")
    }

    /// A work posting with sparse photos is a stay too, with its one trip.
    func testAWorkPostingIsAStay() throws {
        let scenario: SyntheticScenario = try XCTUnwrap(scenario(named: "work-posting"))
        let result: TripSegmenter.Result = TripSegmenter().segment(scenario.photos.map(\.stop))

        XCTAssertEqual(result.stays.count, 1)
        XCTAssertEqual(result.stays.first?.looksLikeTravel, false)
    }

    /// Three months photographed almost every day, many photos a day: a stay
    /// that may as well have been one trip, so it says so.
    func testASlowTravelIsAStayThatLooksLikeTravel() throws {
        let scenario: SyntheticScenario = try XCTUnwrap(scenario(named: "slow-travel"))
        let result: TripSegmenter.Result = TripSegmenter().segment(scenario.photos.map(\.stop))

        XCTAssertEqual(result.stays.count, 1)
        XCTAssertEqual(result.stays.first?.looksLikeTravel, true)
    }

    /// Once the person said such a stay was a trip, it is a trip: no stay,
    /// and its photos are in trips.
    func testASlowTravelIsATripOnceThePersonSaidSo() throws {
        let scenario: SyntheticScenario = try XCTUnwrap(scenario(named: "slow-travel"))
        var segmenter = TripSegmenter()
        var book = KnownPlaceBook()
        book.longStaysThatLookLikeTravel = .trip
        book.apply(to: &segmenter)
        let result: TripSegmenter.Result = segmenter.segment(scenario.photos.map(\.stop))

        XCTAssertTrue(result.stays.isEmpty)
        let truth: Set<String> = Set(scenario.truthTrips.flatMap { (trip: [String]) -> [String] in trip })
        let found: Set<String> = Set(result.trips.flatMap { (trip: [String]) -> [String] in trip })
        XCTAssertGreaterThan(Double(truth.intersection(found).count), 0.9 * Double(truth.count))
    }

    /// The answer only turns stays that ended back home into trips: two
    /// months photographed every day somewhere the person then stayed on is
    /// where they live now, not one long trip.
    func testTheTripAnswerLeavesAStayThatGoesOnAlone() {
        var stops: [PhotoStop] = []
        for day in 0..<200 where day % 2 == 0 {
            stops.append(stop("home-\(day)", day: day, hour: 12, at: home))
        }
        for day in 200..<260 {
            for index in 0..<6 {
                stops.append(stop("lisbon-\(day)-\(index)", day: day, hour: 9 + Double(index) * 2, at: lisbon))
            }
        }
        var segmenter = TripSegmenter()
        var book = KnownPlaceBook()
        book.longStaysThatLookLikeTravel = .trip
        book.apply(to: &segmenter)
        let answered: TripSegmenter.Result = segmenter.segment(stops)
        let unanswered: TripSegmenter.Result = TripSegmenter().segment(stops)

        XCTAssertEqual(answered.trips, unanswered.trips)
        let inTrips: Int = answered.trips.flatMap { (trip: [String]) -> [String] in trip }
            .filter { (id: String) -> Bool in id.hasPrefix("lisbon-") }
            .count
        XCTAssertLessThan(inTrips, 60, "the move is no trip")
    }

    /// The answer "a long stay" changes nothing in the trips.
    func testAnsweringStayKeepsTheStay() throws {
        let scenario: SyntheticScenario = try XCTUnwrap(scenario(named: "slow-travel"))
        var segmenter = TripSegmenter()
        var book = KnownPlaceBook()
        book.longStaysThatLookLikeTravel = .stay
        book.apply(to: &segmenter)
        let answered: TripSegmenter.Result = segmenter.segment(scenario.photos.map(\.stop))
        let unanswered: TripSegmenter.Result = TripSegmenter().segment(scenario.photos.map(\.stop))

        XCTAssertEqual(answered, unanswered)
    }

    /// A stay at a place the person named is daily life and no stay.
    func testAStayAtANamedPlaceIsNoStay() throws {
        let scenario: SyntheticScenario = try XCTUnwrap(scenario(named: "exchange-semester"))
        var segmenter = TripSegmenter()
        segmenter.knownPlaces = [paris]
        let result: TripSegmenter.Result = segmenter.segment(scenario.photos.map(\.stop))

        XCTAssertTrue(result.stays.isEmpty)
    }

    /// Someone who moved away and never came back lives there now: no stay.
    func testAStayThatRunsToTheEndOfTheLibraryIsNoStay() {
        var stops: [PhotoStop] = []
        for day in 0..<200 where day % 2 == 0 {
            stops.append(stop("home-\(day)", day: day, hour: 12, at: home))
        }
        for day in 200..<260 where day % 3 == 0 {
            stops.append(stop("lisbon-\(day)", day: day, hour: 12, at: lisbon))
        }
        let result: TripSegmenter.Result = TripSegmenter().segment(stops)

        XCTAssertTrue(result.stays.isEmpty)
    }

    /// Two months away, a few days at home, two months away again: two stays.
    func testADayAtHomeSplitsAStayInTwo() {
        var stops: [PhotoStop] = []
        for day in 0..<365 {
            let away: Bool = (100..<160).contains(day) || (165..<225).contains(day)
            if away {
                guard day % 3 == 0 else { continue }
                stops.append(stop("lisbon-\(day)-a", day: day, hour: 11, at: lisbon))
                stops.append(stop("lisbon-\(day)-b", day: day, hour: 16, at: lisbon))
            } else {
                stops.append(stop("home-\(day)", day: day, hour: 12, at: home))
            }
        }
        let result: TripSegmenter.Result = TripSegmenter().segment(stops)

        XCTAssertEqual(result.stays.count, 2)
        XCTAssertTrue(result.trips.isEmpty)
        let first: Int = Int((result.stays.first?.lastDate.timeIntervalSince(origin) ?? 0) / 86_400)
        XCTAssertLessThan(first, 160)
    }

    /// Three weeks of backpacking through three cities, a week or so each,
    /// is one trip and no stay.
    func testThreeCitiesInThreeWeeksAreOneTripAndNoStay() {
        var stops: [PhotoStop] = []
        for day in 0..<365 {
            let place: GeoPoint?
            switch day {
            case 150..<158: place = lisbon
            case 158..<165: place = paris
            case 165..<173: place = rome
            default: place = nil
            }
            if let place {
                for index in 0..<10 {
                    stops.append(stop("trip-\(day)-\(index)", day: day, hour: 8 + Double(index), at: place))
                }
            } else {
                stops.append(stop("home-\(day)", day: day, hour: 12, at: home))
            }
        }
        let result: TripSegmenter.Result = TripSegmenter().segment(stops)

        XCTAssertTrue(result.stays.isEmpty)
        XCTAssertEqual(result.trips.count, 1)
    }

    // MARK: - Layout

    func testMonthsRoundToTheNearestMonth() {
        let start: Date = origin
        XCTAssertEqual(LongStayLayout.months(from: start, to: start.addingTimeInterval(110 * 86_400), calendar: utc), 4)
        XCTAssertEqual(LongStayLayout.months(from: start, to: start.addingTimeInterval(88 * 86_400), calendar: utc), 3)
        XCTAssertEqual(LongStayLayout.months(from: start, to: start.addingTimeInterval(20 * 86_400), calendar: utc), 1)
    }

    func testOutingsAreTheTripsWithinTheStaysDays() {
        let first: Date = origin
        let last: Date = origin.addingTimeInterval(60 * 86_400)
        let day: TimeInterval = 86_400
        let trips: [(id: String, start: Date, end: Date)] = [
            (id: "inside", start: origin.addingTimeInterval(10 * day), end: origin.addingTimeInterval(12 * day)),
            (id: "last-day", start: origin.addingTimeInterval(59 * day), end: origin.addingTimeInterval(60 * day + 3_600)),
            (id: "before", start: origin.addingTimeInterval(-3 * day), end: origin.addingTimeInterval(day)),
            (id: "after", start: origin.addingTimeInterval(58 * day), end: origin.addingTimeInterval(63 * day))
        ]
        XCTAssertEqual(LongStayLayout.outings(from: first, to: last, among: trips, calendar: utc), ["inside", "last-day"])
    }

    func testWeeksCountPhotoDaysAndMarkOutings() {
        let day: TimeInterval = 86_400
        // Midnight UTC, so a fraction of a day stays on its day.
        let midnight = Date(timeIntervalSince1970: 1_699_920_000)
        let photos: [Date] = [0.1, 0.5, 1.2, 8.3, 15.2, 15.6].map { (offset: Double) -> Date in midnight.addingTimeInterval(offset * day) }
        let outings: [(start: Date, end: Date)] = [(start: midnight.addingTimeInterval(9.4 * day), end: midnight.addingTimeInterval(10.5 * day))]
        let weeks: [LongStayLayout.Week] = LongStayLayout.weeks(
            photoDates: photos,
            outings: outings,
            from: midnight.addingTimeInterval(0.1 * day),
            to: midnight.addingTimeInterval(20.5 * day),
            calendar: utc
        )
        XCTAssertEqual(weeks.map(\.photoDays), [2, 1, 1])
        XCTAssertEqual(weeks.map(\.hasOuting), [false, true, false])
    }

    func testAStayShowsUntilMostOfItsPhotosAreInATrip() {
        let stay = TripSegmenter.Stay(centre: lisbon, photoIDs: ["a", "b", "c", "d"], firstDate: origin, lastDate: origin, looksLikeTravel: false)
        XCTAssertTrue(LongStayLayout.isShown(stay, tripPhotoIDs: ["a"]))
        XCTAssertFalse(LongStayLayout.isShown(stay, tripPhotoIDs: ["a", "b"]))
    }

    func testTheKeyStaysWhilePhotosMoveALittle() {
        let stay = TripSegmenter.Stay(centre: lisbon, photoIDs: ["a"], firstDate: origin, lastDate: origin, looksLikeTravel: false)
        let moved = TripSegmenter.Stay(
            centre: GeoPoint(latitude: lisbon.latitude + 0.01, longitude: lisbon.longitude),
            photoIDs: ["a", "b"],
            firstDate: origin.addingTimeInterval(3_600),
            lastDate: origin,
            looksLikeTravel: false
        )
        XCTAssertEqual(LongStayLayout.key(of: stay), LongStayLayout.key(of: moved))
    }

    func testTheAnswerIsKeptInTheBook() {
        var book = KnownPlaceBook()
        XCTAssertNil(KnownPlaceBook.decode(book.encoded()).longStaysThatLookLikeTravel)
        book.longStaysThatLookLikeTravel = .trip
        XCTAssertEqual(KnownPlaceBook.decode(book.encoded()).longStaysThatLookLikeTravel, .trip)
        // A book saved before the answer existed still reads.
        XCTAssertEqual(KnownPlaceBook.decode(#"{"places":[],"declined":[],"asked":[]}"#), KnownPlaceBook())
    }

    // MARK: - Helpers

    private func scenario(named name: String) -> SyntheticScenario? {
        SyntheticLibrary.longStayScenarios().first { (scenario: SyntheticScenario) -> Bool in scenario.name == name }
    }

    private func tripSpans(_ result: TripSegmenter.Result, scenario: SyntheticScenario) -> [(id: String, start: Date, end: Date)] {
        let dates: [String: Date] = Dictionary(
            scenario.photos.map { (photo: SyntheticPhoto) -> (String, Date) in (photo.id, photo.date) },
            uniquingKeysWith: { (first: Date, _: Date) -> Date in first }
        )
        return result.trips.enumerated().compactMap { (entry: (offset: Int, element: [String])) -> (id: String, start: Date, end: Date)? in
            let tripDates: [Date] = entry.element.compactMap { (id: String) -> Date? in dates[id] }
            guard let start = tripDates.min(), let end = tripDates.max() else { return nil }
            return (id: "trip-\(entry.offset)", start: start, end: end)
        }
    }

    /// The frequent places' photos come out as ids too, the same groups as
    /// `frequentPlaces`, and the result tells the home it read them against.
    func testFrequentPlacesComeWithTheirPhotoIDsAndTheHome() {
        let town = GeoPoint(latitude: 52.12, longitude: 11.63)
        let visitStarts: [Int] = [20, 75, 130, 190, 250, 310]
        var stops: [PhotoStop] = []
        for day in stride(from: 0, to: 365, by: 2) {
            let visiting: Bool = visitStarts.contains { (start: Int) -> Bool in (start..<(start + 3)).contains(day) }
            guard !visiting else { continue }
            stops.append(stop("home-\(day)", day: day, hour: 12, at: home))
        }
        for start in visitStarts {
            for day in start..<(start + 3) {
                for index in 0..<5 {
                    stops.append(stop("town-\(day)-\(index)", day: day, hour: 9 + Double(index), at: town))
                }
            }
        }
        let result: TripSegmenter.Result = TripSegmenter().segment(stops)
        let ordered: [PhotoStop] = stops.sorted { (left: PhotoStop, right: PhotoStop) -> Bool in
            left.date == right.date ? left.id < right.id : left.date < right.date
        }
        let fromIndices: [[String]] = result.frequentPlaces.map { (group: [Int]) -> [String] in
            group.map { (index: Int) -> String in ordered[index].id }
        }

        XCTAssertEqual(result.frequentPlaces.count, 1)
        XCTAssertEqual(result.frequentPlaceIDs, fromIndices)
        XCTAssertTrue(result.frequentPlaceIDs.first?.allSatisfy { (id: String) -> Bool in id.hasPrefix("town-") } ?? false)
        let distance: Double = result.home.map { (point: GeoPoint) -> Double in point.distance(to: home) } ?? .infinity
        XCTAssertLessThan(distance, 5_000)
    }

    private func stop(_ id: String, day: Int, hour: Double, at place: GeoPoint) -> PhotoStop {
        let seconds: Double = Double(day) * 86_400 + hour * 3_600
        return PhotoStop(id: id, date: origin.addingTimeInterval(seconds), coordinate: place)
    }
}
