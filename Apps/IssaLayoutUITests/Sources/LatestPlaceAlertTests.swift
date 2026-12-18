import XCTest

/// The question a reader is asked on coming back to a book another device has
/// since read further: "Go to your latest place?", with Go There and Stay Here.
///
/// The fixture stands in for the server (`LatestPlaceFixture`, under
/// `-IssaUITestFixtureLatestPlace`): once the fixture's read-along book has a
/// page, the reader's check is asked for and told of a place in the book's
/// other chapter, stamped later than anything this device holds. Each test
/// opens the book afresh, waits for the alert, checks its wording, answers it
/// one way, and asserts what the page did: Stay Here leaves it where it was,
/// Go There turns it to the chapter the alert named. Neither brings the
/// question back.
///
/// And the question over one of the reader's sheets. The app can come back to
/// the front with one open, and the check then runs behind it: a question
/// nobody could see would hold the reader's saves for good. Under
/// `-IssaUITestFixtureLatestPlaceOnReturn` the check waits for the app to come
/// back, so the test opens Contents, sends the app away and brings it back.
///
/// A flow test, run once on the flow device, or on the devices `--only` is
/// given; its pictures are attachments of the sweep's kind
/// (`<device>__latestPlaceAlert.png`, `<device>__latestPlaceAlertOverContents.png`)
/// for reading by eye.
///
/// Needs the read-along fixture planted under the book's name, as
/// `scripts/layout-sweep.sh` does.
@MainActor
final class LatestPlaceAlertTests: XCTestCase {
    private static let book = "Peter and Wendy"
    private static let title = "Go to your latest place?"
    private static let messageStart = "You read this book on another device more recently"
    private static let goThere = "Go There"
    private static let stayHere = "Stay Here"
    /// The fixture book's two chapters, as its contents and its pages name them.
    private static let chapters = ["Chapter One", "Chapter Two"]

