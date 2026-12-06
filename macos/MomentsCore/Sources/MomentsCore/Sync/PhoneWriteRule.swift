import Foundation

/// What the iPhone app may write to a zone in stages 1 and 2 (iPhone build
/// plan, package S3; iOS plan, section 5.3). The app and the tests use this
/// one object, so what the tests prove is what the phone does.
///
/// The Macs organize the library: adding photos, chapters, places and tags
/// to a zone, and taking them out, stays with them. The phone only pushes
/// its own person's words and choices:
///
/// - It sends only what its person wrote or chose (``isOwnWords(_:)``):
///   memories and their earlier versions, comments, notes about a photo, a
///   place, a day or a chapter, favorites and personal place names. Never a
///   photo, chapter, place, tag, chapter row or preview, and never the other
///   person's words.
/// - It sends such a record to a zone that already holds it, or, in the
///   shared zone, when the zone already holds what the sharing rules hang
///   it off (``maySend(_:in:)``): a memory on a shared photo, a comment on a
///   shared memory, a note about a shared chapter or day.
/// - It deletes from a zone only what its person deleted by hand
///   (``deletionsToSend(_:in:)``): their own record that the zone holds,
///   unless it left the phone with something they may not take out of the
///   zone (a photo leaving the phone takes its memories with it, and those
///   stay in the zone).
/// - It never compares its library with a zone and never works out what is
///   shared (``SyncCoordinator/reconcile(localRecords:)``,
///   ``SyncCoordinator/updateSharedKeys(_:)``), so a record missing on the
///   phone (still downloading, cleared to save space, restored from an old
///   backup) is never read as deleted. It never creates or deletes a zone.
///
/// This is how sync tools keep a device that may hold only part of the data
/// from destroying the rest: a device that only sends (Syncthing's
/// send-only and receive-only folders), and deletions that go out only as
/// explicit acts, never inferred from something being absent.
///
/// Stage 3 widens what the phone may add and change (chapters, sharing);
/// it still never reads a missing record as deleted.
public struct PhoneWriteRule {
    /// The zone a coordinator syncs, as the rule sees it.
    public enum Zone {
        /// The zone both people share.
        case shared
        /// This person's own zone (stage 2). `belongs` says whether a record
        /// the zone does not hold yet belongs there (the own zone's scope).
        case own(belongs: (SyncRecord) -> Bool)
    }

    public let accounts: SyncAccountMap
    public let zone: Zone

    public init(accounts: SyncAccountMap, zone: Zone) {
        self.accounts = accounts
        self.zone = zone
    }

    /// Words or a choice this device's person made: the only records the
    /// phone ever sends or deletes.
    public func isOwnWords(_ record: SyncRecord) -> Bool {
        switch record.type.spec.ownership {
        case .shared: return false
        case .authored, .perAccount, .appendOnly: return accounts.canEdit(record)
        }
    }

    /// Whether the phone may send `record` to the zone: a save of it, or,
    /// with the zone's copy, its deletion.
    public func maySend(_ record: SyncRecord, in zoneCopy: SyncZoneCopy) -> Bool {
        guard isOwnWords(record) else { return false }
        if zoneCopy.isInZone(record.key) { return true }
        switch zone {
        case .own(let belongs): return belongs(record)
        case .shared: return restsOnSharedRecord(record, in: zoneCopy)
        }
    }

    /// Of the records deleted on the phone since the last pass, the
    /// deletions it sends, parents before what rests on them. A deletion
    /// goes out when the zone holds the record as this person's own words,
    /// unless what the record rests on left the phone at the same time and
    /// its own deletion does not go out: then the record only went with it
    /// (SwiftData deletes a photo's memories with the photo, and a memory's
    /// earlier versions with the memory). A photo the zone still holds keeps
    /// its memories there; a memory deleted by hand takes its earlier
    /// versions out with it.
    public func deletionsToSend(_ deleted: Set<SyncRecordKey>, in zoneCopy: SyncZoneCopy) -> [SyncRecordKey] {
        var decided: [SyncRecordKey: Bool] = [:]
        func sends(_ key: SyncRecordKey, depth: Int) -> Bool {
            if let known = decided[key] { return known }
            var result = false
            if depth < 8, let base = zoneCopy.zoneRecord(for: key), isOwnWords(base) {
                result = restsOn(base).allSatisfy { (anchor: SyncRecordKey) -> Bool in
                    !deleted.contains(anchor) || sends(anchor, depth: depth + 1)
                }
            }
            decided[key] = result
            return result
        }
        return deleted.filter { sends($0, depth: 0) }.sorted()
    }

    // MARK: Where a record rests

