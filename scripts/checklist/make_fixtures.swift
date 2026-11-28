// Writes the synthetic folders the Mac checklist imports. Every picture is
// drawn here: stripes, a label and a shade, EXIF dates in 2001, GPS near 0,0.
// Fine stripes make a full-size original look sharp and a thumbnail blurry
// when the viewer zooms in. No real photos, places or people.
// Usage: swift make_fixtures.swift <output-folder>
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
try? fm.removeItem(at: output)
try fm.createDirectory(at: output, withIntermediateDirectories: true)
var serial = 0

func picture(_ label: String, width: Int = 2400, height: Int = 1600) -> CGImage {
    serial += 1
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let hue = Double(serial % 12) / 12
    let base = NSColor(calibratedHue: hue, saturation: 0.35, brightness: 0.85, alpha: 1)
    ctx.setFillColor(base.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // One-pixel stripes in the middle third.
    ctx.setFillColor(NSColor.black.cgColor)
    var x = width / 3
    while x < 2 * width / 3 { ctx.fill(CGRect(x: x, y: height / 3, width: 1, height: height / 3)); x += 3 }
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
    let big: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: CGFloat(height) / 8), .foregroundColor: NSColor.black]
    NSAttributedString(string: label, attributes: big).draw(at: CGPoint(x: width / 20, y: height * 3 / 4))
    let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]
    NSAttributedString(string: "fine print \(label) #\(serial) – sharp only at full size", attributes: small).draw(at: CGPoint(x: width / 3, y: height / 3 - 24))
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

func properties(_ index: Int) -> [CFString: Any] {
    let date = String(format: "2001:0%d:%02d 1%d:00:00", 1 + index % 8, 1 + index % 27, index % 10)
    return [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 0.001 * Double(index % 7), kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 0.001 * Double(index % 5), kCGImagePropertyGPSLongitudeRef: "E",
        ],
    ]
}

@discardableResult
func write(_ image: CGImage, to url: URL, type: UTType, index: Int) -> Bool {
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
        print("FIXTURE cannot write \(type.identifier) at \(url.lastPathComponent)"); return false
    }
    var props = properties(index)
    if type == .gif { props = [:] }
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    let ok = CGImageDestinationFinalize(dest)
    print("FIXTURE \(ok ? "wrote" : "FAILED") \(url.path.replacingOccurrences(of: output.path, with: "<fixtures>"))")
    return ok
}

var index = 0
func jpeg(_ folder: String, _ name: String, _ label: String, width: Int = 2400, height: Int = 1600) {
    index += 1
    write(picture(label, width: width, height: height), to: output.appendingPathComponent(folder).appendingPathComponent(name), type: .jpeg, index: index)
}

// #210 items 3 and 4: two folders that go on a disk image.
for i in 1...3 { jpeg("drive/Synthetic Trip A", "a\(i).jpg", "Trip A \(i)") }
for i in 1...2 { jpeg("drive/Synthetic Trip B", "b\(i).jpg", "Trip B \(i)") }
// #210 item 1: a folder to drag in, and loose photos (two are dragged).
for i in 1...2 { jpeg("drag/Synthetic Drag Folder", "d\(i).jpg", "Drag \(i)") }
for i in 1...4 { jpeg("drag/Loose", "loose\(i).jpg", "Loose \(i)") }
// #210 item 5: a folder that moves on the same disk.
for i in 1...2 { jpeg("move/Synthetic Moving Trip", "m\(i).jpg", "Moves \(i)") }
// #210 item 6: a larger folder, so an import is still running for a screenshot.
for i in 1...900 { jpeg("big/Synthetic Big Trip", String(format: "big%03d.jpg", i), "Big \(i)", width: 1600, height: 1200) }

// #210 item 2: one of each new format, plus a RAW+JPEG pair (the DNGs come
// from make_dng.py; HEIC and WebP may need sips and cwebp, see the workflow).
let formats = output.appendingPathComponent("formats/Synthetic Formats")
index += 1; write(picture("TIFF"), to: formats.appendingPathComponent("tiff-photo.tiff"), type: .tiff, index: index)
index += 1; write(picture("GIF", width: 800, height: 600), to: formats.appendingPathComponent("gif-photo.gif"), type: .gif, index: index)
index += 1
let heicOK = write(picture("HEIC"), to: formats.appendingPathComponent("heic-photo.heic"), type: .heic, index: index)
if !heicOK { try? fm.removeItem(at: formats.appendingPathComponent("heic-photo.heic")) }
index += 1; write(picture("WEBP source"), to: output.appendingPathComponent("webp-source.png"), type: .png, index: index)
index += 1; write(picture("HEIC source"), to: output.appendingPathComponent("heic-source.jpg"), type: .jpeg, index: index)
index += 1; write(picture("RAW pair JPEG"), to: formats.appendingPathComponent("pair.jpg"), type: .jpeg, index: index)
print("FIXTURE types ImageIO can write: \((CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).joined(separator: " "))")
