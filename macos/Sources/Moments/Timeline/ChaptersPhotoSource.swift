import Foundation
import QuartzCore
import SwiftData

/// Where a Chapters build reads its photos from when the photo replica can
/// answer: every regular photo as a `TimelineItemSnapshot`, made from the
/// replica's records off the main thread, and each trip's photos gathered
/// from the photos' side. The main thread then reads no photo model and no
/// memory row; only a photo the replica holds no record for (two live rows
/// with one id, a row the store lists that the replica does not hold) is
/// read from its model, as before.
///
/// Nil when the replica is off, not ready or still behind after the wait,
/// or when the caller stopped wanting the read: the caller then reads the
/// models, as it always did.
@MainActor
enum ChaptersPhotoSource {
    /// The photos a Chapters build reads, as plain values.
    struct Photos: Sendable {
        /// Every regular photo (no screenshots), in store order, before
        /// place hints.
        let snapshots: [TimelineItemSnapshot]
        /// Each trip's photos by the trip its relationship points at
        /// (`trip?.id`), in store order.
        let photoIDsByTrip: [String: [String]]
        /// How many photos were read from their models, not their records.
        let fromModels: Int
    }

    #if DEBUG
    /// True when the last call answered from the replica, for the tests.
    private(set) static var lastAnswered: Bool?
    #endif