    /// What a record hangs off, as the sharing rules see it
    /// (``SharingScopeResolver``): the photo under a memory, note, favorite
    /// or personal place name; the memory under a comment or an earlier
    /// version. Notes about a place, a day or a chapter rest on no record.
    func restsOn(_ record: SyncRecord) -> [SyncRecordKey] {
        func ref(_ field: String) -> String? { record.fields[field]?.stringValue }
        switch record.type {
        case .memory, .photoNote, .favorite, .mediaTag, .userGroupItem, .previewAsset:
            return ref("mediaID").map { [SyncRecordKey(.mediaItem, $0)] } ?? []
        case .placeOverride:
            if let mediaID = ref("mediaID") { return [SyncRecordKey(.mediaItem, mediaID)] }
            return ref("placeID").map { [SyncRecordKey(.place, $0)] } ?? []
        case .comment:
            return ref("memoryID").map { [SyncRecordKey(.memory, $0)] } ?? []
        case .memoryRevision:
            let types: [SyncRecordType] = [.memory, .photoNote, .placeNote, .collectionMemory]
            return ref("memoryID").map { (id: String) -> [SyncRecordKey] in types.map { SyncRecordKey($0, id) } } ?? []
        case .place, .tag, .trip, .mediaItem, .userGroup, .placeNote, .collectionMemory:
            return []
        }
    }

    /// Whether the shared zone already holds what the sharing rules hang
    /// this record off, so the Mac that shares the chapter would put it
    /// there too (``SharingScopeResolver/includedKeys(scope:records:)``).
    private func restsOnSharedRecord(_ record: SyncRecord, in zoneCopy: SyncZoneCopy) -> Bool {
        func ref(_ field: String) -> String? { record.fields[field]?.stringValue }
        func fromNote() -> Bool {
            ref("sourceNoteID").map { zoneCopy.isInZone(SyncRecordKey(.photoNote, $0)) } ?? false
        }
        switch record.type {
        case .memoryRevision:
            return restsOn(record).contains(where: zoneCopy.isInZone)
        case .collectionMemory:
            let key = ref("scopeKey") ?? ""
            switch ref("scopeRaw") {
            case "trip":
                return zoneCopy.isInZone(SyncRecordKey(.trip, key))
            case "day":
                return zoneCopy.zoneRecords(of: .mediaItem).contains { (photo: SyncRecord) -> Bool in
                    photo.fields["localDayKey"]?.stringValue == key
                }
            default:
                return fromNote()
            }
        case .placeNote:
            if fromNote() { return true }
            guard let placeKey = ref("placeKey") else { return false }
            return zoneCopy.zoneRecords(of: .place).contains { (place: SyncRecord) -> Bool in
                place.fields["name"]?.stringValue.map(SharingScopeResolver.placeNoteKey) == placeKey
            }
        default:
            let anchors = restsOn(record)
            return !anchors.isEmpty && anchors.allSatisfy(zoneCopy.isInZone)
        }
    }
}

/// A zone as one device last fetched it: what the rules ask about it.
public protocol SyncZoneCopy: AnyObject {
    func isInZone(_ key: SyncRecordKey) -> Bool
    /// The zone's copy of a record, in local spelling.
    func zoneRecord(for key: SyncRecordKey) -> SyncRecord?
    /// The zone's copies of every record of one type.
    func zoneRecords(of type: SyncRecordType) -> [SyncRecord]
}

extension SyncCoordinator: SyncZoneCopy {
    public func zoneRecord(for key: SyncRecordKey) -> SyncRecord? {
        state.base(for: key)
    }

    public func zoneRecords(of type: SyncRecordType) -> [SyncRecord] {
        state.allBaseKeys().filter { $0.type == type }.compactMap { self.state.base(for: $0) }
    }

    /// Makes this coordinator send only what ``PhoneWriteRule`` lets the
    /// phone send to this zone. A device that follows it hands its edits to
    /// ``phoneSaved(_:deleted:)`` and never calls
    /// ``reconcile(localRecords:)`` or ``updateSharedKeys(_:)``.
    @discardableResult
    public func followPhoneRule(_ zone: PhoneWriteRule.Zone) -> PhoneWriteRule {
        let rule = PhoneWriteRule(accounts: accounts, zone: zone)
        pushOnly = { [unowned self] (record: SyncRecord) -> Bool in rule.maySend(record, in: self) }
        return rule
    }

    /// What the phone saved since the last pass: records it wrote or
    /// changed, and records it deleted. The rule decides what goes out
    /// (``PhoneWriteRule``); a deletion it holds back stays on the phone.
    public func phoneSaved(_ saved: Set<SyncRecordKey>, deleted: Set<SyncRecordKey>, rule: PhoneWriteRule) {
        for key in saved.sorted() where !deleted.contains(key) {
            localRecordChanged(key)
        }
        let sent = Set(rule.deletionsToSend(deleted, in: self))
        for key in deleted.sorted() {
            if sent.contains(key) {
                localRecordDeleted(key)
            } else if !isInZone(key) {
                // Never reached the zone: forget an unsent save.
                localRecordDeleted(key)
            }
        }
    }
}
