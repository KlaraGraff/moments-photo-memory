import Foundation
import XCTest
@testable import MomentsCore

/// Each person's photos stay theirs once the other person's Mac holds them:
/// only the person who added a photo moves it between trips or deletes it,
/// the partner's Mac never deletes the owner's trip, and the same file
/// imported on both Macs never turns her copy into his.
final class PartnerPhotoOwnershipTests: XCTestCase {
    private var server: InMemorySyncServer!
    private var owner: SimulatedDevice!
    private var partner: SimulatedDevice!

    /// He shares trip t1 (photos m1, m2); she has her own trip with her photos.
    private func share(partnerRecords: [SyncRecord] = []) throws {
        server = InMemorySyncServer()
        let his: [SyncRecord] = [
            SyncFixtures.trip("t1", name: "Shared trip"),
            SyncFixtures.media("m1", trip: "t1"),
            SyncFixtures.media("m2", trip: "t1"),
            SyncFixtures.memory("his-mem", media: "m1", text: "his words")
        ]
        owner = try SimulatedDevice(account: SyncFixtures.ownerAccount, partner: SyncFixtures.partnerAccount, server: server, database: .privateDatabase, records: his)
        partner = try SimulatedDevice(account: SyncFixtures.partnerAccount, partner: SyncFixtures.ownerAccount, server: server, database: .sharedDatabase, records: partnerRecords)
        updateOwnerScope()
        owner.driver.send()
        partner.driver.fetch()
        updatePartnerScope()
    }

    private func updateOwnerScope() {
        let records: [SyncRecord] = Array(owner.local.records.values)
        owner.coordinator.updateSharedKeys(SharingScopeResolver.includedKeys(scope: .selectedTrips(["t1"]), records: records))
    }

    /// What the app does a moment after saves settle on her Mac.
    private func partnerReconciles() {
        updatePartnerScope()
        let records: [SyncRecord] = Array(partner.local.records.values)
        partner.coordinator.reconcile(localRecords: records)
    }

    private func updatePartnerScope() {
        let records: [SyncRecord] = Array(partner.local.records.values)
        let zoneTrips: Set<String> = Set(records.filter { (record: SyncRecord) -> Bool in
            record.type == .trip && partner.coordinator.isInZone(record.key)
        }.map(\.id))
        partner.coordinator.updateSharedKeys(SharingScopeResolver.includedKeys(scope: .selectedTrips(zoneTrips), records: records))
    }

    private func ownerReconciles() {
        updateOwnerScope()
        let records: [SyncRecord] = Array(owner.local.records.values)
        owner.coordinator.reconcile(localRecords: records)
    }

    private func queued(_ device: SimulatedDevice) -> [String] {
        device.coordinator.pending.nextBatch().map { (change: SyncPendingChange) -> String in
            "\(change.operation.rawValue) \(change.key)"
        }
    }

    private func media(_ device: SimulatedDevice, _ id: String) -> SyncRecord? {
        device.local.record(for: SyncRecordKey(.mediaItem, id))
    }

    private func zoneHas(_ type: SyncRecordType, _ id: String) -> Bool {
        server.record(type: type, recordName: SyncRecordName.make(type: type, id: id)) != nil
    }

    /// She puts one of her own photos into his shared trip, as joining does.
    private func herPhotoJoins(_ id: String) {
        var moved: SyncRecord = media(partner, id)!
        moved["tripID"] = .reference("t1")
        moved["updatedAt"] = .date(SyncFixtures.at(30))
        partner.local.write(moved)
        partnerReconciles()
        partner.driver.send()
        owner.driver.fetch()
    }

    // MARK: The same file on both Macs

