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
    /// The library's read-alongs beside the stand-in alone: on their way,
    /// waiting for Wi-Fi, asked for and not yet heard of, and not asked for;
    /// and two on the Watch, in the middle of All books and at its end.
    private var watchEmma: String { "99999999-9999-4999-8999-999999999999" }
    private var watchTreasureIsland: String { "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa" }
    private var watchWindInTheWillows: String { "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb" }
    private var watchLittleWomen: String { "cccccccc-cccc-4ccc-8ccc-cccccccccccc" }
    private var watchMiddlemarch: String { "dddddddd-dddd-4ddd-8ddd-dddddddddddd" }
    private var watchWutheringHeights: String { "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee" }

    /// Settings with the Watch's row, the Watch Settings page top and bottom,
    /// Add books with a row in each state its button is drawn in, the
    /// Reading tab with the Watch's card and line, and a book's screen with
    /// its button.
    ///
    /// On the way, the per-row actions these screens have: "Remove" on the
    /// Watch Settings page, and Add, the ring's stop, the swipe, the menu
    /// and the tick's Remove on Add books, each pressed on a middle row or on
    /// the last, and the command the app sent, or the row's own button, read
    /// back to see which book it reached. A first-row-only press passes the
    /// bug where every row acts on the first.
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
        XCTAssertTrue(storage.label.contains("1.9 GB of books"), "the storage line says \(storage.label)")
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
        // The books being read first, under their own title, then the rest.
        for title in ["Currently reading", "All books"] {
            XCTAssertTrue(
                app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", title)).firstMatch
                    .waitForExistence(timeout: 10),
                "no \(title) list")
        }
        let peterRow = watchElement("watch.addBook.\(watchPeter)", in: app)
        let prideRow = watchElement("watch.addBook.\(watchPride)", in: app)
        let emmaRow = watchElement("watch.addBook.\(watchEmma)", in: app)
        XCTAssertTrue(peterRow.waitForExistence(timeout: 10), "no row for the book on the Watch")
        XCTAssertLessThan(peterRow.frame.minY, prideRow.frame.minY, "the books being read are out of order")
        XCTAssertLessThan(prideRow.frame.minY, emmaRow.frame.minY, "a book not being read is above one that is")
        // Each row's button, in the state it is drawn in.
        let onWatch = watchElement("watch.control.\(watchPeter)", in: app)
        XCTAssertTrue(onWatch.label.hasPrefix("On your Watch"), "the book on the Watch has \(onWatch.label)")
        let fetching = watchElement("watch.control.\(watchEmma)", in: app)
        XCTAssertEqual(fetching.label, "Remove from Apple Watch, Emma")
        XCTAssertEqual(fetching.value as? String, "Downloading · 68%")
        let notAsked = watchElement("watch.control.\(watchLittleWomen)", in: app)
        watchReveal(notAsked, in: app)
        XCTAssertEqual(notAsked.label, "Add to Apple Watch, Little Women")
        // Each revealed before it is read: a list makes its rows as they come
        // into view, and at the largest text sizes these are below the fold.
        let waiting = watchElement("watch.control.\(watchWindInTheWillows)", in: app)
        watchReveal(waiting, in: app)
        XCTAssertEqual(waiting.label, "Waiting for your Watch")
        // The book the Watch could not fetch: still wanted, and saying why.
        let couldNot = app.descendants(matching: .any)
            .matching(NSPredicate(
                format: "label CONTAINS %@", "Couldn't download. Open Issa Reader on your Watch to see why."))
            .firstMatch
        // At the top of the list, where build 80 moved the books that need
        // the wearer: above the rows just revealed.
        watchReveal(couldNot, in: app, downwards: false)
        XCTAssertTrue(couldNot.exists, "the book that could not arrive does not say so")
        watchReveal(peterRow, in: app, downwards: false)
        let books = try app.snapshot()
        assertHorizontallyContained(books, reference, screen: "watchAddBooks")
        assertScrollContentFits(books, reference)
        watchCapture(app, "watchAddBooks")

        // The tick's menu: headed by the book, so it is never one bare row
        // (a one-row menu opens as a pill), with Remove in it. Read by eye.
        onWatch.tap()
        let tickRemove = app.buttons["Remove from Apple Watch"].firstMatch
        XCTAssertTrue(tickRemove.waitForExistence(timeout: 5), "the tick's menu does not offer Remove")
        watchCapture(app, "watchAddBooksTickMenu")
        // Closed by a tap on the page's title, which does nothing else.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(
            XCTWaiter().wait(
                for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: tickRemove)],
                timeout: 5) == .completed,
            "the tick's menu did not close")
        XCTAssertEqual(probe.value as? String, "2:remove:\(watchAlice)", "closing the menu removed a book")

        // Add, on a middle row: that book, and no other, is asked for.
        watchReveal(notAsked, in: app)
        notAsked.tap()
        XCTAssertTrue(waitForWatchLabel(notAsked, "Waiting for your Watch"), "Add did not reach Little Women")
        XCTAssertEqual(fetching.label, "Remove from Apple Watch, Emma", "Add moved another row")
        // The ring's stop, on a middle row.
        watchReveal(fetching, in: app, downwards: false)
        fetching.tap()
        XCTAssertTrue(waitForWatchProbe(probe, "3:remove:\(watchEmma)"),
                      "the ring's stop sent \(probe.value as? String ?? "nothing")")
        XCTAssertTrue(waitForWatchLabel(fetching, "Add to Apple Watch, Emma"), "Emma is still on its way")
        // The swipe, on a middle row.
        let treasureRow = watchElement("watch.addBook.\(watchTreasureIsland)", in: app)
        watchReveal(treasureRow, in: app)
        watchSwipeRemove(treasureRow, in: app)
        XCTAssertTrue(waitForWatchProbe(probe, "4:remove:\(watchTreasureIsland)"),
                      "the swipe on a middle row sent \(probe.value as? String ?? "nothing")")
        XCTAssertTrue(
            waitForWatchLabel(watchElement("watch.control.\(watchTreasureIsland)", in: app),
                              "Add to Apple Watch, Treasure Island"),
            "Treasure Island is still wanted")
        // The menu, on a middle row: headed by the book, so it is never one
        // bare row (a one-row menu opens as a pill). Read by eye.
        let windRow = watchElement("watch.addBook.\(watchWindInTheWillows)", in: app)
        watchReveal(windRow, in: app)
        windRow.press(forDuration: 1.2)
        let menuRemove = app.buttons["Remove from Apple Watch"].firstMatch
        XCTAssertTrue(menuRemove.waitForExistence(timeout: 5), "the row's menu does not offer Remove")
        watchCapture(app, "watchAddBooksRowMenu")
        menuRemove.tap()
        XCTAssertTrue(waitForWatchProbe(probe, "5:remove:\(watchWindInTheWillows)"),
                      "the menu on a middle row sent \(probe.value as? String ?? "nothing")")
        XCTAssertEqual(notAsked.label, "Waiting for your Watch", "Remove reached Little Women too")

        // The tick's Remove, on a middle row and on the last, by the command
        // it sent.
        let ticks = [(6, watchMiddlemarch, "Middlemarch"), (7, watchWutheringHeights, "Wuthering Heights")]
        for (count, id, title) in ticks {
            let tick = watchElement("watch.control.\(id)", in: app)
            watchReveal(tick, in: app)
            watchReveal(tick, in: app, downwards: false)
            XCTAssertEqual(tick.label, "On your Watch, \(title)", "\(title) is not on the Watch")
            tick.tap()
            let remove = app.buttons["Remove from Apple Watch"].firstMatch
            XCTAssertTrue(remove.waitForExistence(timeout: 5), "the tick's menu on \(title) does not offer Remove")
            remove.tap()
            XCTAssertTrue(waitForWatchProbe(probe, "\(count):remove:\(id)"),
                          "the tick's Remove on \(title) sent \(probe.value as? String ?? "nothing")")
            XCTAssertTrue(waitForWatchLabel(tick, "Add to Apple Watch, \(title)"), "\(title) is still wanted")
        }

        // Add, then the swipe, on the last row: wanted again, and the Watch
        // still has it, so the tick is back; then swiped off.
        let lastControl = watchElement("watch.control.\(watchWutheringHeights)", in: app)
        lastControl.tap()
        XCTAssertTrue(waitForWatchLabel(lastControl, "On your Watch, Wuthering Heights"),
                      "Add did not reach Wuthering Heights")
        watchSwipeRemove(watchElement("watch.addBook.\(watchWutheringHeights)", in: app), in: app)
        XCTAssertTrue(waitForWatchProbe(probe, "8:remove:\(watchWutheringHeights)"),
                      "the swipe on the last row sent \(probe.value as? String ?? "nothing")")
        XCTAssertTrue(waitForWatchLabel(lastControl, "Add to Apple Watch, Wuthering Heights"),
                      "Wuthering Heights is still wanted")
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
        let keep = watchElement("bookDetail.keepOnWatch", in: app)
        watchReveal(keep, in: app)
        XCTAssertTrue(keep.waitForExistence(timeout: 10), "no Watch button on the book's screen")
        // On the Watch: the tick, "On Apple Watch", and Remove.
        XCTAssertEqual(keep.label, "Remove from Apple Watch", "a book on the Watch offers \(keep.label)")
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "On Apple Watch"))
                .firstMatch.exists,
            "the book's screen does not say the book is on the Watch")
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

    /// Swipes a row to its trailing action and presses "Remove", where the
    /// swipe left it showing rather than carried it out.
    ///
    /// The tab bar floats over the end of a list, and XCTest calls a row behind
    /// it hittable: on the 17 Pro the last row's swipe went to the bar and
    /// changed the tab. So the list is scrolled first, as a reader would, until
    /// the row is clear of the bar. On an iPad the bar is at the top.
    private func watchSwipeRemove(_ row: XCUIElement, in app: XCUIApplication) {
        let bar = app.tabBars.firstMatch
        for _ in 0..<4 where bar.exists && bar.frame.minY > app.frame.midY && row.frame.maxY > bar.frame.minY {
            app.swipeUp(velocity: .slow)
        }
        row.swipeLeft(velocity: .slow)
        let remove = app.buttons["Remove"].firstMatch
        if remove.waitForExistence(timeout: 3) { remove.tap() }
    }

    private func waitForWatchProbe(_ probe: XCUIElement, _ value: String) -> Bool {
        waitForWatchValue(probe, value)
    }

    /// 15 seconds, not 5: on a loaded machine the Duo's simulator took more
    /// than 5 for the probe to show a command that had been sent correctly
    /// (1.11.0 (80)'s full sweep), and the failure then printed the right one.
    private func waitForWatchLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 15) -> Bool {
        let reads = NSPredicate(format: "label == %@", label)
        let expectation = XCTNSPredicateExpectation(predicate: reads, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitForWatchValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 15) -> Bool {
        let reads = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: reads, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
