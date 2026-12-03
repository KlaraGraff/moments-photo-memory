import Foundation
import Observation
import QuartzCore
import SwiftData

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

/// Saves to the replica's container, noted on the thread that made them as
/// `ModelContext.didSave` is posted, before that save returns. The main
/// thread takes them out before it answers anything, so it never waits for
/// the main queue to reach another observer before it knows of a save.
private final class SaveInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [SavedChanges] = []

    func post(_ changes: SavedChanges) {
        lock.lock()
        pending.append(changes)
        lock.unlock()
    }

    func takeAll() -> [SavedChanges] {
        lock.lock()
        defer {
            pending = []
            lock.unlock()
        }
        return pending
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending.isEmpty
    }
}

/// A dictionary kept in 64 smaller ones, chosen by the key's hash. A copy
/// shares them all, and a change then copies only the one it lands in: when
/// a page holds a snapshot of 50,000 records, a save of one photo copies
/// some 800 of them on the main thread, not all 50,000. Each shard keeps
/// its values in one dense array, so a large value takes no room in the
/// hash table's empty slots (a dictionary keeps a value's room in every
/// slot, used or not). Lookups cost one more hash.
struct ShardedTable<Key: Hashable & Sendable, Value: Sendable>: Sendable, Sequence {
    fileprivate struct Shard: Sendable {
        /// Where each key's value is in `values` (and the key in `keys`).
        var slots: [Key: Int] = [:]
        var keys: [Key] = []
        var values: [Value] = []
    }

    struct Iterator: IteratorProtocol {
        fileprivate let shards: [Shard]
        fileprivate var shard: Int = 0
        fileprivate var slot: Int = 0

        fileprivate init(_ shards: [Shard]) { self.shards = shards }

        mutating func next() -> (key: Key, value: Value)? {
            while shard < shards.count {
                if slot < shards[shard].keys.count {
                    defer { slot += 1 }
                    return (shards[shard].keys[slot], shards[shard].values[slot])
                }
                shard += 1
                slot = 0
            }
            return nil
        }
    }

    private static var shardCount: Int { 64 }
    private var shards: [Shard] = Array(repeating: Shard(), count: 64)
    private(set) var count: Int = 0

    // `hashValue` is the same for a key for as long as the app runs, which
    // is as long as a table lives.
    private static func shard(of key: Key) -> Int {
        Int(UInt(bitPattern: key.hashValue) % UInt(shardCount))
    }

    var isEmpty: Bool { count == 0 }

    subscript(key: Key) -> Value? {
        get {
            let shard: Int = Self.shard(of: key)
            guard let slot = shards[shard].slots[key] else { return nil }
            return shards[shard].values[slot]
        }
        set {
            guard let newValue else {
                removeValue(forKey: key)
                return
            }
            let shard: Int = Self.shard(of: key)
            if let slot = shards[shard].slots[key] {
                shards[shard].values[slot] = newValue
            } else {
                insert(newValue, for: key, in: shard)
            }
        }
    }

    /// Changes the value at `key` in place, starting from `defaultValue`
    /// when there is none.
    mutating func update(_ key: Key, default defaultValue: @autoclosure () -> Value, _ change: (inout Value) -> Void) {
        let shard: Int = Self.shard(of: key)
        if let slot = shards[shard].slots[key] {
            change(&shards[shard].values[slot])
        } else {
            var value: Value = defaultValue()
            change(&value)
            insert(value, for: key, in: shard)
        }
    }

    @discardableResult
    mutating func removeValue(forKey key: Key) -> Value? {
        let shard: Int = Self.shard(of: key)
        guard let slot = shards[shard].slots.removeValue(forKey: key) else { return nil }
        let removed: Value = shards[shard].values[slot]
        let last: Int = shards[shard].values.count - 1
        if slot != last {
            // The last value moves into the hole.
            let moved: Key = shards[shard].keys[last]
            shards[shard].keys[slot] = moved
            shards[shard].values[slot] = shards[shard].values[last]
            shards[shard].slots[moved] = slot
        }
        shards[shard].keys.removeLast()
        shards[shard].values.removeLast()
        count -= 1
        return removed
    }

    private mutating func insert(_ value: Value, for key: Key, in shard: Int) {
        shards[shard].slots[key] = shards[shard].values.count
        shards[shard].keys.append(key)
        shards[shard].values.append(value)
        count += 1
    }

    /// Room for about `capacity` values in the shards' arrays, so a full
    /// read does not grow them as it goes (the small key maps still grow).
    mutating func reserveCapacity(_ capacity: Int) {
        let each: Int = capacity / Self.shardCount + capacity / (Self.shardCount * 8) + 1
        for index in shards.indices {
            shards[index].keys.reserveCapacity(each)
            shards[index].values.reserveCapacity(each)
        }
    }

    func makeIterator() -> Iterator { Iterator(shards) }
}

/// The replica's tables and the lookups built from them: made in the
/// background by a full read, kept up to date on the main thread after it,
/// and handed to pages as a `ReplicaSnapshot` to build from off the main
/// thread. A value: a copy is never changed by later saves.
struct ReplicaTables: Sendable {
    // The tables as large as the library are kept in shards, so a save
    // while a page holds a snapshot copies a small part of them.

    /// Every photo row's record, deleted ones included.
    fileprivate(set) var recordByRow = ShardedTable<PersistentIdentifier, PhotoRecord>()
    fileprivate(set) var rowsByID = ShardedTable<String, Set<PersistentIdentifier>>()
    /// The photos at each place, by the place's row: a place deleted reads
    /// them again. (A renamed one does not: their names are in the place
    /// table.)
    fileprivate(set) var photosByPlaceRow: [PersistentIdentifier: Set<PersistentIdentifier>] = [:]
    /// The photos each override, favorite, tag link, tag or memory row was
    /// read into.
    fileprivate(set) var photosByRelatedRow: [PersistentIdentifier: Set<PersistentIdentifier>] = [:]
    /// Every memory row's record.
    fileprivate(set) var memoryByRow: [PersistentIdentifier: MemoryRecord] = [:]
    fileprivate(set) var memoryRowsByPhotoRow: [PersistentIdentifier: Set<PersistentIdentifier>] = [:]
    /// Every face row's record.
    fileprivate(set) var faceByRow = ShardedTable<PersistentIdentifier, FaceRecord>()
    /// The small tables, each read whole: every place, chapter and tag.
    fileprivate(set) var placeTable = PlaceTable()
    fileprivate(set) var tripByID: [String: TripRecord] = [:]
    fileprivate(set) var tagByID: [String: TagRecord] = [:]

