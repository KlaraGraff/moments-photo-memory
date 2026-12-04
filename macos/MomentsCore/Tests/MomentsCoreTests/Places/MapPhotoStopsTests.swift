import Foundation
import XCTest
@testable import MomentsCore

/// The map's photos as values: the Library filter, the order (date, then
/// id, undated first), hand-set locations and which photos the footprints
/// count. Synthetic points near 0,0.
final class MapPhotoStopsTests: XCTestCase {
    private let noon: Date = Date(timeIntervalSince1970: 1_700_000_000)

    private func fact(_ id: String, hours: Double?, _ latitude: Double?, _ longitude: Double?) -> MapPhotoFacts {
        MapPhotoFacts(id: id, date: hours.map { (value: Double) -> Date in noon.addingTimeInterval(value * 3_600) }, latitude: latitude, longitude: longitude)
    }

    func testOrderIsDateThenIdWithUndatedFirst() {
        let facts: [MapPhotoFacts] = [
            fact("c", hours: 2, 0.01, 0.01),
            fact("b", hours: 1, 0.02, 0.02),
            fact("a", hours: 1, 0.03, 0.03),
            fact("z", hours: nil, 0.04, 0.04),
        ]
        let ordered: [MapPhotoFacts] = MapPhotoStops.ordered(facts, visibleIDs: nil)
        XCTAssertEqual(ordered.map(\.id), ["z", "a", "b", "c"])
        let stops: [PhotoStop] = MapPhotoStops.stops(ordered, manualCoordinates: [:])
        XCTAssertEqual(stops.first?.date, .distantPast)
        XCTAssertEqual(stops.last?.coordinate, GeoPoint(latitude: 0.01, longitude: 0.01))
    }

    func testOnlyTheLibraryFilterResultIsShown() {
        let facts: [MapPhotoFacts] = [fact("kept", hours: 0, 0.001, 0.001), fact("removed", hours: 1, 0.002, 0.002)]
        XCTAssertEqual(MapPhotoStops.ordered(facts, visibleIDs: ["kept"]).map(\.id), ["kept"])
        XCTAssertTrue(MapPhotoStops.ordered(facts, visibleIDs: []).isEmpty)
        XCTAssertEqual(MapPhotoStops.ordered(facts, visibleIDs: nil).map(\.id), ["kept", "removed"])
    }

    func testHandSetLocationWinsAndPhotosWithoutAPlaceStayOffTheFootprints() {
        let facts: [MapPhotoFacts] = [
            fact("manual", hours: 0, nil, nil),
            fact("camera", hours: 1, 0.01, 0.01),
            fact("none", hours: 2, nil, nil),
            fact("half", hours: 3, 0.01, nil),
            fact("nan", hours: 4, .nan, 0.01),
        ]
        let manual: [String: GeoPoint] = ["manual": GeoPoint(latitude: 0.3, longitude: 0.3)]
        let ordered: [MapPhotoFacts] = MapPhotoStops.ordered(facts, visibleIDs: nil)
        let stops: [PhotoStop] = MapPhotoStops.stops(ordered, manualCoordinates: manual)
        XCTAssertEqual(stops.map(\.id), ["manual", "camera", "none", "half", "nan"])
        XCTAssertEqual(stops[0].coordinate, GeoPoint(latitude: 0.3, longitude: 0.3))
        XCTAssertNil(stops[2].coordinate)
        XCTAssertNil(stops[3].coordinate)
        // The pins keep a non-finite camera coordinate as the map always
        // did; the footprints leave it out.
        XCTAssertNotNil(stops[4].coordinate)
        let footprints: [PhotoStop] = MapPhotoStops.footprintStops(ordered, manualCoordinates: manual)
        XCTAssertEqual(footprints.map(\.id), ["manual", "camera"])
    }
}
