import Foundation

/// The app's local database as the sync layer sees it. Records are in their
/// local spelling (`local-me` for this device's person).
///
/// The Mac app implements it over SwiftData; tests use ``InMemorySyncLocalStore``.
public protocol SyncLocalStore: AnyObject {
    func record(for key: SyncRecordKey) -> SyncRecord?
    /// Insert or update from the server. Must not report the write back as a
    /// local change (the coordinator would send it again).
    func apply(_ record: SyncRecord)
    /// The server deleted the record. Delete it locally without reporting it.
    func applyDeletion(_ key: SyncRecordKey)
}

/// One change ready for the server, in the wire spelling.
public enum SyncOutgoing: Equatable, Sendable {
    case save(SyncRecord, recordName: String, systemFields: Data?, change: SyncPendingChange)
    case delete(SyncRecordType, recordName: String, change: SyncPendingChange)

    public var change: SyncPendingChange {
        switch self {
        case .save(_, _, _, let change), .delete(_, _, let change): return change
        }
    }
}

/// Glue between the local store, the pending queue, the merge rules and
/// whatever talks to the server (`CKSyncEngine` in the app, an in-memory
/// server in tests). It holds no CloudKit types, so it is the same on Mac and
/// on a future iPhone app.
///
/// Both devices filter what they send through ``updateSharedKeys(_:)``: the
/// owner's set comes from the trips they chose, the partner's from the trips
/// that arrived in the shared zone, so neither sends the rest of their own
/// library. Until the first call, nothing is filtered (tests rely on that).
public final class SyncCoordinator {
    public let accounts: SyncAccountMap
    public let state: SyncStateStore
    public let database: SyncDatabaseScope
    public private(set) var pending: SyncPendingQueue
    private let local: SyncLocalStore
    /// What belongs in the shared zone. Nil sends everything.
    public private(set) var sharedKeys: Set<SyncRecordKey>?
    /// Changes to records outside the shared set, checked again on the next
    /// ``updateSharedKeys(_:)`` (a new memory on a shared photo is outside
    /// the set until the set is recomputed).
    private var deferred = Set<SyncRecordKey>()
    /// What the resolver produced last time.
    private var scopeKeys: Set<SyncRecordKey>?

    public init(accounts: SyncAccountMap, state: SyncStateStore, database: SyncDatabaseScope, local: SyncLocalStore) {
        self.accounts = accounts
        self.state = state
        self.database = database
        self.local = local
        self.pending = state.loadPending()
    }

    // MARK: Local changes

    /// This device changed a record. Changes the person may not make (a
    /// partner's memory) are never queued.
    public func localRecordChanged(_ key: SyncRecordKey) {
        guard let record = local.record(for: key) else { return }
        consider(record)
    }

    private func consider(_ record: SyncRecord) {
        guard accounts.canEdit(record) else { return }
        guard let record = keepingOwnersChoices(record) else { return }
        guard joinSharedSet(record) else {
            deferred.insert(record.key)
            return
        }
        pending.enqueueSave(record.key)
    }

    /// Fields of a photo that only the person who added it decides: which
    /// trip it is in, and whether it is deleted.
    static let ownerOnlyMediaFields = ["tripID", "deletedAt", "deletedBy"]

    /// An edit on this Mac that moves the other person's photo out of its
    /// shared trip or into Recently Deleted (new dates, a day taken out, a
    /// moved photo, a merge on the partner's Mac) is undone here and never
    /// sent: each person moves and deletes only their own photos. On the
    /// owner's Mac the photo still follows its trip (``followsItsTrip``).
    /// Returns the record to send, or nil when nothing is left to send.
    private func keepingOwnersChoices(_ record: SyncRecord) -> SyncRecord? {
        guard let base = state.base(for: record.key) else { return record }
        let kept = ownersChoices(record, keptFrom: base)
        if kept != record {
            if Self.sameApartFromStamp(kept, base) {
                local.apply(base)
                return nil
            }
            local.apply(kept)
        }
        // Her photo left the share with its trip: nothing to send, the scope
        // update lets go of it (``updateSharedKeys(_:)``).
        if leavesTheShare(kept, base: base) { return nil }
        return kept
    }