    /// The record of the one live photo with this string id. Nil when none
    /// is live, or when two live rows share the id: then which one the
    /// store lists is its own choice.
    func record(for id: String) -> PhotoRecord? {
        liveRow(for: id).flatMap { (row: PersistentIdentifier) -> PhotoRecord? in recordByRow[row] }
    }

    /// The row of the one live photo with this string id, under the same
    /// rule as `record(for:)`.
    func liveRow(for id: String) -> PersistentIdentifier? {
        guard let rows = rowsByID[id] else { return nil }
        var found: PersistentIdentifier?
        for row in rows {
            guard let record = recordByRow[row], !record.isDeleted else { continue }
            if found != nil { return nil }
            found = row
        }
        return found
    }

    /// The photo's place names, from its override and the place table.
    func placeNames(of record: PhotoRecord) -> PhotoPlaceNames {
        PhotoPlaceNames(
            placeOverrideName: record.placeOverrideName,
            place: record.placeRow.flatMap { (row: PersistentIdentifier) -> PlaceRecord? in placeTable.byRow[row] }
        )
    }

    /// The memories the live photo with this id lists (`MediaItem.memories`),
    /// in no particular order.
    func memories(ofPhoto id: String) -> [MemoryRecord] {
        guard let row = liveRow(for: id) else { return [] }
        return memories(ofPhotoRow: row)
    }

    /// The memories the photo at this row lists, in no particular order.
    func memories(ofPhotoRow photoRow: PersistentIdentifier) -> [MemoryRecord] {
        guard let rows = memoryRowsByPhotoRow[photoRow] else { return [] }
        return rows.compactMap { (row: PersistentIdentifier) -> MemoryRecord? in memoryByRow[row] }
    }

    fileprivate mutating func set(_ record: PhotoRecord, at row: PersistentIdentifier) {
        if let old = recordByRow[row] {
            // Most saves change a field, not what the record links to: then
            // only its own table is touched (and, while a page holds a
            // snapshot, only that table is copied).
            if old.id == record.id && old.placeRow == record.placeRow && old.relatedRows == record.relatedRows {
                recordByRow[row] = record
                return
            }
            unlink(old, at: row)
        }
        recordByRow[row] = record
        rowsByID.update(record.id, default: []) { (rows: inout Set<PersistentIdentifier>) in _ = rows.insert(row) }
        if let place = record.placeRow { photosByPlaceRow[place, default: []].insert(row) }
        for related in record.relatedRows { photosByRelatedRow[related, default: []].insert(row) }
    }

    fileprivate mutating func remove(_ row: PersistentIdentifier) -> PhotoRecord? {
        guard let old = recordByRow.removeValue(forKey: row) else { return nil }
        unlink(old, at: row)
        return old
    }

    private mutating func unlink(_ record: PhotoRecord, at row: PersistentIdentifier) {
        Self.take(row, from: record.id, in: &rowsByID)
        if let place = record.placeRow { Self.take(row, from: place, in: &photosByPlaceRow) }
        for related in record.relatedRows { Self.take(row, from: related, in: &photosByRelatedRow) }
    }

    /// Sets a memory's record; returns the one it replaced.
    @discardableResult
    fileprivate mutating func setMemory(_ memory: MemoryRecord, at row: PersistentIdentifier) -> MemoryRecord? {
        let old: MemoryRecord? = removeMemory(row)
        memoryByRow[row] = memory
        if let photoRow = memory.photoRow { memoryRowsByPhotoRow[photoRow, default: []].insert(row) }
        return old
    }

    fileprivate mutating func removeMemory(_ row: PersistentIdentifier) -> MemoryRecord? {
        guard let old = memoryByRow.removeValue(forKey: row) else { return nil }
        if let photoRow = old.photoRow { Self.take(row, from: photoRow, in: &memoryRowsByPhotoRow) }
        return old
    }

    private static func take<Key: Hashable>(_ row: PersistentIdentifier, from key: Key, in map: inout [Key: Set<PersistentIdentifier>]) {
        map[key]?.remove(row)
        if map[key]?.isEmpty == true { map[key] = nil }
    }

    private static func take<Key: Hashable & Sendable>(_ row: PersistentIdentifier, from key: Key, in map: inout ShardedTable<Key, Set<PersistentIdentifier>>) {
        // Taken out first, so the set is not shared while it changes.
        guard var rows = map.removeValue(forKey: key) else { return }
        rows.remove(row)
        if !rows.isEmpty { map[key] = rows }
    }
}

/// Every table at one generation, for a page to build from off the main
/// thread. `PhotoReplica.changes(since:)` then says what changed after it.
struct ReplicaSnapshot: Sendable {
    let generation: Int
    let tables: ReplicaTables
}

/// What changed between two generations.
struct ReplicaChanges: Sendable, Equatable {
    /// Photos whose record or memories changed (new and gone ones too).
    var photoIDs: Set<String> = []
    /// Faces whose record changed (new and gone ones too).
    var faceIDs: Set<String> = []
    /// Whether the place, chapter or tag table changed. A renamed place
    /// changes no photo record: the names of every photo there (and under
    /// it) change with the place table.
    var placesChanged = false
    var tripsChanged = false
    var tagsChanged = false

    var isEmpty: Bool { photoIDs.isEmpty && faceIDs.isEmpty && !placesChanged && !tripsChanged && !tagsChanged }

    mutating func formUnion(_ other: ReplicaChanges) {
        photoIDs.formUnion(other.photoIDs)
        faceIDs.formUnion(other.faceIDs)
        placesChanged = placesChanged || other.placesChanged
        tripsChanged = tripsChanged || other.tripsChanged
        tagsChanged = tagsChanged || other.tagsChanged
    }
}

/// How many saves to each small table were noted, or are in the tables.
private struct SmallTableMarks: Equatable, Sendable {
    var places = 0
    var trips = 0
    var tags = 0
}

/// What a full read brought back.
private struct ReplicaFullRead: Sendable {
    let tables: ReplicaTables
    let rows: Int
    /// What differs from the tables before the read; nil when there were
    /// none to compare with.
    let changes: ReplicaChanges?
    let failed: Bool
}

/// What one background read brought back.
private struct ReplicaRowsRead: Sendable {
    let found: [PersistentIdentifier: PhotoRecord]
    let gone: [PersistentIdentifier]
    let memoriesFound: [PersistentIdentifier: MemoryRecord]
    let memoriesGone: [PersistentIdentifier]
    let facesFound: [PersistentIdentifier: FaceRecord]
    let facesGone: [PersistentIdentifier]
    /// A fetch failed: what it would have found is unknown.
    let failed: Bool
    /// The small tables asked for.
    let small: SmallTablesRead
}

