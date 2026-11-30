import Foundation

/// Finds "screen images" that Apple Photos did not mark as screenshots: an
/// order page saved from a shopping app, a screenshot forwarded through a chat
/// app (which drops the screenshot mark), a stitched long screenshot, a saved
/// receipt or document. They are hidden the same way screenshots are.
///
/// Only a photo with no place and nothing the person did to it is looked at,
/// and only a highly confident on-device classification of a screen, document
/// or receipt counts. A person or an outdoor scene in the picture keeps it.
/// Anything unsure stays.
public enum ScreenImageJudge {
    /// Bumped when the rules change, so photos checked under older rules are
    /// checked again.
    public static let rulesVersion = 1

    /// The classifier label for a screen. Enough on its own.
    public static let screenshotIdentifier = "screenshot"

    /// Labels for a page or a receipt. A camera photo of a ticket, a menu or a
    /// letter gets these too, so they count only with screen evidence: a
    /// little of the screenshot label, a phone-screen pixel size, or a long
    /// stitched image.
    public static let pageIdentifiers: Set<String> = [
        "document",
        "receipt",
        "printed_page"
    ]

    /// Every label that can hide a photo. Names from `VNClassifyImageRequest`.
    public static var screenIdentifiers: Set<String> { pageIdentifiers.union([screenshotIdentifier]) }

    /// Labels that mean a camera was there or someone is in the picture. One
    /// of these at `maximumSceneConfidence` or above keeps the photo.
    public static let sceneIdentifiers: Set<String> = [
        "people",
        "adult",
        "child",
        "baby",
        "crowd",
        "outdoor",
        "forest",
        "beach",
        "mountain",
        "sky",
        "park",
        "garden",
        "food",
        "animal"
    ]

    /// A screen label must reach this confidence before a photo is hidden.
    public static let minimumScreenConfidence: Float = 0.85
    /// A person or scene label at this confidence or above keeps the photo.
    public static let maximumSceneConfidence: Float = 0.3
    /// The screenshot label at this confidence is screen evidence for a page label.
    public static let screenEvidenceConfidence: Float = 0.3
    /// Long side over short side from which an image is a stitched long
    /// screenshot rather than a camera frame (the tallest phones are 2.2).
    public static let longImageRatio: Double = 2.5

    /// What is known about a photo before its picture is looked at.
    public struct Facts: Equatable, Sendable {
        public var isVideo: Bool
        public var isScreenshot: Bool
        public var isDeleted: Bool
        public var latitude: Double?
        public var longitude: Double?
        /// A place set by hand or found for the photo.
        public var hasPlace: Bool
        /// The person wrote about it, starred it or tagged it.
        public var hasPersonalTouch: Bool
        /// This Mac's person added it (a partner's photo is left alone).
        public var isOwnedHere: Bool
        /// The picture can be read on this Mac.
        public var hasLocalImage: Bool

        public init(
            isVideo: Bool = false,
            isScreenshot: Bool = false,
            isDeleted: Bool = false,
            latitude: Double? = nil,
            longitude: Double? = nil,
            hasPlace: Bool = false,
            hasPersonalTouch: Bool = false,
            isOwnedHere: Bool = true,
            hasLocalImage: Bool = true
        ) {
            self.isVideo = isVideo
            self.isScreenshot = isScreenshot
            self.isDeleted = isDeleted
            self.latitude = latitude
            self.longitude = longitude
            self.hasPlace = hasPlace
            self.hasPersonalTouch = hasPersonalTouch
            self.isOwnedHere = isOwnedHere
            self.hasLocalImage = hasLocalImage
        }

        /// A real coordinate; (0, 0) is what a missing one is sometimes stored as.
        public var hasLocation: Bool {
            guard let latitude, let longitude else { return false }
            return latitude != 0 || longitude != 0
        }
    }

    /// Whether the picture is worth classifying. Screen images carry no
    /// location; a photo with one came from a camera and is never looked at.
    public static func shouldCheck(_ facts: Facts) -> Bool {
        !facts.isVideo
            && !facts.isScreenshot
            && !facts.isDeleted
            && !facts.hasLocation
            && !facts.hasPlace
            && !facts.hasPersonalTouch
            && facts.isOwnedHere
            && facts.hasLocalImage
    }

    /// True only when the picture is highly likely a screen, and no person
    /// or scene label is present. `pixelWidth` and `pixelHeight` are the
    /// photo's own size (0 when unknown).
    public static func isScreenImage(
        _ observations: [(identifier: String, confidence: Float)],
        pixelWidth: Int = 0,
        pixelHeight: Int = 0
    ) -> Bool {
        var screenshot: Float = 0
        var page: Float = 0
        for observation in observations {
            let identifier = observation.identifier.lowercased()
            if sceneIdentifiers.contains(identifier), observation.confidence >= maximumSceneConfidence {
                return false
            }
            if identifier == screenshotIdentifier {
                screenshot = max(screenshot, observation.confidence)
            } else if pageIdentifiers.contains(identifier) {
                page = max(page, observation.confidence)
            }
        }
        if screenshot >= minimumScreenConfidence { return true }
        guard page >= minimumScreenConfidence else { return false }
        return screenshot >= screenEvidenceConfidence || hasScreenShape(pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

    /// A phone or tablet screen's pixel size or shape, or a long stitched image.
    public static func hasScreenShape(pixelWidth: Int, pixelHeight: Int) -> Bool {
        guard pixelWidth > 0, pixelHeight > 0 else { return false }
        let long = Double(max(pixelWidth, pixelHeight))
        let short = Double(min(pixelWidth, pixelHeight))
        if long / short >= longImageRatio { return true }
        let descriptor = MediaDescriptor(id: "", pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        return ScreenshotDetector().detect(descriptor).isScreenshot
    }
}
