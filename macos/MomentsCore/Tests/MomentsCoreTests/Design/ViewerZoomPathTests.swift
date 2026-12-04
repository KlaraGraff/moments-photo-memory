import Foundation
import XCTest
@testable import MomentsCore

final class ViewerZoomPathTests: XCTestCase {
    private let window = CGRect(x: 0, y: 0, width: 1200, height: 800)
    private let photo = CGRect(x: 100, y: 80, width: 700, height: 520)

    func testFliesToACellInsideTheWindow() {
        XCTAssertTrue(ViewerZoomPath.canFly(cell: CGRect(x: 300, y: 200, width: 160, height: 120), photo: photo, bounds: window))
    }

    func testFadesWhenTheCellIsMostlyScrolledAway() {
        let mostlyAbove = CGRect(x: 300, y: -100, width: 160, height: 120)
        XCTAssertFalse(ViewerZoomPath.canFly(cell: mostlyAbove, photo: photo, bounds: window))
        let farBelow = CGRect(x: 300, y: 4000, width: 160, height: 120)
        XCTAssertFalse(ViewerZoomPath.canFly(cell: farBelow, photo: photo, bounds: window))
    }

    func testFliesWhenHalfTheCellShows() {
        let half = CGRect(x: 300, y: -60, width: 160, height: 120)
        XCTAssertTrue(ViewerZoomPath.canFly(cell: half, photo: photo, bounds: window))
    }

    func testNeedsSizes() {
        XCTAssertFalse(ViewerZoomPath.canFly(cell: .zero, photo: photo, bounds: window))
        XCTAssertFalse(ViewerZoomPath.canFly(cell: CGRect(x: 10, y: 10, width: 100, height: 80), photo: .zero, bounds: window))
    }

    func testSharpImageWaitsForTheLandingAndTheEarliestMoment() {
        // Arrives at once from the cache: waits for the landing.
        XCTAssertEqual(ViewerZoomPath.sharpRevealDelay(elapsed: 0.02, landsAt: 0.38), 0.36, accuracy: 1e-9)
        // No flight: still not sooner than 0.15 s.
        XCTAssertEqual(ViewerZoomPath.sharpRevealDelay(elapsed: 0.05, landsAt: 0), 0.10, accuracy: 1e-9)
        // Arrives late from iCloud: fades in straight away.
        XCTAssertEqual(ViewerZoomPath.sharpRevealDelay(elapsed: 3, landsAt: 0.38), 0)
    }
}
