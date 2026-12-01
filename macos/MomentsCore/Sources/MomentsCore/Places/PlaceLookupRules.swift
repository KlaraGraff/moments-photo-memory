import Foundation

/// The time zone ships keep at sea: whole hours, each 15° of longitude wide
/// and centred on a multiple of 15°. A reverse lookup over open water names no
/// zone, and the Mac's own zone says nothing about where the photo was taken,
/// so the longitude is the better guess.
public enum NauticalTimeZone {
    /// The hours east of UTC for a longitude, from -12 to +12.
    public static func hoursFromUTC(longitude: Double) -> Int {
        guard longitude.isFinite else { return 0 }
        let hours = Int((longitude / 15).rounded())
        return min(12, max(-12, hours))
    }

    /// A tz database identifier such as `Etc/GMT-8` for UTC+8. The `Etc/GMT`
    /// names count the other way round: `Etc/GMT-8` is eight hours east.
    public static func identifier(longitude: Double) -> String {
        let hours = hoursFromUTC(longitude: longitude)
        if hours == 0 { return "Etc/GMT" }
        return hours > 0 ? "Etc/GMT-\(hours)" : "Etc/GMT+\(-hours)"
    }
}

/// Answers a reverse lookup already gave, kept by coordinate, so a place
/// within `radiusMeters` of one of them reuses that answer instead of asking
/// the rate-limited geocoder again. The import treats centres within 3 km as
/// one city the same way.
public struct NearbyLookupAnswers<Value> {
    public let radiusMeters: Double
    private var entries: [(point: GeoPoint, value: Value)] = []

    public init(radiusMeters: Double = 3_000) {
        self.radiusMeters = radiusMeters
    }

    public var count: Int { entries.count }

    public mutating func insert(_ value: Value, at point: GeoPoint) {
        entries.append((point, value))
    }

    /// The closest answer within the radius (ties: the earlier one), or nil.
    public func value(near point: GeoPoint) -> Value? {
        // A degree of latitude is at least 110 km, so an answer further away
        // in latitude than this cannot be within the radius; the cheap test
        // saves the trigonometry.
        let latitudeWindow = radiusMeters / 110_000
        var best: Value?
        var bestDistance = Double.infinity
        for entry in entries where abs(entry.point.latitude - point.latitude) < latitudeWindow + 1e-9 {
            let distance = entry.point.distance(to: point)
            guard distance < radiusMeters + 1e-6, distance < bestDistance else { continue }
            best = entry.value
            bestDistance = distance
        }
        return best
    }
}

/// A trip's start and end after some of its photos' capture dates were
/// corrected (a time zone found later reads a camera's clock again).
public enum TripDateRefresh {
    /// `oldPhotos` and `newPhotos` are the earliest and latest photo dates
    /// before and after the change. A bound that sat on the photos follows
    /// them. A bound a person set wider than the photos stays, unless a photo
    /// now falls outside it; then it widens to take the photo in. With no
    /// photo dates left, the bounds stay as they are.
    public static func bounds(
        start: Date?,
        end: Date?,
        oldPhotos: (first: Date, last: Date)?,
        newPhotos: (first: Date, last: Date)?
    ) -> (start: Date?, end: Date?) {
        guard let newPhotos else { return (start, end) }
        var newStart = newPhotos.first
        if let start, let oldPhotos, start < oldPhotos.first, start < newPhotos.first {
            newStart = start
        }
        var newEnd = newPhotos.last
        if let end, let oldPhotos, oldPhotos.last < end, newPhotos.last < end {
            newEnd = end
        }
        return (newStart, newEnd)
    }
}
