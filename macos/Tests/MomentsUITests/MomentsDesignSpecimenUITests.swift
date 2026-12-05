import XCTest

/// Debug-only design specimen: one screenshot per section, proposed values
/// beside today's, for the owner to judge on real rendering.
final class MomentsDesignSpecimenUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    func testDesignSpecimenSections() {
        let sections: [String] = ["titles", "text", "status", "radius", "banner", "empty", "sheet"]
        for section in sections {
            let app = XCUIApplication()
            app.launchArguments = ["-MomentsUITesting", "-MomentsDesignSpecimen", section,
                                   "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            app.launch()
            app.activate()
            let window: XCUIElement = app.windows.firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 15), "No window for \(section)")
            Thread.sleep(forTimeInterval: 1.0)
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = "specimen-\(section)-evidence"
            attachment.lifetime = .keepAlways
            add(attachment)
            app.terminate()
        }
    }
}