    /// `record` with the fields only the photo's owner decides as
    /// `reference` (the zone's copy) has them, unless this Mac may change
    /// them. Anything that is not the other person's photo passes as it is.
    private func ownersChoices(_ record: SyncRecord, keptFrom reference: SyncRecord?) -> SyncRecord {
        guard record.type == .mediaItem, let reference,
              accounts.role(of: reference.fields["ownerAccountID"]?.stringValue) != .me else { return record }
        var kept = record
        for name in Self.ownerOnlyMediaFields where kept.fields[name] != reference.fields[name] {
            if name == "tripID", followsItsTrip(from: reference, to: record) { continue }
            kept.fields[name] = reference.fields[name]
        }
        return kept
    }

    /// On the owner's Mac the other person's photo goes where its trip
    /// goes: into another shared trip when its trip merges into one, and out
    /// of the share when its trip is deleted, merged away or no longer
    /// shared here. A trip that is still shared keeps it.
    private func followsItsTrip(from reference: SyncRecord, to record: SyncRecord) -> Bool {
        guard database == .privateDatabase, let sharedTrips = sharedTripIDs,
              let source = ref(reference, "tripID") else { return false }
        if let target = ref(record, "tripID"), sharedTrips.contains(target) { return true }
        return !sharedTrips.contains(source) || local.record(for: SyncRecordKey(.trip, source)) == nil
    }

    /// The other person's photo, on the owner's Mac, now in no shared trip.
    private func leavesTheShare(_ record: SyncRecord, base: SyncRecord) -> Bool {
        guard database == .privateDatabase, record.type == .mediaItem, let sharedTrips = sharedTripIDs,
              accounts.role(of: base.fields["ownerAccountID"]?.stringValue) != .me else { return false }
        return ref(record, "tripID").map { !sharedTrips.contains($0) } ?? true
    }

    /// The trips in the shared set, once the scope is known.
    private var sharedTripIDs: Set<String>? {
        scopeKeys.map { keys in Set(keys.filter { $0.type == .trip }.map(\.id)) }
    }

    /// Whether two versions differ only in when and by whom they changed.
    private static func sameApartFromStamp(_ a: SyncRecord, _ b: SyncRecord) -> Bool {
        var left = comparable(a)
        var right = comparable(b)
        let spec = a.type.spec
        for name in [spec.stampField, spec.editorField].compactMap({ $0 }) {
            left.fields[name] = nil
            right.fields[name] = nil
        }
        return left.digest == right.digest
    }

    /// Trips in the shared zone are the owner's: the partner's Mac never
    /// deletes one. A trip deleted or merged away there comes back.
    private func keepsTripInZone(_ key: SyncRecordKey) -> Bool {
        guard database == .sharedDatabase, key.type == .trip, let base = state.base(for: key) else { return false }
        local.apply(base)
        return true
    }

    /// Whether a changed record belongs in the shared zone, adding it to the
    /// shared set when it hangs off something already shared (a new memory,
    /// favorite or tag on a shared photo; a new photo in a shared trip). The
    /// place, tag or chapter it points at is pulled in with it. Anything
    /// else waits for the next full ``updateSharedKeys(_:)``.
    private func joinSharedSet(_ record: SyncRecord) -> Bool {
        guard var keys = sharedKeys else { return true }
        if keys.contains(record.key) { return true }
        let anchors = anchorKeys(of: record)
        guard anchors.contains(where: { keys.contains($0) }) else { return false }
        keys.insert(record.key)
        let pulledIn: [SyncRecordType] = [.place, .tag, .userGroup]
        for field in record.type.spec.references {
            guard let target = field.target, pulledIn.contains(target),
                  let id = ref(record, field.name) else { continue }
            var next: SyncRecordKey? = SyncRecordKey(target, id)
            while let key = next, !keys.contains(key), let parent = local.record(for: key) {
                keys.insert(key)
                if state.baseEntry(for: key) == nil { pending.enqueueSave(key) }
                next = target == .place ? ref(parent, "parentID").map { SyncRecordKey(.place, $0) } : nil
            }
        }
        sharedKeys = keys
        return true
    }

