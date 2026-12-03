import Foundation

/// What the map reads of one photo: its id, date and camera coordinate, as
/// plain values. The app fills them from a photo's record (off the main
/// thread) or, while that record waits to be read again, from its model;
/// everything after that (the order, the pins, the footprints) works on
/// these values alone, so it never reads a model and can run anywhere.
public struct MapPhotoFacts: Equatable, Sendable {
    public let id: String
    /// The photo's effective capture date (a corrected date wins).
    public let date: Date?
    public let latitude: Double?
    public let longitude: Double?

    public init(id: String, date: Date?, latitude: Double?, longitude: Double?) {
        self.id = id
        self.date = date
        self.longitude = longitude
        self.latitude = latitude
    }
}

public enum MapPhotoStops {
    /// The photos the map shows, oldest first (undated ones first, as
    /// `.distantPast`), ties by id. `visibleIDs` is the Library's filter
    /// result, or nil for every photo.
    public static func ordered(_ facts: [MapPhotoFacts], visibleIDs: Set<String>?) -> [MapPhotoFacts] {
        let shown: [MapPhotoFacts]
        if let visibleIDs {
            shown = facts.filter { (fact: MapPhotoFacts) -> Bool in visibleIDs.contains(fact.id) }
        } else {
            shown = facts
        }
        return shown.sorted { (lhs: MapPhotoFacts, rhs: MapPhotoFacts) -> Bool in
            let leftDate: Date = lhs.date ?? .distantPast
            let rightDate: Date = rhs.date ?? .distantPast
            if leftDate != rightDate { return leftDate < rightDate }
            return lhs.id < rhs.id
        }
    }

    /// One stop per photo, in the order given; a hand-set location wins over
    /// the camera's, and a photo with neither has no coordinate.
    public static func stops(_ ordered: [MapPhotoFacts], manualCoordinates: [String: GeoPoint]) -> [PhotoStop] {
        ordered.map { (fact: MapPhotoFacts) -> PhotoStop in
            let camera: GeoPoint?
            if let latitude = fact.latitude, let longitude = fact.longitude {
                camera = GeoPoint(latitude: latitude, longitude: longitude)
            } else {
                camera = nil
            }
            return PhotoStop(id: fact.id, date: fact.date ?? .distantPast, coordinate: manualCoordinates[fact.id] ?? camera)
        }
    }

    /// The footprints' stops: only photos with a place (a hand-set one, or
    /// a finite camera coordinate), in the order given.
    public static func footprintStops(_ ordered: [MapPhotoFacts], manualCoordinates: [String: GeoPoint]) -> [PhotoStop] {
        ordered.compactMap { (fact: MapPhotoFacts) -> PhotoStop? in
            let coordinate: GeoPoint
            if let manual = manualCoordinates[fact.id] {
                coordinate = manual
            } else if let latitude = fact.latitude, let longitude = fact.longitude, latitude.isFinite, longitude.isFinite {
                coordinate = GeoPoint(latitude: latitude, longitude: longitude)
            } else {
                return nil
            }
            return PhotoStop(id: fact.id, date: fact.date ?? .distantPast, coordinate: coordinate)
        }
    }
}
