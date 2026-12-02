import Foundation
import SwiftData

/// Whether a save can change what sharing sends. Sharing reads the whole
/// library a moment after a save; a save of only faces, scan records or
/// other things that never leave this Mac changes nothing it sends, so it
/// needn't start that read. After an import the face scan saves every few
/// seconds for minutes, and none of it is shared.
enum SyncSaveFilter {
    /// The models `SyncModelCoding.allRecords(in:)` turns into records.
    static let syncedEntityNames: Set<String> = [
        String(describing: Place.self),
        String(describing: Tag.self),
        String(describing: UserGroup.self),
        String(describing: Trip.self),
        String(describing: MediaItem.self),
        String(describing: Memory.self),
        String(describing: MemoryRevision.self),
        String(describing: Comment.self),
        String(describing: MediaTag.self),
        String(describing: Favorite.self),
        String(describing: PlaceOverride.self),
        String(describing: UserGroupItem.self),
        String(describing: PhotoNote.self),
        String(describing: PlaceNote.self),
        String(describing: CollectionMemory.self)
    ]

    /// False only when the `didSave` notification lists what changed and
    /// none of it is synced. A notification that lists nothing it can read,
    /// or says everything changed, counts as touching the shared records.
    static func touchesSyncedRecords(_ userInfo: [AnyHashable: Any]?) -> Bool {
        var listedAny = false
        for (key, value) in userInfo ?? [:] {
            let name = String(describing: key).lowercased()
            if name.contains("invalidat") { return true }
            guard name.contains("insert") || name.contains("delete") || name.contains("update") else { continue }
            let ids: [PersistentIdentifier]
            if let array = value as? [PersistentIdentifier] { ids = array }
            else if let set = value as? Set<PersistentIdentifier> { ids = Array(set) }
            else { return true }
            listedAny = true
            if ids.contains(where: { syncedEntityNames.contains($0.entityName) }) { return true }
        }
        return !listedAny
    }
}
