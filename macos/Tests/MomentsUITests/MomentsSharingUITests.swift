import XCTest

/// The Sharing page when iCloud storage is full says whose storage it is and
/// that the changes wait on this Mac. Nothing talks to iCloud: the app is
/// started as if CloudKit had refused saves for lack of space.
final class MomentsSharingUITests: XCTestCase {
    private let launchTimeout: TimeInterval = 30

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testOwnFullICloudIsNamedAndChangesWaitOnThisMac() {
        let app = launch(storageFull: "own")
        let line = syncLine(in: app, containing: "你的 iCloud 空间已满")
        XCTAssertTrue(line.label.contains("自动补传") || (line.value as? String ?? "").contains("自动补传"), "The line does not say the changes upload later")
        capture(app, named: "sharing-storage-full-01-own-evidence")
        app.terminate()
    }

    func testTheSharersFullICloudIsNamedOnThePartnersMac() {
        let app = launch(storageFull: "sharer")
        let line = syncLine(in: app, containing: "对方 的 iCloud 空间已满")
        XCTAssertTrue(line.label.contains("共享的旅行存在那里") || (line.value as? String ?? "").contains("共享的旅行存在那里"), "The line does not say the share uses the other person's storage")
        capture(app, named: "sharing-storage-full-02-sharer-evidence")
        app.terminate()
    }

    // MARK: Helpers

    private func launch(storageFull: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-MomentsUITesting", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "-MomentsUITestStorageFull", storageFull
        ]
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: launchTimeout), "Moments is not the frontmost app")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: launchTimeout), "Moments opened no window")
        app.typeKey(",", modifierFlags: .command)
        return app
    }

    /// The sync line on the Sharing section of Settings.
    private func syncLine(in app: XCUIApplication, containing text: String) -> XCUIElement {
        let page = app.descendants(matching: .any).matching(identifier: "settings.page").firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: launchTimeout), "Settings did not open")
        let match = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let line = app.staticTexts.matching(match).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: launchTimeout), "Settings shows no \"\(text)\" line")
        return line
    }

    private func capture(_ app: XCUIApplication, named name: String) {
        let window = app.windows.containing(.any, identifier: "settings.page").firstMatch
        let attachment = XCTAttachment(screenshot: window.exists ? window.screenshot() : app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
