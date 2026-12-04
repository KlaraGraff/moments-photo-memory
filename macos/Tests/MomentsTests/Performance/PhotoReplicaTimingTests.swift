import Darwin
import Foundation
import QuartzCore
import SwiftData
import XCTest
@testable import Moments

/// The photo replica (2-0) against the old way, on one machine and one
/// synthetic library: how long the search spends on the main thread reading
/// every photo from the models and from the replica's records, how long the
/// replica's background read takes and what its records hold in memory, how long a
/// save takes to reach the records, and that both ways give the search the
/// same fields and the same answers.
///
/// Only when asked: `MOMENTS_REPLICA_TIMING_COUNT=<photos>` (xcodebuild passes
/// `TEST_RUNNER_MOMENTS_REPLICA_TIMING_COUNT` through), as the manual macOS
/// run's `replica_timing_count` does. Everything is generated and lives in a
/// temporary folder; the user's store is never touched.
@MainActor
final class PhotoReplicaTimingTests: XCTestCase {
    private var lines: [String] = []
    private var wasEnabled: Bool = false

    override func setUp() async throws {
        wasEnabled = PhotoReplica.isEnabled
        LibrarySearchIndex.reset()
    }

    override func tearDown() async throws {
        PhotoReplica.isEnabled = wasEnabled
        LibrarySearchIndex.reset()
    }

