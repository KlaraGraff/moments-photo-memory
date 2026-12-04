import Foundation
import MomentsCore
import QuartzCore
import SwiftData

/// Where the long-stay finder and the search for the places the photos call
/// home read the photos from when the photo replica can answer: each photo's
/// stop (`ImportOrganizer.libraryStops`), whether it came from the other
/// Mac, and the city names, all from the replica's records and place table
/// off the main thread. The main thread reads no photo or place model.
///
/// Nil when the replica is off, not ready or still behind after the wait,
/// or a photo the store lists has no record (two live rows with one id):
/// the caller then reads the models, as it always did.
@MainActor
enum PlacePhotoSource {
    /// The store's regular photos as the place searches read them.
    struct Photos: Sendable {
        /// Every regular photo's stop, in store order: live, with a capture
        /// date and a place (`ImportOrganizer.libraryStops`).
        let stops: [PhotoStop]
        /// The same without the photos from the other Mac.
        let ownStops: [PhotoStop]
        /// The ones that came from the other Mac.
        let receivedIDs: Set<String>
        /// The tables they were read from, for city names.
        let tables: ReplicaTables
    }

    #if DEBUG
    /// True when the last call answered from the replica, for the tests.
    private(set) static var lastAnswered: Bool?
    #endif

    /// The store's regular photos from a photos snapshot (faces may be
    /// behind; none is read), then `work` on them off the main thread.
    /// Waits up to `waitForCurrent` for a replica that is behind.
    static func read<Result: Sendable>(
        from store: LibraryStore,
        waitForCurrent: Duration = .seconds(2),
        priority: TaskPriority = .utility,
        _ work: @escaping @Sendable (Photos) -> Result
    ) async -> Result? {
        let received: String = SyncModelCoding.sharedSourceRaw
        return await withSnapshot(from: store, waitForCurrent: waitForCurrent, priority: priority) {
            (tables: ReplicaTables, ids: [String]) -> Result? in
            guard let photos: Photos = PlacePhotoSource.photos(ids, from: tables, received: received) else { return nil }
            return work(photos)
        }
    }

