import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// When the large photo view may grow out of the grid cell that was opened
/// and shrink back into it, instead of fading in place.
public enum ViewerZoomPath {
    /// At least this share of the cell must be inside the window for the
    /// photo to fly to it; a cell mostly scrolled away gets the fade.
    public static let minimumVisibleShare: Double = 0.5

    /// Whether a flight between the cell and the photo makes sense: both
    /// have a size and the cell is mostly inside `bounds` (the window).
    public static func canFly(cell: CGRect, photo: CGRect, bounds: CGRect) -> Bool {
        guard cell.width >= 1, cell.height >= 1, photo.width >= 1, photo.height >= 1,
              bounds.width >= 1, bounds.height >= 1 else { return false }
        let visible = cell.intersection(bounds)
        guard !visible.isNull else { return false }
        let share = Double(visible.width * visible.height) / Double(cell.width * cell.height)
        return share >= minimumVisibleShare
    }

    /// Seconds to wait before the sharp image fades in over the small one:
    /// never before the photo has landed, and never sooner than `earliest`
    /// after opening. `elapsed` is the time since opening.
    public static func sharpRevealDelay(elapsed: Double, landsAt: Double, earliest: Double = 0.15) -> Double {
        max(0, max(landsAt, earliest) - elapsed)
    }
}
