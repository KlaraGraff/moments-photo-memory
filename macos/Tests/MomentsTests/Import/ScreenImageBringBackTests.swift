import CoreGraphics
import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// "Not a Screenshot" in Recently Deleted: a photo Moments hid on its own is
/// listed there, comes back to its chapter and the Library, and is never
/// hidden again. Synthetic data only; the store is in memory, the checks
/// file temporary and the decisions the test's own.
@MainActor
final class ScreenImageBringBackTests: XCTestCase {
    private var container: ModelContainer?
    private var checksURLs: [URL] = []
    private let decisions = LibraryDecisions()

    override func tearDown() {
        for url in checksURLs { try? FileManager.default.removeItem(at: url) }
        container = nil
        super.tearDown()
    }

    private func makeChecks(rules: String = "test-rules") -> ScreenImageChecks {
        let url = FileManager.default.temporaryDirectory.appending(path: "screen-images-\(UUID().uuidString).json")
        checksURLs.append(url)
        return ScreenImageChecks(fileURL: url, rules: rules)
    }

    nonisolated private static func fakeLoad(_ photo: PhotoStackAnalyzer.PendingPhoto) async -> CGImage? {
        let context = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return context?.makeImage()
    }

    /// Every picture looks like a screen to this classifier.
    nonisolated private static func fakeClassify(_ image: CGImage) -> ScreenImageSweep.Observations {
        [(identifier: "screenshot", confidence: 0.95)]
    }

    /// A chapter with a camera photo and an order page with no location, and
    /// a screenshot Apple Photos marked.
    private func makeLibrary() throws -> ModelContext {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context = container.mainContext
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let trip = Trip(id: "synthetic-trip", name: "Synthetic Trip", startDate: day, endDate: day.addingTimeInterval(3_600))
        context.insert(trip)
        func add(_ id: String, minutes: Double, latitude: Double? = nil, longitude: Double? = nil, isScreenshot: Bool = false) {
            let item = MediaItem(id: id, captureDate: day.addingTimeInterval(minutes * 60), latitude: latitude, longitude: longitude, kind: .photo, isScreenshot: isScreenshot, tripID: trip.id, trip: trip, photosLocalIdentifier: "synthetic/\(id)")
            context.insert(item)
            trip.items.append(item)
        }
        add("synthetic-beach", minutes: 0, latitude: 10.5, longitude: 20.5)
        add("synthetic-order-page", minutes: 10)
        add("synthetic-system-screenshot", minutes: 15, isScreenshot: true)
        try context.save()
        return context
    }

    private func sweep(_ checks: ScreenImageChecks) async throws -> ScreenImageSweep.Outcome {
        await ScreenImageSweep.run(
            container: try XCTUnwrap(container),
            checks: checks,
            decisions: decisions,
            load: { (photo: PhotoStackAnalyzer.PendingPhoto) -> CGImage? in await Self.fakeLoad(photo) },
            classify: { (image: CGImage) -> ScreenImageSweep.Observations in Self.fakeClassify(image) }
        )
    }

    private func fetch(_ id: String) throws -> MediaItem {
        let items: [MediaItem] = try ModelContext(try XCTUnwrap(container)).fetch(FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == id }))
        return try XCTUnwrap(items.first)
    }

    func testAHiddenPageIsListedThenComesBackAndIsNeverHiddenAgain() async throws {
        let context = try makeLibrary()
        let store = LibraryStore()
        store.start(context: context)

        // The sweep hides the order page and notes it.
        let outcome: ScreenImageSweep.Outcome = try await sweep(makeChecks())
        XCTAssertEqual(outcome.hidden, ["synthetic-order-page"])
        XCTAssertEqual(try fetch("synthetic-order-page").isScreenshot, true)
        let record: ScreenImageRecord = ScreenImageRecordStore.record(defaults: decisions)
        XCTAssertEqual(record.hidden, ["synthetic-order-page"])

        // Recently Deleted lists it, and not the screenshot Photos marked.
        let deadline = Date().addingTimeInterval(5)
        while !store.screenshotItems.contains(where: { $0.id == "synthetic-order-page" }), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(record.autoHidden(among: store.screenshotItems.map(\.id)), ["synthetic-order-page"])
        XCTAssertFalse(store.regularItems.contains { $0.id == "synthetic-order-page" })

        // "Not a Screenshot".
        let page: MediaItem = try XCTUnwrap(store.itemsByID["synthetic-order-page"])
        let marked: MediaItem = try XCTUnwrap(store.itemsByID["synthetic-system-screenshot"])
        ScreenImageRecordStore.bringBack([page, marked], context: context, defaults: decisions)

        let shown: MediaItem = try fetch("synthetic-order-page")
        XCTAssertFalse(shown.isScreenshot)
        XCTAssertEqual(shown.trip?.id, "synthetic-trip", "back in its chapter")
        XCTAssertEqual(try fetch("synthetic-system-screenshot").isScreenshot, true, "a screenshot Photos marked is not Moments' to bring back")
        let after: ScreenImageRecord = ScreenImageRecordStore.record(defaults: decisions)
        XCTAssertEqual(after.hidden, [])
        XCTAssertTrue(after.isKept("synthetic-order-page"))
        XCTAssertEqual(after.autoHidden(among: store.screenshotItems.map(\.id)), [], "the list is empty, so the section goes")
        let shownDeadline = Date().addingTimeInterval(5)
        while !store.regularItems.contains(where: { $0.id == "synthetic-order-page" }), Date() < shownDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(store.regularItems.contains { $0.id == "synthetic-order-page" }, "back in the Library")

        // Newer rules look at every photo again; this one stays.
        let again: ScreenImageSweep.Outcome = try await sweep(makeChecks(rules: "newer-rules"))
        XCTAssertEqual(again.hidden, [])
        XCTAssertFalse(try fetch("synthetic-order-page").isScreenshot)
        let pending: [ScreenImageSweep.PendingPhoto] = ScreenImageSweep.pending(container: try XCTUnwrap(container), checks: makeChecks(rules: "newest-rules"), decisions: decisions)
        XCTAssertFalse(pending.contains { $0.id == "synthetic-order-page" }, "never looked at again")
    }

    func testPhotosHiddenBeforeTheRecordAreListedFromTheChecksFile() async throws {
        let context = try makeLibrary()
        // Hidden by an earlier build: marked, and listed only in the checks file.
        let earlier: MediaItem = try XCTUnwrap(try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == "synthetic-order-page" })).first)
        earlier.isScreenshot = true
        try context.save()
        let checks = makeChecks()
        checks.record(checked: ["synthetic-order-page"], hidden: ["synthetic-order-page"])
        XCTAssertEqual(ScreenImageRecordStore.record(defaults: decisions).hidden, [])

        _ = try await sweep(checks)
        XCTAssertEqual(ScreenImageRecordStore.record(defaults: decisions).hidden, ["synthetic-order-page"])

        // Brought back, the checks file's old list does not bring it back to the list.
        ScreenImageRecordStore.bringBack([earlier], context: context, defaults: decisions)
        _ = try await sweep(checks)
        let record: ScreenImageRecord = ScreenImageRecordStore.record(defaults: decisions)
        XCTAssertEqual(record.hidden, [])
        XCTAssertTrue(record.isKept("synthetic-order-page"))
        XCTAssertFalse(try fetch("synthetic-order-page").isScreenshot)
    }
}
