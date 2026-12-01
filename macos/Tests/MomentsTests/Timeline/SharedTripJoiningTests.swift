import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// Her own photos and a trip he shared with her, on her Mac, with synthetic
/// data near 0,0: which trips came from his Mac, her photos joining it with
/// Undo, "No thanks", taking hers back out, and edits that never move his.
@MainActor
final class SharedTripJoiningTests: XCTestCase {
    private var container: ModelContainer?
    private var defaults: UserDefaults!
    private var suiteName = ""

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 2026-08-`day` at `hour` UTC.
    private func day(_ day: Int, hour: Int = 12) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 8, day: day, hour: hour))!
    }

    override func setUp() {
        super.setUp()
        suiteName = "SharedTripJoiningTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        container = nil
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeContext() throws -> ModelContext {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        return container.mainContext
    }

    private func session(_ context: ModelContext) -> TripEdits.Session {
        TripEdits.Session(context: context, calendar: utc, defaults: defaults)
    }

    /// A photo near 0,0 on 2026-08-`on`; `his` marks one from the other Mac.
    @discardableResult
    private func photo(_ id: String, on date: Int, hour: Int = 12, trip: Trip?, his: Bool = false, in context: ModelContext) -> MediaItem {
        let item = MediaItem(
            id: id, captureDate: day(date, hour: hour), latitude: 0.01, longitude: 0.01,
            width: 4000, height: 3000, title: id, tripID: trip?.id, trip: trip, localDayKey: String(format: "2026-08-%02d", date)
        )
        if his { item.sourceRaw = SyncModelCoding.sharedSourceRaw }
        context.insert(item)
        return item
    }

    private func items(_ context: ModelContext) throws -> [MediaItem] {
        try context.fetch(FetchDescriptor<MediaItem>())
    }

    private func tripID(of id: String, in context: ModelContext) throws -> String? {
        try items(context).first { $0.id == id }?.tripID
    }

    /// His trip t1 (10th–12th, two photos) and her own trip with three
    /// photos of the same days.
    private func seed(_ context: ModelContext) throws -> (his: Trip, hers: Trip) {
        let his = Trip(id: "t1", name: "Seaside", startDate: day(10, hour: 0), endDate: day(12, hour: 23))
        let hers = Trip(id: "her-trip", name: "Beach", startDate: day(10, hour: 0), endDate: day(11, hour: 23))
        context.insert(his)
        context.insert(hers)
        photo("m1", on: 10, trip: his, his: true, in: context)
        photo("m2", on: 12, trip: his, his: true, in: context)
        photo("h1", on: 10, hour: 14, trip: hers, in: context)
        photo("h2", on: 11, trip: hers, in: context)
        photo("h3", on: 11, hour: 15, trip: hers, in: context)
        try context.save()
        return (his, hers)
    }

    // MARK: Received trips and offers

    func testATripHoldingHisPhotosIsReceivedUnlessThisMacSharesIt() throws {
        let context = try makeContext()
        let trips = try seed(context)
        let all = try items(context)
        let tripsList: [Trip] = [trips.his, trips.hers]
        XCTAssertEqual(SharedTripJoining.receivedTripIDs(items: all, trips: tripsList, sharedOut: []), ["t1"])
        XCTAssertEqual(SharedTripJoining.receivedTripIDs(items: all, trips: tripsList, sharedOut: ["t1"]), [], "on his Mac his own shared trip is not received")
    }

    func testHerPhotosOfTheSameDaysAreOfferedForHisTrip() async throws {
        let context = try makeContext()
        _ = try seed(context)
        let all = try items(context)
        let offers = await SharedTripJoining.offers(items: all, received: ["t1"], defaults: defaults)
        XCTAssertEqual(offers["t1"]?.photoIDs, ["h1", "h2", "h3"])
        XCTAssertEqual(offers["t1"]?.emptiedTripIDs, ["her-trip"])
    }

    func testNoThanksIsRememberedForThesePhotos() async throws {
        let context = try makeContext()
        _ = try seed(context)
        let all = try items(context)
        let first = await SharedTripJoining.offers(items: all, received: ["t1"], defaults: defaults)
        let offer = try XCTUnwrap(first["t1"])
        SharedTripJoining.decline(offer, defaults: defaults)
        let again = await SharedTripJoining.offers(items: all, received: ["t1"], defaults: defaults)
        XCTAssertNil(again["t1"])
    }

    // MARK: Joining

    func testJoiningMergesHerTripIntoHisAndUndoBringsItBack() async throws {
        let context = try makeContext()
        let trips = try seed(context)
        let all = try items(context)
        let offers = await SharedTripJoining.offers(items: all, received: ["t1"], defaults: defaults)
        let edit = session(context)
        let offer = try XCTUnwrap(offers["t1"])
        let joined = SharedTripJoining.join(offer, into: trips.his, session: edit)

        XCTAssertEqual(joined, 3)
        for id in ["h1", "h2", "h3", "m1", "m2"] {
            XCTAssertEqual(try tripID(of: id, in: context), "t1", id)
        }
        XCTAssertFalse(try context.fetch(FetchDescriptor<Trip>()).contains { $0.id == "her-trip" }, "her trip merged into his")

        TripEdits.undo(edit.undo, context: context, defaults: defaults)
        for id in ["h1", "h2", "h3"] {
            XCTAssertEqual(try tripID(of: id, in: context), "her-trip", id)
        }
        XCTAssertEqual(try tripID(of: "m1", in: context), "t1")
    }

    func testTakingHerPhotosOutLeavesHisAndMakesATripOfHerOwn() throws {
        let context = try makeContext()
        let trips = try seed(context)
        TripEdits.add(["h1", "h2"], to: trips.his, session: session(context))

        let own = SharedTripJoining.takeOutOwnPhotos(from: trips.his, session: session(context))
        let ownID = try XCTUnwrap(own?.id)
        XCTAssertEqual(try tripID(of: "h1", in: context), ownID)
        XCTAssertEqual(try tripID(of: "h2", in: context), ownID)
        XCTAssertEqual(try tripID(of: "m1", in: context), "t1")
        XCTAssertEqual(try tripID(of: "m2", in: context), "t1")
    }

    // MARK: His photos never move here

    func testNewDatesNeverMoveHisPhotos() throws {
        let context = try makeContext()
        let trips = try seed(context)
        // Narrowed to the 10th: his photo on the 12th stays.
        _ = TripEdits.changeDates(of: trips.his, start: day(10), end: day(10), session: session(context), locked: [])
        XCTAssertEqual(try tripID(of: "m2", in: context), "t1")
    }

    func testTakingADayOutLeavesHisPhotosOfThatDay() throws {
        let context = try makeContext()
        let trips = try seed(context)
        TripEdits.add(["h1"], to: trips.his, session: session(context))
        TripEdits.removeDay("2026-08-10", from: trips.his, session: session(context))
        XCTAssertNil(try tripID(of: "h1", in: context), "her photo of that day leaves")
        XCTAssertEqual(try tripID(of: "m1", in: context), "t1", "his stays")
    }

    func testSplittingLeavesHisPhotosInTheFirstPart() throws {
        let context = try makeContext()
        let trips = try seed(context)
        TripEdits.add(["h2"], to: trips.his, session: session(context))
        let part = TripEdits.split(trips.his, at: "2026-08-11", session: session(context))
        XCTAssertEqual(try tripID(of: "h2", in: context), part?.id)
        XCTAssertEqual(try tripID(of: "m2", in: context), "t1")
    }
}
