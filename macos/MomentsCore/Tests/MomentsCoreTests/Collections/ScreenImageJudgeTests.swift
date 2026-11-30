import Foundation
import XCTest
@testable import MomentsCore

final class ScreenImageJudgeTests: XCTestCase {
    func testAConfidentScreenLabelWithNoSceneIsAScreenImage() {
        let order: [(identifier: String, confidence: Float)] = [
            (identifier: "screenshot", confidence: 0.93),
            (identifier: "document", confidence: 0.41)
        ]
        XCTAssertTrue(ScreenImageJudge.isScreenImage(order))

        // A sure screenshot label needs nothing else.
        XCTAssertTrue(ScreenImageJudge.isScreenImage(order, pixelWidth: 4_032, pixelHeight: 3_024))
    }

    func testAnUnsureLabelKeepsThePhoto() {
        let unsure: [(identifier: String, confidence: Float)] = [
            (identifier: "screenshot", confidence: 0.59),
            (identifier: "document", confidence: 0.84)
        ]
        XCTAssertFalse(ScreenImageJudge.isScreenImage(unsure))
        // Fairly sure of a screen, but nothing else agrees: a 4:3 picture, no page label.
        let screenOnly: [(identifier: String, confidence: Float)] = [(identifier: "screenshot", confidence: 0.7)]
        XCTAssertFalse(ScreenImageJudge.isScreenImage(screenOnly, pixelWidth: 4_032, pixelHeight: 3_024))
        XCTAssertFalse(ScreenImageJudge.isScreenImage([]))
    }

    func testAPersonOrSceneKeepsThePhotoEvenWhenAScreenLabelIsSure() {
        let menuWithFriends: [(identifier: String, confidence: Float)] = [
            (identifier: "document", confidence: 0.95),
            (identifier: "people", confidence: 0.35)
        ]
        XCTAssertFalse(ScreenImageJudge.isScreenImage(menuWithFriends))

        let signOutdoors: [(identifier: String, confidence: Float)] = [
            (identifier: "Outdoor", confidence: 0.5),
            (identifier: "printed_page", confidence: 0.9)
        ]
        XCTAssertFalse(ScreenImageJudge.isScreenImage(signOutdoors, pixelWidth: 1_170, pixelHeight: 2_532))
    }

    /// What Vision gave a synthetic phone order page on the owner's Mac
    /// (2026-11-30): both labels just under the sure threshold.
    func testAScreenAndPageLabelThatAgreeAreEnough() {
        let orderPage: [(identifier: String, confidence: Float)] = [
            (identifier: "document", confidence: 0.84),
            (identifier: "screenshot", confidence: 0.84),
            (identifier: "printed_page", confidence: 0.07)
        ]
        XCTAssertTrue(ScreenImageJudge.isScreenImage(orderPage, pixelWidth: 1_170, pixelHeight: 2_532))
        XCTAssertTrue(ScreenImageJudge.isScreenImage(orderPage, pixelWidth: 1_080, pixelHeight: 1_440), "forwarded and shrunk, still both labels")
        let screenShaped: [(identifier: String, confidence: Float)] = [(identifier: "screenshot", confidence: 0.7)]
        XCTAssertTrue(ScreenImageJudge.isScreenImage(screenShaped, pixelWidth: 1_170, pixelHeight: 2_532))
        // A camera photo of a letter: page label sure, screenshot label low.
        let letter: [(identifier: String, confidence: Float)] = [
            (identifier: "document", confidence: 0.92),
            (identifier: "screenshot", confidence: 0.2)
        ]
        XCTAssertFalse(ScreenImageJudge.isScreenImage(letter, pixelWidth: 1_080, pixelHeight: 1_440))
    }

    func testAPageLabelNeedsScreenEvidence() {
        let receipt: [(identifier: String, confidence: Float)] = [(identifier: "receipt", confidence: 0.9)]
        // A camera photo of a receipt: 4:3, no screenshot label.
        XCTAssertFalse(ScreenImageJudge.isScreenImage(receipt, pixelWidth: 4_032, pixelHeight: 3_024))
        XCTAssertFalse(ScreenImageJudge.isScreenImage(receipt))
        // A camera photo forwarded through a chat app: shrunk to 3:4 or 16:9.
        XCTAssertFalse(ScreenImageJudge.isScreenImage(receipt, pixelWidth: 1_080, pixelHeight: 1_440))
        XCTAssertFalse(ScreenImageJudge.isScreenImage(receipt, pixelWidth: 1_440, pixelHeight: 1_080))
        XCTAssertFalse(ScreenImageJudge.isScreenImage(receipt, pixelWidth: 1_080, pixelHeight: 1_920))
        XCTAssertFalse(ScreenImageJudge.isScreenImage(receipt, pixelWidth: 1_536, pixelHeight: 2_048))
        // A phone screen's shape, a long stitched image, or a little of the screenshot label.
        XCTAssertTrue(ScreenImageJudge.isScreenImage(receipt, pixelWidth: 1_170, pixelHeight: 2_532))
        XCTAssertTrue(ScreenImageJudge.isScreenImage(receipt, pixelWidth: 1_080, pixelHeight: 6_000))
        let withScreenHint: [(identifier: String, confidence: Float)] = [
            (identifier: "document", confidence: 0.9),
            (identifier: "screenshot", confidence: 0.35)
        ]
        XCTAssertTrue(ScreenImageJudge.isScreenImage(withScreenHint, pixelWidth: 4_032, pixelHeight: 3_024))
    }

    func testOtherLabelsNeverHideAPhoto() {
        let drawing: [(identifier: String, confidence: Float)] = [
            (identifier: "illustrations", confidence: 0.97),
            (identifier: "handwriting", confidence: 0.92)
        ]
        XCTAssertFalse(ScreenImageJudge.isScreenImage(drawing))
    }

    func testOnlyAPlacelessUntouchedStillOfMineIsChecked() {
        XCTAssertTrue(ScreenImageJudge.shouldCheck(.init()))
        XCTAssertTrue(ScreenImageJudge.shouldCheck(.init(latitude: 0, longitude: 0)))

        XCTAssertFalse(ScreenImageJudge.shouldCheck(.init(latitude: 33.5, longitude: -7.6)))
        XCTAssertFalse(ScreenImageJudge.shouldCheck(.init(hasPlace: true)))
        XCTAssertFalse(ScreenImageJudge.shouldCheck(.init(isVideo: true)))
        XCTAssertFalse(ScreenImageJudge.shouldCheck(.init(isScreenshot: true)))
        XCTAssertFalse(ScreenImageJudge.shouldCheck(.init(isDeleted: true)))
        XCTAssertFalse(ScreenImageJudge.shouldCheck(.init(hasPersonalTouch: true)))
        XCTAssertFalse(ScreenImageJudge.shouldCheck(.init(isOwnedHere: false)))
        XCTAssertFalse(ScreenImageJudge.shouldCheck(.init(hasLocalImage: false)))
    }
}
