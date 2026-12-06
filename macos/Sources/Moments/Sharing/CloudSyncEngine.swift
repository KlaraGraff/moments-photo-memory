import CloudKit
import Foundation
import MomentsCore
import SwiftData

/// Runs `CKSyncEngine` for one database: the owner's private database (where
/// the shared zone lives) or the partner's shared database.
///
/// All work happens on this actor with its own `ModelContext`, so fetched
/// records are written off the main thread and the coordinator is never
/// touched from two places at once. Nothing here runs unless sharing is set
/// up (a container is configured and the person is signed in to iCloud).
actor CloudSyncEngine: CKSyncEngineDelegate {
    struct Status: Equatable, Sendable {
        var pendingCount = 0
        var lastSync: Date?
        var lastError: String?
        /// The codes of `lastError`, for diagnostics.
        var lastErrorCode: String?
        var isSyncing = false
        /// iCloud refuses saves for lack of space; the changes wait on
        /// this Mac meanwhile.
        var storageFull = false
        /// The library was restored from a backup, and this Mac is going
        /// over the whole shared zone again with what the backup brought
        /// back (`SyncStateStore.forgetProgressAfterRestore`). Until it is
        /// done, nothing the zone has not shown this Mac is sent and nothing
        /// is taken out of the zone.
        var catchingUp = false
    }

    let database: CKDatabase
    let scope: SyncDatabaseScope
    let zoneID: CKRecordZone.ID
    private let context: ModelContext
    private let state: SyncStateStore
    private let store: SwiftDataSyncStore
    private let coordinator: SyncCoordinator
    private let previews: SharedPreviewFiles
    private var engine: CKSyncEngine?
    /// What each record name was sent as, to match results to the queue.
    private var inFlight: [String: SyncPendingChange] = [:]
    private var onStatus: (@Sendable (Status) -> Void)?
    private var onShareEnded: (@Sendable () -> Void)?
    private var onArrivals: (@Sendable ([SyncArrival]) -> Void)?
    /// False while this database is downloaded for the first time, so
    /// joining a share does not announce everything already in it.
    private var announcesArrivals = false
    /// Called once a fetch has brought the whole zone and something may be
    /// left to tidy: after the first fetch since start, and after a fetch
    /// that brought deletions (the partner's Mac then takes her own things
    /// out of the zone).
    private var onFetchSettled: (@Sendable () -> Void)?
    /// Called after every fetch that brought the whole zone, with whether it
    /// brought this zone's share record (on the owner's Mac: the partner
    /// joined or left).
    private var onFetchCompleted: (@Sendable (_ broughtShare: Bool) -> Void)?
    /// On the partner's Mac after a restore from a backup, until the share
    /// is confirmed (``SyncStateStore/isConfirmingShareAfterRestore``): once
    /// caught up, then after every fetch that brought the whole zone.
    private var onConfirmShare: (@Sendable () -> Void)?
    private var fetchBroughtShare = false
    private var fetchedSinceStart = false
    private var fetchBroughtDeletions = false
    /// The zone could not be fetched in full during the current fetch.
    private var zoneFetchFailed = false
    /// Counts fetched batches, so a reconcile that waited can tell its
    /// snapshot is out of date.
    private var fetchedBatches = 0
    /// Counts reconciles: one that waited for previews while a newer one
    /// started (a trip unshared meanwhile) leaves the queue to the newer.
    private var reconciles = 0
    /// The library holds changes from sync that could not be saved yet.
    /// Until a save succeeds, nothing of the sync state that must not be
    /// ahead of the library is saved (server versions, the queue, what came
    /// back of what the zone took out, how far the engine got), so after a
    /// crash the engine fetches those changes again instead of reading
    /// them as deleted here.
    private var libraryOwesASave = false
    /// Holds sending back while iCloud storage is full, and the wake-up
    /// that tries again.
    private var storageHold = SyncStorageHold()
    private var storageRetry: Task<Void, Never>?
    /// The error text shown for the full storage, so clearing it leaves
    /// any other error in place.
    private var storageErrorText: String?
    /// Asks the app for a sync pass when a full iCloud's wait is over, so
    /// the try runs in line with the app's other passes.
    private var onStorageRetry: (@Sendable () -> Void)?
    /// The engine's own context, so the app can tell its saves (fetched
    /// changes) from the person's edits.
    nonisolated let contextID: ObjectIdentifier
    private(set) var status = Status()

    init(
        container: ModelContainer,
        database: CKDatabase,
        scope: SyncDatabaseScope,
        zoneID: CKRecordZone.ID,
        accounts: SyncAccountMap,
        stateFolder: URL,
        previews: SharedPreviewFiles
    ) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let state = try SyncStateStore(folder: stateFolder)
        let store = SwiftDataSyncStore(
            context: context,
            accounts: accounts,
            orphans: SyncOrphanLinks(file: stateFolder.appending(path: "orphans.json")),
            previews: previews
        )
        self.database = database
        self.scope = scope
        self.zoneID = zoneID
        self.context = context
        self.contextID = ObjectIdentifier(context)
        self.state = state
        self.store = store
        self.coordinator = SyncCoordinator(accounts: accounts, state: state, database: scope, local: store)
        self.previews = previews
    }

    func setStatusHandler(_ handler: @escaping @Sendable (Status) -> Void) {
        onStatus = handler
    }

    /// Called when the shared zone is gone: the owner stopped sharing, or
    /// it was stopped on another of the owner's Macs.
    func setShareEndedHandler(_ handler: @escaping @Sendable () -> Void) {
        onShareEnded = handler
    }

    /// Called after each fetch with what the other person newly wrote for
    /// this person (issue #28): new memories, comments and replies.
    func setArrivalsHandler(_ handler: @escaping @Sendable ([SyncArrival]) -> Void) {
        onArrivals = handler
    }

    func setFetchSettledHandler(_ handler: @escaping @Sendable () -> Void) {
        onFetchSettled = handler
    }

    func setFetchCompletedHandler(_ handler: @escaping @Sendable (_ broughtShare: Bool) -> Void) {
        onFetchCompleted = handler
    }

    func setConfirmShareHandler(_ handler: @escaping @Sendable () -> Void) {
        onConfirmShare = handler
    }

    /// The partner's Mac found the share still there after a restore.
    func shareConfirmedAfterRestore() {
        do {
            try state.finishConfirmingShareAfterRestore()
        } catch {
            MomentsLog.error(.sharing, "share-confirm-not-saved", error: error)
        }
    }

    /// Whether a fetched change is this zone's share record. Its
    /// participants change when the partner joins or leaves.
    static func isShare(recordType: CKRecord.RecordType, zoneID: CKRecordZone.ID, of ours: CKRecordZone.ID) -> Bool {
        recordType == CKRecord.SystemType.share && zoneID == ours
    }

    func setStorageRetryHandler(_ handler: @escaping @Sendable () -> Void) {
        onStorageRetry = handler
    }

    /// Creates the engine from its saved state. The owner also makes sure the
    /// shared zone exists.
    func start() {
        guard engine == nil else { return }
        let saved = state.engineState(for: scope)
            .flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        // After a restore the engine starts without its state, so it
        // fetches the whole zone; until that is done the page says so. Words
        // that arrive meanwhile are not news, even when the app quit
        // partway and the engine goes on from a saved state.
        status.catchingUp = state.isCatchingUpAfterRestore
        announcesArrivals = saved != nil && !status.catchingUp
        let configuration = CKSyncEngine.Configuration(database: database, stateSerialization: saved, delegate: self)
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        // Until the first fetch is done, the zone here may be partial.
        coordinator.zoneIsComplete = false
        fetchedSinceStart = false
        if scope == .privateDatabase {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        }
        mirrorPendingIntoEngine()
    }

    /// Re-reads the shared set and the local library, makes previews for
    /// shared photos that have none yet, queues the differences and asks the
    /// engine to send. Called a moment after local saves settle.
    ///
    /// `localChanges` names the rows the saves since the last call changed,
    /// so only those are read again; the rest of the library comes from the
    /// copy the store keeps (`SyncLibrarySnapshot`).
    func reconcile(sharingScope: SharingScope?, localChanges: SyncLocalChanges = SyncLocalChanges()) async {
        // Noted before anything waits, so a reconcile that a newer one
        // overtakes still passes its changes on.
        store.noteLocalChanges(localChanges)
        reconciles += 1
        let this = reconciles
        do {
            var records = try allRecords()
            var keys = sharedKeys(sharingScope: sharingScope, records: records)
            let batches = fetchedBatches
            let made = await producePreviews(for: keys)
            guard this == reconciles else { return }
            // Take the snapshot again after new previews, or when a fetch
            // landed while the previews were made.
            var retake = made > 0 || batches != fetchedBatches
            if retake { records = try allRecords() }
            // A move of the other person's photo this Mac may not make is
            // undone on the snapshot the scope uses, so the scope never sees
            // it. Checked after the previews, as reconcile always did: a
            // trip merged away meanwhile is gone by then, and its photos
            // follow it.
            if coordinator.putBackMoves(in: records) {
                try saveLibrary()
                records = try allRecords()
                retake = true
            }
            if retake { keys = sharedKeys(sharingScope: sharingScope, records: records) }
            // After a restore, once the whole zone is here: the other
            // person's photos that left the share since the backup leave
            // this Mac too, and the catch-up ends.
            if state.isCatchingUpAfterRestore {
                if try coordinator.finishCatchingUpAfterRestore(localRecords: records, sharedKeys: keys, saveLibrary: { try self.saveLibrary() }) {
                    records = try allRecords()
                    keys = sharedKeys(sharingScope: sharingScope, records: records)
                }
                if !state.isCatchingUpAfterRestore {
                    status.catchingUp = false
                    publish()
                    if state.isConfirmingShareAfterRestore { onConfirmShare?() }
                }
            }
            coordinator.updateSharedKeys(keys)
            coordinator.reconcile(localRecords: records)
            // Reconcile puts back what this Mac may not change: the other
            // person's photo moved or deleted here, the owner's trip deleted
            // on the partner's Mac.
            try saveLibrary()
            try coordinator.flush()
        } catch {
            report(error: error)
        }
        mirrorPendingIntoEngine()
    }

    /// The library plus every preview in the zone whose file is here: a
    /// preview can arrive before its photo, and must not look deleted.
    private func allRecords() throws -> [SyncRecord] {
        var records = try store.allRecords()
        let listed = Set(records.lazy.filter { $0.type == .previewAsset }.map(\.key))
        for key in state.allBaseKeys() where key.type == .previewAsset && !listed.contains(key) {
            if let preview = store.previewRecord(id: key.id) { records.append(preview) }
        }
        return records
    }

    private func sharedKeys(sharingScope: SharingScope?, records: [SyncRecord]) -> Set<SyncRecordKey> {
        if let sharingScope {
            return SharingScopeResolver.includedKeys(scope: sharingScope, records: records)
        }
        // The partner shares back what arrived in the zone, plus what hangs
        // off it.
        let trips = Set(records.filter { $0.type == .trip && coordinator.isInZone($0.key) }.map(\.id))
        return SharingScopeResolver.includedKeys(scope: .selectedTrips(trips), records: records)
    }

    /// Previews for shared photos whose original is on this Mac (a photo
    /// that arrived from the other person already has its preview).
    private func producePreviews(for keys: Set<SyncRecordKey>) async -> Int {
        // Only photos without a preview file are read from the library: once
        // the shared photos have previews, a reconcile reads none.
        let missing = Set(keys.lazy.filter { $0.type == .mediaItem }.map(\.id))
            .filter { !FileManager.default.fileExists(atPath: previews.url(mediaID: $0).path) }
        guard !missing.isEmpty else { return 0 }
        let shared = SyncModelCoding.sharedSourceRaw
        let sources: [SharedPreviewProducer.Source] = ChunkedFetch.items(withIDs: missing, context: context)
            .filter { $0.sourceRaw != shared }
            .map { SharedPreviewProducer.Source(mediaID: $0.id, photosLocalIdentifier: $0.photosLocalIdentifier, bookmark: $0.originalBookmarkData) }
        guard !sources.isEmpty else { return 0 }
        let made = await SharedPreviewProducer.produce(sources, into: previews)
        store.refreshPreviews(mediaIDs: Set(sources.map(\.mediaID)))
        return made
    }

    /// Sends without waiting out a full iCloud's hold: the person asked to
    /// sync now. The next ``syncNow()`` tries.
    func tryNow() {
        guard storageHold.isFull else { return }
        storageHold.tryNow()
        mirrorPendingIntoEngine()
    }

    func syncNow() async {
        guard let engine else { return }
        status.isSyncing = true
        publish()
        do {
            try await Self.runPass(on: engine)
            status.lastSync = .now
            status.lastError = nil
            status.lastErrorCode = nil
        } catch {
            report(error: error)
            if (error as? CKError)?.code == .quotaExceeded { storageIsFull() }
        }
        status.isSyncing = false
        publish()
    }

    /// One sync pass: fetch, then send. Every awaited call into the engine
    /// goes through `outsideDelegateCallbacks` (tests/test_sync_engine_calls.py
    /// checks that).
    static func runPass(on engine: CKSyncEngine) async throws {
        try await outsideDelegateCallbacks {
            try await engine.fetchChanges()
            try await engine.sendChanges()
        }
    }

    /// Runs calls into `CKSyncEngine` in a detached task. Since macOS 27 the
    /// engine traps ("cannot guarantee serial delegate callbacks if you
    /// recurse … Try a detached Task instead") when a task that descends
    /// from one of its delegate callbacks awaits it: both sharing-lab apps
    /// crashed that way in `syncNow`. The app's passes start in plain
    /// `Task`s made by handlers those callbacks call (a fetch that settled,
    /// a full iCloud's retry). Apple doesn't say how the engine tells that
    /// lineage; a plain `Task` copies the callback's task-locals and a
    /// detached one copies none, so detaching drops whatever it looks at.
    ///
    /// This also hides the trap from real recursion, which would now hang
    /// instead: never await `syncNow()` or the engine inside
    /// `handleEvent` or `nextRecordZoneChangeBatch` (the engine waits for
    /// the callback to return before it delivers the events that call
    /// waits for). Start a pass from a handler, as today.
    ///
    /// Cancelling the caller cancels the detached task too, as it cancelled
    /// the calls before, and the caller always waits for it to end.
    static func outsideDelegateCallbacks<T: Sendable>(
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let task = Task.detached(priority: Task.currentPriority) { try await work() }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Stops syncing and forgets this database's sync state. Local photos
    /// and memories stay.
    func stopAndForget() throws {
        engine = nil
        inFlight.removeAll()
        clearStorageHold()
        status.catchingUp = false
        try state.reset()
    }

    // MARK: CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // An engine that `stopAndForget()` dropped can still deliver events
        // while a pass it began finishes; they must not touch the reset state.
        guard syncEngine === engine else { return }
        switch event {
        case .stateUpdate(let update):
            // Never ahead of the library: a save it still owes is tried
            // first, and while it fails the old state stays on disk.
            if libraryOwesASave { saveLocal() }
            guard !libraryOwesASave else { return }
            do {
                try coordinator.flush()
                let data = try JSONEncoder().encode(update.stateSerialization)
                try state.saveEngineState(data, for: scope)
            } catch {
                report(error: error)
            }

        case .accountChange(let change):
            switch change.changeType {
            case .signIn:
                break
            case .signOut, .switchAccounts:
                // Never mix two iCloud accounts' data: stop and forget sync
                // state; the local library is left alone.
                try? stopAndForget()
            @unknown default:
                break
            }

        case .fetchedRecordZoneChanges(let changes):
            var arrivals: [SyncArrival] = []
            for modification in changes.modifications {
                let ckRecord = modification.record
                if Self.isShare(recordType: ckRecord.recordType, zoneID: ckRecord.recordID.zoneID, of: zoneID) {
                    fetchBroughtShare = true
                }
                guard ckRecord.recordID.zoneID == zoneID,
                      let record = CloudKitRecordCoding.syncRecord(from: ckRecord, storeAsset: { url in
                          storePreview(at: url, of: ckRecord)
                      }) else { continue }
                if announcesArrivals, let arrival = coordinator.arrival(of: record) { arrivals.append(arrival) }
                coordinator.fetched(
                    record,
                    recordName: ckRecord.recordID.recordName,
                    systemFields: CloudKitRecordCoding.encodeSystemFields(ckRecord)
                )
            }
            for deletion in changes.deletions where deletion.recordID.zoneID == zoneID {
                if Self.isShare(recordType: deletion.recordType, zoneID: deletion.recordID.zoneID, of: zoneID) {
                    fetchBroughtShare = true
                }
                guard let type = SyncRecordType(rawValue: deletion.recordType) else { continue }
                coordinator.fetchedDeletion(type: type, recordName: deletion.recordID.recordName)
                fetchBroughtDeletions = true
            }
            fetchedBatches += 1
            saveLocal()
            mirrorPendingIntoEngine()
            if !arrivals.isEmpty { onArrivals?(arrivals) }

        case .sentRecordZoneChanges(let sent):
            // A save went through and none was refused for space: there is
            // room in iCloud again. (Small records may fit while a preview
            // does not; that keeps the hold and its growing wait.)
            if !sent.savedRecords.isEmpty, !sent.failedRecordSaves.contains(where: { $0.error.code == .quotaExceeded }) {
                clearStorageHold()
            }
            for ckRecord in sent.savedRecords {
                let name = ckRecord.recordID.recordName
                guard let change = inFlight.removeValue(forKey: name),
                      let record = CloudKitRecordCoding.syncRecord(from: ckRecord, storeAsset: { _ in nil }) else { continue }
                var server = record
                if server.type == .previewAsset, let local = store.record(for: change.key) {
                    // The saved record's asset points at a temporary upload
                    // copy; describe the file this Mac keeps instead.
                    server.fields["preview"] = local.fields["preview"]
                }
                coordinator.didSave(change, serverRecord: server, recordName: name, systemFields: CloudKitRecordCoding.encodeSystemFields(ckRecord))
            }
            for failure in sent.failedRecordSaves {
                let name = failure.record.recordID.recordName
                guard let change = inFlight.removeValue(forKey: name) else { continue }
                switch failure.error.code {
                case .serverRecordChanged:
                    if let serverRecord = failure.error.serverRecord,
                       let record = CloudKitRecordCoding.syncRecord(from: serverRecord, storeAsset: { url in
                           storePreview(at: url, of: serverRecord)
                       }) {
                        coordinator.saveConflicted(change, serverRecord: record, recordName: name, systemFields: CloudKitRecordCoding.encodeSystemFields(serverRecord))
                    } else {
                        coordinator.sendRefused(change)
                    }
                case .unknownItem:
                    coordinator.saveFailedBecauseRecordIsGone(change)
                case .zoneNotFound:
                    if scope == .privateDatabase {
                        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                    } else {
                        shareEnded()
                    }
                default:
                    handleFailure(failure.error, change: change)
                }
            }
            for recordID in sent.deletedRecordIDs {
                if let change = inFlight.removeValue(forKey: recordID.recordName) {
                    coordinator.didDelete(change)
                }
            }
            for (recordID, error) in sent.failedRecordDeletes {
                guard let change = inFlight.removeValue(forKey: recordID.recordName) else { continue }
                if error.code == .unknownItem {
                    // Already gone: that is what was wanted.
                    coordinator.didDelete(change)
                } else {
                    handleFailure(error, change: change)
                }
            }
            saveLocal()
            mirrorPendingIntoEngine()

        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == zoneID }) {
                // The owner stopped sharing (or, on the owner's Mac, it was
                // stopped on his other Mac).
                shareEnded()
            }

        case .willFetchChanges:
            coordinator.zoneIsComplete = false
            zoneFetchFailed = false

        case .didFetchRecordZoneChanges(let event):
            if event.zoneID == zoneID, event.error != nil { zoneFetchFailed = true }

        case .didFetchChanges:
            // A fetch that failed partway leaves the zone partial here.
            coordinator.zoneIsComplete = !zoneFetchFailed
            if !zoneFetchFailed, !fetchedSinceStart || fetchBroughtDeletions || coordinator.waitedForWholeZone {
                fetchedSinceStart = true
                fetchBroughtDeletions = false
                coordinator.waitedForWholeZone = false
                onFetchSettled?()
            }
            if !zoneFetchFailed {
                onFetchCompleted?(fetchBroughtShare)
                fetchBroughtShare = false
                // After a restore, the reconcile this fetch asked for
                // (`onFetchSettled`) ends the catch-up.
                if state.isConfirmingShareAfterRestore { onConfirmShare?() }
                // The first download is done; from now on new words are
                // news. Not after one that stopped partway: what the next
                // fetch brings may have been in the zone all along.
                announcesArrivals = true
            }
            status.lastSync = .now
            publish()

        case .didSendChanges:
            status.lastSync = .now
            publish()

        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine else { return nil }
        // iCloud is full: nothing goes until the next try.
        guard !storageHold.holds(now: .now) else { return nil }
        let outgoing = coordinator.outgoingBatch(limit: 300)
        guard !outgoing.isEmpty else { return nil }
        var toSave: [CKRecord] = []
        var toDelete: [CKRecord.ID] = []
        #if DEBUG
        var labRefused: [(name: String, change: SyncPendingChange)] = []
        #endif
        for item in outgoing {
            switch item {
            case .save(let record, let name, let systemFields, let change):
                #if DEBUG
                if labStorageFull {
                    labRefused.append((name: name, change: change))
                    continue
                }
                #endif
                let ckRecord = CloudKitRecordCoding.ckRecord(
                    from: record,
                    recordName: name,
                    zoneID: zoneID,
                    systemFields: systemFields,
                    assetFile: { [previews] asset in
                        let mediaID = record.fields["mediaID"]?.stringValue ?? ""
                        let url = previews.url(mediaID: mediaID)
                        return FileManager.default.fileExists(atPath: url.path) ? url : nil
                    }
                )
                inFlight[name] = change
                toSave.append(ckRecord)
            case .delete(_, let name, let change):
                inFlight[name] = change
                toDelete.append(CKRecord.ID(recordName: name, zoneID: zoneID))
            }
        }
        #if DEBUG
        // The sharing lab's full iCloud: each save is refused as CloudKit
        // refuses it for lack of space, and deletes go, as a full zone
        // takes them. The engine forgets the refused saves, the stricter of
        // what it may do with a real refusal, so the app has to hand them
        // back itself. From here on it is the app's own handling.
        if !labRefused.isEmpty {
            MomentsLog.notice(.sharing, "lab-pretends-storage-full", count: labRefused.count)
            let forgotten: [CKSyncEngine.PendingRecordZoneChange] = labRefused.map { (refused: (name: String, change: SyncPendingChange)) -> CKSyncEngine.PendingRecordZoneChange in
                .saveRecord(CKRecord.ID(recordName: refused.name, zoneID: zoneID))
            }
            syncEngine.state.remove(pendingRecordZoneChanges: forgotten)
        }
        for refused in labRefused {
            handleFailure(CKError(.quotaExceeded), change: refused.change)
        }
        if toSave.isEmpty, toDelete.isEmpty { return nil }
        #endif
        return CKSyncEngine.RecordZoneChangeBatch(recordsToSave: toSave, recordIDsToDelete: toDelete, atomicByZone: false)
    }

    // MARK: Helpers

    /// Tells the engine there is something to send. The coordinator's queue
    /// is the source of truth; the engine only needs to know to call back.
    private func mirrorPendingIntoEngine() {
        // Nothing is left to send (a trip unshared meanwhile, or only
        // deletes, which went through): nothing waits for space.
        if coordinator.pending.isEmpty { clearStorageHold() }
        status.pendingCount = coordinator.pending.count
        publish()
        guard let engine, !coordinator.pending.isEmpty, !storageHold.holds(now: .now) else { return }
        let known = Set(engine.state.pendingRecordZoneChanges.map { change -> String in
            switch change {
            case .saveRecord(let id), .deleteRecord(let id): return id.recordName
            @unknown default: return ""
            }
        })
        var additions: [CKSyncEngine.PendingRecordZoneChange] = []
        let outgoing = coordinator.outgoingBatch(limit: 500)
        // Listing the queue can put back a change this Mac may not make
        // (the other person's photo moved here); keep that on disk.
        if context.hasChanges { saveLocal() }
        for item in outgoing {
            switch item {
            case .save(_, let name, _, _) where !known.contains(name):
                additions.append(.saveRecord(CKRecord.ID(recordName: name, zoneID: zoneID)))
            case .delete(_, let name, _) where !known.contains(name):
                additions.append(.deleteRecord(CKRecord.ID(recordName: name, zoneID: zoneID)))
            default:
                break
            }
        }
        if !additions.isEmpty { engine.state.add(pendingRecordZoneChanges: additions) }
    }

    /// Errors CloudKit may clear by itself are left to `CKSyncEngine`,
    /// which retries them. A full iCloud keeps the change queued and holds
    /// sending until the next try (`CKSyncEngine` does not retry it). Anything
    /// else is dropped from the queue (the next edit queues the record
    /// again), so a refused change is not resent forever.
    private func handleFailure(_ error: CKError, change: SyncPendingChange) {
        switch error.code {
        case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited,
             .zoneBusy, .notAuthenticated, .accountTemporarilyUnavailable, .operationCancelled:
            break
        case .quotaExceeded:
            report(error: error)
            storageIsFull()
            return
        default:
            coordinator.sendRefused(change)
        }
        report(error: error)
    }

    /// CloudKit refused a save for lack of iCloud storage (on the partner's
    /// Mac, the owner's: the shared zone uses the owner's storage). Call
    /// after `report(error:)`. The first refusal of a try schedules the next.
    private func storageIsFull() {
        storageErrorText = status.lastError
        let due = storageHold.retryAt
        storageHold.refused(now: .now)
        status.storageFull = true
        publish()
        guard let next = storageHold.retryAt, next != due else { return }
        storageRetry?.cancel()
        storageRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            await self?.retryAfterStorageHold(due: next)
        }
    }

    private func retryAfterStorageHold(due: Date) {
        // A newer refusal set another time and its own wake-up.
        guard storageHold.isFull, storageHold.retryAt == due, engine != nil else { return }
        storageHold.tryNow()
        mirrorPendingIntoEngine()
        onStorageRetry?()
    }

    private func clearStorageHold() {
        guard storageHold.isFull else { return }
        storageHold.saved()
        storageRetry?.cancel()
        storageRetry = nil
        status.storageFull = false
        if status.lastError == storageErrorText { status.lastError = nil }
        storageErrorText = nil
        publish()
    }

    #if DEBUG
    /// The sharing lab's "iCloud is full" switch (docs/sharing-lab.md):
    /// while it is on, nothing is saved to CloudKit; every save of a send is
    /// refused here with `quotaExceeded`, the error CloudKit gives when the
    /// storage is full. The hold, its waits, the message and the tries are
    /// the app's own. No real iCloud account is ever filled to test this.
    private var labStorageFull = false

    func labPretendStorageFull(_ full: Bool) {
        labStorageFull = full
    }

    /// What happens when a full iCloud's wait is over, without the wait.
    /// False when nothing is waiting for space.
    func labRetryStorageNow() -> Bool {
        guard let due = storageHold.retryAt else { return false }
        retryAfterStorageHold(due: due)
        return true
    }
    #endif

    private func shareEnded() {
        engine = nil
        inFlight.removeAll()
        clearStorageHold()
        status.catchingUp = false
        try? state.reset()
        onShareEnded?()
    }

    /// Copies a fetched preview next to the others and describes it. The
    /// photo it belongs to is in the record's `mediaID` field.
    private func storePreview(at url: URL, of record: CKRecord) -> SyncAssetRef? {
        guard let data = try? Data(contentsOf: url),
              let mediaID = record["mediaID"] as? String else { return nil }
        _ = try? previews.write(data, mediaID: mediaID)
        // An echo of a preview applies nothing, so the kept description of
        // this file is brought up to date here.
        store.refreshPreviews(mediaIDs: [mediaID])
        return SyncAssetRef(sha256: SharedPreview.sha256(data), byteCount: data.count, pixelWidth: 0, pixelHeight: 0)
    }

    private func saveLocal() {
        do {
            try saveLibrary()
            try coordinator.flush()
        } catch {
            report(error: error)
        }
    }

    /// Saves the library. What the zone took out goes on disk before the
    /// library goes without it (see `SyncCoordinator.saveWhatTheZoneTookOut()`),
    /// whichever pass saves it: after a failed save, the next one may come
    /// from a reconcile. Until a save succeeds, the library owes one
    /// (``libraryOwesASave``).
    private func saveLibrary() throws {
        libraryOwesASave = true
        try coordinator.saveWhatTheZoneTookOut()
        try store.save()
        libraryOwesASave = false
    }

    private func report(error: Error, file: StaticString = #fileID, line: UInt = #line) {
        status.lastError = error.localizedDescription
        status.lastErrorCode = DiagnosticSanitizer.errorChain(of: error)
        MomentsLog.error(.sharing, "sync-failed", error: error, count: coordinator.pending.count, file: file, line: line)
        publish()
    }

    private func publish() {
        status.pendingCount = coordinator.pending.count
        onStatus?(status)
    }
}
