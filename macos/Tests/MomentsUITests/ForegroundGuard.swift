import XCTest

extension XCUIApplication {
    /// Checks that Moments is frontmost before a test clicks or reads the screen.
    ///
    /// On the shared CI Mac, something else in the runner account can take the
    /// foreground for a few seconds in the middle of a test. Moments is brought
    /// back once and the test goes on; it fails only if Moments does not come
    /// back, so a click never lands in another app.
    @discardableResult
    func assertForeground(_ message: String = "Moments lost focus; stopping before clicking another app",
                          file: StaticString = #filePath, line: UInt = #line) -> Bool {
        if state == .runningForeground { return true }
        let before: UInt = state.rawValue
        print("FOCUS: Moments was not frontmost (state \(before)); bringing it back once")
        activate()
        let back: Bool = wait(for: .runningForeground, timeout: 10)
        XCTAssertTrue(back, "\(message) (state \(state.rawValue))", file: file, line: line)
        return back
    }
}
