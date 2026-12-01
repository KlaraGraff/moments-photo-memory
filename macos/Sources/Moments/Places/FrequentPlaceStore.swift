import Foundation
import MomentsCore

/// What the person said about their frequent places: the name each one goes
/// by instead of "Frequent place" (it stays with the place, whatever the
/// next sorting finds), and the visits they made a chapter of their own.
struct FrequentPlaceBook: Codable, Equatable, Sendable {
    struct Label: Codable, Equatable, Sendable {
        var latitude: Double
        var longitude: Double
        var name: String
    }

    var labels: [Label] = []
    /// Trips that are visits to a frequent place but show as chapters of
    /// their own, as the person asked.
    var ownChapters: [String] = []

    /// The name given to the place at `centre`, if any.
    func label(near centre: GeoPoint, radiusMeters: Double) -> String? {
        labels.first { (label: Label) -> Bool in
            GeoPoint(latitude: label.latitude, longitude: label.longitude).distance(to: centre) <= radiusMeters
        }?.name
    }

    /// Names the place at `centre`; an empty name goes back to the default.
    mutating func setLabel(_ name: String, near centre: GeoPoint, radiusMeters: Double) {
        labels.removeAll { (label: Label) -> Bool in
            GeoPoint(latitude: label.latitude, longitude: label.longitude).distance(to: centre) <= radiusMeters
        }
        let typed: String = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        labels.append(Label(latitude: centre.latitude, longitude: centre.longitude, name: typed))
    }

    func encoded() -> String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ text: String?) -> FrequentPlaceBook {
        guard let text, let data = text.data(using: .utf8),
              let book = try? JSONDecoder().decode(FrequentPlaceBook.self, from: data) else { return FrequentPlaceBook() }
        return book
    }
}

/// Keeps the `FrequentPlaceBook` with the library's decisions, so it
/// travels with backups and never leaves the Mac.
enum FrequentPlaceStore {
    static let key = "moments.places.frequent"

    static func book(defaults: any DecisionStore = TripAssignmentLocks.store) -> FrequentPlaceBook {
        FrequentPlaceBook.decode(defaults.string(forKey: key))
    }

    static func save(_ book: FrequentPlaceBook, defaults: any DecisionStore = TripAssignmentLocks.store) {
        defaults.set(book.encoded(), forKey: key)
    }

    /// Changes the book. Returns the book as it was, for Undo.
    @discardableResult
    static func change(
        defaults: any DecisionStore = TripAssignmentLocks.store,
        _ edit: (inout FrequentPlaceBook) -> Void
    ) -> FrequentPlaceBook {
        let before: FrequentPlaceBook = book(defaults: defaults)
        var after: FrequentPlaceBook = before
        edit(&after)
        if after != before { save(after, defaults: defaults) }
        return before
    }
}
