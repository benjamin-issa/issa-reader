import XCTest

/// The Downloads screen's rows for the ebooks fetched for "Ask across a
/// series", and the switch in Ask AI's Book extras, driven on a real device.
///
/// The fixture marks three of its planted ebooks as such copies
/// (`SeriesEbookFixture`): Dracula, Frankenstein and The Ballad of Songbirds
/// and Snakes, listed first, middle and last by title. A per-row action is
/// tested on the middle row and the last one, and each test asserts by the
/// book's own identifier which row went and which stayed: a Remove that
/// reached the first row whatever was tapped would pass a test that only ever
/// tapped the first.
///
/// A flow test, run once on the flow device; its pictures are attachments of
/// the sweep's kind (`<device>__<screen>.png`) for reading by eye.
@MainActor
final class SeriesEbookFlowTests: XCTestCase {
    private static let first = "44444444-4444-4444-8444-444444444444"
    private static let middle = "22222222-2222-4222-8222-222222222222"
    private static let middleTitle = "Frankenstein; or, the Modern Prometheus"
    private static let last = "66666666-6666-4666-8666-666666666666"
    private static let lastTitle = "The Ballad of Songbirds and Snakes"

    private var deviceSlug: String {
        ProcessInfo.processInfo.environment["ISSA_SWEEP_DEVICE"] ?? "device"
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture"] + extra
        app.launch()
        XCTAssertTrue(
            app.descendants(matching: .any)["card.continue"].waitForExistence(timeout: 120),
            "the fixture's catalogue never arrived")
        return app
    }

    private func capture(_ app: XCUIApplication, _ screen: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(deviceSlug)__\(screen).png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openDownloads(_ app: XCUIApplication) {
        let manage = app.buttons["Manage downloads"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 30), "no route to the Downloads screen")
        manage.tap()
    }

    private func row(_ uuid: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["downloads.series.\(uuid)"].firstMatch
    }

    private func removeButton(_ uuid: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons["downloads.series.\(uuid).remove"].firstMatch
    }

    /// The series rows are below the downloads; the screen is scrolled until
    /// the button can be touched.
    private func bringIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        let screen = app.scrollViews["screen.downloads"]
        for _ in 0 ..< 10 where !(element.exists && element.isHittable) {
            screen.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(element.isHittable, "\(element) never scrolled into view")
    }

    private func toast(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Removed \(title)"))
            .firstMatch
    }

    /// Remove on one row takes that book's row, and no other, and the removal
    /// stands once the undo window has closed.
    private func removeAndCheck(
        removing removed: String, title: String, keeping kept: [String], picture: String? = nil,
    ) {
        let app = launch([SeriesEbookFlowTestsArguments.hidden])
        openDownloads(app)
        let target = row(removed, in: app)
        XCTAssertTrue(target.waitForExistence(timeout: 30), "no series row for \(title)")
        for uuid in kept {
            XCTAssertTrue(row(uuid, in: app).exists, "the series rows are not all there: \(uuid)")
        }
        let button = removeButton(removed, in: app)
        bringIntoView(button, in: app)
        if let picture { capture(app, picture) }
        button.tap()

        XCTAssertTrue(toast(title, in: app).waitForExistence(timeout: 5), "the removal named another book, or none")
        XCTAssertFalse(target.exists, "the row should go at once")
        for uuid in kept {
            XCTAssertTrue(row(uuid, in: app).exists, "Remove on \(title) took \(uuid) with it")
        }
        // Past the window: the removal is done, and still only that book.
        Thread.sleep(forTimeInterval: 8)
        XCTAssertFalse(app.buttons["Undo"].firstMatch.exists, "the toast outstayed its window")
        XCTAssertFalse(target.exists, "the removal did not happen when the window closed")
        for uuid in kept {
            XCTAssertTrue(row(uuid, in: app).exists, "the window's close took \(uuid)")
        }
    }

    func testRemoveOnTheMiddleSeriesRowRemovesThatBook() {
        removeAndCheck(
            removing: Self.middle, title: Self.middleTitle, keeping: [Self.first, Self.last],
            picture: "downloadsSeries")
    }

    func testRemoveOnTheLastSeriesRowRemovesThatBook() {
        removeAndCheck(removing: Self.last, title: Self.lastTitle, keeping: [Self.first, Self.middle])
    }

    /// Without the fixture's marks, those three are ordinary downloads again
    /// and there is no series heading: a mark left by the tests above would
    /// hide Dracula from every test after them.
    func testWithoutTheMarksThereAreNoSeriesRows() {
        let app = launch()
        openDownloads(app)
        XCTAssertTrue(
            app.descendants(matching: .any)["downloads.row.\(Self.first)-ebook"].waitForExistence(timeout: 30),
            "Dracula is a download again")
        XCTAssertFalse(app.descendants(matching: .any)["downloads.series"].exists)
    }

    /// Settings › Ask AI › Book extras: "Ask across a series", on unless the
    /// reader turned it off, with its note; off and back on.
    func testAskAcrossASeriesSwitch() {
        let app = launch(["-IssaUITestFixtureAskProviders"])
        selectTab("Settings", in: app)
        let entry = app.buttons["settings.ask"].firstMatch
        for _ in 0 ..< 6 where !(entry.exists && entry.isHittable) {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        guard entry.waitForExistence(timeout: 15) else { return XCTFail("no Ask AI row in Settings") }
        entry.tap()
        let toggle = app.switches["settings.ask.series"].firstMatch
        for _ in 0 ..< 10 where !(toggle.exists && toggle.isHittable) {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "the series switch is missing")
        guard toggle.exists else { return }
        XCTAssertTrue(app.descendants(matching: .any)["settings.ask.seriesNote"].exists, "its note is missing")
        capture(app, "askSeriesSwitch")
        if toggle.value as? String == "0" { tap(toggle) }
        XCTAssertEqual(toggle.value as? String, "1", "on unless the reader turned it off")
        tap(toggle)
        XCTAssertTrue(waitFor(toggle, "0"), "the switch did not turn off")
        tap(toggle)
        XCTAssertTrue(waitFor(toggle, "1"), "could not turn it back on")
    }

    private func selectTab(_ title: String, in app: XCUIApplication) {
        let inBar = app.tabBars.buttons[title].firstMatch
        let target = inBar.exists ? inBar : app.buttons[title].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 30), "no \(title) tab")
        target.tap()
    }

    /// A switch's knob, at its trailing end, as the sweep taps them.
    private func tap(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }

    private func waitFor(_ toggle: XCUIElement, _ value: String) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if toggle.value as? String == value { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return toggle.value as? String == value
    }
}

/// The launch argument `SeriesEbookFixture` answers, spelled once for the tests.
enum SeriesEbookFlowTestsArguments {
    static let hidden = "-IssaSeriesHiddenFixture"
}