/// A read-only copy of the library as plain records, kept up to date off
/// the main thread: one `PhotoRecord` per photo, one `MemoryRecord` per
/// memory, one `FaceRecord` per face, and small tables of every place,
/// chapter and tag. Each save's changed rows (and the photos of a changed
/// override, favorite, tag link or memory) are read again in the background
/// and swapped in on the main thread in one step; a small table with a save
/// is read again whole. A photo's place names come from the place table, so
/// renaming a place reads only that table.
///
/// It only ever answers for what it knows to be current: while a photo
/// waits to be read again, or anything waits that it cannot place yet (a
/// new row, or a memory, favorite, tag link or override that may have
/// moved), `record(for:)` says nil and `snapshot()` says nil (and a small
/// table with a save waiting says nil), and the caller reads
/// the models, as before. It follows saved state: an edit not saved yet
/// shows in the model first. A save is noted while it is being made, on
/// whichever thread makes it, so from the moment it returns the rows it
/// wrote are not answered until they are read again.
///
/// One owner: the pages only read it. A page that needs a field it does not
/// have asks for the field to be added here, so the records stay one
/// definition with one set of rules for when they go stale.
@MainActor
@Observable
final class PhotoReplica {
    /// On in Debug builds (the probe's), off in Release until the
    /// checkpoint in the plan; `-MomentsPhotoReplica NO` or `YES` switches
    /// it, so one build can measure both ways. Unit tests turn it on where
    /// they test it.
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

    /// More rows than this to read again at once: everything is read again
    /// instead, as swapping a full read in costs the main thread one
    /// assignment, and patching this many records in costs it far more.
    /// (A variable so tests can make it small.)
    static var fullReadThreshold = 5_000

    /// At most this many photo and face ids in the change log in all. A
    /// user asking further back is told anything may have changed, and
    /// reads everything again, which costs it about as much as this many.
    static var changeLogLimit = 20_000

    /// Moves each time records are swapped in.
    private(set) var generation = 0
    /// True once the first full read is in.
    private(set) var isReady = false

    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private let inbox = SaveInbox()
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var tables = ReplicaTables()
    /// Photos (by row) to read again, and new rows to read.
    @ObservationIgnored private var dirtyRows: Set<PersistentIdentifier> = []
    /// The string ids of known photos that wait to be read again (noted or
    /// being read), answered with nil meanwhile.
    @ObservationIgnored private var dirtyIDs: Set<String> = []
    /// Memory and face rows to read again.
    @ObservationIgnored private var dirtyMemoryRows: Set<PersistentIdentifier> = []
    @ObservationIgnored private var dirtyFaceRows: Set<PersistentIdentifier> = []
    /// Overrides, favorites, tag links and memories saved that no known
    /// photo was read with: their photo (or an override's place) is found
    /// in the background. Every photo is answered with nil meanwhile, as any
    /// could be the one.
    @ObservationIgnored private var unplacedRows: Set<PersistentIdentifier> = []
    /// Overrides, favorites and tag links saved that a known photo was read
    /// with: that photo is read again, and so is the photo each is under
    /// now, in case it moved. (A memory's photo is read with the memory
    /// itself.)
    @ObservationIgnored private var relatedToLocate: Set<PersistentIdentifier> = []
    /// The read in flight reads memories, favorites, overrides or tag links
    /// that may now be under a photo they were not read with: as while they
    /// wait, nothing is answered until it is in.
    @ObservationIgnored private var readLocatesRows = false
    /// The read in flight reads photos, memories or a small table, not only
    /// faces: it may bring a photo row not known yet.
    @ObservationIgnored private var readTouchesPhotos = false
    /// Saves to places (and place overrides), chapters and tags noted, and
    /// how many of them the small tables were read after: a table is
    /// answered only while the two agree.
    @ObservationIgnored private var smallNoted = SmallTableMarks()
    @ObservationIgnored private var smallRead = SmallTableMarks()
    /// Everything should be read again.
    @ObservationIgnored private var needsFullRead = false
    /// Any photo may have changed without the replica knowing which (a save
    /// that could not say what it touched, a read that failed, a row not
    /// placed yet when a full read started): nothing is answered until a
    /// full read that started after it is in. A full read started only
    /// because many known rows changed leaves the others answered.
    @ObservationIgnored private var everythingUncertain = false
    /// Moves with each such event, so a full read can tell whether one came
    /// while it ran.
    @ObservationIgnored private var uncertainEpoch = 0
    /// Places deleted and related rows saved while a read ran: the read may
    /// have made links to them the tables did not have when they were
    /// noted, so the photos they reach in the new tables are read again
    /// after it.
    @ObservationIgnored private var placesNotedDuringRead: Set<PersistentIdentifier> = []
    @ObservationIgnored private var relatedNotedDuringRead: Set<PersistentIdentifier> = []
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// When the oldest change still waiting was noted.
    @ObservationIgnored private var oldestChangeAt: CFTimeInterval?
    /// What each recent generation changed, newest last.
    @ObservationIgnored private var changeLog: [(generation: Int, changes: ReplicaChanges)] = []
    /// `changes(since:)` can answer from this generation on.
    @ObservationIgnored private var logStart = 0
    /// The ids in the change log, counted.
    @ObservationIgnored private var changeLogCount = 0

    #if DEBUG
    /// For tests and the probe.
    @ObservationIgnored private(set) var fullReads = 0
    @ObservationIgnored private(set) var rowsRead = 0
    /// Main-thread time the last read of changed rows took to swap in.
    @ObservationIgnored private(set) var lastSwapInSeconds: Double = 0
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

    /// The photo's record, or nil when it is not known to be current. Nil
    /// for every photo while a memory, favorite, tag link or override waits
    /// to be read: it may now belong to a photo it was not read with, and which
    /// one is known only once it is read.
    func record(for id: String) -> PhotoRecord? {
        guard answersRecords, !dirtyIDs.contains(id) else { return nil }
        return tables.record(for: id)
    }

    /// The record of this photo row, under the same rule as
    /// `record(for:)`. For a caller holding the model: when two rows share
    /// a string id (possible through sync, and briefly while a new row
    /// waits to be read), this is the record of the row it holds.
    func record(at row: PersistentIdentifier) -> PhotoRecord? {
        guard answersRecords, let record = tables.recordByRow[row], !record.isDeleted, !dirtyIDs.contains(record.id) else {
            return nil
        }
        return record
    }

