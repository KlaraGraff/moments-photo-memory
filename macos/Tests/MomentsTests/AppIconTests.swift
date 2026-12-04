import AppKit
import XCTest
@testable import Moments

/// The built app carries the paper plane icon (the Icon Composer bundle
/// `AppIcon.icon`), not the system's blank placeholder.
///
/// Only the default (light) icon can be checked here. macOS picks the dark
/// variant from the system's icon style (Appearance > Icon & widget style >
/// Dark), not from the drawing appearance, so drawing under `.darkAqua` still
/// gives the default icon. The dark wiring is checked on the source in
/// `tests/test_release_config.py`.
final class AppIconTests: XCTestCase {
    private typealias RGB = (red: Double, green: Double, blue: Double)
    private static let terracottaWing: RGB = (216, 117, 78)   // light: upper wing
    private static let ink: RGB = (33, 26, 22)                // light: outline and trail

    func testInfoPlistNamesTheIcon() {
        let bundle = Bundle(for: MediaItem.self)
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String, "AppIcon")
    }

    /// Draws the icon the system shows for the app and looks for the plane's
    /// colours: the terracotta wing and the ink lines.
    func testTheSystemDrawsThePaperPlane() throws {
        let icon = NSWorkspace.shared.icon(forFile: Bundle(for: MediaItem.self).bundlePath)
        let pixels = try XCTUnwrap(Self.pixels(of: icon, appearance: .aqua))
        let wing = Self.share(of: Self.terracottaWing, in: pixels)
        let lines = Self.share(of: Self.ink, in: pixels)
        XCTAssertGreaterThan(wing, 0.003, "the plane's terracotta wing is missing (share \(wing))")
        XCTAssertGreaterThan(lines, 0.006, "the plane's ink lines are missing (share \(lines))")
    }

    /// The icon drawn at 256×256 in sRGB, as RGBA bytes.
    private static func pixels(of image: NSImage, appearance name: NSAppearance.Name) -> [UInt8]? {
        let side = 256
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let appearance = NSAppearance(named: name) else { return nil }
        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        return Array(UnsafeBufferPointer(start: bytes, count: side * side * 4))
    }

    /// The fraction of all pixels that are opaque and close to `target`.
    private static func share(of target: RGB, in pixels: [UInt8]) -> Double {
        let count: Int = pixels.count / 4
        var hits = 0
        for index in 0..<count {
            let alpha = Double(pixels[index * 4 + 3])
            guard alpha > 200 else { continue }
            let red: Double = Double(pixels[index * 4]) - target.red
            let green: Double = Double(pixels[index * 4 + 1]) - target.green
            let blue: Double = Double(pixels[index * 4 + 2]) - target.blue
            let distance: Double = (red * red + green * green + blue * blue).squareRoot()
            if distance < 45 { hits += 1 }
        }
        return Double(hits) / Double(count)
    }
}
