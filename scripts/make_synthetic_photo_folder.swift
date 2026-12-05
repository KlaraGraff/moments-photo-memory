// Writes a folder of many synthetic camera-sized JPEGs for the page probe's
// folder import ("folder import" in PageProbe): EXIF capture dates over one
// year, a few photos a day, and GPS near 0,0 with some days farther away,
// so the import finds trips. Everything is generated; no real photos,
// places or people.
//
// Usage: swift scripts/make_synthetic_photo_folder.swift <output-folder> <count> [<width> <height>]
// Width and height default to 4032 x 3024, a phone camera's size, so reading
// and scaling cost what a real photo costs. The output folder must be outside
// the repository.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 5,
      let count = Int(arguments[2]), count > 0,
      let width = arguments.count == 5 ? Int(arguments[3]) : 4032,
      let height = arguments.count == 5 ? Int(arguments[4]) : 3024,
      width >= 64, height >= 64 else {
    FileHandle.standardError.write("usage: swift scripts/make_synthetic_photo_folder.swift <output-folder> <count> [<width> <height>]\n".data(using: .utf8)!)
    exit(2)
}
let output = URL(fileURLWithPath: arguments[1]).standardizedFileURL
let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
// Resolve symlinks of the deepest existing ancestor and compare without case,
// since macOS volumes are usually case-insensitive.
func resolvedPath(_ url: URL) -> String {
    var existing = url
    var rest: [String] = []
    while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
        rest.insert(existing.lastPathComponent, at: 0)
        existing.deleteLastPathComponent()
    }
    var resolved = existing.resolvingSymlinksInPath()
    for component in rest { resolved.appendPathComponent(component) }
    return resolved.path.lowercased()
}
guard !resolvedPath(output).hasPrefix(resolvedPath(repoRoot) + "/"), resolvedPath(output) != resolvedPath(repoRoot) else {
    FileHandle.standardError.write("Refusing to write photos inside the repository.\n".data(using: .utf8)!)
    exit(2)
}
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

/// A fixed sequence, so the same count always writes the same folder.
struct Sequence64 {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

var random = Sequence64(state: 42)
let colorSpace = CGColorSpaceCreateDeviceRGB()

func image() -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    let top = CGColor(red: random.next(), green: random.next(), blue: random.next(), alpha: 1)
    let bottom = CGColor(red: random.next(), green: random.next(), blue: random.next(), alpha: 1)
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [top, bottom] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: Double(width) * random.next(), y: Double(height)), options: [])
    // Shapes in different places, so no two photos look alike to the
    // perceptual hash, and a little texture for the JPEG to keep.
    for _ in 0..<12 {
        context.setFillColor(CGColor(red: random.next(), green: random.next(), blue: random.next(), alpha: 0.4 + 0.6 * random.next()))
        let rect = CGRect(
            x: Double(width) * random.next(), y: Double(height) * random.next(),
            width: Double(width) * (0.05 + 0.4 * random.next()), height: Double(height) * (0.05 + 0.4 * random.next())
        )
        if random.next() < 0.5 { context.fillEllipse(in: rect) } else { context.fill(rect) }
    }
    context.setStrokeColor(CGColor(gray: random.next(), alpha: 0.5))
    context.setLineWidth(3)
    for line in 0..<40 {
        let y = Double(height) * Double(line) / 40
        context.move(to: CGPoint(x: 0, y: y))
        context.addLine(to: CGPoint(x: Double(width), y: y + Double(height) * (random.next() - 0.5) * 0.1))
    }
    context.strokePath()
    return context.makeImage()!
}

let formatter = DateFormatter()
formatter.locale = Locale(identifier: "en_US_POSIX")
formatter.timeZone = TimeZone(identifier: "UTC")
formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
// Review run only: SYNTHETIC_DAY_OFFSET moves the first day later.
let dayOffset = Double(ProcessInfo.processInfo.environment["SYNTHETIC_DAY_OFFSET"].flatMap { Int($0) } ?? 0)
let yearStart = Date(timeIntervalSince1970: 1_704_067_200 + dayOffset * 86_400) // 2024-01-01 UTC
// About eight photos a day: the folder covers count / 8 days of one year,
// and about one day in six is "away" (farther from 0,0), in runs of days.
let days = max(1, min(366, count / 8))
var written = 0
for index in 0..<count {
    let day = index * days / count
    let away = (day / 3) % 6 == 5
    let base = (lat: away ? 0.35 : 0.01, lon: away ? 0.42 : 0.02)
    let seconds = Double(day) * 86_400 + 8 * 3_600 + Double(index % 8) * 1_500 + 300 * random.next()
    let date = formatter.string(from: yearStart.addingTimeInterval(seconds))
    let lat = base.lat + 0.01 * random.next()
    let lon = base.lon + 0.01 * random.next()
    let properties: [CFString: Any] = [
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: date,
            kCGImagePropertyExifDateTimeDigitized: date,
            kCGImagePropertyExifOffsetTimeOriginal: "+00:00"
        ],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: lat,
            kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: lon,
            kCGImagePropertyGPSLongitudeRef: "E"
        ],
        kCGImageDestinationLossyCompressionQuality: 0.85
    ]
    let url = output.appendingPathComponent(String(format: "IMG_%05d.jpg", index + 1))
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        fatalError("Cannot create \(url.lastPathComponent)")
    }
    CGImageDestinationAddImage(destination, image(), properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write \(url.lastPathComponent)") }
    written += 1
}
print("Wrote \(written) synthetic \(width)x\(height) photos over \(days) days to \(output.path)")