    /// Whether `record(for:)` answers for the photos not waiting to be read
    /// themselves: false while it answers none (before the first read, or
    /// while a memory, favorite, tag link or override waits that any photo
    /// could be under). A caller reading many photos can ask this first to
    /// skip asking photo by photo while it is false; `record(for:)` still
    /// asks it for every photo, as a save can be noted between two photos.
    var answersRecords: Bool {
        takeSaves()
        return isReady && !everythingUncertain && !readLocatesRows && unplacedRows.isEmpty && relatedToLocate.isEmpty
            && dirtyMemoryRows.isEmpty
    }

    /// Every place by id, or nil while a save to a place or a place
    /// override waits to be read.
    func places() -> [String: PlaceRecord]? {
        guard placeTableIsCurrent else { return nil }
        return tables.placeTable.byID
    }

    /// A record's place names, or nil while a save to a place or a place
    /// override waits to be read.
    func placeNames(of record: PhotoRecord) -> PhotoPlaceNames? {
        guard placeTableIsCurrent else { return nil }
        return tables.placeNames(of: record)
    }

    private var placeTableIsCurrent: Bool {
        takeSaves()
        return isReady && !everythingUncertain && smallNoted.places == smallRead.places
    }

    /// Every chapter by id, or nil while a save to a chapter waits to be read.
    func trips() -> [String: TripRecord]? {
        takeSaves()
        guard isReady, !everythingUncertain, smallNoted.trips == smallRead.trips else { return nil }
        return tables.tripByID
    }

    /// Every tag by id, or nil while a save to a tag waits to be read.
    func tags() -> [String: TagRecord]? {
        takeSaves()
        guard isReady, !everythingUncertain, smallNoted.tags == smallRead.tags else { return nil }
        return tables.tagByID
    }

    /// True while every record the replica holds is current: nothing waits
    /// and no read is in flight (a read in flight may bring a new row).
    var isCurrent: Bool {
        takeSaves()
        return isReady && reading == nil && !everythingUncertain && !needsFullRead && unplacedRows.isEmpty && relatedToLocate.isEmpty
            && dirtyRows.isEmpty && dirtyIDs.isEmpty && dirtyMemoryRows.isEmpty && dirtyFaceRows.isEmpty && smallNoted == smallRead
    }

    /// True while every photo, memory and small-table record is current;
    /// faces may still wait (the face scan saves faces for minutes after an
    /// import, and touches no photo). A page that reads no face asks this
    /// rather than `isCurrent`.
    var photosAreCurrent: Bool {
        takeSaves()
        return isReady && !readTouchesPhotos && !everythingUncertain && !needsFullRead && unplacedRows.isEmpty
            && relatedToLocate.isEmpty && dirtyRows.isEmpty && dirtyIDs.isEmpty && dirtyMemoryRows.isEmpty && smallNoted == smallRead
    }

    /// The same as `snapshot()` while `photosAreCurrent`: its face table may
    /// be behind, so build nothing from faces with it. When the faces are
    /// read, the generation moves with only `faceIDs` in its changes.
    func photosSnapshot() -> ReplicaSnapshot? {
        guard photosAreCurrent else { return nil }
        return ReplicaSnapshot(generation: generation, tables: tables)
    }

    /// Every table as it is now, or nil unless every record is current.
    /// A value: later saves do not change it, so a page can build from it
    /// off the main thread. Build from it and let it go there, once built:
    /// while a page still holds it, a change copies what it patches on the
    /// main thread (one shard of a library-sized table, a whole smaller
    /// table), and the last copy let go is freed on the thread that lets it
    /// go.
    func snapshot() -> ReplicaSnapshot? {
        guard isCurrent else { return nil }
        return ReplicaSnapshot(generation: generation, tables: tables)
    }

    /// What changed since `generation`, or nil when that is no longer known
    /// (then anything may have changed). Only what was read: a save still
    /// waiting to be read is not in it, so a page also asks `isCurrent`.
    func changes(since from: Int) -> ReplicaChanges? {
        if from == generation { return ReplicaChanges() }
        guard from >= logStart, from < generation else { return nil }
        var changes = ReplicaChanges()
        for entry in changeLog where entry.generation > from { changes.formUnion(entry.changes) }
        return changes
    }

    /// The photos whose records or memories changed since `generation`, or
    /// nil when that is no longer known (then every photo may have changed).
    func changedIDs(since from: Int) -> Set<String>? {
        changes(since: from)?.photoIDs
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Following saves

    func start(container: ModelContainer) {
        guard Self.isEnabled, self.container == nil else { return }
        self.container = container
        // Every context in the process posts this (each test builds its own
        // container); only saves to this container count. `queue: nil` runs
        // it on the saving thread, inside the save.
        let inbox: SaveInbox = inbox
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { [weak self] notification in
            let saved: ModelContext? = notification.object as? ModelContext
            if let saved, saved.container !== container { return }
            var changes: SavedChanges = LibraryStore.changes(in: notification.userInfo)
            // No context to tell which store it saved to: anything may have changed.
            if saved == nil { changes.isKnown = false }
            inbox.post(changes)
            guard let replica = self else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { replica.takeSaves() }
            } else {
                Task { @MainActor in replica.takeSaves() }
            }
        }
        needsFullRead = true
        noteUncertain()
        oldestChangeAt = CACurrentMediaTime()
        schedule()
    }

    /// The saves noted since the last call, in the order they were made.
    private func takeSaves() {
        guard container != nil, !inbox.isEmpty else { return }
        for changes in inbox.takeAll() { noteSave(changes) }
    }

