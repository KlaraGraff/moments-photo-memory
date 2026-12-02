import CoreGraphics
import Foundation
import ImageIO

/// Images decoded where they are read, off the main thread, so that the
/// first time SwiftUI draws one there is nothing left to decode.
enum ImageDecoding {
    static func image(at url: URL) -> CGImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(decoded)
    }

    static func image(from data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(decoded)
    }

    private static func decoded(_ source: CGImageSource) -> CGImage? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }
}
