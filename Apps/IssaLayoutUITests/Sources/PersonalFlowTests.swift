import XCTest

/// What a tap on the screens Storyteller 3 brought (1.15.0) reaches, read back
/// from the server's side (`probe.server`, see `ServerChanges`). Each list is
/// pressed on a middle row and on the last, and the test says which book, shelf
/// or rule was changed and that no other was (AGENTS.md, "Tests").
///
/// Android's `PersonalFlowTest` asks the same of the same pretend server.
@MainActor
final class PersonalFlowTests: XCTestCase {
    private let peter = "11111111-1111-4111-8111-111111111111"
    private let timeWar = "33333333-3333-4333-8333-333333333333"
    private let dracula = "44444444-4444-4444-8444-444444444444"
    private let pride = "55555555-5555-4555-8555-555555555555"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch(_ extraArguments: [String] = [], version3: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture"] + (version3 ? ["-IssaUITestFixtureStoryteller3"] : []) + extraArguments
        app.launch()
        XCTAssertTrue(app.element("card.continue").waitForExistence(timeout: 120), "the fixture's catalogue never arrived")
        return app
    }

    private func onBookPage(_ title: String, _ extraArguments: [String] = [], version3: Bool = true) -> XCUIApplication {
        let app = launch(["-issa.library.mode", "all"] + extraArguments, version3: version3)
        app.openBookPage(title)
        return app
    }

    private func onShelf(_ uuid: String) -> XCUIApplication {
        let app = launch(["-issa.library.mode", "browse"])
        let inBar = app.tabBars.buttons["Library"].firstMatch
        (inBar.exists ? inBar : app.buttons["Library"].firstMatch).tap()
        app.scrollRail("rail.shelves", to: "cell.shelf.\(uuid)")
        app.press("cell.shelf.\(uuid)", thenWaitFor: "content.shelf")
        return app
    }