    /// What a record hangs off: its trip, photo or memory.
    private func anchorKeys(of record: SyncRecord) -> [SyncRecordKey] {
        switch record.type {
        case .mediaItem:
            return ref(record, "tripID").map { [SyncRecordKey(.trip, $0)] } ?? []
        case .previewAsset, .memory, .mediaTag, .favorite, .userGroupItem, .photoNote:
            return ref(record, "mediaID").map { [SyncRecordKey(.mediaItem, $0)] } ?? []
        case .placeOverride:
            // Per photo, or (with no photo) a whole place.
            if let mediaID = ref(record, "mediaID") { return [SyncRecordKey(.mediaItem, mediaID)] }
            return ref(record, "placeID").map { [SyncRecordKey(.place, $0)] } ?? []
        case .comment:
            return ref(record, "memoryID").map { [SyncRecordKey(.memory, $0)] } ?? []
        case .memoryRevision:
            let id = ref(record, "memoryID")
            let types: [SyncRecordType] = [.memory, .photoNote, .placeNote, .collectionMemory]
            return id.map { value in types.map { SyncRecordKey($0, value) } } ?? []
        case .place, .tag, .trip, .userGroup, .placeNote, .collectionMemory:
            return []
        }
    }

    private func ref(_ record: SyncRecord, _ field: String) -> String? {
        record.fields[field]?.stringValue
    }

    /// The photo a record is, or hangs off however far down: a comment or
    /// an earlier version under a memory on it, a note made from a photo
    /// note. Parents are looked up in the zone first, then on this Mac.
    private func photoKey(of record: SyncRecord, depth: Int = 0) -> SyncRecordKey? {
        guard depth < 4 else { return nil }
        func up(_ type: SyncRecordType, _ field: String) -> SyncRecordKey? {
            guard let id = ref(record, field) else { return nil }
            let key = SyncRecordKey(type, id)
            guard let parent = state.base(for: key) ?? local.record(for: key) else { return nil }
            return photoKey(of: parent, depth: depth + 1)
        }
        switch record.type {
        case .mediaItem:
            return record.key
        case .previewAsset, .memory, .mediaTag, .favorite, .userGroupItem, .photoNote, .placeOverride:
            return ref(record, "mediaID").map { SyncRecordKey(.mediaItem, $0) }
        case .comment:
            return up(.memory, "memoryID")
        case .memoryRevision:
            let types: [SyncRecordType] = [.memory, .photoNote, .placeNote, .collectionMemory]
            for type in types {
                if let key = up(type, "memoryID") { return key }
            }
            return nil
        case .placeNote, .collectionMemory:
            return up(.photoNote, "sourceNoteID")
        case .place, .tag, .trip, .userGroup:
            return nil
        }
    }

    /// The zone's copy of the photo a zone record is, or hangs off.
    private func zonePhoto(of record: SyncRecord) -> SyncRecord? {
        if record.type == .mediaItem { return record }
        return photoKey(of: record).flatMap { state.base(for: $0) }
    }

    /// Whose photo a record is, or hangs off; nil when it hangs off none.
    private func photoOwner(of record: SyncRecord) -> SyncAuthorRole? {
        guard let key = photoKey(of: record),
              let photo = key == record.key ? record : (state.base(for: key) ?? local.record(for: key)) else { return nil }
        return accounts.role(of: photo.fields["ownerAccountID"]?.stringValue)
    }

