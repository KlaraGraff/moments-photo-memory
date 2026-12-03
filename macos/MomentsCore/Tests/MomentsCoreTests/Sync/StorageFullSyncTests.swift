import Foundation
import XCTest
@testable import MomentsCore

/// iCloud storage runs out (CloudKit `quotaExceeded`): nothing is lost,
/// changes wait in the queue, and they go out by themselves once there is
/// room.
final class StorageFullSyncTests: XCTestCase {
    private var server: InMemorySyncServer!
    private var owner: SimulatedDevice!
    private var partner: SimulatedDevice!
    private let start: Date = SyncFixtures.at(0)

    override func setUpWithError() throws {
        server = InMemorySyncServer()
        let records: [SyncRecord] = [
            SyncFixtures.trip("t1", name: "Shared trip"),
            SyncFixtures.media("m1", trip: "t1"),
            SyncFixtures.memory("mem1", media: "m1", text: "his words")
        ]
        owner = try SimulatedDevice(account: SyncFixtures.ownerAccount, partner: SyncFixtures.partnerAccount, server: server, database: .privateDatabase, records: records)
        partner = try SimulatedDevice(account: SyncFixtures.partnerAccount, partner: SyncFixtures.ownerAccount, server: server, database: .sharedDatabase)
        let shared: Set<SyncRecordKey> = SharingScopeResolver.includedKeys(scope: .selectedTrips(["t1"]), records: records)
        owner.coordinator.updateSharedKeys(shared)
        owner.driver.send(now: start)
        partner.driver.fetch()
        XCTAssertEqual(partner.text(of: "mem1"), "his words")
    }

    private func minutes(_ count: Double) -> Date {
        start.addingTimeInterval(count * 60)
    }

    func testAChangeRefusedForStorageStaysQueuedAndGoesOutOnceThereIsRoom() {
        server.isStorageFull = true
        owner.edit(SyncFixtures.memory("mem1", media: "m1", text: "new words", at: 10))
        owner.edit(SyncFixtures.memory("mem2", media: "m1", text: "a second memory", at: 11))
        owner.driver.send(now: minutes(1))

        XCTAssertEqual(owner.coordinator.pending.count, 2, "a refused change must stay in the queue")
        XCTAssertTrue(owner.driver.storageHold.isFull)
        partner.driver.fetch()
        XCTAssertEqual(partner.text(of: "mem1"), "his words")

        // Room again, but the next try is not due yet: nothing is sent.
        server.isStorageFull = false
        owner.driver.send(now: minutes(5))
        XCTAssertEqual(owner.coordinator.pending.count, 2)
        XCTAssertTrue(owner.driver.storageHold.isFull, "the message stays until a save goes through")

        // The try comes by itself.
        owner.driver.send(now: minutes(11))
        XCTAssertTrue(owner.coordinator.pending.isEmpty)
        XCTAssertFalse(owner.driver.storageHold.isFull)
        partner.driver.fetch()
        XCTAssertEqual(partner.text(of: "mem1"), "new words")
        XCTAssertEqual(partner.text(of: "mem2"), "a second memory")
    }

    func testThePartnerWritingIntoAFullShareWaitsAndSendsLater() {
        server.isStorageFull = true
        partner.edit(SyncFixtures.memory("her-mem", media: "m1", text: "her words", at: 20))
        partner.driver.send(now: minutes(1))

        XCTAssertTrue(partner.driver.storageHold.isFull, "the shared zone uses the owner's storage")
        XCTAssertEqual(partner.coordinator.pending.count, 1)

        server.isStorageFull = false
        partner.driver.send(now: minutes(11))
        XCTAssertTrue(partner.coordinator.pending.isEmpty)
        owner.driver.fetch()
        XCTAssertEqual(owner.text(of: "her-mem"), "her words")
    }

