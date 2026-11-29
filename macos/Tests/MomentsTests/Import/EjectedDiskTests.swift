import Foundation
import SwiftData
import XCTest
import MomentsCore
@testable import Moments

/// Photos imported from a disk image that was ejected afterwards, with the
/// image file left where it was, as someone who ejects one does. Moments
/// must not attach the image again when it reads a photo or checks the
/// folder: it reports the disk as not connected until it is back.
/// Hosted Mac only (needs `hdiutil`); the image is attached without
/// showing in Finder, and all files are synthetic.
@MainActor
final class EjectedDiskTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_767_225_600)

    func testAPhotoOnAnEjectedDiskImageIsNotAttachedAgain() throws {
        let disk = try SyntheticDiskImage(test: self)
        let photo = disk.volume.appendingPathComponent("Synthetic Trip/synthetic-on-disk.jpg")
        try FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SyntheticMediaFixture.writeJPEG(at: photo, date: date, marker: 41)
        let bookmark = try photo.bookmarkData()
        XCTAssertNoThrow(try OriginalMediaBookmark.resolve(bookmark))
        XCTAssertFalse(OriginalMediaBookmark.isOnDisconnectedDisk(bookmark))

        try disk.eject()
        XCTAssertThrowsError(try OriginalMediaBookmark.resolve(bookmark), "a photo on an ejected disk can't be read until the disk is back")
        XCTAssertFalse(disk.isAttached, "reading the photo attached the ejected disk image again")
        XCTAssertTrue(OriginalMediaBookmark.isOnDisconnectedDisk(bookmark))

        try disk.attach()
        let resolved = try OriginalMediaBookmark.resolve(bookmark).url
        XCTAssertEqual(resolved.lastPathComponent, "synthetic-on-disk.jpg")
        XCTAssertFalse(OriginalMediaBookmark.isOnDisconnectedDisk(bookmark))
    }

    func testAFolderOnAnEjectedDiskImageIsOnADiskThatIsNotConnected() async throws {
        let disk = try SyntheticDiskImage(test: self)
        let folder = disk.volume.appendingPathComponent("Synthetic Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try SyntheticMediaFixture.writeJPEG(at: folder.appendingPathComponent("synthetic-a.jpg"), date: date, marker: 42)
        try SyntheticMediaFixture.writeJPEG(at: folder.appendingPathComponent("synthetic-b.jpg"), date: date.addingTimeInterval(60), marker: 43)
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        _ = try await makeImporter().importFolder(folder, container: container)
        XCTAssertEqual(FolderLocations.check(in: container), [])

        try disk.eject()
        let missing = FolderLocations.check(in: container)
        XCTAssertEqual(missing.map(\.name), ["Synthetic Trip"])
        XCTAssertEqual(missing.map(\.diskNotConnected), [true])
        // Thumbnails read the photos' own bookmarks: still nothing attached.
        let items = try ModelContext(container).fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(items.count, 2)
        for item in items {
            XCTAssertThrowsError(try OriginalMediaBookmark.resolve(try XCTUnwrap(item.originalBookmarkData)))
            XCTAssertTrue(OriginalMediaBookmark.isOnDisconnectedDisk(item.originalBookmarkData))
        }
        XCTAssertFalse(disk.isAttached, "checking the folder or its photos attached the ejected disk image again")

        try disk.attach()
        XCTAssertEqual(FolderLocations.check(in: container), [])
    }

    func testAFolderDeletedFromAConnectedDiskIsStillMissing() async throws {
        let disk = try SyntheticDiskImage(test: self)
        let folder = disk.volume.appendingPathComponent("Synthetic Gone", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try SyntheticMediaFixture.writeJPEG(at: folder.appendingPathComponent("synthetic-gone.jpg"), date: date, marker: 44)
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        _ = try await makeImporter().importFolder(folder, container: container)

        try FileManager.default.removeItem(at: folder)
        let missing = FolderLocations.check(in: container)
        XCTAssertEqual(missing.map(\.name), ["Synthetic Gone"])
        XCTAssertEqual(missing.map(\.diskNotConnected), [false])
    }

    private func makeImporter() -> FolderImporter {
        FolderImporter(
            geocoder: EjectedDiskSyntheticGeocoder(),
            geocodeCache: ImportGeocodeCache(),
            geocodeDelay: { true },
            timeZoneDelay: {},
            resumeStore: ImportResumeStore(directory: nil)
        )
    }
}

/// A small APFS disk image in a temporary folder, attached at
/// /Volumes/<unique name> without showing in Finder.
private final class SyntheticDiskImage {
    let name = "Moments Test \(UUID().uuidString.prefix(8))"
    let image: URL
    var volume: URL { URL(fileURLWithPath: "/Volumes/\(name)", isDirectory: true) }
    var isAttached: Bool {
        // Attached again it may get "<name> 1".
        ((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []).contains { $0.hasPrefix(name) }
    }

    init(test: XCTestCase) throws {
        let folder = try SyntheticMediaFixture.makeFolder()
        image = folder.appendingPathComponent("synthetic.dmg")
        test.addTeardownBlock { [self] in
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [] where entry.hasPrefix(name) {
                _ = try? Self.run(["detach", "-force", "/Volumes/\(entry)"])
            }
            SyntheticMediaFixture.removeFolder(folder)
        }
        try Self.run(["create", "-quiet", "-size", "8m", "-fs", "APFS", "-volname", name, "-layout", "GPTSPUD", image.path])
        try attach()
    }

    func attach() throws {
        try Self.run(["attach", "-quiet", "-nobrowse", "-noautoopen", "-noverify", image.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: volume.path), "the disk image is not at \(volume.path)")
    }

    func eject() throws {
        try Self.run(["detach", "-quiet", volume.path])
        XCTAssertFalse(isAttached)
    }

    @discardableResult
    private static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "hdiutil", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "hdiutil \(arguments.first ?? "") failed: \(text)"])
        }
        return text
    }
}

private struct EjectedDiskSyntheticGeocoder: ImportGeocoder {
    func reverseGeocode(coordinate: MomentsCore.GeoPoint) async throws -> ImportGeocodeResult {
        ImportGeocodeResult(city: "Synthetic City", area: "Synthetic Area", timeZoneIdentifier: "UTC")
    }
}
