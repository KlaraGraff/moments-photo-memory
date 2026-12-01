import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// Names each synthetic place after its rounded latitude and counts lookups.
private actor LeftoverNamingGeocoder: ImportGeocoder {
    private(set) var calls = 0

    func reverseGeocode(coordinate: GeoPoint) async throws -> ImportGeocodeResult {
        calls += 1
        let index: Int = Int((coordinate.latitude * 10).rounded())
        return ImportGeocodeResult(city: "City \(index)", area: "Area \(index)", timeZoneIdentifier: "Europe/Berlin")
    }
}

/// Answers like a lookup over open water: a place, but no time zone.
private struct OpenSeaGeocoder: ImportGeocoder {
    func reverseGeocode(coordinate: GeoPoint) async throws -> ImportGeocodeResult {
        ImportGeocodeResult(city: "Synthetic Sea")
    }
}

/// Answers with one fixed zone, the way a lookup names a city's real zone.
private struct FixedZoneGeocoder: ImportGeocoder {
    let zoneIdentifier: String

    func reverseGeocode(coordinate: GeoPoint) async throws -> ImportGeocodeResult {
        ImportGeocodeResult(city: "Synthetic City", area: "Synthetic Area", timeZoneIdentifier: zoneIdentifier)
    }
}

/// The background place-name backfill: places close together share one
/// lookup, open sea gets a zone from its longitude, and a trip follows the
/// capture dates the backfill corrects.
@MainActor
final class PlaceNameBackfillLeftoverTests: XCTestCase {
    private func cityNames(in container: ModelContainer) throws -> [String: String] {
        let cityKind: String = PlaceKind.city.rawValue
        let places: [Place] = try ModelContext(container).fetch(FetchDescriptor<Place>(predicate: #Predicate { $0.kindRaw == cityKind }))
        return Dictionary(uniqueKeysWithValues: places.map { (place: Place) -> (String, String) in (place.id, place.name) })
    }

    func testCitiesCloseTogetherShareOneLookup() async throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let context = container.mainContext
        // a and b are about 1 km apart; c is about 30 km away.
        context.insert(Place(id: "city-a", name: "", kind: .city, latitude: 0.300, longitude: 0.200))
        context.insert(Place(id: "city-b", name: "", kind: .city, latitude: 0.309, longitude: 0.200))
        context.insert(Place(id: "city-c", name: "", kind: .city, latitude: 0.570, longitude: 0.200))
        try context.save()

        let geocoder = LeftoverNamingGeocoder()
        let named: Int = try await PlaceNameBackfill(geocoder: geocoder, geocodeCache: ImportGeocodeCache(), pace: {}).run(container: container)
        let calls: Int = await geocoder.calls

        XCTAssertEqual(named, 3)
        XCTAssertEqual(calls, 2, "Two cities 1 km apart must share one lookup")
        let names: [String: String] = try cityNames(in: container)
        XCTAssertEqual(names["city-a"], "City 3")
        XCTAssertEqual(names["city-b"], "City 3", "The nearby city takes the answer it shares")
        XCTAssertEqual(names["city-c"], "City 6")
    }

    func testAnAnswerFromAnEarlierRunIsReusedNearby() async throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let context = container.mainContext
        context.insert(Place(id: "city-near", name: "", kind: .city, latitude: 0.304, longitude: 0.200))
        try context.save()
        let cache = ImportGeocodeCache()
        await cache.insert(
            ImportGeocodeResult(city: "Known City", area: "Known Area", timeZoneIdentifier: "Europe/Berlin"),
            for: GeoPoint(latitude: 0.300, longitude: 0.200)
        )

        let geocoder = LeftoverNamingGeocoder()
        let named: Int = try await PlaceNameBackfill(geocoder: geocoder, geocodeCache: cache, pace: {}).run(container: container)
        let calls: Int = await geocoder.calls

        XCTAssertEqual(named, 1)
        XCTAssertEqual(calls, 0, "A cached answer 450 m away needs no new lookup")
        XCTAssertEqual(try cityNames(in: container)["city-near"], "Known City")
    }