    func testSyncNowTriesAtOnce() {
        server.isStorageFull = true
        owner.edit(SyncFixtures.memory("mem1", media: "m1", text: "new words", at: 10))
        owner.driver.send(now: minutes(1))
        server.isStorageFull = false

        owner.driver.tryNow()
        owner.driver.send(now: minutes(2))
        XCTAssertTrue(owner.coordinator.pending.isEmpty)
        XCTAssertFalse(owner.driver.storageHold.isFull)
    }

    func testAnEditWhileFullIsKeptAndTheLatestWordsAreSent() {
        server.isStorageFull = true
        owner.edit(SyncFixtures.memory("mem1", media: "m1", text: "first try", at: 10))
        owner.driver.send(now: minutes(1))
        owner.edit(SyncFixtures.memory("mem1", media: "m1", text: "second try", at: 12))
        owner.driver.send(now: minutes(2))
        XCTAssertEqual(owner.coordinator.pending.count, 1)

        server.isStorageFull = false
        owner.driver.send(now: minutes(11))
        partner.driver.fetch()
        XCTAssertEqual(partner.text(of: "mem1"), "second try")
    }

    func testDeletesStillGoThroughWhenStorageIsFull() {
        server.isStorageFull = true
        owner.delete(SyncRecordKey(.memory, "mem1"))
        XCTAssertEqual(owner.coordinator.pending.count, 1)
        owner.driver.send(now: minutes(1))
        XCTAssertTrue(owner.coordinator.pending.isEmpty)
        partner.driver.fetch()
        XCTAssertNil(partner.text(of: "mem1"))
        XCTAssertFalse(owner.driver.storageHold.isFull, "a delete is not refused, so nothing is held")
    }

    func testTheMessageGoesWhenNothingIsLeftToSend() {
        server.isStorageFull = true
        owner.edit(SyncFixtures.memory("mem2", media: "m1", text: "never sent", at: 10))
        owner.driver.send(now: minutes(1))
        XCTAssertTrue(owner.driver.storageHold.isFull)
        // Deleted before it ever reached the server: the queue is empty.
        owner.delete(SyncRecordKey(.memory, "mem2"))
        owner.driver.send(now: minutes(2))
        XCTAssertTrue(owner.coordinator.pending.isEmpty)
        XCTAssertFalse(owner.driver.storageHold.isFull)
    }

    // MARK: The hold on its own

    func testTriesComeFurtherApartUpToAnHour() throws {
        var hold = SyncStorageHold()
        var now: Date = start
        var waits: [TimeInterval] = []
        for _ in 0..<5 {
            hold.refused(now: now)
            let due: Date = try XCTUnwrap(hold.retryAt)
            waits.append(due.timeIntervalSince(now))
            XCTAssertTrue(hold.holds(now: due.addingTimeInterval(-1)))
            XCTAssertFalse(hold.holds(now: due))
            now = due
        }
        XCTAssertEqual(waits, [600, 1800, 3600, 3600, 3600])
    }

    func testOneRefusedBatchCountsAsOneTry() {
        var hold = SyncStorageHold()
        for second in 0..<300 {
            hold.refused(now: start.addingTimeInterval(Double(second) / 100))
        }
        XCTAssertEqual(hold.retryAt, start.addingTimeInterval(600))
        XCTAssertTrue(hold.isFull)
    }

    func testASaveThatGoesThroughStartsOver() {
        var hold = SyncStorageHold()
        hold.refused(now: start)
        hold.tryNow()
        hold.refused(now: minutes(1))
        hold.saved()
        XCTAssertFalse(hold.isFull)
        XCTAssertFalse(hold.holds(now: minutes(2)))
        hold.refused(now: minutes(3))
        XCTAssertEqual(hold.retryAt, minutes(13), "after room was found, the first wait is short again")
    }

    func testTryNowKeepsTheMessageUntilASaveGoesThrough() {
        var hold = SyncStorageHold()
        hold.refused(now: start)
        hold.tryNow()
        XCTAssertFalse(hold.holds(now: start))
        XCTAssertTrue(hold.isFull)
    }
}
