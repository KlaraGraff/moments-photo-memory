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
    let overrideRows: Set<PersistentIdentifier>

    /// Each relation is walked once; the names follow the same rules as
    /// `MediaItem.effectivePlaceName`, `displayPlaceName` and `namedPlace`
    /// (the tests compare them photo by photo).
    init(_ item: MediaItem) {
        var places: [PersistentIdentifier: PlaceNamesRead] = [:]
        self.init(item, places: &places)
    }

    /// The same, taking what the photo's place gives from `places` when
    /// that place was read already (in this read), and adding it otherwise.
    init(_ item: MediaItem, places: inout [PersistentIdentifier: PlaceNamesRead]) {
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
        // A set: a to-many relationship lists its rows in no fixed order,
        // and two reads of one photo must give equal records.
        var overrideSet = Set<PersistentIdentifier>(overrides.map { (row: PlaceOverride) -> PersistentIdentifier in row.persistentModelID })
        let local: PlaceOverride? = overrides.first { (row: PlaceOverride) -> Bool in row.accountID == MomentsAccount.localID }
        let typed: String? = local?.nameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let override: String? = typed?.isEmpty == false ? typed : nil
        var placeNames: PlaceNamesRead?
        if let place = item.place {
            let row: PersistentIdentifier = place.persistentModelID
            if let known = places[row] {
                placeNames = known
            } else {
                let read = PlaceNamesRead(place)
                places[row] = read
                placeNames = read
            }
        }
        effectivePlaceName = override ?? placeNames?.name
        displayPlaceName = override ?? placeNames?.displayName
        namedPlace = override ?? placeNames?.resolvedName
        placeRows = placeNames?.rows ?? []
        overrideSet.formUnion(placeNames?.overrideRows ?? [])
        overrideRows = overrideSet
    }

    /// The day a day memory of this photo is written under.
    var dayKey: String? {
        PhotoNoteDay.key(localDayKey: localDayKey, dateWasCorrected: dateWasCorrected, effectiveCaptureDate: effectiveCaptureDate)
    }
}

/// What a photo's names take from its place, the same for every photo
/// there: read once per place in a read, not once per photo, so a full
/// read does not walk each place's parents and overrides again for each of
/// its photos. The arrays and strings are shared by those photos' records.
struct PlaceNamesRead: Sendable, Equatable {
    let name: String
    let displayName: String
    let resolvedName: String?
    /// The place and its parents (the ones its names come from).
    let rows: [PersistentIdentifier]
    /// Their overrides (a renamed place).
    let overrideRows: [PersistentIdentifier]

    init(_ place: Place) {
        name = place.name
        displayName = place.displayName
        resolvedName = PlaceDisplayName.resolvedName(of: place)
        var rows: [PersistentIdentifier] = []
        var overrides: [PersistentIdentifier] = []
        var current: Place? = place
        // The same depth `PlaceDisplayName` walks; a place's own override
        // (a renamed place) names it too.
        while let candidate = current, rows.count < 5 {
            rows.append(candidate.persistentModelID)
            for row in candidate.overrides { overrides.append(row.persistentModelID) }
            current = candidate.parent
        }
        self.rows = rows
        overrideRows = overrides
    }
}

/// Hands a value to a background task, which takes it out or lets it go,
/// so the last reference to it (a whole copy: tens of thousands of records)
/// is not dropped on the main thread, as a closure that captured the value
/// would drop it when its task ends there. Only the task touches it after
/// it is handed over.
private final class HandOff<Value>: @unchecked Sendable {
    private var value: Value?
    init(_ value: Value?) { self.value = value }
    func take() -> Value? {
        defer { value = nil }
        return value
    }
    func release() { value = nil }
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

    /// The record of the one live photo with this string id. Nil when none
    /// is live (the search reads live photos only), or when two live rows
    /// share the id: then which one the store lists is its own choice.
    func record(for id: String) -> PhotoRecord? {
        guard let rows = rowsByID[id] else { return nil }
        var found: PhotoRecord?
        for row in rows {
            guard let record = recordByRow[row], !record.isDeleted else { continue }
            if found != nil { return nil }
            found = record
        }
        return found
    }
}

