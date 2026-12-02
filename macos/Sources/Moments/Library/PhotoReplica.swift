import Foundation
import Observation
import QuartzCore
import SwiftData

/// One photo as plain values: the fields the search reads, read once off the
/// main thread. Reading them from the model on the main thread walks the
/// photo's place, the place's parents and its overrides for every photo.
struct PhotoRecord: Sendable, Equatable {
    let id: String
    let isDeleted: Bool
    let effectiveCaptureDate: Date?
    let localDayKey: String?
    let dateWasCorrected: Bool
    let tripID: String?
    /// The id of the trip the relationship points at, when it differs.
    let tripRelationID: String?
    let effectivePlaceName: String?
    let displayPlaceName: String?
    let namedPlace: String?
    /// The photo's place and its parents (the ones its names come from), so
    /// a renamed place reaches every photo under it.
    let placeRows: [PersistentIdentifier]
    /// The overrides its names were read with, its own and its places', so
    /// a changed or removed one reaches it.
    let overrideRows: [PersistentIdentifier]

    /// Each relation is walked once; the names follow the same rules as
    /// `MediaItem.effectivePlaceName`, `displayPlaceName` and `namedPlace`
    /// (the tests compare them photo by photo).
    init(_ item: MediaItem) {
        id = item.id
        isDeleted = item.deletedAt != nil
        let corrected: Date? = item.userCorrectedCaptureDateUTC
        effectiveCaptureDate = corrected ?? item.captureDate
        localDayKey = item.localDayKey
        dateWasCorrected = corrected != nil
        tripID = item.tripID
        let relationID: String? = item.trip?.id
        tripRelationID = relationID == item.tripID ? nil : relationID
        let overrides: [PlaceOverride] = item.placeOverrides
        let ownOverrides: [PersistentIdentifier] = overrides.map { (row: PlaceOverride) -> PersistentIdentifier in row.persistentModelID }
        let local: PlaceOverride? = overrides.first { (row: PlaceOverride) -> Bool in row.accountID == MomentsAccount.localID }
        let typed: String? = local?.nameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let override: String? = typed?.isEmpty == false ? typed : nil
        let place: Place? = item.place
        effectivePlaceName = override ?? place?.name
        displayPlaceName = override ?? place?.displayName
        namedPlace = override ?? place.flatMap { (place: Place) -> String? in PlaceDisplayName.resolvedName(of: place) }
        var rows: [PersistentIdentifier] = []
        var placeOverrides: [PersistentIdentifier] = []
        var current: Place? = place
        // The same depth `PlaceDisplayName` walks; a place's own override
        // (a renamed place) names it too.
        while let candidate = current, rows.count < 5 {
            rows.append(candidate.persistentModelID)
            for row in candidate.overrides { placeOverrides.append(row.persistentModelID) }
            current = candidate.parent
        }
        placeRows = rows
        overrideRows = ownOverrides + placeOverrides
    }

    /// The day a day memory of this photo is written under.
    var dayKey: String? {
        PhotoNoteDay.key(localDayKey: localDayKey, dateWasCorrected: dateWasCorrected, effectiveCaptureDate: effectiveCaptureDate)
    }
}

/// The records and the lookups built from them, made in the background for
/// a full read and kept up to date on the main thread after it.
private struct ReplicaMaps: Sendable {
    var recordByRow: [PersistentIdentifier: PhotoRecord] = [:]
    var rowsByID: [String: Set<PersistentIdentifier>] = [:]
    var photosByPlaceRow: [PersistentIdentifier: Set<PersistentIdentifier>] = [:]
    var photosByOverrideRow: [PersistentIdentifier: Set<PersistentIdentifier>] = [:]

    mutating func set(_ record: PhotoRecord, at row: PersistentIdentifier) {
        if let old = recordByRow[row] { unlink(old, at: row) }
        recordByRow[row] = record
        rowsByID[record.id, default: []].insert(row)
        for place in record.placeRows { photosByPlaceRow[place, default: []].insert(row) }
        for override in record.overrideRows { photosByOverrideRow[override, default: []].insert(row) }
    }

    mutating func remove(_ row: PersistentIdentifier) -> PhotoRecord? {
        guard let old = recordByRow.removeValue(forKey: row) else { return nil }
        unlink(old, at: row)
        return old
    }

    private mutating func unlink(_ record: PhotoRecord, at row: PersistentIdentifier) {
        Self.take(row, from: record.id, in: &rowsByID)
        for place in record.placeRows { Self.take(row, from: place, in: &photosByPlaceRow) }
        for override in record.overrideRows { Self.take(row, from: override, in: &photosByOverrideRow) }
    }

