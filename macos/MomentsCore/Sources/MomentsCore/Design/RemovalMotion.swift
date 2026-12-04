import Foundation

/// Deleting or moving away one or two photos: that photo fades and shrinks
/// while the ones after it slide up into the gap. Anything bigger (a filter,
/// a sort, an import) changes without moving cells one by one.
public enum RemovalMotion {
    /// At most this many cells leave with the slide; more simply change.
    public static let maximumCells = 3
    /// The leaving cell shrinks to this while it fades.
    public static let leavingScale: Double = 0.7
    /// A removal that has not reached the grid by then no longer animates.
    public static let patience: TimeInterval = 3

    /// Whether going from `old` to `new` (cell ids, section by section) is
    /// exactly the removal of a few of `removed` and nothing else: no cell
    /// added, none reordered.
    public static func slides(old: [[String]], new: [[String]], removed: Set<String>) -> Bool {
        guard !removed.isEmpty else { return false }
        let before: [String] = old.flatMap { $0 }
        let after: [String] = new.flatMap { $0 }
        let leaving: Int = before.count - after.count
        guard leaving >= 1, leaving <= maximumCells else { return false }
        let kept: [String] = before.filter { !removed.contains($0) }
        return kept == after
    }
}
