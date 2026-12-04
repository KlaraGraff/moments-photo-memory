import Foundation
import MomentsCore
import QuartzCore
import SwiftData
import XCTest
@testable import Moments

/// The Library's first grid, its filter menus, the date picker's days and
/// the ids the other pages narrow to, timed on the main thread the old way
/// (every photo's model, photo replica off) and the new way (the photo
/// replica's records), on one machine and one synthetic library, with a
/// check that both ways give the same answer.
///
/// Only when asked: `MOMENTS_REPLICA_TIMING_COUNT=<photos>`, as the manual
/// macOS run's `replica_timing_count` does. Everything is generated and
/// lives in a temporary folder; the user's store is never touched.
@MainActor
final class LibraryFiltersTimingTests: XCTestCase {
    private var lines: [String] = []
    private var wasEnabled: Bool = false

    override func setUp() async throws {
        wasEnabled = PhotoReplica.isEnabled
        LibraryFilterOptionsCache.resetForTests()
    }

    override func tearDown() async throws {
        PhotoReplica.isEnabled = wasEnabled
        LibraryFilterOptionsCache.resetForTests()
    }

    /// What each way answers, compared at the end.
    private struct Answers {
        var grid: [[String]] = []
        var options = LibraryFilterOptionSet()
        var days: Set<Date> = []
        var published: Set<String> = []
    }

    func testLibraryFiltersFromRecordsAgainstModels() async throws {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        guard let count = Int(environment["MOMENTS_REPLICA_TIMING_COUNT"] ?? ""), count > 0 else {
            throw XCTSkip("Set MOMENTS_REPLICA_TIMING_COUNT to time the Library's filters")
        }
        let folder: URL = FileManager.default.temporaryDirectory.appending(path: "moments-filters-timing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeURL: URL = folder.appending(path: "Moments.store")
        let built: Int = try await Self.makeLibrary(count: count, at: storeURL)
        lines.append("library: \(built) photos")

        let old: Answers = try await measure(storeURL: storeURL, replica: false)
        let new: Answers = try await measure(storeURL: storeURL, replica: true)
        XCTAssertEqual(old.grid, new.grid, "the first grid is the same both ways")
        XCTAssertEqual(old.options, new.options, "the filter menus are the same both ways")
        XCTAssertEqual(old.days, new.days, "the date picker's days are the same both ways")
        XCTAssertEqual(old.published, new.published, "the other pages narrow to the same photos both ways")
        lines.append("same answers both ways: grid \(old.grid == new.grid ? "yes" : "NO"), menus \(old.options == new.options ? "yes" : "NO"), days \(old.days == new.days ? "yes" : "NO"), other pages \(old.published == new.published ? "yes" : "NO") (\(new.published.count) photos)")

        let report: String = (["FILTERS-TIMING-BEGIN (\(count) photos; milliseconds on the main thread)"] + lines + ["FILTERS-TIMING-END"]).joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// One way, on its own container, so the first time is the first time
    /// for the models' relations too. Each job: first time, then the
    /// median of three more.
    private func measure(storeURL: URL, replica: Bool) async throws -> Answers {
        PhotoReplica.isEnabled = replica
        let way: String = replica ? "new (records)" : "old (models)"
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let context: ModelContext = container.mainContext
        let store = LibraryStore()
        store.start(context: context)
        let deadline: Date = Date().addingTimeInterval(600)
        while Date() < deadline {
            let listed: Bool = !store.itemIDs.isEmpty
            if listed && (!replica || store.photoReplica.isCurrent) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(store.itemIDs.isEmpty, "the store never listed the photos")
        if replica { XCTAssertTrue(store.photoReplica.isCurrent, "the replica's first read never came in") }
        let trips: [Trip] = try context.fetch(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.id)]))
        let memories: [Memory] = try context.fetch(FetchDescriptor<Memory>())
        let overrides: [Moments.PlaceOverride] = try context.fetch(FetchDescriptor<Moments.PlaceOverride>())
        var tripNames: [String: String] = [:]
        for trip in trips where tripNames[trip.id] == nil { tripNames[trip.id] = trip.effectiveName }
        // What another page narrows to: photos with a memory, in a year.
        let firstDate: Date = store.regularItems.compactMap(\.effectiveCaptureDate).min() ?? Date()
        let published = LibraryFilterCriteria(
            fromDate: firstDate,
            toDate: firstDate.addingTimeInterval(365 * 86_400),
            memoryFilter: .hasMemory
        )
        var answers = Answers()

        // The first grid.
        let gridTimes: [Double] = repeated { () -> Void in
            if replica {
                let cache = LibraryPhotoFactsCache()
                guard let facts = cache.factsNow(store: store, memories: memories, overrides: overrides, favoritesMatter: false) else {
                    XCTFail("the replica answers, so the first grid reads the records")
                    return
                }
                let output: LibraryRegroupEngine.Output? = LibraryRegroupEngine.run(Self.input(facts.regular, criteria: .default, store: store, tripNames: tripNames))
                answers.grid = output?.unfolded.map(\.itemIDs) ?? []
            } else {
                let items: [MediaItem] = store.regularItems
                let passes = LibraryFilterEngine.regroupPasses(
                    scopedItems: items,
                    allItems: store.items,
                    hasScope: false,
                    criteria: .default,
                    editingItemID: nil,
                    personIDsByMediaID: [:],
                    searchMatches: nil
                )
                let sections: [LibrarySection] = LibraryFilterEngine.sections(forVisibleItems: passes.visible, by: .story, sortOrder: .newestFirst)
                var dayKeys = 0
                for item in passes.visible where PhotoNoteDay.key(for: item) != nil { dayKeys += 1 }
                XCTAssertLessThanOrEqual(dayKeys, passes.visible.count)
                answers.grid = sections.map(\.itemIDs)
            }
        }
        report(way, "first grid (facts and pass; old: filter passes, sections, day keys)", gridTimes)

        // The filter menus.
        let optionTimes: [Double] = repeated { () -> Void in
            LibraryFilterOptionsCache.resetForTests()
            if replica {
                answers.options = LibraryFilterOptionsCache.options(store: store, trips: trips, key: 1, sourceKey: 1)
            } else {
                answers.options = LibraryFilterOptionsCache.options(for: store.regularItems, key: 1, sourceKey: 1)
            }
        }
        report(way, "filter menus (place and chapter options)", optionTimes)

        // The date picker's days.
        let dayTimes: [Double] = repeated { () -> Void in
            if replica {
                LibraryFilterOptionsCache.resetForTests()
                answers.days = LibraryFilterOptionsCache.photoDays(store: store)
            } else {
                let calendar: Calendar = .current
                answers.days = Set(store.regularItems.compactMap { (item: MediaItem) -> Date? in item.effectiveCaptureDate.map(calendar.startOfDay(for:)) })
            }
        }
        report(way, "date picker's days", dayTimes)

        // What the other pages narrow to (no facts kept yet; the filters
        // themselves run off the main thread the new way, timed apart).
        var filterSeconds: [Double] = []
        let publishedTimes: [Double] = repeated { () -> Void in
            if replica {
                let cache = LibraryPhotoFactsCache()
                guard let facts = cache.factsNow(store: store, memories: memories, overrides: overrides, favoritesMatter: false) else { return }
                let input: LibraryRegroupEngine.Input = Self.input(facts.regular, criteria: published, store: store, tripNames: [:])
                let started: CFTimeInterval = CACurrentMediaTime()
                answers.published = LibraryRegroupEngine.publishedIDs(input) ?? []
                filterSeconds.append((CACurrentMediaTime() - started) * 1_000)
            } else {
                answers.published = Set(LibraryFilterEngine.publishedItems(store.items, by: published).map(\.id))
            }
        }
        if replica {
            // The filter pass runs off the main thread in the app.
            let main: [Double] = zip(publishedTimes, filterSeconds).map { (pair: (Double, Double)) -> Double in pair.0 - pair.1 }
            report(way, "other pages' filtered ids, main thread (facts read)", main)
            report(way, "  the filter pass itself (a background thread in the app)", filterSeconds)
        } else {
            report(way, "other pages' filtered ids, main thread", publishedTimes)
        }
        return answers
    }