    /// The store's regular photos from the replica's records. When the
    /// replica is on but behind (a save not read yet, the usual case right
    /// after the save that moved the page's key) it waits up to
    /// `waitForCurrent` for it to catch up, so the whole read stays off the
    /// main thread. `isStillWanted` is asked after each wait; a false ends
    /// the read with nil.
    static func photos(
        from store: LibraryStore,
        priority: TaskPriority = .userInitiated,
        waitForCurrent: Duration = .milliseconds(400),
        isStillWanted: () -> Bool = { () -> Bool in true }
    ) async -> Photos? {
        #if DEBUG
        lastAnswered = false
        #endif
        let replica: PhotoReplica = store.photoReplica
        guard replica.isReady else { return nil }
        if !replica.photosAreCurrent, waitForCurrent > .zero {
            let clock: ContinuousClock = ContinuousClock()
            let deadline: ContinuousClock.Instant = clock.now.advanced(by: waitForCurrent)
            #if DEBUG
            let waitStarted: CFTimeInterval = CACurrentMediaTime()
            #endif
            while !replica.photosAreCurrent, clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
                if Task.isCancelled || !isStillWanted() { return nil }
            }
            #if DEBUG
            // Not main-thread time: how long builds wait, and how often in vain.
            PageProbe.tally(replica.photosAreCurrent ? "chapters: waited for replica (caught up)" : "chapters: waited for replica (timed out)", seconds: CACurrentMediaTime() - waitStarted)
            #endif
        }
        guard !Task.isCancelled, isStillWanted() else { return nil }
        // Read after any wait, so the list is the store's latest.
        let ids: [String] = store.regularIDs
        let revision: Int = store.revision
        // Into a box straight away, so the background task drops the last
        // reference to it (a copy of every record), not the main thread.
        guard let handOff: SnapshotHandOff = replica.photosSnapshot().map(SnapshotHandOff.init) else {
            #if DEBUG
            PageProbe.tally("chapters: replica not current, models read")
            #endif
            return nil
        }
        #if DEBUG
        let readStarted: CFTimeInterval = CACurrentMediaTime()
        #endif
        let read: Read = await Task.detached(priority: priority) { () -> Read in
            guard let snapshot: ReplicaSnapshot = handOff.take() else {
                return Read(entries: [], missing: Array(ids.indices))
            }
            let read: Read = ChaptersPhotoSource.read(ids, from: snapshot.tables)
            // The usual case, every photo had a record: the lists are put
            // together here too, so the main thread neither builds nor frees them.
            guard read.missing.isEmpty else { return read }
            return Read(entries: [], missing: [], photos: ChaptersPhotoSource.assemble(read.entries, fromModels: 0))
        }.value
        #if DEBUG
        // Not main-thread time: the read itself, off the main thread.
        PageProbe.tally("chapters: photos from replica (off main)", seconds: CACurrentMediaTime() - readStarted)
        #endif
        guard !Task.isCancelled, isStillWanted() else { return nil }
        if let photos: Photos = read.photos {
            #if DEBUG
            lastAnswered = true
            #endif
            return photos
        }
        #if DEBUG
        let started: CFTimeInterval = CACurrentMediaTime()
        defer { PageProbe.job("chapters: photos from replica", since: started) }
        #endif
        var entries: [Entry?] = read.entries
        if entries.isEmpty { entries = Array(repeating: nil, count: ids.count) }
        // The photos it holds no record for, from their models: the one the
        // store's list names while that list still stands, else looked up
        // again by id, as a store that moved on may have let go of a model
        // its old list named. One a batch removed is left out.
        let models: [MediaItem]? = store.revision == revision && store.regularItems.count == ids.count ? store.regularItems : nil
        for index in read.missing {
            let item: MediaItem?
            if let models {
                item = store.isRemovedPendingRebuild(ids[index]) ? nil : models[index]
            } else {
                item = store.liveItem(id: ids[index])
            }
            guard let item else { continue }
            entries[index] = Entry(snapshot: TimelineItemSnapshot(item: item), tripRelationID: item.trip?.id)
        }
        #if DEBUG
        lastAnswered = true
        #endif
        return Self.assemble(entries, fromModels: read.missing.count)
    }

    /// The build's lists from the entries, in their order. Any thread.
    nonisolated static func assemble(_ entries: [Entry?], fromModels: Int) -> Photos {
        var snapshots: [TimelineItemSnapshot] = []
        snapshots.reserveCapacity(entries.count)
        var photoIDsByTrip: [String: [String]] = [:]
        for entry in entries {
            guard let entry else { continue }
            snapshots.append(entry.snapshot)
            if let trip = entry.tripRelationID { photoIDsByTrip[trip, default: []].append(entry.snapshot.id) }
        }
        return Photos(snapshots: snapshots, photoIDsByTrip: photoIDsByTrip, fromModels: fromModels)
    }

    /// One photo as the build reads it.
    struct Entry: Sendable {
        let snapshot: TimelineItemSnapshot
        let tripRelationID: String?
    }

    /// What the background read brought back: an entry per id (nil for one
    /// it holds no record for), and the indexes of those.
    struct Read: Sendable {
        let entries: [Entry?]
        let missing: [Int]
        /// Put together already, when nothing was missing.
        var photos: Photos? = nil
    }

    /// Each id's entry from the replica's tables, in the given order: the
    /// record of the one live photo with that id, and the memories that
    /// photo's row lists. Any thread.
    nonisolated static func read(_ ids: [String], from tables: ReplicaTables) -> Read {
        var entries: [Entry?] = []
        entries.reserveCapacity(ids.count)
        var missing: [Int] = []
        for (index, id) in ids.enumerated() {
            guard let row: PersistentIdentifier = tables.liveRow(for: id), let record: PhotoRecord = tables.recordByRow[row] else {
                missing.append(index)
                entries.append(nil)
                continue
            }
            let memories: [MemoryRecord] = tables.memories(ofPhotoRow: row)
            entries.append(Entry(snapshot: TimelineItemSnapshot(record: record, memories: memories), tripRelationID: record.tripRelationID))
        }
        return Read(entries: entries, missing: missing)
    }

    /// Hands the snapshot to the background task that reads it. Only that
    /// task touches it after it is handed over.
    private final class SnapshotHandOff: @unchecked Sendable {
        private var snapshot: ReplicaSnapshot?

        init(_ snapshot: ReplicaSnapshot) { self.snapshot = snapshot }

        func take() -> ReplicaSnapshot? {
            defer { snapshot = nil }
            return snapshot
        }
    }
}
