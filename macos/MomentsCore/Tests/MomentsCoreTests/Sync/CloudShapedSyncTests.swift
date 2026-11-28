import Foundation
import XCTest
@testable import MomentsCore

/// The two-person path with every record shaped the way CloudKit returns it:
/// named by its record name instead of its Moments ID, only schema fields
/// kept, dates to the millisecond. The app's own CKRecord round trip is
/// covered on the Mac by `CloudKitRecordCodingTests`.
final class CloudShapedSyncTests: XCTestCase {
    private let oddTag = "Beach day / 2023"
    private var server: InMemorySyncServer!
    private var owner: SimulatedDevice!
    private var partner: SimulatedDevice!

    override func setUpWithError() throws {
        server = InMemorySyncServer()
        let records: [SyncRecord] = [
            SyncFixtures.trip("t1", name: "Shared trip"), SyncFixtures.trip("t2", name: "Private trip"),
            SyncFixtures.place("p-city", name: "Synthetic City"),
            SyncFixtures.place("p-spot", name: "Synthetic Spot", parent: "p-city"),
            SyncFixtures.media("m1", trip: "t1", place: "p-spot"),
            SyncFixtures.media("m2", trip: "t2"),
            SyncFixtures.memory("mem1", media: "m1", text: "his words"),
            SyncFixtures.tag(oddTag, name: "Beach day"),
            SyncFixtures.mediaTag(media: "m1", tag: oddTag),
            SyncFixtures.favorite(media: "m1", on: true)
        ]
        let shape: (SyncRecord, String) -> SyncRecord = { (record: SyncRecord, name: String) -> SyncRecord in
            SyncFixtures.cloudShaped(record, recordName: name)
        }
        owner = try SimulatedDevice(
            account: SyncFixtures.ownerAccount, partner: SyncFixtures.partnerAccount,
            server: server, database: .privateDatabase, records: records, transport: shape
        )
        partner = try SimulatedDevice(
            account: SyncFixtures.partnerAccount, partner: SyncFixtures.ownerAccount,
            server: server, database: .sharedDatabase, transport: shape
        )
        let ownerRecords: [SyncRecord] = Array(owner.local.records.values)
        owner.coordinator.updateSharedKeys(SharingScopeResolver.includedKeys(scope: .selectedTrips(["t1"]), records: ownerRecords))
        owner.driver.send()
        partner.driver.fetch()
        let partnerRecords: [SyncRecord] = Array(partner.local.records.values)
        partner.coordinator.updateSharedKeys(SharingScopeResolver.includedKeys(scope: .wholeLibrary, records: partnerRecords))
    }

    private func settle() {
        owner.coordinator.reconcile(localRecords: Array(owner.local.records.values))
        partner.coordinator.reconcile(localRecords: Array(partner.local.records.values))
    }

    func testTheSharedTripArrivesUnderItsMomentsIDs() {
        XCTAssertTrue(SyncRecordName.isHashed(SyncRecordName.make(type: .tag, id: oddTag)), "the fixture needs a hashed name")
        let received: [String] = partner.local.records.keys.sorted().map(\.description)
        XCTAssertEqual(received, [
            "Place/p-city", "Place/p-spot", "Tag/\(oddTag)", "Trip/t1", "MediaItem/m1",
            "Favorite/m1:" + SyncFixtures.ownerAccount, "MediaTag/m1:\(oddTag)", "Memory/mem1"
        ])
        for record in partner.local.records.values {
            XCTAssertNil(record[SyncSchema.idField], "\(record.key)")
        }
        XCTAssertEqual(partner.local.record(for: SyncRecordKey(.mediaTag, "m1:\(oddTag)"))?["tagID"], .reference(oddTag))
        settle()
        XCTAssertTrue(owner.coordinator.pending.isEmpty, "nothing goes out again")
        XCTAssertTrue(partner.coordinator.pending.isEmpty, "received records are not sent back")
    }

    func testHerWordsReachHimAndNothingEchoes() {
        var words: SyncRecord = SyncFixtures.memory("her-mem", media: "m1", text: "her words")
        words["updatedAt"] = .date(SyncFixtures.at(50.000_4))
        partner.edit(words)
        partner.edit(SyncFixtures.comment("her-c", memory: "mem1", text: "her comment", at: 51.000_6))
        partner.driver.send()
        owner.driver.fetch()

        XCTAssertEqual(owner.text(of: "her-mem"), "her words")
        XCTAssertEqual(owner.local.record(for: SyncRecordKey(.memory, "her-mem"))?["authorAccountID"], .string(SyncFixtures.partnerAccount))
        XCTAssertEqual(owner.local.record(for: SyncRecordKey(.comment, "her-c"))?["memoryID"], .reference("mem1"))
        settle()
        XCTAssertTrue(owner.coordinator.pending.isEmpty)
        XCTAssertTrue(partner.coordinator.pending.isEmpty, "dates kept to the millisecond do not count as edits")
    }

    func testBothRenamingTheTripOfflineEndsWithTheLaterName() {
        var his: SyncRecord = owner.local.record(for: SyncRecordKey(.trip, "t1"))!
        his["name"] = .string("His name")
        his["updatedAt"] = .date(SyncFixtures.at(10))
        owner.edit(his)
        var hers: SyncRecord = partner.local.record(for: SyncRecordKey(.trip, "t1"))!
        hers["name"] = .string("Her name")
        hers["updatedAt"] = .date(SyncFixtures.at(20))
        partner.edit(hers)

        owner.driver.send()
        let merges: [SyncMergeResult] = partner.driver.send()
        XCTAssertEqual(merges.count, 1, "her save meets his and merges")
        owner.driver.fetch()
        partner.driver.fetch()

        XCTAssertEqual(owner.local.record(for: SyncRecordKey(.trip, "t1"))?["name"], .string("Her name"))
        XCTAssertEqual(partner.local.record(for: SyncRecordKey(.trip, "t1"))?["name"], .string("Her name"))
        settle()
        XCTAssertTrue(owner.coordinator.pending.isEmpty)
        XCTAssertTrue(partner.coordinator.pending.isEmpty)
    }

    func testRemovingATagWithAHashedNameReachesHerMac() {
        let key = SyncRecordKey(.mediaTag, "m1:\(oddTag)")
        XCTAssertNotNil(partner.local.record(for: key))
        owner.delete(key)
        owner.driver.send()
        partner.driver.fetch()
        XCTAssertNil(partner.local.record(for: key))
        XCTAssertNotNil(partner.local.record(for: SyncRecordKey(.mediaItem, "m1")), "the photo stays")
    }
}
