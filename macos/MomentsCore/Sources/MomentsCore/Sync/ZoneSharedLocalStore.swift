import Foundation

/// One device's library as one zone's coordinator sees it, on a device that
/// syncs several zones into one library (the shared zone and the person's
/// own zone).
///
/// A record can be in both zones (his memory on his shared photo). When one
/// zone drops it, that is either a deletion or the record leaving that zone
/// while it stays in the library (his trip no longer shared, from this Mac
/// or his other one; a place or tag no shared photo uses any more; a photo
/// that changed owner). A fetched deletion does not say which, so:
///
/// - A record dropped while another zone this device syncs still holds it
///   stays on the device. Whoever deletes something of this person's
///   deletes it from every zone that holds it (their phone included), so a
///   real deletion reaches the other zone too, and the record goes when the
///   last zone drops it.
/// - Until then this zone does not get the record back from this device
///   (``isHeldBack(_:)``): a Mac's pass in between would otherwise upload
///   it again and the deletion would come back. The hold ends when the zone
///   sends the record again, when the record leaves the library, or when
///   the zone's scope no longer holds it (``release(outside:)``), so a
///   later return to the scope is an ordinary upload.
/// - One kind of drop is a deletion although the other zone still holds
///   the record: the other person deleting a link on this person's photo
///   (a tag on it, its row in a chapter). They cannot write this person's
///   own zone, so their deletion reaches only the shared zone. A Mac tells
///   it apart after the fetch (``settleDropped(wasDeleted:)`` with
///   ``linkWasDeleted(_:zoneHolds:)``): the link left while what it rests on
///   stayed in the zone. Its own zone follows at the Mac's next pass, and
///   the phones from there.
///
/// The holds belong with the zone's sync state: they must outlive a
/// relaunch.
public final class ZoneSharedLocalStore: SyncLocalStore {
    private let library: SyncLocalStore
    /// Whether another zone this device syncs holds the record (its
    /// coordinator ``SyncCoordinator/isInZone(_:)``). Set once every zone's
    /// coordinator exists.
    public var otherZonesHold: (SyncRecordKey) -> Bool
    /// Dropped by this zone during the current fetch while another zone held
    /// them; decided by ``settleDropped(wasDeleted:)``.
    public private(set) var dropped = Set<SyncRecordKey>()
    private var heldBack = Set<SyncRecordKey>()

    public init(
        library: SyncLocalStore,
        otherZonesHold: @escaping (SyncRecordKey) -> Bool = { (_: SyncRecordKey) -> Bool in false }
    ) {
        self.library = library
        self.otherZonesHold = otherZonesHold
    }

    public func record(for key: SyncRecordKey) -> SyncRecord? {
        library.record(for: key)
    }

    public func apply(_ record: SyncRecord) {
        heldBack.remove(record.key)
        library.apply(record)
    }

    public func applyDeletion(_ key: SyncRecordKey) {
        if otherZonesHold(key), library.record(for: key) != nil {
            dropped.insert(key)
            return
        }
        heldBack.remove(key)
        library.applyDeletion(key)
    }

    /// After a fetch of this zone: each record it dropped while another zone
    /// held it is either deleted here (`wasDeleted`) or kept and held back
    /// from this zone. A phone passes `{ _ in false }`.
    public func settleDropped(wasDeleted: (SyncRecord) -> Bool) {
        let keys: Set<SyncRecordKey> = dropped
        dropped = []
        for key in keys {
            guard let record = library.record(for: key) else { continue }
            if wasDeleted(record) {
                heldBack.remove(key)
                library.applyDeletion(key)
            } else {
                heldBack.insert(key)
            }
        }
    }

    /// Whether this device must not send the record to this zone (use it in
    /// the zone's coordinator's ``SyncCoordinator/pushOnly``).
    public func isHeldBack(_ key: SyncRecordKey) -> Bool {
        heldBack.contains(key)
    }

    /// Ends the holds on records the zone's scope no longer holds, or that
    /// left the library. Call after working out the scope, before the
    /// zone's pass.
    public func release(outside scope: Set<SyncRecordKey>) {
        heldBack = heldBack.filter { (key: SyncRecordKey) -> Bool in
            scope.contains(key) && library.record(for: key) != nil
        }
    }

    /// A Mac's test for a record the shared zone dropped while its own zone
    /// still holds it: a link on a photo (a tag on it, its row in a chapter)
    /// whose photo, and chapter, the zone still holds was deleted by someone;
    /// anything else may only have left the zone.
    public static func linkWasDeleted(_ record: SyncRecord, zoneHolds: (SyncRecordKey) -> Bool) -> Bool {
        func holds(_ type: SyncRecordType, _ field: String) -> Bool {
            guard let id = record.fields[field]?.stringValue else { return false }
            return zoneHolds(SyncRecordKey(type, id))
        }
        switch record.type {
        case .mediaTag:
            return holds(.mediaItem, "mediaID")
        case .userGroupItem:
            return holds(.mediaItem, "mediaID") && holds(.userGroup, "groupID")
        default:
            return false
        }
    }
}