    func testReplicaAgainstModelsOnASyntheticLibrary() async throws {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        guard let count = Int(environment["MOMENTS_REPLICA_TIMING_COUNT"] ?? ""), count > 0 else {
            throw XCTSkip("Set MOMENTS_REPLICA_TIMING_COUNT to time the photo replica")
        }
        let folder: URL = FileManager.default.temporaryDirectory.appending(path: "moments-replica-timing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeURL: URL = folder.appending(path: "Moments.store")
        let buildStarted: CFTimeInterval = CACurrentMediaTime()
        let built: String = try await Self.makeLibrary(count: count, at: storeURL)
        lines.append(String(format: "library: %@ (made in %.0f s)", built, CACurrentMediaTime() - buildStarted))
        lines.append("record size: \(MemoryLayout<PhotoRecord>.stride) bytes a photo, \(MemoryLayout<FaceRecord>.stride) a face, before their strings and arrays")

        let queries: [String] = try Self.queries(storeURL: storeURL)
        let old: Answers = try await measureOldWay(storeURL: storeURL, queries: queries)
        let new: Answers = try await measureNewWay(storeURL: storeURL, queries: queries)
        XCTAssertEqual(old.count, new.count, "both ways see the same photos")
        for query in queries {
            XCTAssertEqual(old.matches[query], new.matches[query], "\"\(query)\" finds the same photos both ways")
            let found: Int = new.matches[query]?.count ?? -1
            lines.append("same answer both ways for \"\(query)\": \(old.matches[query] == new.matches[query] ? "yes" : "NO") (\(found) photos)")
        }

        let report: String = (["REPLICA-TIMING-BEGIN (\(count) photos; milliseconds unless marked)"] + lines + ["REPLICA-TIMING-END"]).joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: The old way

    private struct Answers {
        var count: Int
        var matches: [String: Set<String>]
    }

    /// The search reads every photo from its model on the main thread: the
    /// first time (the models' relations not loaded yet) and again (loaded).
    private func measureOldWay(storeURL: URL, queries: [String]) async throws -> Answers {
        PhotoReplica.isEnabled = false
        LibrarySearchIndex.reset()
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let context: ModelContext = container.mainContext
        let store = LibraryStore()
        store.start(context: context)
        XCTAssertFalse(store.photoReplica.isReady, "the old way runs without the replica")
        let photos: Int = store.itemIDs.count

        // The Library's grouping facts, before the search loads the models'
        // relations.
        let factsFirst: Double = timeFacts(store: store, fromRecords: false)
        var factsAgain: [Double] = []
        for _ in 0..<3 { factsAgain.append(timeFacts(store: store, fromRecords: false)) }
        lines.append(String(format: "old: Library grouping facts for every photo from its model on the main thread, first time | %.0f (%.1f µs a photo)", factsFirst, factsFirst * 1_000 / Double(max(photos, 1))))
        lines.append(String(format: "old: the same again, relations loaded (median of 3) | %.0f (%@)", Self.median(factsAgain), Self.list(factsAgain)))

        let first: Double = timeSearchRead(store: store, context: context)
        var again: [Double] = []
        for _ in 0..<3 { again.append(timeSearchRead(store: store, context: context)) }
        XCTAssertEqual(LibrarySearchIndex.photosFromReplica, 0)
        lines.append(String(format: "old: search reads every photo from its model on the main thread, first time | %.0f (%.1f µs a photo)", first, first * 1_000 / Double(max(photos, 1))))
        lines.append(String(format: "old: the same again, relations loaded (median of 3) | %.0f (%@)", Self.median(again), Self.list(again)))

        var matches: [String: Set<String>] = [:]
        for query in queries {
            matches[query] = LibrarySearchIndex.matchingIDs(query: query, store: store, people: [], personIndex: [:], context: context, calendar: Self.calendar) ?? []
        }
        LibrarySearchIndex.reset()
        withExtendedLifetime(container) {}
        return Answers(count: photos, matches: matches)
    }

    // MARK: The new way

    private func measureNewWay(storeURL: URL, queries: [String]) async throws -> Answers {
        PhotoReplica.isEnabled = true
        LibrarySearchIndex.reset()
        let idle: Double = await idleLongestGap(seconds: 1)
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let context: ModelContext = container.mainContext
        let store = LibraryStore()
        let started: CFTimeInterval = CACurrentMediaTime()
        store.start(context: context)
        let startOnMain: Double = (CACurrentMediaTime() - started) * 1_000
        let replica: PhotoReplica = store.photoReplica
        let firstRead: Wait = await waitTicking(timeout: 600) { () -> Bool in replica.isCurrent }
        XCTAssertTrue(firstRead.met, "the replica's first full read never came in")
        let photos: Int = store.itemIDs.count
        lines.append(String(format: "new: store start on the main thread (as before, the replica only starts its read) | %.0f", startOnMain))
        lines.append(String(format: "new: replica's first full read, off the main thread, start to records in | %.0f (%.1f µs a photo)", firstRead.seconds * 1_000, firstRead.seconds * 1e6 / Double(max(photos, 1))))
        lines.append(String(format: "new: longest main-thread gap while it read (idle baseline %.0f) | %.0f", idle * 1_000, firstRead.longestGap * 1_000))
        if let tables = replica.snapshot()?.tables {
            lines.append("new: records read | \(tables.recordByRow.count) photos, \(tables.memoryByRow.count) memories, \(tables.faceByRow.count) faces")
        }

        // Both ways give the search the same fields for every photo.
        var mismatches: [String] = []
        var missing = 0
        for photo in store.items {
            guard let record = replica.record(for: photo.id), let names = replica.placeNames(of: record) else {
                missing += 1
                continue
            }
            if !LibrarySearchIndex.fieldsMatch(photo, record, names: names, calendar: Self.calendar) { mismatches.append(photo.id) }
        }
        XCTAssertEqual(missing, 0, "every live photo has a current record")
        XCTAssertEqual(mismatches.count, 0, "records give the search what the models give: \(mismatches.prefix(5))")
        lines.append("new: records that give the search other fields than the model | \(mismatches.count) of \(store.items.count) (\(missing) without a record)")

        // The search reads every photo from the records.
        LibrarySearchIndex.reset()
        let first: Double = timeSearchRead(store: store, context: context)
        XCTAssertEqual(LibrarySearchIndex.photosFromReplica, LibrarySearchIndex.photosRead, "every photo came from the replica")
        var again: [Double] = []
        for _ in 0..<3 { again.append(timeSearchRead(store: store, context: context)) }
        lines.append(String(format: "new: search reads every photo from the records on the main thread, first time | %.0f (%.1f µs a photo)", first, first * 1_000 / Double(max(photos, 1))))
        lines.append(String(format: "new: the same again (median of 3) | %.0f (%@)", Self.median(again), Self.list(again)))

        // The Library's grouping facts from the records.
        let factsFirst: Double = timeFacts(store: store, fromRecords: true)
        var factsAgain: [Double] = []
        for _ in 0..<3 { factsAgain.append(timeFacts(store: store, fromRecords: true)) }
        lines.append(String(format: "new: Library grouping facts for every photo from the records on the main thread, first time | %.0f (%.1f µs a photo)", factsFirst, factsFirst * 1_000 / Double(max(photos, 1))))
        lines.append(String(format: "new: the same again (median of 3) | %.0f (%@)", Self.median(factsAgain), Self.list(factsAgain)))

        // Answered before the saves below change anything.
        var matches: [String: Set<String>] = [:]
        for query in queries {
            matches[query] = LibrarySearchIndex.matchingIDs(query: query, store: store, people: [], personIndex: [:], context: context, calendar: Self.calendar) ?? []
        }
        XCTAssertEqual(LibrarySearchIndex.photosFromReplica, LibrarySearchIndex.photosRead)

        try await timeSaves(store: store, context: context)
        LibrarySearchIndex.reset()
        await measureReplicaMemory(container: container, photos: photos)
        withExtendedLifetime(container) {}
        return Answers(count: photos, matches: matches)
    }

    /// What a replica holds: a second one, read from the same store, as the
    /// bytes malloc has in use before it, at its read's peak, once its
    /// records are in, and after it is let go. (The process's footprint
    /// keeps pages malloc has freed, so it says little about one structure.)
    private func measureReplicaMemory(container: ModelContainer, photos: Int) async {
        try? await Task.sleep(for: .seconds(2))
        let before: Double = Self.mallocInUseMB()
        let footprintBefore: Double = Self.footprintMB()
        var extra: PhotoReplica? = PhotoReplica()
        extra?.start(container: container)
        var peak: Double = before
        var lastSample: CFTimeInterval = 0
        let read: Wait = await waitTicking(timeout: 600, sample: { () -> Void in
            let now: CFTimeInterval = CACurrentMediaTime()
            guard now - lastSample >= 0.05 else { return }
            lastSample = now
            peak = max(peak, Self.mallocInUseMB())
        }) { () -> Bool in extra?.isCurrent ?? false }
        XCTAssertTrue(read.met, "the second replica's read never came in")
        try? await Task.sleep(for: .seconds(2))
        let held: Double = Self.mallocInUseMB()
        let footprintHeld: Double = Self.footprintMB()
        extra = nil
        try? await Task.sleep(for: .seconds(2))
        let after: Double = Self.mallocInUseMB()
        let own: Double = held - after
        lines.append(String(format: "memory: what the replica's records hold (in use while it is kept, less after it is let go) | %.1f MB (%.0f bytes a photo)", own, own * 1_048_576 / Double(max(photos, 1))))
        lines.append(String(format: "memory: in use above before it, at its read's peak | +%.0f MB; once read | +%.0f MB; after it is let go | %+.0f MB", peak - before, held - before, after - before))
        // The footprint counts pages the system has not taken back yet, so it
        // can fall while the replica reads (the store's own pages go).
        lines.append(String(format: "memory: process footprint once read, above before it | %+.0f MB", footprintHeld - footprintBefore))
    }

    /// From a save to the records being current again.
    private func timeSaves(store: LibraryStore, context: ModelContext) async throws {
        let replica: PhotoReplica = store.photoReplica
        let items: [MediaItem] = store.items
        guard items.count > 2_000 else { return }

        // One photo's date corrected, ten times.
        var single: [Double] = []
        var singleGaps: [Double] = []
        var singleSwaps: [Double] = []
        for index in 0..<10 {
            let photo: MediaItem = items[(index * 997) % items.count]
            let corrected: Date = Date(timeIntervalSince1970: 946_684_800 + Double(index) * 86_400)
            let from: Int = replica.rowsRead
            photo.userCorrectedCaptureDateUTC = corrected
            try context.save()
            let id: String = photo.id
            let wait: Wait = await waitTicking(timeout: 30) { () -> Bool in
                replica.rowsRead != from && replica.isCurrent && replica.record(for: id)?.effectiveCaptureDate == corrected
            }
            XCTAssertTrue(wait.met, "a corrected date reached the records")
            single.append(wait.seconds * 1_000)
            singleGaps.append(wait.longestGap * 1_000)
            singleSwaps.append(replica.lastSwapInSeconds * 1_000)
        }
        lines.append(String(format: "save to records: one photo's date (median of 10) | %.1f (max %.1f; longest main gap %.0f; swap-in on the main thread %.2f, max %.2f)", Self.median(single), single.max() ?? 0, singleGaps.max() ?? 0, Self.median(singleSwaps), singleSwaps.max() ?? 0))

        // The same while a page still holds a snapshot (as one building from
        // it would): the tables are copied before they are patched.
        var whileHeld: [Double] = []
        var whileHeldGaps: [Double] = []
        var whileHeldSwaps: [Double] = []
        for index in 0..<5 {
            let photo: MediaItem = items[(index * 991 + 13) % items.count]
            let corrected: Date = Date(timeIntervalSince1970: 978_307_200 + Double(index) * 86_400)
            let snapshot: ReplicaSnapshot? = replica.snapshot()
            XCTAssertNotNil(snapshot, "the records are current before the save")
            let from: Int = replica.rowsRead
            photo.userCorrectedCaptureDateUTC = corrected
            try context.save()
            let id: String = photo.id
            let wait: Wait = await waitTicking(timeout: 30) { () -> Bool in
                replica.rowsRead != from && replica.isCurrent && replica.record(for: id)?.effectiveCaptureDate == corrected
            }
            XCTAssertTrue(wait.met, "a corrected date reached the records while a snapshot was held")
            whileHeld.append(wait.seconds * 1_000)
            whileHeldGaps.append(wait.longestGap * 1_000)
            whileHeldSwaps.append(replica.lastSwapInSeconds * 1_000)
            withExtendedLifetime(snapshot) {}
        }
        let heldLabel: String = "save to records: one photo's date while a page holds a snapshot (median of 5)"
        lines.append(String(format: "%@ | %.1f (max %.1f; longest main gap %.0f; swap-in on the main thread %.2f, max %.2f)", heldLabel, Self.median(whileHeld), whileHeld.max() ?? 0, whileHeldGaps.max() ?? 0, Self.median(whileHeldSwaps), whileHeldSwaps.max() ?? 0))

        // 500 photos moved to another chapter at once, three times.
        let tripID: String = "replica-timing-trip"
        var batch: [Double] = []
        for round in 0..<3 {
            let moved: [MediaItem] = Array(items[(round * 500 + 100)..<(round * 500 + 600)])
            let from: Int = replica.rowsRead
            for photo in moved { photo.tripID = tripID + "-\(round)" }
            try context.save()
            let lastID: String = moved[moved.count - 1].id
            let wanted: String = tripID + "-\(round)"
            let wait: Wait = await waitTicking(timeout: 60) { () -> Bool in
                replica.rowsRead != from && replica.isCurrent && replica.record(for: lastID)?.tripID == wanted
            }
            XCTAssertTrue(wait.met, "500 moved photos reached the records")
            batch.append(wait.seconds * 1_000)
        }
        lines.append(String(format: "save to records: 500 photos to another chapter (median of 3) | %.0f (%@)", Self.median(batch), Self.list(batch)))

        // A place renamed reaches every photo under it: the busiest spot, and
        // the busiest city (its spots' and areas' photos too).
        var photosUnder: [PersistentIdentifier: Int] = [:]
        var placeByRow: [PersistentIdentifier: Place] = [:]
        for photo in items {
            var current: Place? = photo.place
            var depth = 0
            while let place = current, depth < 5 {
                photosUnder[place.persistentModelID, default: 0] += 1
                placeByRow[place.persistentModelID] = place
                current = place.parent
                depth += 1
            }
        }
        for kind in [PlaceKind.spot, PlaceKind.city] {
            let ofKind: [(row: PersistentIdentifier, photos: Int)] = photosUnder
                .filter { (entry: (key: PersistentIdentifier, value: Int)) -> Bool in placeByRow[entry.key]?.kind == kind }
                .map { (entry: (key: PersistentIdentifier, value: Int)) -> (row: PersistentIdentifier, photos: Int) in (row: entry.key, photos: entry.value) }
            guard let biggest = ofKind.max(by: { (a: (row: PersistentIdentifier, photos: Int), b: (row: PersistentIdentifier, photos: Int)) -> Bool in a.photos < b.photos }),
                  let place = placeByRow[biggest.row] else { continue }
            var renames: [Double] = []
            var gaps: [Double] = []
            for round in 0..<3 {
                // The place table is read again; no photo is.
                let from: Int = replica.rowsRead
                let wanted: String = "Synthetic Renamed \(kind.rawValue) \(round)"
                let placeID: String = place.id
                place.name = wanted
                try context.save()
                let wait: Wait = await waitTicking(timeout: 300) { () -> Bool in
                    replica.isCurrent && replica.places()?[placeID]?.name == wanted
                }
                XCTAssertTrue(wait.met, "a renamed place reached the place table")
                XCTAssertEqual(replica.rowsRead, from, "no photo was read again")
                renames.append(wait.seconds * 1_000)
                gaps.append(wait.longestGap * 1_000)
            }
            let label: String = "save to tables: a \(kind.rawValue) with \(biggest.photos) photos under it renamed (median of 3)"
            lines.append(String(format: "%@ | %.0f (%@; longest main gap %.0f)", label, Self.median(renames), Self.list(renames), gaps.max() ?? 0))
        }

        // The small tables: how big they are, and a chapter renamed (the
        // whole chapter table read again).
        let placeCount: Int = replica.places()?.count ?? -1
        let tripCount: Int = replica.trips()?.count ?? -1
        let tagCount: Int = replica.tags()?.count ?? -1
        lines.append("small tables: \(placeCount) places, \(tripCount) chapters, \(tagCount) tags")
        if let trip = try context.fetch(FetchDescriptor<Trip>()).first {
            var chapterRenames: [Double] = []
            var chapterGaps: [Double] = []
            let id: String = trip.id
            for round in 0..<5 {
                let wanted: String = "Synthetic Renamed Chapter \(round)"
                trip.overrideName = wanted
                try context.save()
                let wait: Wait = await waitTicking(timeout: 30) { () -> Bool in
                    replica.isCurrent && replica.trips()?[id]?.effectiveName == wanted
                }
                XCTAssertTrue(wait.met, "a renamed chapter reached the chapter table")
                chapterRenames.append(wait.seconds * 1_000)
                chapterGaps.append(wait.longestGap * 1_000)
            }
            let label: String = "save to tables: a chapter renamed (median of 5)"
            lines.append(String(format: "%@ | %.1f (%@; longest main gap %.0f)", label, Self.median(chapterRenames), Self.list(chapterRenames), chapterGaps.max() ?? 0))
        }

        // A save that cannot say what it touched: everything read again.
        var full: [Double] = []
        var fullGaps: [Double] = []
        for _ in 0..<3 {
            let from: Int = replica.fullReads
            replica.noteUnknownSave()
            let wait: Wait = await waitTicking(timeout: 600) { () -> Bool in replica.fullReads != from && replica.isCurrent }
            XCTAssertTrue(wait.met, "a full read again came in")
            full.append(wait.seconds * 1_000)
            fullGaps.append(wait.longestGap * 1_000)
        }
        lines.append(String(format: "save to records: everything read again (median of 3) | %.0f (%@; longest main gap %.0f)", Self.median(full), Self.list(full), fullGaps.max() ?? 0))
    }

    // MARK: Helpers

    /// Milliseconds the main thread spends making the Library's grouping
    /// facts for every live photo, from its model or from its record (the
    /// two ways `LibraryPhotoFactsCache` reads a photo).
    private func timeFacts(store: LibraryStore, fromRecords: Bool) -> Double {
        let formatter: DateFormatter = LibraryRegroupEngine.makeMonthFormatter()
        let replica: PhotoReplica = store.photoReplica
        var made = 0
        let started: CFTimeInterval = CACurrentMediaTime()
        for item in store.items {
            let facts: LibraryPhotoFacts?
            if fromRecords {
                facts = replica.record(at: item.persistentModelID).map { (record: PhotoRecord) -> LibraryPhotoFacts in
                    LibraryPhotoFacts(record: record, monthFormatter: formatter)
                }
            } else {
                facts = LibraryPhotoFacts(item: item, monthFormatter: formatter)
            }
            if facts != nil { made += 1 }
        }
        let seconds: Double = CACurrentMediaTime() - started
        XCTAssertEqual(made, store.items.count, "facts for every photo")
        return seconds * 1_000
    }

    /// Milliseconds the main thread spends reading every photo into a new
    /// search index (the work the index does in 25 ms slices).
    private func timeSearchRead(store: LibraryStore, context: ModelContext) -> Double {
        LibrarySearchIndex.reset()
        LibrarySearchIndex.prepareWithoutReading(store: store, context: context, calendar: Self.calendar)
        let started: CFTimeInterval = CACurrentMediaTime()
        LibrarySearchIndex.finishReading()
        let elapsed: Double = (CACurrentMediaTime() - started) * 1_000
        XCTAssertTrue(LibrarySearchIndex.isReady)
        return elapsed
    }

    private struct Wait {
        var seconds: Double
        var longestGap: Double
        var met: Bool
    }

    /// Waits for `condition`, letting the main thread run a tick every
    /// millisecond; the longest gap between ticks is the longest the main
    /// thread was held meanwhile (plus the tick).
    private func waitTicking(timeout: TimeInterval, sample: (() -> Void)? = nil, _ condition: () -> Bool) async -> Wait {
        let started: CFTimeInterval = CACurrentMediaTime()
        var last: CFTimeInterval = started
        var longest: CFTimeInterval = 0
        while !condition() {
            sample?()
            if CACurrentMediaTime() - started > timeout {
                return Wait(seconds: CACurrentMediaTime() - started, longestGap: longest, met: false)
            }
            try? await Task.sleep(for: .milliseconds(1))
            let now: CFTimeInterval = CACurrentMediaTime()
            longest = max(longest, now - last)
            last = now
        }
        return Wait(seconds: CACurrentMediaTime() - started, longestGap: longest, met: true)
    }

    private func idleLongestGap(seconds: Double) async -> Double {
        let started: CFTimeInterval = CACurrentMediaTime()
        let wait: Wait = await waitTicking(timeout: seconds + 1) { () -> Bool in CACurrentMediaTime() - started >= seconds }
        return wait.longestGap
    }

    private static var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted: [Double] = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func list(_ values: [Double]) -> String {
        values.map { (value: Double) -> String in String(format: "%.0f", value) }.joined(separator: ", ")
    }

    /// The bytes every malloc zone has handed out and not had back, in MB.
    private static func mallocInUseMB() -> Double {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Double(stats.size_in_use) / 1_048_576
    }

    /// The memory macOS charges the process for, in MB.
    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { (pointer: UnsafeMutablePointer<task_vm_info_data_t>) -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { (raw: UnsafeMutablePointer<integer_t>) -> kern_return_t in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// Searches made from the library's own place names and dates: the two
    /// place names most photos carry, a year and a month.
    private static func queries(storeURL: URL) throws -> [String] {
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<MediaItem>()
        descriptor.relationshipKeyPathsForPrefetching = [\.place, \.placeOverrides]
        let items: [MediaItem] = try context.fetch(descriptor)
        var counts: [String: Int] = [:]
        for item in items {
            if let name = item.effectivePlaceName { counts[name, default: 0] += 1 }
        }
        let sorted: [(key: String, value: Int)] = counts.sorted { (a: (key: String, value: Int), b: (key: String, value: Int)) -> Bool in
            a.value != b.value ? a.value > b.value : a.key < b.key
        }
        var queries: [String] = sorted.prefix(2).map { (entry: (key: String, value: Int)) -> String in entry.key }
        queries += ["2022", "May 2023"]
        return queries
    }

    /// Also used by `ReplicaSnapshotTimingTests`.
    static func makeLibrary(count: Int, at storeURL: URL) async throws -> String {
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        typealias Shape = (assets: [PhotosAssetDescriptor], lookalikes: [String: String])
        let shape: Shape = await Task.detached { () -> Shape in
            SyntheticLibraryShape(count: count).make()
        }.value
        let importer = PhotosImporter(
            source: SyntheticPhotosSource(assets: shape.assets, lookalikes: shape.lookalikes),
            geocoder: SyntheticGeocoder(),
            geocodeCache: ImportGeocodeCache(fileURL: nil)
        )
        let summary: ImportSummary = try await importer.importPhotos(selection: .all, container: container)
        let traces: String = try await Task.detached(priority: .utility) { () throws -> String in
            try StressLibrary.addUseTraces(container: container)
        }.value
        return "imported \(summary.importedCount), \(traces)"
    }
}