    private var deviceSlug: String {
        ProcessInfo.processInfo.environment["ISSA_SWEEP_DEVICE"] ?? "device"
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch(asking moment: String = LatestPlaceAlertTestsArguments.latestPlace) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture", moment, "-issa.library.mode", "all"]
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

    /// From the shelf, the book screen, Read.
    private func openBook(_ app: XCUIApplication) {
        let inBar = app.tabBars.buttons["Library"].firstMatch
        (inBar.exists ? inBar : app.buttons["Library"].firstMatch).tap()
        let book = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "cell.book.", Self.book))
            .firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 15), "\(Self.book) is not on the shelf")
        book.tap()
        let read = app.descendants(matching: .any)["action.read"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 15), "no Read action on the book screen")
        read.tap()
    }

    /// The page, whose value says where it is ("Page 1 of 3 in …").
    private func page(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "value BEGINSWITH %@", "Page"))
            .firstMatch
    }

    /// Where the page is, and what is on it.
    private func place(of page: XCUIElement) -> String {
        "\(page.value as? String ?? "") | \(page.label)"
    }

    /// Waits for the alert, checks its wording, and returns it with its
    /// message and, when it could be read, the page it was asked over.
    ///
    /// The page is read while the alert is up and, in case the alert hides it
    /// from the query, as it last stood before the alert came: the check
    /// holds the page's saves, and nothing on screen moves it, between the two.
    private func awaitAlert(_ app: XCUIApplication) -> (alert: XCUIElement, message: String, page: String?) {
        let alert = app.alerts.firstMatch
        let page = page(in: app)
        var seen: String?
        let deadline = Date().addingTimeInterval(90)
        while !alert.exists, Date() < deadline {
            if page.exists { seen = place(of: page) }
            Thread.sleep(forTimeInterval: 0.2)
        }
        guard alert.exists else {
            capture(app, "latestPlaceAlert-missing")
            XCTFail("the alert never came up: is the reader's check wired, and the book planted?")
            return (alert, "", nil)
        }
        XCTAssertTrue(alert.staticTexts[Self.title].exists, "the alert does not ask \"\(Self.title)\"")
        let message = alert.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH %@", Self.messageStart))
            .firstMatch
        XCTAssertTrue(message.exists, "the message does not start \"\(Self.messageStart)\"")
        XCTAssertTrue(alert.buttons[Self.goThere].exists, "no \(Self.goThere) button")
        XCTAssertTrue(alert.buttons[Self.stayHere].exists, "no \(Self.stayHere) button")
        return (alert, message.label, page.exists ? place(of: page) : seen)
    }

    /// The alert has gone and stays gone: the place it offered is known now,
    /// so it is not offered again.
    private func assertGone(_ alert: XCUIElement) {
        XCTAssertTrue(alert.waitForNonExistence(timeout: 10), "the alert did not close")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(alert.exists, "the alert came back after it was answered")
    }

    /// The chapter the message names, from "…, up to Chapter Two (75%).";
    /// nil for the forms without one.
    private func chapter(namedIn message: String) -> String? {
        guard let start = message.range(of: "up to ")?.upperBound else { return nil }
        let rest = message[start...]
        let end = rest.range(of: " (")?.lowerBound ?? rest.lastIndex(of: ".") ?? rest.endIndex
        let name = String(rest[..<end])
        return name.hasSuffix("%") ? nil : name
    }

    /// The reader's Contents sheet, opened from its bar: a button of its own
    /// where the bar has room, a row of its "…" menu where it has not.
    private func openContents(_ app: XCUIApplication) -> XCUIElement {
        let back = app.buttons["Back to the book"].firstMatch
        if !back.waitForExistence(timeout: 3) {
            // The middle of the page shows the bars; its edges would turn it.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForExistence(timeout: 10), "the reader's bars never showed")
        }
        let button = app.descendants(matching: .any)["reader.contents"].firstMatch
        if button.exists {
            button.tap()
        } else {
            let more = app.descendants(matching: .any)["reader.more"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 5), "no Contents button and no menu to hold it")
            more.tap()
            let row = app.buttons["Contents"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "the reader's menu has no Contents")
            row.tap()
        }
        let sheet = app.navigationBars["Contents"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the Contents sheet did not open")
        return sheet
    }

    func testStayHereKeepsThePage() {
        let app = launch()
        openBook(app)
        let (alert, _, before) = awaitAlert(app)
        XCTAssertNotNil(before, "the page could not be read, before the alert or behind it")
        capture(app, "latestPlaceAlert")

        alert.buttons[Self.stayHere].tap()
        assertGone(alert)
        let page = page(in: app)
        XCTAssertTrue(page.waitForExistence(timeout: 10), "no page after the alert")
        XCTAssertEqual(place(of: page), before, "Stay Here moved the page")
    }

    func testGoThereTurnsToTheLatestPlace() {
        let app = launch()
        openBook(app)
        let (alert, message, read) = awaitAlert(app)
        guard let before = read else {
            return XCTFail("the page could not be read, before the alert or behind it")
        }

        alert.buttons[Self.goThere].tap()
        assertGone(alert)
        let page = page(in: app)
        XCTAssertTrue(page.waitForExistence(timeout: 10), "no page after the alert")
        let moved = NSPredicate { _, _ in page.exists && self.place(of: page) != before }
        let turned = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 15)
        XCTAssertEqual(turned, .completed, "Go There left the page where it was: \(before)")
        if let chapter = chapter(namedIn: message) {
            XCTAssertTrue(
                (page.value as? String ?? "").contains(chapter),
                "Go There did not land in \(chapter), which the alert named: \(place(of: page))")
        }
    }

    /// Asked while the Contents sheet is up, the question comes over the
    /// sheet; answered Stay Here, the sheet is still there and still works:
    /// a chapter chosen in it is where the page goes.
    func testTheQuestionComesOverAnOpenSheet() {
        let app = launch(asking: LatestPlaceAlertTestsArguments.latestPlaceOnReturn)
        openBook(app)
        let page = page(in: app)
        XCTAssertTrue(page.waitForExistence(timeout: 60), "the reader never drew a page")
        let before = page.value as? String ?? ""
        XCTAssertFalse(app.alerts.firstMatch.exists, "the question came before the app went away")
        let sheet = openContents(app)

        // Away and back: the fixture asks its check as the app comes back, as
        // the app's own trigger does, with the sheet still up.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        let (alert, _, _) = awaitAlert(app)
        XCTAssertTrue(sheet.exists, "the sheet was taken down to show the question")
        capture(app, "latestPlaceAlertOverContents")

        alert.buttons[Self.stayHere].tap()
        assertGone(alert)
        XCTAssertTrue(sheet.exists, "Stay Here took the sheet down")
        // The chapter the page is not in, chosen in the sheet.
        let target = Self.chapters.first { !before.contains($0) } ?? Self.chapters[1]
        let row = app.buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", target))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the sheet has no row for \(target)")
        row.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "choosing a chapter did not close the sheet")
        let landed = NSPredicate { _, _ in (page.value as? String ?? "").contains(target) }
        let went = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: landed, object: nil)], timeout: 15)
        XCTAssertEqual(went, .completed, "the chapter chosen after the question did not open: \(target)")
    }
}

/// The launch arguments `LatestPlaceFixture` answers, spelled once for the tests.
enum LatestPlaceAlertTestsArguments {
    static let latestPlace = "-IssaUITestFixtureLatestPlace"
    static let latestPlaceOnReturn = "-IssaUITestFixtureLatestPlaceOnReturn"
}
