import Foundation
import MomentsCore
import QuartzCore
import SwiftData
import XCTest
@testable import Moments

/// The Chapters build's input read, old way against new, on one machine and
/// one synthetic library: how long the main thread is held reading every
/// photo and memory model (`buildInputs`, the page's own read), and by
/// `buildInputsFromReplica` (records off the main thread), and that both
/// build the same shelf.
///
/// Only when asked, with the photo replica's timing run:
/// `MOMENTS_REPLICA_TIMING_COUNT=<photos>` (the manual macOS run's
/// `replica_timing_count`). Everything is generated in a temporary folder;
/// the user's store is never touched.
@MainActor
final class ChaptersInputsTimingTests: XCTestCase {
    private var wasEnabled: Bool = false

    override func setUp() async throws {
        wasEnabled = PhotoReplica.isEnabled
    }

    override func tearDown() async throws {
        PhotoReplica.isEnabled = wasEnabled
    }

    func testChaptersInputsOnASyntheticLibrary() async throws {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        guard let count = Int(environment["MOMENTS_REPLICA_TIMING_COUNT"] ?? ""), count > 0 else {
            throw XCTSkip("Set MOMENTS_REPLICA_TIMING_COUNT to time the Chapters input read")
        }
        let folder: URL = FileManager.default.temporaryDirectory.appending(path: "moments-chapters-timing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeURL: URL = folder.appending(path: "Moments.store")
        var lines: [String] = ["library: " + (try await Self.makeLibrary(count: count, at: storeURL))]

        PhotoReplica.isEnabled = true
        let container: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        let context: ModelContext = container.mainContext
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        let deadline: Date = Date().addingTimeInterval(600)
        while !store.photoReplica.isCurrent, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(store.photoReplica.isCurrent, "the replica's first read never came in")
        lines.append("photos on the shelf: \(store.regularItems.count)")
        let calendar: Calendar = Calendar(identifier: .gregorian)

        var oldTimes: [Double] = []
        var expected: ChaptersBuildInputs?
        for _ in 0..<3 {
            let started: CFTimeInterval = CACurrentMediaTime()
            expected = TripsScreen.buildInputs(key: 1, store: store, rows: TripsScreen.chaptersRows(context: context), calendar: calendar)
            oldTimes.append((CACurrentMediaTime() - started) * 1_000)
        }
        lines.append(String(format: "old: rows and every photo model on the main thread (median of 3) | %.0f (%@)", Self.median(oldTimes), Self.list(oldTimes)))

        var totals: [Double] = []
        var holds: [Double] = []
        var read: ChaptersBuildInputs?
        for _ in 0..<3 {
            let run: (total: Double, longest: Double, inputs: ChaptersBuildInputs?) = await Self.timeReplicaRead(store: store, context: context, calendar: calendar)
            totals.append(run.total)
            holds.append(run.longest)
            read = run.inputs
        }
        lines.append(String(format: "new: from the replica's records (median of 3) | total %.0f, longest main-thread hold %.0f (%@)", Self.median(totals), Self.median(holds), Self.list(holds)))
        let fromReplica: ChaptersBuildInputs = try XCTUnwrap(read)
        let fromModels: ChaptersBuildInputs = try XCTUnwrap(expected)
        XCTAssertEqual(fromReplica.sourceItems, fromModels.sourceItems, "the same photos, in the same order")
        withExtendedLifetime(container) {}

        let report: String = (["CHAPTERS-TIMING-BEGIN (\(count) photos; milliseconds)"] + lines + ["CHAPTERS-TIMING-END"]).joined(separator: "\n")
        print(report)
        let attachment: XCTAttachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// When the read finished, set on the main actor.
    @MainActor
    private final class EndMark {
        var at: CFTimeInterval?
    }

    /// Runs the replica read while the main thread ticks every millisecond;
    /// the longest gap between ticks is the longest it was held.
    private static func timeReplicaRead(
        store: LibraryStore,
        context: ModelContext,
        calendar: Calendar
    ) async -> (total: Double, longest: Double, inputs: ChaptersBuildInputs?) {
        let started: CFTimeInterval = CACurrentMediaTime()
        let task: Task<ChaptersBuildInputs?, Never> = Task { @MainActor () -> ChaptersBuildInputs? in
            await TripsScreen.buildInputsFromReplica(key: 2, store: store, context: context, calendar: calendar, waitForCurrent: .zero)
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
        let inputs: ChaptersBuildInputs? = await task.value
        let total: Double = ((end.at ?? started) - started) * 1_000
        return (total: total, longest: longest * 1_000, inputs: inputs)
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
        let importer: PhotosImporter = PhotosImporter(
            source: SyntheticPhotosSource(assets: shape.assets, lookalikes: shape.lookalikes),
            geocoder: SyntheticGeocoder(),
            geocodeCache: ImportGeocodeCache(fileURL: nil)
        )
        let summary: ImportSummary = try await importer.importPhotos(selection: .all, container: container)
        return "imported \(summary.importedCount)"
    }
}
