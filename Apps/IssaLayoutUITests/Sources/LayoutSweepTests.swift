import XCTest

/// Lays out every screen worth checking at whatever width the destination is,
/// asserts the layout rules, and attaches a screenshot of each.
///
/// The screenshots are not decoration. Two of the four bugs this sweep exists
/// for are catchable by assertion; the other two — a control whose *inner*
/// padding drifted from the token — are not, because the text inside a
/// `TextField` is not a separate accessibility element and has no frame to
/// measure. The contact sheet's margin guides are the only coverage for that
/// class, so do not delete the screenshots for being slow.
// `@MainActor`, and every helper below it too. XCUITest's API surface is not
// Sendable-clean — `snapshot()` is main-actor isolated and returns a
// non-Sendable value — and this project builds with strict concurrency
// complete. Isolating the tests is the honest fix; relaxing the setting for
// this target would only hide it.
@MainActor
final class LayoutSweepTests: XCTestCase {
    /// Which device this run is, for the attachment names. Set by the sweep
    /// script with `TEST_RUNNER_ISSA_SWEEP_DEVICE=<slug>`.
    private var deviceSlug: String {
        ProcessInfo.processInfo.environment["ISSA_SWEEP_DEVICE"] ?? "device"
    }

    /// Whether the reader's tools stand in a rail down the side rather than a
    /// bar across the top: iPhone Duo. The top bar's own checks do not apply
    /// there, and `DuoLayoutTests` measures the rail instead.
    private var readerHasRail: Bool { deviceSlug.hasPrefix("iphone-duo") }

    override func setUp() {
        super.setUp()
        // The default, but stated: a recorded failure must not abort the test,
        // so one method can visit five screens, record every violation, and
        // still attach every screenshot.
        continueAfterFailure = true
    }

    private func launch(_ extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture"] + extraArguments
        app.launch()
        return app
    }

