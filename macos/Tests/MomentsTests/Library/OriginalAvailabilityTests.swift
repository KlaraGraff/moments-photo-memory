import Foundation
import XCTest
@testable import Moments

final class OriginalAvailabilityTests: XCTestCase {
    private func bookmark(_ url: URL) -> Data {
        Data(OriginalMediaBookmark.pathFallbackPrefix.utf8) + Data(url.path.utf8)
    }

    private func noPhotos(_ identifier: String) -> Bool? {
        XCTFail("only a Photos item asks Photos")
        return nil
    }

    func testAFileThatIsThereIsNotGone() throws {
        let file: URL = FileManager.default.temporaryDirectory.appending(path: "original-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        XCTAssertFalse(OriginalAvailability.isGone(bookmark: bookmark(file), photosLocalIdentifier: nil, photosAssetExists: noPhotos))
    }

    func testADeletedFileIsGone() throws {
        let file: URL = FileManager.default.temporaryDirectory.appending(path: "original-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8]).write(to: file)
        let data: Data = bookmark(file)
        try FileManager.default.removeItem(at: file)

        XCTAssertTrue(OriginalAvailability.isGone(bookmark: data, photosLocalIdentifier: nil, photosAssetExists: noPhotos))
    }

    func testAFileOnADiskThatIsNotConnectedIsNotGone() {
        let file = URL(fileURLWithPath: "/Volumes/Synthetic Disk \(UUID().uuidString)/photo.jpg")

        XCTAssertFalse(OriginalAvailability.isGone(bookmark: bookmark(file), photosLocalIdentifier: nil, photosAssetExists: noPhotos))
    }

    func testPhotosDecidesForAPhotosItemOnlyWhenItCanTell() {
        let deleted: (String) -> Bool? = { (_: String) -> Bool? in false }
        let present: (String) -> Bool? = { (_: String) -> Bool? in true }
        let unknown: (String) -> Bool? = { (_: String) -> Bool? in nil }

        XCTAssertTrue(OriginalAvailability.isGone(bookmark: nil, photosLocalIdentifier: "synthetic-local", photosAssetExists: deleted))
        XCTAssertFalse(OriginalAvailability.isGone(bookmark: nil, photosLocalIdentifier: "synthetic-local", photosAssetExists: present))
        XCTAssertFalse(OriginalAvailability.isGone(bookmark: nil, photosLocalIdentifier: "synthetic-local", photosAssetExists: unknown), "no Photos access is not a missing photo")
    }

    func testAPhotoWithoutAnOriginalHereIsNeverGone() {
        XCTAssertFalse(OriginalAvailability.isGone(bookmark: nil, photosLocalIdentifier: nil, photosAssetExists: noPhotos))
    }
}