    /// One save to this container, as `LibraryStore.changes(in:)` reads it:
    /// the rows the store lists, and the memories among the search's rows.
    /// (Tests call it to note a save by hand.)
    func noteSave(_ changes: SavedChanges) {
        guard container != nil else { return }
        guard changes.isKnown else {
            noteUnknownSave()
            return
        }
        let photoEntity: String = String(describing: MediaItem.self)
        let placeEntity: String = String(describing: Place.self)
        let overrideEntity: String = String(describing: PlaceOverride.self)
        let favoriteEntity: String = String(describing: Favorite.self)
        let memoryEntity: String = String(describing: Memory.self)
        let faceEntity: String = String(describing: FaceObservation.self)
        let linkEntity: String = String(describing: MediaTag.self)
        let tagEntity: String = String(describing: Tag.self)
        let tripEntity: String = String(describing: Trip.self)
        let listed: [PersistentIdentifier] = changes.inserted + changes.updated + changes.deleted
        // The store does not list these; the search's rows do.
        let followed: Set<String> = [memoryEntity, linkEntity, tagEntity, tripEntity]
        let searched: [PersistentIdentifier] = (changes.searchSourceSaved + changes.searchSourceDeleted).filter {
            (row: PersistentIdentifier) -> Bool in followed.contains(row.entityName)
        }
        let deleted: Set<PersistentIdentifier> = Set(changes.searchSourceDeleted + changes.deleted)
        var noted = false
        for row in listed + searched {
            switch row.entityName {
            case photoEntity:
                markDirty(row)
            case placeEntity:
                smallNoted.places &+= 1
                // A rename changes only the place table; a place gone leaves
                // its photos without it.
                if deleted.contains(row) {
                    markDirty(tables.photosByPlaceRow[row] ?? [])
                    if reading != nil { placesNotedDuringRead.insert(row) }
                }
            case overrideEntity, favoriteEntity, linkEntity, memoryEntity:
                if let photos = tables.photosByRelatedRow[row] {
                    markDirty(photos)
                    if row.entityName != memoryEntity { relatedToLocate.insert(row) }
                } else {
                    unplacedRows.insert(row)
                }
                if row.entityName == memoryEntity { dirtyMemoryRows.insert(row) }
                // A place's own override renames it: the place table.
                if row.entityName == overrideEntity { smallNoted.places &+= 1 }
                if reading != nil { relatedNotedDuringRead.insert(row) }
            case tagEntity:
                smallNoted.tags &+= 1
                // A rename changes only the tag table; a tag gone leaves its
                // photos without it.
                if deleted.contains(row) {
                    markDirty(tables.photosByRelatedRow[row] ?? [])
                    if reading != nil { relatedNotedDuringRead.insert(row) }
                }
            case tripEntity:
                smallNoted.trips &+= 1
            case faceEntity:
                dirtyFaceRows.insert(row)
            default:
                continue
            }
            noted = true
        }
        guard noted else { return }
        if oldestChangeAt == nil { oldestChangeAt = CACurrentMediaTime() }
        if waitingRows > Self.fullReadThreshold { needsFullRead = true }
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

    /// Rows waiting to be read: more than `fullReadThreshold` and a full
    /// read takes them all.
    private var waitingRows: Int {
        dirtyRows.count + dirtyFaceRows.count + dirtyMemoryRows.count + unplacedRows.count + relatedToLocate.count
    }

    private func noteUncertain() {
        everythingUncertain = true
        uncertainEpoch &+= 1
    }

    private func markDirty(_ row: PersistentIdentifier) {
        dirtyRows.insert(row)
        if let id = tables.recordByRow[row]?.id { dirtyIDs.insert(id) }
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
            // A row not placed yet could belong to any photo: until this read
            // is in, nothing is answered.
            if !unplacedRows.isEmpty { noteUncertain() }
            let epoch: Int = uncertainEpoch
            // Rows noted before now are part of this read; rows noted while it
            // runs are read once more after it. Their ids stay unanswered
            // until then; every other photo is still answered.
            readLocatesRows = !dirtyMemoryRows.isEmpty || !relatedToLocate.isEmpty
            readTouchesPhotos = true
            dirtyRows = []
            dirtyMemoryRows = []
            dirtyFaceRows = []
            unplacedRows = []
            relatedToLocate = []
            placesNotedDuringRead = []
            relatedNotedDuringRead = []
            let marks: SmallTableMarks = smallNoted
            // The tables as they are now, to tell which records the read
            // changes (no other read changes them while this one runs).
            let previous = HandOff<ReplicaTables>(isReady ? tables : nil)
            #if DEBUG
            PageProbe.event("replica: full read starts")
            #endif
            reading = Task { @MainActor [weak self] in
                let started: CFTimeInterval = CACurrentMediaTime()
                let read: ReplicaFullRead = await Task.detached(priority: .utility) { () -> ReplicaFullRead in
                    PhotoReplica.readAll(container: container, previous: previous.take())
                }.value
                #if DEBUG
                await self?.waitWhileHeld()
                #endif
                self?.applyFull(read, epoch: epoch, marks: marks, readSeconds: CACurrentMediaTime() - started)
            }
            return
        }
        guard !dirtyRows.isEmpty || !unplacedRows.isEmpty || !relatedToLocate.isEmpty || !dirtyMemoryRows.isEmpty || !dirtyFaceRows.isEmpty
            || smallNoted != smallRead else { return }
        let rows: [PersistentIdentifier] = Array(dirtyRows)
        let unplaced: Set<PersistentIdentifier> = unplacedRows
        let related: [PersistentIdentifier] = Array(unplacedRows.union(relatedToLocate))
        readLocatesRows = !dirtyMemoryRows.isEmpty || !relatedToLocate.isEmpty
        relatedToLocate = []
        let memories: [PersistentIdentifier] = Array(dirtyMemoryRows)
        let faces: [PersistentIdentifier] = Array(dirtyFaceRows)
        dirtyRows = []
        dirtyMemoryRows = []
        dirtyFaceRows = []
        placesNotedDuringRead = []
        relatedNotedDuringRead = []
        let idsBeingRead: Set<String> = dirtyIDs
        // Each small table with a save noted since it was read is read whole,
        // and compared with the one held off the main thread.
        let marks: SmallTableMarks = smallNoted
        let held = HeldSmallTables(
            places: marks.places != smallRead.places ? tables.placeTable : nil,
            trips: marks.trips != smallRead.trips ? tables.tripByID : nil,
            tags: marks.tags != smallRead.tags ? tables.tagByID : nil
        )
        readTouchesPhotos = !rows.isEmpty || !related.isEmpty || !memories.isEmpty
            || held.places != nil || held.trips != nil || held.tags != nil
        reading = Task { @MainActor [weak self] in
            // The same priority as the full read: during an import the store
            // reads the same rows on the main thread, and this must not crowd it.
            let read: ReplicaRowsRead = await Task.detached(priority: .utility) { () -> ReplicaRowsRead in
                PhotoReplica.read(
                    rows: rows, related: related, memories: memories, faces: faces, held: held, container: container
                )
            }.value
            #if DEBUG
            await self?.waitWhileHeld()
            #endif
            self?.apply(read, idsRead: idsBeingRead, unplacedRead: unplaced, marks: marks)
        }
    }

