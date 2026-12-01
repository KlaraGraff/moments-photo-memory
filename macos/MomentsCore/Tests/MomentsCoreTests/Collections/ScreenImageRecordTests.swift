import Foundation
import XCTest
@testable import MomentsCore

/// What Moments hid on its own, and what the person brought back. Synthetic ids only.
final class ScreenImageRecordTests: XCTestCase {
    func testHiddenPhotosAreListedInTheGivenOrder() {
        var record = ScreenImageRecord()
        record.noteHidden(["synthetic-order-page", "synthetic-receipt"])

        let screenshots: [String] = ["synthetic-system-screenshot", "synthetic-receipt", "synthetic-order-page"]
        XCTAssertEqual(record.autoHidden(among: screenshots), ["synthetic-receipt", "synthetic-order-page"], "a screenshot Photos marked is not listed")
        XCTAssertEqual(record.autoHidden(among: ["synthetic-system-screenshot"]), [], "nothing hidden by Moments: no list")
    }

    func testABroughtBackPhotoLeavesTheListAndIsNeverNotedAgain() {
        var record = ScreenImageRecord()
        record.noteHidden(["synthetic-order-page", "synthetic-receipt"])

        record.keep(["synthetic-order-page"])
        XCTAssertEqual(record.hidden, ["synthetic-receipt"])
        XCTAssertTrue(record.isKept("synthetic-order-page"))
        XCTAssertFalse(record.isKept("synthetic-receipt"))

        // A later pass, or the older checks file, names it again.
        record.noteHidden(["synthetic-order-page", "synthetic-ticket"])
        XCTAssertEqual(record.hidden, ["synthetic-receipt", "synthetic-ticket"])
        XCTAssertEqual(record.autoHidden(among: ["synthetic-order-page", "synthetic-receipt"]), ["synthetic-receipt"])
    }

    func testTheRecordReadsBackAsWritten() {
        var record = ScreenImageRecord()
        record.noteHidden(["b", "a", "c"])
        record.keep(["c"])

        let text: String = record.encoded()
        XCTAssertEqual(text, #"{"hidden":["a","b"],"kept":["c"]}"#, "sorted, so the same record always reads the same")
        XCTAssertEqual(ScreenImageRecord.decode(text), record)
    }

    func testNothingStoredOrUnreadableIsEmpty() {
        XCTAssertEqual(ScreenImageRecord.decode(nil), ScreenImageRecord())
        XCTAssertEqual(ScreenImageRecord.decode("not json"), ScreenImageRecord())
        XCTAssertEqual(ScreenImageRecord(hidden: ["x"], kept: ["x"]).hidden, [], "kept wins over hidden")
    }
}