    /// Whether a zone record is one of this person's photos, or hangs off one.
    private func hangsOffOwnPhoto(_ record: SyncRecord) -> Bool {
        photoOwner(of: record) == .me
    }

    /// The other person's photo, or something hanging off it, that left the
    /// scope only because this Mac moved the photo: the zone still has it in
    /// a shared trip, and reconcile puts it back.
    private func hangsOffOthersPhotoStillShared(_ base: SyncRecord, sharedTrips: Set<String>) -> Bool {
        guard let photo = zonePhoto(of: base),
              accounts.role(of: photo.fields["ownerAccountID"]?.stringValue) != .me,
              let tripID = ref(photo, "tripID") else { return false }
        return sharedTrips.contains(tripID)
    }

    /// The other person's photo, or something hanging off it, left the
    /// share on the owner's Mac (its trip deleted, merged away or no longer
    /// shared). It is theirs: their Mac takes it out of the zone, so nothing
    /// of theirs is deleted on their Mac. This Mac only lets go of its copy.
    private func letGo(_ key: SyncRecordKey) {
        pending.discard(key)
        state.removeBase(key)
        sharedKeys?.remove(key)
        deferred.remove(key)
        local.applyDeletion(key)
    }

    /// This device deleted a record it had synced.
    public func localRecordDeleted(_ key: SyncRecordKey) {
        deferred.remove(key)
        if keepsTripInZone(key) { return }
        if isOthersPhoto(key) {
            letGo(key)
            return
        }
        if state.baseEntry(for: key) != nil {
            pending.enqueueDelete(key)
        } else {
            // Never reached the server: forget the unsent save.
            pending.discard(key)
        }
    }

    /// Compares a full snapshot of this device's records with what the
    /// server last held and queues the differences: records changed or added
    /// since, and records deleted here. The app calls it a moment after its
    /// saves settle (and at launch), so it needs no per-edit hooks and also
    /// catches edits made while sync was off. Records are in local spelling.
    public func reconcile(localRecords: [SyncRecord]) {
        var present = Set<SyncRecordKey>()
        present.reserveCapacity(localRecords.count)
        for record in localRecords {
            present.insert(record.key)
            guard pending.pending(record.key) == nil else { continue }
            if let base = state.base(for: record.key),
               Self.comparable(record).digest == Self.comparable(base).digest {
                continue
            }
            consider(record)
        }
        for key in state.allBaseKeys() where !present.contains(key) && pending.pending(key) == nil {
            guard let base = state.base(for: key), accounts.canEdit(base) else { continue }
            if keepsTripInZone(key) { continue }
            // Only the person who added a photo takes it out of the zone.
            if isOthersPhoto(key) {
                letGo(key)
                continue
            }
            pending.enqueueDelete(key)
        }
    }

    /// The zone holds this record as the other person's photo.
    private func isOthersPhoto(_ key: SyncRecordKey) -> Bool {
        guard key.type == .mediaItem, let base = state.base(for: key) else { return false }
        return accounts.role(of: base.fields["ownerAccountID"]?.stringValue) != .me
    }

