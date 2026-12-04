import XCTest
@testable import Moments

@MainActor
final class InkRevealTests: XCTestCase {
    func testAnArmedKeyPlaysOnce() {
        let key = "test.\(UUID().uuidString)"
        XCTAssertFalse(InkReveal.isArmed(key))
        XCTAssertFalse(InkReveal.consume(key), "Words nobody just wrote do not play")
        InkReveal.arm(key)
        XCTAssertTrue(InkReveal.isArmed(key))
        XCTAssertTrue(InkReveal.consume(key))
        XCTAssertFalse(InkReveal.consume(key), "Scrolled away and back, the words simply stand there")
        XCTAssertFalse(InkReveal.isArmed(key))
    }

    func testWordsSeenLongAfterTheyArrivedSimplyStand() {
        let key = "test.\(UUID().uuidString)"
        let then = Date()
        InkReveal.arm(key, at: then)
        let later: Date = then.addingTimeInterval(InkReveal.freshness + 1)
        XCTAssertFalse(InkReveal.isArmed(key, now: later))
        XCTAssertFalse(InkReveal.consume(key, now: later))
    }
}
