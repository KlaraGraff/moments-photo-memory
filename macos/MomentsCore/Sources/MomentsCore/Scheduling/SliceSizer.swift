/// How many rows the next slice of a long main-thread job should take, so
/// each slice lasts about `budget` seconds whatever one row costs: a slice
/// that took twice its budget halves the next one, one that took a tenth of
/// it takes ten times as many rows. A fixed row count cannot do that, because
/// one row costs ten times more when the database is busy.
public struct SliceSizer: Sendable, Equatable {
    /// Seconds one slice should take.
    public let budget: Double
    /// Rows in the first slice, before any slice was timed.
    public let first: Int
    public let minimum: Int
    public let maximum: Int

    public init(budget: Double, first: Int, minimum: Int, maximum: Int) {
        precondition(budget > 0 && minimum > 0 && minimum <= first && first <= maximum)
        self.budget = budget
        self.first = first
        self.minimum = minimum
        self.maximum = maximum
    }

    /// The next slice's row count after a slice of `rows` rows took
    /// `seconds`. A slice too quick to time (under 0.1 ms) counts as 0.1 ms,
    /// so the size grows by a bounded step instead of jumping to the maximum
    /// on a clock read of zero.
    public func next(after rows: Int, took seconds: Double) -> Int {
        guard rows > 0 else { return first }
        let measured: Double = max(seconds, 0.000_1)
        let scaled: Double = Double(rows) * budget / measured
        guard scaled.isFinite else { return maximum }
        // At most four times bigger at once: one quick slice (all rows cached)
        // must not make the next one, of uncached rows, take seconds.
        let grown: Double = min(scaled, Double(rows) * 4)
        return min(maximum, max(minimum, Int(grown)))
    }

    /// The size after a slice of `rows` rows that took `seconds`, when the
    /// slice was meant to take `size` rows but may have been cut down
    /// (`rows(_:left:)`). A full slice sizes the next as `next` does. A cut
    /// slice says how much one row costs, but not that more would fit: it can
    /// shrink the size (rows got costlier) and never grow it.
    public func next(after rows: Int, took seconds: Double, plannedSize size: Int) -> Int {
        guard rows > 0, rows < size else { return next(after: rows, took: seconds) }
        let fullSliceSeconds: Double = seconds * Double(size) / Double(rows)
        return min(size, next(after: size, took: fullSliceSeconds))
    }

    /// The rows to take now: `size` (from `next`) cut down in proportion
    /// when only `left` seconds of the run loop's pass remain, never fewer
    /// than `minimum`.
    public func rows(_ size: Int, left: Double) -> Int {
        let share: Double = min(1, max(0, left) / budget)
        return max(minimum, Int(Double(size) * share))
    }
}
