import AppKit
import XCTest

/// Chapters with a made-up year (`-MomentsUITestLongStay`): a three-month
/// stay in another city shows as a long stay with its two weekend trips
/// under it, and four visits to a nearby town as one frequent place.
/// Screenshots, in Chinese, are kept as evidence.
final class MomentsLongStayUITests: XCTestCase {
    private let timeout: TimeInterval = 12

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testChaptersShowALongStayAndAFrequentPlace() {
        let app = XCUIApplication()
        app.launchArguments = ["-MomentsUITesting", "-MomentsUITestLongStay", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: timeout))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: timeout))

        let trips = element(app, "sidebar.trips")
        XCTAssertTrue(trips.waitForExistence(timeout: timeout), "Missing sidebar.trips")
        trips.click()

        // Found a few seconds after the page settles. The frequent place's
        // newest visit is the newest chapter, so it comes first.
        let often = card(app, prefix: "trips.card.often.")
        XCTAssertTrue(often.waitForExistence(timeout: 45), "No frequent place card")
        Thread.sleep(forTimeInterval: 1.0)
        capture(app, "longstay-01-chapters-evidence")

        // Further down: the long stay, with the trips made from it on its card.
        let stay = card(app, prefix: "trips.card.stay.")
        var scrolls = 0
        let shelf = element(app, "trips.shelf")
        while !stay.exists && scrolls < 8 {
            shelf.scroll(byDeltaX: 0, deltaY: -300)
            Thread.sleep(forTimeInterval: 0.5)
            scrolls += 1
        }
        XCTAssertTrue(stay.waitForExistence(timeout: timeout), "No long stay card")
        shelf.scroll(byDeltaX: 0, deltaY: -250)
        Thread.sleep(forTimeInterval: 0.8)
        capture(app, "longstay-02-stay-card-evidence")
        let outings = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "trips.stay.outing."))
        XCTAssertEqual(outings.count, 2, "two trips under the stay")

        // The name opens it; the rows under it open the trips made from it.
        let stayName = card(app, prefix: "trips.card.name.stay.")
        XCTAssertTrue(stayName.waitForExistence(timeout: timeout))
        stayName.click()
        if element(app, "window.back").waitForExistence(timeout: timeout) {
            Thread.sleep(forTimeInterval: 1.2)
            capture(app, "longstay-03-stay-opened-evidence")
            element(app, "window.back").click()
        }
    }

    private func card(_ app: XCUIApplication, prefix: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .firstMatch
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        XCTAssertEqual(app.state, .runningForeground, "Moments lost focus; stopping before clicking another app")
        return app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
