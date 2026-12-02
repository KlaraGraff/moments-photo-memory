import SQLite3
import SwiftData
import XCTest
@testable import Moments

/// Schema V11 adds database indexes (`#Index`) on the ID columns and the
/// columns the app filters by. These tests read the SQLite file itself, so
/// they prove the indexes really exist on disk, both in a new store and in a
/// V10 store with data that was upgraded. Temp folders and synthetic IDs only.
@MainActor
final class StoreIndexTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "moments-index-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var storeURL: URL { folder.appending(path: "Moments.store") }

    /// Every table and column that V11 indexes. Core Data names a table `Z`
    /// plus the entity name and a column `Z` plus the property name, upper case.
    private static let expected: [String: [String]] = [
        "ZMEDIAITEM": ["ZID", "ZDELETEDAT", "ZTRIPID", "ZLOCALDAYKEY"],
        "ZMEMORY": ["ZID", "ZMEDIAID"],
        "ZMEMORYREVISION": ["ZID"],
        "ZPLACE": ["ZID"],
        "ZPLACEOVERRIDE": ["ZID", "ZMEDIAID"],
        "ZTRIP": ["ZID"],
        "ZTAG": ["ZID"],
        "ZMEDIATAG": ["ZID", "ZMEDIAID"],
        "ZFAVORITE": ["ZID", "ZMEDIAID"],
        "ZUSERGROUP": ["ZID", "ZKINDRAW"],
        "ZUSERGROUPITEM": ["ZID", "ZGROUPID", "ZMEDIAID"],
        "ZFACEOBSERVATION": ["ZID", "ZMEDIAID", "ZPERSONID"]
    ]

    func testNewStoreHasEveryIndex() throws {
        do {
            let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
            container.mainContext.insert(MediaItem(id: "synthetic-new-photo"))
            try container.mainContext.save()
        }
        let indexed: [String: Set<String>] = try Self.indexedColumns(in: storeURL)
        for (table, columns) in Self.expected {
            for column in columns {
                XCTAssertTrue(indexed[table, default: []].contains(column), "\(table).\(column) has no index in a new store")
            }
        }
    }

    /// The upgrade test the data-compatibility rule asks for: a V10 store with
    /// data in every indexed table opens with V11, keeps every row and
    /// relationship, and comes out with the indexes built.
    func testV10StoreWithDataUpgradesAndGetsIndexes() throws {
        do {
            let old: ModelContainer = try MomentsPersistence.makeV10Container(url: storeURL)
            let context: ModelContext = old.mainContext
            let place = SchemaV10.Place(id: "synthetic-place", name: "Synthetic place", latitude: 0.01, longitude: 0.02)
            let trip = SchemaV10.Trip(id: "synthetic-trip", name: "Synthetic trip")
            let kept = SchemaV10.MediaItem(id: "synthetic-photo-1", title: "Synthetic one", tripID: "synthetic-trip", place: place, trip: trip, localDayKey: "2001-01-01")
            let deleted = SchemaV10.MediaItem(id: "synthetic-photo-2", title: "Synthetic two")
            deleted.deletedAt = Date(timeIntervalSince1970: 1_000)
            context.insert(place)
            context.insert(trip)
            context.insert(kept)
            context.insert(deleted)
            let memory = SchemaV10.Memory(id: "synthetic-memory", text: "synthetic memory", mediaItem: kept)
            context.insert(memory)
            context.insert(SchemaV10.MemoryRevision(id: "synthetic-revision", text: "earlier text", baseRevision: 1, memory: memory))
            context.insert(SchemaV10.PlaceOverride(mediaID: "synthetic-photo-1", nameOverride: "Synthetic override", mediaItem: kept))
            let tag = SchemaV10.Tag(id: "synthetic-tag", displayName: "Synthetic tag")
            context.insert(tag)
            context.insert(SchemaV10.MediaTag(id: "synthetic-photo-1:synthetic-tag", mediaItem: kept, tag: tag))
            context.insert(SchemaV10.Favorite(isFavorite: true, mediaItem: kept))
            context.insert(SchemaV10.UserGroup(id: "synthetic-chapter", name: "Synthetic chapter", kind: .chapter))
            context.insert(SchemaV10.UserGroupItem(id: "synthetic-membership", groupID: "synthetic-chapter", mediaID: "synthetic-photo-1"))
            context.insert(Person(id: "synthetic-person", name: "Synthetic person"))
            context.insert(SchemaV10.FaceObservation(id: "synthetic-face", mediaID: "synthetic-photo-1", rect: (0.1, 0.1, 0.2, 0.2), embedding: Data([1, 2, 3]), cropData: Data([4]), quality: 0.9, personID: "synthetic-person"))
            context.insert(LocalDecision(key: "synthetic.v10.key", value: Data([10])))
            context.insert(Comment(memoryID: "synthetic-memory", text: "synthetic comment"))
            try context.save()
        }
        let before: [String: Set<String>] = try Self.indexedColumns(in: storeURL)
        XCTAssertFalse(before["ZMEDIAITEM", default: []].contains("ZID"), "a V10 store has no ID index, otherwise this test proves nothing")
        XCTAssertFalse(before["ZFACEOBSERVATION", default: []].contains("ZMEDIAID"))

        do {
            let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
            let context: ModelContext = container.mainContext
            let items: [MediaItem] = try context.fetch(FetchDescriptor<MediaItem>(sortBy: [SortDescriptor(\.id)]))
            XCTAssertEqual(items.map(\.id), ["synthetic-photo-1", "synthetic-photo-2"])
            let kept: MediaItem = items[0]
            XCTAssertEqual(kept.place?.id, "synthetic-place")
            XCTAssertEqual(kept.trip?.id, "synthetic-trip")
            XCTAssertEqual(kept.memories.map(\.text), ["synthetic memory"])
            XCTAssertEqual(kept.memories.first?.revisions.map(\.text), ["earlier text"])
            XCTAssertEqual(kept.tags.map(\.displayName), ["Synthetic tag"])
            XCTAssertTrue(kept.isFavorite)
            XCTAssertEqual(kept.placeOverrideName, "Synthetic override")
            XCTAssertEqual(kept.localDayKey, "2001-01-01")
            XCTAssertEqual(items[1].deletedAt, Date(timeIntervalSince1970: 1_000))

            // The lookups the indexes serve still find the right rows.
            let id = "synthetic-photo-2"
            let byID: [MediaItem] = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id }))
            XCTAssertEqual(byID.map(\.title), ["Synthetic two"])
            let gone: [MediaItem] = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.deletedAt != nil }))
            XCTAssertEqual(gone.map(\.id), ["synthetic-photo-2"])
            let mediaID = "synthetic-photo-1"
            let faces: [FaceObservation] = try context.fetch(FetchDescriptor<FaceObservation>(predicate: #Predicate { $0.mediaID == mediaID }))
            XCTAssertEqual(faces.map(\.personID), ["synthetic-person"])
            let groupID = "synthetic-chapter"
            let members: [UserGroupItem] = try context.fetch(FetchDescriptor<UserGroupItem>(predicate: #Predicate { $0.groupID == groupID }))
            XCTAssertEqual(members.map(\.mediaID), ["synthetic-photo-1"])
            let chapters: [UserGroup] = try context.fetch(FetchDescriptor<UserGroup>(predicate: #Predicate { $0.kindRaw == "chapter" }))
            XCTAssertEqual(chapters.map(\.id), ["synthetic-chapter"])
            let decisions: [LocalDecision] = try context.fetch(FetchDescriptor<LocalDecision>())
            XCTAssertEqual(decisions.map(\.key), ["synthetic.v10.key"])
            let comments: [Comment] = try context.fetch(FetchDescriptor<Comment>())
            XCTAssertEqual(comments.map(\.text), ["synthetic comment"])

            // And the upgraded store takes new rows.
            context.insert(MediaItem(id: "synthetic-photo-3"))
            XCTAssertNoThrow(try context.save())
        }

        let after: [String: Set<String>] = try Self.indexedColumns(in: storeURL)
        for (table, columns) in Self.expected {
            for column in columns {
                XCTAssertTrue(after[table, default: []].contains(column), "\(table).\(column) has no index after upgrading a V10 store")
            }
        }
        // SQLite really uses the index for a lookup by ID instead of scanning the table.
        let plan: String = try Self.queryPlan("SELECT Z_PK FROM ZMEDIAITEM WHERE ZID = 'synthetic-photo-1'", in: storeURL)
        XCTAssertTrue(plan.contains("INDEX"), "lookup by ID does not use an index: \(plan)")
        XCTAssertFalse(plan.contains("SCAN ZMEDIAITEM"), "lookup by ID still scans the table: \(plan)")
    }

    /// The leading column of every index in the store, per table, read from
    /// the file with a separate read-only connection (which also sees what is
    /// still in the write-ahead log).
    private static func indexedColumns(in url: URL) throws -> [String: Set<String>] {
        let database: OpaquePointer = try open(url)
        defer { sqlite3_close(database) }
        let indexes: [[String]] = try rows("SELECT tbl_name, name FROM sqlite_master WHERE type = 'index'", in: database)
        var result: [String: Set<String>] = [:]
        for index in indexes {
            let table: String = index[0]
            let name: String = index[1].replacingOccurrences(of: "\"", with: "\"\"")
            // index_info columns: seqno, cid, name. The leading column is what a lookup can use.
            let columns: [[String]] = try rows("PRAGMA index_info(\"\(name)\")", in: database)
            if let leading = columns.first(where: { $0[0] == "0" }) {
                result[table.uppercased(), default: []].insert(leading[2].uppercased())
            }
        }
        return result
    }

    private static func queryPlan(_ sql: String, in url: URL) throws -> String {
        let database: OpaquePointer = try open(url)
        defer { sqlite3_close(database) }
        let plan: [[String]] = try rows("EXPLAIN QUERY PLAN " + sql, in: database)
        let details: [String] = plan.map { $0.last ?? "" }
        return details.joined(separator: " | ")
    }

    private static func open(_ url: URL) throws -> OpaquePointer {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else {
            sqlite3_close(database)
            throw CocoaError(.fileReadUnknown)
        }
        sqlite3_busy_timeout(database, 2_000)
        return database
    }

    private static func rows(_ sql: String, in database: OpaquePointer) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(database))
            sqlite3_finalize(statement)
            throw NSError(domain: "StoreIndexTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        defer { sqlite3_finalize(statement) }
        var result: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let count: Int32 = sqlite3_column_count(statement)
            var row: [String] = []
            for column in 0..<count {
                let text: UnsafePointer<UInt8>? = sqlite3_column_text(statement, column)
                row.append(text.map { String(cString: $0) } ?? "")
            }
            result.append(row)
        }
        return result
    }
}