    func testTheSameFileOnBothMacsStaysHersWithHerPrivateWordsAtHome() throws {
        // She imported the same file he shared (same checksum, same ID)
        // into her own trip and wrote something only for herself.
        try share(partnerRecords: [
            SyncFixtures.trip("her-trip"),
            SyncFixtures.media("m1", trip: "her-trip"),
            SyncFixtures.memory("her-private", media: "m1", text: "only for me")
        ])
        partnerReconciles()
        partner.driver.send()
        owner.driver.fetch()

        let hers: SyncRecord? = media(partner, "m1")
        XCTAssertEqual(hers?["tripID"], .reference("her-trip"), "her copy stays in her trip")
        XCTAssertNil(hers?["ownerAccountID"], "her copy stays hers")
        XCTAssertFalse(zoneHas(.memory, "her-private"), "her private words never leave her Mac")
        XCTAssertNil(owner.local.record(for: SyncRecordKey(.memory, "her-private")))
        XCTAssertEqual(media(owner, "m1")?["tripID"], .reference("t1"), "his photo is untouched")
        XCTAssertFalse(partner.coordinator.isInZone(SyncRecordKey(.mediaItem, "m1")))
    }

    func testHisWordsOnThatFileStillReachHer() throws {
        try share(partnerRecords: [SyncFixtures.trip("her-trip"), SyncFixtures.media("m1", trip: "her-trip")])
        XCTAssertEqual(partner.text(of: "his-mem"), "his words")
        XCTAssertNotNil(media(partner, "m2"), "his other photos arrive as usual")
    }

    func testWhenSheAddsThatFileToTheSharedTripTheTwoBecomeOnePhoto() throws {
        try share(partnerRecords: [
            SyncFixtures.trip("her-trip"),
            SyncFixtures.media("m1", trip: "her-trip"),
            SyncFixtures.memory("her-words", media: "m1", text: "now for both of us")
        ])
        herPhotoJoins("m1")
        partner.driver.sync()

        let onHers: SyncRecord? = media(partner, "m1")
        XCTAssertEqual(onHers?["tripID"], .reference("t1"))
        XCTAssertEqual(onHers?["ownerAccountID"], .string(SyncFixtures.ownerAccount), "the copy already shared is the one kept")
        XCTAssertEqual(owner.text(of: "her-words"), "now for both of us", "joining shares what she wrote on it")
        let ownerOnHis: String? = media(owner, "m1")?["ownerAccountID"]?.stringValue
        XCTAssertEqual(owner.coordinator.accounts.role(of: ownerOnHis), .me, "his photo is still his")
    }

    // MARK: Only the person who added a photo moves or deletes it

    func testHerMacCannotMoveHisPhotoOutOfHisTrip() throws {
        try share(partnerRecords: [SyncFixtures.trip("her-trip")])
        var moved: SyncRecord = media(partner, "m1")!
        moved["tripID"] = .reference("her-trip")
        moved["updatedAt"] = .date(SyncFixtures.at(40))
        partner.local.write(moved)
        partnerReconciles()

        XCTAssertEqual(queued(partner), [])
        XCTAssertEqual(media(partner, "m1")?["tripID"], .reference("t1"), "his photo goes back into his trip here too")
        partner.driver.send()
        owner.driver.fetch()
        XCTAssertEqual(media(owner, "m1")?["tripID"], .reference("t1"))
    }

    func testHerMacCannotDeleteHisPhoto() throws {
        try share()
        var deleted: SyncRecord = media(partner, "m1")!
        deleted["deletedAt"] = .date(SyncFixtures.at(40))
        deleted["deletedBy"] = .string(SyncAccountMap.localAlias)
        partner.edit(deleted)

        XCTAssertTrue(partner.coordinator.pending.isEmpty)
        XCTAssertNil(media(partner, "m1")?["deletedAt"])
    }

    func testHerOtherChangesToHisPhotoStillGoThrough() throws {
        try share(partnerRecords: [SyncFixtures.trip("her-trip")])
        var edited: SyncRecord = media(partner, "m1")!
        edited["tripID"] = .reference("her-trip")
        edited["timeZoneIdentifier"] = .string("Etc/GMT-1")
        edited["updatedAt"] = .date(SyncFixtures.at(40))
        partner.local.write(edited)
        partnerReconciles()
        partner.driver.send()
        owner.driver.fetch()

        let onHis: SyncRecord? = media(owner, "m1")
        XCTAssertEqual(onHis?["timeZoneIdentifier"], .string("Etc/GMT-1"))
        XCTAssertEqual(onHis?["tripID"], .reference("t1"))
    }

