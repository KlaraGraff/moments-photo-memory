import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// A save of only faces and scan records doesn't start sharing's read of the
/// library; a save of anything sharing sends does, and so does a
/// notification that doesn't say what changed.
@MainActor
final class SyncSaveFilterTests: XCTestCase {
    /// Held for the whole test: a ModelContext whose container is released crashes.
    private var container: ModelContainer?

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    func testFacesAloneDoNotTouchSharingButAMemoryDoes() throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context = container.mainContext
        let item = MediaItem(id: "m1", captureDate: Date(timeIntervalSince1970: 1_700_000_000))
        context.insert(item)
        try context.save()

        let facesOnly: [AnyHashable: Any]? = try savedUserInfo(context) {
            context.insert(FaceObservation(id: "f1", mediaID: "m1", rect: (0.1, 0.1, 0.2, 0.2), embedding: Data(), cropData: Data(), quality: 1))
            context.insert(FaceScanRecord(id: "m1"))
        }
        XCTAssertFalse(SyncSaveFilter.touchesSyncedRecords(facesOnly))

        let withMemory: [AnyHashable: Any]? = try savedUserInfo(context) {
            context.insert(FaceObservation(id: "f2", mediaID: "m1", rect: (0.3, 0.1, 0.2, 0.2), embedding: Data(), cropData: Data(), quality: 1))
            context.insert(Memory(text: "Synthetic", mediaItem: item))
        }
        XCTAssertTrue(SyncSaveFilter.touchesSyncedRecords(withMemory))

        let photoEdit: [AnyHashable: Any]? = try savedUserInfo(context) {
            item.title = "Renamed"
        }
        XCTAssertTrue(SyncSaveFilter.touchesSyncedRecords(photoEdit))
    }

    func testANotificationThatListsNothingCounts() {
        XCTAssertTrue(SyncSaveFilter.touchesSyncedRecords(nil))
        XCTAssertTrue(SyncSaveFilter.touchesSyncedRecords([:]))
        XCTAssertTrue(SyncSaveFilter.touchesSyncedRecords(["invalidatedAll": [String]()]))
    }

    func testEverySyncedModelIsListed() {
        // Every kind sharing sends is a model of the same name, except the
        // preview, which is a file next to the library.
        let sent: Set<String> = Set(SyncRecordType.allCases.filter { $0 != .previewAsset }.map(\.rawValue))
        XCTAssertEqual(SyncSaveFilter.syncedEntityNames, sent)
        XCTAssertFalse(SyncSaveFilter.syncedEntityNames.contains("FaceObservation"))
    }

    func testDeletingASyncedRowTouchesSharing() throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context = container.mainContext
        let item = MediaItem(id: "m1", captureDate: Date(timeIntervalSince1970: 1_700_000_000))
        context.insert(item)
        context.insert(Memory(text: "Synthetic", mediaItem: item))
        try context.save()

        let deletion: [AnyHashable: Any]? = try savedUserInfo(context) {
            context.delete(item)
        }
        XCTAssertTrue(SyncSaveFilter.touchesSyncedRecords(deletion))
    }

    private func savedUserInfo(_ context: ModelContext, _ change: () -> Void) throws -> [AnyHashable: Any]? {
        let captured = Captured()
        let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: nil) { note in
            captured.userInfo = note.userInfo
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        change()
        try context.save()
        return captured.userInfo
    }
}

/// The save is posted on this thread, before `save()` returns.
private final class Captured: @unchecked Sendable {
    var userInfo: [AnyHashable: Any]?
}
