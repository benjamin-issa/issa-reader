import XCTest

/// The screens Storyteller 3 brought (1.15.0), in the sweep: ratings and
/// reviews, shelves and their rules, the read-along card, and what Advanced
/// says the server can do. Light and then dark, because a shelf's circle and a
/// grade carry colours of their own.
///
/// What a tap on them changes is `PersonalFlowTests`' to say.
extension LayoutSweepTests {
    func testStoryteller3Books() throws { try drawBooks("") }

    func testStoryteller3BooksDark() throws { try inTheDark { try drawBooks("Dark") } }

    func testStoryteller3Shelves() throws { try drawShelves("") }

    func testStoryteller3ShelvesDark() throws { try inTheDark { try drawShelves("Dark") } }

    private func inTheDark(_ draw: () throws -> Void) rethrows {
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = .light }
        try draw()
    }

    private func drawBooks(_ suffix: String) throws {
        let app = launch(["-issa.library.mode", "all", "-IssaUITestFixtureStoryteller3"])
        guard waitForLibrary(app) else { return }
        let reference = try LayoutReference.read(from: app)
        func draw(_ screen: String) throws {
            assertHorizontallyContained(try app.snapshot(), reference, screen: screen)
            capture(app, screen + suffix)
        }

        app.openBookPage("This Is How You Lose the Time War")
        try draw("bookRated")
        app.press("bookDetail.review", thenWaitFor: "screen.review")
        try draw("ratingDetails")
        app.buttons["Done"].firstMatch.tap()
        app.press("bookDetail.editRating", thenWaitFor: "screen.rate")
        try draw("ratingEditor")
        app.buttons["Cancel"].firstMatch.tap()
        app.reveal(app.element("readAlong.Create read-along"))
        try draw("bookReadAlongUnmade")

        app.goBack()
        app.openBookPage("Peter and Wendy")
        app.press("bookDetail.grade", thenWaitFor: "screen.readAlongQuality")
        try draw("readAlongQuality")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.element("bookDetail.grade").waitForExistence(timeout: 10))
        try draw("bookReadAlong")

        app.goBack()
        app.openBookPage("Pride and Prejudice")
        app.reveal(app.element("readAlong.Stop"))
        try draw("bookReadAlongMaking")

        app.goBack()
        selectTab("Settings", in: app)
        let advanced = app.buttons["Advanced"].firstMatch
        app.reveal(advanced)
        advanced.tap()
        app.reveal(app.staticTexts["What you can do on this server"].firstMatch)
        app.swipeUp(velocity: .slow)
        try draw("settingsAdvancedStoryteller3")
    }

    private func drawShelves(_ suffix: String) throws {
        let app = launch(["-issa.library.mode", "browse", "-IssaUITestFixtureStoryteller3"])
        guard waitForLibrary(app) else { return }
        let reference = try LayoutReference.read(from: app)
        func draw(_ screen: String) throws {
            assertHorizontallyContained(try app.snapshot(), reference, screen: screen)
            capture(app, screen + suffix)
        }

        selectTab("Library", in: app)
        app.reveal(app.element("cell.shelf.shelf-favourites"))
        capture(app, "browseShelves" + suffix)
        app.press("cell.shelf.shelf-favourites", thenWaitFor: "content.shelf")
        try check(app, screen: "shelf" + suffix, root: "screen.shelf", content: "content.shelf")

        app.goBack()
        app.scrollRail("rail.shelves", to: "cell.shelf.shelf-gothic")
        app.press("cell.shelf.shelf-gothic", thenWaitFor: "content.shelf")
        try check(app, screen: "shelfSmart" + suffix, root: "screen.shelf", content: "content.shelf")
        app.press("shelf.editRules", thenWaitFor: "screen.shelfRules")
        XCTAssertTrue(app.staticTexts["3 books match"].firstMatch.waitForExistence(timeout: 15), "the rules found no books")
        try draw("shelfRules")
        app.press("rules.row.2", thenWaitFor: "screen.rule")
        try draw("shelfRule")
        app.backInSheet()
        app.press("rules.add", thenWaitFor: "screen.ruleSubjects")
        try draw("shelfRuleAdd")
        app.backInSheet()
        app.buttons["Cancel"].firstMatch.tap()
        app.goBack()

        app.press("See all shelves", thenWaitFor: "screen.shelves")
        try draw("shelves")
        app.buttons["New shelf"].firstMatch.tap()
        XCTAssertTrue(app.element("newShelf.name").waitForExistence(timeout: 10))
        try draw("newShelf")
        app.buttons["Cancel"].firstMatch.tap()
    }

    /// The tick sheet, over the page of a book that is on a shelf of each kind.
    func testStoryteller3ShelfPicker() throws {
        let app = launch(["-issa.library.mode", "all", "-IssaUITestFixtureStoryteller3"])
        guard waitForLibrary(app) else { return }
        let reference = try LayoutReference.read(from: app)
        app.openBookPage("Frankenstein; or, the Modern Prometheus")
        app.press("bookDetail.editShelves", thenWaitFor: "shelves.row.Favourites")
        assertHorizontallyContained(try app.snapshot(), reference, screen: "shelfPicker")
        capture(app, "shelfPicker")
    }
}