    private static func take<Key: Hashable>(_ row: PersistentIdentifier, from key: Key, in map: inout [Key: Set<PersistentIdentifier>]) {
        map[key]?.remove(row)
        if map[key]?.isEmpty == true { map[key] = nil }
    }

    /// The record for a string id: a live photo wins one in Recently Deleted
    /// that shares its id, as in the store.
    func record(for id: String) -> PhotoRecord? {
        guard let rows = rowsByID[id] else { return nil }
        var found: PhotoRecord?
        for row in rows {
            guard let record = recordByRow[row] else { continue }
            if found == nil || (found?.isDeleted == true && !record.isDeleted) { found = record }
        }
        return found
    }
}

/// What one background read brought back.
private struct ReplicaRowsRead: Sendable {
    let found: [PersistentIdentifier: PhotoRecord]
    let gone: [PersistentIdentifier]
    /// The places of new overrides that belong to a place, not a photo:
    /// every photo under them is read again next.
    let overridePlaces: [PersistentIdentifier]
}

/// A copy of every photo as `PhotoRecord`s, kept up to date off the main
/// thread: each save's changed photos (and the photos under a changed place
/// or override) are read again in the background and swapped in on the main
/// thread in one step.
///
/// It only ever answers for a photo it knows to be current: while a photo
/// waits to be read again, or anything waits that it cannot place yet,
/// `record(for:)` says nil and the caller reads the model, as before. So it
/// never gives older values than the models would; it only saves reads.
///
/// The first of the read-only copies in the whole-app plan (2-0): one
/// table, one user (the search), to measure how long the copy takes to
/// build, how long a save takes to reach it, and how much it saves.
@MainActor
@Observable
final class PhotoReplica {
    /// Off with `-MomentsPhotoReplica NO`, so one build can measure both
    /// ways. Unit tests turn it on where they test it.
    static var isEnabled: Bool = {
        #if DEBUG
        if UnitTestHostDelegate.isUnitTestHost { return false }
        #endif
        // A launch argument arrives as the string "NO"; `bool(forKey:)` reads it.
        let defaults: UserDefaults = UserDefaults.standard
        return defaults.object(forKey: "MomentsPhotoReplica") == nil ? true : defaults.bool(forKey: "MomentsPhotoReplica")
    }()

    /// Moves each time records are swapped in.
    private(set) var generation = 0
    /// True once the first full read is in.
    private(set) var isReady = false

    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var maps = ReplicaMaps()
    /// Photos (by row) to read again, and new rows to read.
    @ObservationIgnored private var dirtyRows: Set<PersistentIdentifier> = []
    /// The string ids of known photos that wait to be read again (noted or
    /// being read), answered with nil meanwhile.
    @ObservationIgnored private var dirtyIDs: Set<String> = []
    /// Overrides saved that no known photo was read with: their photo or
    /// place is found in the background. Every photo is answered with nil
    /// meanwhile, as any could be under it.
    @ObservationIgnored private var unplacedOverrides: Set<PersistentIdentifier> = []
    /// Everything should be read again; and whether a full read runs now.
    @ObservationIgnored private var needsFullRead = false
    @ObservationIgnored private var isReadingAll = false
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// When the oldest change still waiting was noted.
    @ObservationIgnored private var oldestChangeAt: CFTimeInterval?
    /// The string ids each recent generation changed, newest last.
    @ObservationIgnored private var changeLog: [(generation: Int, ids: Set<String>)] = []
    /// `changedIDs(since:)` can answer from this generation on.
    @ObservationIgnored private var logStart = 0

    #if DEBUG
    /// For tests and the probe.
    @ObservationIgnored private(set) var fullReads = 0
    @ObservationIgnored private(set) var rowsRead = 0
    #endif

    // MARK: Answering

    /// The photo's record, or nil when it is not known to be current.
    func record(for id: String) -> PhotoRecord? {
        guard isReady, !needsFullRead, !isReadingAll, unplacedOverrides.isEmpty, !dirtyIDs.contains(id) else { return nil }
        return maps.record(for: id)
    }

    /// True while every photo the replica knows is current.
    var isCurrent: Bool {
        isReady && !needsFullRead && !isReadingAll && unplacedOverrides.isEmpty && dirtyRows.isEmpty && dirtyIDs.isEmpty
    }

    /// The photos whose records changed since `generation`, or nil when that
    /// is no longer known (then every photo may have changed).
    func changedIDs(since from: Int) -> Set<String>? {
        if from == generation { return [] }
        guard from >= logStart, from < generation else { return nil }
        var ids: Set<String> = []
        for entry in changeLog where entry.generation > from { ids.formUnion(entry.ids) }
        return ids
    }

