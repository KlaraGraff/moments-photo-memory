import XCTest
@testable import Moments

/// Since macOS 27, `CKSyncEngine` traps when a task descended from one of
/// its delegate callbacks awaits `fetchChanges` or `sendChanges`. Both lab
/// apps crashed that way on their first sync after the invitation (sharing
/// lab, 2026-12-05). Apple doesn't say how the engine tells that lineage;
/// the fix assumes the task-local context a plain `Task` copies. The engine
/// needs iCloud, so these tests check that mechanism; a Linux check
/// (tests/test_sync_engine_calls.py) keeps every engine call inside it.
final class CloudSyncEngineCallbackTests: XCTestCase {
    private enum Lineage {
        @TaskLocal static var insideCallback = false
    }

    func testEngineCallsRunWithoutTheCallersTaskLocalContext() async throws {
        let (inherited, insideEngineCall): (Bool, Bool) = try await Lineage.$insideCallback.withValue(true) {
            // What a handler called from a delegate callback does: a plain
            // Task, which keeps the callback's context.
            let inherited: Bool = await Task { () -> Bool in Lineage.insideCallback }.value
            let insideEngineCall: Bool = try await CloudSyncEngine.outsideDelegateCallbacks { () -> Bool in
                Lineage.insideCallback
            }
            return (inherited, insideEngineCall)
        }
        XCTAssertTrue(inherited, "a plain Task should inherit the context (the crash's cause)")
        XCTAssertFalse(insideEngineCall, "calls into the engine must run without it")
    }

    func testErrorsComeBackFromTheDetachedCall() async {
        struct Refused: Error {}
        do {
            try await CloudSyncEngine.outsideDelegateCallbacks { () throws -> Void in throw Refused() }
            XCTFail("expected the error")
        } catch {
            XCTAssertTrue(error is Refused)
        }
    }

    func testCancellingTheCallerCancelsTheEngineCall() async {
        let started = Date()
        let caller = Task { () async throws -> Void in
            try await CloudSyncEngine.outsideDelegateCallbacks { () async throws -> Void in
                try await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        caller.cancel()
        let result: Result<Void, Error> = await caller.result
        let seconds: TimeInterval = Date().timeIntervalSince(started)
        XCTAssertLessThan(seconds, 10, "the detached call should stop when its caller is cancelled")
        if case .success = result { XCTFail("expected cancellation") }
    }
}
