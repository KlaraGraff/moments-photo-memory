/// How much background work the main thread may do in one pass of its run
/// loop before it must go back to drawing and answering the person.
///
/// Several jobs share the main thread after an import (the library store,
/// the search index, the photo facts, the chapters input). Each used to slice
/// its own work and "yield" in its own way, and a yield on the main actor
/// does not let the run loop finish its pass: the next job's slice runs in
/// the same pass, and three 30 ms slices become one 90 ms stall. One budget
/// shared by every job fixes that: the pass's clock starts when the run loop
/// wakes, every job asks before each unit of work, and once the pass has
/// used its budget every job waits for the next pass.
///
/// Pure logic with the clock passed in, so it is tested without a run loop.
public struct TurnBudget: Sendable, Equatable {
    /// Seconds of background work one pass may take.
    public let budget: Double
    /// The smaller budget while the person is clicking, scrolling or typing.
    public let interactiveBudget: Double
    /// How long after the last input event the person counts as active.
    public let interactiveWindow: Double

    public init(budget: Double = 0.03, interactiveBudget: Double = 0.008, interactiveWindow: Double = 0.3) {
        precondition(budget > 0 && interactiveBudget > 0 && interactiveBudget < budget + 0.000_001 && interactiveWindow > 0)
        self.budget = budget
        self.interactiveBudget = interactiveBudget
        self.interactiveWindow = interactiveWindow
    }

    /// The budget at `now`, given when the last input event came (nil:
    /// none yet).
    public func limit(now: Double, lastInput: Double?) -> Double {
        guard let lastInput else { return budget }
        return now - lastInput < interactiveWindow ? interactiveBudget : budget
    }

    /// Whether a job must wait for the next pass before its next unit of
    /// work: the pass that began at `passStart` has used its budget.
    public func mustWait(now: Double, passStart: Double, lastInput: Double?) -> Bool {
        now - passStart > limit(now: now, lastInput: lastInput)
    }
}
