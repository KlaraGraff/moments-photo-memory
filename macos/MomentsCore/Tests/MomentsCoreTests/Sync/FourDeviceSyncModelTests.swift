import Foundation
import XCTest
@testable import MomentsCore

// A model of the planned iPhone app's sync (iOS plan, sections 5.3 and 5.4):
// two people, each with a Mac and an iPhone, and three zones. The shared
// zone holds the trips he chose to share, as today. Each person also gets
// an own zone that only their own devices use, holding their whole library.
// Every device keeps one local library and syncs it with every zone it
// can reach, one coordinator per zone.
//
// The Macs work as the app does today (fetch, scope, reconcile, send). The
// phones follow the rule the plan sets for them: they only push. A phone
// sends only words and choices of its own person (memories, comments,
// favorites, personal place names), sends them to the shared zone only when
// what they rest on is already there, deletes only what its person deleted
// by hand, and never reconciles or works out a scope. Adding photos and
// trips to the shared zone, or taking them out, stays with the Macs.
//
// All records are synthetic.

/// One device's connection to one zone, over the device's single library.
final class ZoneLink {
    let coordinator: SyncCoordinator
    let driver: InMemorySyncDriver
    let server: InMemorySyncServer
    /// This person's own zone, as opposed to the shared one.
    let isOwnZone: Bool
    private let folder: URL

