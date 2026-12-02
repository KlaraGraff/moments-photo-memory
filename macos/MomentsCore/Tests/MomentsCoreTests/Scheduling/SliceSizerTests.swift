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

    func testAnEmptySliceStartsAgain() {
        XCTAssertEqual(sizer.next(after: 0, took: 0.5), 250)
    }
}
