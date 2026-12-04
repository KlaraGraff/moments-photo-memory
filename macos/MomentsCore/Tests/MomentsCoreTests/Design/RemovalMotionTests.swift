import XCTest
@testable import MomentsCore

final class RemovalMotionTests: XCTestCase {
    private let grid: [[String]] = [["a", "b", "c"], ["d", "e"]]

    func testOneDeletedPhotoSlides() {
        XCTAssertTrue(RemovalMotion.slides(old: grid, new: [["a", "c"], ["d", "e"]], removed: ["b"]))
    }

    func testAnEmptiedSectionStillSlides() {
        XCTAssertTrue(RemovalMotion.slides(old: grid, new: [["a", "b", "c"]], removed: ["d", "e"]))
    }

    func testAStackedBurstCountsAsItsCell() {
        // The burst's other photos were never cells of their own.
        XCTAssertTrue(RemovalMotion.slides(old: grid, new: [["a", "c"], ["d", "e"]], removed: ["b", "b2", "b3"]))
    }

    func testManyCellsDoNotSlide() {
        let old: [[String]] = [["a", "b", "c", "d", "e"]]
        XCTAssertFalse(RemovalMotion.slides(old: old, new: [["e"]], removed: ["a", "b", "c", "d"]))
    }

    func testAnyOtherChangeDoesNotSlide() {
        XCTAssertFalse(RemovalMotion.slides(old: grid, new: [["c", "a"], ["d", "e"]], removed: ["b"]), "Reordered")
        XCTAssertFalse(RemovalMotion.slides(old: grid, new: [["a", "c", "x"], ["d", "e"]], removed: ["b"]), "Added")
        XCTAssertFalse(RemovalMotion.slides(old: grid, new: [["a", "c"], ["e"]], removed: ["b"]), "Something else left too")
        XCTAssertFalse(RemovalMotion.slides(old: grid, new: grid, removed: ["b"]), "Nothing left")
        XCTAssertFalse(RemovalMotion.slides(old: grid, new: [["a", "c"], ["d", "e"]], removed: []))
    }
}