    // MARK: Following saves

    func start(container: ModelContainer) {
        guard Self.isEnabled, self.container == nil else { return }
        self.container = container
        needsFullRead = true
        oldestChangeAt = CACurrentMediaTime()
        schedule()
    }

    /// One save to this store's container, as the store read it.
    func noteSave(_ changes: SavedChanges) {
        guard container != nil else { return }
        guard changes.isKnown else {
            noteUnknownSave()
            return
        }
        let photoEntity: String = String(describing: MediaItem.self)
        let placeEntity: String = String(describing: Place.self)
        let overrideEntity: String = String(describing: PlaceOverride.self)
        var noted = false
        for row in changes.inserted + changes.updated + changes.deleted {
            switch row.entityName {
            case photoEntity:
                markDirty(row)
                noted = true
            case placeEntity:
                markDirty(maps.photosByPlaceRow[row] ?? [])
                noted = true
            case overrideEntity:
                if let photos = maps.photosByOverrideRow[row] {
                    markDirty(photos)
                } else {
                    unplacedOverrides.insert(row)
                }
                noted = true
            default:
                continue
            }
        }
        guard noted else { return }
        if oldestChangeAt == nil { oldestChangeAt = CACurrentMediaTime() }
        schedule()
    }

    /// A save that could not say what it touched: everything is read again.
    func noteUnknownSave() {
        guard container != nil else { return }
        needsFullRead = true
        if oldestChangeAt == nil { oldestChangeAt = CACurrentMediaTime() }
        schedule()
    }

    private func markDirty(_ row: PersistentIdentifier) {
        dirtyRows.insert(row)
        if let id = maps.recordByRow[row]?.id { dirtyIDs.insert(id) }
    }

    private func markDirty(_ rows: Set<PersistentIdentifier>) {
        for row in rows { markDirty(row) }
    }

    // MARK: Reading in the background

    /// Starts a read unless one runs; a read that ends with more waiting
    /// starts the next.
    private func schedule() {
        guard reading == nil, let container else { return }
        if needsFullRead {
            needsFullRead = false
            isReadingAll = true
            // Rows noted before now are part of this read; rows noted while it
            // runs are read once more after it.
            dirtyRows = []
            unplacedOverrides = []
            reading = Task { @MainActor [weak self] in
                let started: CFTimeInterval = CACurrentMediaTime()
                let read: (maps: ReplicaMaps, rows: Int) = await Task.detached(priority: .utility) { () -> (maps: ReplicaMaps, rows: Int) in
                    PhotoReplica.readAll(container: container)
                }.value
                self?.applyFull(read.maps, rows: read.rows, readSeconds: CACurrentMediaTime() - started)
            }
            return
        }
        guard !dirtyRows.isEmpty || !unplacedOverrides.isEmpty else { return }
        let rows: [PersistentIdentifier] = Array(dirtyRows)
        let overrides: [PersistentIdentifier] = Array(unplacedOverrides)
        dirtyRows = []
        let idsBeingRead: Set<String> = dirtyIDs
        reading = Task { @MainActor [weak self] in
            let read: ReplicaRowsRead = await Task.detached(priority: .userInitiated) { () -> ReplicaRowsRead in
                PhotoReplica.read(rows: rows, overrides: overrides, container: container)
            }.value
            self?.apply(read, idsRead: idsBeingRead, overridesRead: Set(overrides))
        }
    }

    /// Every photo, a chunk at a time, each chunk in a context of its own
    /// so the models it read can go. Off the main thread.
    nonisolated private static func readAll(container: ModelContainer) -> (maps: ReplicaMaps, rows: Int) {
        let listing = ModelContext(container)
        let rows: [PersistentIdentifier] = (try? listing.fetchIdentifiers(FetchDescriptor<MediaItem>())) ?? []
        var maps = ReplicaMaps()
        maps.recordByRow.reserveCapacity(rows.count)
        for start in stride(from: 0, to: rows.count, by: 2_000) {
            let chunk: [PersistentIdentifier] = Array(rows[start..<min(start + 2_000, rows.count)])
            autoreleasepool {
                let context = ModelContext(container)
                for (row, record) in records(chunk, in: context) { maps.set(record, at: row) }
            }
        }
        return (maps: maps, rows: rows.count)
    }

