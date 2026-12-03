import Foundation
import QuartzCore
import SwiftData
import XCTest
@testable import Moments

/// A spike for the launch snapshot (H3 in the hub migration plan): what a
/// file of the photo replica's records would cost to write and read, whether
/// the rows it holds name the same rows when the store is opened again, and
/// two ways to tell whether the store changed since it was written (the
/// store files' sizes and dates, and SwiftData's history). Nothing in the app
/// uses any of this yet.
///
/// Only when asked, with the replica timing: `MOMENTS_REPLICA_TIMING_COUNT=<photos>`
/// (the manual macOS run's `replica_timing_count`). Everything is generated
/// and lives in a temporary folder; the user's store is never touched.
@MainActor
final class ReplicaSnapshotSpikeTests: XCTestCase {
    private var lines: [String] = []

    func testSnapshotOfTheReplicaOnASyntheticLibrary() async throws {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        guard let count = Int(environment["MOMENTS_REPLICA_TIMING_COUNT"] ?? ""), count > 0 else {
            throw XCTSkip("Set MOMENTS_REPLICA_TIMING_COUNT to try the replica snapshot")
        }
        let wasEnabled: Bool = PhotoReplica.isEnabled
        PhotoReplica.isEnabled = true
        defer { PhotoReplica.isEnabled = wasEnabled }
        let folder: URL = FileManager.default.temporaryDirectory.appending(path: "moments-replica-snapshot-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeURL: URL = folder.appending(path: "Moments.store")
        let built: String = try await PhotoReplicaTimingTests.makeLibrary(count: count, at: storeURL)
        lines.append("library: \(built)")
        try? await Task.sleep(for: .seconds(2))

        // Opening the store and reading it, with no save: do its files change?
        let beforeOpen: [String: FileStamp] = Self.stamp(storeURL)
        try readWithoutSaving(storeURL)
        try? await Task.sleep(for: .seconds(2))
        let afterOpen: [String: FileStamp] = Self.stamp(storeURL)
        lines.append("stamp: store files after opening and reading with no save | \(Self.difference(beforeOpen, afterOpen))")

        // The replica's records, as a file would hold them.
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let context: ModelContext = container.mainContext
        let store = LibraryStore()
        store.start(context: context)
        let replica: PhotoReplica = store.photoReplica
        let ready: Bool = await wait(timeout: 600) { () -> Bool in replica.isCurrent }
        XCTAssertTrue(ready, "the replica's first read never came in")
        let tables: ReplicaTables = try XCTUnwrap(replica.snapshot()?.tables)
        var stored: [StoredRecord] = []
        stored.reserveCapacity(tables.recordByRow.count)
        for (row, record) in tables.recordByRow { stored.append(StoredRecord(row: row, record: record)) }

        let plist = PropertyListEncoder()
        plist.outputFormat = .binary
        var started: CFTimeInterval = CACurrentMediaTime()
        let plistData: Data = try plist.encode(stored)
        let plistWrite: Double = Self.milliseconds(since: started)
        started = CACurrentMediaTime()
        let fromPlist: [StoredRecord] = try PropertyListDecoder().decode([StoredRecord].self, from: plistData)
        let plistRead: Double = Self.milliseconds(since: started)
        XCTAssertEqual(fromPlist, stored)
        lines.append(String(format: "file: %d photo records as a binary property list | %.1f MB, encoded in %.0f ms, decoded in %.0f ms", stored.count, Double(plistData.count) / 1_048_576, plistWrite, plistRead))

        started = CACurrentMediaTime()
        let jsonData: Data = try JSONEncoder().encode(stored)
        let jsonWrite: Double = Self.milliseconds(since: started)
        started = CACurrentMediaTime()
        let fromJSON: [StoredRecord] = try JSONDecoder().decode([StoredRecord].self, from: jsonData)
        let jsonRead: Double = Self.milliseconds(since: started)
        XCTAssertEqual(fromJSON.count, stored.count)
        lines.append(String(format: "file: the same as JSON | %.1f MB, encoded in %.0f ms, decoded in %.0f ms", Double(jsonData.count) / 1_048_576, jsonWrite, jsonRead))
        if let row = stored.first?.row {
            let one: Data = try JSONEncoder().encode(row)
            lines.append("file: one row (PersistentIdentifier) as JSON | \(one.count) bytes")
        }

        // The rows read back name the same rows in another container on the
        // same store, as they would after a relaunch.
        let second: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let secondContext = ModelContext(second)
        let rows: [PersistentIdentifier] = try secondContext.fetchIdentifiers(FetchDescriptor<MediaItem>())
        let sameRows: Bool = Set(rows) == Set(fromPlist.map { (record: StoredRecord) -> PersistentIdentifier in record.row })
        XCTAssertTrue(sameRows, "decoded rows name the rows another container lists")
        lines.append("rows: decoded rows are the rows another container on the store lists | \(sameRows ? "yes" : "NO")")
        if let first = fromPlist.first {
            let model: MediaItem? = secondContext.model(for: first.row) as? MediaItem
            lines.append("rows: a decoded row's model there is the photo its record names | \(model?.id == first.id ? "yes" : "NO")")
        }

        // SwiftData's history: every transaction so far, then what changed
        // after the token a snapshot would keep.
        started = CACurrentMediaTime()
        let all: [DefaultHistoryTransaction] = try context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())
        let allRead: Double = Self.milliseconds(since: started)
        let allChanges: Int = all.reduce(0) { (sum: Int, transaction: DefaultHistoryTransaction) -> Int in sum + transaction.changes.count }
        lines.append(String(format: "history: every transaction since the store was made | %d transactions, %d changes, read in %.0f ms", all.count, allChanges, allRead))
        let token: DefaultHistoryToken = try XCTUnwrap(all.last?.token, "the store keeps history")
        let tokenData: Data = try JSONEncoder().encode(token)
        let tokenBack: DefaultHistoryToken = try JSONDecoder().decode(DefaultHistoryToken.self, from: tokenData)
        lines.append("history: the token stored | \(tokenData.count) bytes, the same when read back: \(tokenBack == token ? "yes" : "NO")")

        let beforeSave: [String: FileStamp] = Self.stamp(storeURL)
        let retitled: [MediaItem] = Array(store.items.prefix(3))
        for photo in retitled { photo.title = "Synthetic snapshot spike" }
        try context.save()
        started = CACurrentMediaTime()
        var since = HistoryDescriptor<DefaultHistoryTransaction>()
        since.predicate = #Predicate<DefaultHistoryTransaction> { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token > tokenBack }
        let newer: [DefaultHistoryTransaction] = try context.fetchHistory(since)
        let newerRead: Double = Self.milliseconds(since: started)
        var changed: Set<PersistentIdentifier> = []
        for transaction in newer {
            for change in transaction.changes {
                if let row = Self.row(of: change) { changed.insert(row) }
            }
        }
        let wanted: Set<PersistentIdentifier> = Set(retitled.map { (photo: MediaItem) -> PersistentIdentifier in photo.persistentModelID })
        XCTAssertTrue(wanted.isSubset(of: changed), "the history since the token names the retitled photos")
        lines.append(String(format: "history: since the token, after 3 photos retitled | %d transactions, %d rows, the 3 among them: %@, read in %.1f ms", newer.count, changed.count, wanted.isSubset(of: changed) ? "yes" : "NO", newerRead))
        try? await Task.sleep(for: .seconds(1))
        let afterSave: [String: FileStamp] = Self.stamp(storeURL)
        lines.append("stamp: store files after that save | \(Self.difference(beforeSave, afterSave))")

        withExtendedLifetime(second) {}
        withExtendedLifetime(container) {}
        let report: String = (["REPLICA-SNAPSHOT-SPIKE-BEGIN (\(count) photos; milliseconds unless marked)"] + lines + ["REPLICA-SNAPSHOT-SPIKE-END"]).joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Helpers

    /// A photo record as a file would hold it, with its row.
    private struct StoredRecord: Codable, Equatable {
        let row: PersistentIdentifier
        let id: String
        let kindRaw: String
        let title: String
        let width: Int
        let height: Int
        let duration: Double?
        let isScreenshot: Bool
        let updatedAt: Date
        let deletedAt: Date?
        let captureDate: Date?
        let effectiveCaptureDate: Date?
        let localDayKey: String?
        let dateWasCorrected: Bool
        let latitude: Double?
        let longitude: Double?
        let placeID: String?
        let placeRow: PersistentIdentifier?
        let placeOverrideName: String?
        let tripID: String?
        let tripRelationID: String?
        let isFavorite: Bool
        let hasWrittenMemory: Bool
        let perceptualHash: String?
        let sourceRaw: String
        let ownerAccountID: String?
        let timeZoneIdentifier: String?
        let localTimeZoneOffsetMinutes: Int?
        let tagIDs: [String]
        let relatedRows: Set<PersistentIdentifier>

        init(row: PersistentIdentifier, record: PhotoRecord) {
            self.row = row
            id = record.id
            kindRaw = record.kindRaw
            title = record.title
            width = record.width
            height = record.height
            duration = record.duration
            isScreenshot = record.isScreenshot
            updatedAt = record.updatedAt
            deletedAt = record.deletedAt
            captureDate = record.captureDate
            effectiveCaptureDate = record.effectiveCaptureDate
            localDayKey = record.localDayKey
            dateWasCorrected = record.dateWasCorrected
            latitude = record.latitude
            longitude = record.longitude
            placeID = record.placeID
            placeRow = record.placeRow
            placeOverrideName = record.placeOverrideName
            tripID = record.tripID
            tripRelationID = record.tripRelationID
            isFavorite = record.isFavorite
            hasWrittenMemory = record.hasWrittenMemory
            perceptualHash = record.perceptualHash
            sourceRaw = record.sourceRaw
            ownerAccountID = record.ownerAccountID
            timeZoneIdentifier = record.timeZoneIdentifier
            localTimeZoneOffsetMinutes = record.localTimeZoneOffsetMinutes
            tagIDs = record.tagIDs
            relatedRows = record.relatedRows
        }
    }

    private struct FileStamp: Equatable {
        let size: Int
        let modified: Date
    }

    /// Reads every photo id through a container of its own, then lets it go.
    private func readWithoutSaving(_ storeURL: URL) throws {
        let probe: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let probeContext = ModelContext(probe)
        let photos: Int = try probeContext.fetchCount(FetchDescriptor<MediaItem>())
        XCTAssertGreaterThan(photos, 0)
    }

    /// Size and modification date of the store and its write-ahead files.
    private static func stamp(_ storeURL: URL) -> [String: FileStamp] {
        var result: [String: FileStamp] = [:]
        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: storeURL.path + suffix)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
            result[url.lastPathComponent] = FileStamp(size: values.fileSize ?? -1, modified: values.contentModificationDate ?? .distantPast)
        }
        return result
    }

    /// Which store files changed, and how.
    private static func difference(_ before: [String: FileStamp], _ after: [String: FileStamp]) -> String {
        var parts: [String] = []
        for name in Set(before.keys).union(after.keys).sorted() {
            let old: FileStamp? = before[name]
            let new: FileStamp? = after[name]
            guard old != new else { continue }
            let sizes: String = "\(old.map { (stamp: FileStamp) -> String in String(stamp.size) } ?? "none") → \(new.map { (stamp: FileStamp) -> String in String(stamp.size) } ?? "none") bytes"
            let dateMoved: Bool = old?.modified != new?.modified
            parts.append("\(name) \(sizes)\(dateMoved ? ", date moved" : "")")
        }
        return parts.isEmpty ? "unchanged" : "changed: " + parts.joined(separator: "; ")
    }

    private static func row(of change: HistoryChange) -> PersistentIdentifier? {
        switch change {
        case .insert(let insert):
            return insert.changedPersistentIdentifier
        case .update(let update):
            return update.changedPersistentIdentifier
        case .delete(let delete):
            return delete.changedPersistentIdentifier
        @unknown default:
            return nil
        }
    }

    private static func milliseconds(since started: CFTimeInterval) -> Double {
        (CACurrentMediaTime() - started) * 1_000
    }

    private func wait(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