    func testAnAnswerWithoutACityIsNotSharedNearby() async throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let context = container.mainContext
        context.insert(Place(id: "city-coast", name: "", kind: .city, latitude: 0.304, longitude: 0.200))
        try context.save()
        let cache = ImportGeocodeCache()
        await cache.insert(ImportGeocodeResult(), for: GeoPoint(latitude: 0.300, longitude: 0.200))

        let geocoder = LeftoverNamingGeocoder()
        _ = try await PlaceNameBackfill(geocoder: geocoder, geocodeCache: cache, pace: {}).run(container: container)
        let calls: Int = await geocoder.calls

        XCTAssertEqual(calls, 1, "Open water nearby says nothing about this place")
        XCTAssertEqual(try cityNames(in: container)["city-coast"], "City 3")
    }

    /// The hours east of UTC for a longitude whose nautical zone is ten hours
    /// away from this Mac's zone, so the test can tell the two apart.
    private func longitudeTenHoursAway(from deviceZone: TimeZone, at date: Date) -> Double {
        let deviceHours: Int = deviceZone.secondsFromGMT(for: date) / 3_600
        let shifted: Int = deviceHours + 10
        let wrapped: Int = shifted > 12 ? shifted - 24 : shifted
        return Double(wrapped) * 15
    }

    func testOpenSeaGetsTheNauticalZoneInsteadOfThisMacs() async throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let context = container.mainContext
        let deviceZone: TimeZone = .autoupdatingCurrent
        var deviceCalendar: Calendar = Calendar(identifier: .gregorian)
        deviceCalendar.timeZone = deviceZone
        let date: Date = try XCTUnwrap(deviceCalendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 18)))
        let deviceDayKey: String = UserGroupRuleSet.localDayKey(for: date, calendar: deviceCalendar)
        let longitude: Double = longitudeTenHoursAway(from: deviceZone, at: date)
        let seaIdentifier: String = NauticalTimeZone.identifier(longitude: longitude)
        let seaZone: TimeZone = try XCTUnwrap(TimeZone(identifier: seaIdentifier))
        XCTAssertNotEqual(seaZone.secondsFromGMT(for: date), deviceZone.secondsFromGMT(for: date))

        let city = Place(id: "sea-city", name: "", kind: .city, latitude: 0.3, longitude: longitude)
        let absolute = MediaItem(
            id: "sea-absolute",
            captureDate: date,
            place: city,
            localDayKey: deviceDayKey,
            timeZoneIdentifier: deviceZone.identifier,
            timeConfidenceRaw: ImportTimeConfidence.zoneUnknown.rawValue
        )
        let wallClock = MediaItem(
            id: "sea-wallclock",
            captureDate: date,
            place: city,
            localDayKey: deviceDayKey,
            captureDateHintUTC: date,
            timeZoneIdentifier: deviceZone.identifier,
            timeConfidenceRaw: ImportTimeConfidence.zoneUnknown.rawValue
        )
        context.insert(city)
        context.insert(absolute)
        context.insert(wallClock)
        try context.save()

        let named: Int = try await PlaceNameBackfill(geocoder: OpenSeaGeocoder(), geocodeCache: ImportGeocodeCache(), pace: {}).run(container: container)
        XCTAssertEqual(named, 1)

        let repaired: [MediaItem] = try ModelContext(container).fetch(FetchDescriptor<MediaItem>())
        var seaCalendar: Calendar = Calendar(identifier: .gregorian)
        seaCalendar.timeZone = seaZone
        let repairedAbsolute: MediaItem = try XCTUnwrap(repaired.first { $0.id == "sea-absolute" })
        XCTAssertEqual(repairedAbsolute.timeZoneIdentifier, seaIdentifier)
        XCTAssertEqual(repairedAbsolute.localDayKey, UserGroupRuleSet.localDayKey(for: date, calendar: seaCalendar))
        XCTAssertEqual(repairedAbsolute.captureDate, date, "An absolute date does not move")
        XCTAssertEqual(repairedAbsolute.timeConfidence, .zoneUnknown, "A zone from the longitude is still a guess")

        let repairedWallClock: MediaItem = try XCTUnwrap(repaired.first { $0.id == "sea-wallclock" })
        let expectedDate: Date = ImportOrganizer.resolveWallClockDate(date, in: seaZone)
        XCTAssertEqual(repairedWallClock.timeZoneIdentifier, seaIdentifier)
        XCTAssertEqual(repairedWallClock.captureDate, expectedDate, "The camera clock is read in the sea zone")
        XCTAssertEqual(repairedWallClock.localDayKey, UserGroupRuleSet.localDayKey(for: expectedDate, calendar: seaCalendar))
    }

    func testATripFollowsTheCaptureDatesTheBackfillCorrects() async throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let context = container.mainContext
        let deviceZone: TimeZone = .autoupdatingCurrent
        var deviceCalendar: Calendar = Calendar(identifier: .gregorian)
        deviceCalendar.timeZone = deviceZone
        let early: Date = try XCTUnwrap(deviceCalendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 9)))
        let late: Date = try XCTUnwrap(deviceCalendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 18)))
        let deviceSeconds: Int = deviceZone.secondsFromGMT(for: early)
        let away: TimeZone = try XCTUnwrap(TimeZone(secondsFromGMT: deviceSeconds + 10 * 3_600))

        let city = Place(id: "trip-city", name: "", kind: .city, latitude: 0.3, longitude: 0.2)
        // Start and end sit on the photos, as the import set them.
        let followed = Trip(id: "trip-followed", name: "Synthetic Trip", startDate: early, endDate: late)
        // A start someone set a week earlier than the photos.
        let handSetStart: Date = early.addingTimeInterval(-7 * 86_400)
        let widened = Trip(id: "trip-widened", name: "Synthetic Wide Trip", startDate: handSetStart, endDate: late)
        context.insert(city)
        context.insert(followed)
        context.insert(widened)
        for (index, trip) in [followed, widened].enumerated() {
            for (offset, date) in [early, late].enumerated() {
                let item = MediaItem(
                    id: "trip-photo-\(index)-\(offset)",
                    captureDate: date,
                    tripID: trip.id,
                    place: city,
                    trip: trip,
                    captureDateHintUTC: date,
                    timeZoneIdentifier: deviceZone.identifier,
                    timeConfidenceRaw: ImportTimeConfidence.zoneUnknown.rawValue
                )
                context.insert(item)
            }
        }
        try context.save()

        let geocoder = FixedZoneGeocoder(zoneIdentifier: away.identifier)
        _ = try await PlaceNameBackfill(geocoder: geocoder, geocodeCache: ImportGeocodeCache(), pace: {}).run(container: container)

        let trips: [Trip] = try ModelContext(container).fetch(FetchDescriptor<Trip>())
        let expectedStart: Date = ImportOrganizer.resolveWallClockDate(early, in: away)
        let expectedEnd: Date = ImportOrganizer.resolveWallClockDate(late, in: away)
        XCTAssertNotEqual(expectedStart, early, "The test needs a zone that moves the photos")

        let afterFollowed: Trip = try XCTUnwrap(trips.first { $0.id == "trip-followed" })
        XCTAssertEqual(afterFollowed.startDate, expectedStart, "The start follows the corrected photos")
        XCTAssertEqual(afterFollowed.endDate, expectedEnd, "The end follows the corrected photos")

        let afterWidened: Trip = try XCTUnwrap(trips.first { $0.id == "trip-widened" })
        XCTAssertEqual(afterWidened.startDate, handSetStart, "A start set wider by hand stays")
        XCTAssertEqual(afterWidened.endDate, expectedEnd)
    }
}
