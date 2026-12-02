import Foundation

/// Lets a progress update through at most once per `interval`, and always
/// when the phase changes or a phase reaches its end, so a screen showing
/// the progress of 50,000 photos is told a few times a second rather than
/// 50,000 times. Safe to call from any thread.
public final class ProgressGate<Phase: Equatable>: @unchecked Sendable {
    private let interval: TimeInterval
    private let clock: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var lastPhase: Phase?
    private var lastPassed: TimeInterval?

    public init(
        interval: TimeInterval = 0.1,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.interval = interval
        self.clock = clock
    }

    public func shouldPass(phase: Phase, completed: Int, total: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now: TimeInterval = clock()
        let due: Bool = lastPassed.map { now - $0 >= interval } ?? true
        guard phase != lastPhase || completed >= total || due else { return false }
        lastPhase = phase
        lastPassed = now
        return true
    }
}
