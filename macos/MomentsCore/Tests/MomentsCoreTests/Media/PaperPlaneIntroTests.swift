import Foundation
import XCTest
@testable import MomentsCore

final class PaperPlaneIntroTests: XCTestCase {
    func testStartsWithAnEmptyTrailAndAHiddenPlaneABitBack() {
        let frame = PaperPlaneIntro.frame(at: 0)
        XCTAssertTrue(frame.dots.allSatisfy { $0 == .hidden })
        XCTAssertEqual(frame.planeOpacity, 0)
        let back = hypot(frame.planeX - PaperPlaneIntro.restX, frame.planeY - PaperPlaneIntro.restY)
        XCTAssertEqual(back, PaperPlaneIntro.glide, accuracy: 0.001)
        // Back means down and to the left: the plane heads up and to the right.
        XCTAssertLessThan(frame.planeX, PaperPlaneIntro.restX)
        XCTAssertGreaterThan(frame.planeY, PaperPlaneIntro.restY)
    }

    func testEndsOnTheStillArtworkAndStaysThere() {
        for time in [PaperPlaneIntro.duration, PaperPlaneIntro.duration + 0.5, 60] {
            let frame = PaperPlaneIntro.frame(at: time)
            XCTAssertEqual(frame.planeX, PaperPlaneIntro.restX, accuracy: 0.0001)
            XCTAssertEqual(frame.planeY, PaperPlaneIntro.restY, accuracy: 0.0001)
            XCTAssertEqual(frame.planeScale, 1, accuracy: 0.0001)
            XCTAssertEqual(frame.planeOpacity, 1)
            XCTAssertEqual(frame.dots, Array(repeating: PaperPlaneIntro.DotState(scale: 1, opacity: 1), count: PaperPlaneIntro.dots.count))
        }
    }

    func testTheTrailWritesOnFromItsFarEndTowardThePlane() {
        let times = PaperPlaneIntro.dots.map(\.appearsAt)
        XCTAssertEqual(times, times.sorted())
        let radii = PaperPlaneIntro.dots.map(\.radius)
        XCTAssertEqual(radii, radii.sorted(), "dots grow toward the plane")
        // The last dot has finished growing before the plane settles.
        XCTAssertLessThanOrEqual(times[times.count - 1] + PaperPlaneIntro.dotGrowth, PaperPlaneIntro.duration)
    }

    /// Nothing moves backwards: the plane only glides forward (no overshoot)
    /// and no dot shrinks once it has started to appear.
    func testMovesOnlyForwardWithoutBounce() {
        var previous = PaperPlaneIntro.frame(at: 0)
        let angle = PaperPlaneIntro.heading * .pi / 180
        func along(_ frame: PaperPlaneIntro.Frame) -> Double {
            (frame.planeX - PaperPlaneIntro.restX) * cos(angle) + (frame.planeY - PaperPlaneIntro.restY) * sin(angle)
        }
        for step in 1...150 {
            let frame = PaperPlaneIntro.frame(at: Double(step) / 120)
            XCTAssertGreaterThanOrEqual(along(frame), along(previous) - 1e-9)
            XCTAssertLessThanOrEqual(along(frame), 1e-9, "the plane never passes its resting spot")
            XCTAssertGreaterThanOrEqual(frame.planeScale, previous.planeScale - 1e-9)
            for (now, before) in zip(frame.dots, previous.dots) {
                XCTAssertGreaterThanOrEqual(now.scale, before.scale - 1e-9)
                XCTAssertGreaterThanOrEqual(now.opacity, before.opacity - 1e-9)
            }
            previous = frame
        }
    }

    /// The still frame is the app icon: same dots, same plane placement.
    func testMatchesTheAppIconArtwork() throws {
        let svgURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // .../MomentsCoreTests/Media
            .deletingLastPathComponent()  // .../Tests/MomentsCoreTests
            .deletingLastPathComponent()  // .../MomentsCore/Tests
            .deletingLastPathComponent()  // .../macos/MomentsCore
            .deletingLastPathComponent()  // .../macos
            .appendingPathComponent("Sources/Moments/AppIcon.icon/Assets/art-light.svg")
        let svg = try String(contentsOf: svgURL, encoding: .utf8)

        let circle = try NSRegularExpression(pattern: #"<circle cx="([-\d.]+)" cy="([-\d.]+)" r="([-\d.]+)""#)
        let circles = circle.matches(in: svg, range: NSRange(svg.startIndex..., in: svg)).map { match in
            (1...3).map { Double(svg[Range(match.range(at: $0), in: svg)!])! }
        }
        XCTAssertEqual(circles.count, PaperPlaneIntro.dots.count)
        for (values, dot) in zip(circles, PaperPlaneIntro.dots) {
            XCTAssertEqual(values[0], dot.x, accuracy: 0.001)
            XCTAssertEqual(values[1], dot.y, accuracy: 0.001)
            XCTAssertEqual(values[2], dot.radius, accuracy: 0.001)
        }

        let transform = try NSRegularExpression(pattern: #"translate\(([-\d.]+) ([-\d.]+)\) rotate\(([-\d.]+)\) scale\(([-\d.]+)\)"#)
        let match = try XCTUnwrap(transform.firstMatch(in: svg, range: NSRange(svg.startIndex..., in: svg)))
        let values = (1...4).map { Double(svg[Range(match.range(at: $0), in: svg)!])! }
        XCTAssertEqual(values[0], PaperPlaneIntro.restX, accuracy: 0.001)
        XCTAssertEqual(values[1], PaperPlaneIntro.restY, accuracy: 0.001)
        XCTAssertEqual(values[2], PaperPlaneIntro.heading, accuracy: 0.001)
        XCTAssertEqual(values[3], PaperPlaneIntro.planeUnit, accuracy: 0.001)
    }
}
