import SwiftUI
import XCTest
@testable import Moments

@MainActor
final class LibraryRemovalTests: XCTestCase {
    private let grid: [[String]] = [["a", "b", "c"], ["d"]]
    private let smallMap = CGRect(x: 10, y: 10, width: 104, height: 58)

    override func setUp() async throws {
        LibraryRemoval.forget()
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<40 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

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
        zoom.open(from: smallMap, reduceMotion: true) { shown = true }
        XCTAssertTrue(shown)
        XCTAssertNil(zoom.shot)
    }

    func testOpeningTheMapGrowsFromTheSmallMapFirst() async throws {
        let zoom = MapZoom()
        var shown = 0
        zoom.open(from: smallMap, reduceMotion: false) { shown += 1 }
        XCTAssertEqual(shown, 0, "The page waits under the sheet")
        XCTAssertEqual(zoom.shot?.from, smallMap)
        // A second click while it grows adds no second Back stop.
        zoom.open(from: smallMap, reduceMotion: false) { shown += 1 }
        try await waitUntil { shown > 0 }
        XCTAssertEqual(shown, 1)
    }

    func testChoosingAnotherPageWhileItGrowsKeepsTheMapShut() async throws {
        let zoom = MapZoom()
        var shown = false
        zoom.open(from: smallMap, reduceMotion: false) { shown = true }
        zoom.cancel()
        XCTAssertNil(zoom.shot)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(shown)
    }

    func testUnderTheViewerTheMapOpensAtOnce() {
        let zoom = MapZoom()
        var shown = false
        zoom.open(from: smallMap, reduceMotion: false, covered: true) { shown = true }
        XCTAssertTrue(shown)
        XCTAssertNil(zoom.shot)
    }

    func testWithoutAPlaceToGrowFromTheMapOpensAtOnce() {
        let zoom = MapZoom()
        var shown = false
        zoom.open(from: .zero, reduceMotion: false) { shown = true }
        XCTAssertTrue(shown)
        XCTAssertNil(zoom.shot)
    }
}
