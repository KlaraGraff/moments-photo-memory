import Foundation

/// One device's library as one zone's coordinator sees it, on a device that
/// syncs several zones into one library (the shared zone and the person's
/// own zone).
///
/// A record can be in both zones (his memory on his shared photo). When a
/// zone drops it, that is either a deletion (someone deleted it) or the
/// record leaving that zone while it stays in the library (his trip no
/// longer shared, a photo that changed owner). The device tells them apart
/// like this:
///
/// - On a Mac, which works out each zone's scope: a record the zone's
///   current scope still holds (``zoneStillWants``) was deleted, so it goes
///   from the library, and the other zone's next pass takes it out of that
///   zone too. Keeping it instead would let that zone's pass upload it
///   again, and a deletion would come back.
/// - Otherwise (a record that left the zone's scope, or any record on a
///   phone, which works out no scope): it stays while another zone this
///   device syncs still holds it (``otherZonesHold``). A real deletion
///   reaches that zone too, from the device that deleted it or from the
///   person's Mac, and then the record goes.
///
/// The Mac's answer is only as good as its scope. Until a phone can change
/// what is shared (stage 3), only a person's Mac takes that person's
/// records out of a zone without deleting them, so a Mac never sees its own
/// person's records leave a zone it still has them in scope for, unless
/// someone deleted them. Stage 3 has to keep that true (see the own-zone
/// design note).
public final class ZoneSharedLocalStore: SyncLocalStore {
    private let library: SyncLocalStore
    /// Whether another zone this device syncs holds the record (its
    /// coordinator ``SyncCoordinator/isInZone(_:)``). Set once every zone's
    /// coordinator exists.
    public var otherZonesHold: (SyncRecordKey) -> Bool
    /// Whether this zone's current scope, as this device last worked it
    /// out, holds the record. Only a device that works out scopes (a Mac)
    /// sets it; a phone leaves it false.
    public var zoneStillWants: (SyncRecordKey) -> Bool

    public init(
        library: SyncLocalStore,
        otherZonesHold: @escaping (SyncRecordKey) -> Bool = { (_: SyncRecordKey) -> Bool in false },
        zoneStillWants: @escaping (SyncRecordKey) -> Bool = { (_: SyncRecordKey) -> Bool in false }
    ) {
        self.library = library
        self.otherZonesHold = otherZonesHold
        self.zoneStillWants = zoneStillWants
    }

    public func record(for key: SyncRecordKey) -> SyncRecord? {
        library.record(for: key)
    }

    public func apply(_ record: SyncRecord) {
        library.apply(record)
    }

    public func applyDeletion(_ key: SyncRecordKey) {
        guard zoneStillWants(key) || !otherZonesHold(key) else { return }
        library.applyDeletion(key)
    }
}
