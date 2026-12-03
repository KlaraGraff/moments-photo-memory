import Foundation
import SwiftData
import XCTest
@testable import Moments
import MomentsCore

/// The map reads its photos from the replica's records and gives the same
/// pins and footprints the models give, before and after saves, and while a
/// changed photo waits to be read again. Synthetic data, in-memory stores.
@MainActor
final class MapPhotoSourceTests: XCTestCase {
    private let base: Date = Date(timeIntervalSince1970: 1_715_947_200)
    private var container: ModelContainer?
    private var wasEnabled: Bool = false

    override func setUp() async throws {
        wasEnabled = PhotoReplica.isEnabled
        PhotoReplica.isEnabled = true
    }

    override func tearDown() async throws {
        PhotoReplica.isEnabled = wasEnabled
        container = nil
    }

    private func makeStore() throws -> (LibraryStore, ModelContext) {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context: ModelContext = container.mainContext
        for index in 0..<300 {
            // Same hour for runs of three, so ties fall to the id; some
            // undated, some without a place, some with a corrected date,
            // some screenshots (which stay off the map).
            let hasPlace: Bool = index % 4 != 3
            let photo: MediaItem = MediaItem(
                id: "photo-\(String(format: "%03d", 299 - index))",
                captureDate: index % 17 == 0 ? nil : base.addingTimeInterval(Double(index / 3) * 3_600),
                latitude: hasPlace ? 0.001 * Double(index % 40) : nil,
                longitude: hasPlace ? 0.002 * Double(index % 25) : nil,
                isScreenshot: index % 29 == 5,
                userCorrectedCaptureDateUTC: index % 11 == 0 ? base.addingTimeInterval(-86_400 * Double(index)) : nil
            )
            context.insert(photo)
        }
        try context.save()
        let store: LibraryStore = LibraryStore()
        store.start(context: context)
        return (store, context)
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// The map's stops and footprints from the store's photos both ways: the
    /// models (as the map read them before) and `MapPhotoSource`.
    private func assertSameAsModels(_ store: LibraryStore, _ label: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let models: [MediaItem] = store.regularItems
        XCTAssertFalse(models.isEmpty, label, file: file, line: line)
        let read: [MapPhotoFacts]? = await MapPhotoSource.facts(ids: store.regularIDs, models: models, replica: store.photoReplica)
        let facts: [MapPhotoFacts] = try XCTUnwrap(read, label, file: file, line: line)
        XCTAssertEqual(facts, models.map(MapPhotoFacts.init(item:)), label, file: file, line: line)
        let manual: [String: GeoPoint] = [models[1].id: GeoPoint(latitude: 0.3, longitude: 0.3)]
        let scopes: [Set<String>?] = [nil, Set(models.prefix(40).map(\.id)), []]
        for scope in scopes {
            let ordered: [MapPhotoFacts] = MapPhotoStops.ordered(facts, visibleIDs: scope)
            XCTAssertEqual(
                MapPhotoStops.stops(ordered, manualCoordinates: manual),
                Self.oldStops(models, visibleItemIDs: scope, manualCoordinates: manual),
                label, file: file, line: line
            )
            XCTAssertEqual(
                MapPhotoStops.footprintStops(ordered, manualCoordinates: manual),
                Self.oldFootprints(models, visibleItemIDs: scope, manualCoordinates: manual),
                label, file: file, line: line
            )
            XCTAssertEqual(
                PlacesViewModel().photoStops(from: models, visibleItemIDs: scope, manualCoordinates: manual),
                Self.oldStops(models, visibleItemIDs: scope, manualCoordinates: manual),
                label, file: file, line: line
            )
            XCTAssertEqual(
                FootprintsCalculator.input(from: models, visibleItemIDs: scope, manualCoordinates: manual).stops,
                Self.oldFootprints(models, visibleItemIDs: scope, manualCoordinates: manual),
                label, file: file, line: line
            )
        }
    }

    func testRecordsGiveTheSameStopsAsModels() async throws {
        let (store, context) = try makeStore()
        let ready: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(ready)
        XCTAssertNotNil(store.photoReplica.snapshot())
        try await assertSameAsModels(store, "first read")

        // A moved photo, a corrected date, a place taken away: right after
        // the save (records waiting, models read for those) and once read.
        let models: [MediaItem] = store.regularItems
        models[3].latitude = 0.25
        models[3].longitude = 0.25
        models[7].userCorrectedCaptureDateUTC = base.addingTimeInterval(-1)
        models[9].latitude = nil
        models[9].longitude = nil
        try context.save()
        XCTAssertNil(store.photoReplica.record(for: models[3].id))
        try await assertSameAsModels(store, "save waiting")
        let caughtUp: Bool = await waitUntil { store.photoReplica.isCurrent }
        XCTAssertTrue(caughtUp)
        try await assertSameAsModels(store, "save read")
    }

    func testWithTheReplicaOffTheModelsAreRead() async throws {
        PhotoReplica.isEnabled = false
        let (store, _) = try makeStore()
        XCTAssertFalse(store.photoReplica.isReady)
        try await assertSameAsModels(store, "replica off")
    }

    // The map's code before it read records, kept here to compare with.

    private static func oldStops(_ items: [MediaItem], visibleItemIDs: Set<String>?, manualCoordinates: [String: GeoPoint]) -> [PhotoStop] {
        items
            .filter { (item: MediaItem) -> Bool in visibleItemIDs?.contains(item.id) ?? true }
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
                return PhotoStop(id: item.id, date: item.effectiveCaptureDate ?? .distantPast, coordinate: manualCoordinates[item.id] ?? camera)
            }
    }

    private static func oldFootprints(_ items: [MediaItem], visibleItemIDs: Set<String>?, manualCoordinates: [String: GeoPoint]) -> [PhotoStop] {
        items
            .compactMap { (item: MediaItem) -> PhotoStop? in
                guard visibleItemIDs?.contains(item.id) ?? true else { return nil }
                let coordinate: GeoPoint
                if let manual = manualCoordinates[item.id] {
                    coordinate = manual
                } else if let latitude = item.latitude, let longitude = item.longitude, latitude.isFinite, longitude.isFinite {
                    coordinate = GeoPoint(latitude: latitude, longitude: longitude)
                } else {
                    return nil
                }
                return PhotoStop(id: item.id, date: item.effectiveCaptureDate ?? .distantPast, coordinate: coordinate)
            }
            .sorted { (lhs: PhotoStop, rhs: PhotoStop) -> Bool in
                if lhs.date != rhs.date { return lhs.date < rhs.date }
                return lhs.id < rhs.id
            }
    }
}