/// What a full read brought back.
private struct ReplicaFullRead: Sendable {
    let maps: ReplicaMaps
    let rows: Int
    /// The photos whose records differ from the copy before the read (new,
    /// gone or changed); nil when there was none to compare with.
    let changedIDs: Set<String>?
    let failed: Bool
}

/// What one background read brought back.
private struct ReplicaRowsRead: Sendable {
    let found: [PersistentIdentifier: PhotoRecord]
    let gone: [PersistentIdentifier]
    /// A fetch failed: what it would have found is unknown.
    let failed: Bool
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
/// `record(for:)` says nil and the caller reads the model, as before. It
/// follows saved state: an edit not saved yet, or another context's save in
/// the moment before its notification arrives, shows in the model first and
/// in the record once the save is noted and read.
///
/// The first of the read-only copies in the whole-app plan (2-0): one
/// table, one user (the search), to measure how long the copy takes to
/// build, how long a save takes to reach it, and how much it saves.
@MainActor
@Observable
final class PhotoReplica {
    /// On in Debug builds (the probe's), off in Release until the
    /// validation's numbers decide; `-MomentsPhotoReplica NO` or `YES`
    /// switches it, so one build can measure both ways. Unit tests turn it
    /// on where they test it.
    static var isEnabled: Bool = {
        #if DEBUG
        if UnitTestHostDelegate.isUnitTestHost { return false }
        let byDefault: Bool = true
        #else
        let byDefault: Bool = false
        #endif
        // A launch argument arrives as the string "NO"; `bool(forKey:)` reads it.
        let defaults: UserDefaults = UserDefaults.standard
        return defaults.object(forKey: "MomentsPhotoReplica") == nil ? byDefault : defaults.bool(forKey: "MomentsPhotoReplica")
    }()

    /// More photos than this to read again at once: everything is read
    /// again instead, as swapping a full read in costs the main thread one
    /// assignment, and patching this many records in costs it far more.
    /// (A variable so tests can make it small.)
    static var fullReadThreshold = 5_000

    /// At most this many photo ids in the change log in all. A user asking
    /// further back is told anything may have changed, and reads every
    /// photo again, which costs it about as much as this many.
    static var changeLogLimit = 20_000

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
    /// Any photo may have changed without the replica knowing which (a save
    /// that could not say what it touched, a read that failed, an override
    /// not placed yet when a full read started): nothing is answered until
    /// a full read that started after it is in. A full read started only
    /// because many known photos changed leaves the others answered.
    @ObservationIgnored private var everythingUncertain = false
    /// Moves with each such event, so a full read can tell whether one came
    /// while it ran.
    @ObservationIgnored private var uncertainEpoch = 0
    /// Places and overrides saved while a read ran: the read may have made
    /// links to them the maps did not have when they were noted, so the
    /// photos they reach in the new maps are read again after it.
    @ObservationIgnored private var placesNotedDuringRead: Set<PersistentIdentifier> = []
    @ObservationIgnored private var overridesNotedDuringRead: Set<PersistentIdentifier> = []
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// When the oldest change still waiting was noted.
    @ObservationIgnored private var oldestChangeAt: CFTimeInterval?
    /// The string ids each recent generation changed, newest last.
    @ObservationIgnored private var changeLog: [(generation: Int, ids: Set<String>)] = []
    /// `changedIDs(since:)` can answer from this generation on.
    @ObservationIgnored private var logStart = 0
    /// The ids in the change log, counted.
    @ObservationIgnored private var changeLogCount = 0

    #if DEBUG
    /// For tests and the probe.
    @ObservationIgnored private(set) var fullReads = 0
    @ObservationIgnored private(set) var rowsRead = 0
    /// Tests hold a finished read here, before it is swapped in, to save
    /// something while it is in flight.
    @ObservationIgnored var holdsReads = false
    @ObservationIgnored private(set) var heldReads = 0

