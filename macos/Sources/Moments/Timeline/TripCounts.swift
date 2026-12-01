import Foundation

extension Trip {
    /// How many of the trip's photos the app shows: screenshots imported
    /// before screenshots were skipped on import stay in the trip but are
    /// shown nowhere, so they are not counted.
    var shownItemCount: Int {
        items.reduce(into: 0) { (count: inout Int, item: MediaItem) in
            if !item.isScreenshot { count += 1 }
        }
    }
}
