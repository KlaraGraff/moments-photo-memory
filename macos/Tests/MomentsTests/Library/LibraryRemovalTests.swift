import SwiftUI
import XCTest
@testable import Moments

@MainActor
final class LibraryRemovalTests: XCTestCase {
    private let grid: [[String]] = [["a", "b", "c"], ["d"]]

    func testOnlyTheExpectedDeleteSlidesAndOnlyOnce() {
        XCTAssertNil(LibraryRemoval.animation(old: grid, new: [["a", "c"], ["d"]], reduceMotion: false), "Nothing was deleted")
        LibraryRemoval.expect(["b"])
        XCTAssertTrue(LibraryRemoval.isExpecting)
        XCTAssertNil(LibraryRemoval.animation(old: grid, new: [["c", "a"], ["d"]], reduceMotion: false), "Another change")
        XCTAssertTrue(LibraryRemoval.isExpecting, "An unrelated regroup leaves the delete waiting")
        XCTAssertNotNil(LibraryRemoval.animation(old: grid, new: [["a", "c"], ["d"]], reduceMotion: false))
        XCTAssertFalse(LibraryRemoval.isExpecting)
        XCTAssertNil(LibraryRemoval.animation(old: grid, new: [["a", "c"], ["d"]], reduceMotion: false), "Once")
    }

    func testReduceMotionDoesNotSlide() {
        LibraryRemoval.expect(["b"])
        XCTAssertNil(LibraryRemoval.animation(old: grid, new: [["a", "c"], ["d"]], reduceMotion: true))
        XCTAssertFalse(LibraryRemoval.isExpecting)
    }

    func testOpeningTheMapWithReduceMotionIsImmediate() {
        let zoom = MapZoom()
        var shown = false
        zoom.open(from: CGRect(x: 10, y: 10, width: 104, height: 58), reduceMotion: true) { shown = true }
        XCTAssertTrue(shown)
        XCTAssertNil(zoom.shot)
    }

    func testOpeningTheMapGrowsFromTheSmallMapFirst() async throws {
        let zoom = MapZoom()
        var shown = false
        zoom.open(from: CGRect(x: 10, y: 10, width: 104, height: 58), reduceMotion: false) { shown = true }
        XCTAssertFalse(shown, "The page waits under the sheet")
        XCTAssertEqual(zoom.shot?.from, CGRect(x: 10, y: 10, width: 104, height: 58))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(shown)
    }

    func testWithoutAPlaceToGrowFromTheMapOpensAtOnce() {
        let zoom = MapZoom()
        var shown = false
        zoom.open(from: .zero, reduceMotion: false) { shown = true }
        XCTAssertTrue(shown)
        XCTAssertNil(zoom.shot)
    }
}
