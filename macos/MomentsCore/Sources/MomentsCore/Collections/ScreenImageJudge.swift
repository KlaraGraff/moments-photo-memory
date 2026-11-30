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

    /// Classifier labels that mean a screen, a page or a receipt rather than
    /// a camera photo. Names from `VNClassifyImageRequest`'s taxonomy.
    public static let screenIdentifiers: Set<String> = [
        "screenshot",
        "document",
        "receipt",
        "printed_page"
    ]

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

    /// True only when a screen label is highly confident and no person or
    /// scene label is present.
    public static func isScreenImage(_ observations: [(identifier: String, confidence: Float)]) -> Bool {
        var screen = false
        for observation in observations {
            let identifier = observation.identifier.lowercased()
            if sceneIdentifiers.contains(identifier), observation.confidence >= maximumSceneConfidence {
                return false
            }
            if screenIdentifiers.contains(identifier), observation.confidence >= minimumScreenConfidence {
                screen = true
            }
        }
        return screen
    }
}