    /// Every change asked of the server whose line has `words` in it. The probe
    /// stands at the window's root, which a sheet covers: read it with none up.
    private func changes(_ app: XCUIApplication, _ words: String, count: Int = 1) -> [String] {
        let probe = app.element("probe.server")
        XCTAssertTrue(probe.waitForExistence(timeout: 15), "the server's probe is covered")
        func found() -> [String] {
            (probe.value as? String ?? "").split(separator: "\n").map(String.init).filter { $0.contains(words) }
        }
        let arrived = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in found().count >= count }, object: nil)
        _ = XCTWaiter.wait(for: [arrived], timeout: 15)
        let all = found()
        XCTAssertEqual(all.count, count, "asked of the server: \(probe.value ?? "nothing")")
        return all
    }

    /// The change's body, which follows its method and path.
    private func body(_ change: String) throws -> [String: Any] {
        let start = try XCTUnwrap(change.firstIndex(of: "{"), change)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(change[start...].utf8)) as? [String: Any])
    }

    private func menuItem(_ app: XCUIApplication, _ title: String) {
        let item = app.buttons[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "the menu has no \(title)")
        item.tap()
    }

    private func replaceText(in field: XCUIElement, with text: String) {
        // At its end, wherever the words are set.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.9)).tap()
        let length = (field.value as? String)?.count ?? 0
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length) + text)
    }

    // MARK: - Shelves

    func testTicksReachTheirOwnShelf() throws {
        let app = onBookPage("Pride and Prejudice")
        app.press("bookDetail.editShelves", thenWaitFor: "shelves.row.Rainy afternoons")
        // The middle one on, and the last one off.
        app.element("shelves.row.Rainy afternoons").tap()
        app.element("shelves.row.Book club").tap()
        let ticked = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == true"), object: app.element("shelves.row.Rainy afternoons"))
        XCTAssertEqual(XCTWaiter.wait(for: [ticked], timeout: 10), .completed, "the tick never showed")
        let cleared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == false"), object: app.element("shelves.row.Book club"))
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 10), .completed, "the tick never went")
        XCTAssertTrue(app.element("shelves.row.Favourites").isSelected, "a shelf that was not touched changed")
        app.buttons["Done"].firstMatch.tap()

        let sent = changes(app, "/shelves/", count: 2)
        let rainy = try XCTUnwrap(sent.first { $0.hasPrefix("PUT /api/v2/shelves/shelf-rainy ") })
        XCTAssertEqual(Set(try body(rainy).keys), ["books"], "only the books are sent")
        XCTAssertTrue(rainy.contains(pride))
        let club = try XCTUnwrap(sent.first { $0.hasPrefix("PUT /api/v2/shelves/shelf-club ") })
        XCTAssertFalse(club.contains(pride))
    }

    func testNewShelfFromABookHoldsIt() throws {
        let app = onBookPage("Dracula")
        app.press("bookDetail.editShelves", thenWaitFor: "shelves.new")
        app.press("shelves.new", thenWaitFor: "newShelf.name")
        let name = app.textFields["newShelf.name"].firstMatch
        name.tap()
        name.typeText("Favourites")
        XCTAssertTrue(app.staticTexts["You already have a shelf called “Favourites”."].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["newShelf.next"].firstMatch.isEnabled, "a name that is taken can be used again")
        replaceText(in: name, with: "Autumn")
        app.buttons["newShelf.next"].firstMatch.tap()
        XCTAssertTrue(app.element("shelves.row.Autumn").waitForExistence(timeout: 15), "the new shelf is not in the list")
        app.buttons["Done"].firstMatch.tap()
        let made = changes(app, "POST /api/v2/shelves ")[0]
        XCTAssertEqual(try body(made)["name"] as? String, "Autumn")
        XCTAssertTrue(made.contains(dracula))
    }

    /// From a shelf's own page, by the hold menu: the middle book, then the last.
    func testBooksComeOffTheShelfTheyWereHeldOn() throws {
        let app = onShelf("shelf-favourites")
        for (at, book) in [peter, pride].enumerated() {
            let cell = app.element("cell.book.\(book)")
            app.reveal(cell)
            cell.press(forDuration: 1.2)
            menuItem(app, "Remove from shelf")
            XCTAssertTrue(cell.waitForNonExistence(timeout: 15), "the book is still on the shelf")
            let sent = changes(app, "PUT /api/v2/shelves/shelf-favourites ", count: at + 1)[at]
            XCTAssertFalse(sent.contains(book))
            XCTAssertTrue(sent.contains(timeWar), "another book went with it")
        }
    }

    func testChosenBooksGoOnTheShelf() throws {
        let app = onShelf("shelf-club")
        app.element("shelf.options").tap()
        menuItem(app, "Choose books…")
        XCTAssertTrue(app.element("screen.chooseBooks").waitForExistence(timeout: 15))
        // One in the middle of "Everything else", and the last.
        for title in ["Peter and Wendy", "This Is How You Lose the Time War"] {
            let row = app.element("chooseBooks.row.\(title)")
            app.reveal(row)
            XCTAssertTrue(row.label.hasPrefix(title), "read out as \(row.label)")
            row.tap()
        }
        app.element("chooseBooks.done").tap()
        let sent = changes(app, "PUT /api/v2/shelves/shelf-club ", count: 2)
        XCTAssertEqual(try body(sent[1])["books"] as? [String], [pride, peter, timeWar])
    }

    func testShelfIsRenamedAndThenDeleted() throws {
        let app = onShelf("shelf-rainy")
        app.element("shelf.options").tap()
        menuItem(app, "Rename…")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        replaceText(in: alert.textFields.firstMatch, with: "Stormy afternoons")
        alert.buttons["Rename"].tap()
        XCTAssertTrue(app.navigationBars["Stormy afternoons"].waitForExistence(timeout: 15))
        XCTAssertEqual(try body(changes(app, "PUT /api/v2/shelves/shelf-rainy ")[0]) as? [String: String],
                       ["name": "Stormy afternoons"], "only the name is sent")

        app.element("shelf.options").tap()
        menuItem(app, "Delete shelf…")
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Delete shelf")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "it was not asked about first")
        confirm.tap()
        XCTAssertTrue(app.element("cell.shelf.shelf-favourites").waitForExistence(timeout: 15), "its page did not close")
        XCTAssertFalse(app.element("cell.shelf.shelf-rainy").exists)
        _ = changes(app, "DELETE /api/v2/shelves/shelf-rainy")
    }

    // MARK: - Rules

    /// A middle rule and then the last, which is a group of two.
    func testRemovedRulesAreTheOnesPressed() throws {
        let app = onShelf("shelf-gothic")
        app.press("shelf.editRules", thenWaitFor: "rules.row.1")
        app.press("rules.row.1", thenWaitFor: "screen.rule")
        app.buttons["Remove rule"].firstMatch.tap()
        XCTAssertTrue(app.element("rules.row.3").waitForNonExistence(timeout: 10))
        app.press("rules.row.2", thenWaitFor: "Remove these rules")
        app.buttons["Remove these rules"].firstMatch.tap()
        XCTAssertTrue(app.element("rules.row.2").waitForNonExistence(timeout: 10))
        app.element("rules.save").tap()
        let filter = try XCTUnwrap(try body(changes(app, "PUT /api/v2/shelves/shelf-gothic ")[0])["filter"] as? [String: Any])
        let left = try XCTUnwrap(filter["children"] as? [[String: Any]])
        XCTAssertEqual(left.map { $0["field"] as? String }, ["series", "pageCount"])
    }

    /// From "See all", with a number typed on a pad that has no return key.
    func testNewSmartShelfSavesTheRuleTyped() throws {
        let app = launch(["-issa.library.mode", "browse"])
        let inBar = app.tabBars.buttons["Library"].firstMatch
        (inBar.exists ? inBar : app.buttons["Library"].firstMatch).tap()
        app.press("See all shelves", thenWaitFor: "screen.shelves")
        app.buttons["New shelf"].firstMatch.tap()
        let name = app.textFields["newShelf.name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Short ones")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fill it with rules")).firstMatch.tap()
        app.buttons["newShelf.next"].firstMatch.tap()
        app.press("rules.add", thenWaitFor: "screen.ruleSubjects")
        let pages = app.buttons.matching(NSPredicate(format: "label == %@", "Pages")).firstMatch
        app.reveal(pages)
        pages.tap()
        let number = app.textFields["rule.number"].firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 10), "a field from the list did not open its rule")
        replaceText(in: number, with: "200")
        app.backInSheet()
        app.element("rules.save").tap()
        XCTAssertTrue(app.element("content.shelf").waitForExistence(timeout: 15), "the reader was not taken to it")
        let made = try body(changes(app, "POST /api/v2/shelves ")[0])
        XCTAssertEqual(made["name"] as? String, "Short ones")
        let rule = try XCTUnwrap(((made["filter"] as? [String: Any])?["children"] as? [[String: Any]])?.first)
        XCTAssertEqual(rule["field"] as? String, "pageCount")
        XCTAssertEqual(rule["value"] as? Double, 200)
    }

    // MARK: - Ratings

    func testScoresReachTheirOwnCategory() throws {
        let app = onBookPage("This Is How You Lose the Time War")
        app.press("bookDetail.editRating", thenWaitFor: "screen.rate")
        for category in ["Prose", "World building"] {
            let star = app.buttons["\(category), 2 stars"].firstMatch
            app.reveal(star)
            star.tap()
        }
        app.buttons["Save"].firstMatch.tap()
        let scores = try XCTUnwrap(try body(changes(app, "/rating ")[0])["dimensions"] as? [String: Double])
        XCTAssertEqual(scores, ["plot": 4, "characters": 5, "prose": 2, "narration": 3.5, "world": 2])
    }

    func testReviewAloneIsSent() throws {
        let app = onBookPage("This Is How You Lose the Time War")
        app.press("bookDetail.editRating", thenWaitFor: "screen.rate")
        let review = app.element("rating.review")
        app.reveal(review)
        review.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        review.typeText("Again: ")
        app.buttons["Save"].firstMatch.tap()
        let sent = try body(changes(app, "/rating ")[0])
        XCTAssertEqual(Set(sent.keys), ["review"], "only what changed is sent")
        XCTAssertTrue((sent["review"] as? String)?.contains("Again: ") == true)
    }

    func testStarTappedTwiceLeavesNoRating() throws {
        let app = onBookPage("Dracula")
        let star = app.buttons["Rate 4 stars"].firstMatch
        app.reveal(star)
        star.tap()
        XCTAssertEqual(try body(changes(app, "\(dracula)/rating ")[0])["rating"] as? Double, 4)
        star.tap()
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Your rating, not rated")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the stars stayed")
        XCTAssertTrue(changes(app, "\(dracula)/rating ", count: 2)[1].hasPrefix("DELETE "), "the server still has them")
    }

    // MARK: - The read-along card

    func testReadAlongIsAskedForAndStopped() {
        let app = onBookPage("This Is How You Lose the Time War")
        app.press("readAlong.Create read-along", thenWaitFor: "readAlong.Stop")
        _ = changes(app, "POST /api/v2/books/\(timeWar)/process")
        app.press("readAlong.Stop", thenWaitFor: "readAlong.Create read-along")
        _ = changes(app, "DELETE /api/v2/books/\(timeWar)/process")
    }

    func testWithoutThePermissionNothingOffersToMakeOne() {
        let app = onBookPage("This Is How You Lose the Time War", ["-IssaUITestFixtureNoProcessing"])
        XCTAssertFalse(app.element("bookDetail.readAlong").exists, "not made, and nothing to do about it")
        app.goBack()
        app.openBookPage("Peter and Wendy")
        app.reveal(app.element("bookDetail.grade"))
        XCTAssertFalse(app.element("Read-along options").exists)
    }

    // MARK: - Statuses of the server's own

    func testServersOwnStatusesAreChosen() {
        let app = onBookPage("Dracula")
        // One in the middle of the list, and the last.
        for (at, status) in ["Did not finish", "Lent out"].enumerated() {
            let pill = app.element("Change reading status")
            XCTAssertTrue(pill.waitForExistence(timeout: 10))
            pill.tap()
            menuItem(app, status)
            let sent = changes(app, "/status ", count: at + 1)[at]
            XCTAssertTrue(sent.contains("status-\(status)"), sent)
            XCTAssertTrue(sent.contains(dracula), sent)
        }
    }

    // MARK: - Storyteller 2

    func testStoryteller2ShowsNoneOfWhatItHasNot() {
        let app = onBookPage("Peter and Wendy", version3: false)
        XCTAssertTrue(app.element("bookDetail.editRating").waitForExistence(timeout: 10), "the stars are there")
        // Another test may have left this phone with what Storyteller 3 had here,
        // and that goes once the server has answered.
        for name in ["bookDetail.editShelves", "bookDetail.grade"] {
            XCTAssertTrue(app.element(name).waitForNonExistence(timeout: 15), name)
        }
        app.terminate()
        let browse = launch(["-issa.library.mode", "browse"], version3: false)
        let inBar = browse.tabBars.buttons["Library"].firstMatch
        (inBar.exists ? inBar : browse.buttons["Library"].firstMatch).tap()
        XCTAssertTrue(browse.element("rail.series").waitForExistence(timeout: 15), "the rails are there to look at")
        XCTAssertFalse(browse.element("rail.shelves").exists)
    }
}
