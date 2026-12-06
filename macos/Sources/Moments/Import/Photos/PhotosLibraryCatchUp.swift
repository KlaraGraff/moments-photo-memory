import Foundation
import MomentsCore
import SwiftData

/// The store side of keeping Apple Photos references current: reading the
/// library's Apple Photos items and writing what changed. Each call opens its
/// own context, so it runs off the main thread with 50,000 photos.
enum PhotosLibraryStore {
    /// This Mac's person's Apple Photos items, Recently Deleted included. A
    /// partner's photos point into their Mac's Photos library, not this one.
    static func entries(in container: ModelContainer, accountID: String = MomentsAccount.localID) -> [PhotosLibraryReconciliation.Entry] {
        let context = ModelContext(container)
        let photos = MediaSource.photos.rawValue
        var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.sourceRaw == photos })
        descriptor.propertiesToFetch = [\.id, \.photosLocalIdentifier, \.photosCloudIdentifier, \.photosAssetMissing, \.ownerAccountID, \.captureDate]
        let items = (try? context.fetch(descriptor)) ?? []
        return items.compactMap { item in
            guard (item.ownerAccountID ?? MomentsAccount.localID) == accountID,
                  let local = item.photosLocalIdentifier else { return nil }
            return PhotosLibraryReconciliation.Entry(
                id: item.id,
                localIdentifier: local,
                cloudIdentifier: item.photosCloudIdentifier,
                isMarkedMissing: item.photosAssetMissing == true,
                captureDate: item.captureDate
            )
        }
    }

    /// Points relinked items at this Mac's photo and sets or clears the
    /// "no longer in Apple Photos" mark. Returns whether anything changed.
    @discardableResult
    static func apply(_ plan: PhotosLibraryReconciliation.Plan, in container: ModelContainer, now: Date = .now) throws -> Bool {
        guard !plan.isEmpty else { return false }
        let missing = Set(plan.newlyMissing)
        let found = Set(plan.foundAgain)
        let context = ModelContext(container)
        let photos = MediaSource.photos.rawValue
        let items = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.sourceRaw == photos }))
        var changed = false
        for item in items {
            if let local = plan.relinked[item.id] {
                item.photosLocalIdentifier = local
                item.photosAssetMissing = false
            } else if missing.contains(item.id) {
                item.photosAssetMissing = true
            } else if found.contains(item.id) {
                item.photosAssetMissing = false
            } else {
                continue
            }
            item.updatedAt = now
            changed = true
        }
        if changed { try context.save() }
        return changed
    }

    /// Marks the items of deleted Apple Photos assets; returns how many.
    @discardableResult
    static func markMissing(localIdentifiers: [String], in container: ModelContainer, now: Date = .now) throws -> Int {
        guard !localIdentifiers.isEmpty else { return 0 }
        let ids = Set(localIdentifiers)
        let context = ModelContext(container)
        let photos = MediaSource.photos.rawValue
        var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.sourceRaw == photos })
        descriptor.propertiesToFetch = [\.id, \.photosLocalIdentifier, \.photosAssetMissing]
        var count = 0
        for item in try context.fetch(descriptor) where item.photosLocalIdentifier.map(ids.contains) == true {
            guard item.photosAssetMissing != true else { continue }
            item.photosAssetMissing = true
            item.updatedAt = now
            count += 1
        }
        if count > 0 { try context.save() }
        return count
    }

    /// Follows photos deleted in Apple Photos: a photo nobody wrote anything
    /// under (no memory, comment or note, by either person) goes to Recently
    /// Deleted, as if deleted here, and is remembered as deleted with Photos,
    /// so restoring it in Photos brings it back. A photo with words stays,
    /// marked as no longer in Photos. Only this Mac's own photos. Returns the
    /// local identifiers moved to Recently Deleted.
    @discardableResult
    static func followDeletions(localIdentifiers: [String], in container: ModelContainer, now: Date = .now) throws -> [String] {
        guard !localIdentifiers.isEmpty else { return [] }
        let ids = Set(localIdentifiers)
        let context = ModelContext(container)
        let photos = MediaSource.photos.rawValue
        var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.sourceRaw == photos })
        descriptor.propertiesToFetch = [\.id, \.photosLocalIdentifier, \.photosAssetMissing, \.ownerAccountID, \.deletedAt]
        let items = try context.fetch(descriptor).filter { item in
            item.photosLocalIdentifier.map(ids.contains) == true
                && (item.ownerAccountID ?? MomentsAccount.localID) == MomentsAccount.localID
        }
        guard !items.isEmpty else { return [] }
        let withWords = try idsWithWords(items, context: context)
        var trashed: [String] = []
        var changedAny = false
        for item in items {
            var changed = false
            if item.photosAssetMissing != true {
                item.photosAssetMissing = true
                changed = true
            }
            if item.deletedAt == nil, !withWords.contains(item.id), let local = item.photosLocalIdentifier {
                item.deletedAt = now
                item.deletedBy = MomentsAccount.localID
                item.updatedBy = MomentsAccount.localID
                trashed.append(local)
                changed = true
            }
            guard changed else { continue }
            item.updatedAt = now
            changedAny = true
        }
        guard changedAny else { return [] }
        // Remembered before the save, so a restore in Photos that arrives
        // right after finds it.
        PhotosDeletedWithPhotos.add(trashed)
        try context.save()
        return trashed
    }

    /// Brings back photos that went to Recently Deleted because they were
    /// deleted in Apple Photos, once Photos has them again (restored from its
    /// own Recently Deleted). Photos deleted in Moments by hand stay where
    /// they are. Returns the local identifiers brought back.
    @discardableResult
    static func followRestores(localIdentifiers: [String], in container: ModelContainer, now: Date = .now) throws -> [String] {
        let followed = PhotosDeletedWithPhotos.identifiers()
        let ids = Set(localIdentifiers).intersection(followed)
        guard !ids.isEmpty else { return [] }
        let context = ModelContext(container)
        let photos = MediaSource.photos.rawValue
        let items = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.sourceRaw == photos }))
        var restored: [String] = []
        var changed = false
        for item in items {
            guard let local = item.photosLocalIdentifier, ids.contains(local), RecentlyDeleted.canDelete(item) else { continue }
            if item.deletedAt != nil {
                item.deletedAt = nil
                item.deletedBy = nil
                item.updatedBy = MomentsAccount.localID
                restored.append(local)
            } else if item.photosAssetMissing != true {
                continue
            }
            // Brought back by hand already: it is in Photos again.
            item.photosAssetMissing = false
            item.updatedAt = now
            changed = true
        }
        if changed { try context.save() }
        PhotosDeletedWithPhotos.remove(Array(ids))
        return restored
    }

    /// The items among `items` that someone wrote under: a memory, a comment
    /// on one, or a note, with any text, by either person.
    private static func idsWithWords(_ items: [MediaItem], context: ModelContext) throws -> Set<String> {
        func written(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var found = Set<String>()
        var memoryOwners: [String: String] = [:]
        for item in items {
            for memory in item.memories {
                memoryOwners[memory.id] = item.id
                if written(memory.text) { found.insert(item.id) }
            }
        }
        let mediaIDs = items.map(\.id)
        for start in stride(from: 0, to: mediaIDs.count, by: 500) {
            let chunk = Array(mediaIDs[start..<min(start + 500, mediaIDs.count)])
            for note in try context.fetch(FetchDescriptor<PhotoNote>(predicate: #Predicate { chunk.contains($0.mediaID) })) where written(note.text) {
                found.insert(note.mediaID)
            }
        }
        let memoryIDs = Array(memoryOwners.keys)
        for start in stride(from: 0, to: memoryIDs.count, by: 500) {
            let chunk = Array(memoryIDs[start..<min(start + 500, memoryIDs.count)])
            for comment in try context.fetch(FetchDescriptor<Comment>(predicate: #Predicate { chunk.contains($0.memoryID) })) where written(comment.text) {
                if let owner = memoryOwners[comment.memoryID] { found.insert(owner) }
            }
        }
        return found
    }

    /// Photos still in the library whose Apple Photos asset is gone.
    static func missingCount(in context: ModelContext) -> Int {
        let photos = MediaSource.photos.rawValue
        let missing: Bool? = true
        let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate {
            $0.sourceRaw == photos && $0.photosAssetMissing == missing && $0.deletedAt == nil
        })
        return (try? context.fetchCount(descriptor)) ?? 0
    }
}

/// The Apple Photos assets whose photos were removed from Moments for good
/// (purged from Recently Deleted). When Photos' change history cannot be
/// read and the library is compared instead, these are not new photos, so a
/// photo someone removed never comes back on its own. Only this Mac's own
/// photos: a partner's identifiers point into another library. A library
/// decision: local, travels with backups, never synced.
enum PhotosRemovedInMoments {
    static let key = "moments.photos.removedAssets"

    /// One change at a time: a purge may run while a launch check reads.
    private static let lock = NSLock()

    static func identifiers(store: any DecisionStore = LibraryDecisions.shared) -> Set<String> {
        Set(store.stringArray(forKey: key) ?? [])
    }

    static func add(_ identifiers: [String], store: any DecisionStore = LibraryDecisions.shared) {
        guard !identifiers.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var all = store.stringArray(forKey: key) ?? []
        let before = all.count
        var known = Set(all)
        for identifier in identifiers where known.insert(identifier).inserted {
            all.append(identifier)
        }
        guard all.count > before else { return }
        store.set(all, forKey: key)
    }
}

/// The Apple Photos assets whose photos went to Recently Deleted because
/// they were deleted in Photos, so restoring one in Photos brings its photo
/// back, and a photo deleted here by hand is never brought back that way.
/// Local identifiers of this Mac's own photos only. A library decision:
/// local, travels with backups, never synced.
enum PhotosDeletedWithPhotos {
    static let key = "moments.photos.deletedWithPhotos"
    private static let lock = NSLock()

    static func identifiers(store: any DecisionStore = LibraryDecisions.shared) -> Set<String> {
        Set(store.stringArray(forKey: key) ?? [])
    }

    static func add(_ identifiers: [String], store: any DecisionStore = LibraryDecisions.shared) {
        guard !identifiers.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var all = store.stringArray(forKey: key) ?? []
        let before = all.count
        var known = Set(all)
        for identifier in identifiers where known.insert(identifier).inserted {
            all.append(identifier)
        }
        guard all.count > before else { return }
        store.set(all, forKey: key)
    }

    static func remove(_ identifiers: [String], store: any DecisionStore = LibraryDecisions.shared) {
        guard !identifiers.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let gone = Set(identifiers)
        let all = store.stringArray(forKey: key) ?? []
        let kept = all.filter { !gone.contains($0) }
        guard kept.count < all.count else { return }
        store.set(kept, forKey: key)
    }
}