    init(
        local: SyncLocalStore,
        account: String,
        partner: String?,
        server: InMemorySyncServer,
        database: SyncDatabaseScope,
        isOwnZone: Bool,
        transport: ((SyncRecord, String) -> SyncRecord)? = nil,
        receive: ((SyncRecord, String) -> SyncRecord)? = nil
    ) throws {
        let folder: URL = SyncFixtures.temporaryFolder()
        let state: SyncStateStore = try SyncStateStore(folder: folder)
        let accounts = SyncAccountMap(currentAccountID: account, partnerAccountID: partner)
        let coordinator = SyncCoordinator(accounts: accounts, state: state, database: database, local: local)
        self.folder = folder
        self.server = server
        self.isOwnZone = isOwnZone
        self.coordinator = coordinator
        self.driver = InMemorySyncDriver(
            coordinator: coordinator,
            server: server,
            transport: transport ?? { (record: SyncRecord, _: String) -> SyncRecord in record },
            receive: receive ?? { (record: SyncRecord, _: String) -> SyncRecord in record }
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// A Mac or an iPhone: one library, a link to the shared zone and a link
/// to its person's own zone.
final class ModelDevice {
    enum Kind { case mac, phone }

    let kind: Kind
    let isOwner: Bool
    let local: InMemorySyncLocalStore
    let shared: ZoneLink
    let own: ZoneLink
    /// On the owner's Mac: the trips he shares.
    var sharedTrips: Set<String> = []

    init(
        kind: Kind,
        isOwner: Bool,
        sharedZone: InMemorySyncServer,
        ownZone: InMemorySyncServer,
        records: [SyncRecord] = [],
        transport: ((InMemorySyncServer) -> (SyncRecord, String) -> SyncRecord)? = nil,
        receive: ((SyncRecord, String) -> SyncRecord)? = nil
    ) throws {
        let account: String = isOwner ? SyncFixtures.ownerAccount : SyncFixtures.partnerAccount
        let partner: String = isOwner ? SyncFixtures.partnerAccount : SyncFixtures.ownerAccount
        let local = InMemorySyncLocalStore(records)
        self.kind = kind
        self.isOwner = isOwner
        self.local = local
        // The shared zone is in his private database and her shared one.
        self.shared = try ZoneLink(
            local: local, account: account, partner: partner, server: sharedZone,
            database: isOwner ? .privateDatabase : .sharedDatabase, isOwnZone: false, transport: transport?(sharedZone), receive: receive
        )
        // Each person's own zone is in their own private database.
        self.own = try ZoneLink(
            local: local, account: account, partner: partner, server: ownZone,
            database: .privateDatabase, isOwnZone: true, transport: transport?(ownZone), receive: receive
        )
        if kind == .phone {
            for link in links {
                link.coordinator.pushOnly = { [unowned link] (record: SyncRecord) -> Bool in
                    ModelDevice.phoneMaySend(record, to: link)
                }
            }
        }
    }

    var links: [ZoneLink] { [shared, own] }

    // MARK: The Mac

    /// What the Mac app does after a change or a push: fetch every zone,
    /// work out the shared scope, compare the library with each zone and
    /// send. The own zone has no scope: it mirrors the whole library.
    func macSync() {
        precondition(kind == .mac)
        for link in links { link.driver.fetch() }
        shared.coordinator.updateSharedKeys(sharedScope())
        let records: [SyncRecord] = Array(local.records.values)
        for link in links {
            link.coordinator.reconcile(localRecords: records)
            link.driver.send()
        }
    }

    /// His Mac shares the trips he chose; her Mac the trips that came from
    /// the shared zone (never her own library).
    private func sharedScope() -> Set<SyncRecordKey> {
        let trips: Set<String>
        if isOwner {
            trips = sharedTrips
        } else {
            let inZone = local.records.keys.filter { $0.type == .trip && shared.coordinator.isInZone($0) }
            trips = Set(inZone.map(\.id))
        }
        return SharingScopeResolver.includedKeys(scope: .selectedTrips(trips), records: Array(local.records.values))
    }

    /// An edit on the Mac. The app does not report single edits; the next
    /// ``macSync()`` finds it.
    func macEdit(_ record: SyncRecord) {
        precondition(kind == .mac)
        local.write(record)
    }

    // MARK: The phone

    /// What the phone does: fetch, then send what it queued. No scope, no
    /// reconcile: a library that is missing something (still downloading,
    /// cleared to save space, restored from an old backup) must never read
    /// as deletions.
    func phoneSync() {
        precondition(kind == .phone)
        for link in links {
            link.driver.fetch()
            link.driver.send()
        }
    }

    /// An edit on the phone. Each zone's coordinator decides, through
    /// ``SyncCoordinator/pushOnly``, whether it may go out.
    func phoneWrite(_ record: SyncRecord) {
        precondition(kind == .phone)
        local.write(record)
        for link in links {
            link.coordinator.localRecordChanged(record.key)
        }
    }

    /// Something deleted by hand on the phone. Each zone's coordinator
    /// decides, through ``SyncCoordinator/pushOnly``, whether the deletion
    /// may go out.
    func phoneDelete(_ key: SyncRecordKey) {
        precondition(kind == .phone)
        local.remove(key)
        for link in links where link.coordinator.isInZone(key) {
            link.coordinator.localRecordDeleted(key)
        }
    }

    /// The phone's rule: only its own person's words and choices (and the
    /// words of theirs a conflict kept); into the shared zone only when the
    /// record is there already or rests on something that is.
    static func phoneMaySend(_ record: SyncRecord, to link: ZoneLink) -> Bool {
        guard isOwnWords(record, on: link) else { return false }
        if link.isOwnZone { return true }
        if link.coordinator.isInZone(record.key) { return true }
        return record.type.spec.references.contains { (field: SyncFieldSpec) -> Bool in
            guard let target = field.target, let id = record.fields[field.name]?.stringValue else { return false }
            return link.coordinator.isInZone(SyncRecordKey(target, id))
        }
    }

    static func isOwnWords(_ record: SyncRecord, on link: ZoneLink) -> Bool {
        switch record.type.spec.ownership {
        case .authored, .perAccount, .appendOnly: return link.coordinator.accounts.canEdit(record)
        case .shared: return false
        }
    }

    // MARK: Reading

    func text(of memoryID: String) -> String? {
        local.record(for: SyncRecordKey(.memory, memoryID))?["text"]?.stringValue
    }

    func has(_ type: SyncRecordType, _ id: String) -> Bool {
        local.record(for: SyncRecordKey(type, id)) != nil
    }

    var nothingQueued: Bool {
        links.allSatisfy { $0.coordinator.pending.isEmpty }
    }
}

final class FourDeviceSyncModelTests: XCTestCase {
    private var sharedZone: InMemorySyncServer!
    private var hisZone: InMemorySyncServer!
    private var herZone: InMemorySyncServer!
    private var hisMac: ModelDevice!
    private var hisPhone: ModelDevice!
    private var herMac: ModelDevice!
    private var herPhone: ModelDevice!

    /// His library: trip t1 (shared) with photo m1, trip t2 (not shared)
    /// with photo m2, a memory on each, a favorite.
    private static let hisLibrary: [SyncRecord] = [
        SyncFixtures.trip("t1", name: "Shared trip"), SyncFixtures.trip("t2", name: "His private trip"),
        SyncFixtures.place("p-city", name: "Synthetic City"),
        SyncFixtures.place("p-spot", name: "Synthetic Spot", parent: "p-city"),
        SyncFixtures.media("m1", trip: "t1", place: "p-spot"),
        SyncFixtures.media("m2", trip: "t2"),
        SyncFixtures.memory("mem1", media: "m1", text: "his words"),
        SyncFixtures.memory("mem2", media: "m2", text: "his private words"),
        SyncFixtures.favorite(media: "m1", on: true)
    ]

    /// Her library: her own trip tb with photo mb, and a memory on it.
    private static let herLibrary: [SyncRecord] = [
        SyncFixtures.trip("tb", name: "Her private trip"),
        SyncFixtures.media("mb", trip: "tb", day: "2023-12-01"),
        SyncFixtures.memory("memb", media: "mb", text: "her private words")
    ]

    override func setUpWithError() throws {
        try build()
    }

    private func build(
        herMacTransport: ((InMemorySyncServer) -> (SyncRecord, String) -> SyncRecord)? = nil,
        herMacReceive: ((SyncRecord, String) -> SyncRecord)? = nil
    ) throws {
        sharedZone = InMemorySyncServer()
        hisZone = InMemorySyncServer()
        herZone = InMemorySyncServer()
        hisMac = try ModelDevice(kind: .mac, isOwner: true, sharedZone: sharedZone, ownZone: hisZone, records: Self.hisLibrary)
        hisPhone = try ModelDevice(kind: .phone, isOwner: true, sharedZone: sharedZone, ownZone: hisZone)
        herMac = try ModelDevice(
            kind: .mac, isOwner: false, sharedZone: sharedZone, ownZone: herZone, records: Self.herLibrary,
            transport: herMacTransport, receive: herMacReceive
        )
        herPhone = try ModelDevice(kind: .phone, isOwner: false, sharedZone: sharedZone, ownZone: herZone)
        hisMac.sharedTrips = ["t1"]
        settle()
    }

    /// Every device syncs until nothing is left to send: Macs first, as
    /// they are the ones that fill the zones.
    private func settle(file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<4 {
            hisMac.macSync()
            herMac.macSync()
            hisPhone.phoneSync()
            herPhone.phoneSync()
        }
        for device in [hisMac!, herMac!, hisPhone!, herPhone!] {
            XCTAssertTrue(device.nothingQueued, "every device has sent everything", file: file, line: line)
        }
    }

    private func zoneIDs(_ zone: InMemorySyncServer, _ type: SyncRecordType, _ ids: [String]) -> [String] {
        ids.filter { zone.record(type: type, recordName: SyncRecordName.make(type: type, id: $0)) != nil }
    }

    // MARK: Who sees what

    func testEachDeviceSeesWhatItsPersonMaySee() {
        // His phone: his whole library, through his own zone.
        for (type, id) in [(SyncRecordType.trip, "t1"), (.trip, "t2"), (.mediaItem, "m1"), (.mediaItem, "m2")] {
            XCTAssertTrue(hisPhone.has(type, id), "his phone has \(type) \(id)")
        }
        XCTAssertEqual(hisPhone.text(of: "mem2"), "his private words")
        // Her phone: the shared trip and her own library; nothing of his
        // private trip.
        XCTAssertEqual(herPhone.text(of: "mem1"), "his words")
        XCTAssertEqual(herPhone.text(of: "memb"), "her private words")
        for device in [herMac!, herPhone!] {
            XCTAssertFalse(device.has(.trip, "t2"))
            XCTAssertFalse(device.has(.mediaItem, "m2"))
            XCTAssertNil(device.text(of: "mem2"))
        }
        for device in [hisMac!, hisPhone!] {
            XCTAssertFalse(device.has(.trip, "tb"))
            XCTAssertNil(device.text(of: "memb"))
        }
        // The shared zone holds the shared trip only.
        XCTAssertEqual(zoneIDs(sharedZone, .trip, ["t1", "t2", "tb"]), ["t1"])
        XCTAssertEqual(zoneIDs(sharedZone, .memory, ["mem1", "mem2", "memb"]), ["mem1"])
        // Each own zone holds its person's library.
        XCTAssertEqual(zoneIDs(hisZone, .memory, ["mem1", "mem2", "memb"]), ["mem1", "mem2"])
        XCTAssertEqual(zoneIDs(herZone, .memory, ["mem1", "mem2", "memb"]), ["memb"])
        // Who wrote what reads the same on every device.
        let onHerPhone: SyncRecord? = herPhone.local.record(for: SyncRecordKey(.memory, "mem1"))
        XCTAssertEqual(herPhone.shared.coordinator.accounts.role(of: onHerPhone?["authorAccountID"]?.stringValue), .partner)
        let onHisPhone: SyncRecord? = hisPhone.local.record(for: SyncRecordKey(.memory, "mem1"))
        XCTAssertEqual(hisPhone.shared.coordinator.accounts.role(of: onHisPhone?["authorAccountID"]?.stringValue), .me)
    }

    func testHerWordsNeverEnterHisOwnZone() {
        herPhone.phoneWrite(SyncFixtures.memory("her-on-m1", media: "m1", text: "her words on his photo", at: 10))
        settle()
        XCTAssertEqual(hisMac.text(of: "her-on-m1"), "her words on his photo")
        XCTAssertEqual(hisPhone.text(of: "her-on-m1"), "her words on his photo", "his phone reads her words from the shared zone")
        XCTAssertEqual(zoneIDs(hisZone, .memory, ["her-on-m1"]), [], "only his own writing goes into his zone")
        XCTAssertEqual(zoneIDs(herZone, .memory, ["her-on-m1"]), ["her-on-m1"], "her own zone keeps a copy of her words")
    }

    // MARK: One library, two zones

    func testHisPhoneMemoryOnASharedPhotoReachesEveryDevice() {
        hisPhone.phoneWrite(SyncFixtures.memory("phone-mem", media: "m1", text: "written on his phone", at: 20))
        XCTAssertEqual(hisPhone.shared.coordinator.pending.count, 1, "the photo is in the shared zone: the words go there at once")
        XCTAssertEqual(hisPhone.own.coordinator.pending.count, 1)
        settle()
        for device in [hisMac!, herMac!, herPhone!] {
            XCTAssertEqual(device.text(of: "phone-mem"), "written on his phone")
        }
        let onHerMac: SyncRecord? = herMac.local.record(for: SyncRecordKey(.memory, "phone-mem"))
        XCTAssertEqual(onHerMac?["authorAccountID"], .string(SyncFixtures.ownerAccount))
        XCTAssertEqual(zoneIDs(sharedZone, .memory, ["phone-mem"]), ["phone-mem"])
        XCTAssertEqual(zoneIDs(hisZone, .memory, ["phone-mem"]), ["phone-mem"])
    }

    func testHisPhoneMemoryOnAPrivatePhotoStaysInHisZone() {
        hisPhone.phoneWrite(SyncFixtures.memory("phone-private", media: "m2", text: "only for me", at: 20))
        XCTAssertTrue(hisPhone.shared.coordinator.pending.isEmpty, "the photo is not shared: nothing for the shared zone")
        settle()
        XCTAssertEqual(hisMac.text(of: "phone-private"), "only for me", "his Mac gets it through his own zone")
        XCTAssertEqual(zoneIDs(sharedZone, .memory, ["phone-private"]), [], "his Mac does not share it either")
        XCTAssertNil(herMac.text(of: "phone-private"))
        XCTAssertNil(herPhone.text(of: "phone-private"))
    }

    func testWordsFromHisPhoneFollowATripHisMacSharesLater() {
        hisPhone.phoneWrite(SyncFixtures.memory("phone-private", media: "m2", text: "now shared", at: 20))
        settle()
        hisMac.sharedTrips = ["t1", "t2"]
        settle()
        // Arrived on his Mac from his own zone; his Mac then put it in the
        // shared zone with the trip.
        XCTAssertEqual(herMac.text(of: "phone-private"), "now shared")
        XCTAssertEqual(herPhone.text(of: "phone-private"), "now shared")
        XCTAssertEqual(herPhone.text(of: "mem2"), "his private words")
    }

    func testAnEditOnHisMacReachesHisPhoneThroughBothZonesWithoutAConflict() {
        var trip: SyncRecord = hisMac.local.record(for: SyncRecordKey(.trip, "t1"))!
        trip["name"] = .string("Renamed on his Mac")
        trip["updatedAt"] = .date(SyncFixtures.at(30))
        hisMac.macEdit(trip)
        hisMac.macSync()
        var merges: [SyncMergeResult] = []
        for link in hisPhone.links { merges += link.driver.fetch() }
        // The second zone brings what the first already put in the
        // library: the coordinator merges it as if edited here, finds
        // nothing to send and no conflict.
        XCTAssertTrue(merges.allSatisfy { $0.conflictingFields.isEmpty && !$0.needsUpload })
        XCTAssertTrue(hisPhone.nothingQueued)
        settle()
        for device in [hisPhone!, herMac!, herPhone!] {
            XCTAssertEqual(device.local.record(for: SyncRecordKey(.trip, "t1"))?["name"], .string("Renamed on his Mac"))
        }
    }

    func testOfflineEditsOnHisMacAndPhoneEndTheSameInBothZones() {
        var onMac: SyncRecord = hisMac.local.record(for: SyncRecordKey(.memory, "mem1"))!
        onMac["text"] = .string("Mac version")
        onMac["updatedAt"] = .date(SyncFixtures.at(100))
        hisMac.macEdit(onMac)
        var onPhone: SyncRecord = hisPhone.local.record(for: SyncRecordKey(.memory, "mem1"))!
        onPhone["text"] = .string("phone version")
        onPhone["updatedAt"] = .date(SyncFixtures.at(200))
        hisPhone.phoneWrite(onPhone)

        hisMac.macSync()
        settle()

        for device in [hisMac!, hisPhone!, herMac!, herPhone!] {
            XCTAssertEqual(device.text(of: "mem1"), "phone version", "the later edit wins everywhere")
        }
        for zone in [sharedZone!, hisZone!] {
            let record: SyncRecord? = zone.record(type: .memory, recordName: SyncRecordName.make(type: .memory, id: "mem1"))
            XCTAssertEqual(record?["text"], .string("phone version"))
        }
        // The losing words are kept once, under one ID, on his devices.
        for device in [hisMac!, hisPhone!] {
            let kept: [SyncRecord] = device.local.records.values.filter { $0.type == .memoryRevision }
            XCTAssertEqual(kept.map { $0["text"] }, [.string("Mac version")])
        }
    }

    /// The two zones can briefly disagree: her rename reached the shared
    /// zone, his later rename only his own zone so far. His phone takes
    /// both in and keeps the later one. Without ``SyncCoordinator/pushOnly``
    /// it would read his rename as an edit made on the phone and send the
    /// trip to the shared zone; with it, it sends nothing, and his Mac
    /// settles the shared zone on its next sync.
    func testZonesThatDisagreeForAMomentNeverMakeThePhoneSendATrip() throws {
        try zonesDisagree(ownZoneFirst: true)
        try build()
        try zonesDisagree(ownZoneFirst: false)
    }

    private func zonesDisagree(ownZoneFirst: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        var hers: SyncRecord = herMac.local.record(for: SyncRecordKey(.trip, "t1"))!
        hers["name"] = .string("her name")
        hers["updatedAt"] = .date(SyncFixtures.at(95))
        herMac.macEdit(hers)
        herMac.macSync()
        var his: SyncRecord = hisMac.local.record(for: SyncRecordKey(.trip, "t1"))!
        his["name"] = .string("his name")
        his["updatedAt"] = .date(SyncFixtures.at(99))
        hisMac.macEdit(his)
        // His Mac reaches only his own zone this time.
        hisMac.own.driver.fetch()
        hisMac.own.coordinator.reconcile(localRecords: Array(hisMac.local.records.values))
        hisMac.own.driver.send()

        var merges: [SyncMergeResult] = []
        // In either order: the zone fetched second brings a name that
        // differs from the one the first put in the phone's library.
        let order: [ZoneLink] = ownZoneFirst ? [hisPhone.own, hisPhone.shared] : [hisPhone.shared, hisPhone.own]
        for link in order { merges += link.driver.fetch() }
        XCTAssertEqual(merges.map(\.conflictingFields), [["name"]], file: file, line: line)
        XCTAssertTrue(hisPhone.nothingQueued, "the phone sends no trip, even after a merge", file: file, line: line)
        XCTAssertEqual(hisPhone.local.record(for: SyncRecordKey(.trip, "t1"))?["name"], .string("his name"), file: file, line: line)

        settle()
        for device in [hisMac!, herMac!, hisPhone!, herPhone!] {
            XCTAssertEqual(device.local.record(for: SyncRecordKey(.trip, "t1"))?["name"], .string("his name"))
        }
        for zone in [sharedZone!, hisZone!] {
            XCTAssertEqual(zone.record(type: .trip, recordName: SyncRecordName.make(type: .trip, id: "t1"))?["name"], .string("his name"))
        }
    }

    // Known gaps stage 2 has to close, recorded here so they cannot be
    // missed. In this model each Mac mirrors everything in its library that
    // its person may edit into their own zone, the other person's shared
    // photos (and, in the app, their previews) included. Plan section 5.2
    // wants the own zone to hold only the person's own library. Once it
    // does (or the own zone gets its own rule for the other person's
    // photos), turn these assertions round.

    /// She takes a photo back out of his shared trip: the rule that only
    /// she takes her photos out of a zone keeps his Mac from deleting it
    /// from his own zone, and a new phone of his shows it.
    func testKnownGapHerPhotoThatLeftTheShareStaysInHisOwnZone() throws {
        var hers: SyncRecord = SyncFixtures.media("hp", trip: "t1")
        herMac.macEdit(hers)
        settle()
        XCTAssertEqual(zoneIDs(hisZone, .mediaItem, ["hp"]), ["hp"], "her photo in his shared trip is mirrored into his zone")

        hers = herMac.local.record(for: SyncRecordKey(.mediaItem, "hp"))!
        hers["tripID"] = .reference("tb")
        hers["updatedAt"] = .date(SyncFixtures.at(5))
        herMac.macEdit(hers)
        settle()
        XCTAssertEqual(zoneIDs(sharedZone, .mediaItem, ["hp"]), [])
        XCTAssertFalse(hisMac.has(.mediaItem, "hp"))
        XCTAssertFalse(hisPhone.has(.mediaItem, "hp"), "his phone saw the shared zone's deletion")

        XCTAssertEqual(zoneIDs(hisZone, .mediaItem, ["hp"]), ["hp"], "known gap: still in his zone")
        let newPhone = try ModelDevice(kind: .phone, isOwner: true, sharedZone: sharedZone, ownZone: hisZone)
        newPhone.phoneSync()
        XCTAssertTrue(newPhone.has(.mediaItem, "hp"), "known gap: a new phone of his shows it")
    }

    /// He stops sharing a trip: his photo leaves the shared zone and her
    /// devices, but stays in her own zone, and a new phone of hers shows
    /// it. His words do not (she may not edit them, so her Mac never
    /// mirrors them).
    func testKnownGapHisPhotoStaysInHerOwnZoneAfterHeUnshares() throws {
        XCTAssertEqual(zoneIDs(herZone, .mediaItem, ["m1"]), ["m1"], "his shared photo is mirrored into her zone")
        hisMac.sharedTrips = []
        settle()
        XCTAssertEqual(zoneIDs(sharedZone, .mediaItem, ["m1"]), [])
        XCTAssertFalse(herMac.has(.mediaItem, "m1"))
        XCTAssertFalse(herPhone.has(.mediaItem, "m1"))

        XCTAssertEqual(zoneIDs(herZone, .mediaItem, ["m1"]), ["m1"], "known gap: still in her zone")
        XCTAssertEqual(zoneIDs(herZone, .memory, ["mem1"]), [], "his words were never in her zone")
        let newPhone = try ModelDevice(kind: .phone, isOwner: false, sharedZone: sharedZone, ownZone: herZone)
        newPhone.phoneSync()
        XCTAssertTrue(newPhone.has(.mediaItem, "m1"), "known gap: a new phone of hers shows it")
    }

    // MARK: The phone only pushes

    func testAPhoneMissingPartOfItsLibraryTakesNothingOutOfAnyZone() {
        let sharedBefore: Int = sharedZone.recordCount
        let hisBefore: Int = hisZone.recordCount
        // His phone lost most of its library (cleared to save space, or a
        // download cut short), then he writes something and it syncs.
        for key in Array(hisPhone.local.records.keys) where key.type != .memory {
            hisPhone.local.remove(key)
        }
        // Her phone too.
        for key in Array(herPhone.local.records.keys) where key.type == .trip || key.type == .mediaItem {
            herPhone.local.remove(key)
        }
        hisPhone.phoneWrite(SyncFixtures.comment("c1", memory: "mem1", text: "a comment from his phone", at: 40))
        herPhone.phoneWrite(SyncFixtures.favorite(media: "m1", on: true, at: 41))
        hisPhone.phoneSync()
        herPhone.phoneSync()

        XCTAssertEqual(sharedZone.recordCount, sharedBefore + 2, "only the two new records were added")
        XCTAssertEqual(hisZone.recordCount, hisBefore + 1)

        // Meanwhile his Mac renames the shared trip and writes more.
        var trip: SyncRecord = hisMac.local.record(for: SyncRecordKey(.trip, "t1"))!
        trip["name"] = .string("Renamed while the phones were partial")
        trip["updatedAt"] = .date(SyncFixtures.at(42))
        hisMac.macEdit(trip)
        hisMac.macEdit(SyncFixtures.memory("mem3", media: "m1", text: "more from his Mac", at: 43))
        settle()
        XCTAssertEqual(sharedZone.recordCount, sharedBefore + 3)
        XCTAssertEqual(hisZone.recordCount, hisBefore + 2)
        XCTAssertEqual(hisPhone.text(of: "mem3"), "more from his Mac")
        XCTAssertEqual(herPhone.text(of: "mem3"), "more from his Mac")
        XCTAssertEqual(hisPhone.local.record(for: SyncRecordKey(.trip, "t1"))?["name"], .string("Renamed while the phones were partial"))
        XCTAssertTrue(hisMac.has(.trip, "t1"))
        XCTAssertTrue(herMac.has(.mediaItem, "m1"))
        XCTAssertEqual(herMac.text(of: "mem1"), "his words")
        XCTAssertTrue(herMac.has(.comment, "c1"))
        XCTAssertEqual(
            hisMac.local.record(for: SyncRecordKey(.favorite, "m1:" + SyncFixtures.partnerAccount))?["isFavorite"], .bool(true)
        )
    }

    /// Why the phone must never reconcile: on a library that is missing
    /// records, today's reconcile reads every gap as a deletion.
    func testReconcileOnAPhoneMissingPartOfItsLibraryWouldQueueDeletions() {
        hisPhone.local.remove(SyncRecordKey(.trip, "t1"))
        hisPhone.local.remove(SyncRecordKey(.mediaItem, "m1"))
        hisPhone.shared.coordinator.reconcile(localRecords: Array(hisPhone.local.records.values))
        let deletes: [SyncRecordKey] = hisPhone.shared.coordinator.pending.nextBatch()
            .filter { $0.operation == .delete }.map(\.key)
        XCTAssertTrue(deletes.contains(SyncRecordKey(.mediaItem, "m1")))
        XCTAssertTrue(deletes.contains(SyncRecordKey(.trip, "t1")))
    }

    func testThePhoneNeverSendsPhotosTripsOrTheOtherPersonsWords() {
        var photo: SyncRecord = hisPhone.local.record(for: SyncRecordKey(.mediaItem, "m1"))!
        photo["tripID"] = .reference("t2")
        hisPhone.phoneWrite(photo)
        var trip: SyncRecord = hisPhone.local.record(for: SyncRecordKey(.trip, "t1"))!
        trip["name"] = .string("renamed on a phone")
        hisPhone.phoneWrite(trip)
        var hers: SyncRecord = herPhone.local.record(for: SyncRecordKey(.memory, "mem1"))!
        hers["text"] = .string("tampered")
        herPhone.phoneWrite(hers)
        XCTAssertTrue(hisPhone.nothingQueued)
        XCTAssertTrue(herPhone.nothingQueued)
    }

    func testDeletingSomethingNotItsOwnOnAPhoneStaysOnThatPhone() {
        let sharedBefore: Int = sharedZone.recordCount
        let hisBefore: Int = hisZone.recordCount
        hisPhone.phoneDelete(SyncRecordKey(.trip, "t1"))
        hisPhone.phoneDelete(SyncRecordKey(.mediaItem, "m2"))
        herPhone.phoneDelete(SyncRecordKey(.memory, "mem1"))
        XCTAssertTrue(hisPhone.nothingQueued)
        XCTAssertTrue(herPhone.nothingQueued)
        settle()
        XCTAssertEqual(sharedZone.recordCount, sharedBefore)
        XCTAssertEqual(hisZone.recordCount, hisBefore)
        XCTAssertTrue(hisMac.has(.trip, "t1"))
        XCTAssertTrue(hisMac.has(.mediaItem, "m2"))
        XCTAssertEqual(herMac.text(of: "mem1"), "his words")
    }

    func testAMemoryDeletedByHandOnHisPhoneLeavesEveryDevice() {
        hisPhone.phoneDelete(SyncRecordKey(.memory, "mem1"))
        settle()
        for device in [hisMac!, herMac!, herPhone!] {
            XCTAssertNil(device.text(of: "mem1"))
        }
        XCTAssertEqual(zoneIDs(sharedZone, .memory, ["mem1"]), [])
        XCTAssertEqual(zoneIDs(hisZone, .memory, ["mem1"]), [])
        XCTAssertTrue(hisMac.has(.mediaItem, "m1"), "the photo stays")
    }

    func testHerPhoneDeletingHerCommentKeepsHisWords() {
        herPhone.phoneWrite(SyncFixtures.comment("hc", memory: "mem1", text: "her comment", at: 50))
        settle()
        XCTAssertTrue(hisPhone.has(.comment, "hc"))
        herPhone.phoneDelete(SyncRecordKey(.comment, "hc"))
        settle()
        for device in [hisMac!, hisPhone!, herMac!] {
            XCTAssertFalse(device.has(.comment, "hc"))
            XCTAssertEqual(device.text(of: "mem1"), "his words")
        }
    }

    // MARK: Old and new versions side by side

    /// Stands in for a field that a newer version adds. Her Mac plays the
    /// older version that does not know it.
    private static let newField = "perceptualHash"

    /// The older app reads only the fields it knows.
    private static func olderReads(_ record: SyncRecord, _ name: String) -> SyncRecord {
        var copy = record
        copy.fields[newField] = nil
        return copy
    }

    /// The older app saves a record built from the server's bookkeeping
    /// with only the fields it knows set; the server keeps the rest. (This
    /// is how `CloudKitRecordCoding` builds a save; that CloudKit keeps the
    /// fields a save leaves out is still to be confirmed with a real zone.)
    private static func olderWrites(into zone: InMemorySyncServer) -> (SyncRecord, String) -> SyncRecord {
        { (record: SyncRecord, name: String) -> SyncRecord in
            guard var onServer = zone.record(type: record.type, recordName: name) else { return record }
            for field in record.type.spec.fields where field.name != newField {
                onServer.fields[field.name] = record.fields[field.name]
            }
            onServer.fields[SyncSchema.idField] = record.fields[SyncSchema.idField]
            onServer.id = record.id
            return onServer
        }
    }

    private func photoOnServer(_ id: String) -> SyncRecord? {
        sharedZone.record(type: .mediaItem, recordName: SyncRecordName.make(type: .mediaItem, id: id))
    }

    func testAnOlderVersionEditingARecordKeepsAFieldItDoesNotKnow() throws {
        try build(herMacTransport: Self.olderWrites(into:), herMacReceive: Self.olderReads)
        var photo: SyncRecord = hisMac.local.record(for: SyncRecordKey(.mediaItem, "m1"))!
        photo[Self.newField] = .string("written-by-the-new-version")
        photo["updatedAt"] = .date(SyncFixtures.at(60))
        hisMac.macEdit(photo)
        settle()
        XCTAssertNil(herMac.local.record(for: SyncRecordKey(.mediaItem, "m1"))?[Self.newField], "the older version never sees it")

        var onHerMac: SyncRecord = herMac.local.record(for: SyncRecordKey(.mediaItem, "m1"))!
        onHerMac["timeZoneIdentifier"] = .string("Etc/GMT-1")
        onHerMac["updatedAt"] = .date(SyncFixtures.at(70))
        herMac.macEdit(onHerMac)
        settle()

        XCTAssertEqual(photoOnServer("m1")?[Self.newField], .string("written-by-the-new-version"))
        XCTAssertEqual(photoOnServer("m1")?["timeZoneIdentifier"], .string("Etc/GMT-1"))
        for device in [hisMac!, hisPhone!] {
            let mine: SyncRecord? = device.local.record(for: SyncRecordKey(.mediaItem, "m1"))
            XCTAssertEqual(mine?[Self.newField], .string("written-by-the-new-version"))
            XCTAssertEqual(mine?["timeZoneIdentifier"], .string("Etc/GMT-1"))
        }
    }

    func testAnOlderVersionsConflictingEditKeepsAFieldItDoesNotKnow() throws {
        try build(herMacTransport: Self.olderWrites(into:), herMacReceive: Self.olderReads)
        var photo: SyncRecord = hisMac.local.record(for: SyncRecordKey(.mediaItem, "m1"))!
        photo[Self.newField] = .string("written-by-the-new-version")
        photo["updatedAt"] = .date(SyncFixtures.at(60))
        hisMac.macEdit(photo)
        var onHerMac: SyncRecord = herMac.local.record(for: SyncRecordKey(.mediaItem, "m1"))!
        onHerMac["timeZoneIdentifier"] = .string("Etc/GMT-1")
        onHerMac["updatedAt"] = .date(SyncFixtures.at(70))
        herMac.macEdit(onHerMac)
        // His save lands first; hers then meets a newer server copy.
        hisMac.macSync()
        herMac.macSync()
        settle()

        XCTAssertEqual(photoOnServer("m1")?[Self.newField], .string("written-by-the-new-version"))
        XCTAssertEqual(photoOnServer("m1")?["timeZoneIdentifier"], .string("Etc/GMT-1"))
        let onHisMac: SyncRecord? = hisMac.local.record(for: SyncRecordKey(.mediaItem, "m1"))
        XCTAssertEqual(onHisMac?[Self.newField], .string("written-by-the-new-version"))
        XCTAssertEqual(onHisMac?["timeZoneIdentifier"], .string("Etc/GMT-1"))
    }
}
