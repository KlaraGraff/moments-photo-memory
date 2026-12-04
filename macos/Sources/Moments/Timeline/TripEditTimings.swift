import Foundation
import QuartzCore

/// Steps of trip edits timed off the main thread, handed to the page probe
/// once an edit is back (`BackgroundTripEdits`). Only the probe turns it on.
enum TripEditTimings {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var enabled = false
    nonisolated(unsafe) private static var steps: [(String, Double)] = []

    static func setEnabled(_ on: Bool) {
        lock.lock()
        enabled = on
        steps = []
        lock.unlock()
    }

    /// Runs `body`, noting how long it took under `name` when enabled.
    @discardableResult
    static func step<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        lock.lock()
        let on = enabled
        lock.unlock()
        guard on else { return try body() }
        let start = CACurrentMediaTime()
        let result = try body()
        let seconds = CACurrentMediaTime() - start
        lock.lock()
        steps.append((name, seconds))
        lock.unlock()
        return result
    }

    /// The steps noted since the last call.
    static func take() -> [(String, Double)] {
        lock.lock()
        defer { lock.unlock() }
        let taken = steps
        steps = []
        return taken
    }
}
