import Foundation
import SwiftData

/// Rows by id, a few hundred ids to a query, so a large change stays under
/// the store's limit on values in one query and reads only the rows it
/// names, never the whole table.
enum ChunkedFetch {
    static let chunkSize = 400

    static func items<S: Sequence>(withIDs ids: S, context: ModelContext) -> [MediaItem] where S.Element == String {
        chunks(ids).flatMap { chunk in
            (try? context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { chunk.contains($0.id) }))) ?? []
        }
    }

    /// `items(withIDs:context:)` for a caller that must know a query failed.
    static func itemsOrThrow<S: Sequence>(withIDs ids: S, context: ModelContext) throws -> [MediaItem] where S.Element == String {
        var found: [MediaItem] = []
        for chunk in chunks(ids) {
            found += try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { chunk.contains($0.id) }))
        }
        return found
    }

    static func memberships<S: Sequence>(withIDs ids: S, context: ModelContext) -> [UserGroupItem] where S.Element == String {
        chunks(ids).flatMap { chunk in
            (try? context.fetch(FetchDescriptor<UserGroupItem>(predicate: #Predicate { chunk.contains($0.id) }))) ?? []
        }
    }

    static func memberships<S: Sequence>(inGroups groupIDs: S, context: ModelContext) -> [UserGroupItem] where S.Element == String {
        chunks(groupIDs).flatMap { chunk in
            (try? context.fetch(FetchDescriptor<UserGroupItem>(predicate: #Predicate { chunk.contains($0.groupID) }))) ?? []
        }
    }

    /// Distinct ids in groups of `chunkSize`.
    static func chunks<S: Sequence>(_ ids: S) -> [[String]] where S.Element == String {
        var seen = Set<String>()
        let unique = ids.filter { seen.insert($0).inserted }
        return stride(from: 0, to: unique.count, by: chunkSize).map { start in
            Array(unique[start..<min(start + chunkSize, unique.count)])
        }
    }
}
