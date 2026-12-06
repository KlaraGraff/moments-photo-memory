import Foundation
import XCTest
@testable import MomentsCore

final class PhotosAutoImportTimingTests: XCTestCase {
    private let timing = PhotosAutoImportTiming()
    private let launch = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        launch.addingTimeInterval(seconds)
    }

    func testNothingWaitingStartsNothing() {
        XCTAssertNil(timing.start(waitingSince: nil, lastChange: at(100), lastInput: nil, launchedAt: launch))
    }

    func testAPhotoFromICloudWaitsForPhotosToBeQuietForAMinute() {
        // One photo arrives at 100 s; Photos says nothing more.
        XCTAssertEqual(timing.start(waitingSince: at(100), lastChange: at(100), lastInput: nil, launchedAt: launch), at(160))
    }

    func testEachNewArrivalRestartsTheQuietMinute() {
        // Photos trickle in from 100 s to 190 s.
        XCTAssertEqual(timing.start(waitingSince: at(100), lastChange: at(190), lastInput: nil, launchedAt: launch), at(250))
    }

    func testALongSyncStillAddsPhotosAfterFiveMinutes() {
        // A photo every few seconds since 100 s: the first batch goes in at
        // 400 s rather than when the sync ends.
        XCTAssertEqual(timing.start(waitingSince: at(100), lastChange: at(390), lastInput: nil, launchedAt: launch), at(400))
    }

    func testPhotosFoundAtLaunchDoNotWaitForPhotosToBeQuiet() {
        // Found by the launch catch-up at 2 s: they go in once the opening
        // page has had its 6 seconds.
        XCTAssertEqual(timing.start(waitingSince: at(2), lastChange: nil, lastInput: nil, launchedAt: launch), at(6))
        XCTAssertEqual(timing.start(waitingSince: at(30), lastChange: nil, lastInput: nil, launchedAt: launch), at(30))
    }

    func testThePersonsClicksAndTypingHoldTheImportBack() {
        // Ready at 160 s, but the person typed at 158 s.
        XCTAssertEqual(timing.start(waitingSince: at(100), lastChange: at(100), lastInput: at(158), launchedAt: launch), at(168))
        // An old click changes nothing.
        XCTAssertEqual(timing.start(waitingSince: at(100), lastChange: at(100), lastInput: at(20), launchedAt: launch), at(160))
    }

    func testTypingKeepsHoldingEvenPastTheFiveMinutes() {
        // Nothing moves under the person's hands, however long they write.
        XCTAssertEqual(timing.start(waitingSince: at(100), lastChange: at(390), lastInput: at(1_000), launchedAt: launch), at(1_010))
    }

    func testImmediateTimingStartsAtOnce() {
        let now = at(42)
        XCTAssertEqual(PhotosAutoImportTiming.immediate.start(waitingSince: now, lastChange: now, lastInput: now, launchedAt: now), now)
    }
}