    /// The scope or the library changed shape: `keys` is
    /// ``SharingScopeResolver/includedKeys(scope:records:)`` over this
    /// device's records. Records that joined are queued for upload. On the
    /// owner's device, records that left are removed from the shared zone
    /// (never from this device); the partner's device never removes anything
    /// from the zone this way. Zone records the resolver never placed (for
    /// example a note about a place name the owner's Mac does not know) are
    /// left alone.
    public func updateSharedKeys(_ keys: Set<SyncRecordKey>) {
        let oldScope = scopeKeys ?? initialScope(newKeys: keys)
        let unplaced = (sharedKeys ?? []).subtracting(oldScope).filter { state.baseEntry(for: $0) != nil }
        scopeKeys = keys
        sharedKeys = keys.union(unplaced)
        let diff = SharingScopeResolver.difference(old: oldScope, new: keys)
        for key in diff.upload where state.baseEntry(for: key) == nil {
            if let record = local.record(for: key), accounts.canEdit(record) {
                pending.enqueueSave(key)
            }
        }
        if database == .privateDatabase {
            let sharedTrips = Set(keys.filter { $0.type == .trip }.map(\.id))
            // Decided before anything is let go, while every parent is known.
            var leaving: [SyncRecordKey] = []
            for key in diff.removeFromZone {
                guard let base = state.base(for: key), !(photoOwner(of: base).map { $0 != .me } ?? false) else { continue }
                leaving.append(key)
            }
            // The other person's photos, and what hangs off them, follow the
            // trip they are in, whether or not a scope here placed them.
            var lettingGo: [SyncRecordKey] = []
            for key in state.allBaseKeys() where !keys.contains(key) {
                guard let base = state.base(for: key), photoOwner(of: base).map({ $0 != .me }) ?? false,
                      zonePhoto(of: base) != nil,
                      !hangsOffOthersPhotoStillShared(base, sharedTrips: sharedTrips) else { continue }
                lettingGo.append(key)
            }
            for key in leaving { pending.enqueueDelete(key) }
            for key in lettingGo { letGo(key) }
        } else {
            // The partner takes out only her own photos that left the shared
            // trips (moved back to one of her trips, or a join undone), with
            // what hangs off them that she may change. Checked against the
            // zone itself, so a move made while the app was closed counts too.
            var leaving: [SyncRecordKey] = []
            for key in state.allBaseKeys() where !keys.contains(key) && pending.pending(key)?.operation != .delete {
                guard let base = state.base(for: key), accounts.canEdit(base), hangsOffOwnPhoto(base),
                      !onlyItsTripIsMissingHere(base) else { continue }
                leaving.append(key)
            }
            for key in leaving { pending.enqueueDelete(key) }
        }
        for key in deferred where keys.contains(key) {
            if let record = local.record(for: key), accounts.canEdit(record) {
                pending.enqueueSave(key)
            }
        }
        deferred.removeAll()
    }

    /// On the partner's Mac: her photo still sits in a trip the zone holds,
    /// and only this Mac's copy of that trip is missing, which reconcile
    /// puts back. That is not a photo taken out.
    private func onlyItsTripIsMissingHere(_ record: SyncRecord) -> Bool {
        guard let photo = zonePhoto(of: record), let tripID = ref(photo, "tripID") else { return false }
        let trip = SyncRecordKey(.trip, tripID)
        guard state.baseEntry(for: trip) != nil, local.record(for: trip) == nil,
              let mine = local.record(for: photo.key) else { return false }
        return ref(mine, "tripID") == tripID
    }

    /// The first scope after launch: what the zone holds, as far as the
    /// scope rules decide it, so a trip unshared just before the app quit
    /// still leaves the zone. The other person's records follow what they
    /// hang off: one whose photo (or memory) is still shared stays, with the
    /// places, tags and chapters it points at; one whose anchor left the
    /// scope leaves too, as during a session. Their records the scope never
    /// placed (no anchor this Mac knows) are left alone.
    private func initialScope(newKeys: Set<SyncRecordKey>) -> Set<SyncRecordKey> {
        guard database == .privateDatabase else { return [] }
        var bases: [SyncRecordKey: SyncRecord] = [:]
        for key in state.allBaseKeys() {
            if let base = state.base(for: key) { bases[key] = base }
        }
        let pulledIn: Set<SyncRecordType> = [.place, .tag, .userGroup]
        var seed = Set<SyncRecordKey>()
        var protected = Set<SyncRecordKey>()
        for (key, base) in bases {
            // Something the other person put on a photo of this person's
            // that this Mac never shared (the same file on both Macs) is
            // theirs to keep in the zone, like their own records below.
            let onUnsharedPhoto = photoKey(of: base).map { $0 != key && bases[$0] == nil } ?? false
            if accounts.canEdit(base), !onUnsharedPhoto {
                seed.insert(key)
                continue
            }
            let anchors = anchorKeys(of: base)
            let stillShared = anchors.contains { newKeys.contains($0) }
            let neverPlaced = !anchors.contains { bases[$0] != nil }
            guard stillShared || neverPlaced || onUnsharedPhoto else {
                seed.insert(key)
                continue
            }
            for field in base.type.spec.references {
                guard let target = field.target, pulledIn.contains(target),
                      let id = ref(base, field.name) else { continue }
                var next: SyncRecordKey? = SyncRecordKey(target, id)
                while let current = next, !protected.contains(current) {
                    protected.insert(current)
                    next = current.type == .place ? bases[current].flatMap { ref($0, "parentID") }.map { SyncRecordKey(.place, $0) } : nil
                }
            }
        }
        return seed.subtracting(protected)
    }

