import Foundation
import ImageIO
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// The sharing lab's commands on this Mac, without iCloud: seeding synthetic
/// trips with real image files, writing a memory, renaming a trip, reading
/// the snapshot, and refusing every iCloud step in a build that is not
/// development-signed (unit tests are unsigned). In-memory store and a
/// temporary folder only.
@MainActor
final class SharingLabRemoteTests: XCTestCase {
    /// Held for the whole test: a ModelContext whose container is released crashes.
    private var container: ModelContainer?
    private var folder: URL?

    override func tearDown() {
        container = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        super.tearDown()
    }

    private func makeRemote() throws -> SharingLabRemote {
        let container: ModelContainer = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let folder: URL = FileManager.default.temporaryDirectory.appending(path: "lab-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.folder = folder
        return SharingLabRemote(
            mailbox: SharingLabMailbox(folder: folder.appending(path: "mailbox")),
            sharing: SharingController(),
            container: container,
            originals: folder.appending(path: "originals")
        )
    }

    private func run(_ remote: SharingLabRemote, _ op: String, _ args: [String: String] = [:]) async throws -> [String: SharingLabValue] {
        try await remote.perform(SharingLabCommand(id: "1", op: op, args: args))
    }

    private func trips(_ result: [String: SharingLabValue]) -> [[String: SharingLabValue]] {
        guard case .array(let values)? = result["trips"] else { return [] }
        return values.compactMap { (value: SharingLabValue) -> [String: SharingLabValue]? in
            if case .object(let object) = value { return object }
            return nil
        }
    }

    private let seedArgs: [String: String] = [
        "trips": #"[{"id":"lab-trip-1","name":"Lab Trip 1","photos":3},{"id":"lab-trip-2","name":"Lab Trip 2","photos":2}]"#,
    ]

    func testSeedMakesTripsOfPhotosWithRealFilesOnce() async throws {
        let remote: SharingLabRemote = try makeRemote()
        let first: [String: SharingLabValue] = try await run(remote, "seed", seedArgs)
        let seeded: [[String: SharingLabValue]] = trips(first)
        let ids: [SharingLabValue?] = seeded.map { (trip: [String: SharingLabValue]) -> SharingLabValue? in trip["id"] }
        XCTAssertEqual(ids, [.string("lab-trip-1"), .string("lab-trip-2")])
        XCTAssertEqual(seeded.first?["name"], .string("Lab Trip 1"))
        XCTAssertEqual(seeded.first?["photos"], .array([.string("lab-trip-1-p0"), .string("lab-trip-1-p1"), .string("lab-trip-1-p2")]))
        XCTAssertEqual(seeded.first?["fromPartner"], .int(0))

        // Each photo has a decodable JPEG behind its bookmark.
        let context = ModelContext(try XCTUnwrap(container))
        let items: [MediaItem] = try context.fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(items.count, 5)
        for item in items {
            let bookmark: Data = try XCTUnwrap(item.originalBookmarkData)
            let url: URL = try OriginalMediaBookmark.resolve(bookmark).url
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 0, nil), item.id)
            XCTAssertEqual(item.tripID, item.trip?.id)
            XCTAssertNotNil(item.localDayKey)
        }

        // Seeding again leaves what is there.
        let again: [String: SharingLabValue] = try await run(remote, "seed", seedArgs)
        XCTAssertEqual(trips(again).count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<MediaItem>()).count, 5)
    }

    func testMemoryAndRenameShowInTheSnapshot() async throws {
        let remote: SharingLabRemote = try makeRemote()
        _ = try await run(remote, "seed", seedArgs)
        _ = try await run(remote, "writeMemory", ["photo": "lab-trip-1-p1", "text": "Synthetic lab memory"])
        let renamed: [String: SharingLabValue] = try await run(remote, "renameTrip", ["trip": "lab-trip-1", "name": "Lab Trip 1 renamed"])
        XCTAssertEqual(trips(renamed).first?["name"], .string("Lab Trip 1 renamed"))
        guard case .array(let memories)? = renamed["memories"] else { return XCTFail("no memories") }
        XCTAssertEqual(memories.count, 1)
        guard case .object(let memory)? = memories.first else { return XCTFail("not an object") }
        XCTAssertEqual(memory["photo"], .string("lab-trip-1-p1"))
        XCTAssertEqual(memory["text"], .string("Synthetic lab memory"))
        XCTAssertEqual(memory["mine"], .bool(true))
    }

    func testUnknownPhotosAndOperationsAreErrors() async throws {
        let remote: SharingLabRemote = try makeRemote()
        do {
            _ = try await run(remote, "writeMemory", ["photo": "nope", "text": "x"])
            XCTFail("expected an error")
        } catch let error as SharingLabError {
            XCTAssertEqual(error, .notFound("photo nope"))
        }
        do {
            _ = try await run(remote, "fly")
            XCTFail("expected an error")
        } catch let error as SharingLabError {
            XCTAssertEqual(error, .unknownOperation("fly"))
        }
    }

    /// Unit tests are unsigned: the lab must refuse every step that would
    /// reach iCloud, so it can never run against the production environment.
    func testICloudStepsAreRefusedOutsideTheDevelopmentEnvironment() async throws {
        let remote: SharingLabRemote = try makeRemote()
        XCTAssertEqual(SharingLab.cloudEnvironment, "none")
        for op in ["invite", "accept", "sync", "shareTrip", "stopSharing", "leave", "wipeCloud"] {
            do {
                _ = try await run(remote, op, ["account": "x", "trips": "t", "url": "https://example.invalid", "trip": "t"])
                XCTFail("\(op) should be refused")
            } catch let error as SharingLabError {
                guard case .refused = error else { return XCTFail("\(op): \(error)") }
            }
        }
        let status: [String: SharingLabValue] = try await run(remote, "ping")
        XCTAssertEqual(status["environment"], .string("none"))
    }

    func testTheFolderComesFromAnAbsolutePathArgument() {
        XCTAssertEqual(SharingLab.folder(arguments: ["Moments", "-MomentsSharingLab", "/tmp/lab"])?.path, "/tmp/lab")
        XCTAssertNil(SharingLab.folder(arguments: ["Moments", "-MomentsSharingLab", "relative"]))
        XCTAssertNil(SharingLab.folder(arguments: ["Moments", "-MomentsSharingLab"]))
        XCTAssertNil(SharingLab.folder(arguments: ["Moments"]))
    }
}