    /// `work` on a photos snapshot of the replica (faces may be behind) and
    /// the store's regular ids, off the main thread; nil when the replica
    /// is off, not ready or still behind after `waitForCurrent`, when the
    /// task is cancelled, or when `work` says nil.
    static func withSnapshot<Result: Sendable>(
        from store: LibraryStore,
        waitForCurrent: Duration = .seconds(2),
        priority: TaskPriority = .utility,
        _ work: @escaping @Sendable (ReplicaTables, [String]) -> Result?
    ) async -> Result? {
        #if DEBUG
        lastAnswered = false
        #endif
        let replica: PhotoReplica = store.photoReplica
        guard replica.isReady else { return nil }
        if !replica.photosAreCurrent, waitForCurrent > .zero {
            let clock: ContinuousClock = ContinuousClock()
            let deadline: ContinuousClock.Instant = clock.now.advanced(by: waitForCurrent)
            while !replica.photosAreCurrent, clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
                if Task.isCancelled { return nil }
            }
        }
        guard !Task.isCancelled else { return nil }
        let ids: [String] = store.regularIDs
        guard let handOff: HandOff = replica.photosSnapshot().map(HandOff.init) else {
            #if DEBUG
            PageProbe.tally("places: replica not current, models read")
            #endif
            return nil
        }
        #if DEBUG
        let started: CFTimeInterval = CACurrentMediaTime()
        #endif
        let result: Result? = await Task.detached(priority: priority) { () -> Result? in
            guard let snapshot: ReplicaSnapshot = handOff.take() else { return nil }
            return work(snapshot.tables, ids)
        }.value
        #if DEBUG
        // Not main-thread time: the read and the work, off the main thread.
        PageProbe.tally(result != nil ? "places: from replica (off main)" : "places: replica had no record, models read", seconds: CACurrentMediaTime() - started)
        lastAnswered = result != nil
        #endif
        guard !Task.isCancelled else { return nil }
        return result
    }

    /// The city most of each group's photos were taken in
    /// (`KnownPlaceStore.cityName(of:)`), from the replica off the main
    /// thread; nil when its photos are not all current (no wait).
    static func cityNames(ofPhotoGroups groups: [[String]], store: LibraryStore) async -> [String]? {
        guard let handOff: HandOff = store.photoReplica.photosSnapshot().map(HandOff.init) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> [String]? in
            guard let snapshot: ReplicaSnapshot = handOff.take() else { return nil }
            return groups.map { (ids: [String]) -> String in
                PlacePhotoSource.cityName(ofPhotoIDs: ids, tables: snapshot.tables)
            }
        }.value
    }

    /// The photos with these ids, in this order, from the tables; nil when
    /// one has no record. Any thread.
    nonisolated static func photos(_ ids: [String], from tables: ReplicaTables, received: String) -> Photos? {
        var stops: [PhotoStop] = []
        stops.reserveCapacity(ids.count)
        var ownStops: [PhotoStop] = []
        ownStops.reserveCapacity(ids.count)
        var receivedIDs: Set<String> = []
        for id in ids {
            guard let record: PhotoRecord = tables.record(for: id) else { return nil }
            let isReceived: Bool = record.sourceRaw == received
            if isReceived { receivedIDs.insert(record.id) }
            guard let stop: PhotoStop = Self.stop(of: record) else { continue }
            stops.append(stop)
            if !isReceived { ownStops.append(stop) }
        }
        return Photos(stops: stops, ownStops: ownStops, receivedIDs: receivedIDs, tables: tables)
    }

    /// The stop `ImportOrganizer.libraryStops` makes of the photo: live,
    /// with its capture date (not a corrected one) and its place.
    nonisolated static func stop(of record: PhotoRecord) -> PhotoStop? {
        guard record.deletedAt == nil, let date = record.captureDate,
              let latitude = record.latitude, let longitude = record.longitude else { return nil }
        return PhotoStop(id: record.id, date: date, coordinate: GeoPoint(latitude: latitude, longitude: longitude))
    }

    /// `KnownPlaceStore.cityName(of:)` for photos given by id, from the
    /// records and the place table. Any thread.
    nonisolated static func cityName(ofPhotoIDs ids: [String], tables: ReplicaTables) -> String {
        let records: [PhotoRecord] = ids.compactMap { (id: String) -> PhotoRecord? in tables.record(for: id) }
        return KnownPlaceStore.mostCommonCity(records.count) { (index: Int) -> String? in
            Self.cityName(of: records[index], places: tables.placeTable)
        }
    }

    /// `KnownPlaceStore.cityName(of:)` for one photo's record: up its place
    /// chain, the first city with a name, else the nearest named place.
    nonisolated static func cityName(of record: PhotoRecord, places: PlaceTable) -> String? {
        var current: PlaceRecord? = record.placeRow.flatMap { (row: PersistentIdentifier) -> PlaceRecord? in places.byRow[row] }
        var depth = 0
        var nearest: String?
        while let place = current, depth < 5 {
            let name: String? = place.resolvedName
            if nearest == nil { nearest = name }
            if place.kind == .city, let name { return name }
            current = place.parentID.flatMap { (id: String) -> PlaceRecord? in places.byID[id] }
            depth += 1
        }
        return nearest
    }

    /// Hands the snapshot to the background task that reads it. Only that
    /// task touches it after it is handed over.
    private final class HandOff: @unchecked Sendable {
        private var snapshot: ReplicaSnapshot?

        init(_ snapshot: ReplicaSnapshot) { self.snapshot = snapshot }

        func take() -> ReplicaSnapshot? {
            defer { snapshot = nil }
            return snapshot
        }
    }
}

// Here, not in KnownPlaceStore.swift: that file is shared with the iPhone
// app (ios-shared-sources.txt), and the store and the replica are not yet.
extension KnownPlaceStore {
    /// The places the photos call home, named after their most common city,
    /// most photographed first. The search runs off the main thread.
    @MainActor
    static func findPlaces(store: LibraryStore, book: KnownPlaceBook) async -> [FoundPlace] {
        // From the photo replica when it can answer: the stops, the search
        // and the city names all off the main thread.
        var segmenter = TripSegmenter()
        book.apply(to: &segmenter)
        let finder: TripSegmenter = segmenter
        if let found: [FoundPlace] = await PlacePhotoSource.read(from: store, { (photos: PlacePhotoSource.Photos) -> [FoundPlace] in
            guard !photos.stops.isEmpty else { return [] }
            return finder.homeCandidates(photos.stops).map { (candidate: HomeCandidate) -> FoundPlace in
                FoundPlace(candidate: candidate, name: PlacePhotoSource.cityName(ofPhotoIDs: candidate.photoIDs, tables: photos.tables))
            }
        }) {
            return found
        }
        guard !Task.isCancelled else { return [] }
        return await findPlaces(items: store.regularItems, book: book)
    }
}