    /// The given photos, and what overrides no record was read with belong
    /// to: a photo (read too) or a place (handed back). A row that is gone
    /// is reported as gone. Off the main thread.
    nonisolated private static func read(
        rows: [PersistentIdentifier],
        overrides: [PersistentIdentifier],
        container: ModelContainer
    ) -> ReplicaRowsRead {
        let context = ModelContext(container)
        var wanted: Set<PersistentIdentifier> = Set(rows)
        var overridePlaces: [PersistentIdentifier] = []
        if !overrides.isEmpty {
            let descriptor = FetchDescriptor<PlaceOverride>(
                predicate: #Predicate<PlaceOverride> { overrides.contains($0.persistentModelID) }
            )
            let found: [PlaceOverride] = (try? context.fetch(descriptor)) ?? []
            var mediaIDs: [String] = []
            for row in found {
                if let mediaID = row.mediaID ?? row.mediaItem?.id { mediaIDs.append(mediaID) }
                if let place = row.place { overridePlaces.append(place.persistentModelID) }
            }
            if !mediaIDs.isEmpty {
                let photos = FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { mediaIDs.contains($0.id) })
                wanted.formUnion((try? context.fetchIdentifiers(photos)) ?? [])
            }
        }
        let found: [PersistentIdentifier: PhotoRecord] = records(Array(wanted), in: context)
        let gone: [PersistentIdentifier] = wanted.filter { (row: PersistentIdentifier) -> Bool in found[row] == nil }
        return ReplicaRowsRead(found: found, gone: gone, overridePlaces: overridePlaces)
    }

    nonisolated private static func records(_ rows: [PersistentIdentifier], in context: ModelContext) -> [PersistentIdentifier: PhotoRecord] {
        var result: [PersistentIdentifier: PhotoRecord] = [:]
        for start in stride(from: 0, to: rows.count, by: 500) {
            let chunk: [PersistentIdentifier] = Array(rows[start..<min(start + 500, rows.count)])
            var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { chunk.contains($0.persistentModelID) })
            descriptor.relationshipKeyPathsForPrefetching = [\.place, \.placeOverrides]
            let models: [MediaItem] = (try? context.fetch(descriptor)) ?? []
            for model in models { result[model.persistentModelID] = PhotoRecord(model) }
        }
        return result
    }

    // MARK: Swapping in

    private func applyFull(_ read: ReplicaMaps, rows: Int, readSeconds: Double) {
        reading = nil
        isReadingAll = false
        #if DEBUG
        let probeStarted: CFTimeInterval = CACurrentMediaTime()
        #endif
        maps = read
        // Rows noted while everything was read may have been read before
        // their save landed: they stay dirty and are read once more.
        dirtyIDs = Set(dirtyRows.compactMap { (row: PersistentIdentifier) -> String? in maps.recordByRow[row]?.id })
        generation &+= 1
        logStart = generation
        changeLog = []
        isReady = true
        #if DEBUG
        fullReads += 1
        rowsRead += rows
        PageProbe.tally("replica: full read (off main)", seconds: readSeconds)
        PageProbe.job("replica: swap in everything", since: probeStarted)
        #endif
        noteApplied()
        schedule()
    }

    private func apply(_ read: ReplicaRowsRead, idsRead: Set<String>, overridesRead: Set<PersistentIdentifier>) {
        reading = nil
        #if DEBUG
        let probeStarted: CFTimeInterval = CACurrentMediaTime()
        #endif
        var changed: Set<String> = []
        for (row, record) in read.found {
            let old: PhotoRecord? = maps.recordByRow[row]
            guard old != record else { continue }
            maps.set(record, at: row)
            changed.insert(record.id)
            if let old, old.id != record.id { changed.insert(old.id) }
        }
        for row in read.gone {
            if let old = maps.remove(row) { changed.insert(old.id) }
        }
        unplacedOverrides.subtract(overridesRead)
        // A place's own override: every photo under that place, next.
        for place in read.overridePlaces { markDirty(maps.photosByPlaceRow[place] ?? []) }
        // Only what was read is current now; anything noted meanwhile waits.
        dirtyIDs.subtract(idsRead)
        for row in dirtyRows { if let id = maps.recordByRow[row]?.id { dirtyIDs.insert(id) } }
        if !changed.isEmpty {
            generation &+= 1
            changeLog.append((generation: generation, ids: changed))
            if changeLog.count > 64 {
                changeLog.removeFirst(changeLog.count - 64)
                logStart = (changeLog.first?.generation ?? generation) - 1
            }
        }
        #if DEBUG
        rowsRead += read.found.count
        PageProbe.job("replica: swap in changed photos", since: probeStarted)
        #endif
        noteApplied()
        schedule()
    }

    /// The time from the oldest change noted to its records being in.
    private func noteApplied() {
        guard isCurrent, let since = oldestChangeAt else { return }
        oldestChangeAt = nil
        #if DEBUG
        PageProbe.tally("replica: save to records in", seconds: CACurrentMediaTime() - since)
        #endif
    }
}
