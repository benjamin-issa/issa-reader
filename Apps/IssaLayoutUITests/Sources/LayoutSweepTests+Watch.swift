import XCTest

/// The Apple Watch's screens on the iPhone, in the sweep.
///
/// Part of `LayoutSweepTests`, so they are photographed at every width the
/// sweep visits, and in a file of their own: no simulator has a paired Watch
/// with the app on it, so none of these screens exists without the fixture's
/// stand-in for one (`-IssaUITestFixtureWatch`, see `WatchFixture`), and every
/// other test here must go on seeing Settings as an iPhone with no Watch
/// does.
extension LayoutSweepTests {
    private var watchSlug: String {
        ProcessInfo.processInfo.environment["ISSA_SWEEP_DEVICE"] ?? "device"
    }

    private func watchCapture(_ app: XCUIApplication, _ screen: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(watchSlug)__\(screen).png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func watchElement(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func watchTab(_ title: String, in app: XCUIApplication) {
        let inBar = app.tabBars.buttons[title].firstMatch
        let target = inBar.exists ? inBar : app.buttons[title].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 30), "no \(title) tab")
        target.tap()
    }

    /// Scrolls the page until an element can be pressed. By the window, not
    /// by a scroll view: Settings is a list, which is a collection view, and
    /// the Watch's own pages are scroll views.
    private func watchReveal(_ element: XCUIElement, in app: XCUIApplication, downwards: Bool = true) {
        for _ in 0..<8 where !(element.exists && element.isHittable) {
            if downwards { app.swipeUp(velocity: .slow) } else { app.swipeDown(velocity: .slow) }
        }
    }

    /// The fixture's ids for the two books the Watch holds that the library
    /// does not list (`WatchFixture`), and for its read-along that is on the
    /// Watch and its read-along that could not get there.
    private var watchTimeMachine: String { "77777777-7777-4777-8777-777777777777" }
    private var watchAlice: String { "88888888-8888-4888-8888-888888888888" }
    private var watchPeter: String { "11111111-1111-4111-8111-111111111111" }
    private var watchPride: String { "55555555-5555-4555-8555-555555555555" }

    /// Settings with the Watch's row, the Watch Settings page top and bottom,
    /// Add books with a book that could not arrive, the Reading tab with the
    /// Watch's card and line, and a book's screen with its switch.
    ///
    /// On the way, the one per-row action these screens have: "Remove" is
    /// pressed on a middle row and on the last, and the command the app sent
    /// is read back to see which book it named. A first-row-only press passes
    /// the bug where every row acts on the first.
    func testWatchScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture", "-IssaUITestFixtureWatch", "-issa.library.mode", "all"]
        app.launch()
        XCTAssertTrue(app.buttons["Reading"].waitForExistence(timeout: 60), "the app never showed its tabs")
        XCTAssertTrue(
            watchElement("card.continue", in: app).waitForExistence(timeout: 120),
            "the fixture's catalogue never arrived")
        // Off until it is switched on in Watch Settings, further down.
        XCTAssertFalse(watchElement("card.continueFromWatch", in: app).exists, "the Watch's card is on by default")