    /// Every photo, memory and face, a chunk at a time, each chunk in a
    /// context of its own so the models it read can go; what each place
    /// gives is read once for the whole read. Off the main thread.
    nonisolated private static func readAll(container: ModelContainer, previous: ReplicaTables?) -> ReplicaFullRead {
        let listing = ModelContext(container)
        var failed = false
        var rows: [PersistentIdentifier] = []
        var memoryRows: [PersistentIdentifier] = []
        var faceRows: [PersistentIdentifier] = []
        do {
            rows = try listing.fetchIdentifiers(FetchDescriptor<MediaItem>())
            memoryRows = try listing.fetchIdentifiers(FetchDescriptor<Memory>())
            faceRows = try listing.fetchIdentifiers(FetchDescriptor<FaceObservation>())
        } catch {
            failed = true
        }
        var tables = ReplicaTables()
        tables.recordByRow.reserveCapacity(rows.count)
        var strings = ReplicaStrings()
        for start in stride(from: 0, to: rows.count, by: 2_000) {
            let chunk: [PersistentIdentifier] = Array(rows[start..<min(start + 2_000, rows.count)])
            autoreleasepool {
                let context = ModelContext(container)
                let read: (records: [PersistentIdentifier: PhotoRecord], failed: Bool) = records(chunk, in: context, strings: &strings)
                if read.failed { failed = true }
                for (row, record) in read.records { tables.set(record, at: row) }
            }
        }
        for start in stride(from: 0, to: memoryRows.count, by: 2_000) {
            let chunk: [PersistentIdentifier] = Array(memoryRows[start..<min(start + 2_000, memoryRows.count)])
            autoreleasepool {
                let read: (records: [PersistentIdentifier: MemoryRecord], failed: Bool) = memoryRecords(chunk, in: ModelContext(container))
                if read.failed { failed = true }
                for (row, memory) in read.records { tables.setMemory(memory, at: row) }
            }
        }
        tables.faceByRow.reserveCapacity(faceRows.count)
        for start in stride(from: 0, to: faceRows.count, by: 2_000) {
            let chunk: [PersistentIdentifier] = Array(faceRows[start..<min(start + 2_000, faceRows.count)])
            autoreleasepool {
                let read: (records: [PersistentIdentifier: FaceRecord], failed: Bool) = faceRecords(chunk, in: ModelContext(container))
                if read.failed { failed = true }
                for (row, face) in read.records { tables.faceByRow[row] = face }
            }
        }
        let small: SmallTablesRead = autoreleasepool { () -> SmallTablesRead in
            smallTables(places: true, trips: true, tags: true, in: ModelContext(container))
        }
        if small.failed { failed = true }
        tables.placeTable = small.places ?? PlaceTable()
        tables.tripByID = small.trips ?? [:]
        tables.tagByID = small.tags ?? [:]
        let changes: ReplicaChanges? = previous.map { (old: ReplicaTables) -> ReplicaChanges in Self.difference(from: old, to: tables) }
        return ReplicaFullRead(tables: tables, rows: rows.count + memoryRows.count + faceRows.count, changes: changes, failed: failed)
    }

    /// Which photos (their records or memories) and faces differ between
    /// two sets of tables.
    nonisolated private static func difference(from old: ReplicaTables, to new: ReplicaTables) -> ReplicaChanges {
        var changes = ReplicaChanges()
        for (row, record) in new.recordByRow where old.recordByRow[row] != record {
            changes.photoIDs.insert(record.id)
            if let previous = old.recordByRow[row], previous.id != record.id { changes.photoIDs.insert(previous.id) }
        }
        for (row, record) in old.recordByRow where new.recordByRow[row] == nil { changes.photoIDs.insert(record.id) }
        for (row, memory) in new.memoryByRow where old.memoryByRow[row] != memory {
            if let photoID = memory.photoID { changes.photoIDs.insert(photoID) }
            if let photoID = old.memoryByRow[row]?.photoID { changes.photoIDs.insert(photoID) }
        }
        for (row, memory) in old.memoryByRow where new.memoryByRow[row] == nil {
            if let photoID = memory.photoID { changes.photoIDs.insert(photoID) }
        }
        for (row, face) in new.faceByRow where old.faceByRow[row] != face {
            changes.faceIDs.insert(face.id)
            if let previous = old.faceByRow[row], previous.id != face.id { changes.faceIDs.insert(previous.id) }
        }
        for (row, face) in old.faceByRow where new.faceByRow[row] == nil { changes.faceIDs.insert(face.id) }
        changes.placesChanged = old.placeTable != new.placeTable
        changes.tripsChanged = old.tripByID != new.tripByID
        changes.tagsChanged = old.tagByID != new.tagByID
        return changes
    }

