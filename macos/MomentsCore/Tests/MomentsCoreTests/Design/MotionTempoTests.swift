import XCTest
@testable import MomentsCore

final class MotionTempoTests: XCTestCase {
    func testTheMacIsNeverSlowerThanThePhone() {
        for step in MotionStep.allCases {
            guard let mac = step.tempo(on: .mac) else { continue }
            let phone: MotionTempo = try! XCTUnwrap(step.tempo(on: .phone))
            XCTAssertLessThanOrEqual(mac.duration, phone.duration, "\(step)")
            XCTAssertEqual(mac.bounce, phone.bounce, "\(step)")
        }
    }

    func testOnlyThrownThingsGlassAndConfirmationsBounce() {
        let bouncing: Set<MotionStep> = [.toss, .pop, .glass]
        for step in MotionStep.allCases {
            let phone: MotionTempo = try! XCTUnwrap(step.tempo(on: .phone))
            XCTAssertEqual(phone.bounce > 0, bouncing.contains(step), "\(step)")
            // Above 0.4 a bounce reads as exaggerated.
            XCTAssertLessThanOrEqual(phone.bounce, 0.3, "\(step)")
        }
    }

    func testClosingIsQuickerThanOpening() {
        for platform in [MotionPlatform.phone, .mac] {
            let open: Double = MotionStep.open.tempo(on: platform)!.duration
            let close: Double = MotionStep.close.tempo(on: platform)!.duration
            XCTAssertLessThan(close, open)
        }
    }

    func testEverythingStaysWithinHalfASecond() {
        for step in MotionStep.allCases {
            for platform in [MotionPlatform.phone, .mac] {
                guard let tempo = step.tempo(on: platform) else { continue }
                XCTAssertGreaterThanOrEqual(tempo.duration, 0.1)
                XCTAssertLessThanOrEqual(tempo.duration, 0.5)
            }
        }
    }

    func testGlassOnTheMacIsTheSystems() {
        XCTAssertNil(MotionStep.glass.tempo(on: .mac))
    }

    func testStaggerIsCappedAtSixThings() {
        XCTAssertEqual(MotionTiming.staggerDelay(0), 0)
        XCTAssertEqual(MotionTiming.staggerDelay(1), 0.04, accuracy: 1e-9)
        XCTAssertEqual(MotionTiming.staggerDelay(5), 0.2, accuracy: 1e-9)
        XCTAssertEqual(MotionTiming.staggerDelay(40), 0.2, accuracy: 1e-9)
        XCTAssertEqual(MotionTiming.staggerDelay(-3), 0)
    }

    func testInkRevealGrowsWithTheTextAndIsCapped() {
        XCTAssertEqual(MotionTiming.inkRevealDuration(characters: 0), 0.35, accuracy: 1e-9)
        XCTAssertEqual(MotionTiming.inkRevealDuration(characters: 10), 0.53, accuracy: 1e-9)
        XCTAssertEqual(MotionTiming.inkRevealDuration(characters: 5000), 1.4, accuracy: 1e-9)
    }

    func testWaitingShowsNothingFirstThenExplains() {
        XCTAssertLessThan(MotionTiming.waitIndicatorDelay, MotionTiming.waitExplanationDelay)
        XCTAssertGreaterThan(MotionTiming.fadeIn, MotionTiming.fadeOut)
    }
}
