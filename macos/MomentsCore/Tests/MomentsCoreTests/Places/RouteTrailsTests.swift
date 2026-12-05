import Foundation
import XCTest
@testable import MomentsCore

final class RouteTrailsTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)

    func testAChainBecomesOneLine() {
        let places = (0..<5).map { cluster("P\($0)", latitude: Double($0), longitude: Double($0)) }
        let hops: [RouteSegment] = (0..<4).map { segment(places[$0], places[$0 + 1]) }

        let trails = RouteTrails.trails(hops)

        XCTAssertEqual(trails.count, 1)
        XCTAssertEqual(trails[0].segmentIDs.count, 4)
        XCTAssertEqual(trails[0].points.count, 5)
        assertDrawsExactly(hops, as: trails)
    }

    func testALoopIsClosed() {
        let a = cluster("A", latitude: 0, longitude: 0)
        let b = cluster("B", latitude: 1, longitude: 0)
        let c = cluster("C", latitude: 0, longitude: 1)
        let hops = [segment(a, b), segment(b, c), segment(c, a)]

        let trails = RouteTrails.trails(hops)

        XCTAssertEqual(trails.count, 1)
        XCTAssertEqual(trails[0].points.first, trails[0].points.last)
        assertDrawsExactly(hops, as: trails)
    }

    func testAStarPairsItsLeavesThroughTheHub() {
        let home = cluster("home", latitude: 0, longitude: 0)
        let leaves = (0..<6).map { cluster("L\($0)", latitude: Double($0 + 1), longitude: 2) }
        let hops: [RouteSegment] = leaves.map { segment(home, $0) }

        let trails = RouteTrails.trails(hops)

        // Six ends: three lines is the fewest possible without drawing a
        // segment twice.
        XCTAssertEqual(trails.count, 3)
        assertDrawsExactly(hops, as: trails)
    }

    func testALoopHangingOffAChainIsSplicedIn() {
        // A - B - C chain, plus a loop B - D - E - B.
        let a = cluster("A", latitude: 0, longitude: 0)
        let b = cluster("B", latitude: 1, longitude: 0)
        let c = cluster("C", latitude: 2, longitude: 0)
        let d = cluster("D", latitude: 1, longitude: 1)
        let e = cluster("E", latitude: 2, longitude: 1)
        let hops = [segment(a, b), segment(b, c), segment(b, d), segment(d, e), segment(e, b)]

        let trails = RouteTrails.trails(hops)

        XCTAssertEqual(trails.count, 1)
        assertDrawsExactly(hops, as: trails)
    }

    func testSegmentsWithoutACentreAreLeftOut() {
        let a = cluster("A", latitude: 0, longitude: 0)
        let b = cluster("B", latitude: 1, longitude: 0)
        let nowhere = PlaceCluster(id: "X", level: .city, stopIDs: ["X"], center: nil, firstDate: origin)
        let hops = [segment(a, b), segment(b, nowhere)]

        let trails = RouteTrails.trails(hops)

        XCTAssertEqual(trails.flatMap(\.segmentIDs), ["A->B"])
        XCTAssertTrue(RouteTrails.trails([]).isEmpty)
    }

    func testRandomGraphsDrawEverySegmentOnceInFewLines() {
        var generator = SplitMix(seed: 7)
        for round in 0..<200 {
            let placeCount = 2 + Int(generator.next() % 40)
            let places = (0..<placeCount).map {
                cluster("R\(round)-\($0)", latitude: Double($0) * 0.5, longitude: Double(round % 50))
            }
            var seen: Set<String> = []
            var hops: [RouteSegment] = []
            let hopCount = Int(generator.next() % 120)
            for _ in 0..<hopCount {
                let first = Int(generator.next() % UInt64(placeCount))
                let second = Int(generator.next() % UInt64(placeCount))
                guard first != second else { continue }
                let key = [places[first].id, places[second].id].sorted().joined(separator: "|")
                guard seen.insert(key).inserted else { continue }
                hops.append(segment(places[first], places[second]))
            }

            let trails = RouteTrails.trails(hops)

            assertDrawsExactly(hops, as: trails)
            XCTAssertLessThanOrEqual(trails.count, hops.count)
            XCTAssertEqual(Set(trails.map(\.id)).count, trails.count)
        }
    }

    func testFourHundredLongestGlobeLinesBecomeFarFewerLines() {
        // A home with trips out and back, and trips that chain cities.
        let home = cluster("home", latitude: 0, longitude: 0)
        var hops: [RouteSegment] = []
        var previous = home
        for index in 0..<400 {
            let city = cluster("city-\(index)", latitude: Double(index % 80) - 40, longitude: Double(index) * 0.8 - 160)
            hops.append(segment(previous, city))
            // Every fourth city ends a trip back home.
            if index % 4 == 3 {
                hops.append(segment(city, home))
                previous = home
            } else {
                previous = city
            }
        }
        let drawn = MapRoutes.longest(MapRoutes(segments: hops, limit: .max).segments, limit: 400)

        let trails = RouteTrails.trails(drawn)

        assertDrawsExactly(drawn, as: trails)
        XCTAssertLessThan(trails.count, drawn.count / 4)
    }

    // MARK: - Helpers

    /// Every segment is drawn exactly once, and each pair of neighbouring
    /// points in a line is the two ends of the segment it names.
    private func assertDrawsExactly(
        _ hops: [RouteSegment],
        as trails: [RouteTrail],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let drawable = hops.filter { $0.from.center != nil && $0.to.center != nil }
        let byID: [String: RouteSegment] = Dictionary(uniqueKeysWithValues: drawable.map { ($0.id, $0) })
        let drawnIDs: [String] = trails.flatMap(\.segmentIDs)
        XCTAssertEqual(drawnIDs.count, drawable.count, "segment count", file: file, line: line)
        XCTAssertEqual(Set(drawnIDs), Set(byID.keys), "segments drawn", file: file, line: line)

        for trail in trails {
            XCTAssertEqual(trail.points.count, trail.segmentIDs.count + 1, file: file, line: line)
            XCTAssertEqual(trail.id, trail.segmentIDs.first, file: file, line: line)
            for (index, id) in trail.segmentIDs.enumerated() {
                guard let hop = byID[id], let from = hop.from.center, let to = hop.to.center else {
                    XCTFail("unknown segment \(id)", file: file, line: line)
                    continue
                }
                let ends: Set<GeoPoint> = [trail.points[index], trail.points[index + 1]]
                XCTAssertEqual(ends, [from, to], "segment \(id) ends", file: file, line: line)
            }
        }
    }

    private func cluster(_ id: String, latitude: Double = 0, longitude: Double = 0) -> PlaceCluster {
        PlaceCluster(
            id: id,
            level: .city,
            stopIDs: [id],
            center: GeoPoint(latitude: latitude, longitude: longitude),
            firstDate: origin
        )
    }

    private func segment(_ from: PlaceCluster, _ to: PlaceCluster) -> RouteSegment {
        RouteSegment(from: from, to: to, distanceMeters: 1_000)
    }
}

/// A small seeded generator so the random graphs are the same on every run.
private struct SplitMix {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value: UInt64 = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
