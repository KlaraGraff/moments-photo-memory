import CoreGraphics
import Foundation
import XCTest
@testable import Moments

/// The import fingerprints Photos' small thumbnails several at a time: every
/// photo still gets the fingerprint of its own thumbnail, never more than
/// the set number of requests are open, and progress counts every photo.
final class PhotosThumbnailHashingTests: XCTestCase {
    func testHashesEveryThumbnailWithSeveralRequestsOpen() async throws {
        let source = SlowThumbnailSource(delayNanoseconds: 20_000_000)
        let importer = PhotosImporter(source: source)
        let identifiers: [String] = (0..<40).map { $0 % 10 == 0 ? "synthetic-\($0)-none" : "synthetic-\($0)" }
        let reported = Counter()

        let started: Date = Date()
        let hashes: [String: String] = try await importer.perceptualHashes(of: identifiers) { done in reported.set(done) }
        let seconds: Double = Date().timeIntervalSince(started)

        XCTAssertEqual(Set(hashes.keys), Set(identifiers.filter { !$0.hasSuffix("-none") }))
        for identifier in hashes.keys {
            let expected: String? = PerceptualHash.dHash(SlowThumbnailSource.image(for: identifier))
            XCTAssertEqual(hashes[identifier], expected, identifier)
        }
        XCTAssertEqual(reported.value, identifiers.count)
        XCTAssertLessThanOrEqual(source.mostOpen, PhotosImporter.thumbnailRequestsAtOnce)
        XCTAssertGreaterThan(source.mostOpen, 1)
        // One at a time would take 40 × 20 ms = 0.8 s.
        print(String(format: "PHOTOS-THUMBNAIL-HASHING 40 thumbnails at 20 ms each: %.2f s (one at a time: 0.80 s)", seconds))
        XCTAssertLessThan(seconds, 0.6)
    }

    func testNoIdentifiersAsksForNothing() async throws {
        let source = SlowThumbnailSource(delayNanoseconds: 0)
        let hashes: [String: String] = try await PhotosImporter(source: source).perceptualHashes(of: []) { _ in XCTFail("no progress") }
        XCTAssertTrue(hashes.isEmpty)
        XCTAssertEqual(source.mostOpen, 0)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    func set(_ value: Int) { lock.withLock { stored = value } }
}

private final class SlowThumbnailSource: PhotosAssetSource, @unchecked Sendable {
    let delayNanoseconds: UInt64
    private let lock = NSLock()
    private var open = 0
    private(set) var mostOpen = 0

    init(delayNanoseconds: UInt64) {
        self.delayNanoseconds = delayNanoseconds
    }

    var authorizationStatus: PhotosAuthorizationStatus { .authorized }
    func requestAuthorization() async -> PhotosAuthorizationStatus { .authorized }
    func fetchAssets(selection: PhotosImportSelection) async throws -> [PhotosAssetDescriptor] { [] }
    func observeChanges(_ handler: @escaping @Sendable (PhotosChangeEvent) -> Void) -> any PhotosChangeObservation { NoObservation() }
    func thumbnailData(forLocalIdentifier localIdentifier: String, targetSize: CGSize, networkAccessAllowed: Bool) async throws -> Data? { nil }

    func thumbnailImage(forLocalIdentifier localIdentifier: String, targetSize: CGSize, networkAccessAllowed: Bool) async -> CGImage? {
        lock.withLock {
            open += 1
            mostOpen = max(mostOpen, open)
        }
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        lock.withLock { open -= 1 }
        return localIdentifier.hasSuffix("-none") ? nil : Self.image(for: localIdentifier)
    }

    /// A 16-pixel grey ramp whose direction depends on the identifier, so
    /// thumbnails give different fingerprints.
    static func image(for identifier: String) -> CGImage {
        let seed: Int = identifier.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let context = CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        for x in 0..<16 {
            let level: CGFloat = CGFloat((x * 16 + seed) % 256) / 255
            context.setFillColor(gray: (seed % 2 == 0) ? level : 1 - level, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: 16))
        }
        return context.makeImage()!
    }
}

private final class NoObservation: PhotosChangeObservation {
    func invalidate() {}
}