    private static func input(_ items: [LibraryPhotoFacts], criteria: LibraryFilterCriteria, store: LibraryStore, tripNames: [String: String]) -> LibraryRegroupEngine.Input {
        var places: [String: LibraryPlaceFacts] = [:]
        for place in store.places { places[place.id] = LibraryPlaceFacts(place: place) }
        return LibraryRegroupEngine.Input(
            items: items,
            screenshots: [],
            scopeIDs: nil,
            criteria: criteria,
            editingItemID: nil,
            personIDsByMediaID: [:],
            searchMatches: nil,
            places: places,
            tripNames: tripNames,
            stackIndex: .empty,
            calendar: .current
        )
    }

    /// Milliseconds for the first run and three more.
    private func repeated(_ work: () -> Void) -> [Double] {
        var times: [Double] = []
        for _ in 0..<4 {
            let started: CFTimeInterval = CACurrentMediaTime()
            work()
            times.append((CACurrentMediaTime() - started) * 1_000)
        }
        return times
    }

    private func report(_ way: String, _ job: String, _ times: [Double]) {
        guard let first = times.first else { return }
        let again: [Double] = Array(times.dropFirst()).sorted()
        let median: Double = again.isEmpty ? first : again[again.count / 2]
        let list: String = again.map { (value: Double) -> String in String(format: "%.0f", value) }.joined(separator: ", ")
        lines.append(String(format: "%@: %@ | first %.0f, again median %.0f (%@)", way, job, first, median, list))
    }

    /// A synthetic library made the way the app imports one, with memories
    /// and chapters so every filter has something to find.
    private static func makeLibrary(count: Int, at storeURL: URL) async throws -> Int {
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
        _ = try await importer.importPhotos(selection: .all, container: container)
        let context = ModelContext(container)
        let items: [MediaItem] = try context.fetch(FetchDescriptor<MediaItem>(sortBy: [SortDescriptor(\.id)]))
        var trip: Trip?
        for (index, item) in items.enumerated() {
            if index % 400 == 0 {
                let next = Trip(id: "timing-trip-\(index / 400)", name: "Synthetic chapter \(index / 400)")
                context.insert(next)
                trip = next
            }
            if index % 3 == 0 { item.trip = trip; item.tripID = trip?.id }
            if index % 11 == 0 { context.insert(Memory(text: "Synthetic memory \(index)", mediaItem: item)) }
            if index % 37 == 0 { context.insert(Moments.PlaceOverride(mediaID: item.id, nameOverride: "Synthetic own place \(index % 5)", mediaItem: item)) }
        }
        try context.save()
        return items.count
    }
}