    func testAnEditNotYetQueuedIsCheckedWhenHisChangeArrives() throws {
        try share(partnerRecords: [SyncFixtures.trip("her-trip")])
        var moved: SyncRecord = media(partner, "m1")!
        moved["tripID"] = .reference("her-trip")
        moved["updatedAt"] = .date(SyncFixtures.at(40))
        partner.local.write(moved)
        var his: SyncRecord = media(owner, "m1")!
        his["timeZoneIdentifier"] = .string("Etc/GMT-2")
        his["updatedAt"] = .date(SyncFixtures.at(50))
        owner.edit(his)
        owner.driver.send()
        partner.driver.fetch()

        XCTAssertTrue(partner.coordinator.pending.isEmpty)
        XCTAssertEqual(media(partner, "m1")?["tripID"], .reference("t1"))
        XCTAssertEqual(media(partner, "m1")?["timeZoneIdentifier"], .string("Etc/GMT-2"))
    }

    func testHisMacCannotMoveHerPhotoOutEither() throws {
        try share(partnerRecords: [SyncFixtures.trip("her-trip"), SyncFixtures.media("her-1", trip: "her-trip")])
        herPhotoJoins("her-1")
        XCTAssertEqual(media(owner, "her-1")?["tripID"], .reference("t1"))
        updateOwnerScope()
        XCTAssertTrue(owner.coordinator.pending.isEmpty)

        var moved: SyncRecord = media(owner, "her-1")!
        moved["tripID"] = nil
        moved["updatedAt"] = .date(SyncFixtures.at(60))
        owner.local.write(moved)
        ownerReconciles()

        XCTAssertEqual(queued(owner), [], "neither sent nor taken out of the zone")
        XCTAssertEqual(media(owner, "her-1")?["tripID"], .reference("t1"))
        ownerReconciles()
        XCTAssertTrue(owner.coordinator.pending.isEmpty, "the next pass finds nothing to do")
    }

    func testUnsharingTheTripStillTakesHerPhotosOutOfTheZone() throws {
        try share(partnerRecords: [SyncFixtures.trip("her-trip"), SyncFixtures.media("her-1", trip: "her-trip")])
        herPhotoJoins("her-1")
        updateOwnerScope()
        let records: [SyncRecord] = Array(owner.local.records.values)
        owner.coordinator.updateSharedKeys(SharingScopeResolver.includedKeys(scope: .selectedTrips([]), records: records))
        owner.driver.send()
        XCTAssertEqual(server.recordCount, 0)
    }

    // MARK: His trip stays his

    func testHerMacCannotDeleteHisTrip() throws {
        try share()
        partner.local.remove(SyncRecordKey(.trip, "t1"))
        partnerReconciles()

        XCTAssertEqual(queued(partner), [])
        XCTAssertNotNil(partner.local.record(for: SyncRecordKey(.trip, "t1")), "his trip comes back on her Mac")
        partner.driver.send()
        owner.driver.fetch()
        XCTAssertNotNil(owner.local.record(for: SyncRecordKey(.trip, "t1")))
    }

    func testHerMacCannotDeleteHisTripThroughADeleteHookEither() throws {
        try share()
        partner.delete(SyncRecordKey(.trip, "t1"))
        XCTAssertTrue(partner.coordinator.pending.isEmpty)
        XCTAssertNotNil(partner.local.record(for: SyncRecordKey(.trip, "t1")))
    }

