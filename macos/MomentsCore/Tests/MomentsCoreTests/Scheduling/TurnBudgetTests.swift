import XCTest
@testable import MomentsCore

final class TurnBudgetTests: XCTestCase {
    private let turns = TurnBudget(budget: 0.03, interactiveBudget: 0.008, interactiveWindow: 0.3)

    func testWorkGoesOnUntilThePassHasUsedItsBudget() {
        XCTAssertFalse(turns.mustWait(now: 10.020, passStart: 10, lastInput: nil))
        XCTAssertFalse(turns.mustWait(now: 10.030, passStart: 10, lastInput: nil))
        XCTAssertTrue(turns.mustWait(now: 10.031, passStart: 10, lastInput: nil))
    }

    func testWhileThePersonIsActiveThePassGetsLess() {
        // Input 0.1 s ago: the small budget.
        XCTAssertEqual(turns.limit(now: 10, lastInput: 9.9), 0.008)
        XCTAssertTrue(turns.mustWait(now: 10.010, passStart: 10, lastInput: 9.9))
        // Input long ago: the whole budget again.
        XCTAssertEqual(turns.limit(now: 10, lastInput: 9), 0.03)
        XCTAssertFalse(turns.mustWait(now: 10.010, passStart: 10, lastInput: 9))
    }

    func testTheDefaultsAreThePlansNumbers() {
        let defaults = TurnBudget()
        XCTAssertEqual(defaults.budget, 0.03)
        XCTAssertEqual(defaults.interactiveBudget, 0.008)
        XCTAssertEqual(defaults.interactiveWindow, 0.3)
    }
}
