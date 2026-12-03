import XCTest
@testable import MomentsCore

final class TurnBudgetTests: XCTestCase {
    private let turns = TurnBudget(budget: 0.03, interactiveBudget: 0.008, interactiveWindow: 0.3)

    func testWorkGoesOnUntilThePassHasUsedItsBudget() {
        XCTAssertFalse(turns.mustWait(now: 0.020, passStart: 0, lastInput: nil))
        XCTAssertFalse(turns.mustWait(now: 0.030, passStart: 0, lastInput: nil))
        XCTAssertTrue(turns.mustWait(now: 0.031, passStart: 0, lastInput: nil))
    }

    func testWhileThePersonIsActiveThePassGetsLess() {
        // Input 0.1 s ago: the small budget.
        XCTAssertEqual(turns.limit(now: 10, lastInput: 9.9), 0.008)
        XCTAssertTrue(turns.mustWait(now: 10.010, passStart: 10, lastInput: 9.9))
        // Input long ago: the whole budget again.
        XCTAssertEqual(turns.limit(now: 10, lastInput: 9), 0.03)
        XCTAssertFalse(turns.mustWait(now: 10.010, passStart: 10, lastInput: 9))
    }

    func testInputCountsForItsWindowOnly() {
        // 0.25 s after input: still active; 0.5 s after: not any more.
        XCTAssertEqual(turns.limit(now: 1.25, lastInput: 1), 0.008)
        XCTAssertEqual(turns.limit(now: 1.5, lastInput: 1), 0.03)
    }

    func testTheDefaultsAreThePlansNumbers() {
        let defaults = TurnBudget()
        XCTAssertEqual(defaults.budget, 0.03)
        XCTAssertEqual(defaults.interactiveBudget, 0.008)
        XCTAssertEqual(defaults.interactiveWindow, 0.3)
    }
}