    /// Selects a tab by its label, wherever the platform put the tabs.
    ///
    /// Not `app.tabBars.buttons[...]`: iPadOS 26 draws the tab set as a bar
    /// across the top rather than as a `.tabBar` element, so a query scoped to
    /// one found nothing and every iPad run stopped at the first tap. The label
    /// is the same on both, and `Tab(_:systemImage:value:)` gives no identifier
    /// to key on.
    private func selectTab(_ title: String, in app: XCUIApplication) {
        // `.firstMatch` throughout: "Library" is also the label of the Reading
        // tab's empty-state button, and an unqualified query that matches two
        // elements raises rather than picking one.
        let inBar = app.tabBars.buttons[title].firstMatch
        let target = inBar.exists ? inBar : app.buttons[title].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 30), "no \(title) tab")
        target.tap()
    }

    /// Waits until the catalogue has actually arrived.
    ///
    /// Every screen exists before it has anything on it, and the Reading tab's
    /// empty state is a centred block — so asserting the moment `screen.reading`
    /// appears measured "Nothing in progress" and reported a 140-point margin
    /// on a 402-point screen. The Continue card exists only once a book with
    /// progress is in hand, which is exactly the signal wanted.
    @discardableResult
    private func waitForLibrary(_ app: XCUIApplication) -> Bool {
        let loaded = app.descendants(matching: .any)["card.continue"]
            .waitForExistence(timeout: 120)
        XCTAssertTrue(loaded, "the fixture's catalogue never arrived")
        return loaded
    }

    private func capture(_ app: XCUIApplication, _ screen: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(deviceSlug)__\(screen).png"
        // Without this XCTest discards attachments for *passing* tests, which
        // is the majority case and would leave a contact sheet made only of
        // failures.
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Records what the app measured, so the contact sheet can draw guides
    /// without a second copy of the numbers.
    ///
    /// `make-contact-sheet.py` used to carry its own table of device point
    /// widths *and* its own `MARGIN_PT = 16` — a second and third copy of two
    /// values the app already knows, in a script whose whole job is to show
    /// whether the app's margin is where the token says. Both are read from
    /// here now, so a device added to the sweep needs no edit there and a
    /// margin that changes cannot leave the guides behind.
    private func recordReference(_ reference: LayoutReference) {
        let text = """
            margin=\(reference.screenMargin)
            width=\(reference.window.width)
            left=\(reference.safe.minX - reference.window.minX)
            right=\(reference.window.maxX - reference.safe.maxX)
            """
        let attachment = XCTAttachment(string: text)
        attachment.name = "\(deviceSlug)__reference.txt"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - Signed out

    func testSignedOutScreen() throws {
        // No fixture flag: `AppModel` reads `issa.lastServer` through
        // UserDefaults, which consults the argument domain first, so an empty
        // one puts the app on the sign-in form with no stub server involved.
        let app = XCUIApplication()
        // And not the books-from-Files list, which a reader who has used its
        // link lands on instead: an earlier test on this device may have.
        // As a first launch sees it: "Welcome.", whatever an earlier test on
        // this device signed in to, and with nothing on the device: a book
        // an earlier test left would be where the app opens instead.
        app.launchArguments = [
            "-IssaUITestFixture", "-issa.lastServer", "", "-issa.local.showsListSignedOut", "NO",
            "-issa.signedInBefore", "NO", "-IssaUITestFixtureCatalogs", "none",
        ]
        app.launch()

        XCTAssertTrue(app.signInScreen.waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Welcome."].exists, "a first launch is not welcomed back")
        // The form's eleven things, the ones a query can name: both ways in,
        // and the button for a reader with no server, under them.
        let browser = app.buttons["Continue in browser"].firstMatch
        let code = app.buttons["Use a device code"].firstMatch
        let without = app.buttons["button.withoutStoryteller"].firstMatch
        XCTAssertTrue(browser.exists && code.exists && without.exists, "the sign-in form is missing a way in")
        XCTAssertEqual(without.label, "Use Issa Reader without Storyteller")
        XCTAssertTrue(without.isEnabled, "the button for a reader with no server waits on a server address")
        XCTAssertLessThan(browser.frame.maxY, code.frame.minY + 1)
        XCTAssertLessThan(code.frame.maxY, without.frame.minY + 1)
        XCTAssertGreaterThanOrEqual(without.frame.height, 52 - 0.5, "the outlined button is shorter than drawn")
        XCTAssertGreaterThanOrEqual(browser.frame.height, 50 - 0.5, "the filled button is shorter than drawn")
        XCTAssertGreaterThanOrEqual(code.frame.height, 44 - 0.5, "the device-code link is not a full target")
        let reference = try LayoutReference.read(from: app)
        let root = try app.snapshot()

        assertHorizontallyContained(root, reference, screen: "signIn")
        // No margin assertion here. The sign-in screen is a centred form with
        // its own inset — `Metrics.spacing32`, not `screenMargin` — because it
        // is one column of prose rather than a shelf. Asserting the shelf's
        // margin against it would be asserting the wrong rule, and writing 32
        // into this file would put a second copy of a token where the whole
        // point is that there is one.
        assertScrollContentFits(root, reference)
        capture(app, "signIn")

        // And as a reader who has signed in before sees it.
        app.terminate()
        app.launchArguments = [
            "-IssaUITestFixture", "-issa.lastServer", "", "-issa.local.showsListSignedOut", "NO",
            "-issa.signedInBefore", "YES", "-IssaUITestFixtureCatalogs", "none",
        ]
        app.launch()
        XCTAssertTrue(app.signInScreen.waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Welcome back."].exists, "a returning reader is not welcomed back")
        capture(app, "signInReturning")
    }

    /// The sign-in form offering a locked-out device its saved sign-in over
    /// plain HTTP. Nothing saw this screen before 1.8.1's review: the model's
    /// tests stop at `AppModel`.
    func testSignInOfferScreen() throws {
        let app = XCUIApplication()
        // The stored address in the argument domain too: a device the
        // signed-in screens ran on has the fixture's `http` address persisted,
        // which outranks the one the fixture registers. It is the fixture's
        // host (`FixtureServer.host`) over `https`.
        app.launchArguments = [
            "-IssaUITestFixture", "-IssaUITestFixtureCleartextOffer",
            "-issa.lastServer", "https://issa-fixture.test",
            "-issa.local.showsListSignedOut", "NO",
            // A device with a saved sign-in has signed in before, whatever
            // an earlier test on this simulator settled.
            "-issa.signedInBefore", "YES",
        ]
        app.launch()

        XCTAssertTrue(app.signInScreen.waitForExistence(timeout: 30))
        let button = app.buttons["button.useCleartextServer"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30), "no offer on the sign-in form")
        // At the largest text the form is taller than the screen and the
        // offer is its last part: scrolled to, as a reader would (7 Dec 2026).
        reveal(button, in: app)
        XCTAssertTrue(button.isHittable, "the offer's button cannot be pressed")
        XCTAssertTrue(button.label.contains("not encrypted"), "the offer's button says \(button.label)")
        XCTAssertTrue(app.staticTexts["Welcome back."].exists, "a device with a saved sign-in is not welcomed back")
        let reference = try LayoutReference.read(from: app)
        let root = try app.snapshot()
        assertHorizontallyContained(root, reference, screen: "signInOffer")
        assertScrollContentFits(root, reference)
        capture(app, "signInOffer")
    }

    // MARK: - Books from the reader's files

    /// The local list, populated and then empty.
    ///
    /// Signed out, with the book `scripts/layout-sweep.sh` plants in the app's
    /// `tmp/` added at launch (`-IssaUITestFixtureLocalImport`) — the picker is
    /// the system's and cannot be driven. Then the book is removed and, once
    /// the undo window has closed, the empty state is measured on the same
    /// screen. No margin assertion, as on sign-in: on iPad the list is a
    /// centred 640-point column, not a shelf at the screen margin.
    func testLocalBooksScreen() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-IssaUITestFixture", "-issa.lastServer", "",
            "-IssaUITestFixtureLocalImport", "local-import.epub",
            // From sign-in, whatever an earlier run on this device left: the
            // argument domain is read before the stored choice.
            "-issa.local.showsListSignedOut", "NO",
        ]
        app.launch()
        // The form, or, with the planted book already on the device, the
        // list, whose way back leads to the form.
        XCTAssertTrue(app.bringUpSignIn(), "no sign-in screen")
        // The planted book is added as the app starts; give it the moment.
        let link = app.buttons["button.withoutStoryteller"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "no way to the books on this device")
        Thread.sleep(forTimeInterval: 3)
        link.tap()

        let list = app.descendants(matching: .any)["screen.localBooks"]
        XCTAssertTrue(list.waitForExistence(timeout: 15), "the button did not open the local list")
        let row = app.descendants(matching: .any)["localBook.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the planted book was not added")
        let reference = try LayoutReference.read(from: app)
        let root = try app.snapshot()
        recordReference(reference)
        assertHorizontallyContained(root, reference, screen: "localBooks")
        assertScrollContentFits(root, reference)
        capture(app, "localBooks")

        // Book info, from the row's menu.
        row.press(forDuration: 1.2)
        let infoItem = app.buttons["Book Info"].firstMatch
        XCTAssertTrue(infoItem.waitForExistence(timeout: 10), "the row's menu has no Book Info")
        infoItem.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.localBookInfo"].waitForExistence(timeout: 10))
        // Captured, not measured: on iPad a form sheet's dimming layer is an
        // image wider than the window, and it is the system's, not ours.
        capture(app, "localBookInfo")
        app.buttons["Done"].firstMatch.tap()

        // The reduced Settings a reader with no server has.
        let gear = app.buttons["button.localSettings"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 10), "no Settings button on the standalone list")
        gear.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.localSettings"].waitForExistence(timeout: 10))
        capture(app, "localSettings")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        // The card's frame slides with the swipe, so the revealed Remove is
        // tapped where its trailing edge was.
        let frame = row.frame
        row.swipeLeft(velocity: .slow)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.maxX - 24, dy: frame.midY))
            .tap()
        XCTAssertTrue(app.descendants(matching: .any)["localBooks.empty"].waitForExistence(timeout: 15))
        // Past the undo window, so the toast is not in the picture.
        Thread.sleep(forTimeInterval: 17)
        let empty = try app.snapshot()
        assertHorizontallyContained(empty, reference, screen: "localBooksEmpty")
        assertScrollContentFits(empty, reference)
        capture(app, "localBooksEmpty")
    }

    // MARK: - Without Storyteller

    /// The catalog fixture: a local library of the launch's own, with nothing
    /// on it but the catalogs named, and a catalog client that never reaches
    /// the network (`CatalogFixture`).
    private func launchWithoutServer(catalogs: String, _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-IssaUITestFixture", "-issa.lastServer", "", "-issa.local.showsListSignedOut", "NO",
            "-issa.local.hasAddedBefore", "NO", "-issa.signedInBefore", "NO",
            "-IssaUITestFixtureCatalogs", catalogs,
        ] + extra
        app.launch()
        return app
    }

    /// Replaces what is in the catalog form's address field, and leaves the
    /// keyboard down so the form under it can be photographed.
    private func typeCatalogAddress(_ address: String, in app: XCUIApplication) {
        let field = app.textFields["field.catalogAddress"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "no address field on the catalog form")
        // Back on screen first. Where the form is taller than the screen, the
        // fields below have scrolled the address under the title bar or past
        // it, and a tap by coordinate does not scroll: it landed on the bar,
        // and nothing was typed (iPhone SE and the extra-large-text phone,
        // 7 Dec 2026). Slow drags with a hold, so no momentum moves the field
        // again between the tap's aim and the tap.
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        for _ in 0..<8 where !field.isHittable {
            upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        // At its trailing edge, so the cursor is after the last character
        // and the deletes below take all of them: a tap on the text itself
        // puts the cursor where it lands.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
        let existing = (field.value as? String) ?? ""
        // The placeholder is reported as the value of an empty field.
        if !existing.isEmpty, existing != "https://books.example.org/opds" {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        field.typeText(address + "\n")
    }

    /// "Add your books", then "Add a catalog" in each of the three states the
    /// design draws: a catalog found, one that asks for a sign-in, and one
    /// that asks for it over plain HTTP.
    func testWithoutStorytellerScreens() throws {
        let app = launchWithoutServer(catalogs: "none")
        let button = app.buttons["button.withoutStoryteller"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30), "no button for a reader without a server")
        button.tap()

        XCTAssertTrue(app.descendants(matching: .any)["screen.addBooks"].waitForExistence(timeout: 15),
                      "the first press did not lead to Add your books")
        XCTAssertTrue(app.staticTexts["Add your books."].exists)
        let catalogCard = app.descendants(matching: .any)["addBooks.catalog"].firstMatch
        let filesCard = app.descendants(matching: .any)["addBooks.files"].firstMatch
        XCTAssertTrue(catalogCard.exists && filesCard.exists, "Add your books is missing a card")
        let reference = try LayoutReference.read(from: app)
        recordReference(reference)
        var root = try app.snapshot()
        assertHorizontallyContained(root, reference, screen: "addBooks")
        assertScrollContentFits(root, reference)
        capture(app, "addBooks")

        catalogCard.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.addCatalog"].waitForExistence(timeout: 15),
                      "the catalog card did not open the catalog form")
        let submit = app.buttons["button.addCatalog"].firstMatch
        let chip = app.descendants(matching: .any)["addCatalog.found"].firstMatch
        let warning = app.descendants(matching: .any)["addCatalog.notEncrypted"].firstMatch

        // Found, with no sign-in.
        typeCatalogAddress("catalog.issa-fixture.test/opds", in: app)
        XCTAssertTrue(chip.waitForExistence(timeout: 20), "the catalog was not found")
        XCTAssertTrue(chip.label.contains("Found “Maple Street Library”"), "the chip says \(chip.label)")
        XCTAssertTrue(chip.label.contains("No sign-in needed."), "the chip says \(chip.label)")
        XCTAssertEqual(submit.label, "Add Catalog")
        XCTAssertFalse(warning.exists, "an https catalog is called not encrypted")
        root = try app.snapshot()
        assertHorizontallyContained(root, reference, screen: "addCatalogFound")
        assertScrollContentFits(root, reference)
        capture(app, "addCatalogFound")

        // A sign-in, over HTTPS: the ordinary button.
        typeCatalogAddress("signin.issa-fixture.test/opds", in: app)
        XCTAssertTrue(app.textFields["field.catalogUsername"].waitForExistence(timeout: 20),
                      "a catalog that asks for a sign-in offered no username field")
        XCTAssertTrue(chip.label.contains("This catalog asks you to sign in."), "the chip says \(chip.label)")
        XCTAssertEqual(submit.label, "Sign in and Add Catalog")
        XCTAssertFalse(submit.isEnabled, "the sign-in button can be pressed with nothing typed")
        XCTAssertFalse(warning.exists)
        // With a username and password in, as the design draws it: the
        // button in its usual filled style, and not pressed.
        let username = app.textFields["field.catalogUsername"].firstMatch
        username.tap()
        username.typeText("reader\n")
        let password = app.secureTextFields["field.catalogPassword"].firstMatch
        password.tap()
        password.typeText("maple-street\n")
        XCTAssertTrue(submit.isEnabled)
        root = try app.snapshot()
        assertHorizontallyContained(root, reference, screen: "addCatalogSignIn")
        assertScrollContentFits(root, reference)
        capture(app, "addCatalogSignIn")

        // A sign-in over plain HTTP: the warning, and the button that names
        // the address. Colour is the contact sheet's to show.
        typeCatalogAddress("192.168.1.10:8080/opds", in: app)
        XCTAssertTrue(warning.waitForExistence(timeout: 20), "a plain-http catalog carries no warning")
        XCTAssertEqual(warning.label, "Not encrypted — this catalog is on http://.")
        XCTAssertEqual(submit.label, "Sign in over http://192.168.1.10:8080 (not encrypted)")
        XCTAssertTrue(app.staticTexts[
            "Your password would cross this network as plain text. Nothing is sent until you press the button."
        ].exists, "the plain-text warning is not under the button")
        // Another catalog: what was typed for the last one is not offered to
        // it. Both fields are empty, and the button cannot be pressed.
        let typedName = (username.value as? String) ?? ""
        XCTAssertTrue(typedName.isEmpty || typedName == "Username",
                      "the username typed for another catalog is still in the field: \(typedName)")
        let typedPassword = (password.value as? String) ?? ""
        XCTAssertFalse(typedPassword.contains("•"),
                       "the password typed for another catalog is still in the field")
        XCTAssertFalse(submit.isEnabled, "the sign-in button can be pressed with nothing typed for this catalog")
        // Typed again for this one, as the design draws it: the button at
        // full strength, still naming the address; nothing has been sent.
        username.tap()
        username.typeText("reader\n")
        password.tap()
        password.typeText("maple-street\n")
        XCTAssertTrue(submit.isEnabled)
        XCTAssertEqual(submit.label, "Sign in over http://192.168.1.10:8080 (not encrypted)")
        root = try app.snapshot()
        assertHorizontallyContained(root, reference, screen: "addCatalogSignInHTTP")
        assertScrollContentFits(root, reference)
        capture(app, "addCatalogSignInHTTP")
    }

    /// "On this iPhone" with catalogs on it, then a catalog browsed: its
    /// folders, a page of books of every kind, and one book's own page.
    func testCatalogScreens() throws {
        let app = launchWithoutServer(
            catalogs: "two", ["-IssaUITestFixtureLocalImport", "local-import.epub"])
        // With a catalog here the app opens on the list.
        let list = app.descendants(matching: .any)["screen.localBooks"]
        XCTAssertTrue(list.waitForExistence(timeout: 30), "an app with catalogs and no server did not open on the list")
        let rows = app.descendants(matching: .any).matching(identifier: "localCatalog.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 15), "the planted catalogs are not on the list")
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.element(boundBy: 1).label.contains("Not encrypted"),
                      "a plain-http catalog's row does not say so: \(rows.element(boundBy: 1).label)")
        XCTAssertFalse(rows.element(boundBy: 0).label.contains("Not encrypted"))
        // The list builds its rows as they come on screen, and at the largest
        // text the catalogs fill it: the book's row is looked for below, and
        // the page brought back for the picture (7 Dec 2026).
        let planted = app.descendants(matching: .any)["localBook.row"].firstMatch
        var isAdded = planted.waitForExistence(timeout: 20)
        var swipes = 0
        while !isAdded, swipes < 4 {
            app.swipeUp(velocity: .slow)
            swipes += 1
            isAdded = planted.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(isAdded, "the planted book was not added")
        for _ in 0..<swipes { app.swipeDown(velocity: .slow) }
        // Past the "Added" row, so the picture is the list at rest.
        Thread.sleep(forTimeInterval: 3)
        let reference = try LayoutReference.read(from: app)
        recordReference(reference)
        var root = try app.snapshot()
        assertHorizontallyContained(root, reference, screen: "localBooksCatalogs")
        assertScrollContentFits(root, reference)
        capture(app, "localBooksCatalogs")

        // The + menu: both ways to add.
        app.buttons["button.addLocalBook"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Add an OPDS catalog"].firstMatch.waitForExistence(timeout: 10),
                      "the + menu has no catalog row")
        XCTAssertTrue(app.buttons["Choose EPUB files"].firstMatch.exists, "the + menu has no files row")
        capture(app, "localBooksAddMenu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6)).tap()

        // The catalog's first page: folders.
        rows.element(boundBy: 0).tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.catalogBrowser"].waitForExistence(timeout: 15),
                      "the catalog's row did not open it")
        let folder = app.descendants(matching: .any)["catalog.folder"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 20), "the catalog's first page has no folders")
        root = try app.snapshot()
        assertHorizontallyContained(root, reference, screen: "catalogFolders")
        assertScrollContentFits(root, reference)
        capture(app, "catalogFolders")

        // A page of books: one to download, ones that cannot be.
        folder.tap()
        let book = app.descendants(matching: .any)["catalog.book"].firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 20), "the folder has no books")
        XCTAssertTrue(app.descendants(matching: .any)["catalog.download"].firstMatch.exists,
                      "no book offers a download")
        XCTAssertTrue(app.staticTexts["Not supported"].firstMatch.exists, "a PDF is not marked Not supported")
        root = try app.snapshot()
        assertHorizontallyContained(root, reference, screen: "catalogBooks")
        assertScrollContentFits(root, reference)
        capture(app, "catalogBooks")

        // And a book's own page.
        book.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.catalogEntry"].waitForExistence(timeout: 15))
        // Captured, not measured: on iPad a form sheet's dimming layer is an
        // image wider than the window, and it is the system's, not ours.
        capture(app, "catalogEntry")
        app.buttons["Done"].firstMatch.tap()
    }

    // MARK: - Signed in

    func testSignedInScreens() throws {
        let app = launch()
        // The tab set, however this platform draws it.
        XCTAssertTrue(
            app.buttons["Reading"].waitForExistence(timeout: 60),
            "the app never showed its tabs")
        waitForLibrary(app)

        try check(app, screen: "reading", root: "screen.reading", content: "content.reading")

        selectTab("Library", in: app)
        try check(app, screen: "library", root: "screen.library", content: nil)

        // A rail that is not a series numbers nothing. Dracula and its sequel
        // are both recent arrivals in the fixture, and before the badge was
        // confined to the series rail a "2" sat on the sequel here.
        let recent = app.descendants(matching: .any)["rail.recently-added"]
        XCTAssertTrue(recent.waitForExistence(timeout: 15), "no Recently added rail on Browse")
        XCTAssertEqual(
            recent.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", " in Gothic Horror")).count,
            0, "a cut of the library numbered its covers as a series")

        // The Library tab opens on Browse — rails, not a grid — so the flat
        // shelf has to be asked for. `libraryMode` is persisted through
        // UserDefaults, which reads the argument domain first.
        app.terminate()
        let grid = launch(["-issa.library.mode", "all"])
        waitForLibrary(grid)
        selectTab("Library", in: grid)
        try check(grid, screen: "libraryGrid", root: "screen.library", content: nil)

        // The book screen is the highest-value one: it is where the 430-in-402
        // bug lived, and the fixture's books carry a long description, two
        // authors, tags and a rating so every row that can be over-wide is.
        let cell = grid.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "cell.book."))
            .firstMatch
        if cell.waitForExistence(timeout: 15) {
            cell.tap()
            try check(grid, screen: "bookDetail", root: "screen.bookDetail", content: "content.bookDetail")
        } else {
            XCTFail("no book cell to open")
        }

        // The series screen hangs off a book that is in one, and the shelf puts
        // the newest arrival first — which is not one of the fixture's Gothic
        // Horror pair. So this leg walks back and asks for Dracula by name.
        //
        // Back, not a cold relaunch. Relaunching cost eight to fifteen seconds
        // a device, and on a machine under memory pressure the second launch is
        // where the runner died — XCTest then restarted and re-ran only the
        // signed-out test, so the suite reported two tests and no failures
        // while quietly capturing neither this screen nor Settings. A pop needs
        // no new process and cannot be jetsammed.
        let shelf = grid
        shelf.goBack()
        XCTAssertTrue(shelf.descendants(matching: .any)["screen.library"]
            .waitForExistence(timeout: 15), "the book screen did not pop back to the shelf")
        // Found through the library's own search rather than by scrolling: the
        // grid is lazy, so a cell below the fold does not exist to be waited
        // for, and the fixture's series books are the oldest arrivals — last on
        // a shelf ordered by date, and on a 375-point screen further down than
        // a fixed number of swipes reliably reaches. A search puts the one cell
        // wanted at the top at every width.
        //
        // By label rather than by cell identifier, which would put a second
        // copy of a fixture UUID in this file: a cell is a button whose label
        // is everything the cover says, so the title is inside it either way.
        // The phone's search is a plain text field under the header, not a
        // `.searchable` bar, so it is found by the placeholder that names the
        // fields the index covers.
        let search = shelf.textFields["Title, author, narrator, series, tag"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), "no library search field")
        search.tap()
        search.typeText("Dracula\n")
        let seriesBook = shelf.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Dracula"))
            .firstMatch
        XCTAssertTrue(seriesBook.waitForExistence(timeout: 15), "no series book to open")
        seriesBook.tap()

        // The rest of Dracula's series, on its page, numbered in it: the one
        // rail whose covers answer "which one of these".
        let seriesRail = shelf.descendants(matching: .any)["rail.the-gothic-horror"]
        XCTAssertTrue(seriesRail.waitForExistence(timeout: 15), "no series rail on Dracula's page")
        XCTAssertTrue(
            seriesRail.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", "Book 2 in Gothic Horror"))
                .firstMatch.exists,
            "the series rail's covers carry no number")

        // A tag on every fixture book links to its page, which lays out all
        // six of them.
        let tagLink = shelf.descendants(matching: .any)["bookDetail.tag"]
        XCTAssertTrue(tagLink.waitForExistence(timeout: 15), "no linked tag on Dracula's page")
        tagLink.tap()
        try check(shelf, screen: "tag", root: "screen.tag", content: "content.tag")
        XCTAssertEqual(bookCells(in: shelf).count, 6, "the tag page lost some of its books")
        shelf.goBack()

        let seriesLink = shelf.descendants(matching: .any)["bookDetail.series"]
        XCTAssertTrue(seriesLink.waitForExistence(timeout: 15), "no series link in the hero")
        seriesLink.tap()
        try check(shelf, screen: "series", root: "screen.series", content: nil)

        selectTab("Settings", in: shelf)
        // No margin assertion: Settings is a `List`, its row insets are UIKit's,
        // and asserting against Apple's private metrics is a test that breaks on
        // the next point release for no benefit. It still gets containment and
        // a screenshot.
        XCTAssertTrue(shelf.descendants(matching: .any)["screen.settings"].waitForExistence(timeout: 15))
        let reference = try LayoutReference.read(from: shelf)
        assertHorizontallyContained(try shelf.snapshot(), reference, screen: "settings")
        capture(shelf, "settings")

        // Downloads & storage, pushed from it. Unlike Settings it is a
        // `ScrollView` and not a `List` on the phone — a `List` made every
        // card's long press open the first card's menu — so its margin is
        // ours to assert, as the Reading tab's is, and it has a screenshot at
        // every width: the storage card, the Wi-Fi rule, and the rows.
        let downloadsLink = shelf.buttons["Downloads & storage"].firstMatch
        for _ in 0..<4 where !(downloadsLink.exists && downloadsLink.isHittable) {
            shelf.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(downloadsLink.waitForExistence(timeout: 15), "no Downloads & storage row in Settings")
        downloadsLink.tap()
        try check(shelf, screen: "downloads", root: "screen.downloads", content: "content.downloads")
        // The rows are the fixture's planted downloads: a screen that drew the
        // storage card and no rows would still have a margin.
        XCTAssertTrue(
            shelf.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.row."))
                .firstMatch.waitForExistence(timeout: 15),
            "the Downloads screen listed none of the planted downloads")
        shelf.goBack()
        XCTAssertTrue(shelf.descendants(matching: .any)["screen.settings"].waitForExistence(timeout: 15),
                      "Back did not return to Settings")

        // Advanced, open, with the row to the books from Files, and the list
        // it pushes — the signed-in placement, inside the Settings tab.
        // Near the foot of the list, below the fold on a phone.
        let advanced = shelf.buttons["Advanced"].firstMatch
        for _ in 0..<6 where !(advanced.exists && advanced.isHittable) {
            shelf.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(advanced.waitForExistence(timeout: 15), "no Advanced disclosure")
        advanced.tap()
        for _ in 0..<4 where !shelf.descendants(matching: .any)["settings.localBooks"].firstMatch.isHittable {
            shelf.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        let localRow = shelf.descendants(matching: .any)["settings.localBooks"].firstMatch
        XCTAssertTrue(localRow.waitForExistence(timeout: 15), "no row to the books from Files in Advanced")
        assertHorizontallyContained(try shelf.snapshot(), reference, screen: "settingsAdvanced")
        capture(shelf, "settingsAdvanced")
        localRow.tap()
        XCTAssertTrue(shelf.descendants(matching: .any)["screen.localBooks"].waitForExistence(timeout: 15),
                      "the Advanced row did not push the local list")
        let pushed = try shelf.snapshot()
        assertHorizontallyContained(pushed, reference, screen: "localBooksPushed")
        assertScrollContentFits(pushed, reference)
        capture(shelf, "localBooksPushed")
    }

    /// Every book cell's identifier on the screen, scrolling to find them: the
    /// grid is lazy, so a cell below the fold does not exist until it is near.
    /// A catalogue with a row that cannot be read, through the real decode: the
    /// shelf comes up with the rest and says what it is missing.
    func testUnreadableBookNotice() throws {
        let app = launch(["-issa.library.mode", "all", "-IssaUITestFixtureUnreadableRow"])
        XCTAssertTrue(waitForLibrary(app), "the rows that could be read never arrived")
        selectTab("Library", in: app)
        let notice = app.descendants(matching: .any)["notice.unreadableBooks"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 15), "nothing said a book could not be read")
        XCTAssertTrue(app.staticTexts["1 book couldn't be read"].exists)
        XCTAssertTrue(notice.buttons["Try again"].exists)
        capture(app, "libraryUnreadable")
    }

    private func bookCells(in app: XCUIApplication) -> Set<String> {
        let query = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "cell.book."))
        var seen = Set(query.allElementsBoundByIndex.map(\.identifier))
        for _ in 0 ..< 8 {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
            let now = Set(query.allElementsBoundByIndex.map(\.identifier))
            if now.isSubset(of: seen) { break }
            seen.formUnion(now)
        }
        return seen
    }

    // MARK: - The reader

    /// The reader, on the read-along book whose EPUB the sweep script plants.
    ///
    /// The plant had been dead setup since it was added: no leg here ever
    /// opened the reader, so its chrome — the progress readout, the bars, the
    /// narration controls — had no layout coverage at any width, and a
    /// generator failure went unnoticed. The script plants the file under the
    /// read-along's name and the ebook's, so whichever edition Read chooses
    /// for a book whose read-along the fixture does not call aligned, it is
    /// on disk; the stub server answers every file request with a 404, so a
    /// missing plant shows here as a reader that never draws a page.
    ///
    /// Reached the way a reader would: the shelf's search, the book screen,
    /// Read. The window reference is read on the book screen, before the
    /// reader covers the probe.
    ///
    /// Returns the window reference and the page, with the bars showing; nil
    /// after recording the failure when the reader never got that far.
    private func openReader(
        _ app: XCUIApplication, titled title: String = "Peter and Wendy",
    ) throws -> (reference: LayoutReference, page: XCUIElement)? {
        guard let reference = try openBook(app, titled: title) else { return nil }
        let page = app.descendants(matching: .any)
            .matching(NSPredicate(format: "value BEGINSWITH %@", "Page "))
            .firstMatch
        guard page.waitForExistence(timeout: 60) else {
            capture(app, "reader")
            XCTFail("the reader never drew a page: is the planted EPUB on disk under this book's name?")
            return nil
        }
        // The bars, so their layout is measured too. The middle of the page
        // toggles them; the edges would turn it.
        let back = app.buttons["Back to the book"].firstMatch
        if !back.waitForExistence(timeout: 3) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForExistence(timeout: 10), "the reader's bars never showed")
        }
        return (reference, page)
    }

    /// As far as the reader's screen, with the first-run guide out of the
    /// way: the shelf's search, the book screen, Read. For a test whose
    /// reader comes up with something over the page, which `openReader`'s wait
    /// for the page would not see through.
    private func openBook(_ app: XCUIApplication, titled title: String) throws -> LayoutReference? {
        waitForLibrary(app)
        selectTab("Library", in: app)
        let search = app.textFields["Title, author, narrator, series, tag"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), "no library search field")
        search.tap()
        search.typeText("\(title)\n")
        let book = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                  "cell.book.", title))
            .firstMatch
        guard book.waitForExistence(timeout: 15) else {
            XCTFail("\(title) is not on the shelf")
            return nil
        }
        book.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.bookDetail"].waitForExistence(timeout: 15))
        let reference = try LayoutReference.read(from: app)
        recordReference(reference)

        let read = app.descendants(matching: .any)["action.read"].firstMatch
        guard read.waitForExistence(timeout: 15) else {
            XCTFail("no Read action on the book screen")
            return nil
        }
        read.tap()

        // The first-run guide is modal to accessibility, and takes the first
        // tap itself without turning a page.
        let coach = app.descendants(matching: .any)
            .matching(NSPredicate(
                format: "label BEGINSWITH %@ OR label BEGINSWITH %@",
                "Reading gestures", "This book is narrated"))
            .firstMatch
        if coach.waitForExistence(timeout: 20) {
            coach.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        return reference
    }

    func testReaderScreen() throws {
        let app = launch(["-issa.library.mode", "all"])
        guard let (reference, page) = try openReader(app) else { return }
        // The rail stands in the unsafe band by design, so containment is the
        // page's alone there, which `DuoLayoutTests` measures with the rail.
        if !readerHasRail {
            assertHorizontallyContained(try app.snapshot(), reference, screen: "reader")
            assertReaderTopBar(app, reference)
        }
        assertBookTitleUnderFooter(app, reference)
        capture(app, "reader")

        // After the capture, which is the chrome as a reader first sees it.
        assertChromeLeavesThePageAlone(app, page)
        if !readerHasRail { assertEllipsisMenuHoldsContents(app) }
    }

    // MARK: - The read-along, from an ebook

    /// The fixture's ebook whose read-along is still on the server
    /// (`ReadAlongOfferFixture`): 312 MB, aligned, and never served.
    private static let offeredBook = "The Time Machine"

    private func launchOffer(_ state: String) -> XCUIApplication {
        launch(["-issa.library.mode", "all", "-IssaUITestFixtureReadAlongOffer", state])
    }

    /// An open menu's row by the start of its label. A row with a second line
    /// reads the two as one label, and at an accessibility text size is not a
    /// button to the tree, so neither an exact label nor a `buttons` query
    /// finds it.
    private func menuRow(_ app: XCUIApplication, beginning title: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", title))
            .firstMatch
    }

    /// Whether anything on screen says `words`, as its label or in it.
    private func says(_ app: XCUIApplication, _ words: String) -> Bool {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", words))
            .firstMatch.exists
    }

    /// The ellipsis menu of an ebook with its read-along a download away:
    /// Contents, then "Download Read-Along" and its size.
    ///
    /// The book this replaces had only a Contents button in its bar. With an
    /// offer it has the menu, of two rows, which therefore opens below the
    /// bar and not over it.
    func testReadAlongOfferRow() throws {
        let app = launchOffer("available")
        guard try openReader(app, titled: Self.offeredBook) != nil else { return }
        let more = app.descendants(matching: .any)["reader.more"].firstMatch
        guard more.waitForExistence(timeout: 10) else {
            capture(app, "readerReadAlongRow")
            return XCTFail("an ebook with its read-along on offer has no ellipsis menu")
        }
        XCTAssertFalse(app.buttons["reader.contents"].exists,
                       "Contents is still a button of its own beside the menu")
        XCTAssertEqual(more.label, "More", "no ring is drawn, so the button says nothing of one")
        XCTAssertFalse(app.buttons["Play narration"].exists,
                       "the planted ebook narrates: this is not the state under test")
        let barBottom = app.buttons["Back to the book"].firstMatch.frame.maxY

        more.tap()
        let contents = app.descendants(matching: .any)["Contents"].firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5), "the ellipsis menu has no Contents")
        let row = menuRow(app, beginning: "Download Read-Along")
        XCTAssertTrue(row.exists, "the menu has no Download Read-Along row")
        XCTAssertTrue(says(app, "312 MB"), "the row does not say how large the read-along is")
        XCTAssertFalse(stopNarrationItem(app).exists, "an ebook's menu lists Stop Narration")
        if row.exists, !readerHasRail {
            // Directly under Contents. A rail's menu opens upward and lists
            // its rows the other way up.
            XCTAssertGreaterThan(row.frame.minY, contents.frame.minY - 0.5,
                                 "the read-along's row is above Contents")
            XCTAssertGreaterThan(row.frame.maxY, barBottom + 0.5,
                                 "the open menu ends on the top bar")
        }
        capture(app, "readerReadAlongRow")
        closeMenu(app, below: max(row.exists ? row.frame.maxY : 0, lowestMenuRow(app)))
        XCTAssertTrue(app.buttons["Back to the book"].firstMatch.waitForExistence(timeout: 5))
    }

    /// The tip, hanging from the menu button: its two sentences, the Download
    /// button naming the size, and a close button a finger can hit.
    ///
    /// Raised by the fixture rather than by tapping: it takes three taps
    /// inside two seconds, which a test runner cannot promise
    /// (`FrustratedTapDetectorTests` holds the counting to its limits).
    func testReadAlongTip() throws {
        let app = launchOffer("tip")
        guard let reference = try openBook(app, titled: Self.offeredBook) else { return }
        let download = app.buttons["reader.readAlongTip.download"].firstMatch
        guard download.waitForExistence(timeout: 60) else {
            capture(app, "readerReadAlongTip")
            return XCTFail("the read-along tip never came up")
        }
        XCTAssertTrue(says(app, "Listen with the read-along"), "the tip has no title")
        XCTAssertTrue(
            says(app, "Only the ebook is on this device. Download the read-along to hear this book read aloud."),
            "the tip does not say what it is offering")
        XCTAssertEqual(download.label, "Download · 312 MB")
        let close = app.buttons["reader.readAlongTip.close"].firstMatch
        XCTAssertTrue(close.exists, "the tip has no close button")

        // Inside the window with room to spare, at every width and text size.
        let window = reference.window
        for (name, element) in [("Download", download), ("close", close)] where element.exists {
            let frame = element.frame
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "the tip's \(name) is \(frame.height) points tall")
            XCTAssertGreaterThanOrEqual(frame.minX, window.minX + 12 - 0.5, "the tip's \(name) runs off the left")
            XCTAssertLessThanOrEqual(frame.maxX, window.maxX - 12 + 0.5, "the tip's \(name) runs off the right")
            XCTAssertLessThanOrEqual(frame.maxY, window.maxY, "the tip's \(name) runs off the bottom")
        }
        if close.exists {
            XCTAssertGreaterThanOrEqual(close.frame.width, 43.5, "the close button is under a finger's 44")
        }
        // The bar it points at is showing, and the tip stands below it.
        if !readerHasRail {
            let more = app.descendants(matching: .any)["reader.more"].firstMatch
            if more.exists {
                XCTAssertGreaterThanOrEqual(download.frame.minY, more.frame.maxY,
                                            "the tip is drawn over the bar it points at")
            }
        }
        capture(app, "readerReadAlongTip")

        // Its close button takes it down and leaves the reader as it was.
        close.tap()
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !download.exists }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "the tip did not close")
        XCTAssertTrue(app.buttons["Back to the book"].firstMatch.waitForExistence(timeout: 5),
                      "closing the tip took the bars with it")
    }

    /// A download in flight: the ring around the menu button, which says so to
    /// VoiceOver, and the row turned to "Cancel Download" with how far it is.
    ///
    /// The ring's colours and its place around the glyph are the contact
    /// sheet's to show; no accessibility query can see either.
    func testReadAlongDownloading() throws {
        let app = launchOffer("downloading")
        guard try openReader(app, titled: Self.offeredBook) != nil else { return }
        let more = app.descendants(matching: .any)["reader.more"].firstMatch
        guard more.waitForExistence(timeout: 10) else {
            capture(app, "readerReadAlongRing")
            return XCTFail("an ebook whose read-along is downloading has no ellipsis menu")
        }
        XCTAssertEqual(more.label, "More. Read-along downloading, 42 percent")
        XCTAssertGreaterThanOrEqual(more.frame.width, 43.5, "the ring changed the button's size")
        XCTAssertGreaterThanOrEqual(more.frame.height, 43.5, "the ring changed the button's size")
        capture(app, "readerReadAlongRing")

        more.tap()
        let contents = app.descendants(matching: .any)["Contents"].firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5), "the ellipsis menu has no Contents")
        let row = menuRow(app, beginning: "Cancel Download")
        XCTAssertTrue(row.exists, "the menu has no Cancel Download row")
        XCTAssertTrue(says(app, "Read-along · 42% of 312 MB"), "the row does not say how far the download is")
        XCTAssertFalse(menuRow(app, beginning: "Download Read-Along").exists,
                       "the menu still offers the download it is cancelling")
        capture(app, "readerReadAlongCancel")
        closeMenu(app, below: max(row.exists ? row.frame.maxY : 0, lowestMenuRow(app)))
        XCTAssertTrue(app.buttons["Back to the book"].firstMatch.waitForExistence(timeout: 5))
    }

    func testCurlTapAndSwipeUpdateTheSameReadingPosition() throws {
        let app = launch(["-issa.library.mode", "all", "-issa.pageTurn", "curl"])
        guard let (_, page) = try openReader(app) else { return }
        let right = page.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.60))
        let left = page.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.60))
        // The book opens where an earlier test on this device left it, which
        // on iPhone Duo is its last page, with nothing to turn forward to.
        // A turn back first, which does nothing on the first page, leaves
        // the page with one after it.
        let opened = try XCTUnwrap(page.value as? String)
        left.tap()
        let steppedBack = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", opened), object: page)
        _ = XCTWaiter.wait(for: [steppedBack], timeout: 2)
        let original = try XCTUnwrap(page.value as? String)

        right.tap()
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", original), object: page)
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 5), .completed)
        let next = try XCTUnwrap(page.value as? String)

        left.press(forDuration: 0.02, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 0.7)
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", original), object: page)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed)

        let nearRight = page.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.60))
        right.press(forDuration: 0.02, thenDragTo: nearRight, withVelocity: .slow, thenHoldForDuration: 0.7)
        XCTAssertEqual(page.value as? String, original, "A curl that settles back keeps the reading position")

        right.press(forDuration: 0.02, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 0.7)
        let turned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", next), object: page)
        XCTAssertEqual(XCTWaiter.wait(for: [turned], timeout: 5), .completed)
    }

    /// The Ask sheet for a reader with nothing set up: the device's band under
    /// the field, no menu (one place), no "Use Apple's servers" switch, and the
    /// prompt to connect an account, which closes for good.
    func testAskSheet() throws {
        let app = launch(["-issa.library.mode", "all"])
        guard try openReader(app) != nil else { return }
        guard openAsk(app) else { return }

        XCTAssertFalse(app.switches["ask.appleServers"].exists, "Apple's servers are turned on in Settings now")
        XCTAssertFalse(app.descendants(matching: .any)["ask.answerer"].exists,
                       "one place, so no menu: the band says where it goes")
        let band = app.descendants(matching: .any)["ask.answerer.caption"].firstMatch
        XCTAssertTrue(band.waitForExistence(timeout: 10), "the band says where the question goes")
        let nudge = app.descendants(matching: .any)["ask.nudge"].firstMatch
        XCTAssertTrue(nudge.waitForExistence(timeout: 10), "a reader with no account is offered one")
        capture(app, "askSetUpPrompt")

        app.buttons["ask.nudge.close"].firstMatch.tap()
        XCTAssertFalse(nudge.waitForExistence(timeout: 2), "Not now closes the prompt")
        capture(app, "ask")
        // Closed for good: not back when the sheet opens again.
        app.buttons["Done"].firstMatch.tap()
        _ = app.wait(for: .runningForeground, timeout: 10)
        guard openAsk(app) else { return }
        XCTAssertFalse(nudge.waitForExistence(timeout: 3), "the prompt came back after it was closed")
    }

    /// Opens the Ask sheet with its question field showing.
    ///
    /// A simulator booted moments ago has not finished loading Apple
    /// Intelligence, and the sheet reads availability when it opens — so it
    /// opens on "still downloading" and stays there. 1.8.0's sweep failed six
    /// devices that way. Closed and opened again until the field appears, for
    /// up to three minutes, which is a model getting ready rather than a bug.
    @discardableResult
    private func openAsk(_ app: XCUIApplication) -> Bool {
        let ask = app.buttons["reader.ask"].firstMatch
        guard ask.waitForExistence(timeout: 10) else {
            XCTFail("no Ask button: this simulator should have the on-device model, or a key")
            return false
        }
        let field = app.descendants(matching: .any)["ask.field"]
        let deadline = Date().addingTimeInterval(180)
        repeat {
            if !field.exists { ask.tap() }
            if field.waitForExistence(timeout: 15) { return true }
            let done = app.buttons["Done"].firstMatch
            if done.exists { done.tap() }
            _ = app.wait(for: .runningForeground, timeout: 10)
        } while Date() < deadline
        XCTFail("the Ask sheet never offered a question field")
        return false
    }

    /// With Apple's servers on and two accounts: the "Answer with" menu,
    /// starting on the device, listing every place with the way to Ask AI's
    /// settings, and a question sent to the *second* provider — OpenAI —
    /// answered by it and labelled so.
    func testAskSheetWithOwnKeys() throws {
        let app = launch([
            "-issa.library.mode", "all", "-IssaUITestFixtureAskProviders",
            "-IssaUITestFixtureAskKeys", "anthropic,openai", "-IssaUITestFixtureAskAppleServersOn",
        ])
        guard try openReader(app) != nil else { return }
        guard openAsk(app) else { return }
        let menu = app.descendants(matching: .any)["ask.answerer"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "more than one place brings the Answer with menu")
        XCTAssertFalse(app.descendants(matching: .any)["ask.nudge"].exists, "an account is connected: no prompt")
        // A key opens the field at once, before a freshly booted simulator's
        // model is ready; the device stays the choice, and its band says
        // "still downloading" until it is. Reopened until it is ready, as
        // `openAsk` does for the field.
        let band = app.descendants(matching: .any)["ask.answerer.caption"].firstMatch
        let ready = Date().addingTimeInterval(180)
        while !band.label.contains("Nothing leaves"), Date() < ready {
            app.buttons["Done"].firstMatch.tap()
            _ = app.wait(for: .runningForeground, timeout: 10)
            app.buttons["reader.ask"].firstMatch.tap()
            _ = band.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(band.label.contains("Nothing leaves"), "a new question starts on the device")
        capture(app, "askOwnKey")

        menu.tap()
        let openAI = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "OpenAI")).firstMatch
        XCTAssertTrue(openAI.waitForExistence(timeout: 10), "OpenAI is one of the places")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Apple’s servers"))
            .firstMatch.exists, "Apple's servers, turned on, are one of the places")
        XCTAssertTrue(app.buttons["ask.answerer.settings"].firstMatch.exists, "the menu ends with Ask AI Settings…")
        capture(app, "askPlaceMenu")
        openAI.tap()
        XCTAssertTrue(band.label.contains("OpenAI"), "the band names who the question goes to")

        let field = app.descendants(matching: .any)["ask.field"].firstMatch
        field.tap()
        field.typeText("Who hurried past?\n")
        XCTAssertTrue(app.staticTexts["ask.answer"].firstMatch.waitForExistence(timeout: 30), "no answer")
        let pill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Answered by OpenAI")).firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "the pill says OpenAI answered, not Anthropic")
        // One field pinned at the foot (1.10.0): after an own-account answer
        // it continues the conversation, and Send is always on screen.
        XCTAssertEqual(field.placeholderValue, "Ask a follow-up…", "an own-account answer takes a follow-up")
        XCTAssertTrue(app.buttons["ask.send"].firstMatch.exists, "Send is always next to the field")
        // Read from its first line: the answer opens on the question it
        // answers, also when the answer and its sources are taller than the
        // sheet (the extra-large-text phone in 1.10.0 (76)'s sweep opened on
        // the answer's end).
        XCTAssertTrue(asked("Who hurried past?", in: app).isHittable, "the answer opened on its end, not its question")
        capture(app, "askOwnKeyAnswered")
    }

    /// A device that cannot run Apple Intelligence, with a key: Ask is there,
    /// and the provider is what answers.
    func testAskWithoutAppleIntelligence() throws {
        let app = launch([
            "-issa.library.mode", "all", "-IssaUITestFixtureAskProviders",
            "-IssaUITestFixtureAskKeys", "anthropic", "-IssaUITestFixtureAskNoDeviceModel",
        ])
        guard try openReader(app) != nil else { return }
        guard openAsk(app) else { return }
        let band = app.descendants(matching: .any)["ask.answerer.caption"].firstMatch
        XCTAssertTrue(band.waitForExistence(timeout: 10))
        XCTAssertTrue(band.label.contains("Anthropic"), "with no device model, the key is what answers")
        capture(app, "askNoDeviceModel")
    }

    /// The field grows with a long question, keeps Send on its last line and
    /// in reach, stops at six lines, and goes back to one when Return sends.
    func testAskFieldGrows() throws {
        let app = launch([
            "-issa.library.mode", "all", "-IssaUITestFixtureAskProviders",
            "-IssaUITestFixtureAskKeys", "anthropic,openai",
        ])
        guard let (reference, _) = try openReader(app) else { return }
        guard openAskWithOpenAI(app) else { return }
        let field = app.descendants(matching: .any)["ask.field"].firstMatch
        let send = app.buttons["ask.send"].firstMatch
        field.tap()
        let one = field.frame.height

        let long = "Who hurried past the house in the first chapter, and what had they come all that way to say?"
        field.typeText(long)
        XCTAssertGreaterThan(field.frame.height, one * 1.6, "a long question is on one line")
        XCTAssertTrue(send.isHittable, "Send is out of reach")
        XCTAssertGreaterThan(send.frame.midY, field.frame.midY, "Send is not on the question’s last line")
        XCTAssertLessThanOrEqual(send.frame.maxX, reference.window.maxX + 0.5)
        capture(app, "askLongQuestion")

        // Past six lines on the widest sheet too: on an iPad three of these
        // are five lines, and the next one still had room to grow.
        field.typeText(String(repeating: " " + long, count: 4))
        let most = field.frame.height
        field.typeText(" " + long)
        XCTAssertEqual(field.frame.height, most, accuracy: 1, "the field grows past its last line")
        XCTAssertGreaterThanOrEqual(field.frame.minY, reference.window.minY, "the field runs off the top")
        XCTAssertTrue(send.isHittable, "Send is out of reach of a very long question")
        capture(app, "askLongestQuestion")

        field.typeText("\n")
        XCTAssertTrue(app.staticTexts["ask.answer"].firstMatch.waitForExistence(timeout: 30), "Return did not send")
        XCTAssertEqual(field.frame.height, one, accuracy: 1, "the field kept its height, or a line of the question")
    }

    // MARK: - Ask follow-ups (PR #20, 1.10.0)

    /// Opens the sheet with OpenAI chosen, for the follow-up tests.
    private func openAskWithOpenAI(_ app: XCUIApplication) -> Bool {
        guard openAsk(app) else { return false }
        let band = app.descendants(matching: .any)["ask.answerer.caption"].firstMatch
        XCTAssertTrue(band.waitForExistence(timeout: 10))
        if !band.label.contains("OpenAI") {
            let menu = app.descendants(matching: .any)["ask.answerer"].firstMatch
            if menu.waitForExistence(timeout: 5) {
                menu.tap()
                let openAI = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "OpenAI")).firstMatch
                if openAI.waitForExistence(timeout: 10) { openAI.tap() }
            }
        }
        XCTAssertTrue(band.label.contains("OpenAI"), "the question goes to OpenAI")
        return band.label.contains("OpenAI")
    }

    private func asked(_ question: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "You asked: \(question)")).firstMatch
    }

    /// An own-account answer, then three follow-ups through the one field:
    /// each earlier exchange stays above the newest, which is what the sheet
    /// shows; the field keeps offering a follow-up; Ask another starts afresh
    /// at the reader's default.
    func testAskFollowUps() throws {
        let app = launch([
            "-issa.library.mode", "all", "-IssaUITestFixtureAskProviders",
            "-IssaUITestFixtureAskKeys", "openai", "-IssaUITestFixtureAskDefault", "openai",
        ])
        guard try openReader(app) != nil else { return }
        guard openAskWithOpenAI(app) else { return }

        let field = app.descendants(matching: .any)["ask.field"].firstMatch
        let send = app.buttons["ask.send"].firstMatch
        XCTAssertTrue(send.exists, "Send is on screen before anything is typed")
        XCTAssertFalse(send.isEnabled, "Send waits for something to send")
        field.tap()
        field.typeText("Who hurried past?\n")
        XCTAssertTrue(app.staticTexts["ask.answer"].firstMatch.waitForExistence(timeout: 30), "no answer")
        XCTAssertEqual(field.placeholderValue, "Ask a follow-up…", "an own-account answer takes a follow-up")
        XCTAssertFalse(app.descendants(matching: .any)["ask.answerer"].exists,
                       "the place is fixed once the conversation has started")

        for (step, question) in ["And then what did it do?", "Why was it late?", "Where was it going?"].enumerated() {
            field.tap()
            field.typeText(question + "\n")
            XCTAssertTrue(asked(question, in: app).waitForExistence(timeout: 30), "follow-up \(step + 1) was not asked")
            XCTAssertTrue(app.staticTexts["ask.answer"].firstMatch.waitForExistence(timeout: 30),
                          "follow-up \(step + 1) was not answered")
            XCTAssertEqual(field.placeholderValue, "Ask a follow-up…", "follow-up \(step + 1) offers another")
            if step == 0 { capture(app, "askFollowUpAnswered") }
        }
        capture(app, "askConversation")
        XCTAssertTrue(asked("Who hurried past?", in: app).exists,
                      "the first exchange is still in the conversation")

        // The conversation from the top, as a reader scrolls back up to it:
        // down a swipe at a time, and only until the first question clears
        // the header, because a swipe down at the top drags the sheet itself.
        let first = asked("Who hurried past?", in: app)
        let header = app.buttons["Done"].firstMatch
        let scroller = app.scrollViews["ask.conversation"].firstMatch
        for _ in 0..<12 where first.frame.minY < header.frame.maxY {
            scroller.swipeDown(velocity: .slow)
        }
        XCTAssertGreaterThanOrEqual(first.frame.minY, header.frame.maxY, "the first question can be scrolled back to")
        capture(app, "askConversationTop")

        let another = app.buttons["Ask another"].firstMatch
        reveal(another, in: app)
        another.tap()
        XCTAssertTrue(app.descendants(matching: .any)["ask.answerer.caption"].firstMatch.waitForExistence(timeout: 10),
                      "Ask another goes back to a new question")
        XCTAssertFalse(asked("Who hurried past?", in: app).exists, "Ask another leaves the old conversation on screen")
        XCTAssertEqual(field.placeholderValue, "Ask about the story so far…")
    }

    /// The sheet closed mid-conversation and opened again: the conversation is
    /// gone (memory only) and the reader starts afresh.
    func testAskFollowUpForgottenOnClose() throws {
        let app = launch([
            "-issa.library.mode", "all", "-IssaUITestFixtureAskProviders",
            "-IssaUITestFixtureAskKeys", "anthropic", "-IssaUITestFixtureAskNoDeviceModel",
        ])
        guard try openReader(app) != nil else { return }
        guard openAsk(app) else { return }
        let field = app.descendants(matching: .any)["ask.field"].firstMatch
        field.tap()
        field.typeText("Who hurried past?\n")
        XCTAssertTrue(app.staticTexts["ask.answer"].firstMatch.waitForExistence(timeout: 30), "no answer")
        field.tap()
        field.typeText("Why was it late?\n")
        XCTAssertTrue(asked("Why was it late?", in: app).waitForExistence(timeout: 30))
        // Answered before the sheet closes: a question still being worked out
        // is kept on close by design, and would rightly come back.
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.waitForNonExistence(timeout: 30), "the follow-up never finished")
        app.buttons["Done"].firstMatch.tap()
        _ = app.wait(for: .runningForeground, timeout: 10)
        guard openAsk(app) else { return }
        XCTAssertFalse(asked("Why was it late?", in: app).exists, "a closed sheet's conversation came back")
        XCTAssertFalse(asked("Who hurried past?", in: app).exists, "a closed sheet's conversation came back")
    }

    /// Settings › Ask AI › Book extras (PR #21): off by default — the
    /// fixture's reset puts it back off, as a fresh install has it — and it
    /// turns on and back off.
    func testAskBookExtrasSwitch() throws {
        let app = launch(["-IssaUITestFixtureAskProviders"])
        guard openAskAISettings(app) else { return }
        let toggle = app.switches["settings.ask.skipParatext"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "the Book extras switch is missing")
        guard toggle.exists else { return }
        settle(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0", "off unless the reader turns it on")
        capture(app, "askBookExtras")
        tapSwitch(toggle)
        XCTAssertTrue(waitForValue(toggle, "1"), "the switch did not turn on")
        tapSwitch(toggle)
        XCTAssertTrue(waitForValue(toggle, "0"), "could not turn it back off")
    }

    // MARK: - Ask AI settings

    /// Settings › Ask AI, from nothing set up: the page, Apple's servers'
    /// consent (Not Now leaves them off; Turn On turns them on), adding an
    /// account (a refused key says so, nothing is stored before Agree), the
    /// account's page and its removal, the search model, and Ask turned off.
    ///
    /// On a metered network the fixture makes up (1.12.1), so turning Apple's
    /// servers on asks "Download the search model now?", and Wait for Wi-Fi
    /// leaves the model's card waiting, with How it works still there to
    /// open. The model is the fixture's stand-in: its download reaches no
    /// network, and is let run to the end only from the card's own Download.
    func testAskAISettings() throws {
        let app = launch([
            "-IssaUITestFixtureAskProviders", "-IssaUITestFixtureAskSearchModel",
            "-IssaUITestFixtureAskNetwork", "metered",
        ])
        guard openAskAISettings(app) else { return }
        waitForDeviceModel(app)
        capture(app, "askAI")

        // Apple's servers: not on until the reader agrees. Required, not
        // checked if present: the one path off the device must be seen to
        // wait for consent on every run.
        let servers = app.switches["settings.ask.appleServers"].firstMatch
        XCTAssertTrue(servers.waitForExistence(timeout: 10), "Apple's servers' card is missing")
        if servers.exists {
            reveal(servers, in: app)
            XCTAssertEqual(servers.value as? String, "0", "off unless the reader turns them on")
            tapSwitch(servers)
            let turnOn = app.buttons["ask.appleServers.turnOn"].firstMatch
            // Once more if the first tap landed while the page was still
            // settling from the scroll (seen once on the 17 Pro): the switch
            // cannot turn on without the sheet, so a second tap is safe.
            if !turnOn.waitForExistence(timeout: 5) {
                XCTAssertEqual(servers.value as? String, "0", "Apple's servers turned on without asking")
                tapSwitch(servers)
            }
            XCTAssertTrue(turnOn.waitForExistence(timeout: 10), "turning them on asks first")
            // What Turn On agrees to is said whole: a question across a
            // series sends the earlier books' passages too (1.11.0 (79)).
            XCTAssertTrue(sentence(startingWith: "When you ask with Apple’s servers", in: app).label
                .contains("If you ask across a series"), "the consent does not say what a series question sends")
            // And that the search model comes with them (1.12.1).
            XCTAssertTrue(app.descendants(matching: .any)["ask.searchModel.autoNote"].exists,
                          "the consent does not say the search model downloads too")
            capture(app, "askAppleServers")
            app.buttons["ask.appleServers.notNow"].firstMatch.tap()
            XCTAssertEqual(servers.value as? String, "0", "Not Now left Apple's servers on")
            XCTAssertFalse(searchModelQuestion(in: app).waitForExistence(timeout: 2),
                           "Not Now asked about the search model")
            tapSwitch(servers)
            XCTAssertTrue(turnOn.waitForExistence(timeout: 10))
            turnOn.tap()
            // Turned on over a metered network: the search model asks first,
            // once the consent has finished going.
            let question = searchModelQuestion(in: app)
            XCTAssertTrue(question.waitForExistence(timeout: 10),
                          "turning Apple's servers on over cellular did not ask about the search model")
            capture(app, "askSearchModelAsk")
            let wait = app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label == %@", "ask.searchModel.ask.wait", "Wait for Wi-Fi",
            )).firstMatch
            XCTAssertTrue(wait.exists, "the question has no Wait for Wi-Fi")
            wait.tap()
            XCTAssertTrue(question.waitForNonExistence(timeout: 10))
            XCTAssertEqual(servers.value as? String, "1", "Turn On did not turn them on")
            // Agreed once: off and on again goes straight through, and the
            // search model, already waiting for Wi-Fi, does not ask again.
            tapSwitch(servers)
            tapSwitch(servers)
            XCTAssertFalse(turnOn.waitForExistence(timeout: 2), "the consent was asked a second time")
            XCTAssertFalse(searchModelQuestion(in: app).exists, "the search model asked a second time")
        }

        // Adding an account: the three ways in are each a row, and each Add
        // opens that way's own page as the sheet's first page — never the
        // three ways again (1.9.0 (73) asked again from OpenAI's Add, and
        // listed Anthropic's key there). The last row, the first, then the
        // middle, by identity.
        let addChatGPT = app.buttons["settings.ask.add.chatGPT"].firstMatch
        let addOpenAIKey = app.buttons["settings.ask.add.openAIKey"].firstMatch
        let addAnthropicKey = app.buttons["settings.ask.add.anthropicKey"].firstMatch
        let cancelAdd = app.buttons["ask.add.cancel"].firstMatch
        let threeWays = app.descendants(matching: .any)["screen.ask.addAccount"]

        settle(addAnthropicKey, in: app)
        XCTAssertTrue(addAnthropicKey.exists, "Anthropic's key is offered to add")
        // The three rows, at every width and the largest text.
        capture(app, "askAccounts")
        addAnthropicKey.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.key.anthropic"].waitForExistence(timeout: 10),
                      "Anthropic's Add did not open Anthropic's key page")
        XCTAssertFalse(app.descendants(matching: .any)["screen.ask.key.openai"].exists)
        XCTAssertFalse(threeWays.exists, "Anthropic's Add asked which way again")
        XCTAssertTrue(cancelAdd.waitForExistence(timeout: 10), "the key page, opened first, has Cancel")
        cancelAdd.tap()

        reveal(addChatGPT, in: app)
        XCTAssertTrue(addChatGPT.exists, "a ChatGPT account is offered to add")
        addChatGPT.tap()
        let agreeChatGPT = app.buttons["ask.chatGPT.agree"].firstMatch
        XCTAssertTrue(agreeChatGPT.waitForExistence(timeout: 10), "ChatGPT asks for agreement before signing in")
        XCTAssertFalse(threeWays.exists, "ChatGPT's Add asked which way again")
        XCTAssertTrue(sentence(startingWith: "When you ask with ChatGPT", in: app).label
            .contains("If you ask across a series"),
            "ChatGPT's page does not say what a question sends before Agree and Sign In")
        XCTAssertTrue(app.descendants(matching: .any)["ask.searchModel.autoNote"].exists,
                      "ChatGPT's page does not say the search model downloads too")
        capture(app, "askChatGPT")
        // A key instead, from ChatGPT's page, and back to ChatGPT's — not to
        // the three ways.
        app.buttons["ask.chatGPT.useKey"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.key.openai"].waitForExistence(timeout: 10))
        app.goBack()
        XCTAssertTrue(agreeChatGPT.waitForExistence(timeout: 10), "back from the key went somewhere other than ChatGPT")
        XCTAssertFalse(threeWays.exists)
        XCTAssertTrue(cancelAdd.exists, "ChatGPT's page, opened first, has Cancel")
        cancelAdd.tap()

        reveal(addOpenAIKey, in: app)
        XCTAssertTrue(addOpenAIKey.exists, "an OpenAI key is offered to add")
        addOpenAIKey.tap()
        let field = app.secureTextFields["aiKey.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no key field")
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.key.openai"].exists,
                      "the OpenAI key's Add opened another page")
        XCTAssertFalse(threeWays.exists, "the OpenAI key's Add asked which way again")
        XCTAssertTrue(app.descendants(matching: .any)["ask.searchModel.autoNote"].exists,
                      "the key's page does not say the search model downloads too")
        capture(app, "askKeyEnter")
        field.tap()
        field.typeText("bad-key")
        let check = app.buttons["aiKey.check"].firstMatch
        reveal(check, in: app)
        check.tap()
        let problem = app.descendants(matching: .any)["aiKey.problem"].firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 10), "a refused key says so")
        XCTAssertTrue(problem.isHittable, "the refusal is scrolled to where it can be read")
        capture(app, "askKeyRefused")

        for _ in 0..<8 where !(field.exists && field.isHittable) { app.swipeDown(velocity: .slow) }
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + "sk-proj-fixture")
        reveal(check, in: app)
        check.tap()
        let luna = app.buttons["aiKey.model.gpt-6-luna"].firstMatch
        XCTAssertTrue(luna.waitForExistence(timeout: 10), "the key's models are listed")
        // The button is in a bar under the list, in view as the page opens:
        // nothing is scrolled to reach it. As the list's last row it was off
        // the bottom of a long list, and on the iPad's sheet testers ticked a
        // model and closed the page without ever connecting (1.11.0 (78)).
        let agree = app.buttons["aiKey.agree"].firstMatch
        XCTAssertTrue(agree.waitForExistence(timeout: 10), "no Agree and Add Key")
        XCTAssertTrue(agree.isHittable && app.frame.contains(agree.frame),
                      "Agree and Add Key is not in view as the page opens")
        XCTAssertTrue(app.switches["ask.model.makeDefault"].firstMatch.exists, "Make it my default left the page")
        XCTAssertTrue(sentence(startingWith: "When you ask with this key", in: app).label
            .contains("If you ask across a series"), "the key's consent does not say what a series question sends")
        // The model a new OpenAI connection starts on is the newest Terra,
        // first in the list and ticked.
        let terra = app.buttons["aiKey.model.gpt-6.1-terra"].firstMatch
        let sol = app.buttons["aiKey.model.gpt-6.2-sol"].firstMatch
        XCTAssertTrue(terra.exists && terra.isSelected, "the newest Terra is not the model preselected")
        XCTAssertFalse(sol.exists && sol.isSelected, "Sol is still the model preselected")
        // The models the app was not tested with are one row, closed.
        let untested = app.buttons["aiKey.model.gpt-4.1-mini"].firstMatch
        XCTAssertFalse(untested.exists, "an untested model is listed outside Other models")
        capture(app, "askModel")
        let others = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "aiKey.model.others", "Other models",
        )).firstMatch
        revealAboveBar(others, in: app)
        XCTAssertTrue(others.exists, "no Other models row")
        others.tap()
        // A middle row of the folded ones, by identity, then the last of the
        // tested: each tick lands on the row pressed and nowhere else.
        XCTAssertTrue(untested.waitForExistence(timeout: 10), "Other models did not open")
        revealAboveBar(untested, in: app)
        untested.tap()
        XCTAssertTrue(untested.isSelected, "the untested model pressed is not the one ticked")
        let above = app.buttons["aiKey.model.gpt-5.6-sol"].firstMatch
        XCTAssertFalse(above.exists && above.isSelected, "the tick landed on the row above the one pressed")
        XCTAssertFalse(terra.exists && terra.isSelected, "two models are ticked")
        XCTAssertTrue(agree.isHittable, "Agree and Add Key left the page when Other models opened")
        capture(app, "askModelOthers")
        revealAboveBar(luna, in: app, towardsTop: true)
        luna.tap()
        XCTAssertTrue(luna.isSelected, "Luna was pressed and is not the model ticked")
        XCTAssertFalse(untested.exists && untested.isSelected, "the earlier choice is still ticked")
        // Leaving here stores nothing. Still without a scroll.
        XCTAssertTrue(agree.exists && agree.isHittable, "Agree and Add Key cannot be reached")
        agree.tap()

        // Connected: a switch, and the account's own page.
        let openAISwitch = app.switches["settings.ask.account.openai.switch"].firstMatch
        XCTAssertTrue(openAISwitch.waitForExistence(timeout: 10), "agreeing connected OpenAI")
        XCTAssertFalse(app.switches["settings.ask.account.anthropic.switch"].exists, "only OpenAI was connected")
        XCTAssertEqual(openAISwitch.value as? String, "1", "a newly connected account is on")
        // A second method on, still on cellular: the reader has already said
        // to wait for Wi-Fi, and is not asked again.
        XCTAssertFalse(searchModelQuestion(in: app).waitForExistence(timeout: 3),
                       "connecting an account asked about the search model again")
        // All three ways are still listed: ChatGPT says it would replace the
        // key, and Anthropic's key is still there to add.
        XCTAssertTrue(addChatGPT.exists, "ChatGPT is no longer offered beside the key")
        let replacesKey = NSPredicate(format: "label CONTAINS %@", "Replaces your OpenAI key")
        XCTAssertTrue(app.descendants(matching: .any).matching(replacesKey).firstMatch.exists,
                      "ChatGPT does not say it replaces the key")
        XCTAssertFalse(addOpenAIKey.exists, "the connected key is still offered to add")
        XCTAssertTrue(addAnthropicKey.exists)
        settle(addAnthropicKey, in: app)
        capture(app, "askAccountsKey")
        let manage = app.buttons["settings.ask.account.openai.manage"].firstMatch
        reveal(manage, in: app)
        manage.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.manage.openai"].waitForExistence(timeout: 10))
        capture(app, "askManage")
        // The account's Model page has the same bar: Use This Model is in
        // view under the list, with the model connected (Luna, the last of
        // the tested) ticked, and a middle row pressed is the one stored.
        let changeModel = app.buttons["aiKey.changeModel"].firstMatch
        reveal(changeModel, in: app)
        changeModel.tap()
        let useModel = app.buttons["aiKey.useModel"].firstMatch
        XCTAssertTrue(useModel.waitForExistence(timeout: 10), "the Model page has no Use This Model")
        XCTAssertTrue(useModel.isHittable && app.frame.contains(useModel.frame),
                      "Use This Model is not in view as the page opens")
        XCTAssertFalse(useModel.isEnabled, "Use This Model is offered for the model already in use")
        revealAboveBar(luna, in: app)
        XCTAssertTrue(luna.exists && luna.isSelected, "the model connected is not the one ticked")
        let astra = app.buttons["aiKey.model.gpt-6.2-astra"].firstMatch
        revealAboveBar(astra, in: app, towardsTop: true)
        astra.tap()
        XCTAssertTrue(astra.isSelected, "the model pressed is not the one ticked")
        XCTAssertFalse(luna.exists && luna.isSelected, "the tick stayed on the model in use")
        capture(app, "askManageModel")
        XCTAssertTrue(useModel.isEnabled && useModel.isHittable, "Use This Model cannot be pressed")
        useModel.tap()
        let stored = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND (label CONTAINS %@ OR value CONTAINS %@)",
            "aiKey.changeModel", "GPT-6.2 Astra", "GPT-6.2 Astra",
        )).firstMatch
        XCTAssertTrue(stored.waitForExistence(timeout: 10), "the account's model is not the one chosen")
        let remove = app.buttons["aiKey.remove"].firstMatch
        reveal(remove, in: app)
        remove.tap()
        let confirm = app.buttons["aiKey.remove.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "removing asks first")
        confirm.tap()
        XCTAssertTrue(addOpenAIKey.waitForExistence(timeout: 10), "the key was not removed")

        // What each place is sent, in its own card's band (1.12.1): the
        // Default picker's line, in place of the labels. Read by identity, so
        // a band that lost its line is caught on the card it left, and with no
        // scrolling: the page is not a lazy list, and the bands are in its
        // tree wherever it stands. The section that said it all again under
        // the cards is gone.
        let sending = "Your questions and the book up to this point."
        for card in ["apple", "accounts"] {
            let band = app.descendants(matching: .any)["settings.ask.place.\(card).band"].firstMatch
            XCTAssertTrue(band.waitForExistence(timeout: 10), "the \(card) card has no band")
            XCTAssertTrue(band.label.hasSuffix(": \(sending)"), "the \(card) card's band says “\(band.label)”")
        }
        let deviceBand = app.descendants(matching: .any)["settings.ask.place.device.band"].firstMatch
        XCTAssertTrue(deviceBand.exists, "the device's card has no band")
        XCTAssertFalse(deviceBand.label.contains(sending), "the device's card says something leaves it")
        XCTAssertFalse(sentence(startingWith: "What is sent when you ask", in: app).exists,
                       "the section under the cards is back")

        // The search model, waiting for Wi-Fi since Wait was chosen above, and
        // so not downloaded: its How it works is still there to open.
        let waiting = app.descendants(matching: .any)["settings.ask.searchModel.waiting"].firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 5), "the search model's card does not say it is waiting")
        let howItWorks = app.buttons["settings.ask.searchModel.howItWorks"].firstMatch
        if howItWorks.waitForExistence(timeout: 5) {
            reveal(howItWorks, in: app)
            capture(app, "askSearchModelWaiting")
            howItWorks.tap()
            XCTAssertTrue(app.descendants(matching: .any)["screen.ask.searchModel"].waitForExistence(timeout: 10))
            capture(app, "askSearchModel")
            app.goBack()
        } else {
            XCTFail("the search model's card is missing")
        }

        // Download from the card: the stand-in's download, which goes a little
        // way, holds, and finishes. Ready, the card says why the model is
        // here, and Remove says what removing it means before it does.
        let download = app.buttons["settings.ask.searchModel.download"].firstMatch
        reveal(download, in: app)
        XCTAssertTrue(download.exists, "the waiting card has no Download")
        download.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.ask.searchModel.downloading"].waitForExistence(timeout: 5),
                      "Download did not start the download")
        let why = app.descendants(matching: .any)["settings.ask.searchModel.why"].firstMatch
        XCTAssertTrue(why.waitForExistence(timeout: 20), "the downloaded model's card does not say why it is here")
        let removeModel = app.buttons["settings.ask.searchModel.remove"].firstMatch
        reveal(removeModel, in: app)
        capture(app, "askSearchModelReady")
        removeModel.tap()
        let removeConfirm = app.buttons["settings.ask.searchModel.remove.confirm"].firstMatch
        XCTAssertTrue(removeConfirm.waitForExistence(timeout: 10), "removing the model asks first")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "won’t download again unless you tap Download",
        )).firstMatch.exists, "the removal does not say the model stays removed")
        capture(app, "askSearchModelRemove")
        removeConfirm.tap()
        XCTAssertTrue(download.waitForExistence(timeout: 10), "the removed model's card offers no Download")
        XCTAssertFalse(waiting.exists, "a removed model is still waiting for Wi-Fi")

        // Ask off: only the switch is left. From the foot of the page now.
        for _ in 0..<16 where !app.switches["settings.ask.toggle"].firstMatch.isHittable {
            app.swipeDown(velocity: .fast)
        }
        tapSwitch(app.switches["settings.ask.toggle"].firstMatch)
        XCTAssertTrue(app.descendants(matching: .any)["settings.ask.offNote"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["settings.ask.place.device"].exists)
        capture(app, "askAIOff")
    }

    /// The three ways to connect, as one sheet: only where the reader has not
    /// picked one — Default › None yet, on a device that cannot answer, with
    /// nothing connected. Each way opens its own page from there.
    func testAskAddAccountFromNoneYet() throws {
        let app = launch(["-IssaUITestFixtureAskProviders", "-IssaUITestFixtureAskNoDeviceModel"])
        guard openAskAISettings(app) else { return }
        // Waited for, not read once: the page learns this device cannot
        // answer only when its first refresh has run.
        let noneYet = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "settings.ask.default", "None yet",
        )).firstMatch
        XCTAssertTrue(noneYet.waitForExistence(timeout: 10), "with nowhere to ask, the Default row is not None yet")
        reveal(noneYet, in: app)
        noneYet.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.addAccount"].waitForExistence(timeout: 10),
                      "None yet did not offer the ways to connect")
        capture(app, "askAddAccount")
        // The middle way, by identity: OpenAI's key, not Anthropic's.
        app.buttons["ask.add.openAIKey"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.key.openai"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["screen.ask.key.anthropic"].exists)
        app.goBack()
        // And the last: Anthropic's key, not OpenAI's.
        let anthropic = app.buttons["ask.add.anthropicKey"].firstMatch
        XCTAssertTrue(anthropic.waitForExistence(timeout: 10), "back from a key did not return to the three ways")
        anthropic.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.key.anthropic"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["screen.ask.key.openai"].exists)
        app.goBack()
        let cancel = app.buttons["ask.add.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
    }

    /// Settings › Ask AI set up: two accounts, Anthropic switched off, OpenAI
    /// the default, Apple's servers on — and the Default picker, with the
    /// switched-off account in its own section.
    func testAskAISetUp() throws {
        let app = launch([
            "-IssaUITestFixtureAskProviders", "-IssaUITestFixtureAskKeys", "anthropic,openai",
            "-IssaUITestFixtureAskDefault", "openai", "-IssaUITestFixtureAskProvidersOff", "anthropic",
            "-IssaUITestFixtureAskAppleServersOn",
        ])
        guard openAskAISettings(app) else { return }
        waitForDeviceModel(app)
        XCTAssertTrue(app.descendants(matching: .any)["settings.ask.default"].firstMatch.label.contains("OpenAI"),
                      "OpenAI is the default")
        capture(app, "askAISetUp")
        let anthropic = app.switches["settings.ask.account.anthropic.switch"].firstMatch
        settle(anthropic, in: app)
        XCTAssertEqual(anthropic.value as? String, "0", "Anthropic starts switched off")
        // The last row, by identity: its switch and its page are Anthropic's.
        tapSwitch(anthropic)
        XCTAssertTrue(waitForValue(anthropic, "1"), "Anthropic's switch did not turn it on")
        XCTAssertEqual(app.switches["settings.ask.account.openai.switch"].firstMatch.value as? String, "1",
                       "turning Anthropic on moved OpenAI's switch")
        let manageAnthropic = app.buttons["settings.ask.account.anthropic.manage"].firstMatch
        reveal(manageAnthropic, in: app)
        manageAnthropic.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.manage.anthropic"].waitForExistence(timeout: 10),
                      "Anthropic's row did not open Anthropic's page")
        app.goBack()
        // Let the page finish sliding back first: a tap sent during the pop
        // was lost on the extra-large-text phone and the Duo (3 Dec 2026), and
        // Anthropic stayed on.
        XCTAssertTrue(app.descendants(matching: .any)["screen.askAI"].firstMatch.waitForExistence(timeout: 10))
        settle(anthropic, in: app)
        tapSwitch(anthropic)
        XCTAssertTrue(waitForValue(anthropic, "0"), "Anthropic's switch did not turn it back off")

        let defaultRow = app.descendants(matching: .any)["settings.ask.default"].firstMatch
        for _ in 0..<10 where !defaultRow.isHittable {
            app.swipeDown(velocity: .fast)
        }
        // A tap while the fast swipes' momentum is still carrying the page
        // only stops it (the iPhone Duo's outer display, 3 Dec 2026). And the
        // swipes can stop with the row half off the top of that display, where
        // `isHittable` still says yes: `settle` waits, then brings it in.
        settle(defaultRow, in: app)
        defaultRow.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.ask.default"].waitForExistence(timeout: 10))
        capture(app, "askAIDefault")
        // Each row says what that place is sent, under its chip (1.12.1). By
        // identity, and on the rows after the first as well — the device in
        // the middle, Apple's servers last — so a line drawn only on the
        // default's row, or the default's line on every row, is caught. Top
        // to bottom, each brought into view first: at the largest text the
        // list has not built its last rows until they are scrolled to.
        let sending = "Your questions and the book up to this point."
        for (row, line) in [
            ("ask.default.openai", sending),
            ("ask.default.device", "The answer is made on this"),
            ("ask.default.cloud", sending),
        ] {
            let place = app.buttons[row].firstMatch
            reveal(place, in: app)
            XCTAssertTrue(place.exists, "no \(row) row")
            XCTAssertTrue(place.label.contains(line), "\(row) says “\(place.label)”")
            if row == "ask.default.device" {
                XCTAssertFalse(place.label.contains(sending), "the device's row says something leaves it")
            }
        }
        // At the largest text size the follow-up line under each place puts
        // the switched-off accounts screens below, where a list has not built
        // their rows yet; bring the row up before looking for it.
        let offAnthropic = app.descendants(matching: .any)["ask.default.off.anthropic"].firstMatch
        reveal(offAnthropic, in: app)
        XCTAssertTrue(offAnthropic.exists, "a switched-off account is listed as off")
        let device = app.buttons["ask.default.device"].firstMatch
        for _ in 0..<12 where !(device.exists && device.isHittable) {
            app.swipeDown(velocity: .slow)
        }
        sleep(1)
        device.tap()
        app.goBack()
        XCTAssertTrue(app.descendants(matching: .any)["settings.ask.default"].firstMatch.label.contains("This"),
                      "choosing the device made it the default")
    }

    /// The alert that asks "Download the search model now?" (1.12.1).
    private func searchModelQuestion(in app: XCUIApplication) -> XCUIElement {
        app.alerts.matching(NSPredicate(format: "label CONTAINS %@", "Download the search model now?")).firstMatch
    }

    /// Settings, then its Ask AI row.
    @discardableResult
    private func openAskAISettings(_ app: XCUIApplication) -> Bool {
        waitForLibrary(app)
        selectTab("Settings", in: app)
        let row = app.buttons["settings.ask"].firstMatch
        for _ in 0..<6 where !(row.exists && row.isHittable) {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        guard row.waitForExistence(timeout: 15) else {
            XCTFail("no Ask AI row in Settings")
            return false
        }
        row.tap()
        let page = app.descendants(matching: .any)["screen.askAI"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10), "the Ask AI page did not open")
        return page.exists
    }

    /// Brings `element` on screen and holds it there for a picture: a swipe's
    /// momentum carried the accounts card past the top before the capture
    /// (29 Nov 2026), so the page is let settle and then nudged back gently.
    private func settle(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app)
        sleep(2)
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        for _ in 0..<8 where !isWithinReach(element, in: app) {
            if element.frame.midY < app.frame.midY {
                upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3)
            } else {
                lower.press(forDuration: 0.1, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.3)
            }
            sleep(1)
        }
    }

    /// Whether a tap on the middle of `element` reaches it: on screen, and
    /// not at the screen's very edge.
    ///
    /// `isHittable` alone says yes to a row half off the top of iPhone Duo's
    /// outer display, which has no bar there. The tap on its middle then
    /// lands three points from the top of the screen, iOS takes it as "scroll
    /// to the top", and nothing opens: the Default row failed that way twice
    /// running once the page had grown by a section (7 Dec 2026).
    private func isWithinReach(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists, element.isHittable else { return false }
        let middle = element.frame.midY
        return middle > app.frame.minY + 60 && middle < app.frame.maxY - 60
    }

    /// The text on screen that begins with `words`: a sentence of the Ask AI
    /// pages, found by what it says.
    private func sentence(startingWith words: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
    }

    /// Drags the page until `element` is just under the title bar, for a
    /// picture of what follows it: `reveal` stops as soon as an element can
    /// be tapped, which for one coming up from below is the foot of the
    /// screen, with everything under it still out of sight.
    ///
    /// Slow drags with a hold, so no momentum carries the page on, each no
    /// longer than the distance left.
    private func bringToTop(_ element: XCUIElement, in app: XCUIApplication) {
        let bars = app.navigationBars.allElementsBoundByIndex.map(\.frame.maxY)
        let top = (bars.max() ?? app.frame.minY) + 8
        for _ in 0..<8 {
            guard element.exists else { return }
            let distance = element.frame.minY - top
            guard distance > 16 else { return }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            let to = from.withOffset(CGVector(dx: 0, dy: -min(distance, app.frame.height * 0.4)))
            from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
    }

    /// Waits for this simulator's own Apple Intelligence model, reopening the
    /// page, which reads availability as it opens.
    ///
    /// A simulator made fresh for the sweep can report the model still
    /// downloading for a while, and the page then rightly disables Apple's
    /// servers and says so (seen on the extra-large-text phone, 29 Nov 2026:
    /// the consent check failed twice on a disabled switch). That is the
    /// simulator, not the app; the pictures and the consent check want a
    /// device that can answer.
    private func waitForDeviceModel(_ app: XCUIApplication) {
        let notReady = app.descendants(matching: .any)["settings.ask.device.notReady"]
        let deadline = Date().addingTimeInterval(180)
        while notReady.exists, Date() < deadline {
            app.goBack()
            sleep(10)
            let row = app.buttons["settings.ask"].firstMatch
            guard row.waitForExistence(timeout: 10) else { break }
            row.tap()
            _ = app.descendants(matching: .any)["screen.askAI"].firstMatch.waitForExistence(timeout: 10)
        }
        XCTAssertFalse(notReady.exists, "this simulator's Apple Intelligence was still downloading its model after 3 minutes")
    }

    /// Scrolls until `element` can be tapped. The Ask AI pages are long, and
    /// at the largest text sizes most of a page is below the screen.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !(element.exists && element.isHittable) {
            app.swipeUp(velocity: .slow)
        }
    }

    /// Scrolls a list of models that has a bar fixed under it until `element`
    /// is whole between the page's title bar and that bar, where a tap on its
    /// middle reaches it.
    ///
    /// Not `reveal`, for two reasons. It stops at `isHittable`, which a row
    /// lying under the bar still is: on this test's first run the tap that
    /// followed never ticked the row on the iPad, and at the largest text the
    /// tap meant for "Other models" took the whole sheet away, the row being
    /// under the part of the bar that holds the button. And it swipes from
    /// the middle of the screen, which at the largest text is the bar.
    ///
    /// In short drags, each less than the room a row has to land in: a longer
    /// one can carry a tall row from under the bar to under the title in one
    /// move, and it is never seen in between.
    ///
    /// - Parameter towardsTop: where to look for a row the list has not drawn:
    ///   above what is showing, or below it.
    private func revealAboveBar(_ element: XCUIElement, in app: XCUIApplication, towardsTop: Bool = false) {
        let bar = app.descendants(matching: .any)["ask.pinnedBar"].firstMatch
        guard bar.waitForExistence(timeout: 10) else { return XCTFail("the page has no bar under its list") }
        let bottom = bar.frame.minY
        // The page's own title bar: the lowest one above the bar. A sheet's
        // sits below the one of the page behind it.
        let top = app.navigationBars.allElementsBoundByIndex
            .map(\.frame.maxY).filter { $0 < bottom }.max() ?? app.frame.minY
        let room = bottom - top
        guard room >= 120 else { return XCTFail("the bar leaves no list to scroll") }
        let inView = {
            element.exists && element.frame.minY >= top && element.frame.maxY <= bottom
        }
        let step = min(160, room * 0.4)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let lower = origin.withOffset(CGVector(dx: bar.frame.midX, dy: bottom - 24))
        let upper = origin.withOffset(CGVector(dx: bar.frame.midX, dy: bottom - 24 - step))
        for _ in 0..<24 where !inView() {
            // A row that is drawn says which side of the room it is on.
            let above = element.exists ? element.frame.minY < top : towardsTop
            if above {
                upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3)
            } else {
                lower.press(forDuration: 0.1, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.3)
            }
        }
        XCTAssertTrue(inView(), "\(element) could not be brought between the title bar and the bar under the list")
    }

    /// Taps a switch by its knob, where XCUITest exposes one: a tap on the
    /// row's centre can land on its label.
    private func tapSwitch(_ toggle: XCUIElement) {
        let knob = toggle.switches.firstMatch
        (knob.exists ? knob : toggle).tap()
    }

    /// Waits for a switch to read `value`. Read straight after a tap, while
    /// the glass knob is still sliding, a switch could read its old value on
    /// the extra-large-text phone and the Duo's outer display (3 Dec 2026),
    /// and the next tap went too soon.
    private func waitForValue(_ toggle: XCUIElement, _ value: String, timeout: TimeInterval = 5) -> Bool {
        let reads = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: reads, object: toggle)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    // MARK: - The reader's chrome

    /// The top bar: every tool in its own 44-point square, in the order the
    /// design gives, all of them in the bar rather than folded into the menu.
    ///
    /// At every width this sweep visits — 375 is the narrowest phone, and the
    /// full row is 316 points of it with Ask showing — so a regression that
    /// pushes Find into the ellipsis on a phone fails here before anyone sees
    /// it. The folded rows are for an iPad window too narrow to reach from
    /// here.
    private func assertReaderTopBar(_ app: XCUIApplication, _ reference: LayoutReference) {
        let ask = app.buttons["reader.ask"].firstMatch
        let bookmark = app.buttons
            .matching(NSPredicate(format: "label IN %@", ["Bookmark this page", "Remove bookmark"]))
            .firstMatch
        // Left to right. Ask is on a capable device's bar only, so it is
        // measured when it is there and not required.
        var row: [(name: String, element: XCUIElement)] = [
            ("back", app.buttons["Back to the book"].firstMatch),
        ]
        if ask.exists { row.append(("ask", ask)) }
        row += [
            ("find", app.buttons["reader.find"].firstMatch),
            ("text options", app.buttons["Text options for this book"].firstMatch),
            ("marks", app.buttons["reader.marks"].firstMatch),
            ("bookmark", bookmark),
            ("more", app.descendants(matching: .any)["reader.more"].firstMatch),
        ]

        var previousEdge = reference.window.minX
        for (name, element) in row {
            guard element.exists else {
                XCTFail("the top bar has no \(name) button")
                continue
            }
            let frame = element.frame
            XCTAssertGreaterThanOrEqual(
                frame.width, 43.5, "\(name) is \(frame.width) points wide, under a finger's 44")
            XCTAssertGreaterThanOrEqual(
                frame.height, 43.5, "\(name) is \(frame.height) points tall, under a finger's 44")
            XCTAssertGreaterThanOrEqual(
                frame.minX, previousEdge - 0.5, "\(name) overlaps what is to its left")
            XCTAssertLessThanOrEqual(
                frame.maxX, reference.window.maxX + 0.5, "\(name) runs off the right edge")
            previousEdge = frame.maxX
        }

        // The square is the button, not just the glyph in it: a tap near the
        // corner of the bookmark's square, well clear of its 15-point glyph,
        // has to toggle it.
        guard bookmark.exists else { return }
        let before = bookmark.label
        bookmark.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.08)).tap()
        let flipped = app.buttons
            .matching(NSPredicate(format: "label IN %@ AND label != %@",
                                  ["Bookmark this page", "Remove bookmark"], before))
            .firstMatch
        XCTAssertTrue(flipped.waitForExistence(timeout: 5),
                      "a tap in the corner of the bookmark's square did nothing")
        // And back, so what follows sees the page as it found it.
        flipped.tap()
        XCTAssertTrue(app.buttons[before].waitForExistence(timeout: 5))
    }

    /// Whether this device has a band under the footer tall enough to hold the
    /// title (`ReaderView.bookTitleBandMinimum`): a notched phone's 34 points
    /// does; the sweep's home-button phone has none, and an iPad's 20 would
    /// put the line on the home indicator, so neither shows it. Nil for a run
    /// the script did not name, which then checks the title only if it is
    /// there.
    private var deviceHasTitleBand: Bool? {
        switch deviceSlug {
        case "device": nil
        case "iphone-se3", "ipad-a16": false
        default: true
        }
    }

    /// The book's title sits below the footer's controls, in the home
    /// indicator's band, clear of the indicator and of the controls.
    private func assertBookTitleUnderFooter(_ app: XCUIApplication, _ reference: LayoutReference) {
        let title = app.descendants(matching: .any)["reader.bookTitle"].firstMatch
        switch deviceHasTitleBand {
        case false?:
            XCTAssertFalse(title.waitForExistence(timeout: 2),
                           "a device with no band under the footer drew the title anyway")
            return
        case true?:
            XCTAssertTrue(title.waitForExistence(timeout: 10), "no book title under the footer")
        case nil:
            guard title.waitForExistence(timeout: 3) else { return }
        }
        let frame = title.frame
        XCTAssertTrue(title.label.contains("Peter and Wendy"), "the title says \(title.label)")
        // The band is the bottom 34 points on a notched phone, and the
        // indicator rests in its last 13.
        XCTAssertGreaterThanOrEqual(frame.minY, reference.window.maxY - 34 - 0.5,
                                    "the title is above the band, in the footer")
        XCTAssertLessThanOrEqual(frame.maxY, reference.window.maxY - 13 + 0.5,
                                 "the title reaches the home indicator")
        XCTAssertGreaterThanOrEqual(frame.minX, reference.window.minX)
        XCTAssertLessThanOrEqual(frame.maxX, reference.window.maxX)
        // On the page's column: the window's middle on a phone, and short of
        // the rail on iPhone Duo, which takes the unsafe band down the side.
        XCTAssertEqual(frame.midX, reference.safe.midX, accuracy: 2, "the title is not centred")

        // Below every control in the footer, not beside or over any.
        let lowest = app.buttons.allElementsBoundByIndex
            .map(\.frame)
            .filter { $0.minY > reference.window.maxY * 0.8 && $0.maxY < frame.minY + 1 }
            .map(\.maxY)
            .max()
        XCTAssertNotNil(lowest, "no footer control found above the title")
        // Not the title itself, which the tree also reports where it is laid
        // out before its offset into the band.
        let overlapping = app.buttons.allElementsBoundByIndex
            .filter { $0.label != title.label }
            .map(\.frame)
            .filter { $0.minY > reference.window.maxY * 0.8 && $0.intersects(frame) }
        XCTAssertTrue(overlapping.isEmpty, "the title overlaps a footer control: \(overlapping)")
    }

    /// Hiding the chrome takes the title with it and moves nothing: the page
    /// is exactly where it was, so no line re-paginated.
    private func assertChromeLeavesThePageAlone(_ app: XCUIApplication, _ page: XCUIElement) {
        let title = app.descendants(matching: .any)["reader.bookTitle"].firstMatch
        let back = app.buttons["Back to the book"].firstMatch
        let hadTitle = title.exists
        let before = page.frame
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // Not "does not exist": a bar faded to nothing and made untappable is
        // still in the accessibility tree. A rail faded to nothing is not, and
        // asking whether a missing element is hittable raises, so either will
        // do.
        let gone = NSPredicate { _, _ in !back.exists || !back.isHittable }
        let hidden = XCTNSPredicateExpectation(predicate: gone, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [hidden], timeout: 5), .completed,
                       "the middle tap did not hide the bars")
        if hadTitle {
            XCTAssertFalse(title.exists, "the title stayed on screen with the chrome hidden")
        }
        XCTAssertEqual(page.frame, before, "hiding the chrome moved the page")
        // Back, for whatever follows.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let shown = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in back.exists && back.isHittable }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed,
                       "the bars did not come back")
        if hadTitle {
            XCTAssertTrue(title.waitForExistence(timeout: 5), "the title did not come back")
        }
        XCTAssertEqual(page.frame, before, "showing the chrome moved the page")
    }

    /// Find and Marks are in the bar, so the menu holds Contents and Stop
    /// Narration and neither of them. Marks is told apart by its label: the
    /// bar's is "Bookmarks and highlights", the menu's is "Marks".
    ///
    /// And the open menu reaches below the bar. iOS opens a menu out of its
    /// button, so a menu of one row sits on the bar itself, over the tools
    /// beside the button, in a glass they show through. 1.5.2's first build did
    /// that whenever no sentence was lit, and this sheet showed it with nothing
    /// here measuring it.
    private func assertEllipsisMenuHoldsContents(_ app: XCUIApplication) {
        let more = app.descendants(matching: .any)["reader.more"].firstMatch
        guard more.exists else { return }
        let barBottom = app.buttons["Back to the book"].firstMatch.frame.maxY
        more.tap()
        let contents = app.descendants(matching: .any)["Contents"].firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5), "the ellipsis menu has no Contents")
        XCTAssertFalse(app.buttons["Marks"].exists, "Marks is in the menu as well as the bar")
        let stop = stopNarrationItem(app)
        XCTAssertTrue(stop.exists, "a narrated book's menu has no Stop Narration")
        if stop.exists, !usesAccessibilityTextSize {
            XCTAssertFalse(stop.isEnabled, "Stop Narration is enabled with nothing lit")
        }
        XCTAssertTrue(app.descendants(matching: .any)["Sync history"].firstMatch.exists,
                      "the ellipsis menu has no Sync history")
        let lowest = lowestMenuRow(app)
        XCTAssertGreaterThan(lowest, barBottom + 0.5,
                             "the open menu ends at \(lowest), on the top bar (which ends at \(barBottom))")
        capture(app, "readerMore")
        closeMenu(app, below: lowest)
        XCTAssertTrue(app.buttons["Back to the book"].firstMatch.waitForExistence(timeout: 5))
    }

    /// Whether the run is at an accessibility text size, where a menu's rows
    /// stop being buttons to the accessibility tree and so carry no enabled
    /// state worth reading.
    private var usesAccessibilityTextSize: Bool {
        UIScreen.main.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    }

    /// Out of an open menu without choosing anything: a tap below its lowest
    /// row, never at a fixed spot. At an accessibility text size the menu
    /// reaches halfway down the screen, and the tap at 30 % that used to close
    /// it landed on Stop Narration and chose it.
    /// The bottom of the open menu's lowest row, whichever it is. A menu that
    /// opens upward, as one from iPhone Duo's rail does, lists its rows the
    /// other way up, so Contents and Stop are not always the last.
    private func lowestMenuRow(_ app: XCUIApplication) -> CGFloat {
        ["Find in book", "Marks", "Contents", "Stop Narration", "Sync history"]
            .map { app.descendants(matching: .any)[$0].firstMatch }
            .filter(\.exists)
            .map(\.frame.maxY)
            .max() ?? 0
    }

    private func closeMenu(_ app: XCUIApplication, below lowest: CGFloat) {
        let window = app.windows.firstMatch.frame
        let y = min(lowest + 60, window.maxY * 0.8) / window.height
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).tap()
    }

    // MARK: - Sync history

    /// The page as the reader's menu opens it, a place gone back to from its
    /// middle and its last row, and what is kept.
    ///
    /// The fixture's lines name the design's chapters and lead to the two the
    /// planted book has: an odd chapter to its first, an even one to its
    /// second (`HistoryFixture`). So where the page goes says which row was
    /// acted on, and the row pressed and the words over the page have to name
    /// the same place.
    func testSyncHistory() throws {
        let app = launch(["-issa.library.mode", "all", "-IssaUITestFixtureHistory"])
        guard let (reference, page) = try openReader(app) else { return }
        openHistory(app)
        capture(app, "syncHistory")

        let moments = app.buttons.matching(identifier: "history.moment")
        let count = moments.count
        guard count >= 5 else { return XCTFail("the newest session shows \(count) places") }
        for index in 0 ..< count where moments.element(boundBy: index).isHittable {
            let frame = moments.element(boundBy: index).frame
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "row \(index) is \(frame.height) points tall")
            XCTAssertGreaterThanOrEqual(frame.minX, reference.window.minX - 0.5)
            XCTAssertLessThanOrEqual(frame.maxX, reference.window.maxX + 0.5)
        }

        for index in [count / 2, count - 1] {
            if index != count / 2 { openHistory(app) }
            let row = moments.element(boundBy: index)
            bringIntoReach(row, app)
            // "Go back to Ch. 11 · 4:12, 10:57 PM"
            let spoken = row.label
            let named = String(spoken.dropFirst("Go back to ".count).prefix { $0 != "," })
            XCTAssertTrue(named.hasPrefix("Ch. "), "row \(index) names no place: \(spoken)")
            row.tap()
            let undo = app.buttons["toast.action"].firstMatch
            guard undo.waitForExistence(timeout: 10) else {
                capture(app, "syncHistoryReturned")
                return XCTFail("nothing said the book went back to \(named)")
            }
            XCTAssertTrue(says(app, "Back at \(named)"), "row \(index) went somewhere other than \(named)")
            let number = Int(named.dropFirst("Ch. ".count).prefix(while: \.isNumber)) ?? 0
            let chapter = number.isMultiple(of: 2) ? "Chapter Two" : "Chapter One"
            XCTAssertTrue((page.value as? String ?? "").contains(chapter),
                          "\(named) leads to \(chapter), and the page is \(String(describing: page.value))")
            if index == count / 2 { capture(app, "syncHistoryReturned") }
            undo.tap()
            XCTAssertTrue(undo.waitForNonExistence(timeout: 10), "Undo left its own words up")
        }

        openHistory(app)
        let choose = app.descendants(matching: .any)["history.settings"].firstMatch
        bringIntoReach(choose, app)
        choose.tap()
        XCTAssertTrue(app.descendants(matching: .any)["history.keep"].firstMatch.waitForExistence(timeout: 5),
                      "Choose what’s kept led nowhere")
        capture(app, "syncHistorySettings")
    }

    /// The player's two ways into it: the clock beside the moon, and, the
    /// morning after, the way back to where the sleep timer was set.
    func testPlayerSyncHistory() throws {
        let app = launch(["-issa.library.mode", "all", "-IssaUITestFixtureHistory"])
        guard let (reference, _) = try openReader(app) else { return }
        let opener = app.buttons["Open player"].firstMatch
        if !opener.waitForExistence(timeout: 3) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(opener.waitForExistence(timeout: 10), "no way to the player")
        opener.tap()

        let offer = app.buttons["player.backToTimer"].firstMatch
        let clock = app.buttons["player.history"].firstMatch
        guard offer.waitForExistence(timeout: 10) else {
            capture(app, "playerTimerOffer")
            return XCTFail("the player does not offer the way back to the timer")
        }
        capture(app, "playerTimerOffer")
        for (name, element) in [("the offer", offer), ("the clock", clock)] {
            XCTAssertTrue(element.isHittable, "\(name) is out of reach")
            XCTAssertGreaterThanOrEqual(element.frame.height, 43.5, "\(name) is \(element.frame.height) points tall")
            XCTAssertGreaterThanOrEqual(element.frame.minX, reference.window.minX - 0.5)
            XCTAssertLessThanOrEqual(element.frame.maxX, reference.window.maxX + 0.5)
        }

        offer.tap()
        let undo = app.buttons["toast.action"].firstMatch
        guard undo.waitForExistence(timeout: 10) else {
            capture(app, "playerReturned")
            return XCTFail("nothing said the book went back to the timer")
        }
        XCTAssertTrue(says(app, "Back at Ch. 11 · 4:12"), "the offer led somewhere other than the timer")
        capture(app, "playerReturned")
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 10), "Undo left its own words up")

        clock.tap()
        XCTAssertTrue(app.descendants(matching: .any)["history.moment"].firstMatch.waitForExistence(timeout: 10),
                      "the player's clock led to no history")
        capture(app, "playerHistory")
    }

    private func openHistory(_ app: XCUIApplication) {
        let more = app.descendants(matching: .any)["reader.more"].firstMatch
        if !more.waitForExistence(timeout: 3) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(more.waitForExistence(timeout: 10), "no ellipsis menu")
        more.tap()
        let row = app.descendants(matching: .any)["Sync history"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the ellipsis menu has no Sync history")
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["history.moment"].firstMatch.waitForExistence(timeout: 10),
                      "the history came up with no places")
    }

    /// Scrolls the history until a row is where a finger can reach it.
    private func bringIntoReach(_ element: XCUIElement, _ app: XCUIApplication) {
        let list = app.scrollViews["history.list"].firstMatch
        for _ in 0 ..< 8 where !element.isHittable { list.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable, "\(element) could not be scrolled into reach")
    }

    // MARK: - Stop Narration

    /// The menu's Stop Narration item. Any element type, not just buttons: at
    /// an accessibility text size the menu's rows stop being buttons to the
    /// accessibility tree, and a `buttons` query could not find it on the
    /// sweep's extra-large phone.
    private func stopNarrationItem(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["Stop Narration"].firstMatch
    }

    /// Opens the ellipsis menu and says whether its Stop Narration item is
    /// enabled, then closes the menu without choosing anything. The item has
    /// to be there either way: a narrated book always lists it.
    private func ellipsisMenuStopIsEnabled(_ app: XCUIApplication, capturing screen: String? = nil) -> Bool {
        let more = app.descendants(matching: .any)["reader.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), "no ellipsis menu")
        more.tap()
        let contents = app.descendants(matching: .any)["Contents"].firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5), "the ellipsis menu did not open")
        let stop = stopNarrationItem(app)
        XCTAssertTrue(stop.exists, "a narrated book's menu has no Stop Narration")
        let enabled = stop.exists && stop.isEnabled
        if let screen { capture(app, screen) }
        closeMenu(app, below: lowestMenuRow(app))
        return enabled
    }

    /// Stop Narration is enabled only once narration has left a sentence lit,
    /// and choosing it takes the highlight away again.
    ///
    /// Narration is started from the footer's own play button, which is how a
    /// reader starts it; the fixture's audio is a placeholder, so nothing is
    /// heard, but the sentence is lit all the same. It has come to rest before
    /// the menu is opened, so the marker is the only thing the item depends on.
    ///
    /// The enabled state is read only at standard text sizes: at an
    /// accessibility size the menu's rows are not buttons to the tree, and
    /// there the test still checks the item is listed and that choosing it
    /// works.
    func testStopNarrationFollowsTheMarker() throws {
        let app = launch(["-issa.library.mode", "all"])
        guard try openReader(app) != nil else { return }
        let readsEnabled = !usesAccessibilityTextSize

        let enabledBefore = ellipsisMenuStopIsEnabled(app)
        if readsEnabled {
            XCTAssertFalse(enabledBefore, "Stop Narration is enabled before narration has lit anything")
        }

        let play = app.buttons["Play narration"].firstMatch
        guard play.waitForExistence(timeout: 10) else {
            return XCTFail("the read-along book has no play button in its footer")
        }
        play.tap()
        // The sweep's book has stub audio a fraction of a second long under
        // clips that claim seconds, so narration can start, run off the end of
        // the book and stop before a poll ever sees "Pause narration". It
        // failed that way on every 375-point phone, from a reader resumed in
        // the last chapter. What it leaves behind is the lit sentence, which
        // is what this test is about, so it is left to come to rest by itself.
        // Tapping the pause when it was seen failed on the 17 Pro Max (22 Dec
        // 2026): the narration ended between the look and the tap.
        _ = app.buttons["Pause narration"].firstMatch.waitForExistence(timeout: 5)
        guard app.buttons["Play narration"].firstMatch.waitForExistence(timeout: 60) else {
            capture(app, "readerStopNotStarted")
            return XCTFail("narration never came to rest, so there is no marker to clear")
        }

        let enabledWhileLit = ellipsisMenuStopIsEnabled(app, capturing: "readerMoreStop")
        if readsEnabled {
            XCTAssertTrue(enabledWhileLit, "Stop Narration is greyed out while a sentence is lit")
        }

        app.descendants(matching: .any)["reader.more"].firstMatch.tap()
        let stop = stopNarrationItem(app)
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.tap()
        let enabledAfter = ellipsisMenuStopIsEnabled(app)
        if readsEnabled {
            XCTAssertFalse(enabledAfter,
                           "choosing Stop Narration left the highlight in place, and the item enabled")
        }
    }

    // MARK: - The highlight colours

    /// Each colour in the Highlight menu is drawn in its own colour.
    ///
    /// A menu paints a template symbol in the app's accent, so the five
    /// swatches were all tangerine and Plum, Rose, Slate and Moss could not be
    /// told apart by looking. Nothing but looking at the pixels shows that:
    /// the accessibility tree is the same whatever the icons are painted.
    ///
    /// The press-and-hold is how a reader selects, so it is how this does. If
    /// the page under it has no text the menu never appears, and that is
    /// reported as the selection having failed, not as a colour being wrong.
    func testHighlightMenuColours() throws {
        let app = launch(["-issa.library.mode", "all"])
        guard let (reference, _) = try openReader(app) else { return }

        // A third of the way down the page, in the text and clear of the tap
        // zones' edges. On iPhone Duo's outer display the book that opens is
        // on a short page, whose text has ended by there, so the press found
        // bare paper and this reported a selection failure on that row alone.
        // Its first line of body text is a sixth of the way down.
        let depth = ProcessInfo.processInfo.environment["ISSA_SWEEP_DEVICE"] == "iphone-duo-outer" ? 0.155 : 0.35
        let spot = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: depth))
        spot.press(forDuration: 0.9)
        let highlight = app.buttons["Highlight"].firstMatch
        guard highlight.waitForExistence(timeout: 10) else {
            capture(app, "readerHighlightMenu")
            return XCTFail("pressing and holding on the page selected nothing, so there is no Highlight menu to look at")
        }
        highlight.tap()
        let items = Dictionary(uniqueKeysWithValues: Self.highlightTints.map { tint in
            (tint.name, app.buttons[tint.name].firstMatch)
        })
        guard items["Plum"]?.waitForExistence(timeout: 10) == true else {
            capture(app, "readerHighlightMenu")
            return XCTFail("the Highlight menu never listed its colours")
        }
        capture(app, "readerHighlightMenu")

        let screenshot = XCUIScreen.main.screenshot().image
        guard let cgImage = screenshot.cgImage else { return XCTFail("no screenshot pixels") }
        // Points to pixels, from the screenshot itself rather than a guessed
        // device scale.
        let scale = CGFloat(cgImage.width) / reference.window.width

        // At an accessibility text size the system draws no icon in a menu
        // row, in any app, so there is no swatch to find: the sweep's
        // extra-large phone showed five bare names, and sampling there found
        // only the label's ink. What a swatch-less menu can still get wrong is
        // painting the accent where a colour should be, so that is all this
        // asks there. The runner is a UIKit app on the same simulator, so its
        // own trait collection carries the device's text size.
        let iconless = usesAccessibilityTextSize
        var dominant: [String: [Int]] = [:]
        for tint in Self.highlightTints {
            guard let item = items[tint.name], item.exists else {
                XCTFail("no \(tint.name) item in the Highlight menu")
                continue
            }
            let frame = item.frame
            // The whole row: the swatch is at one end of it and the label at
            // the other, and which end is the platform's business. The label
            // is dark or white ink, which no tint is within tolerance of.
            let counts = Self.pixelCounts(
                in: cgImage,
                rect: CGRect(x: frame.minX * scale, y: frame.minY * scale,
                             width: frame.width * scale, height: frame.height * scale),
                near: Self.highlightTints.map(\.rgb), tolerance: 14)
            dominant[tint.name] = counts
            if iconless {
                let tangerine = counts[Self.highlightTints.firstIndex { $0.name == "Tangerine" }!]
                XCTAssertLessThan(
                    tangerine, 20, "\(tint.name)'s row is drawn in the accent with no icon to carry it: \(counts)")
                continue
            }
            let own = counts[Self.highlightTints.firstIndex { $0.name == tint.name }!]
            XCTAssertGreaterThan(
                own, 60, "\(tint.name)'s swatch is not drawn in \(tint.name): \(counts) pixels near each tint")
            // And not in the accent instead, which is what a template does.
            if tint.name != "Tangerine" {
                let tangerine = counts[Self.highlightTints.firstIndex { $0.name == "Tangerine" }!]
                XCTAssertLessThan(
                    tangerine, 20, "\(tint.name)'s row is drawn in the accent: \(counts)")
            }
        }
        // Five different swatches: each row's strongest colour is its own.
        guard !iconless else { return }
        let strongest = Self.highlightTints.compactMap { tint -> Int? in
            dominant[tint.name]?.enumerated().max { $0.element < $1.element }?.offset
        }
        XCTAssertEqual(Set(strongest).count, Self.highlightTints.count,
                       "the five swatches are not five different colours: \(strongest)")
    }

    /// The five tints, as `ReaderPalette` states them.
    ///
    /// Copied rather than read from the app, because the app's `ReaderPalette`
    /// is what is under test and this is the independent statement of it: the
    /// hex values in the brief for the highlighter colours.
    private static let highlightTints: [(name: String, rgb: [Int])] = [
        ("Tangerine", [0xE2, 0x85, 0x3A]),
        ("Moss", [0x7C, 0x8A, 0x5A]),
        ("Slate", [0x2F, 0x3A, 0x3F]),
        ("Rose", [0xC4, 0x6A, 0x6A]),
        ("Plum", [0x8A, 0x6A, 0xA8]),
    ]

    /// How many pixels in `rect` lie within `tolerance` of each colour.
    private static func pixelCounts(
        in image: CGImage, rect: CGRect, near colours: [[Int]], tolerance: Int,
    ) -> [Int] {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &data, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return colours.map { _ in 0 } }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var counts = colours.map { _ in 0 }
        let minX = max(0, Int(rect.minX)), maxX = min(width, Int(rect.maxX))
        let minY = max(0, Int(rect.minY)), maxY = min(height, Int(rect.maxY))
        guard minX < maxX, minY < maxY else { return counts }
        for y in minY ..< maxY {
            for x in minX ..< maxX {
                let offset = (y * width + x) * 4
                let r = Int(data[offset]), g = Int(data[offset + 1]), b = Int(data[offset + 2])
                for (index, colour) in colours.enumerated()
                where abs(r - colour[0]) <= tolerance
                    && abs(g - colour[1]) <= tolerance
                    && abs(b - colour[2]) <= tolerance {
                    counts[index] += 1
                }
            }
        }
        return counts
    }

    /// `content:` is accepted and ignored, deliberately — see below.
    private func check(
        _ app: XCUIApplication, screen: String, root identifier: String, content: String?
    ) throws {
        XCTAssertTrue(
            app.descendants(matching: .any)[identifier].waitForExistence(timeout: 30),
            "\(identifier) never appeared")
        let reference = try LayoutReference.read(from: app)
        let root = try app.snapshot()
        recordReference(reference)

        assertHorizontallyContained(root, reference, screen: screen)
        assertContentStartsAtTheMargin(root, reference, screen: screen)
        assertScrollContentFits(root, reference)
        assertRailsReachTheEdge(root, reference)
        // No container-frame check. An accessibility container's frame is the
        // union of its children, not a layout rect — a screen holding a rail,
        // or showing an empty state that fills the window, reports the safe
        // edges rather than its own margin. The mode of leading edges asks the
        // same question without needing the frame to mean something it does
        // not, and it is the form that would have caught all four of the bugs
        // this sweep exists for.
        capture(app, screen)
    }
}
