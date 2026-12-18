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
/// A flow test, run once on the flow device, or on the devices `--only` is
/// given; its picture is an attachment of the sweep's kind
/// (`<device>__latestPlaceAlert.png`) for reading by eye.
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

    private var deviceSlug: String {
        ProcessInfo.processInfo.environment["ISSA_SWEEP_DEVICE"] ?? "device"
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-IssaUITestFixture", LatestPlaceAlertTestsArguments.latestPlace, "-issa.library.mode", "all",
        ]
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
    /// message and the page it was asked over.
    ///
    /// The page is read while the alert is up and, in case the alert hides it
    /// from the query, as it last stood before the alert came: the check
    /// holds the page's saves, and nothing on screen moves it, between the two.
    private func awaitAlert(_ app: XCUIApplication) -> (alert: XCUIElement, message: String, before: String) {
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
            return (alert, "", "")
        }
        XCTAssertTrue(alert.staticTexts[Self.title].exists, "the alert does not ask \"\(Self.title)\"")
        let message = alert.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH %@", Self.messageStart))
            .firstMatch
        XCTAssertTrue(message.exists, "the message does not start \"\(Self.messageStart)\"")
        XCTAssertTrue(alert.buttons[Self.goThere].exists, "no \(Self.goThere) button")
        XCTAssertTrue(alert.buttons[Self.stayHere].exists, "no \(Self.stayHere) button")
        let before = page.exists ? place(of: page) : seen
        XCTAssertNotNil(before, "the page could not be read, before the alert or behind it")
        return (alert, message.label, before ?? "")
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

    func testStayHereKeepsThePage() {
        let app = launch()
        openBook(app)
        let (alert, _, before) = awaitAlert(app)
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
        let (alert, message, before) = awaitAlert(app)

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
}

/// The launch argument `LatestPlaceFixture` answers, spelled once for the tests.
enum LatestPlaceAlertTestsArguments {
    static let latestPlace = "-IssaUITestFixtureLatestPlace"
}
