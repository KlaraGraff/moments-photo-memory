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
    public static let rulesVersion = 2

    /// The classifier label for a screen. Enough on its own.
    public static let screenshotIdentifier = "screenshot"

    /// Labels for a page or a receipt. A camera photo of a ticket, a menu or a
    /// letter gets these too, so they count only with screen evidence: a
    /// little of the screenshot label, or a phone screen's tall shape.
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
    /// When the screenshot label is at least this sure, it is enough together
    /// with a page label as sure, or with a phone screen's shape. Vision
    /// scores a phone order page about 0.84 for both screenshot and document
    /// (measured 2026-11-30 on the owner's Mac on a synthetic page), just
    /// under `minimumScreenConfidence`; a camera photo of a page scores high
    /// for document only.
    public static let pairedScreenConfidence: Float = 0.6
    /// Long side over short side from which an image has a phone screen's
    /// shape (iPhones are 2.17, tall Android phones 2.22) rather than a
    /// camera frame's (4:3 is 1.33, 16:9 is 1.78).
    public static let phoneScreenRatio: Double = 2.0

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
        let screenShaped = hasScreenShape(pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        // Sure it is a screen.
        if screenshot >= minimumScreenConfidence { return true }
        // Fairly sure it is a screen, and either a page or a screen's shape agrees.
        if screenshot >= pairedScreenConfidence, page >= pairedScreenConfidence || screenShaped { return true }
        // Sure it is a page, with some sign of a screen.
        guard page >= minimumScreenConfidence else { return false }
        return screenshot >= screenEvidenceConfidence || screenShaped
    }

    /// A modern phone screen's shape (19.5:9 and taller) or a long stitched
    /// image. 3:4 and 16:9 do not count: a camera photo forwarded through a
    /// chat app is shrunk to exactly those shapes.
    public static func hasScreenShape(pixelWidth: Int, pixelHeight: Int) -> Bool {
        guard pixelWidth > 0, pixelHeight > 0 else { return false }
        let long = Double(max(pixelWidth, pixelHeight))
        let short = Double(min(pixelWidth, pixelHeight))
        return long / short >= phoneScreenRatio
    }
}
