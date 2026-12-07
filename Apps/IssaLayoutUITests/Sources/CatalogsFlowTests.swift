import XCTest

/// An OPDS catalog, end to end, as a reader with no server meets it: the
/// sign-in screen's button, "Add your books", the catalog form, the list, the
/// catalog's pages, and a book downloaded from it onto that list.
///
/// No network: `-IssaUITestFixtureCatalogs` gives the app a local library of
/// the launch's own and a catalog client answered by the app's own fixture
/// (`CatalogFixture`). The one book that downloads is the read-along
/// `scripts/layout-sweep.sh` plants in the app's `tmp/` as `local-import.epub`.
@MainActor
final class CatalogsFlowTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch(catalogs: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-IssaUITestFixture", "-issa.lastServer", "", "-issa.local.showsListSignedOut", "NO",
            "-issa.local.hasAddedBefore", "NO", "-IssaUITestFixtureCatalogs", catalogs,
        ]
        app.launch()
        return app
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// The catalog rows' labels, in the order the list shows them.
    private func catalogNames(in app: XCUIApplication) -> [String] {
        app.descendants(matching: .any).matching(identifier: "localCatalog.row").allElementsBoundByIndex
            .map { $0.label.components(separatedBy: ", ").first ?? $0.label }
    }

    private func type(_ text: String, into identifier: String, in app: XCUIApplication, secure: Bool = false) {
        let field = secure ? app.secureTextFields[identifier].firstMatch : app.textFields[identifier].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "no \(identifier)")
        field.tap()
        field.typeText(text)
    }

    /// From the sign-in screen to a downloaded book on the list.
    func testAddACatalogAndDownloadABook() {
        let app = launch(catalogs: "none")
        let button = app.buttons["button.withoutStoryteller"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30), "no button for a reader without a server")
        button.tap()
        XCTAssertTrue(element("screen.addBooks", in: app).waitForExistence(timeout: 15),
                      "the first press did not lead to Add your books")

        // Back is the sign-in form; the button leads here again.
        app.buttons["button.addBooksBack"].firstMatch.tap()
        XCTAssertTrue(app.signInScreen.waitForExistence(timeout: 10), "Back did not return to sign-in")
        button.tap()
        XCTAssertTrue(element("addBooks.catalog", in: app).waitForExistence(timeout: 10))
        element("addBooks.catalog", in: app).tap()

        // The address, typed without a scheme.
        type("catalog.issa-fixture.test/opds\n", into: "field.catalogAddress", in: app)
        let chip = element("addCatalog.found", in: app)
        XCTAssertTrue(chip.waitForExistence(timeout: 20), "the catalog was not found")
        let name = app.textFields["field.catalogName"].firstMatch
        XCTAssertEqual(name.value as? String, "Maple Street Library", "the name was not filled in from the catalog")
        app.buttons["button.addCatalog"].firstMatch.tap()

        // The list, with the catalog on it, and "Add your books" behind us.
        XCTAssertTrue(element("screen.localBooks", in: app).waitForExistence(timeout: 15),
                      "adding a catalog did not lead to the list")
        XCTAssertEqual(catalogNames(in: app), ["Maple Street Library"])

        // Into the catalog, to its books.
        element("localCatalog.row", in: app).tap()
        let folder = element("catalog.folder", in: app)
        XCTAssertTrue(folder.waitForExistence(timeout: 20), "the catalog's first page did not load")
        folder.tap()
        // By identity, on the second book that offers a download, not the
        // first: a Download that reached the first row whichever was pressed
        // would pass a test that only ever pressed the first.
        let downloads = app.descendants(matching: .any).matching(identifier: "catalog.download")
        let second = downloads.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 20), "fewer than two books offer a download")
        let first = downloads.element(boundBy: 0).label
        XCTAssertTrue(first.contains("Alice's Adventures in Wonderland"), "the first download is \(first)")
        XCTAssertTrue(second.label.contains("The Patient Record of the Days"), "the second download is \(second.label)")
        second.tap()
        XCTAssertTrue(element("catalog.onDevice", in: app).waitForExistence(timeout: 60),
                      "the downloaded book never showed as on this device")
        XCTAssertTrue(
            downloads.matching(NSPredicate(format: "label CONTAINS %@", "Alice's Adventures in Wonderland"))
                .firstMatch.exists,
            "the first book no longer offers its download: the press reached it")

        // Back out to the list: the book pressed is on it, a book like any
        // other, and the first is not.
        app.goBack()
        app.goBack()
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "The Patient Record of the Days"))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the downloaded book is not on the list")
        let firstRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Alice's Adventures in Wonderland"))
            .firstMatch
        XCTAssertFalse(firstRow.exists, "the first book reached the list, not only the one pressed")
    }

    /// By identity, on the middle and the last of three rows: the catalog
    /// renamed or removed is the one pressed, never the first.
    func testRenameAndRemoveReachTheCatalogPressed() {
        let app = launch(catalogs: "three")
        XCTAssertTrue(element("screen.localBooks", in: app).waitForExistence(timeout: 30),
                      "an app with catalogs and no server did not open on the list")
        XCTAssertTrue(element("localCatalog.row", in: app).waitForExistence(timeout: 15))
        XCTAssertEqual(catalogNames(in: app), ["Maple Street Library", "Home Shelf", "Members' Reading Room"])
        let rows = app.descendants(matching: .any).matching(identifier: "localCatalog.row")

        // Rename the middle one.
        rows.element(boundBy: 1).press(forDuration: 1.2)
        let rename = app.buttons["Rename…"].firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 10), "a catalog's menu has no Rename")
        rename.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Rename asked for no name")
        XCTAssertEqual(field.value as? String, "Home Shelf", "Rename began from another catalog's name")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Home Shelf".count) + "Attic")
        app.alerts.buttons["Rename"].firstMatch.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 10))
        XCTAssertEqual(catalogNames(in: app), ["Maple Street Library", "Attic", "Members' Reading Room"])

        // Remove the last one.
        rows.element(boundBy: 2).press(forDuration: 1.2)
        let remove = app.buttons["Remove Catalog"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "a catalog's menu has no Remove")
        remove.tap()
        let confirm = app.buttons["button.removeCatalog"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "removing a catalog was not confirmed first")
        XCTAssertTrue(app.staticTexts["Remove “Members' Reading Room”?"].firstMatch.exists,
                      "the confirmation names another catalog")
        confirm.tap()
        XCTAssertTrue(rows.element(boundBy: 2).waitForNonExistence(timeout: 10), "the catalog was not removed")
        XCTAssertEqual(catalogNames(in: app), ["Maple Street Library", "Attic"])
    }

    /// Board 3 over plain HTTP: the warning, the button that names the
    /// address, a refused password said as one, and the catalog added with
    /// its row saying it is not encrypted.
    func testSignInOverPlainHTTP() {
        let app = launch(catalogs: "one")
        XCTAssertTrue(element("screen.localBooks", in: app).waitForExistence(timeout: 30))
        app.buttons["button.addLocalBook"].firstMatch.tap()
        let item = app.buttons["Add an OPDS catalog"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "the + menu has no catalog row")
        item.tap()

        type("192.168.1.10:8080/opds\n", into: "field.catalogAddress", in: app)
        let submit = app.buttons["button.addCatalog"].firstMatch
        XCTAssertTrue(element("addCatalog.notEncrypted", in: app).waitForExistence(timeout: 20),
                      "a plain-http catalog carries no warning")
        XCTAssertEqual(submit.label, "Sign in over http://192.168.1.10:8080 (not encrypted)")
        XCTAssertFalse(submit.isEnabled, "the sign-in can be pressed with nothing typed")

        type("reader\n", into: "field.catalogUsername", in: app)
        XCTAssertTrue(submit.isEnabled, "a username is enough to try")
        type("a-wrong-guess\n", into: "field.catalogPassword", in: app, secure: true)
        submit.tap()
        let problem = element("addCatalog.problem", in: app)
        XCTAssertTrue(problem.waitForExistence(timeout: 20), "a refused password said nothing")
        XCTAssertEqual(problem.label, "That username or password wasn't accepted.")

        let password = app.secureTextFields["field.catalogPassword"].firstMatch
        password.tap()
        password.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "a-wrong-guess".count) + "maple-street\n")
        submit.tap()
        XCTAssertTrue(element("screen.addCatalog", in: app).waitForNonExistence(timeout: 20),
                      "the right password did not add the catalog")
        let rows = app.descendants(matching: .any).matching(identifier: "localCatalog.row")
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 10), "the catalog is not on the list")
        // Signed in, the catalog could say its own name.
        XCTAssertEqual(catalogNames(in: app), ["Maple Street Library", "Home Shelf"])
        XCTAssertTrue(rows.element(boundBy: 1).label.contains("Not encrypted"), rows.element(boundBy: 1).label)
        XCTAssertFalse(rows.element(boundBy: 0).label.contains("Not encrypted"))
    }
}
