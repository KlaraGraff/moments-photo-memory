import Foundation
import XCTest
@testable import Moments

/// The probe's main-thread sampler pauses the main thread and walks its
/// frames (no signals). These check that the stacks it reads are real and
/// that the main thread always comes back.
final class MainThreadSamplerTests: XCTestCase {
    func testTheProfileNamesTheFunctionTheMainThreadIsBusyIn() {
        XCTAssertTrue(Thread.isMainThread)
        MainThreadSampler.start(interval: 1_000)
        samplerTestSpin(seconds: 0.4)
        // Every frame of the test runner is on every sample too: list them all.
        let report: String = MainThreadSampler.stopAndReport(top: 400)

        XCTAssertTrue(report.contains("samplerTestSpin"), report)
        let firstLine: String = report.components(separatedBy: "\n").first { $0.hasPrefix("main thread samples:") } ?? ""
        let digits = String(firstLine.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber }))
        XCTAssertGreaterThan(Int(digits) ?? 0, 50, report)
    }

    func testAStuckMainThreadsStackIsReadFromAnotherThread() {
        XCTAssertTrue(Thread.isMainThread)
        MainThreadSampler.prepareForStuckStacks()
        let release = DispatchSemaphore(value: 0)
        let box = SamplerTestBox()
        Thread.detachNewThread {
            usleep(100_000)
            box.text = MainThreadSampler.stuckStacks(samples: 2, gap: 50_000)
            release.signal()
        }
        let answered: Bool = samplerTestWait(release, seconds: 10)

        XCTAssertTrue(answered, "the main thread was not let go")
        let text: String = box.text ?? ""
        XCTAssertTrue(text.contains("samplerTestWait"), text)
        XCTAssertFalse(text.contains("could not be read"), text)
    }
}

private final class SamplerTestBox: @unchecked Sendable {
    var text: String?
}

/// Public and never inlined, so the symbol is exported and on the stack.
@inline(never)
public func samplerTestSpin(seconds: Double) {
    let end: Double = CFAbsoluteTimeGetCurrent() + seconds
    var value: Double = 0
    while CFAbsoluteTimeGetCurrent() < end {
        value += sin(value + 1)
    }
    if value == .infinity { print(value) }
}

@inline(never)
public func samplerTestWait(_ semaphore: DispatchSemaphore, seconds: Double) -> Bool {
    semaphore.wait(timeout: .now() + seconds) == .success
}
