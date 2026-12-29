import XCTest

/// The player's two menus, the sleep timer's and the speed's, pressed while a
/// book plays.
///
/// In 1.13.0 and before, neither took a press on a real iPhone during a
/// read-along. The menus were part of the player's own body, which is drawn
/// again at every tick of the book's clock, five times a second. Each time the
/// open menu was built anew under the finger: the row lit up, the menu stayed
/// open, and nothing was chosen. No test had ever opened either menu with a
/// book playing.
///
/// So every press here is held for longer than the time between two ticks. A
/// quick one could fall between them, and pass whatever the menu does.
///
/// A target of its own, not a class in IssaLayoutUITests: Xcode Cloud runs it
/// with the app suite on every push (the Checks-Unit scheme), where that
/// target is the layout sweep's and takes hours.
// `@MainActor` for the reason `LayoutSweepTests` gives.
@MainActor
final class PlayerMenuTests: XCTestCase {
    /// Longer than a second, the slower of the two rates the player's clock
    /// runs at (`AudioPlayer.idleObservationInterval`).
    private static let hold: TimeInterval = 1.2

    private static let sleepTimer = "player.sleepTimer"
    private static let speed = "player.rate"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // MARK: - The tests

    /// A middle row, the last time offered, and the last row there is, each
    /// chosen by what it set. The later ones are pressed with a timer running,
    /// whose countdown is one more thing that changes beside the open menu.
    func testTheSleepTimerIsSetWhileABookPlays() {
        let app = openPlayer("playing")
        assertTheClockMoves(app)

        choose("30 min", from: Self.sleepTimer, in: app)
        assertCountdown(from: 30, in: app)

        choose("End of chapter", from: Self.sleepTimer, in: app)
        let timer = app.buttons[Self.sleepTimer].firstMatch
        XCTAssertTrue(
            eventually { timer.label.localizedCaseInsensitiveContains("end of chapter") },
            "End of chapter was pressed, and the timer says \"\(timer.label)\"")

        choose("45 min", from: Self.sleepTimer, in: app)
        assertCountdown(from: 45, in: app)

        choose("Cancel timer", from: Self.sleepTimer, in: app)
        XCTAssertTrue(
            eventually { !self.countdown(from: 45, in: app).exists }, "the timer counts on after Cancel timer")
        picture(app, "timer-cancelled")
    }

    /// The control. The same presses on a book standing still have always
    /// worked: when this fails too, what is broken is not the redrawing.
    func testTheSleepTimerIsSetWhileABookIsPaused() {
        let app = openPlayer("paused")
        choose("30 min", from: Self.sleepTimer, in: app)
        assertCountdown(from: 30, in: app)
    }

    func testTheSpeedIsSetWhileABookPlays() {
        let app = openPlayer("playing")
        assertTheClockMoves(app)
        for speed in ["1.75×", "3×"] {
            choose(speed, from: Self.speed, in: app)
            let control = app.buttons[Self.speed].firstMatch
            XCTAssertTrue(
                eventually { control.label.contains(speed) }, "\(speed) was pressed, and the player says \"\(control.label)\"")
        }
        picture(app, "speed")
    }

    // MARK: - The player

    private func openPlayer(_ state: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-IssaUITestFixture", "-IssaUITestFixturePlayer", state,
            // Whatever an earlier test left behind.
            "-issa.playbackRate", "1", "-issa.progressScope", "chapter",
        ]
        app.launch()
        let mini = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Now playing: ")).firstMatch
        XCTAssertTrue(mini.waitForExistence(timeout: 120), "the fixture's book never reached the mini player")
        // On the title. The controls are at the other end.
        mini.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        let timer = app.buttons[Self.sleepTimer].firstMatch
        if !timer.waitForExistence(timeout: 20) {
            picture(app, "no-player")
            XCTFail("the mini player did not open the player")
        }
        XCTAssertTrue(eventually { timer.isEnabled }, "the sleep timer is greyed out")
        return app
    }

    /// Without this a book that never started would let every press through.
    private func assertTheClockMoves(_ app: XCUIApplication) {
        let left = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "-[0-9]+:[0-9]{2}")).firstMatch
        XCTAssertTrue(left.waitForExistence(timeout: 10), "the player shows no time left")
        let before = left.label
        XCTAssertTrue(eventually(10) { left.label != before }, "the book is not playing: the time left stays at \(before)")
    }

    // MARK: - The menus

    private func choose(_ title: String, from menu: String, in app: XCUIApplication) {
        // On the moon, or the front of the speed: the timer's countdown is
        // drawn over the rest of its button.
        app.buttons[menu].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        // Not the control itself, which wears the chosen speed.
        let row = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", title, menu)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the menu has no \"\(title)\"")
        XCTAssertTrue(eventually { row.isHittable }, "\"\(title)\" is out of reach")
        row.press(forDuration: Self.hold)
        if !row.waitForNonExistence(timeout: 5) {
            picture(app, "still-open")
            XCTFail("\"\(title)\" was pressed and the menu is still open: nothing was chosen")
        }
    }

    /// The sleep timer's time, in the minute after it was set, wherever the
    /// player shows it. Not the bar's time left, which begins with a minus.
    private func countdown(from minutes: Int, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "label MATCHES %@", "([^-]*[^-0-9:])?(\(minutes):00|\(minutes - 1):[0-9]{2})([^0-9].*)?")).firstMatch
    }

    private func assertCountdown(from minutes: Int, in app: XCUIApplication) {
        let shown = countdown(from: minutes, in: app).waitForExistence(timeout: 10)
        picture(app, "timer-\(minutes)")
        XCTAssertTrue(shown, "\(minutes) min was pressed, and no timer of \(minutes) minutes is running")
    }

    // MARK: - Helpers

    private func eventually(_ timeout: TimeInterval = 5, for condition: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: timeout)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    private func picture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