    func testHerMacMergingHisTripIntoHersChangesNothingForHim() throws {
        // "Merge with" picked the wrong way round: his trip into hers.
        try share(partnerRecords: [SyncFixtures.trip("her-trip"), SyncFixtures.media("her-1", trip: "her-trip")])
        for id in ["m1", "m2"] {
            var moved: SyncRecord = media(partner, id)!
            moved["tripID"] = .reference("her-trip")
            moved["updatedAt"] = .date(SyncFixtures.at(70))
            partner.local.write(moved)
        }
        partner.local.remove(SyncRecordKey(.trip, "t1"))
        partnerReconciles()
        partner.driver.send()
        owner.driver.fetch()

        XCTAssertTrue(partner.coordinator.pending.isEmpty)
        XCTAssertNotNil(owner.local.record(for: SyncRecordKey(.trip, "t1")))
        XCTAssertEqual(media(owner, "m1")?["tripID"], .reference("t1"))
        XCTAssertEqual(media(owner, "m2")?["tripID"], .reference("t1"))
        XCTAssertEqual(media(partner, "m1")?["tripID"], .reference("t1"))
    }

    func testTheOwnerStillDeletesHisOwnTrip() throws {
        try share()
        owner.delete(SyncRecordKey(.trip, "t1"))
        XCTAssertEqual(queued(owner), ["delete Trip/t1"])
    }

    // MARK: Her photos leave his Mac when she takes them out

    func testTakingHerPhotoBackOutRemovesItAndHerWordsFromHisMac() throws {
        try share(partnerRecords: [
            SyncFixtures.trip("her-trip"),
            SyncFixtures.media("her-1", trip: "her-trip"),
            SyncFixtures.memory("her-mem", media: "her-1", text: "her words")
        ])
        herPhotoJoins("her-1")
        XCTAssertEqual(owner.text(of: "her-mem"), "her words")
        var his: SyncRecord = SyncFixtures.memory("his-on-hers", media: "her-1", text: "his reply")
        his["updatedAt"] = .date(SyncFixtures.at(35))
        owner.edit(his)
        owner.driver.send()
        partner.driver.fetch()

        var back: SyncRecord = media(partner, "her-1")!
        back["tripID"] = .reference("her-trip")
        back["updatedAt"] = .date(SyncFixtures.at(80))
        partner.local.write(back)
        partnerReconciles()
        XCTAssertEqual(queued(partner), ["delete Memory/her-mem", "delete MediaItem/her-1"])
        partner.driver.send()
        owner.driver.fetch()

        XCTAssertNil(media(owner, "her-1"))
        XCTAssertNil(owner.text(of: "her-mem"))
        XCTAssertEqual(owner.text(of: "his-on-hers"), "his reply", "his own words are never deleted by her Mac")
        XCTAssertFalse(zoneHas(.mediaItem, "her-1"))
        XCTAssertEqual(media(partner, "her-1")?["tripID"], .reference("her-trip"), "her photo stays on her Mac")
    }

    func testAPhotoTakenOutWhileTheAppWasClosedLeavesAfterARelaunch() throws {
        try share(partnerRecords: [SyncFixtures.trip("her-trip"), SyncFixtures.media("her-1", trip: "her-trip")])
        herPhotoJoins("her-1")
        try partner.coordinator.flush()

        var back: SyncRecord = media(partner, "her-1")!
        back["tripID"] = .reference("her-trip")
        partner.local.write(back)
        let relaunched = SyncCoordinator(
            accounts: partner.coordinator.accounts,
            state: try SyncStateStore(folder: partner.folder),
            database: .sharedDatabase,
            local: partner.local
        )
        let records: [SyncRecord] = Array(partner.local.records.values)
        relaunched.updateSharedKeys(SharingScopeResolver.includedKeys(scope: .selectedTrips(["t1"]), records: records))
        relaunched.reconcile(localRecords: records)
        InMemorySyncDriver(coordinator: relaunched, server: server).send()

        XCTAssertFalse(zoneHas(.mediaItem, "her-1"))
        XCTAssertTrue(zoneHas(.mediaItem, "m1"), "his photos stay in the zone")
    }

    func testRecomputingHerScopeWithNothingMovedSendsNothing() throws {
        try share(partnerRecords: [SyncFixtures.trip("her-trip"), SyncFixtures.media("her-1", trip: "her-trip")])
        herPhotoJoins("her-1")
        partnerReconciles()
        XCTAssertTrue(partner.coordinator.pending.isEmpty)
        XCTAssertTrue(zoneHas(.mediaItem, "her-1"))
    }
}
