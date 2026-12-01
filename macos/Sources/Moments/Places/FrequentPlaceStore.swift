import Foundation
import MomentsCore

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
