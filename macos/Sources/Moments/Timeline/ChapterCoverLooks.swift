import CoreGraphics
import Foundation
import ImageIO
import MomentsCore
import Vision

/// What the device sees in a photo's thumbnail when it picks a chapter's
/// cover (`CoverRanking`): Vision's aesthetics score and whether it is a
/// utility image, how sharp it is, and where the eye goes. Runs off the main
/// thread, on thumbnails already on the device, on the Mac and the iPhone.
enum ChapterCoverLooks {
    /// Vision's aesthetics scoring (macOS 15, iOS 18) gives no score on
    /// this device: it threw the last time it was asked. The look then
    /// stands on sharpness alone, and Vision is not asked again this launch.
    private static let scoring = ScoringState()

    private final class ScoringState: @unchecked Sendable {
        private let lock = NSLock()
        private var failed = false
        var isOff: Bool {
            lock.lock()
            defer { lock.unlock() }
            return failed
        }
        func turnOff() {
            lock.lock()
            failed = true
            lock.unlock()
        }
    }

    /// The look of one thumbnail.
    static func look(at image: CGImage) -> CoverLook {
        var look = CoverLook(sharpness: ImageSharpness.laplacianVariance(of: image))
        if let scores = aesthetics(of: image) {
            look.aesthetics = scores.overall
            look.isUtility = scores.isUtility
        }
        return look
    }

    /// Vision's overall score (-1 to 1) and its utility verdict, or nil when
    /// this device cannot score.
    static func aesthetics(of image: CGImage) -> (overall: Double, isUtility: Bool)? {
        guard !scoring.isOff else { return nil }
        let request = VNCalculateImageAestheticsScoresRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            scoring.turnOff()
            MomentsLog.error(.trips, "cover-aesthetics-unavailable", error: error)
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        return (Double(observation.overallScore), observation.isUtility)
    }

    /// Where the eye goes: the middle of what Vision's attention saliency
    /// finds, 0 to 1 from the top left. Nil when it finds nothing; the
    /// picture is then centred.
    static func focus(of image: CGImage) -> CoverFocus? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil,
              let objects = request.results?.first?.salientObjects, !objects.isEmpty else { return nil }
        let box: CGRect = objects.dropFirst().reduce(objects[0].boundingBox) { (union: CGRect, object: VNRectangleObservation) -> CGRect in
            union.union(object.boundingBox)
        }
        // Vision's boxes start at the bottom left.
        return CoverFocus(x: Double(box.midX), y: 1 - Double(box.midY))
    }

    /// The thumbnail as a JPEG of at most `CoverPrompt.maximumPixels` on the
    /// long edge, made from the pixels alone: it carries no EXIF, place or
    /// date.
    static func jpeg(_ image: CGImage, maximumPixels: Int = CoverPrompt.maximumPixels) -> Data? {
        let longest: Int = max(image.width, image.height)
        var source: CGImage = image
        if longest > maximumPixels {
            let scale: Double = Double(maximumPixels) / Double(longest)
            let width: Int = max(1, Int((Double(image.width) * scale).rounded()))
            let height: Int = max(1, Int((Double(image.height) * scale).rounded()))
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { return nil }
            source = scaled
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, source, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

/// How sharp a picture is, for telling blurred photos from sharp ones.
enum ImageSharpness {
    /// Variance of the Laplacian on a grey copy 512 pixels across: low for
    /// a blurred picture, high for a sharp one.
    static func laplacianVariance(of image: CGImage) -> Double {
        let width = 512
        let height = max(8, Int(Double(width) * Double(image.height) / Double(max(1, image.width))))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return 0 }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0
        var squares = 0.0
        var count = 0.0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let center = Int(pixels[y * width + x])
                let value = Int(pixels[(y - 1) * width + x]) + Int(pixels[(y + 1) * width + x])
                    + Int(pixels[y * width + x - 1]) + Int(pixels[y * width + x + 1]) - 4 * center
                let laplacian = Double(value)
                sum += laplacian
                squares += laplacian * laplacian
                count += 1
            }
        }
        guard count > 0 else { return 0 }
        let mean = sum / count
        return squares / count - mean * mean
    }
}