    // MARK: Sending

    public func outgoingBatch(limit: Int = 200) -> [SyncOutgoing] {
        var batch: [SyncOutgoing] = []
        for change in pending.nextBatch(limit: limit) {
            switch change.operation {
            case .save:
                guard var record = local.record(for: change.key) else {
                    pending.discard(change.key)
                    // His trip vanished here with an edit still queued: it comes back.
                    _ = keepsTripInZone(change.key)
                    continue
                }
                // Checked again as it leaves: a move of the other person's
                // photo made after the save was queued never goes out.
                if let base = state.base(for: change.key) {
                    let kept = ownersChoices(record, keptFrom: base)
                    if kept != record {
                        if Self.sameApartFromStamp(kept, base) {
                            local.apply(base)
                            pending.discard(change.key)
                            continue
                        }
                        local.apply(kept)
                        record = kept
                    }
                }
                let wire = accounts.toWire(record)
                var named = wire
                named.fields[SyncSchema.idField] = .string(wire.id)
                let entry = state.baseEntry(for: change.key)
                batch.append(.save(
                    named,
                    recordName: SyncRecordName.make(type: wire.type, id: wire.id),
                    systemFields: entry?.systemFields,
                    change: change
                ))
            case .delete:
                let entry = state.baseEntry(for: change.key)
                let wireID = accounts.wireID(change.key.id, type: change.key.type)
                batch.append(.delete(
                    change.key.type,
                    recordName: entry?.recordName ?? SyncRecordName.make(type: change.key.type, id: wireID),
                    change: change
                ))
            }
        }
        return batch
    }

    /// The server stored the record. `serverRecord` is what it now holds.
    public func didSave(_ change: SyncPendingChange, serverRecord: SyncRecord, recordName: String, systemFields: Data?) {
        pending.markSent(change)
        state.setBase(accounts.fromWire(decodeID(serverRecord)), recordName: recordName, systemFields: systemFields)
    }

    public func didDelete(_ change: SyncPendingChange) {
        pending.markSent(change)
        state.removeBase(change.key)
    }

    /// Records this device has a server version of, i.e. what is in the zone
    /// as far as this device knows. Callers check membership with it.
    public func isInZone(_ key: SyncRecordKey) -> Bool {
        state.baseEntry(for: key) != nil
    }

    /// The server holds a newer version than the one this device edited.
    /// Merge, keep the losing words, and queue the result again.
    @discardableResult
    public func saveConflicted(_ change: SyncPendingChange, serverRecord: SyncRecord, recordName: String, systemFields: Data?) -> SyncMergeResult? {
        let server = accounts.fromWire(decodeID(serverRecord))
        guard server.key == change.key else {
            // Another record holds this name; never merge two different
            // records. Drop the change rather than resend it forever.
            pending.markSent(change)
            return nil
        }
        let base = state.base(for: change.key)
        state.setBase(server, recordName: recordName, systemFields: systemFields)
        guard let mine = local.record(for: change.key) else {
            local.apply(server)
            pending.discard(change.key)
            return nil
        }
        let result = merged(base: base, local: mine, server: server)
        local.apply(result.merged)
        keep(result.keptRevisions)
        if result.needsUpload {
            pending.enqueueSave(change.key)
        } else {
            pending.markSent(change)
        }
        return result
    }

