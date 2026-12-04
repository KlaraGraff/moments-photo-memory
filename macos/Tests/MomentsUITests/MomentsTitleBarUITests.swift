import XCTest

/// As in every Apple app, a double click on the window's top bar (the page
/// title, the empty toolbar) does what System Settings ▸ Desktop & Dock says,
/// zoom by default, on every page. Toolbar controls and the page's own rows
/// below the bar keep their clicks.
final class MomentsTitleBarUITests: XCTestCase {
    private let launchTimeout: TimeInterval = 30

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    func testDoubleClickOnTheTopBarZoomsTheWindow() throws {
        let setting = UserDefaults(suiteName: UserDefaults.globalDomain)?.string(forKey: "AppleActionOnDoubleClick")
        if setting == "Minimize" || setting == "None" {
            throw XCTSkip("This Mac is set to \(setting ?? "") on a title bar double click")
        }
        // Either way the window zooms once and only once per double click:
        // the frame checks in `checkTopBar` fail if both AppKit and the app
        // acted (the second zoom undoes the first). On the GitHub Mac
        // (macOS 15) AppKit zooms; on macOS 27 (maple's Mac and the
        // self-hosted runner) AppKit leaves the page title alone and the
        // app's own fallback zooms, which is what it is for.
        checkTopBar(extraArguments: [], expect: nil)
    }

    /// As on maple's Mac, where AppKit's own title bar double click left the
    /// window alone: the app does the action itself.
    func testDoubleClickZoomsWhenAppKitDoesNothing() {
        checkTopBar(extraArguments: ["-AppleActionOnDoubleClick", "None", "-MomentsUITestTitleBarAction", "Maximize"], expect: "performed")
    }

    private func checkTopBar(extraArguments: [String], expect: String?) {
        let log = "/tmp/moments-titlebar-\(UUID().uuidString).log"
        let app = XCUIApplication()
        app.launchArguments = ["-MomentsUITesting", "-MomentsUITestPeople", "-MomentsUITestTitleBarLog", log, "-AppleLanguages", "(en)", "-AppleLocale", "en"] + extraArguments
        app.launch()
        app.activate()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: launchTimeout))
        let title = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 260, dy: 26))

        // The page title, on every page.
        for page in ["sidebar.trips", "sidebar.library"] {
            let item = element(in: app, identifier: page)
            XCTAssertTrue(item.waitForExistence(timeout: launchTimeout), "Missing \(page)")
            item.click()
            Thread.sleep(forTimeInterval: 1)
            assertDoubleClickTogglesZoom(window, at: title, "the title on \(page)")
        }

        // The row of faces over the photos; its right end is empty.
        let faces = element(in: app, identifier: "library.people")
        XCTAssertTrue(faces.waitForExistence(timeout: launchTimeout), "The Library shows no faces over the photos")
        for size in ["small", "large"] {
            Thread.sleep(forTimeInterval: 1)
            assertDoubleClickTogglesZoom(window, at: title, "the Library title (\(size) window)")
            // The Library's own row under the bar is page content.
            let row = window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: faces.frame.maxX - 40 - window.frame.minX, dy: faces.frame.midY - window.frame.minY))
            assertDoubleClickLeavesWindow(window, at: row, "the Library's row of faces (\(size) window)")
            // A toolbar control is that control's.
            let search = app.searchFields.firstMatch
            if search.exists {
                assertDoubleClickLeavesWindow(window, at: search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), "the search field (\(size) window)")
                app.typeKey(.escape, modifierFlags: [])
            }
            if size == "small" {
                let before = window.frame
                title.doubleClick()
                Thread.sleep(forTimeInterval: 1.2)
                XCTAssertNotEqual(window.frame, before, "Could not zoom the window for the large pass")
            }
        }

        let report = (try? String(contentsOfFile: log, encoding: .utf8)) ?? "(no log)"
        print("TITLEBAR-LOG-BEGIN\n\(report)\nTITLEBAR-LOG-END")
        if report != "(no log)" {
            // Every double click on the bar that the app took ends in one
            // outcome: AppKit acted, or the app did.
            let lines: [Substring] = report.split(separator: "\n")
            let taken: Int = lines.filter { (line: Substring) -> Bool in line.hasPrefix("handled ") }.count
            let outcomes: [Substring] = lines.filter { (line: Substring) -> Bool in
                line.hasPrefix("left to AppKit ") || line.hasPrefix("performed ")
            }
            XCTAssertEqual(outcomes.count, taken, report)
            if let expect {
                XCTAssertTrue(outcomes.allSatisfy { (line: Substring) -> Bool in line.hasPrefix(expect) }, report)
            }
        }
    }

    /// Double-clicks twice: the window changes size once, then goes back.
    private func assertDoubleClickTogglesZoom(_ window: XCUIElement, at point: XCUICoordinate, _ place: String) {
        let before = window.frame
        point.doubleClick()
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertNotEqual(window.frame, before, "A double click on \(place) did not zoom the window")
        point.doubleClick()
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(window.frame, before, "A second double click on \(place) did not restore the window")
    }

    private func assertDoubleClickLeavesWindow(_ window: XCUIElement, at point: XCUICoordinate, _ place: String) {
        let before = window.frame
        point.doubleClick()
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(window.frame, before, "A double click on \(place) resized the window")
    }

    private func element(in app: XCUIApplication, identifier: String) -> XCUIElement {
        XCTAssertEqual(app.state, .runningForeground, "Moments lost focus; stopping before clicking another app")
        return app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
