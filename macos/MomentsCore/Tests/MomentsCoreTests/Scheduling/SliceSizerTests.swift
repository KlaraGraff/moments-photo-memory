import XCTest
@testable import MomentsCore

final class SliceSizerTests: XCTestCase {
    private let sizer = SliceSizer(budget: 0.025, first: 250, minimum: 50, maximum: 2_000)

    func testASliceOnBudgetKeepsItsSize() {
        XCTAssertEqual(sizer.next(after: 250, took: 0.025), 250)
    }

    func testASlowSliceShrinksTheNextInProportion() {
        // 250 rows in 100 ms: a quarter of that fits the 25 ms budget.
        XCTAssertEqual(sizer.next(after: 250, took: 0.1), 62)
        // Never below the minimum, however slow.
        XCTAssertEqual(sizer.next(after: 250, took: 5), 50)
    }

    func testAQuickSliceGrowsAtMostFourTimes() {
        XCTAssertEqual(sizer.next(after: 250, took: 0.0125), 500)
        XCTAssertEqual(sizer.next(after: 250, took: 0.001), 1_000)
        XCTAssertEqual(sizer.next(after: 250, took: 0), 1_000)
        // Never above the maximum.
        XCTAssertEqual(sizer.next(after: 1_000, took: 0.001), 2_000)
    }

    func testASliceIsCutDownToWhatThePassHasLeft() {
        // The whole budget left: the whole size.
        XCTAssertEqual(sizer.rows(400, left: 0.025), 400)
        XCTAssertEqual(sizer.rows(400, left: 0.05), 400)
        // Half of it: half the rows; never below the minimum.
        XCTAssertEqual(sizer.rows(400, left: 0.0125), 200)
        XCTAssertEqual(sizer.rows(400, left: 0), 50)
    }

    func testACutSliceCanShrinkTheSizeButNeverGrowIt() {
        // 100 of 400 planned rows took 40 ms: 400 would take 160 ms, so the
        // next full slice gets 62 rows (400 × 25 / 160).
        XCTAssertEqual(sizer.next(after: 100, took: 0.04, plannedSize: 400), 62)
        // 100 rows in 1 ms would allow more, but a cut slice never grows it.
        XCTAssertEqual(sizer.next(after: 100, took: 0.001, plannedSize: 400), 400)
        // A full slice sizes as before.
        XCTAssertEqual(sizer.next(after: 400, took: 0.0125, plannedSize: 400), 800)
    }

    func testAnEmptySliceStartsAgain() {
        XCTAssertEqual(sizer.next(after: 0, took: 0.5), 250)
    }
}
