import XCTest

extension XCUIApplication {
    /// Brings a signed-out app to its sign-in form, wherever it opened.
    ///
    /// Since 1.11.0 an app with no server opens on the books on this device
    /// once there is one, or a catalog (the design's 3.5), so a test that
    /// plants a book, or runs after one that did, may find the list where
    /// the form used to be. The list's own way back, "Connect to a
    /// Storyteller server", is taken then, which is the reader's route too.
    ///
    /// - Returns: whether the form came up.
    @MainActor
    @discardableResult
    func bringUpSignIn(timeout: TimeInterval = 30) -> Bool {
        let form = signInScreen
        let list = descendants(matching: .any)["screen.localBooks"].firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while !form.exists, !list.exists, Date() < deadline {
            _ = form.waitForExistence(timeout: 1)
        }
        if form.exists { return true }
        let back = buttons["link.connectToServer"].firstMatch
        if back.waitForExistence(timeout: 10) {
            back.tap()
            if form.waitForExistence(timeout: 10) { return true }
        }
        return false
    }

    /// The sign-in screen, whatever kind of element carries its identifier:
    /// the form scrolls since 1.11.0, and a scrolling screen's identifier is
    /// not on a plain container.
    @MainActor
    var signInScreen: XCUIElement {
        descendants(matching: .any)["screen.signIn"].firstMatch
    }
}