    /// The three-way merge, with the fields only the photo's owner decides
    /// taken from the server unless this Mac may change them.
    private func merged(base: SyncRecord?, local mine: SyncRecord, server: SyncRecord) -> SyncMergeResult {
        var result = SyncMerger.merge(base: base, local: mine, server: server)
        let kept = ownersChoices(result.merged, keptFrom: server)
        if kept != result.merged {
            result.merged = Self.sameApartFromStamp(kept, server) ? server : kept
            result.needsUpload = Self.comparable(result.merged).digest != Self.comparable(server).digest
        }
        return result
    }

    /// The server refused the change for good (not a network or rate-limit
    /// problem). Drop it from the queue so it is not retried forever; the
    /// next edit of the record queues it again.
    public func sendRefused(_ change: SyncPendingChange) {
        pending.markSent(change)
    }

    /// The record is gone on the server. Never re-create it: an offline
    /// device must not bring back what the other person deleted.
    public func saveFailedBecauseRecordIsGone(_ change: SyncPendingChange) {
        pending.discard(change.key)
        state.removeBase(change.key)
        local.applyDeletion(change.key)
    }

    // MARK: Receiving

    /// A photo imported from a folder is named by its file's checksum, so
    /// two people who imported the same file (one sent it to the other)
    /// hold two records with one ID.
    /// The other person's record never overwrites this person's own copy
    /// that was never shared: it would become theirs, leave its trip and
    /// take what was written on it into the share. The incoming record is
    /// left out on this Mac, which already has the photo. If this person
    /// later adds their copy to a shared trip, the two meet on the server
    /// and merge as one photo.
    private func landsOnOwnUnsharedPhoto(_ incoming: SyncRecord) -> Bool {
        guard incoming.type == .mediaItem,
              state.baseEntry(for: incoming.key) == nil,
              !pending.hasPendingSave(incoming.key),
              let mine = local.record(for: incoming.key),
              accounts.role(of: mine.fields["ownerAccountID"]?.stringValue) == .me else { return false }
        return accounts.role(of: incoming.fields["ownerAccountID"]?.stringValue) != .me
    }

    /// Whether a record about to be passed to ``fetched(_:recordName:systemFields:)``
    /// is new words from the other person worth a notification. Call it
    /// first: after `fetched` the record is known.
    public func arrival(of serverRecord: SyncRecord) -> SyncArrival? {
        let record = accounts.fromWire(decodeID(serverRecord))
        let known = state.baseEntry(for: record.key) != nil || local.record(for: record.key) != nil
        return SyncArrivalNotices.arrival(of: record, known: known, accounts: accounts) { key in
            guard let found = self.local.record(for: key) else { return nil }
            return .some(found.fields["authorAccountID"]?.stringValue)
        }
    }

