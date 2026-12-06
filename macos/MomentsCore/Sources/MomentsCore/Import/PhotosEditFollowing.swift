import Foundation

/// What Moments takes over when a photo was edited in Apple Photos: a new
/// date and time, a new place, both or neither. What someone changed by hand
/// in Moments wins: a corrected time keeps its time, a photo whose place was
/// fixed keeps its place. Shared with the iPhone and checked on Linux.
public enum PhotosEditFollowing {
    public struct Changes: OptionSet, Equatable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let time = Changes(rawValue: 1 << 0)
        public static let place = Changes(rawValue: 1 << 1)
    }

    /// The photo as Moments holds it.
    public struct Stored: Equatable, Sendable {
        public var captureDate: Date?
        public var location: GeoPoint?
        /// Its time was corrected in Moments.
        public var timeSetByHand: Bool
        /// Its place was fixed in Moments.
        public var placeSetByHand: Bool

        public init(captureDate: Date?, location: GeoPoint?, timeSetByHand: Bool, placeSetByHand: Bool) {
            self.captureDate = captureDate
            self.location = location
            self.timeSetByHand = timeSetByHand
            self.placeSetByHand = placeSetByHand
        }
    }

    /// Less than this is the same moment (Photos keeps sub-second times).
    public static let sameTime: TimeInterval = 1
    /// Less than this many meters is the same spot.
    public static let samePlace: Double = 5

    public static func changes(stored: Stored, creationDate: Date?, location: GeoPoint?) -> Changes {
        var changes: Changes = []
        if !stored.timeSetByHand, let creationDate {
            if let old = stored.captureDate {
                if abs(creationDate.timeIntervalSince(old)) >= sameTime { changes.insert(.time) }
            } else {
                changes.insert(.time)
            }
        }
        if !stored.placeSetByHand {
            switch (stored.location, location) {
            case (nil, nil):
                break
            case let (old?, new?):
                if old.distance(to: new) >= samePlace { changes.insert(.place) }
            default:
                // A place added or taken away.
                changes.insert(.place)
            }
        }
        return changes
    }
}