    private func waitWhileHeld() async {
        guard holdsReads else { return }
        heldReads += 1
        while holdsReads { try? await Task.sleep(for: .milliseconds(10)) }
    }
    #endif

    // MARK: Answering

    /// The photo's record, or nil when it is not known to be current.
    func record(for id: String) -> PhotoRecord? {
        guard isReady, !everythingUncertain, unplacedOverrides.isEmpty, !dirtyIDs.contains(id) else { return nil }
        return maps.record(for: id)
    }

    /// True while every photo the replica knows is current.
    var isCurrent: Bool {
        isReady && !everythingUncertain && !needsFullRead && !isReadingAll && unplacedOverrides.isEmpty && dirtyRows.isEmpty && dirtyIDs.isEmpty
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
        noteUncertain()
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
                if reading != nil { placesNotedDuringRead.insert(row) }
                noted = true
            case overrideEntity:
                if let photos = maps.photosByOverrideRow[row] {
                    markDirty(photos)
                } else {
                    unplacedOverrides.insert(row)
                }
                if reading != nil { overridesNotedDuringRead.insert(row) }
                noted = true
            default:
                continue
            }
        }
        guard noted else { return }
        if oldestChangeAt == nil { oldestChangeAt = CACurrentMediaTime() }
        if dirtyRows.count > Self.fullReadThreshold { needsFullRead = true }
        schedule()
    }

    /// A save that could not say what it touched: everything is read again.
    func noteUnknownSave() {
        guard container != nil else { return }
        needsFullRead = true
        noteUncertain()
        if oldestChangeAt == nil { oldestChangeAt = CACurrentMediaTime() }
        schedule()
    }

    private func noteUncertain() {
        everythingUncertain = true
        uncertainEpoch &+= 1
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
            // An override not placed yet could be under any photo: until this
            // read is in, nothing is answered.
            if !unplacedOverrides.isEmpty { noteUncertain() }
            let epoch: Int = uncertainEpoch
            // Rows noted before now are part of this read; rows noted while it
            // runs are read once more after it. Their ids stay unanswered
            // until then; every other photo is still answered.
            dirtyRows = []
            unplacedOverrides = []
            placesNotedDuringRead = []
            overridesNotedDuringRead = []
            // The copy as it is now, to tell which records the read changes
            // (no other read changes it while this one runs).
            let previous = HandOff<ReplicaMaps>(isReady ? maps : nil)
            reading = Task { @MainActor [weak self] in
                let started: CFTimeInterval = CACurrentMediaTime()
                let read: ReplicaFullRead = await Task.detached(priority: .utility) { () -> ReplicaFullRead in
                    PhotoReplica.readAll(container: container, previous: previous.take())
                }.value
                #if DEBUG
                await self?.waitWhileHeld()
                #endif
                self?.applyFull(read, epoch: epoch, readSeconds: CACurrentMediaTime() - started)
            }
            return
        }
        guard !dirtyRows.isEmpty || !unplacedOverrides.isEmpty else { return }
        let rows: [PersistentIdentifier] = Array(dirtyRows)
        let overrides: [PersistentIdentifier] = Array(unplacedOverrides)
        dirtyRows = []
        placesNotedDuringRead = []
        overridesNotedDuringRead = []
        let idsBeingRead: Set<String> = dirtyIDs
        reading = Task { @MainActor [weak self] in
            // The same priority as the full read: during an import the store
            // reads the same rows on the main thread, and this must not crowd it.
            let read: ReplicaRowsRead = await Task.detached(priority: .utility) { () -> ReplicaRowsRead in
                PhotoReplica.read(rows: rows, overrides: overrides, container: container)
            }.value
            #if DEBUG
            await self?.waitWhileHeld()
            #endif
            self?.apply(read, idsRead: idsBeingRead, overridesRead: Set(overrides))
        }
    }

    /// Every photo, a chunk at a time, each chunk in a context of its own
    /// so the models it read can go; what each place gives is read once for
    /// the whole read. Off the main thread.
    nonisolated private static func readAll(container: ModelContainer, previous: ReplicaMaps?) -> ReplicaFullRead {
        let listing = ModelContext(container)
        var failed = false
        var rows: [PersistentIdentifier] = []
        do { rows = try listing.fetchIdentifiers(FetchDescriptor<MediaItem>()) } catch { failed = true }
        var maps = ReplicaMaps()
        maps.recordByRow.reserveCapacity(rows.count)
        var places: [PersistentIdentifier: PlaceNamesRead] = [:]
        for start in stride(from: 0, to: rows.count, by: 2_000) {
            let chunk: [PersistentIdentifier] = Array(rows[start..<min(start + 2_000, rows.count)])
            autoreleasepool {
                let context = ModelContext(container)
                let read: (records: [PersistentIdentifier: PhotoRecord], failed: Bool) = records(chunk, in: context, places: &places)
                if read.failed { failed = true }
                for (row, record) in read.records { maps.set(record, at: row) }
            }
        }
        var changed: Set<String>?
        if let previous {
            var ids: Set<String> = []
            for (row, record) in maps.recordByRow where previous.recordByRow[row] != record {
                ids.insert(record.id)
                if let old = previous.recordByRow[row], old.id != record.id { ids.insert(old.id) }
            }
            for (row, old) in previous.recordByRow where maps.recordByRow[row] == nil { ids.insert(old.id) }
            changed = ids
        }
        return ReplicaFullRead(maps: maps, rows: rows.count, changedIDs: changed, failed: failed)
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
        var failed = false
        if !overrides.isEmpty {
            let descriptor = FetchDescriptor<PlaceOverride>(
                predicate: #Predicate<PlaceOverride> { overrides.contains($0.persistentModelID) }
            )
            var found: [PlaceOverride] = []
            do { found = try context.fetch(descriptor) } catch { failed = true }
            var named: [String] = []
            for row in found {
                if let mediaID = row.mediaID ?? row.mediaItem?.id { named.append(mediaID) }
                if let place = row.place { overridePlaces.append(place.persistentModelID) }
            }
            let mediaIDs: [String] = named
            if !mediaIDs.isEmpty {
                let photos = FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { mediaIDs.contains($0.id) })
                do { wanted.formUnion(try context.fetchIdentifiers(photos)) } catch { failed = true }
            }
        }
        var places: [PersistentIdentifier: PlaceNamesRead] = [:]
        let read: (records: [PersistentIdentifier: PhotoRecord], failed: Bool) = records(Array(wanted), in: context, places: &places)
        let gone: [PersistentIdentifier] = wanted.filter { (row: PersistentIdentifier) -> Bool in read.records[row] == nil }
        return ReplicaRowsRead(found: read.records, gone: gone, failed: failed || read.failed, overridePlaces: overridePlaces)
    }

    nonisolated private static func records(
        _ rows: [PersistentIdentifier],
        in context: ModelContext,
        places: inout [PersistentIdentifier: PlaceNamesRead]
    ) -> (records: [PersistentIdentifier: PhotoRecord], failed: Bool) {
        var result: [PersistentIdentifier: PhotoRecord] = [:]
        var failed = false
        for start in stride(from: 0, to: rows.count, by: 500) {
            let chunk: [PersistentIdentifier] = Array(rows[start..<min(start + 500, rows.count)])
            var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { chunk.contains($0.persistentModelID) })
            descriptor.relationshipKeyPathsForPrefetching = [\.place, \.placeOverrides]
            do {
                let models: [MediaItem] = try context.fetch(descriptor)
                for model in models { result[model.persistentModelID] = PhotoRecord(model, places: &places) }
            } catch {
                failed = true
            }
        }
        return (records: result, failed: failed)
    }

    // MARK: Swapping in

    private func applyFull(_ read: ReplicaFullRead, epoch: Int, readSeconds: Double) {
        reading = nil
        isReadingAll = false
        #if DEBUG
        let probeStarted: CFTimeInterval = CACurrentMediaTime()
        #endif
        // The old copy is let go off the main thread: freeing 50,000 records
        // took up to 95 ms of it. Nothing on the main thread holds it after
        // the swap, so the task's release is the last one.
        let old = HandOff(maps)
        maps = read.maps
        Task.detached(priority: .background) { () -> Void in old.release() }
        // Rows noted while everything was read may have been read before
        // their save landed: they stay dirty and are read once more.
        dirtyIDs = Set(dirtyRows.compactMap { (row: PersistentIdentifier) -> String? in maps.recordByRow[row]?.id })
        markNotedDuringRead()
        generation &+= 1
        if let changed = read.changedIDs {
            // Which records the read changed is known: users read only those.
            logChange(changed)
        } else {
            logStart = generation
            changeLog = []
            changeLogCount = 0
        }
        isReady = true
        if read.failed {
            // What the failed fetches would have found is unknown. Read again
            // with the next save rather than at once, so a store that keeps
            // failing does not keep the replica reading.
            noteUncertain()
            needsFullRead = true
        } else if uncertainEpoch == epoch {
            everythingUncertain = false
        }
        #if DEBUG
        fullReads += 1
        rowsRead += read.rows
        PageProbe.tally("replica: full read (off main)", seconds: readSeconds)
        PageProbe.job("replica: swap in everything", since: probeStarted)
        #endif
        noteApplied()
        if !read.failed { schedule() }
    }

    /// Notes the photos one generation changed, keeping the last 64
    /// generations and at most `changeLogLimit` ids.
    private func logChange(_ ids: Set<String>) {
        changeLog.append((generation: generation, ids: ids))
        changeLogCount += ids.count
        while !changeLog.isEmpty && (changeLog.count > 64 || changeLogCount > Self.changeLogLimit) {
            let dropped: (generation: Int, ids: Set<String>) = changeLog.removeFirst()
            changeLogCount -= dropped.ids.count
            // Every generation has its entry: from this one on is still known.
            logStart = dropped.generation
        }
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
        if read.failed {
            // What a failed fetch would have found is unknown: everything again.
            needsFullRead = true
            noteUncertain()
        }
        // An override saved again while it was being placed stays unplaced.
        unplacedOverrides.subtract(overridesRead.subtracting(overridesNotedDuringRead))
        markNotedDuringRead()
        // A place's own override: every photo under that place, next. Those
        // just read were read after it was saved, so they have it already.
        let justRead: Set<PersistentIdentifier> = Set(read.found.keys)
        for place in read.overridePlaces {
            for row in maps.photosByPlaceRow[place] ?? [] where !justRead.contains(row) { markDirty(row) }
        }
        if dirtyRows.count > Self.fullReadThreshold { needsFullRead = true }
        // Only what was read is current now; anything noted meanwhile waits.
        dirtyIDs.subtract(idsRead)
        for row in dirtyRows { if let id = maps.recordByRow[row]?.id { dirtyIDs.insert(id) } }
        if !changed.isEmpty {
            generation &+= 1
            logChange(changed)
        }
        #if DEBUG
        rowsRead += read.found.count
        PageProbe.job("replica: swap in changed photos", since: probeStarted)
        #endif
        noteApplied()
        schedule()
    }

    /// Places and overrides saved while the read that just ended ran: the
    /// photos they reach in the maps as they are now are read again.
    private func markNotedDuringRead() {
        for place in placesNotedDuringRead { markDirty(maps.photosByPlaceRow[place] ?? []) }
        for override in overridesNotedDuringRead { markDirty(maps.photosByOverrideRow[override] ?? []) }
        placesNotedDuringRead = []
        overridesNotedDuringRead = []
        if dirtyRows.count > Self.fullReadThreshold { needsFullRead = true }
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
