import CoreGraphics
import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// New photos in Apple Photos come into Moments by themselves while it is
/// open, unless that is turned off in the import sheet. All data is
/// synthetic; the Photos library is a fake source.
@MainActor
final class PhotosAutoImportTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_767_225_600)

    func testNewPhotosComeInByThemselves() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        XCTAssertTrue(controller.addsNewPhotosAutomatically, "on unless turned off")
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }
        XCTAssertFalse(controller.isAutomaticImport)
        XCTAssertTrue(controller.addsNewPhotosByItself)

        source.assets.append(asset("synthetic-auto-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-new"]))
        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }

        XCTAssertEqual(controller.summary?.importedCount, 1)
        XCTAssertEqual(controller.automaticImportCount, 1)
        XCTAssertTrue(controller.pendingNewAssetIdentifiers.isEmpty)
        XCTAssertTrue(controller.showsResult, "\"Added 1 new photo\" floats over the photos")
        let items = try container.mainContext.fetch(FetchDescriptor<MediaItem>())
        let identifiers = Set(items.compactMap { (item: MediaItem) -> String? in item.photosLocalIdentifier })
        XCTAssertEqual(identifiers, ["synthetic-auto-old", "synthetic-auto-new"])
    }

    func testTheResultClosesByItself() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-close-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let timing = PhotosAutoImportTiming(quiet: 0, longestWait: 0, idle: 0, afterLaunch: 0, resultShownFor: 0.2)
        let controller = makeController(source, defaults: defaults, container: container, timing: timing)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }

        source.assets.append(asset("synthetic-auto-close-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-close-new"]))
        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }
        try await wait(controller) { !$0.showsResult }
        XCTAssertEqual(controller.summary?.importedCount, 1)
    }

    func testCountingPhotosDoesNotKeepTheResultShowing() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-count-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let timing = PhotosAutoImportTiming(quiet: 0, longestWait: 0, idle: 0, afterLaunch: 0, resultShownFor: 2)
        let controller = makeController(source, defaults: defaults, container: container, timing: timing)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }

        source.assets.append(asset("synthetic-auto-count-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-count-new"]))
        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }
        XCTAssertTrue(controller.showsResult)
        // The person opens the import sheet and counts a selection.
        controller.preview(selection: .all)
        try await wait(controller) { $0.state != .previewing }
        try await wait(controller) { !$0.showsResult }
    }

    /// The line about the person's own import stays in the status rows
    /// while new photos come in by themselves: if it went, the photos would
    /// move and the whole Library would be laid out again. The new photos
    /// show in the floating line instead.
    func testThePersonsResultLineStaysWhileNewPhotosComeIn() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-keep-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }
        let line = PhotosImportController.StatusResult.finished(importedCount: 1, skippedCount: 0)
        XCTAssertEqual(controller.statusResult, line)
        XCTAssertTrue(PhotosImportStatusRows.hasContent(controller))

        source.identifierFetchDelayNanoseconds = 300_000_000
        source.assets.append(asset("synthetic-auto-keep-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-keep-new"]))
        try await wait(controller) { $0.isAutomaticImport && $0.state == .importing }
        XCTAssertEqual(controller.statusResult, line, "the line stays while new photos come in")
        XCTAssertTrue(PhotosImportStatusRows.hasContent(controller))
        XCTAssertFalse(AutomaticPhotosImportBar.showsResult(controller))

        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }
        XCTAssertEqual(controller.statusResult, line)
        XCTAssertTrue(PhotosImportStatusRows.hasContent(controller))
        XCTAssertTrue(AutomaticPhotosImportBar.showsResult(controller), "\"Added 1 new photo\" floats over the photos")

        controller.dismissResult()
        XCTAssertNil(controller.statusResult)
        XCTAssertFalse(PhotosImportStatusRows.hasContent(controller))
        XCTAssertFalse(AutomaticPhotosImportBar.showsResult(controller))
    }

    /// Counting a selection while "Added N new photos" shows ends that line
    /// and puts nothing in the status rows: no empty row with only a close
    /// button, no counting error with Try Again.
    func testCountingWhileNewPhotosShowLeavesTheStatusRowsEmpty() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-empty-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }
        controller.dismissResult()

        source.assets.append(asset("synthetic-auto-empty-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-empty-new"]))
        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }
        XCTAssertTrue(AutomaticPhotosImportBar.showsResult(controller))
        XCTAssertFalse(PhotosImportStatusRows.hasContent(controller), "new photos added by themselves float, not in the rows")

        source.allFetchDelayNanoseconds = 300_000_000
        controller.preview(selection: .all)
        XCTAssertFalse(AutomaticPhotosImportBar.showsResult(controller))
        XCTAssertFalse(PhotosImportStatusRows.hasContent(controller))
        try await wait(controller) { $0.state != .previewing }
        XCTAssertFalse(AutomaticPhotosImportBar.showsResult(controller))
        XCTAssertFalse(PhotosImportStatusRows.hasContent(controller))
        XCTAssertNil(controller.statusResult)
    }

    /// Resume on a stopped import of the person's runs that import again,
    /// also after Moments added new photos by itself meanwhile.
    func testResumeRunsThePersonsImportAfterNewPhotosCameIn() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-resume-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        source.allFetchDelayNanoseconds = 5_000_000_000
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .importing }
        // Past asking for access, so Photos' changes are watched.
        try await Task.sleep(nanoseconds: 200_000_000)
        controller.cancel()
        try await wait(controller) { $0.state == .cancelled }
        guard case .cancelled = controller.statusResult else {
            return XCTFail("the stopped import shows with Resume, not \(String(describing: controller.statusResult))")
        }

        source.allFetchDelayNanoseconds = 0
        source.assets.append(asset("synthetic-auto-resume-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-resume-new"]))
        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }
        XCTAssertEqual(controller.summary?.importedCount, 1)
        guard case .cancelled = controller.statusResult else {
            return XCTFail("the stopped import still shows, not \(String(describing: controller.statusResult))")
        }

        controller.retry()
        try await wait(controller) { !$0.isAutomaticImport && $0.state == .finished }
        XCTAssertEqual(controller.statusResult, .finished(importedCount: 1, skippedCount: 1), "Resume imports all photos again, not only the new one")
    }

    /// iCloud can bring photos one by one for a long time: they are still
    /// looked at while they keep coming, not only once they stop.
    func testPhotosArrivingOneByOneAreLookedAtWhileTheyKeepComing() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-stream-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }
        controller.addsNewPhotosAutomatically = false

        // A photo every half second for six seconds.
        var offeredWhileArriving = false
        for index in 0..<12 {
            let identifier = "synthetic-auto-stream-\(index)"
            source.assets.append(asset(identifier, offset: TimeInterval(60 + index)))
            source.emit(PhotosChangeEvent(insertedLocalIdentifiers: [identifier]))
            try await Task.sleep(nanoseconds: 500_000_000)
            if !controller.pendingNewAssetIdentifiers.isEmpty { offeredWhileArriving = true }
        }
        XCTAssertTrue(offeredWhileArriving)
    }

    func testTurnedOffNewPhotosWaitForAClick() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-off-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }
        controller.addsNewPhotosAutomatically = false
        XCTAssertEqual(defaults.object(forKey: PhotosImportController.automaticDefaultsKey) as? Bool, false)
        XCTAssertFalse(controller.addsNewPhotosByItself)

        source.assets.append(asset("synthetic-auto-off-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-off-new"]))
        try await wait(controller) { $0.pendingNewAssetIdentifiers == ["synthetic-auto-off-new"] }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(controller.isAutomaticImport)
        XCTAssertEqual(controller.pendingNewAssetIdentifiers, ["synthetic-auto-off-new"])

        // The choice is kept for the next launch.
        let relaunched = makeController(source, defaults: defaults, container: container)
        XCTAssertFalse(relaunched.addsNewPhotosAutomatically)

        // Turned on again, the waiting photo comes in.
        controller.addsNewPhotosAutomatically = true
        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }
        XCTAssertTrue(controller.pendingNewAssetIdentifiers.isEmpty)
        XCTAssertEqual(controller.summary?.importedCount, 1)
    }

    func testThePersonsTypingHoldsTheImportBack() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-typing-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let input = InputClock()
        let timing = PhotosAutoImportTiming(quiet: 0, longestWait: 0, idle: 0.3, afterLaunch: 0, resultShownFor: 60)
        let importer = PhotosImporter(source: source, geocoder: AutoSyntheticGeocoder(), geocodeCache: ImportGeocodeCache())
        let controller = PhotosImportController(importer: importer, userDefaults: defaults, automaticTiming: timing, secondsSinceInput: { input.secondsSinceInput })
        controller.configure(container: container)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }

        // The person keeps typing: the photo waits.
        input.secondsSinceInput = 0
        source.assets.append(asset("synthetic-auto-typing-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-typing-new"]))
        try await wait(controller) { $0.pendingNewAssetIdentifiers == ["synthetic-auto-typing-new"] }
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertFalse(controller.isAutomaticImport)
        XCTAssertEqual(controller.pendingNewAssetIdentifiers, ["synthetic-auto-typing-new"])

        // They stop: it comes in.
        input.secondsSinceInput = nil
        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }
        XCTAssertTrue(controller.pendingNewAssetIdentifiers.isEmpty)
    }

    func testACancelledAutomaticImportWaitsForAClick() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-cancel-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }

        source.identifierFetchDelayNanoseconds = 2_000_000_000
        source.assets.append(asset("synthetic-auto-cancel-first", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-cancel-first"]))
        try await wait(controller) { $0.isAutomaticImport && $0.state == .importing }
        controller.cancel()
        try await wait(controller) { $0.state == .cancelled }
        XCTAssertFalse(controller.addsNewPhotosByItself)
        XCTAssertTrue(controller.addsNewPhotosAutomatically, "the setting itself stays on")
        // Stopped, it says so in the status rows with Resume, not floating.
        guard case .cancelled = controller.statusResult else {
            return XCTFail("the stopped automatic import shows with Resume, not \(String(describing: controller.statusResult))")
        }
        XCTAssertTrue(PhotosImportStatusRows.hasContent(controller))
        XCTAssertFalse(AutomaticPhotosImportBar.showsResult(controller))

        // More photos arrive: they wait with the first for a click.
        source.identifierFetchDelayNanoseconds = 0
        source.assets.append(asset("synthetic-auto-cancel-second", offset: 120))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-cancel-second"]))
        try await wait(controller) { $0.pendingNewAssetIdentifiers == ["synthetic-auto-cancel-first", "synthetic-auto-cancel-second"] }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(controller.state, .cancelled)

        // Imported by hand, the automatic import is back on.
        controller.importPendingChanges()
        try await wait(controller) { $0.state == .finished }
        XCTAssertFalse(controller.isAutomaticImport)
        XCTAssertEqual(controller.summary?.importedCount, 2)
        XCTAssertTrue(controller.addsNewPhotosByItself)
    }

    func testNothingComesInBeforeTheFirstImport() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-none")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        await controller.requestAccess()
        XCTAssertFalse(controller.addsNewPhotosByItself, "no scope to add photos to yet")
        source.assets.append(asset("synthetic-auto-none-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-none-new"]))
        // Past the second the new photos are gathered for.
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(controller.state, .idle)
        let items = try container.mainContext.fetch(FetchDescriptor<MediaItem>())
        XCTAssertTrue(items.isEmpty)
    }

    func testCountingDuringAnAutomaticImportLeavesItRunning() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-count-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }

        source.identifierFetchDelayNanoseconds = 1_000_000_000
        source.assets.append(asset("synthetic-auto-count-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-count-new"]))
        try await wait(controller) { $0.isAutomaticImport && $0.state == .importing }
        controller.preview(selection: .all)
        XCTAssertEqual(controller.state, .importing, "counting waits for the import")
        try await wait(controller) { $0.state == .finished }
        XCTAssertTrue(controller.isAutomaticImport)
        XCTAssertEqual(controller.summary?.importedCount, 1)
        XCTAssertTrue(controller.addsNewPhotosByItself)
    }

    func testPhotosThatArriveWhileCountingComeInAfterwards() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-after-count-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let controller = makeController(source, defaults: defaults, container: container)
        controller.start(selection: .all)
        try await wait(controller) { $0.state == .finished }

        // Counting takes two seconds; a photo arrives meanwhile.
        source.allFetchDelayNanoseconds = 2_000_000_000
        controller.preview(selection: .all)
        source.assets.append(asset("synthetic-auto-after-count-new", offset: 60))
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-after-count-new"]))
        try await wait(controller) { $0.pendingNewAssetIdentifiers == ["synthetic-auto-after-count-new"] }
        XCTAssertEqual(controller.state, .previewing)
        source.allFetchDelayNanoseconds = 0
        try await wait(controller) { $0.isAutomaticImport && $0.state == .finished }
        XCTAssertTrue(controller.pendingNewAssetIdentifiers.isEmpty)
    }

    func testAStoredDateRangeCountsFromItsFirstDayOn() async throws {
        let defaults = try makeDefaults()
        let source = AutoPhotosSource(assets: [asset("synthetic-auto-range-old")])
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        let first = makeController(source, defaults: defaults, container: container)
        first.start(selection: .dateRange(start: date.addingTimeInterval(-60), end: date.addingTimeInterval(60)))
        try await wait(first) { $0.state == .finished }

        // Moments opens again: the range it reads back is open-ended.
        let relaunched = makeController(source, defaults: defaults, container: container)
        relaunched.addsNewPhotosAutomatically = false
        await relaunched.requestAccess()
        source.assets += [asset("synthetic-auto-range-later", offset: 86_400), asset("synthetic-auto-range-before", offset: -86_400)]
        source.emit(PhotosChangeEvent(insertedLocalIdentifiers: ["synthetic-auto-range-later", "synthetic-auto-range-before"]))
        try await wait(relaunched) { !$0.pendingNewAssetIdentifiers.isEmpty }
        XCTAssertEqual(relaunched.pendingNewAssetIdentifiers, ["synthetic-auto-range-later"])
    }

    // MARK: - Helpers

    private func makeDefaults() throws -> UserDefaults {
        let name = "Moments-PhotosAutoImportTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    private func makeController(
        _ source: AutoPhotosSource,
        defaults: UserDefaults,
        container: ModelContainer,
        timing: PhotosAutoImportTiming = .immediate
    ) -> PhotosImportController {
        let importer = PhotosImporter(source: source, geocoder: AutoSyntheticGeocoder(), geocodeCache: ImportGeocodeCache())
        let controller = PhotosImportController(importer: importer, userDefaults: defaults, automaticTiming: timing, secondsSinceInput: { nil })
        controller.configure(container: container)
        return controller
    }

    private func asset(_ id: String, offset: TimeInterval = 0) -> PhotosAssetDescriptor {
        PhotosAssetDescriptor(
            localIdentifier: id,
            creationDate: date.addingTimeInterval(offset),
            mediaType: .image,
            pixelWidth: 10,
            pixelHeight: 10
        )
    }

    private func wait(
        _ controller: PhotosImportController,
        _ predicate: @escaping (PhotosImportController) -> Bool
    ) async throws {
        for _ in 0..<500 {
            if predicate(controller) { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for the Photos import controller")
    }
}

@MainActor
private final class InputClock {
    var secondsSinceInput: Double?
}

/// A fake Photos library whose new photos arrive as change events.
private final class AutoPhotosSource: PhotosAssetSource {
    var assets: [PhotosAssetDescriptor]
    var identifierFetchDelayNanoseconds: UInt64 = 0
    var allFetchDelayNanoseconds: UInt64 = 0
    private var changeHandler: (@Sendable (PhotosChangeEvent) -> Void)?

    init(assets: [PhotosAssetDescriptor]) {
        self.assets = assets
    }

    var authorizationStatus: PhotosAuthorizationStatus { .authorized }

    func requestAuthorization() async -> PhotosAuthorizationStatus { .authorized }

    func fetchAssets(selection: PhotosImportSelection) async throws -> [PhotosAssetDescriptor] {
        switch selection {
        case .all:
            if allFetchDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: allFetchDelayNanoseconds)
            }
            return assets
        case .identifiers(let ids):
            if identifierFetchDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: identifierFetchDelayNanoseconds)
            }
            let wanted = Set(ids)
            return assets.filter { wanted.contains($0.localIdentifier) }
        case .albums(let ids): return assets.filter { !$0.albumIdentifiers.filter(ids.contains).isEmpty }
        case .dateRange(let start, let end): return assets.filter { asset in
            guard let date = asset.creationDate else { return false }
            return date >= start && date <= end
        }
        }
    }

    /// Answers at once, so only counting and importing are slowed down.
    func filterLocalIdentifiers(_ identifiers: [String], in selection: PhotosImportSelection) async throws -> [String] {
        let inScope: [PhotosAssetDescriptor]
        if case .dateRange(let start, let end) = selection {
            inScope = assets.filter { (asset: PhotosAssetDescriptor) -> Bool in
                guard let date = asset.creationDate else { return false }
                return date >= start && date <= end
            }
        } else {
            inScope = assets
        }
        let present = Set(inScope.map { (asset: PhotosAssetDescriptor) -> String in asset.localIdentifier })
        return identifiers.filter { (identifier: String) -> Bool in present.contains(identifier) }
    }

    func observeChanges(_ handler: @escaping @Sendable (PhotosChangeEvent) -> Void) -> any PhotosChangeObservation {
        changeHandler = handler
        return AutoSyntheticObservation()
    }

    func emit(_ event: PhotosChangeEvent) {
        changeHandler?(event)
    }

    func thumbnailData(forLocalIdentifier localIdentifier: String, targetSize: CGSize, networkAccessAllowed: Bool) async throws -> Data? {
        nil
    }
}

private final class AutoSyntheticObservation: PhotosChangeObservation {
    func invalidate() {}
}

private struct AutoSyntheticGeocoder: ImportGeocoder {
    func reverseGeocode(coordinate: GeoPoint) async throws -> ImportGeocodeResult {
        ImportGeocodeResult(city: "Synthetic City", area: "Synthetic Area", timeZoneIdentifier: "UTC")
    }
}
