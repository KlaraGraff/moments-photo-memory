import XCTest
@testable import MomentsCore

final class MemoryCardPlacementTests: XCTestCase {
    func testGrowsDownwardWhenTheWholeCardFitsBelow() {
        XCTAssertFalse(MemoryCardPlacement.growsUpward(lineTop: 200, lineBottom: 220, visibleTop: 52, visibleBottom: 600, cardHeight: 160))
    }

    func testGrowsDownwardWhenItExactlyFits() {
        XCTAssertFalse(MemoryCardPlacement.growsUpward(lineTop: 440, lineBottom: 460, visibleTop: 52, visibleBottom: 600, cardHeight: 160))
    }

    func testGrowsUpwardNearTheBottomOfTheWindow() {
        XCTAssertTrue(MemoryCardPlacement.growsUpward(lineTop: 540, lineBottom: 560, visibleTop: 52, visibleBottom: 600, cardHeight: 160))
    }

    func testStaysDownwardWhenThereIsEvenLessRoomAbove() {
        // A very short window: neither side fits, and below is the larger.
        XCTAssertFalse(MemoryCardPlacement.growsUpward(lineTop: 120, lineBottom: 140, visibleTop: 52, visibleBottom: 250, cardHeight: 160))
    }

    func testALinePartlyBelowTheWindowGrowsUpward() {
        XCTAssertTrue(MemoryCardPlacement.growsUpward(lineTop: 590, lineBottom: 610, visibleTop: 52, visibleBottom: 600, cardHeight: 160))
    }
}
