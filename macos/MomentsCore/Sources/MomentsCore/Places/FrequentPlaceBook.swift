import Foundation

/// What the person said about their frequent places: the name each one goes
/// by instead of "Frequent place" (it stays with the place, whatever the
/// next sorting finds), and the visits they made a chapter of their own.
public struct FrequentPlaceBook: Codable, Equatable, Sendable {
    public struct Label: Codable, Equatable, Sendable {
        public var latitude: Double
        public var longitude: Double
        public var name: String

        public init(latitude: Double, longitude: Double, name: String) {
            self.latitude = latitude
            self.longitude = longitude
            self.name = name
        }
    }

    public var labels: [Label]
    /// Trips that are visits to a frequent place but show as chapters of
    /// their own, as the person asked.
    public var ownChapters: [String]

    public init(labels: [Label] = [], ownChapters: [String] = []) {
        self.labels = labels
        self.ownChapters = ownChapters
    }

    /// The name given to the place at `centre`, if any.
    public func label(near centre: GeoPoint, radiusMeters: Double) -> String? {
        labels.first { (label: Label) -> Bool in
            GeoPoint(latitude: label.latitude, longitude: label.longitude).distance(to: centre) <= radiusMeters
        }?.name
    }

    /// Names the place at `centre`; an empty name goes back to the default.
    public mutating func setLabel(_ name: String, near centre: GeoPoint, radiusMeters: Double) {
        labels.removeAll { (label: Label) -> Bool in
            GeoPoint(latitude: label.latitude, longitude: label.longitude).distance(to: centre) <= radiusMeters
        }
        let typed: String = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        labels.append(Label(latitude: centre.latitude, longitude: centre.longitude, name: typed))
    }

    public func encoded() -> String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode(_ text: String?) -> FrequentPlaceBook {
        guard let text, let data = text.data(using: .utf8),
              let book = try? JSONDecoder().decode(FrequentPlaceBook.self, from: data) else { return FrequentPlaceBook() }
        return book
    }
}