    /// The given photos, memories and faces, the photos the given
    /// overrides, favorites and tag links belong to now (read too), and the
    /// small tables asked for. A row that is gone is reported as gone. Off
    /// the main thread.
    nonisolated private static func read(
        rows: [PersistentIdentifier],
        related: [PersistentIdentifier],
        memories: [PersistentIdentifier],
        faces: [PersistentIdentifier],
        held: HeldSmallTables,
        container: ModelContainer
    ) -> ReplicaRowsRead {
        let context = ModelContext(container)
        var wanted: Set<PersistentIdentifier> = Set(rows)
        var failed = false
        var named: [String] = []
        let overrideRows: [PersistentIdentifier] = related.filter { (row: PersistentIdentifier) -> Bool in
            row.entityName == String(describing: PlaceOverride.self)
        }
        if !overrideRows.isEmpty {
            let descriptor = FetchDescriptor<PlaceOverride>(
                predicate: #Predicate<PlaceOverride> { overrideRows.contains($0.persistentModelID) }
            )
            do {
                // A place's own override (no photo) renames the place: the
                // place table, read with this save, has it.
                for row in try context.fetch(descriptor) {
                    if let mediaID = row.mediaItem?.id ?? row.mediaID { named.append(mediaID) }
                }
            } catch {
                failed = true
            }
        }
        let favoriteRows: [PersistentIdentifier] = related.filter { (row: PersistentIdentifier) -> Bool in
            row.entityName == String(describing: Favorite.self)
        }
        if !favoriteRows.isEmpty {
            let descriptor = FetchDescriptor<Favorite>(
                predicate: #Predicate<Favorite> { favoriteRows.contains($0.persistentModelID) }
            )
            do {
                for row in try context.fetch(descriptor) {
                    if let mediaID = row.mediaItem?.id ?? row.mediaID { named.append(mediaID) }
                }
            } catch {
                failed = true
            }
        }
        let linkRows: [PersistentIdentifier] = related.filter { (row: PersistentIdentifier) -> Bool in
            row.entityName == String(describing: MediaTag.self)
        }
        if !linkRows.isEmpty {
            let descriptor = FetchDescriptor<MediaTag>(
                predicate: #Predicate<MediaTag> { linkRows.contains($0.persistentModelID) }
            )
            do {
                for row in try context.fetch(descriptor) {
                    if let mediaID = row.mediaItem?.id ?? row.mediaID { named.append(mediaID) }
                }
            } catch {
                failed = true
            }
        }
        // Every memory noted is read for its own table, and the photo it is
        // under now is read with it (its old photo, if it moved, was noted
        // through the rows that photo was read with).
        let memoryRead: (records: [PersistentIdentifier: MemoryRecord], failed: Bool) = memoryRecords(memories, in: context)
        if memoryRead.failed { failed = true }
        for memory in memoryRead.records.values {
            if let photoID = memory.photoID { named.append(photoID) }
        }
        let mediaIDs: [String] = named
        if !mediaIDs.isEmpty {
            let photos = FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { mediaIDs.contains($0.id) })
            do { wanted.formUnion(try context.fetchIdentifiers(photos)) } catch { failed = true }
        }
        var strings = ReplicaStrings()
        let read: (records: [PersistentIdentifier: PhotoRecord], failed: Bool) = records(Array(wanted), in: context, strings: &strings)
        let gone: [PersistentIdentifier] = wanted.filter { (row: PersistentIdentifier) -> Bool in read.records[row] == nil }
        let memoriesGone: [PersistentIdentifier] = memories.filter { (row: PersistentIdentifier) -> Bool in memoryRead.records[row] == nil }
        let faceRead: (records: [PersistentIdentifier: FaceRecord], failed: Bool) = faceRecords(faces, in: context)
        let facesGone: [PersistentIdentifier] = faces.filter { (row: PersistentIdentifier) -> Bool in faceRead.records[row] == nil }
        var small: SmallTablesRead = smallTables(
            places: held.places != nil, trips: held.trips != nil, tags: held.tags != nil, in: context
        )
        small.leaveOutSame(as: held)
        return ReplicaRowsRead(
            found: read.records,
            gone: gone,
            memoriesFound: memoryRead.records,
            memoriesGone: memoriesGone,
            facesFound: faceRead.records,
            facesGone: facesGone,
            failed: failed || read.failed || faceRead.failed || small.failed,
            small: small
        )
    }

    /// The small tables asked for, each whole. Off the main thread.
    nonisolated private static func smallTables(places: Bool, trips: Bool, tags: Bool, in context: ModelContext) -> SmallTablesRead {
        var read = SmallTablesRead()
        if places {
            do {
                // This person's renames of places (`Place.correctedName`),
                // in one fetch rather than one per place.
                let localID: String = MomentsAccount.localID
                let renames = FetchDescriptor<PlaceOverride>(
                    predicate: #Predicate<PlaceOverride> { $0.mediaID == nil && $0.accountID == localID }
                )
                var corrected: [PersistentIdentifier: String] = [:]
                var seen: Set<PersistentIdentifier> = []
                for row in try context.fetch(renames) {
                    guard let place = row.place, seen.insert(place.persistentModelID).inserted else { continue }
                    if let name = place.correctedName { corrected[place.persistentModelID] = name }
                }
                var descriptor = FetchDescriptor<Place>()
                descriptor.relationshipKeyPathsForPrefetching = [\.parent]
                read.places = PlaceRecord.placeTable(try context.fetch(descriptor), correctedNames: corrected)
            } catch {
                read.failed = true
            }
        }
        if trips {
            do {
                var table: [String: TripRecord] = [:]
                for trip in try context.fetch(FetchDescriptor<Trip>()) { table[trip.id] = TripRecord(trip) }
                read.trips = table
            } catch {
                read.failed = true
            }
        }
        if tags {
            do {
                var table: [String: TagRecord] = [:]
                for tag in try context.fetch(FetchDescriptor<Tag>()) { table[tag.id] = TagRecord(tag) }
                read.tags = table
            } catch {
                read.failed = true
            }
        }
        return read
    }

    nonisolated private static func records(
        _ rows: [PersistentIdentifier],
        in context: ModelContext,
        strings: inout ReplicaStrings
    ) -> (records: [PersistentIdentifier: PhotoRecord], failed: Bool) {
        var result: [PersistentIdentifier: PhotoRecord] = [:]
        var failed = false
        for start in stride(from: 0, to: rows.count, by: 500) {
            let chunk: [PersistentIdentifier] = Array(rows[start..<min(start + 500, rows.count)])
            var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { chunk.contains($0.persistentModelID) })
            descriptor.relationshipKeyPathsForPrefetching = [\.place, \.placeOverrides, \.favorites, \.memories, \.mediaTags, \.trip]
            do {
                let models: [MediaItem] = try context.fetch(descriptor)
                for model in models { result[model.persistentModelID] = PhotoRecord(model, strings: &strings) }
            } catch {
                failed = true
            }
        }
        return (records: result, failed: failed)
    }

    nonisolated private static func memoryRecords(
        _ rows: [PersistentIdentifier],
        in context: ModelContext
    ) -> (records: [PersistentIdentifier: MemoryRecord], failed: Bool) {
        var result: [PersistentIdentifier: MemoryRecord] = [:]
        var failed = false
        for start in stride(from: 0, to: rows.count, by: 500) {
            let chunk: [PersistentIdentifier] = Array(rows[start..<min(start + 500, rows.count)])
            var descriptor = FetchDescriptor<Memory>(predicate: #Predicate<Memory> { chunk.contains($0.persistentModelID) })
            descriptor.relationshipKeyPathsForPrefetching = [\.mediaItem]
            do {
                for model in try context.fetch(descriptor) { result[model.persistentModelID] = MemoryRecord(model) }
            } catch {
                failed = true
            }
        }
        return (records: result, failed: failed)
    }

    nonisolated private static func faceRecords(
        _ rows: [PersistentIdentifier],
        in context: ModelContext
    ) -> (records: [PersistentIdentifier: FaceRecord], failed: Bool) {
        var result: [PersistentIdentifier: FaceRecord] = [:]
        var failed = false
        for start in stride(from: 0, to: rows.count, by: 500) {
            let chunk: [PersistentIdentifier] = Array(rows[start..<min(start + 500, rows.count)])
            var descriptor = FetchDescriptor<FaceObservation>(
                predicate: #Predicate<FaceObservation> { chunk.contains($0.persistentModelID) }
            )
            // Never the crop or the features: most of a face row's bytes.
            descriptor.propertiesToFetch = [
                \.id, \.mediaID, \.rectX, \.rectY, \.rectWidth, \.rectHeight, \.quality, \.personID, \.clusterID,
                \.confirmed, \.rejectedPersonIDs, \.assignmentSource, \.createdAt, \.updatedAt
            ]
            do {
                for model in try context.fetch(descriptor) { result[model.persistentModelID] = FaceRecord(model) }
            } catch {
                failed = true
            }
        }
        return (records: result, failed: failed)
    }

    // MARK: Swapping in

    private func applyFull(_ read: ReplicaFullRead, epoch: Int, marks: SmallTableMarks, readSeconds: Double) {
        reading = nil
        readLocatesRows = false
        readTouchesPhotos = false
        #if DEBUG
        let probeStarted: CFTimeInterval = CACurrentMediaTime()
        #endif
        // The old tables are let go off the main thread: freeing 50,000
        // records took up to 95 ms of it. Nothing on the main thread holds
        // them after the swap, so the task's release is the last one.
        let old = HandOff(tables)
        tables = read.tables
        Task.detached(priority: .background) { () -> Void in old.release() }
        // Rows noted while everything was read may have been read before
        // their save landed: they stay dirty and are read once more.
        dirtyIDs = Set(dirtyRows.compactMap { (row: PersistentIdentifier) -> String? in tables.recordByRow[row]?.id })
        markNotedDuringRead()
        generation &+= 1
        if let changes = read.changes {
            // What the read changed is known: pages update only that.
            logChange(changes)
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
        } else {
            // Saves noted while it ran wait for the next read.
            smallRead = marks
            if uncertainEpoch == epoch { everythingUncertain = false }
        }
        #if DEBUG
        fullReads += 1
        rowsRead += read.rows
        PageProbe.tally("replica: full read (off main)", seconds: readSeconds)
        PageProbe.event(String(format: "replica: full read in (%.0f ms)", readSeconds * 1000))
        PageProbe.job("replica: swap in everything", since: probeStarted)
        #endif
        noteApplied()
        if !read.failed { schedule() }
    }

    /// Notes what one generation changed, keeping the last 64 generations
    /// and at most `changeLogLimit` ids.
    private func logChange(_ changes: ReplicaChanges) {
        changeLog.append((generation: generation, changes: changes))
        changeLogCount += changes.photoIDs.count + changes.faceIDs.count
        while !changeLog.isEmpty && (changeLog.count > 64 || changeLogCount > Self.changeLogLimit) {
            let dropped: (generation: Int, changes: ReplicaChanges) = changeLog.removeFirst()
            changeLogCount -= dropped.changes.photoIDs.count + dropped.changes.faceIDs.count
            // Every generation has its entry: from this one on is still known.
            logStart = dropped.generation
        }
    }

    private func apply(_ read: ReplicaRowsRead, idsRead: Set<String>, unplacedRead: Set<PersistentIdentifier>, marks: SmallTableMarks) {
        reading = nil
        readLocatesRows = false
        readTouchesPhotos = false
        #if DEBUG
        let probeStarted: CFTimeInterval = CACurrentMediaTime()
        #endif
        var changes = ReplicaChanges()
        // A memory linked to no photo changes a table and names no photo:
        // the generation still moves.
        var tablesChanged = false
        for (row, record) in read.found {
            let old: PhotoRecord? = tables.recordByRow[row]
            guard old != record else { continue }
            tables.set(record, at: row)
            tablesChanged = true
            changes.photoIDs.insert(record.id)
            if let old, old.id != record.id { changes.photoIDs.insert(old.id) }
        }
        for row in read.gone {
            if let old = tables.remove(row) {
                tablesChanged = true
                changes.photoIDs.insert(old.id)
            }
        }
        for (row, memory) in read.memoriesFound {
            guard tables.memoryByRow[row] != memory else { continue }
            let old: MemoryRecord? = tables.setMemory(memory, at: row)
            tablesChanged = true
            if let photoID = memory.photoID { changes.photoIDs.insert(photoID) }
            if let photoID = old?.photoID { changes.photoIDs.insert(photoID) }
        }
        for row in read.memoriesGone {
            guard let old = tables.removeMemory(row) else { continue }
            tablesChanged = true
            if let photoID = old.photoID { changes.photoIDs.insert(photoID) }
        }
        for (row, face) in read.facesFound {
            let old: FaceRecord? = tables.faceByRow[row]
            guard old != face else { continue }
            tables.faceByRow[row] = face
            tablesChanged = true
            changes.faceIDs.insert(face.id)
            if let old, old.id != face.id { changes.faceIDs.insert(old.id) }
        }
        for row in read.facesGone {
            if let old = tables.faceByRow.removeValue(forKey: row) {
                tablesChanged = true
                changes.faceIDs.insert(old.id)
            }
        }
        // A small table read is current as of the saves noted when the read
        // started.
        if read.small.placesSame { smallRead.places = marks.places }
        if let places = read.small.places {
            smallRead.places = marks.places
            tables.placeTable = places
            changes.placesChanged = true
            tablesChanged = true
        }
        if read.small.tripsSame { smallRead.trips = marks.trips }
        if let trips = read.small.trips {
            smallRead.trips = marks.trips
            tables.tripByID = trips
            changes.tripsChanged = true
            tablesChanged = true
        }
        if read.small.tagsSame { smallRead.tags = marks.tags }
        if let tags = read.small.tags {
            smallRead.tags = marks.tags
            tables.tagByID = tags
            changes.tagsChanged = true
            tablesChanged = true
        }
        if read.failed {
            // What a failed fetch would have found is unknown: everything again.
            needsFullRead = true
            noteUncertain()
        }
        // A row saved again while it was being placed stays unplaced.
        unplacedRows.subtract(unplacedRead.subtracting(relatedNotedDuringRead))
        markNotedDuringRead()
        if waitingRows > Self.fullReadThreshold { needsFullRead = true }
        // Only what was read is current now; anything noted meanwhile waits.
        dirtyIDs.subtract(idsRead)
        for row in dirtyRows { if let id = tables.recordByRow[row]?.id { dirtyIDs.insert(id) } }
        if tablesChanged {
            generation &+= 1
            logChange(changes)
        }
        #if DEBUG
        rowsRead += read.found.count + read.memoriesFound.count + read.facesFound.count
        lastSwapInSeconds = CACurrentMediaTime() - probeStarted
        PageProbe.job("replica: swap in changed photos", since: probeStarted)
        #endif
        noteApplied()
        schedule()
    }

    /// Places deleted and related rows saved while the read that just ended ran:
    /// the photos they reach in the tables as they are now are read again.
    private func markNotedDuringRead() {
        for place in placesNotedDuringRead { markDirty(tables.photosByPlaceRow[place] ?? []) }
        for related in relatedNotedDuringRead { markDirty(tables.photosByRelatedRow[related] ?? []) }
        placesNotedDuringRead = []
        relatedNotedDuringRead = []
        if waitingRows > Self.fullReadThreshold { needsFullRead = true }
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