        // Settings, with the row.
        watchTab("Settings", in: app)
        XCTAssertTrue(watchElement("screen.settings", in: app).waitForExistence(timeout: 15))
        let row = watchElement("settings.watch", in: app)
        // An iPad pairs with no Watch, and the stand-in does not pretend one
        // for it: none of this is ever shown there.
        guard !watchSlug.hasPrefix("ipad") else {
            let foot = app.buttons["Sign out"].firstMatch
            for _ in 0..<6 where !(foot.exists && foot.isHittable) {
                XCTAssertFalse(row.exists, "Watch Settings is offered on an iPad")
                app.swipeUp(velocity: .slow)
            }
            XCTAssertFalse(row.exists, "Watch Settings is offered on an iPad")
            return
        }
        // Below the fold on the shortest phones, where a list has not made it yet.
        watchReveal(row, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 15), "no Watch Settings row with a Watch found")
        XCTAssertTrue(row.label.contains("Watch Settings"), "the row says \(row.label)")
        XCTAssertTrue(row.label.contains("Signed in"), "the row does not say the Watch is signed in: \(row.label)")
        let reference = try LayoutReference.read(from: app)
        assertHorizontallyContained(try app.snapshot(), reference, screen: "watchSettingsRow")
        watchCapture(app, "watchSettingsRow")
        row.tap()

        // The page, from the top.
        XCTAssertTrue(watchElement("screen.watchSettings", in: app).waitForExistence(timeout: 15),
                      "the row did not open Watch Settings")
        let header = watchElement("watch.header", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertTrue(header.label.contains("Issa Reader is on it · Signed in"), "the header says \(header.label)")
        let storage = watchElement("watch.storage", in: app)
        XCTAssertTrue(storage.label.contains("1.5 GB of books"), "the storage line says \(storage.label)")
        // The Watch's free space is not the iPhone's to show.
        XCTAssertFalse(storage.label.lowercased().contains("free"), "the storage line names free space")
        let top = try app.snapshot()
        assertHorizontallyContained(top, reference, screen: "watchSettings")
        assertScrollContentFits(top, reference)
        watchCapture(app, "watchSettings")

        // Remove, on a middle row and on the last, by identity.
        let probe = watchElement("probe.watch", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "no command probe on the page")
        XCTAssertEqual(probe.value as? String, "none")
        for id in [watchPeter, watchTimeMachine, watchPride, watchAlice] {
            XCTAssertTrue(watchElement("watch.book.\(id)", in: app).exists, "no row for \(id)")
        }
        let middle = watchElement("watch.remove.\(watchTimeMachine)", in: app)
        watchReveal(middle, in: app)
        middle.tap()
        XCTAssertTrue(waitForWatchProbe(probe, "1:remove:\(watchTimeMachine)"),
                      "Remove on the second row sent \(probe.value as? String ?? "nothing")")
        XCTAssertFalse(watchElement("watch.book.\(watchTimeMachine)", in: app).exists, "the removed row is still listed")
        XCTAssertTrue(watchElement("watch.book.\(watchPeter)", in: app).exists, "Remove took the first row with it")
        let last = watchElement("watch.remove.\(watchAlice)", in: app)
        watchReveal(last, in: app)
        last.tap()
        XCTAssertTrue(waitForWatchProbe(probe, "2:remove:\(watchAlice)"),
                      "Remove on the last row sent \(probe.value as? String ?? "nothing")")
        XCTAssertFalse(watchElement("watch.book.\(watchAlice)", in: app).exists, "the removed row is still listed")
        XCTAssertTrue(watchElement("watch.book.\(watchPride)", in: app).exists, "Remove took another row with it")

        // The rest of the page.
        let signOut = watchElement("watch.signOut", in: app)
        watchReveal(signOut, in: app)
        XCTAssertTrue(signOut.exists, "no Sign out of Watch")
        let lower = try app.snapshot()
        assertHorizontallyContained(lower, reference, screen: "watchSettingsLower")
        assertScrollContentFits(lower, reference)
        watchCapture(app, "watchSettingsLower")

        // "Offer to continue on iPhone", off as the design has it, and on.
        // Found by its name alone: the page draws its own switch, and what
        // kind of element the system calls it is not this test's business.
        let offer = watchElement("watch.offerContinue", in: app)
        watchReveal(offer, in: app, downwards: false)
        XCTAssertTrue(offer.exists, "no Offer to continue on iPhone switch")
        XCTAssertEqual(offer.value as? String, "0", "the offer is on by default")
        // At its trailing end, where the switch is drawn. A row with nothing
        // else in it to announce reports the whole row as the switch, as the
        // system's own does, and the middle of the row is not the switch. By
        // points from that end, since the row is wider on a wider phone and
        // the switch is not: 16 of padding and half of its 51.
        let frame = offer.frame
        offer.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.width - 41.5, dy: frame.height / 2))
            .tap()
        XCTAssertTrue(waitForWatchValue(offer, "1"), "the switch did not turn on")
        watchCapture(app, "watchSettingsOffer")

        // Add books.
        let addBooks = watchElement("watch.addBooks", in: app)
        watchReveal(addBooks, in: app, downwards: false)
        XCTAssertTrue(addBooks.exists, "no Add books row")
        addBooks.tap()
        XCTAssertTrue(watchElement("screen.watchAddBooks", in: app).waitForExistence(timeout: 15),
                      "the row did not open Add books")
        let onWatch = watchElement("watch.keep.\(watchPeter)", in: app)
        XCTAssertTrue(onWatch.waitForExistence(timeout: 10), "no switch for the book on the Watch")
        XCTAssertEqual(onWatch.value as? String, "1")
        // The book the Watch could not fetch: still wanted, and saying why.
        let wanted = watchElement("watch.keep.\(watchPride)", in: app)
        XCTAssertEqual(wanted.value as? String, "1", "a book that needs attention lost its switch")
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(NSPredicate(
                    format: "label CONTAINS %@", "Couldn't download. Open Issa Reader on your Watch to see why."))
                .firstMatch.exists,
            "the book that could not arrive does not say so")
        let books = try app.snapshot()
        assertHorizontallyContained(books, reference, screen: "watchAddBooks")
        assertScrollContentFits(books, reference)
        watchCapture(app, "watchAddBooks")
        app.goBack()
        XCTAssertTrue(watchElement("screen.watchSettings", in: app).waitForExistence(timeout: 15),
                      "Back did not return to Watch Settings")

        // The Reading tab: the Watch's card, now it is switched on.
        watchTab("Reading", in: app)
        let card = watchElement("card.continueFromWatch", in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 15), "no card offering to continue from the Watch")
        for words in ["Continue Peter and Wendy", "From your Apple Watch · 5h 02m"] {
            XCTAssertTrue(
                app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.exists,
                "the card does not say \(words)")
        }
        XCTAssertTrue(watchElement("card.continueFromWatch.button", in: app).exists, "the card has no Continue button")
        let reading = try app.snapshot()
        assertHorizontallyContained(reading, reference, screen: "watchReading")
        watchCapture(app, "watchReading")

        // The book's own screen: the line under its progress, and its switch.
        watchTab("Library", in: app)
        let search = app.textFields["Title, author, narrator, series, tag"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), "no library search field")
        search.tap()
        search.typeText("Peter\n")
        let cell = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "cell.book.", "Peter and Wendy"))
            .firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 15), "the read-along book is not on the shelf")
        cell.tap()
        XCTAssertTrue(watchElement("screen.bookDetail", in: app).waitForExistence(timeout: 15))
        let line = watchElement("book.listenedOnWatch", in: app)
        XCTAssertTrue(line.waitForExistence(timeout: 10), "the book does not say it was listened to on the Watch")
        XCTAssertEqual(line.label, "Listened on Apple Watch · 12 min ago")
        let manage = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label ==[c] %@", "Manage downloads")).firstMatch
        watchReveal(manage, in: app)
        XCTAssertTrue(manage.exists, "no Manage downloads on the book's screen")
        manage.tap()
        let keep = app.switches["bookDetail.keepOnWatch"].firstMatch
        watchReveal(keep, in: app)
        XCTAssertTrue(keep.waitForExistence(timeout: 10), "no Keep on Apple Watch switch on the book's screen")
        XCTAssertEqual(keep.value as? String, "1", "a book on the Watch has its switch off")
        let detail = try app.snapshot()
        assertHorizontallyContained(detail, reference, screen: "watchBookDetail")
        watchCapture(app, "watchBookDetail")
    }

    /// Without the stand-in, an iPhone with no Watch: no row, and no switch
    /// on a book that has a read-along.
    func testNoWatchNoRow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture"]
        app.launch()
        XCTAssertTrue(app.buttons["Reading"].waitForExistence(timeout: 60), "the app never showed its tabs")
        XCTAssertTrue(
            watchElement("card.continue", in: app).waitForExistence(timeout: 120),
            "the fixture's catalogue never arrived")
        XCTAssertFalse(watchElement("card.continueFromWatch", in: app).exists)
        watchTab("Settings", in: app)
        XCTAssertTrue(watchElement("screen.settings", in: app).waitForExistence(timeout: 15))
        // All the way down: a list makes its rows as they come into view, so
        // a row that is not there yet proves nothing at the top.
        let row = watchElement("settings.watch", in: app)
        let foot = app.buttons["Sign out"].firstMatch
        XCTAssertFalse(row.exists, "Watch Settings is offered with no Watch")
        for _ in 0..<6 where !(foot.exists && foot.isHittable) {
            app.swipeUp(velocity: .slow)
            XCTAssertFalse(row.exists, "Watch Settings is offered with no Watch")
        }
        XCTAssertTrue(foot.exists, "the foot of Settings was never reached")
    }

    private func waitForWatchProbe(_ probe: XCUIElement, _ value: String) -> Bool {
        waitForWatchValue(probe, value)
    }

    private func waitForWatchValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 5) -> Bool {
        let reads = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: reads, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
