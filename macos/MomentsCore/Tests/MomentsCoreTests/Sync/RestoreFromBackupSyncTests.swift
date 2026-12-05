import Foundation
import XCTest
@testable import MomentsCore

/// What a restore from a backup does to sharing's state, on the folders as
/// the Mac app lays them out: `Sync/account-<hash>/settings.json` beside the
/// engine's own `owner/` or `participant/` folder.
final class SyncStateRestoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = SyncFixtures.temporaryFolder()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// One account's settings and, for a role, its engine's state, a queued
    /// change, server versions and a hashed record name.
    @discardableResult
    private func account(_ accountID: String, role: SyncStateStore.Role?) throws -> (folder: URL, settings: SyncStateStore.Settings) {
        let folder: URL = SyncStateStore.accountFolder(root: root, accountID: accountID)
        let settings = SyncStateStore.Settings(
            scope: .selectedTrips(["t1"]),
            partnerAccountID: SyncFixtures.partnerAccount,
            role: role,
            zoneOwnerName: role == .participant ? SyncFixtures.ownerAccount : nil
        )
        try SyncStateStore(folder: folder).saveSettings(settings)
        let engine = try SyncStateStore(folder: SyncStateStore.engineFolder(accountFolder: folder, role: role ?? .owner))
        try engine.saveEngineState(Data("engine".utf8), for: role == .participant ? .sharedDatabase : .privateDatabase)
        var queue = SyncPendingQueue()
        queue.enqueueSave(SyncRecordKey(.memory, "mem1"))
        try engine.savePending(queue)
        engine.setBase(SyncFixtures.trip("t1"), recordName: "t1", systemFields: Data("tag-1".utf8))
        let unsafe: SyncRecord = SyncFixtures.trip("Zürich trip")
        engine.setBase(unsafe, recordName: SyncRecordName.make(type: .trip, id: unsafe.id), systemFields: nil)
        try engine.flushBases()
        return (folder, settings)
    }

    private func contents(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testTheSettingsStayAndHowFarSyncingHadGotIsForgotten() throws {
        let (folder, settings) = try account(SyncFixtures.ownerAccount, role: .owner)
        let engineFolder: URL = SyncStateStore.engineFolder(accountFolder: folder, role: .owner)
        XCTAssertEqual(try contents(engineFolder), ["bases", "engine-private.state", "names.json", "pending.json"])

        try SyncStateStore.forgetProgressAfterRestore(root: root, restoredAt: SyncFixtures.at(3_600))

        XCTAssertEqual(try contents(folder), ["owner", "settings.json"])
        XCTAssertEqual(try contents(engineFolder), ["restored-from-backup.json"])
        XCTAssertEqual(try SyncStateStore(folder: folder).loadSettings(), settings)
        let engine = try SyncStateStore(folder: engineFolder)
        XCTAssertNil(engine.engineState(for: .privateDatabase))
        XCTAssertTrue(engine.loadPending().isEmpty, "the queue listed changes to the library that was replaced")
        XCTAssertEqual(engine.allBaseKeys(), [])
        XCTAssertNil(engine.key(type: .trip, hashedRecordName: SyncRecordName.make(type: .trip, id: "Zürich trip")))
        XCTAssertTrue(engine.isCatchingUpAfterRestore)
        // Code that runs before iCloud answers still leaves shared trips alone.
        XCTAssertEqual(SyncStateStore.sharingOnThisMac(root: root), SyncStateStore.SharingOnThisMac(ownerTripIDs: ["t1"]))
    }

    func testTheParticipantIsMarkedInItsOwnFolder() throws {
        let (folder, settings) = try account(SyncFixtures.partnerAccount, role: .participant)
        try SyncStateStore.forgetProgressAfterRestore(root: root, restoredAt: SyncFixtures.at(3_600))

        XCTAssertEqual(try contents(folder), ["participant", "settings.json"])
        XCTAssertEqual(try SyncStateStore(folder: folder).loadSettings(), settings)
        let engine = try SyncStateStore(folder: SyncStateStore.engineFolder(accountFolder: folder, role: .participant))
        XCTAssertNil(engine.engineState(for: .sharedDatabase))
        XCTAssertTrue(engine.isCatchingUpAfterRestore)
        XCTAssertEqual(SyncStateStore.sharingOnThisMac(root: root), SyncStateStore.SharingOnThisMac(receivesShares: true))
    }

    func testAnAccountThatDoesNotShareIsEmptiedWithoutAMark() throws {
        let (stopped, _) = try account("_stopped0000000000000000000000003", role: nil)
        let unreadable: URL = SyncStateStore.accountFolder(root: root, accountID: "_unreadable000000000000000000004")
        try FileManager.default.createDirectory(at: unreadable.appendingPathComponent("owner/bases", isDirectory: true), withIntermediateDirectories: true)
        try Data("not settings".utf8).write(to: unreadable.appendingPathComponent("settings.json"))
        // Not an account folder: left alone.
        let other: URL = root.appendingPathComponent("previews", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data([1]).write(to: other.appendingPathComponent("p.jpg"))

        try SyncStateStore.forgetProgressAfterRestore(root: root, restoredAt: SyncFixtures.at(3_600))

        XCTAssertEqual(try contents(stopped), ["settings.json"])
        XCTAssertEqual(try contents(unreadable), ["settings.json"])
        XCTAssertEqual(try contents(other), ["p.jpg"])
    }

    func testCatchingUpEndsOnceAndWithAReset() throws {
        let (folder, _) = try account(SyncFixtures.ownerAccount, role: .owner)
        try SyncStateStore.forgetProgressAfterRestore(root: root, restoredAt: SyncFixtures.at(3_600))
        let engineFolder: URL = SyncStateStore.engineFolder(accountFolder: folder, role: .owner)

        let engine = try SyncStateStore(folder: engineFolder)
        try engine.finishCatchingUpAfterRestore()
        XCTAssertFalse(engine.isCatchingUpAfterRestore)
        XCTAssertFalse(try SyncStateStore(folder: engineFolder).isCatchingUpAfterRestore)
        try engine.finishCatchingUpAfterRestore()

        try SyncStateStore.forgetProgressAfterRestore(root: root, restoredAt: SyncFixtures.at(7_200))
        let again = try SyncStateStore(folder: engineFolder)
        XCTAssertTrue(again.isCatchingUpAfterRestore)
        // Sharing stopped meanwhile: the mark goes with the rest.
        try again.reset()
        XCTAssertFalse(again.isCatchingUpAfterRestore)
    }

    func testALibraryThatNeverSharedHasNothingToForget() throws {
        try SyncStateStore.forgetProgressAfterRestore(root: root, restoredAt: SyncFixtures.at(3_600))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "nothing is created")
    }
}

