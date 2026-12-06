import Foundation

/// One device's library as one zone's coordinator sees it, on a device that
/// syncs several zones into one library (the shared zone and the person's
/// own zone).
///
/// A record can be in both zones (his memory on his shared photo). When it
/// leaves one of them, that is not a deletion: his trip no longer shared, or
/// her photo taken back out of his trip, leaves the shared zone while the
/// own zone still holds it. So a deletion coming from one zone takes the
/// record off the device only when no other zone the device syncs still
/// holds it; when the last zone lets it go, the record goes.
public final class ZoneSharedLocalStore: SyncLocalStore {
    private let library: SyncLocalStore
    /// Whether another zone this device syncs holds the record (its
    /// coordinator ``SyncCoordinator/isInZone(_:)``). Set once every zone's
    /// coordinator exists.
    public var otherZonesHold: (SyncRecordKey) -> Bool

    public init(library: SyncLocalStore, otherZonesHold: @escaping (SyncRecordKey) -> Bool = { (_: SyncRecordKey) -> Bool in false }) {
        self.library = library
        self.otherZonesHold = otherZonesHold
    }

    public func record(for key: SyncRecordKey) -> SyncRecord? {
        library.record(for: key)
    }

    public func apply(_ record: SyncRecord) {
        library.apply(record)
    }

    public func applyDeletion(_ key: SyncRecordKey) {
        guard !otherZonesHold(key) else { return }
        library.applyDeletion(key)
    }
}