    /// A record changed on the server (sent by the other person or by this
    /// person's other device).
    @discardableResult
    public func fetched(_ serverRecord: SyncRecord, recordName: String, systemFields: Data?) -> SyncMergeResult? {
        let server = accounts.fromWire(decodeID(serverRecord))
        let key = server.key
        if landsOnOwnUnsharedPhoto(server) { return nil }
        let base = state.base(for: key)
        // Edited here but not queued yet (reconcile runs a moment after
        // saves settle): treat it as a pending edit, so the fetch merges
        // instead of overwriting it. Checked against the zone's copy from
        // before this fetch, like any other edit.
        var editedHere = false
        if !pending.hasPendingSave(key), pending.pending(key) == nil, let base,
           let mine = local.record(for: key), accounts.canEdit(mine),
           Self.comparable(mine).digest != Self.comparable(base).digest {
            let kept = ownersChoices(mine, keptFrom: base)
            editedHere = !Self.sameApartFromStamp(kept, base)
            if editedHere, kept != mine { local.apply(kept) }
        }
        state.setBase(server, recordName: recordName, systemFields: systemFields)
        sharedKeys?.insert(key)
        if editedHere { pending.enqueueSave(key) }
        if pending.hasPendingSave(key), let mine = local.record(for: key) {
            let result = merged(base: base, local: mine, server: server)
            local.apply(result.merged)
            keep(result.keptRevisions)
            if !result.needsUpload { pending.discard(key) }
            return result
        }
        if pending.pending(key)?.operation == .delete {
            // This device deleted it meanwhile; the delete still goes out.
            return nil
        }
        local.apply(server)
        if local.record(for: key) == nil {
            // The local store could not take it. Forget the server version,
            // or the next reconcile would read the gap as a local delete.
            state.removeBase(key)
        }
        return nil
    }

    /// A record was deleted from the zone. When this device has no server
    /// version of it, the deletion is this device's own (a delete it sent, or
    /// a trip the owner stopped sharing) and the local record stays.
    public func fetchedDeletion(type: SyncRecordType, recordName: String) {
        guard let key = localKey(type: type, recordName: recordName),
              state.baseEntry(for: key) != nil else { return }
        pending.discard(key)
        state.removeBase(key)
        sharedKeys?.remove(key)
        local.applyDeletion(key)
    }

    /// The local key for a record name from the server.
    public func localKey(type: SyncRecordType, recordName: String) -> SyncRecordKey? {
        if let id = SyncRecordName.id(fromPlain: recordName, type: type) {
            return SyncRecordKey(type, accounts.localID(id, type: type))
        }
        return state.key(type: type, hashedRecordName: recordName)
    }

    /// Persist the queue and merge bases. Call before saving engine state.
    public func flush() throws {
        try state.flushBases()
        try state.savePending(pending)
    }

    private func keep(_ revisions: [SyncRecord]) {
        for revision in revisions where local.record(for: revision.key) == nil {
            local.apply(revision)
            pending.enqueueSave(revision.key)
        }
    }

    /// A record as reconcile compares it: dates to the millisecond, and an
    /// empty "this device's person" field the same as `local-me`.
    static func comparable(_ record: SyncRecord) -> SyncRecord {
        var copy = record.normalized
        for field in record.type.spec.accountFields where field.nilMeansLocal && copy.fields[field.name] == nil {
            copy.fields[field.name] = .string(SyncAccountMap.localAlias)
        }
        return copy
    }

    /// Restores the Moments ID from ``SyncSchema/idField`` and drops it.
    func decodeID(_ record: SyncRecord) -> SyncRecord {
        var copy = record
        if let id = record.fields[SyncSchema.idField]?.stringValue { copy.id = id }
        copy.fields[SyncSchema.idField] = nil
        return copy
    }
}

/// A dictionary-backed ``SyncLocalStore`` for tests and previews.
public final class InMemorySyncLocalStore: SyncLocalStore {
    public private(set) var records: [SyncRecordKey: SyncRecord] = [:]

    public init(_ records: [SyncRecord] = []) {
        for record in records { self.records[record.key] = record }
    }

    public func record(for key: SyncRecordKey) -> SyncRecord? { records[key] }
    public func apply(_ record: SyncRecord) { records[record.key] = record }
    public func applyDeletion(_ key: SyncRecordKey) { records[key] = nil }

    /// A local edit, as the app would make it.
    public func write(_ record: SyncRecord) { records[record.key] = record }
    public func remove(_ key: SyncRecordKey) { records[key] = nil }
}
