import Foundation
import MomentsCore
import QuartzCore
import SwiftData
import XCTest
@testable import Moments

/// The large map's photo read, old way against new, on one machine and one
/// synthetic library: how long the main thread is held building the map's
/// stops and footprints from the models (the old code: a sort that reads
/// models in its comparisons, then the footprints reading them again), and
/// by `MapPhotoSource` on each of its paths, and that every path gives the
/// same stops and footprints.
///
/// Only when asked, with the photo replica's timing run:
/// `MOMENTS_REPLICA_TIMING_COUNT=<photos>` (the manual macOS run's
/// `replica_timing_count`). Everything is generated in a temporary folder;
/// the user's store is never touched.
@MainActor
final class MapPhotoSourceTimingTests: XCTestCase {
    private var lines: [String] = []
    private var wasEnabled: Bool = false

    override func setUp() async throws {
        wasEnabled = PhotoReplica.isEnabled
    }

    override func tearDown() async throws {
        PhotoReplica.isEnabled = wasEnabled
    }

    func testMapPhotoReadOnASyntheticLibrary() async throws {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        guard let count = Int(environment["MOMENTS_REPLICA_TIMING_COUNT"] ?? ""), count > 0 else {
            throw XCTSkip("Set MOMENTS_REPLICA_TIMING_COUNT to time the map's photo read")
        }
        let folder: URL = FileManager.default.temporaryDirectory.appending(path: "moments-map-timing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeURL: URL = folder.appending(path: "Moments.store")
        let built: String = try await Self.makeLibrary(count: count, at: storeURL)
        lines.append("library: \(built)")

        // Replica off (the Release default today): the old code and the models path.
        PhotoReplica.isEnabled = false
        let offContainer: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let offStore = LibraryStore()
        offStore.start(context: offContainer.mainContext)
        let models: [MediaItem] = offStore.regularItems
        lines.append("photos on the map: \(models.count)")
        var oldTimes: [Double] = []
        var expected: (stops: [PhotoStop], footprints: [PhotoStop]) = ([], [])
        for _ in 0..<3 {
            let started: CFTimeInterval = CACurrentMediaTime()
            expected = Self.oldWay(models)
            oldTimes.append((CACurrentMediaTime() - started) * 1_000)
        }
        lines.append(String(format: "old: stops and footprints from the models, all on the main thread (median of 3) | %.0f (%@)", Self.median(oldTimes), Self.list(oldTimes)))
        let modelsRun: Run = try await timeFacts(offStore, waitForCurrent: .zero, expect: .models, expected: expected)
        lines.append(String(format: "new, replica off: facts from the models in slices | total %.0f, longest main-thread hold %.0f", modelsRun.total, modelsRun.longestGap))
        withExtendedLifetime(offContainer) {}

        // Replica on.
        PhotoReplica.isEnabled = true
        let onContainer: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let context: ModelContext = onContainer.mainContext
        let store = LibraryStore()
        store.start(context: context)
        let deadline: Date = Date().addingTimeInterval(600)
        while !store.photoReplica.isCurrent, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(store.photoReplica.isCurrent, "the replica's first read never came in")
        let onExpected: (stops: [PhotoStop], footprints: [PhotoStop]) = Self.oldWay(store.regularItems)
        var snapshotRuns: [Run] = []
        for _ in 0..<3 { snapshotRuns.append(try await timeFacts(store, waitForCurrent: .zero, expect: .snapshot, expected: onExpected)) }
        lines.append(String(format: "new, replica on: facts from the snapshot (median of 3) | total %.0f, longest main-thread hold %.0f", Self.median(snapshotRuns.map(\.total)), Self.median(snapshotRuns.map(\.longestGap))))

        // Right after a save: one by one from the records, and waiting instead.
        var recordRuns: [Run] = []
        var waitRuns: [Run] = []
        for round in 0..<3 {
            let item: MediaItem = store.regularItems[round * 7]
            item.latitude = 0.01 * Double(round + 1)
            item.longitude = 0.01 * Double(round + 1)
            try context.save()
            let changed: (stops: [PhotoStop], footprints: [PhotoStop]) = Self.oldWay(store.regularItems)
            recordRuns.append(try await timeFacts(store, waitForCurrent: .zero, expect: .records, expected: changed))
            item.latitude = 0.02 * Double(round + 1)
            try context.save()
            let again: (stops: [PhotoStop], footprints: [PhotoStop]) = Self.oldWay(store.regularItems)
            waitRuns.append(try await timeFacts(store, waitForCurrent: .milliseconds(400), expect: nil, expected: again))
        }
        lines.append(String(format: "new, right after a save: records one by one in slices (median of 3) | total %.0f, longest main-thread hold %.0f", Self.median(recordRuns.map(\.total)), Self.median(recordRuns.map(\.longestGap))))
        lines.append(String(format: "new, right after a save: waiting up to 0.4 s for the replica (median of 3) | total %.0f, longest main-thread hold %.0f; paths %@", Self.median(waitRuns.map(\.total)), Self.median(waitRuns.map(\.longestGap)), waitRuns.map(\.path).joined(separator: ", ")))
        withExtendedLifetime(onContainer) {}

        let report: String = (["MAP-TIMING-BEGIN (\(count) photos; milliseconds)"] + lines + ["MAP-TIMING-END"]).joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// When the read finished, set on the main actor.
    @MainActor
    private final class EndMark {
        var at: CFTimeInterval?
    }

    private struct Run {
        var total: Double
        var longestGap: Double
        var path: String
    }

    /// Runs `MapPhotoSource.facts` while the main thread ticks every
    /// millisecond; the longest gap between ticks is the longest it was held.
    private func timeFacts(
        _ store: LibraryStore,
        waitForCurrent: Duration,
        expect: MapPhotoSource.Path?,
        expected: (stops: [PhotoStop], footprints: [PhotoStop])
    ) async throws -> Run {
        let started: CFTimeInterval = CACurrentMediaTime()
        let task: Task<[MapPhotoFacts]?, Never> = Task { @MainActor () -> [MapPhotoFacts]? in
            await MapPhotoSource.facts(from: store, waitForCurrent: waitForCurrent)
        }
        let end: EndMark = EndMark()
        let watcher: Task<Void, Never> = Task { @MainActor () -> Void in
            _ = await task.value
            end.at = CACurrentMediaTime()
        }
        var last: CFTimeInterval = started
        var longest: CFTimeInterval = 0
        while end.at == nil {
            try? await Task.sleep(for: .milliseconds(1))
            let now: CFTimeInterval = CACurrentMediaTime()
            longest = max(longest, now - last)
            last = now
        }
        await watcher.value
        let read: [MapPhotoFacts]? = await task.value
        let facts: [MapPhotoFacts] = try XCTUnwrap(read)
        let path: MapPhotoSource.Path? = MapPhotoSource.lastPath
        if let expect { XCTAssertEqual(path, expect) }
        let ordered: [MapPhotoFacts] = MapPhotoStops.ordered(facts, visibleIDs: nil)
        XCTAssertEqual(MapPhotoStops.stops(ordered, manualCoordinates: [:]), expected.stops, "the same stops")
        XCTAssertEqual(MapPhotoStops.footprintStops(ordered, manualCoordinates: [:]), expected.footprints, "the same footprints")
        return Run(total: ((end.at ?? started) - started) * 1_000, longestGap: longest * 1_000, path: path?.rawValue ?? "?")
    }

    /// The map's code before it read values: a sort reading models in its
    /// comparisons, stops from the models, then the footprints from them again.
    private static func oldWay(_ items: [MediaItem]) -> (stops: [PhotoStop], footprints: [PhotoStop]) {
        let stops: [PhotoStop] = items
            .sorted { (lhs: MediaItem, rhs: MediaItem) -> Bool in
                let leftDate: Date = lhs.effectiveCaptureDate ?? .distantPast
                let rightDate: Date = rhs.effectiveCaptureDate ?? .distantPast
                if leftDate != rightDate { return leftDate < rightDate }
                return lhs.id < rhs.id
            }
            .map { (item: MediaItem) -> PhotoStop in
                let camera: GeoPoint? = item.latitude.flatMap { (latitude: Double) -> GeoPoint? in
                    item.longitude.map { (longitude: Double) -> GeoPoint in GeoPoint(latitude: latitude, longitude: longitude) }
                }
                return PhotoStop(id: item.id, date: item.effectiveCaptureDate ?? .distantPast, coordinate: camera)
            }
        let footprints: [PhotoStop] = items
            .compactMap { (item: MediaItem) -> PhotoStop? in
                guard let latitude = item.latitude, let longitude = item.longitude, latitude.isFinite, longitude.isFinite else { return nil }
                return PhotoStop(id: item.id, date: item.effectiveCaptureDate ?? .distantPast, coordinate: GeoPoint(latitude: latitude, longitude: longitude))
            }
            .sorted { (lhs: PhotoStop, rhs: PhotoStop) -> Bool in
                if lhs.date != rhs.date { return lhs.date < rhs.date }
                return lhs.id < rhs.id
            }
        return (stops, footprints)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted: [Double] = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func list(_ values: [Double]) -> String {
        values.map { (value: Double) -> String in String(format: "%.0f", value) }.joined(separator: ", ")
    }

    private static func makeLibrary(count: Int, at storeURL: URL) async throws -> String {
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
        return "imported \(summary.importedCount)"
    }
}
