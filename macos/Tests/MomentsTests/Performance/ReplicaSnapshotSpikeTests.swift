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
/// The first run (6fd6541, 50,000 photos) found three things. Rows read back
/// from a file are not `==` to the store's own rows. A file with rows is
/// 24 MB and slow to read. Merely opening the store changes `-shm`. This run
/// looks at what to do instead:
/// - how rows read back behave;
/// - what a file without rows costs, a record at a time and a column at a time;
/// - two ways to get every photo's live row at launch;
/// - whether a clean close and a relaunch change the store files;
/// - what an old token gets once history is deleted.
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

        try await stampTheStoreFiles(storeURL)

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

        // With rows, as the first run wrote them.
        let plist = PropertyListEncoder()
        plist.outputFormat = .binary
        var started: CFTimeInterval = CACurrentMediaTime()
        let plistData: Data = try plist.encode(stored)
        let plistWrite: Double = Self.milliseconds(since: started)
        started = CACurrentMediaTime()
        let fromPlist: [StoredRecord] = try PropertyListDecoder().decode([StoredRecord].self, from: plistData)
        let plistRead: Double = Self.milliseconds(since: started)
        let fieldsBack: Bool = fromPlist.map { (record: StoredRecord) -> RowlessRecord in record.fields } == stored.map { (record: StoredRecord) -> RowlessRecord in record.fields }
        XCTAssertTrue(fieldsBack, "every field but the rows reads back the same")
        lines.append(String(format: "file with rows: %d photo records as a binary property list | %.1f MB, encoded in %.0f ms, decoded in %.0f ms; every field but the rows the same: %@", stored.count, Double(plistData.count) / 1_048_576, plistWrite, plistRead, fieldsBack ? "yes" : "NO"))

        // Rows read back, next to the rows they were made from.
        var equalRows = 0
        var equalHashes = 0
        for (back, original) in zip(fromPlist, stored) {
            if back.row == original.row { equalRows += 1 }
            if back.row.hashValue == original.row.hashValue { equalHashes += 1 }
        }
        lines.append("rows read back: == the rows they were made from | \(equalRows) of \(stored.count); the same hash: \(equalHashes)")
        if let first = stored.first {
            let once: Data = try JSONEncoder().encode(first.row)
            let back: PersistentIdentifier = try JSONDecoder().decode(PersistentIdentifier.self, from: once)
            let twice: Data = try JSONEncoder().encode(back)
            lines.append("rows read back: one encoded, decoded and encoded again gives the same bytes | \(once == twice ? "yes" : "NO") (\(once.count) bytes)")
            let model: any PersistentModel = context.model(for: back)
            lines.append("rows read back: the model one names here carries the original row | \(model.persistentModelID == first.row ? "yes" : "NO")")
        }

        // Without rows: a record at a time, then a column at a time.
        let rowless: [RowlessRecord] = stored.map { (record: StoredRecord) -> RowlessRecord in record.fields }
        try timeFile(rowless, label: "file without rows, a record at a time")
        let columns = RecordColumns(rowless)
        try timeFile(columns, label: "file without rows, a column at a time") { (back: RecordColumns) -> Bool in back.records() == rowless }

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

        let retitled: [MediaItem] = Array(store.items.prefix(3))
        for photo in retitled { photo.title = "Synthetic snapshot spike" }
        try context.save()
        started = CACurrentMediaTime()
        var since = HistoryDescriptor<DefaultHistoryTransaction>()
        since.predicate = #Predicate<DefaultHistoryTransaction> { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token > tokenBack }
        let newer: [DefaultHistoryTransaction] = try context.fetchHistory(since)
        let newerRead: Double = Self.milliseconds(since: started)
        let changed: Set<PersistentIdentifier> = Self.rows(in: newer)
        let wanted: Set<PersistentIdentifier> = Set(retitled.map { (photo: MediaItem) -> PersistentIdentifier in photo.persistentModelID })
        XCTAssertTrue(wanted.isSubset(of: changed), "the history since the token names the retitled photos")
        lines.append(String(format: "history: since the token, after 3 photos retitled | %d transactions, %d rows, the 3 among them: %@, read in %.1f ms", newer.count, changed.count, wanted.isSubset(of: changed) ? "yes" : "NO", newerRead))

        // A relaunch: another container on the store, its main context as
        // the hub's would be.
        let second: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let secondContext: ModelContext = second.mainContext
        started = CACurrentMediaTime()
        let listed: [PersistentIdentifier] = try secondContext.fetchIdentifiers(FetchDescriptor<MediaItem>())
        let listTime: Double = Self.milliseconds(since: started)
        let liveRows: Set<PersistentIdentifier> = Set(listed)
        let decodedRows: Set<PersistentIdentifier> = Set(fromPlist.map { (record: StoredRecord) -> PersistentIdentifier in record.row })
        lines.append(String(format: "relaunch: every photo's row listed (fetchIdentifiers) | %d in %.0f ms; rows read back among them: %d", liveRows.count, listTime, liveRows.intersection(decodedRows).count))

        started = CACurrentMediaTime()
        let launchHistory: [DefaultHistoryTransaction] = try secondContext.fetchHistory(since)
        let launchHistoryTime: Double = Self.milliseconds(since: started)
        let launchChanged: Set<PersistentIdentifier> = Self.rows(in: launchHistory)
        lines.append(String(format: "relaunch: history since the stored token | %d transactions, %d rows, read in %.1f ms; those rows == the first container's: %@", launchHistory.count, launchChanged.count, launchHistoryTime, launchChanged == changed ? "yes" : "NO"))

        // Way 1: a placeholder for every row read back, and its live row.
        let footprintBefore: Double = PhotoReplicaTimingTests.footprintMB()
        started = CACurrentMediaTime()
        var placeholders: [any PersistentModel] = []
        placeholders.reserveCapacity(fromPlist.count)
        for record in fromPlist { placeholders.append(secondContext.model(for: record.row)) }
        var placeholderRows: Set<PersistentIdentifier> = []
        placeholderRows.reserveCapacity(placeholders.count)
        for model in placeholders { placeholderRows.insert(model.persistentModelID) }
        let placeholderTime: Double = Self.milliseconds(since: started)
        let footprintPlaceholders: Double = PhotoReplicaTimingTests.footprintMB() - footprintBefore
        let firstNamesItsPhoto: Bool = (placeholders.first as? MediaItem)?.id == fromPlist.first?.fields.id
        lines.append(String(format: "relaunch, way 1: model(for:) on every row read back | %d in %.0f ms, footprint %+.0f MB; their rows are the listed rows: %@; the first is the photo its record names: %@", placeholders.count, placeholderTime, footprintPlaceholders, placeholderRows == liveRows ? "yes" : "NO", firstNamesItsPhoto ? "yes" : "NO"))

        // Way 2: no rows in the file; every photo's id and row from a fetch
        // of ids alone, in a context of its own.
        let third: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let thirdContext = ModelContext(third)
        var idsOnly = FetchDescriptor<MediaItem>()
        idsOnly.propertiesToFetch = [\.id]
        started = CACurrentMediaTime()
        let fetched: [MediaItem] = try thirdContext.fetch(idsOnly)
        var rowByID: [String: PersistentIdentifier] = [:]
        rowByID.reserveCapacity(fetched.count)
        for photo in fetched { rowByID[photo.id] = photo.persistentModelID }
        let idFetchTime: Double = Self.milliseconds(since: started)
        let sameAsListed: Bool = Set(rowByID.values) == liveRows
        let everyRecordFound: Bool = rowless.allSatisfy { (record: RowlessRecord) -> Bool in rowByID[record.id] != nil }
        lines.append(String(format: "relaunch, way 2: every photo's id and row from a fetch of ids alone | %d in %.0f ms; == the rows the other container lists: %@; every record's id found: %@", rowByID.count, idFetchTime, sameAsListed ? "yes" : "NO", everyRecordFound ? "yes" : "NO"))

        // History deleted up to the newest transaction: what the old token
        // gets.
        let newest: DefaultHistoryToken = try XCTUnwrap(newer.last?.token)
        var older = HistoryDescriptor<DefaultHistoryTransaction>()
        older.predicate = #Predicate<DefaultHistoryTransaction> { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token < newest }
        do {
            try context.deleteHistory(older)
            let afterDelete: [DefaultHistoryTransaction] = try context.fetchHistory(since)
            lines.append("history: once deleted up to the newest, since the old token | no error, \(afterDelete.count) transactions")
        } catch {
            lines.append("history: once deleted up to the newest, since the old token | throws \(String(describing: error))")
        }

        withExtendedLifetime(placeholders) {}
        withExtendedLifetime(third) {}
        withExtendedLifetime(second) {}
        withExtendedLifetime(container) {}
        let report: String = (["REPLICA-SNAPSHOT-SPIKE-BEGIN (\(count) photos; milliseconds unless marked)"] + lines + ["REPLICA-SNAPSHOT-SPIKE-END"]).joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Which store files change in three cases:
    /// - opened and read with no save;
    /// - saved and let go, as when the app quits;
    /// - opened again after that with no save, as at the next launch.
    private func stampTheStoreFiles(_ storeURL: URL) async throws {
        let beforeOpen: [String: FileStamp] = Self.stamp(storeURL)
        try autoreleasepool { () throws -> Void in try readWithoutSaving(storeURL) }
        try? await Task.sleep(for: .seconds(2))
        let afterOpen: [String: FileStamp] = Self.stamp(storeURL)
        lines.append("stamp: store files after opening and reading with no save | \(Self.difference(beforeOpen, afterOpen))")

        try autoreleasepool { () throws -> Void in try saveOneChange(storeURL) }
        try? await Task.sleep(for: .seconds(2))
        let afterClose: [String: FileStamp] = Self.stamp(storeURL)
        lines.append("stamp: store files after a save and the container let go | \(Self.difference(afterOpen, afterClose))")

        try autoreleasepool { () throws -> Void in try readWithoutSaving(storeURL) }
        try? await Task.sleep(for: .seconds(2))
        let afterRelaunch: [String: FileStamp] = Self.stamp(storeURL)
        let storeAndLog: Bool = Self.withoutSharedMemory(afterClose) == Self.withoutSharedMemory(afterRelaunch)
        lines.append("stamp: opened again with no save after that | \(Self.difference(afterClose, afterRelaunch)); the store and -wal alone unchanged: \(storeAndLog ? "yes" : "NO")")
    }

    /// Writes `value` as a binary property list and as JSON, reads each back,
    /// and notes the size and times.
    private func timeFile<Value: Codable>(_ value: Value, label: String, check: ((Value) -> Bool)? = nil) throws {
        let plist = PropertyListEncoder()
        plist.outputFormat = .binary
        var started: CFTimeInterval = CACurrentMediaTime()
        let plistData: Data = try plist.encode(value)
        let plistWrite: Double = Self.milliseconds(since: started)
        started = CACurrentMediaTime()
        let fromPlist: Value = try PropertyListDecoder().decode(Value.self, from: plistData)
        let plistRead: Double = Self.milliseconds(since: started)

        started = CACurrentMediaTime()
        let jsonData: Data = try JSONEncoder().encode(value)
        let jsonWrite: Double = Self.milliseconds(since: started)
        started = CACurrentMediaTime()
        let fromJSON: Value = try JSONDecoder().decode(Value.self, from: jsonData)
        let jsonRead: Double = Self.milliseconds(since: started)

        var checked = ""
        if let check {
            started = CACurrentMediaTime()
            let plistSame: Bool = check(fromPlist)
            let checkTime: Double = Self.milliseconds(since: started)
            let jsonSame: Bool = check(fromJSON)
            checked = String(format: "; read back the same: plist %@, JSON %@ (turned back into records and compared in %.0f ms)", plistSame ? "yes" : "NO", jsonSame ? "yes" : "NO", checkTime)
        }
        lines.append(String(format: "%@ | plist %.1f MB, encoded in %.0f ms, decoded in %.0f ms; JSON %.1f MB, encoded in %.0f ms, decoded in %.0f ms%@", label, Double(plistData.count) / 1_048_576, plistWrite, plistRead, Double(jsonData.count) / 1_048_576, jsonWrite, jsonRead, checked))
    }

    // MARK: Helpers

    fileprivate struct FileStamp: Equatable {
        let size: Int
        let modified: Date
    }

    /// Reads the photo count through a container of its own, then lets it go.
    private func readWithoutSaving(_ storeURL: URL) throws {
        let probe: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let probeContext = ModelContext(probe)
        let photos: Int = try probeContext.fetchCount(FetchDescriptor<MediaItem>())
        XCTAssertGreaterThan(photos, 0)
    }

    /// Retitles one photo through a container of its own, saves, then lets
    /// the container go.
    private func saveOneChange(_ storeURL: URL) throws {
        let probe: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let probeContext = ModelContext(probe)
        var first = FetchDescriptor<MediaItem>()
        first.fetchLimit = 1
        let photo: MediaItem = try XCTUnwrap(probeContext.fetch(first).first)
        photo.title = "Synthetic snapshot spike, before the relaunch"
        try probeContext.save()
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

    private static func withoutSharedMemory(_ stamps: [String: FileStamp]) -> [String: FileStamp] {
        var kept: [String: FileStamp] = stamps
        for name in Array(kept.keys) where name.hasSuffix("-shm") { kept.removeValue(forKey: name) }
        return kept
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

    private static func rows(in transactions: [DefaultHistoryTransaction]) -> Set<PersistentIdentifier> {
        var rows: Set<PersistentIdentifier> = []
        for transaction in transactions {
            for change in transaction.changes {
                if let row = row(of: change) { rows.insert(row) }
            }
        }
        return rows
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

/// A photo record as a file would hold it, with its rows.
private struct StoredRecord: Codable {
    let row: PersistentIdentifier
    let placeRow: PersistentIdentifier?
    let relatedRows: Set<PersistentIdentifier>
    let fields: RowlessRecord

    init(row: PersistentIdentifier, record: PhotoRecord) {
        self.row = row
        placeRow = record.placeRow
        relatedRows = record.relatedRows
        fields = RowlessRecord(record)
    }
}

/// Every field of a photo record but its rows.
private struct RowlessRecord: Codable, Equatable {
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
}

extension RowlessRecord {
    init(_ record: PhotoRecord) {
        self.init(
            id: record.id, kindRaw: record.kindRaw, title: record.title, width: record.width, height: record.height,
            duration: record.duration, isScreenshot: record.isScreenshot, updatedAt: record.updatedAt, deletedAt: record.deletedAt,
            captureDate: record.captureDate, effectiveCaptureDate: record.effectiveCaptureDate, localDayKey: record.localDayKey,
            dateWasCorrected: record.dateWasCorrected, latitude: record.latitude, longitude: record.longitude, placeID: record.placeID,
            placeOverrideName: record.placeOverrideName, tripID: record.tripID, tripRelationID: record.tripRelationID,
            isFavorite: record.isFavorite, hasWrittenMemory: record.hasWrittenMemory, perceptualHash: record.perceptualHash,
            sourceRaw: record.sourceRaw, ownerAccountID: record.ownerAccountID, timeZoneIdentifier: record.timeZoneIdentifier,
            localTimeZoneOffsetMinutes: record.localTimeZoneOffsetMinutes, tagIDs: record.tagIDs
        )
    }
}

/// The same records a column at a time: each field one array.
private struct RecordColumns: Codable {
    var id: [String] = []
    var kindRaw: [String] = []
    var title: [String] = []
    var width: [Int] = []
    var height: [Int] = []
    var duration: [Double?] = []
    var isScreenshot: [Bool] = []
    var updatedAt: [Date] = []
    var deletedAt: [Date?] = []
    var captureDate: [Date?] = []
    var effectiveCaptureDate: [Date?] = []
    var localDayKey: [String?] = []
    var dateWasCorrected: [Bool] = []
    var latitude: [Double?] = []
    var longitude: [Double?] = []
    var placeID: [String?] = []
    var placeOverrideName: [String?] = []
    var tripID: [String?] = []
    var tripRelationID: [String?] = []
    var isFavorite: [Bool] = []
    var hasWrittenMemory: [Bool] = []
    var perceptualHash: [String?] = []
    var sourceRaw: [String] = []
    var ownerAccountID: [String?] = []
    var timeZoneIdentifier: [String?] = []
    var localTimeZoneOffsetMinutes: [Int?] = []
    var tagIDs: [[String]] = []

    init(_ records: [RowlessRecord]) {
        for record in records {
            id.append(record.id)
            kindRaw.append(record.kindRaw)
            title.append(record.title)
            width.append(record.width)
            height.append(record.height)
            duration.append(record.duration)
            isScreenshot.append(record.isScreenshot)
            updatedAt.append(record.updatedAt)
            deletedAt.append(record.deletedAt)
            captureDate.append(record.captureDate)
            effectiveCaptureDate.append(record.effectiveCaptureDate)
            localDayKey.append(record.localDayKey)
            dateWasCorrected.append(record.dateWasCorrected)
            latitude.append(record.latitude)
            longitude.append(record.longitude)
            placeID.append(record.placeID)
            placeOverrideName.append(record.placeOverrideName)
            tripID.append(record.tripID)
            tripRelationID.append(record.tripRelationID)
            isFavorite.append(record.isFavorite)
            hasWrittenMemory.append(record.hasWrittenMemory)
            perceptualHash.append(record.perceptualHash)
            sourceRaw.append(record.sourceRaw)
            ownerAccountID.append(record.ownerAccountID)
            timeZoneIdentifier.append(record.timeZoneIdentifier)
            localTimeZoneOffsetMinutes.append(record.localTimeZoneOffsetMinutes)
            tagIDs.append(record.tagIDs)
        }
    }

    func records() -> [RowlessRecord] {
        var result: [RowlessRecord] = []
        result.reserveCapacity(id.count)
        for index in id.indices {
            let record = RowlessRecord(
                id: id[index], kindRaw: kindRaw[index], title: title[index], width: width[index], height: height[index],
                duration: duration[index], isScreenshot: isScreenshot[index], updatedAt: updatedAt[index], deletedAt: deletedAt[index],
                captureDate: captureDate[index], effectiveCaptureDate: effectiveCaptureDate[index], localDayKey: localDayKey[index],
                dateWasCorrected: dateWasCorrected[index], latitude: latitude[index], longitude: longitude[index], placeID: placeID[index],
                placeOverrideName: placeOverrideName[index], tripID: tripID[index], tripRelationID: tripRelationID[index],
                isFavorite: isFavorite[index], hasWrittenMemory: hasWrittenMemory[index], perceptualHash: perceptualHash[index],
                sourceRaw: sourceRaw[index], ownerAccountID: ownerAccountID[index], timeZoneIdentifier: timeZoneIdentifier[index],
                localTimeZoneOffsetMinutes: localTimeZoneOffsetMinutes[index], tagIDs: tagIDs[index]
            )
            result.append(record)
        }
        return result
    }
}
