import Foundation

/// Where the card that a grid memory is typed in floats. It opens at the
/// memory's line and grows downward over the photos below; when that would
/// carry it past the bottom of the window and there is more room above, it
/// grows upward over its own photo instead. Lengths are in points, measured
/// from the top of the window's content.
public enum MemoryCardPlacement {
    /// - Parameters:
    ///   - lineTop: Top of the memory's line.
    ///   - lineBottom: Bottom of the memory's line.
    ///   - visibleTop: Top of the visible content (below the toolbar).
    ///   - visibleBottom: Bottom of the visible content.
    ///   - cardHeight: The tallest the card gets while typing.
    public static func growsUpward(lineTop: Double, lineBottom: Double, visibleTop: Double, visibleBottom: Double, cardHeight: Double) -> Bool {
        let below = visibleBottom - lineTop
        let above = lineBottom - visibleTop
        return below < cardHeight && above > below
    }
}
