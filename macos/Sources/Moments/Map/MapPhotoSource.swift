import Foundation
import MomentsCore
import QuartzCore

extension MapPhotoFacts {
    /// From the photo's model: the fallback while its record waits to be read.
    init(item: MediaItem) {
        self.init(id: item.id, date: item.effectiveCaptureDate, latitude: item.latitude, longitude: item.longitude)
    }

    /// From the photo's record, which any thread can read.
    init(record: PhotoRecord) {
        self.init(id: record.id, date: record.effectiveCaptureDate, latitude: record.latitude, longitude: record.longitude)
    }
}

/// Where the large map reads its photos from: the store's regular photos,
/// each read once as plain values, so the order, pins and footprints are
/// worked out on values off the main thread, not by reading models in a
/// sort's comparisons.
@MainActor
enum MapPhotoSource {
    /// Which way the facts were read, for the probe and the tests.
    enum Path: String, Sendable {
        /// Every record from the replica's snapshot, off the main thread.
        case snapshot
        /// Each photo's record when it is current, else its model, on the
        /// main thread in slices.
        case records
        /// Every model (replica off or not ready), on the main thread in slices.
        case models
    }

    /// Photos read on the main thread between two yields. (A variable so
    /// tests can make it small.)
    static var sliceSize = 2_000

    #if DEBUG
    /// The way the last call read its facts.
    private(set) static var lastPath: Path?
    #endif

    /// What the map reads of each of the store's regular photos, in the
    /// store's order, or nil when the task was cancelled meanwhile (the map
    /// builds again). A photo a batch has removed while the lists still name
    /// it is left out, never read.
    ///
    /// When the replica's photos are behind (a save not read yet, the usual
    /// case right after the save that moved the store's revision), it waits
    /// up to `waitForCurrent` for it to catch up, so the whole read stays off
    /// the main thread; after that, each photo from its record when that is
    /// current, else from its model.
    static func facts(from store: LibraryStore, waitForCurrent: Duration = .milliseconds(400)) async -> [MapPhotoFacts]? {
        let replica: PhotoReplica = store.photoReplica
        if replica.isReady, !replica.photosAreCurrent, waitForCurrent > .zero {
            let clock: ContinuousClock = ContinuousClock()
            let deadline: ContinuousClock.Instant = clock.now.advanced(by: waitForCurrent)
            #if DEBUG
            let waitStarted: CFTimeInterval = CACurrentMediaTime()
            #endif
            while !replica.photosAreCurrent, clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
                if Task.isCancelled { return nil }
            }
            #if DEBUG
            // Not main-thread time: how long builds wait, and how often in vain.
            PageProbe.tally(replica.photosAreCurrent ? "map: waited for replica (caught up)" : "map: waited for replica (timed out)", seconds: CACurrentMediaTime() - waitStarted)
            #endif
        }
        // Read after any wait, so the lists are the store's latest.
        let ids: [String] = store.regularIDs
        let models: [MediaItem] = store.regularItems
        // After any wait below: a store that moved on may have let go of a
        // model in these lists, so none is read; the map builds again, as
        // its task follows the store's revision.
        let revision: Int = store.revision
        // The two lists are assigned together; if they ever differ, the models.
        guard ids.count == models.count, replica.isReady else {
            return await sliced(models.count, ids: ids, revision: revision, path: .models, store: store) { (index: Int) -> MapPhotoFacts in
                MapPhotoFacts(item: models[index])
            }
        }
        // The photos' snapshot: the map reads no face, so faces still being
        // read (a face scan saves them for minutes) do not hold it back.
        // Into a box straight away, so the background task drops the last
        // reference to it (a copy of every record), not the main thread.
        guard let handOff: SnapshotHandOff = replica.photosSnapshot().map(SnapshotHandOff.init) else {
            return await sliced(ids.count, ids: ids, revision: revision, path: .records, store: store) { (index: Int) -> MapPhotoFacts in
                replica.record(for: ids[index]).map(MapPhotoFacts.init(record:)) ?? MapPhotoFacts(item: models[index])
            }
        }
        #if DEBUG
        lastPath = .snapshot
        #endif
        // The photos it has no record for (two live rows with one id, or a
        // row the store's lists name that the replica does not hold), by
        // index, to read from their models.
        let read: (facts: [MapPhotoFacts?], missing: [Int]) = await Task.detached(priority: .userInitiated) {
            () -> (facts: [MapPhotoFacts?], missing: [Int]) in
            guard let snapshot: ReplicaSnapshot = handOff.take() else {
                return (facts: [], missing: Array(ids.indices))
            }
            var facts: [MapPhotoFacts?] = []
            facts.reserveCapacity(ids.count)
            var missing: [Int] = []
            for (index, id) in ids.enumerated() {
                let fact: MapPhotoFacts? = snapshot.tables.record(for: id).map(MapPhotoFacts.init(record:))
                if fact == nil { missing.append(index) }
                facts.append(fact)
            }
            return (facts: facts, missing: missing)
        }.value
        guard !Task.isCancelled, store.revision == revision else { return nil }
        #if DEBUG
        let started: CFTimeInterval = CACurrentMediaTime()
        defer { PageProbe.job("map: facts from snapshot", since: started) }
        #endif
        if read.facts.isEmpty, !ids.isEmpty {
            return ids.indices.compactMap { (index: Int) -> MapPhotoFacts? in
                store.isRemovedPendingRebuild(ids[index]) ? nil : MapPhotoFacts(item: models[index])
            }
        }
        var facts: [MapPhotoFacts?] = read.facts
        for index in read.missing where !store.isRemovedPendingRebuild(ids[index]) {
            facts[index] = MapPhotoFacts(item: models[index])
        }
        return facts.compactMap { $0 }
    }

    /// Reads `count` photos on the main thread, `sliceSize` at a time with a
    /// yield between, skipping removed ones; nil when cancelled or when the
    /// store moved on meanwhile.
    private static func sliced(
        _ count: Int,
        ids: [String],
        revision: Int,
        path: Path,
        store: LibraryStore,
        read: (Int) -> MapPhotoFacts
    ) async -> [MapPhotoFacts]? {
        #if DEBUG
        lastPath = path
        let job: String = "map: facts from \(path.rawValue)"
        #endif
        var facts: [MapPhotoFacts] = []
        facts.reserveCapacity(count)
        var start = 0
        while start < count {
            #if DEBUG
            let started: CFTimeInterval = CACurrentMediaTime()
            #endif
            let end: Int = min(count, start + sliceSize)
            for index in start..<end {
                // A batch removes photos before it rebuilds the lists.
                if index < ids.count, store.isRemovedPendingRebuild(ids[index]) { continue }
                facts.append(read(index))
            }
            #if DEBUG
            PageProbe.job(job, since: started)
            #endif
            start = end
            if start < count {
                await Task.yield()
                if Task.isCancelled || store.revision != revision { return nil }
            }
        }
        return facts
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