/// One person restores their library from a backup while the two share:
/// sharing goes on by itself, the restored Mac goes over the whole zone
/// again, what reached the zone after the backup comes back, nothing is
/// taken away from the other person, and new words cross both ways.
final class RestoreFromBackupSyncTests: XCTestCase {
    private var server: InMemorySyncServer!
    private var roots: [URL] = []

    override func setUp() {
        server = InMemorySyncServer()
    }

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
    }

    private let shared: [SyncRecord] = [
        SyncFixtures.trip("t1", name: "Shared trip"),
        SyncFixtures.media("m1", trip: "t1"),
        SyncFixtures.media("m2", trip: "t1"),
        SyncFixtures.memory("his-first", media: "m1", text: "his first words"),
        SyncFixtures.memory("his-gone", media: "m2", text: "words he deletes after the backup")
    ]

    /// A Mac with its own `Sync` folder, laid out as the app keeps it.
    private func mac(account: String, partner: String, role: SyncStateStore.Role, records: [SyncRecord] = []) throws -> (device: SimulatedDevice, root: URL) {
        let root: URL = SyncFixtures.temporaryFolder()
        roots.append(root)
        let folder: URL = SyncStateStore.accountFolder(root: root, accountID: account)
        try SyncStateStore(folder: folder).saveSettings(SyncStateStore.Settings(
            scope: .selectedTrips(role == .owner ? ["t1"] : []),
            partnerAccountID: partner,
            role: role,
            zoneOwnerName: role == .participant ? SyncFixtures.ownerAccount : nil
        ))
        let device = try SimulatedDevice(
            account: account, partner: partner, server: server,
            database: role == .owner ? .privateDatabase : .sharedDatabase,
            records: records,
            stateFolder: SyncStateStore.engineFolder(accountFolder: folder, role: role)
        )
        return (device, root)
    }

    /// The same Mac after the restore: the backup's records, and the sync
    /// state the restore left in its folder.
    private func restored(_ device: SimulatedDevice, root: URL, backup: [SyncRecordKey: SyncRecord], role: SyncStateStore.Role) throws -> SimulatedDevice {
        // As the app keeps it on disk at the moment of the restore.
        try device.coordinator.state.saveEngineState(Data("engine".utf8), for: device.coordinator.database)
        try device.coordinator.flush()
        try SyncStateStore.forgetProgressAfterRestore(root: root, restoredAt: SyncFixtures.at(1_000))
        let account: String = device.coordinator.accounts.currentAccountID
        let partner: String = device.coordinator.accounts.partnerAccountID ?? ""
        let folder: URL = SyncStateStore.accountFolder(root: root, accountID: account)
        XCTAssertEqual(try SyncStateStore(folder: folder).loadSettings().role, role, "sharing goes on")
        let again = try SimulatedDevice(
            account: account, partner: partner, server: server,
            database: device.coordinator.database,
            records: Array(backup.values),
            stateFolder: SyncStateStore.engineFolder(accountFolder: folder, role: role)
        )
        XCTAssertTrue(again.coordinator.state.isCatchingUpAfterRestore)
        XCTAssertTrue(again.coordinator.pending.isEmpty)
        XCTAssertNil(again.coordinator.state.engineState(for: again.coordinator.database))
        return again
    }

    /// What the owner's Mac does after a fetch or a save: the scope from
    /// the shared trips, a reconcile of the whole library, then send.
    private func ownerSyncs(_ device: SimulatedDevice, fetchFirst: Bool = true) {
        if fetchFirst { device.driver.fetch() }
        let records: [SyncRecord] = Array(device.local.records.values)
        device.coordinator.updateSharedKeys(SharingScopeResolver.includedKeys(scope: .selectedTrips(["t1"]), records: records))
        device.coordinator.reconcile(localRecords: records)
        device.driver.send()
        if !fetchFirst { device.driver.fetch() }
    }

    /// The partner's Mac shares back what arrived in the zone.
    private func partnerSyncs(_ device: SimulatedDevice) {
        device.driver.fetch()
        let records: [SyncRecord] = Array(device.local.records.values)
        let trips = Set(records.filter { $0.type == .trip && device.coordinator.isInZone($0.key) }.map(\.id))
        device.coordinator.updateSharedKeys(SharingScopeResolver.includedKeys(scope: .selectedTrips(trips), records: records))
        device.coordinator.reconcile(localRecords: records)
        device.driver.send()
    }

    private func write(_ device: SimulatedDevice, _ id: String, on photo: String, _ text: String, at seconds: Double) {
        device.edit(SyncFixtures.memory(id, media: photo, text: text, at: seconds))
    }

    private func isMine(_ device: SimulatedDevice, _ id: String) -> Bool {
        let author: String? = device.local.record(for: SyncRecordKey(.memory, id))?["authorAccountID"]?.stringValue
        return device.coordinator.accounts.role(of: author) == .me
    }

    /// Both share t1; she wrote on it before the backup. Returns the two
    /// Macs, with the owner's backup taken after her first words arrived.
    private func shareThenBackUp() throws -> (owner: (device: SimulatedDevice, root: URL), partner: (device: SimulatedDevice, root: URL)) {
        let owner = try mac(account: SyncFixtures.ownerAccount, partner: SyncFixtures.partnerAccount, role: .owner, records: shared)
        let partner = try mac(account: SyncFixtures.partnerAccount, partner: SyncFixtures.ownerAccount, role: .participant)
        ownerSyncs(owner.device)
        partnerSyncs(partner.device)
        write(partner.device, "her-before", on: "m1", "her words before the backup", at: 10)
        partnerSyncs(partner.device)
        ownerSyncs(owner.device)
        XCTAssertEqual(owner.device.text(of: "her-before"), "her words before the backup")
        return (owner, partner)
    }

    private func ownerRestores(fetchFirst: Bool) throws {
        let (owner, partner) = try shareThenBackUp()
        let backup: [SyncRecordKey: SyncRecord] = owner.device.local.records

        // After the backup: words from both that reach the zone, an edit and
        // a delete of his, and one memory that never leaves his Mac.
        write(owner.device, "his-after", on: "m2", "his words after the backup", at: 20)
        var edited: SyncRecord = try XCTUnwrap(owner.device.local.record(for: SyncRecordKey(.memory, "his-first")))
        edited["text"] = .string("his first words, edited after the backup")
        edited["updatedAt"] = .date(SyncFixtures.at(30))
        owner.device.edit(edited)
        owner.device.delete(SyncRecordKey(.memory, "his-gone"))
        ownerSyncs(owner.device)
        write(partner.device, "her-after", on: "m2", "her words after the backup", at: 40)
        partnerSyncs(partner.device)
        ownerSyncs(owner.device)
        server.isReachable = false
        write(owner.device, "his-unsent", on: "m1", "his words that never left his Mac", at: 50)
        ownerSyncs(owner.device)
        server.isReachable = true
        XCTAssertFalse(owner.device.coordinator.pending.isEmpty)
        XCTAssertEqual(partner.device.text(of: "his-after"), "his words after the backup")
        XCTAssertNil(partner.device.text(of: "his-gone"))

        let mac: SimulatedDevice = try restored(owner.device, root: owner.root, backup: backup, role: .owner)
        XCTAssertNil(mac.text(of: "his-after"))
        XCTAssertEqual(mac.text(of: "his-first"), "his first words")
        // The engine fetches the whole zone and the library is reconciled,
        // in either order, then once more as the app does after each fetch.
        ownerSyncs(mac, fetchFirst: fetchFirst)
        ownerSyncs(mac)
        try mac.coordinator.state.finishCatchingUpAfterRestore()

        // What reached the zone after the backup is back, his as his.
        XCTAssertEqual(mac.text(of: "his-after"), "his words after the backup")
        XCTAssertTrue(isMine(mac, "his-after"))
        XCTAssertEqual(mac.text(of: "her-after"), "her words after the backup")
        XCTAssertFalse(isMine(mac, "her-after"))
        XCTAssertEqual(mac.text(of: "her-before"), "her words before the backup")
        // The newer edit wins over the backup's older words.
        XCTAssertEqual(mac.text(of: "his-first"), "his first words, edited after the backup")
        // Only the replaced library had it (the app keeps that library as
        // the "before restore" backup).
        XCTAssertNil(mac.text(of: "his-unsent"))
        // A restore deletes nothing: his memory deleted after the backup is
        // in the backup, so it is in the zone again.
        XCTAssertEqual(mac.text(of: "his-gone"), "words he deletes after the backup")
        XCTAssertTrue(mac.coordinator.pending.isEmpty)
        XCTAssertFalse(mac.coordinator.state.isCatchingUpAfterRestore)

        // Nothing she has is taken away or turned back.
        partnerSyncs(partner.device)
        XCTAssertEqual(partner.device.text(of: "his-first"), "his first words, edited after the backup")
        XCTAssertEqual(partner.device.text(of: "his-after"), "his words after the backup")
        XCTAssertEqual(partner.device.text(of: "her-before"), "her words before the backup")
        XCTAssertEqual(partner.device.text(of: "her-after"), "her words after the backup")
        XCTAssertNil(partner.device.text(of: "his-unsent"))
        XCTAssertEqual(partner.device.text(of: "his-gone"), "words he deletes after the backup")

        // Each writes once more, and the other gets it.
        write(partner.device, "her-new", on: "m2", "her words after the restore", at: 2_000)
        partnerSyncs(partner.device)
        write(mac, "his-new", on: "m1", "his words after the restore", at: 2_010)
        ownerSyncs(mac)
        partnerSyncs(partner.device)
        XCTAssertEqual(mac.text(of: "her-new"), "her words after the restore")
        XCTAssertFalse(isMine(mac, "her-new"))
        XCTAssertEqual(partner.device.text(of: "his-new"), "his words after the restore")
        XCTAssertFalse(isMine(partner.device, "his-new"))
        XCTAssertTrue(mac.coordinator.pending.isEmpty)
        XCTAssertTrue(partner.device.coordinator.pending.isEmpty)
    }

    func testTheOwnerRestoresAndTheEngineFetchesFirst() throws {
        try ownerRestores(fetchFirst: true)
    }

    func testTheOwnerRestoresAndHisMacSendsFirst() throws {
        try ownerRestores(fetchFirst: false)
    }

    /// iCloud could not be reached from before the backup until the
    /// restore: an edit still waiting to be sent is in the backup only.
    /// Whether the engine fetches first or the reconcile queues it first,
    /// the newer words win over the zone's older copy and reach her.
    private func editWaitingInTheBackupSurvives(fetchFirst: Bool) throws {
        let (owner, partner) = try shareThenBackUp()
        server.isReachable = false
        var edited: SyncRecord = try XCTUnwrap(owner.device.local.record(for: SyncRecordKey(.memory, "his-first")))
        edited["text"] = .string("his first words, edited while offline")
        edited["updatedAt"] = .date(SyncFixtures.at(30))
        owner.device.edit(edited)
        ownerSyncs(owner.device)
        XCTAssertFalse(owner.device.coordinator.pending.isEmpty)
        let backup: [SyncRecordKey: SyncRecord] = owner.device.local.records

        let mac: SimulatedDevice = try restored(owner.device, root: owner.root, backup: backup, role: .owner)
        server.isReachable = true
        ownerSyncs(mac, fetchFirst: fetchFirst)
        ownerSyncs(mac)
        XCTAssertEqual(mac.text(of: "his-first"), "his first words, edited while offline")
        XCTAssertTrue(mac.coordinator.pending.isEmpty)
        partnerSyncs(partner.device)
        XCTAssertEqual(partner.device.text(of: "his-first"), "his first words, edited while offline")
    }

    func testAnEditWaitingInTheBackupSurvivesWhenTheEngineFetchesFirst() throws {
        try editWaitingInTheBackupSurvives(fetchFirst: true)
    }

    func testAnEditWaitingInTheBackupSurvivesWhenHisMacSendsFirst() throws {
        try editWaitingInTheBackupSurvives(fetchFirst: false)
    }

    func testThePartnerRestores() throws {
        let (owner, partner) = try shareThenBackUp()
        let backup: [SyncRecordKey: SyncRecord] = partner.device.local.records

        write(partner.device, "her-after", on: "m2", "her words after the backup", at: 40)
        partnerSyncs(partner.device)
        write(owner.device, "his-after", on: "m2", "his words after the backup", at: 45)
        ownerSyncs(owner.device)
        partnerSyncs(partner.device)
        server.isReachable = false
        write(partner.device, "her-unsent", on: "m1", "her words that never left her Mac", at: 50)
        partnerSyncs(partner.device)
        server.isReachable = true
        XCTAssertFalse(partner.device.coordinator.pending.isEmpty)

        let mac: SimulatedDevice = try restored(partner.device, root: partner.root, backup: backup, role: .participant)
        XCTAssertNil(mac.text(of: "her-after"))
        partnerSyncs(mac)
        partnerSyncs(mac)
        try mac.coordinator.state.finishCatchingUpAfterRestore()

        XCTAssertEqual(mac.text(of: "her-after"), "her words after the backup")
        XCTAssertTrue(isMine(mac, "her-after"))
        XCTAssertEqual(mac.text(of: "his-after"), "his words after the backup")
        XCTAssertEqual(mac.text(of: "her-before"), "her words before the backup")
        XCTAssertNil(mac.text(of: "her-unsent"))
        XCTAssertTrue(mac.coordinator.pending.isEmpty)

        ownerSyncs(owner.device)
        XCTAssertEqual(owner.device.text(of: "her-after"), "her words after the backup")
        XCTAssertEqual(owner.device.text(of: "her-before"), "her words before the backup")
        XCTAssertNil(owner.device.text(of: "her-unsent"))

        write(mac, "her-new", on: "m2", "her words after the restore", at: 2_000)
        partnerSyncs(mac)
        write(owner.device, "his-new", on: "m1", "his words after the restore", at: 2_010)
        ownerSyncs(owner.device)
        partnerSyncs(mac)
        XCTAssertEqual(owner.device.text(of: "her-new"), "her words after the restore")
        XCTAssertEqual(mac.text(of: "his-new"), "his words after the restore")
        XCTAssertTrue(mac.coordinator.pending.isEmpty)
        XCTAssertTrue(owner.device.coordinator.pending.isEmpty)
    }
}
