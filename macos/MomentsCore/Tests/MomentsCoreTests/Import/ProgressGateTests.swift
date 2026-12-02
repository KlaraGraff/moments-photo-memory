import Foundation
import XCTest
@testable import MomentsCore

final class ProgressGateTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now: TimeInterval = 100
    }

    func testPassesAtMostOncePerIntervalWithinAPhase() {
        let clock = Clock()
        let gate = ProgressGate<String>(interval: 0.1, clock: { clock.now })
        XCTAssertTrue(gate.shouldPass(phase: "reading", completed: 1, total: 50_000))
        var passed = 0
        for index in 2...1_000 {
            clock.now += 0.001
            if gate.shouldPass(phase: "reading", completed: index, total: 50_000) { passed += 1 }
        }
        // About a second of updates, one every millisecond: ten get through.
        XCTAssertTrue((8...10).contains(passed), "\(passed) passed")
    }

    func testANewPhaseAndTheEndOfAPhaseAlwaysPass() {
        let clock = Clock()
        let gate = ProgressGate<String>(interval: 0.1, clock: { clock.now })
        XCTAssertTrue(gate.shouldPass(phase: "reading", completed: 1, total: 3))
        XCTAssertFalse(gate.shouldPass(phase: "reading", completed: 2, total: 3))
        XCTAssertTrue(gate.shouldPass(phase: "reading", completed: 3, total: 3), "the last one of a phase")
        XCTAssertTrue(gate.shouldPass(phase: "organizing", completed: 0, total: 10), "a new phase")
        XCTAssertFalse(gate.shouldPass(phase: "organizing", completed: 1, total: 10))
        // Past the interval: 100.1 - 100 is just under 0.1 in floating point.
        clock.now += 0.11
        XCTAssertTrue(gate.shouldPass(phase: "organizing", completed: 2, total: 10))
    }
}
