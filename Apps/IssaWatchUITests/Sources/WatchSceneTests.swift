import XCTest

/// Every screen of the Watch app, opened from a fixture scene on a Watch
/// simulator, checked for what it says and photographed.
///
/// The decisions behind these screens are unit tested in IssaWatchCoreTests,
/// on a Mac. What only a screen shows is here: that each scene opens on the
/// screen it names, with the design's words on it, and that nothing a wearer
/// reads or presses runs off the edge of the smallest Watch. The screenshots
/// are attached to the result, to be looked at against the design at each
/// size: a word cut short, or a cover that did not give way, shows in a
/// picture and in nothing an accessibility query returns.
///
/// `@MainActor` for the reason `WatchEmptyStateTests` gives.
@MainActor
class WatchSceneTestCase: XCTestCase {
    override func setUp() {
        super.setUp()
        // One launch, every check recorded, and the screenshot attached
        // whatever failed.
        continueAfterFailure = true
    }

    /// Fixture book identifiers, as `WatchUITestFixture` names them.
    enum Book {
        static let timeMachine = "3fd4494b-0000-4000-8000-000000000001"
        static let dracula = "96bc0e87-0000-4000-8000-000000000002"
        static let alice = "35f8896e-0000-4000-8000-000000000003"
        static let peterAndWendy = "2f65a98c-0000-4000-8000-000000000004"
        static let emma = "893377f2-0000-4000-8000-000000000005"
        static let littleWomen = "020cd17b-0000-4000-8000-000000000006"
    }

    func launch(_ scene: String, _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture", "-IssaUITestScene", scene] + extra
        app.launch()
        return app
    }

    /// The link a complication or the Smart Stack card opens the app with,
    /// handed to it the way a tap on one is.
    func launch(_ scene: String, opening link: String) -> XCUIApplication {
        launch(scene, ["-IssaUITestOpenURL", link])
    }

    /// The fixture's books are all one read-along, under a second long, so a
    /// book that is started has ended before a test can look: what shows
    /// that it played is the Finished screen, which names it. Waits for
    /// that, for this book and no other, and presses OK.
    func expectPlayedThrough(
        _ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line,
    ) {
        expectText("You finished \(title)", in: app, timeout: 60, file: file, line: line)
        require("watch.finished.ok", in: app, "OK", file: file, line: line).tap()
    }

    /// The player is on show, inside the app's own navigation, on this book.
    ///
    /// The book's title is the first thing the page gives up for room, on
    /// the smallest Watch, so it is checked where it is drawn and not
    /// required: which book played is proved by the Finished screen, which
    /// names it at every size.
    func expectPlayer(
        on title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line,
    ) {
        let play = element("player.playPause", in: app)
        let first = element("player.playFirst", in: app)
        let deadline = Date().addingTimeInterval(30)
        while !play.exists, !first.exists, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertTrue(play.exists || first.exists, "the player is not on show", file: file, line: line)
        let titled = app.staticTexts["Now Playing"].exists || app.navigationBars["Now Playing"].exists
        XCTAssertTrue(titled, "the title bar does not say Now Playing", file: file, line: line)
        let book = element("player.bookTitle", in: app)
        if book.exists {
            XCTAssertEqual(book.label, title, "the player is on another book", file: file, line: line)
        }
    }

    /// Whether any book has been said to have finished.
    func hasFinishedABook(_ app: XCUIApplication) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "You finished"))
            .firstMatch.exists
    }

    /// Any element with this identifier, whatever kind the system made it.
    func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Waits for an element and returns it, recording a failure if it never
    /// comes.
    @discardableResult
    func require(
        _ identifier: String, in app: XCUIApplication, _ what: String, timeout: TimeInterval = 30,
        file: StaticString = #filePath, line: UInt = #line,
    ) -> XCUIElement {
        let found = element(identifier, in: app)
        XCTAssertTrue(found.waitForExistence(timeout: timeout), "\(what) never appeared", file: file, line: line)
        return found
    }

    /// Asserts that a piece of the design's copy is on screen, word for word.
    ///
    /// Contained, not equal: a row is one element to the system, and reads
    /// as its title and its line together.
    func expectText(
        _ text: String, in app: XCUIApplication, timeout: TimeInterval = 30,
        file: StaticString = #filePath, line: UInt = #line,
    ) {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let found = app.descendants(matching: .any).matching(predicate).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: timeout), "\"\(text)\" is not on screen", file: file, line: line)
    }

    /// Attaches the screen as it is now, named for the scene.
    func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "watch__\(name)"
        // Kept for a passing test too: the pictures are the point.
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Nothing a wearer reads or presses crosses the sides of the screen.
    func expectNothingClipped(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line,
    ) {
        let window = app.windows.element(boundBy: 0).frame
        for query in [app.staticTexts, app.buttons] {
            for index in 0 ..< query.count {
                let item = query.element(boundBy: index)
                guard item.exists, !item.frame.isEmpty else { continue }
                let frame = item.frame
                XCTAssertGreaterThanOrEqual(
                    frame.minX, window.minX - 0.5, "\"\(item.label)\" crosses the leading edge", file: file, line: line)
                XCTAssertLessThanOrEqual(
                    frame.maxX, window.maxX + 0.5, "\"\(item.label)\" crosses the trailing edge", file: file, line: line)
            }
        }
    }

    // MARK: - Colour

    // Nothing in the accessibility tree says what colour a thing is drawn
    // in, so these look at the pixels. The colours are the design's, stated
    // here on their own account: the app's copy of them is what is checked.
    enum Design {
        static let accent = [0xE2, 0x85, 0x3A]
        static let greyButton = [0x2B, 0x28, 0x24]
        static let destructiveFill = [0x3A, 0x1A, 0x17]
        static let destructiveText = [0xFF, 0x7A, 0x6E]
        static let swipeRed = [0xD9, 0x45, 0x3B]
        static let selectedFill = [0x24, 0x1A, 0x10]
    }

    /// The share of an element's pixels, 0 to 1, that lie near a colour.
    func share(of colour: [Int], in element: XCUIElement, app: XCUIApplication, tolerance: Int = 16) -> Double {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        let window = app.windows.element(boundBy: 0).frame
        let scale = CGFloat(image.width) / window.width
        let frame = element.frame
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let minX = max(0, Int(frame.minX * scale)), maxX = min(width, Int(frame.maxX * scale))
        let minY = max(0, Int(frame.minY * scale)), maxY = min(height, Int(frame.maxY * scale))
        guard minX < maxX, minY < maxY else { return 0 }
        var near = 0
        for y in minY ..< maxY {
            for x in minX ..< maxX {
                let offset = (y * width + x) * 4
                if abs(Int(data[offset]) - colour[0]) <= tolerance, abs(Int(data[offset + 1]) - colour[1]) <= tolerance,
                   abs(Int(data[offset + 2]) - colour[2]) <= tolerance {
                    near += 1
                }
            }
        }
        return Double(near) / Double((maxX - minX) * (maxY - minY))
    }

    /// Now Playing for the iPhone's audio, which a scene whose iPhone is
    /// playing opens on: waited for, and gone back from to the screen under
    /// it.
    func backFromNowPlaying(
        _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line,
    ) {
        let screen = require("watch.phoneNowPlaying", in: app, "Now Playing, which the app opens on", file: file, line: line)
        // The system's screen puts its back button up a moment after it
        // opens, and the swipe that stands in for one does nothing over it.
        let back = app.navigationBars.buttons.element(boundBy: 0)
        let ready = NSPredicate(format: "exists == true AND hittable == true")
        _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: ready, object: back)], timeout: 8)
        let gone = NSPredicate(format: "exists == false")
        for _ in 0 ..< 2 where screen.exists {
            goBack(app)
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: screen)], timeout: 5)
        }
        XCTAssertFalse(screen.exists, "Now Playing is still up", file: file, line: line)
    }

    /// Leaves the app for the watch face and comes back to it, as a wrist
    /// lowered and raised again does: the scene goes from active and back.
    ///
    /// By the Digital Crown, as a wearer would. Where the simulator leaves
    /// the app in front at that, another app is opened in its place.
    ///
    /// - Parameter away: how long to stay away. A short dip is as much a
    ///   return as a long one.
    func leaveAndComeBack(
        _ app: XCUIApplication, away: TimeInterval = 1, file: StaticString = #filePath, line: UInt = #line,
    ) {
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 5), app.state == .runningForeground {
            XCUIApplication(bundleIdentifier: "com.apple.NanoSettings").activate()
            XCTAssertNotEqual(app.state, .runningForeground, "the app never left the front", file: file, line: line)
        }
        Thread.sleep(forTimeInterval: away)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "the app did not come back", file: file, line: line)
    }

    /// Goes back a screen: the title bar's own button, or the swipe that
    /// does the same where the bar has none to find.
    func goBack(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        if button.exists, button.isHittable {
            button.tap()
        } else {
            let window = app.windows.element(boundBy: 0)
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
            let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }

    /// Scrolls until an element is on the screen, whole, and clear of the
    /// title bar. A row a list has not yet drawn reports itself hittable
    /// from wherever it is, so this goes by where its frame is; and it moves
    /// by drags that stop where they are put, since a flick carries a short
    /// list straight past the row that was wanted.
    func bringIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        let window = app.windows.element(boundBy: 0).frame
        // The time and the screen's title, one above the other.
        let top = window.minY + 84
        for _ in 0 ..< 10 {
            guard element.exists, !element.frame.isEmpty else {
                drag(app, from: 0.8, to: 0.5)
                continue
            }
            let frame = element.frame
            if frame.maxY > window.maxY - 4 {
                drag(app, from: 0.8, to: 0.55)
            } else if frame.minY < top {
                drag(app, from: 0.55, to: 0.8)
            } else {
                return
            }
        }
    }

    /// One slow drag up or down the middle of the screen, held at its end so
    /// that nothing coasts.
    func drag(_ app: XCUIApplication, from: CGFloat, to: CGFloat) {
        let window = app.windows.element(boundBy: 0)
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
    }

    /// A book's row in the Library, brought on screen: the books being read
    /// come first, so a row can be below the others, where a lazy list has
    /// not made it yet.
    @discardableResult
    func libraryRow(
        _ bookID: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line,
    ) -> XCUIElement {
        require("watch.library.reading", in: app, "the library", file: file, line: line)
        let row = element("watch.library.book.\(bookID)", in: app)
        bringIntoView(row, in: app)
        XCTAssertTrue(row.exists, "the row for \(bookID) is not in the library", file: file, line: line)
        return row
    }

    /// Scrolls the screen up by about a screenful.
    func scrollDown(_ app: XCUIApplication, by share: CGFloat = 0.6) {
        let window = app.windows.element(boundBy: 0)
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85 - share))
        start.press(forDuration: 0.05, thenDragTo: end)
    }
}

final class WatchSignInSceneTests: WatchSceneTestCase {
    func testSignedInWithNoBooks() {
        let app = launch("empty")
        require("watch.empty.heading", in: app, "the empty state")
        expectText("No books yet", in: app)
        expectText("Add one to listen without your iPhone.", in: app)
        // The label and the name are read as one.
        let account = element("watch.empty.signedIn", in: app)
        XCTAssertTrue(account.exists || app.staticTexts["Signed in"].exists, "no Signed in label")
        XCTAssertEqual(app.buttons["watch.empty.getBooks"].label, "Get books")
        expectNothingClipped(in: app)
        shoot("empty")
    }

    func testSignInOnPhone() {
        let app = launch("signInOnPhone")
        expectText("Sign in on iPhone", in: app)
        expectText("Open Issa Reader on your iPhone and sign in. This Watch will follow.", in: app)
        XCTAssertEqual(require("watch.signIn.tryAgain", in: app, "Try again").label, "Try again")
        scrollDown(app)
        XCTAssertEqual(require("watch.signIn.useCode", in: app, "Use a code").label, "Use a code")
        expectNothingClipped(in: app)
        shoot("signInOnPhone")

        // The grey link leads to the last resort. With no library known,
        // that begins with the one field.
        app.buttons["watch.signIn.useCode"].tap()
        require("watch.code.address", in: app, "the address field")
        XCTAssertEqual(app.secureTextFields.count, 0, "the Watch must never show a password field")
        shoot("address")
    }

    func testCode() {
        let app = launch("code")
        let code = require("watch.code.code", in: app, "the code")
        // The server's own code and lifetime, not the sketch's.
        XCTAssertEqual(code.label, "K 7 F Q 2 9 Q X")
        expectText("On any phone or computer, open your library's sign-in page and enter", in: app)
        expectText("Code lasts 15 minutes", in: app)
        let page = require("watch.code.page", in: app, "the page to open")
        XCTAssertEqual(page.label, "Sign-in page: library.example.com/device")
        XCTAssertEqual(app.secureTextFields.count, 0, "the Watch must never show a password field")
        XCTAssertEqual(app.textFields.count, 0, "nothing is typed when the library is known")
        expectNothingClipped(in: app)
        shoot("code")
        scrollDown(app)
        XCTAssertEqual(require("watch.code.showQR", in: app, "Show QR code").label, "Show QR code")
        shoot("code-scrolled")
    }

    func testQRCode() {
        let app = launch("qr")
        expectText("Scan with your iPhone's camera", in: app)
        let code = require("watch.qr.code", in: app, "the QR code")
        // Square, and most of the screen's width: squares a camera can see.
        let window = app.windows.element(boundBy: 0).frame
        // Whole on the screen, with nothing to scroll: a code that is half
        // off it is a code no camera reads.
        XCTAssertGreaterThanOrEqual(code.frame.minY, window.minY, "the QR code starts off the screen")
        XCTAssertLessThanOrEqual(code.frame.maxY, window.maxY + 0.5, "the QR code runs off the screen")
        XCTAssertGreaterThan(min(code.frame.width, code.frame.height), window.width * 0.55, "the QR code is small")
        expectNothingClipped(in: app)
        shoot("qr")
    }

    func testAddressField() {
        let app = launch("address")
        require("watch.code.address", in: app, "the address field")
        expectText("Enter your library's address.", in: app)
        XCTAssertEqual(app.secureTextFields.count, 0, "the Watch must never show a password field")
        XCTAssertFalse(app.buttons["watch.code.continue"].isEnabled, "Continue is offered with no address")
        expectNothingClipped(in: app)
        shoot("address-empty")
    }

    func testSessionEnded() {
        let app = launch("sessionEnded")
        expectText("Library session ended", in: app)
        expectText("Downloaded books still play. Open Issa Reader on your iPhone to sync again.", in: app)
        expectNothingClipped(in: app)
        shoot("sessionEnded")
        scrollDown(app)
        let ok = require("watch.sessionEnded.ok", in: app, "OK")
        XCTAssertEqual(ok.label, "OK")
        // With no book to go back to, OK leads to the way back in.
        ok.tap()
        expectText("Sign in on iPhone", in: app)
    }

    func testSignedOut() {
        let app = launch("signedOut")
        expectText("Signed out", in: app)
        expectText("Books already on this Watch stay until you remove them.", in: app)
        XCTAssertEqual(require("watch.signedOut.signInAgain", in: app, "Sign in again").label, "Sign in again")
        expectNothingClipped(in: app)
        shoot("signedOut")
    }

    func testSignedOutOverBooks() {
        let app = launch("signedOutWithBooks")
        // The news is laid over the books, which are still there under it.
        expectText("Signed out", in: app)
        shoot("signedOut-over-home")
        require("watch.signedOut.signInAgain", in: app, "Sign in again").tap()
        // No iPhone answers in a fixture: the books are what is left.
        require("watch.home.resume", in: app, "the home screen")
        // Get books, signed out, says how to sign in.
        scrollToBottom(app)
        require("watch.home.getBooks", in: app, "Get books").tap()
        expectText("Sign in on iPhone", in: app)
    }

    private func scrollToBottom(_ app: XCUIApplication) {
        bringIntoView(app.buttons["watch.home.getBooks"], in: app)
    }
}

final class WatchHomeSceneTests: WatchSceneTestCase {
    func testHome() {
        let app = launch("home")
        let resume = require("watch.home.resume", in: app, "Resume")
        XCTAssertEqual(resume.label, "Resume")
        XCTAssertEqual(require("watch.home.hero.book", in: app, "the hero's book").label, "The Time Machine")
        XCTAssertEqual(
            require("watch.home.hero.chapter", in: app, "the hero's chapter").label, "The Palace of Green Porcelain")
        XCTAssertEqual(require("watch.home.hero.detail", in: app, "the hero's line").label, "Ch 12 · 4h 12m left")
        expectNothingClipped(in: app)
        shoot("home")

        // The rest of the Watch, under the hero.
        scrollDown(app)
        expectText("ON THIS WATCH", in: app)
        require("watch.home.book.\(Book.dracula)", in: app, "Dracula's row")
        expectText("9h 05m left", in: app)
        expectNothingClipped(in: app)
        shoot("home-list")
        scrollDown(app)
        scrollDown(app)
        XCTAssertTrue(app.buttons["watch.home.getBooks"].exists, "no Get books row")
        XCTAssertTrue(app.buttons["watch.home.settings"].exists, "no Settings row")
        expectNothingClipped(in: app)
        shoot("home-end")
    }

    /// Resume opens the real player on the hero's book and starts it. The
    /// book plays through the real engine to its end, the shelf is told, and
    /// the Finished screen comes up over the player: the whole way from a
    /// press on the home screen to a finished book, with nothing standing in
    /// but the sound's destination.
    func testResumePlaysTheBookInThePlayer() {
        let app = launch("home")
        require("watch.home.resume", in: app, "Resume").tap()
        expectText("You finished The Time Machine", in: app, timeout: 60)
        expectText("It will be removed tomorrow to free 640 MB.", in: app)
        shoot("player-finished")
        require("watch.finished.ok", in: app, "OK").tap()

        // Under it, the player, in the app's own navigation: its title in
        // the bar, and a way back.
        expectPlayer(on: "The Time Machine", in: app)
        XCTAssertEqual(require("player.playPause", in: app, "Play").label, "Play")
        expectNothingClipped(in: app)
        shoot("player-in-app")
        goBack(app)
        require("watch.home.resume", in: app, "the home screen, back from the player")
        XCTAssertFalse(element("player.bookTitle", in: app).exists, "the player is still up")
    }

    /// By identity, on rows that are not the first: the book opened is the
    /// one tapped. The middle row and the last.
    func testARowOpensItsOwnBook() {
        for (book, title) in [
            (Book.alice, "Alice's Adventures in Wonderland"), (Book.peterAndWendy, "Peter and Wendy"),
        ] {
            let app = launch("home")
            require("watch.home.resume", in: app, "the home screen")
            scrollDown(app)
            let row = require("watch.home.book.\(book)", in: app, "the row for \(title)")
            bringIntoView(row, in: app)
            row.tap()
            expectPlayedThrough(title, in: app)
            expectPlayer(on: title, in: app)
            app.terminate()
        }
    }

    // MARK: - A link from a complication

    /// A tap on a complication or the Smart Stack card opens the player at
    /// the book and does not start it. On a book that is not the first, so
    /// the book it names is the book it opens.
    func testALinkOpensThePlayerPaused() {
        let app = launch("home", opening: "issareader://book/\(Book.dracula)?paused=1")
        let play = require("player.playFirst", in: app, "the one large Play button")
        XCTAssertEqual(play.label, "Play")
        expectPlayer(on: "Dracula", in: app)
        expectNothingClipped(in: app)
        shoot("player-from-link")
        // Left alone, nothing sounds: a book that had started would have
        // ended by now.
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(hasFinishedABook(app), "a link started the book")
        XCTAssertTrue(play.exists, "the Play button went without being pressed")

        // A press on the Watch's own screen is what starts it.
        play.tap()
        expectPlayedThrough("Dracula", in: app)
        expectPlayer(on: "Dracula", in: app)
    }

    /// The iPhone's own book link says nothing about pausing. From outside
    /// the app that still does not start sound.
    func testALinkWithNoWordAboutPausingOpensPausedToo() {
        let app = launch("home", opening: "issareader://book/\(Book.alice)")
        let play = require("player.playFirst", in: app, "the one large Play button")
        expectPlayer(on: "Alice's Adventures in Wonderland", in: app)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(hasFinishedABook(app), "a link started the book")
        // And the book it opened is the one it named.
        play.tap()
        expectPlayedThrough("Alice's Adventures in Wonderland", in: app)
    }

    func testALinkToABookThatIsNotOnTheWatchOpensNothing() {
        let app = launch("home", opening: "issareader://book/\(Book.littleWomen)?paused=1")
        require("watch.home.resume", in: app, "the home screen")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(element("player.playFirst", in: app).exists, "a player opened on a book that is not here")
        XCTAssertFalse(element("player.bookTitle", in: app).exists, "a player opened on a book that is not here")
        XCTAssertTrue(element("watch.home.resume", in: app).exists, "the link left the home screen")
    }

    func testHomeBeforeABookIsStarted() {
        let app = launch("homeNotStarted")
        let listen = require("watch.home.resume", in: app, "Listen")
        XCTAssertEqual(listen.label, "Listen")
        XCTAssertEqual(require("watch.home.hero.detail", in: app, "the hero's line").label, "14h 22m")
        XCTAssertFalse(element("watch.home.onThisWatch", in: app).exists, "a list heading with no list under it")
        shoot("home-not-started")
    }

    func testHomeOffline() {
        let app = launch("homeOffline")
        require("watch.home.offline", in: app, "the Offline card")
        expectText("Offline", in: app)
        expectText("Your listening is saved and will sync later.", in: app)
        expectNothingClipped(in: app)
        shoot("home-offline")
    }

    func testFinished() {
        let app = launch("finished")
        expectText("You finished Dracula", in: app)
        expectText("It will be removed tomorrow to free 410 MB.", in: app)
        expectNothingClipped(in: app)
        shoot("finished")
        scrollDown(app)
        XCTAssertEqual(require("watch.finished.ok", in: app, "OK").label, "OK")
        let keep = require("watch.finished.keep", in: app, "Keep it")
        XCTAssertEqual(keep.label, "Keep it")
        shoot("finished-scrolled")
        keep.tap()
        // Back on the home screen, with the book still there.
        require("watch.home.resume", in: app, "the home screen")
    }

    /// The player inside the app, stopped at the one thing it asks before
    /// sounding from the wrist: its own title in the app's bar, its two
    /// buttons, and the app's way back.
    func testThePlayerAsksAboutTheSpeakerInsideTheApp() {
        let app = launch("player", ["-IssaUITestSound", "speaker"])
        XCTAssertEqual(
            require("sound.heading", in: app, "the speaker question").label, "Play on the Watch speaker?")
        expectNothingClipped(in: app)
        shoot("player-speaker-question")
        // Nothing has sounded, and nothing does while it is unanswered.
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(hasFinishedABook(app), "the book played out loud without an answer")
        // Leaving answers it: no.
        goBack(app)
        require("watch.home.resume", in: app, "the home screen, back from the player")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(hasFinishedABook(app), "the book played after the question was left")
    }
}

final class WatchLibrarySceneTests: WatchSceneTestCase {
    func testLibrary() {
        let app = launch("library")
        require("watch.library.book.\(Book.timeMachine)", in: app, "the library")
        // A book taken off the Watch keeps its place, and says so.
        expectText("Place saved · 4h 12m left", in: app)
        expectNothingClipped(in: app)
        shoot("library")
        scrollDown(app)
        // A book that is wanted and has no room says why on its row.
        expectText("Not enough room", in: app)
        expectNothingClipped(in: app)
        shoot("library-scrolled")
        scrollDown(app)
        shoot("library-end")
    }

    /// The owner's ask: the books being read come first, under their own
    /// caption, the one read last at the top; then the rest, from A.
    func testTheBooksBeingReadComeFirst() {
        let app = launch("library")
        let reading = require("watch.library.reading", in: app, "the Currently reading caption")
        XCTAssertEqual(reading.label, "CURRENTLY READING")
        let timeMachine = require("watch.library.book.\(Book.timeMachine)", in: app, "The Time Machine's row")
        let dracula = require("watch.library.book.\(Book.dracula)", in: app, "Dracula's row")
        XCTAssertLessThan(reading.frame.minY, timeMachine.frame.minY, "the caption is not above the first book")
        XCTAssertLessThan(timeMachine.frame.minY, dracula.frame.minY, "the book read last is not first")

        let alice = element("watch.library.book.\(Book.alice)", in: app)
        bringIntoView(alice, in: app)
        let all = require("watch.library.all", in: app, "the All books caption")
        XCTAssertEqual(all.label, "ALL BOOKS")
        XCTAssertLessThan(all.frame.minY, alice.frame.minY, "the caption is not above the rest")
        expectNothingClipped(in: app)
        shoot("library-all-books")

        // And the rest from A: Emma, the next row down, below Alice.
        let emma = element("watch.library.book.\(Book.emma)", in: app)
        bringIntoView(emma, in: app)
        XCTAssertTrue(emma.exists && !emma.frame.isEmpty, "Emma's row is not in the library")
        XCTAssertTrue(alice.exists && !alice.frame.isEmpty, "Alice's row went from the library")
        XCTAssertLessThan(alice.frame.minY, emma.frame.minY, "All books is not A to Z")
    }

    /// The "Not enough room" row opens the same screen a refused download
    /// shows, and "Not now" leaves a book the iPhone asked for still wanted.
    func testAStoppedRowOpensNotEnoughRoom() {
        let app = launch("library")
        require("watch.library.book.\(Book.alice)", in: app, "the library")
        let row = element("watch.library.book.\(Book.emma)", in: app)
        bringIntoView(row, in: app)
        row.tap()
        expectText("Not enough room", in: app)
        expectText("Emma needs 3.4 GB. 310 MB is free.", in: app)
        shoot("library-stopped-opened")
        scrollDown(app)
        require("watch.download.notNow", in: app, "Not now").tap()
        // Back in the library, and the row still says why.
        require("watch.library.book.\(Book.emma)", in: app, "Emma's row")
        expectText("Not enough room", in: app)
    }

    func testDownloadSheet() {
        let app = launch("downloadSheet")
        // The size is said before the button that spends it.
        let size = require("watch.download.size", in: app, "the size")
        XCTAssertEqual(size.label, "640 MB · uses Wi-Fi")
        XCTAssertEqual(require("watch.download.length", in: app, "the length").label, "Whole book · 11h 40m")
        XCTAssertEqual(require("watch.download.title", in: app, "the title").label, "Little Women")
        let download = require("watch.download.start", in: app, "Download")
        XCTAssertEqual(download.label, "Download")
        XCTAssertLessThan(size.frame.maxY, download.frame.minY + 0.5, "the size is not above the button")
        expectNothingClipped(in: app)
        shoot("download-sheet")

        // Download, Pause, Resume: each leads where its button says.
        download.tap()
        require("watch.download.percent", in: app, "the progress ring")
        scrollDown(app)
        require("watch.download.pause", in: app, "Pause").tap()
        require("watch.download.paused", in: app, "Paused")
        scrollDown(app)
        require("watch.download.resume", in: app, "Resume").tap()
        require("watch.download.pause", in: app, "Pause, again")
    }

    func testDownloading() {
        let app = launch("downloading")
        XCTAssertEqual(require("watch.download.percent", in: app, "the percentage").label, "42%")
        expectText("270 of 640 MB", in: app)
        XCTAssertTrue(
            app.navigationBars["Downloading"].exists || app.staticTexts["Downloading"].exists,
            "the title bar does not say Downloading")
        expectNothingClipped(in: app)
        shoot("downloading")
        scrollDown(app)
        XCTAssertEqual(require("watch.download.pause", in: app, "Pause").label, "Pause")
        shoot("downloading-scrolled")
    }

    /// Nothing arriving for twenty seconds off the charger, which is only
    /// ever seen with the app open: the screen says the book will finish,
    /// and to keep the app open, not to open it. The fixture's Watch is not
    /// charging, its download never moves, and the scene's clock runs fast.
    func testDownloadingSlowly() {
        let app = launch("downloadingSlowly")
        expectText("It will finish on its own. Keep Issa Reader open to hurry it along.", in: app)
        XCTAssertEqual(require("watch.download.percent", in: app, "the percentage").label, "42%")
        XCTAssertFalse(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "faster with")).firstMatch.exists,
            "the slow screen still tells the wearer to open the app they have open")
        expectNothingClipped(in: app)
        shoot("downloading-slowly")
        scrollDown(app)
        XCTAssertEqual(require("watch.download.pause", in: app, "Pause").label, "Pause")
        shoot("downloading-slowly-scrolled")
    }

    func testWaiting() {
        let app = launch("waiting")
        expectText("Waiting for Wi-Fi", in: app)
        expectText("It will finish on its own once the Watch is on Wi\u{2011}Fi.", in: app)
        XCTAssertFalse(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "charg")).firstMatch.exists,
            "the waiting screen still speaks of the charger")
        expectNothingClipped(in: app)
        shoot("waiting")
        scrollDown(app)
        XCTAssertEqual(require("watch.download.pause", in: app, "Pause").label, "Pause")
        shoot("waiting-scrolled")
    }

    func testPaused() {
        let app = launch("paused")
        require("watch.download.paused", in: app, "Paused")
        XCTAssertEqual(require("watch.download.percent", in: app, "the percentage").label, "42%")
        expectNothingClipped(in: app)
        shoot("paused")
        scrollDown(app)
        XCTAssertEqual(require("watch.download.resume", in: app, "Resume").label, "Resume")
        // Cancel lets the download go and returns to the library.
        scrollDown(app)
        require("watch.download.cancel", in: app, "Cancel").tap()
        libraryRow(Book.littleWomen, in: app)
    }

    func testReadyOffline() {
        let app = launch("readyOffline")
        expectText("Ready offline", in: app)
        expectText("It plays without your iPhone.", in: app)
        expectNothingClipped(in: app)
        shoot("ready-offline")
        scrollDown(app)
        let listen = require("watch.download.listen", in: app, "Listen")
        XCTAssertEqual(listen.label, "Listen")
        listen.tap()
        // The book just downloaded, in the real player.
        expectPlayedThrough("Little Women", in: app)
        expectPlayer(on: "Little Women", in: app)
    }

    func testNotEnoughRoom() {
        let app = launch("notEnoughRoom")
        expectText("Not enough room", in: app)
        expectText("Little Women needs 840 MB. 310 MB is free.", in: app)
        expectNothingClipped(in: app)
        shoot("not-enough-room")
        scrollDown(app)
        XCTAssertEqual(require("watch.download.notNow", in: app, "Not now").label, "Not now")
        let manage = require("watch.download.manageStorage", in: app, "Manage storage")
        XCTAssertEqual(manage.label, "Manage storage")
        shoot("not-enough-room-scrolled")
        // Manage storage opens the On Watch list.
        manage.tap()
        require("watch.onWatch.footer", in: app, "the On Watch list")
    }

    /// The owner's rule: a download that runs out of room part-way ends on
    /// the same screen as one refused before it began, and its row says why.
    func testRoomRunningOutPartWayIsNotEnoughRoom() {
        let app = launch("roomRanOut")
        expectText("Not enough room", in: app)
        expectText("Little Women needs 840 MB. 40 MB is free.", in: app)
        XCTAssertFalse(app.staticTexts["Couldn't download"].exists, "a bare failure is shown for want of room")
        shoot("room-ran-out")
        // Left without an answer, the library says why on the book's row.
        goBack(app)
        let row = libraryRow(Book.littleWomen, in: app)
        XCTAssertTrue(row.label.contains("Not enough room"), "the row says \(row.label)")
        shoot("room-ran-out-row")
    }

    func testDownloadFailed() {
        let app = launch("downloadFailed")
        expectText("Couldn't download", in: app)
        expectText("The server returned 500.", in: app)
        expectNothingClipped(in: app)
        shoot("download-failed")
        scrollDown(app)
        XCTAssertEqual(require("watch.download.tryAgain", in: app, "Try again").label, "Try again")
        // Not now gives up a book the wearer asked for: the sheet is back to
        // offering it.
        require("watch.download.notNow", in: app, "Not now").tap()
        libraryRow(Book.littleWomen, in: app).tap()
        require("watch.download.start", in: app, "the download sheet")
    }
}

final class WatchStorageSceneTests: WatchSceneTestCase {
    func testOnWatch() {
        let app = launch("onWatch")
        require("watch.onWatch.book.\(Book.timeMachine)", in: app, "the On Watch list")
        expectText("640 MB", in: app)
        XCTAssertTrue(
            app.navigationBars["On Watch"].exists || app.staticTexts["On Watch"].exists,
            "the title bar does not say On Watch")
        expectNothingClipped(in: app)
        shoot("on-watch")
        scrollDown(app)
        scrollDown(app)
        // The footer: what the books take and what is left, on the Watch only.
        XCTAssertEqual(
            require("watch.onWatch.footer", in: app, "the footer").label, "1.5 GB used · 6.2 GB free")
        expectNothingClipped(in: app)
        shoot("on-watch-footer")
    }

    func testOnWatchWithAStoppedBook() {
        let app = launch("onWatchStopped")
        require("watch.onWatch.book.\(Book.timeMachine)", in: app, "the On Watch list")
        let stopped = element("watch.onWatch.stopped.\(Book.emma)", in: app)
        bringIntoView(stopped, in: app)
        XCTAssertTrue(stopped.exists, "the stopped book is not listed")
        expectText("Not enough room", in: app)
        shoot("on-watch-stopped")
        stopped.tap()
        expectText("Emma needs 3.4 GB. 310 MB is free.", in: app)
    }

    /// A middle row: third of four. The book removed is the one swiped, and
    /// every other is still there.
    func testSwipeToRemoveAMiddleRow() {
        removeBySwiping(Book.alice, title: "Alice's Adventures in Wonderland", shot: "middle")
    }

    /// The last row.
    func testSwipeToRemoveTheLastRow() {
        removeBySwiping(Book.peterAndWendy, title: "Peter and Wendy", shot: "last")
    }

    private func removeBySwiping(_ target: String, title: String, shot: String) {
        let all = [Book.timeMachine, Book.dracula, Book.alice, Book.peterAndWendy]
        let app = launch("onWatch")
        require("watch.onWatch.book.\(Book.timeMachine)", in: app, "the On Watch list")
        // The order the list is in, which is what makes "middle" and "last"
        // mean something.
        let row = element("watch.onWatch.book.\(target)", in: app)
        bringIntoView(row, in: app)
        XCTAssertTrue(row.exists, "the row to remove is not in the list")
        if target == Book.peterAndWendy {
            let before = element("watch.onWatch.book.\(Book.alice)", in: app)
            XCTAssertLessThan(before.frame.minY, row.frame.minY, "Peter and Wendy is not the last row")
        }

        row.swipeLeft()
        let button = require("watch.onWatch.remove.\(target)", in: app, "the red remove button", timeout: 10)
        shoot("swipe-\(shot)")
        XCTAssertGreaterThan(
            share(of: Design.swipeRed, in: button, app: app), 0.3, "the remove button is not the design's red")
        button.tap()

        // The sheet names the book that was swiped, and no other.
        expectText("Remove \(title)?", in: app)
        expectText("Your place is kept. You can download it again.", in: app)
        expectNothingClipped(in: app)
        shoot("remove-sheet-\(shot)")
        scrollDown(app)
        let confirm = require("watch.remove.confirm", in: app, "Remove")
        XCTAssertEqual(confirm.label, "Remove")
        let cancel = require("watch.remove.cancel", in: app, "Cancel")
        XCTAssertEqual(cancel.label, "Cancel")
        // Red-tinted, never the accent: the one button here that destroys.
        XCTAssertGreaterThan(
            share(of: Design.destructiveFill, in: confirm, app: app), 0.5, "Remove is not on the red-tinted fill")
        XCTAssertGreaterThan(
            share(of: Design.destructiveText, in: confirm, app: app), 0.01, "Remove's label is not the design's red")
        XCTAssertLessThan(share(of: Design.accent, in: confirm, app: app), 0.01, "Remove is drawn in the accent")
        XCTAssertGreaterThan(
            share(of: Design.greyButton, in: cancel, app: app, tolerance: 5), 0.5, "Cancel is not the grey button")
        confirm.tap()

        // By identity: that book has gone, and each of the others is there.
        let gone = element("watch.onWatch.book.\(target)", in: app)
        let removed = NSPredicate(format: "exists == false")
        expectation(for: removed, evaluatedWith: gone)
        waitForExpectations(timeout: 15)
        for id in all where id != target {
            let kept = element("watch.onWatch.book.\(id)", in: app)
            for _ in 0 ..< 3 where !kept.exists { scrollDown(app) }
            XCTAssertTrue(kept.exists, "\(id) was removed with it")
        }
        shoot("removed-\(shot)")
    }

    func testCancelKeepsTheBook() {
        let app = launch("onWatch")
        let row = require("watch.onWatch.book.\(Book.dracula)", in: app, "Dracula's row")
        row.swipeLeft()
        require("watch.onWatch.remove.\(Book.dracula)", in: app, "the red remove button", timeout: 10).tap()
        expectText("Remove Dracula?", in: app)
        scrollDown(app)
        require("watch.remove.cancel", in: app, "Cancel").tap()
        require("watch.onWatch.book.\(Book.dracula)", in: app, "Dracula, still on the Watch")
    }
}

final class WatchSettingsSceneTests: WatchSceneTestCase {
    func testSettings() {
        let app = launch("settings")
        // Whose library it is: the name, and the address without its scheme.
        require("watch.settings.Playback speed", in: app, "Settings")
        expectText("ACCOUNT", in: app)
        expectNothingClipped(in: app)
        shoot("settings")
        scrollDown(app)
        expectNothingClipped(in: app)
        shoot("settings-middle")
        scrollDown(app)
        scrollDown(app)
        XCTAssertEqual(
            require("watch.settings.signOut", in: app, "Sign out of this Watch").label, "Sign out of this Watch")
        expectNothingClipped(in: app)
        shoot("settings-end")
    }

    func testAccountLine() {
        let app = launch("settings")
        require("watch.settings.Playback speed", in: app, "Settings")
        let account = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Wendy", "library.example.com")
        XCTAssertTrue(
            app.descendants(matching: .any).matching(account).firstMatch.waitForExistence(timeout: 10),
            "the account's name and library are not shown")
    }

    func testPlaybackSpeed() {
        let app = launch("playbackSpeed")
        require("watch.choice.1.0×", in: app, "the speeds")
        expectNothingClipped(in: app)
        shoot("playback-speed")
        // Choosing one shows on the Settings screen behind.
        let faster = element("watch.choice.1.5×", in: app)
        bringIntoView(faster, in: app)
        faster.tap()
        shoot("playback-speed-chosen")
        goBack(app)
        let row = require("watch.settings.Playback speed", in: app, "the Playback speed row")
        XCTAssertTrue(row.label.contains("1.5×"), "Settings still shows \(row.label)")
    }

    func testSpeaker() {
        let app = launch("speaker")
        let current = require("watch.choice.Ask each session", in: app, "the speaker choices")
        let other = element("watch.choice.Always allow", in: app)
        XCTAssertTrue(other.exists)
        XCTAssertTrue(app.buttons["watch.choice.Never"].exists)
        // The current choice is the selected card: its own fill, and the
        // accent around it. The others are plain cards, which are a few
        // shades off, hence the narrow tolerance.
        XCTAssertGreaterThan(
            share(of: Design.selectedFill, in: current, app: app, tolerance: 3), 0.4,
            "the current choice is not on the selected fill")
        XCTAssertLessThan(
            share(of: Design.selectedFill, in: other, app: app, tolerance: 3), 0.1,
            "a choice that is not current is drawn selected")
        expectNothingClipped(in: app)
        shoot("speaker")
    }

    func testActionButton() {
        let app = launch("actionButton")
        require("watch.choice.Play / pause", in: app, "the Action button's choices")
        XCTAssertTrue(app.buttons["watch.choice.Bookmark"].exists)
        expectText("Assign Issa Reader to the Action button in the Watch's Settings.", in: app)
        expectNothingClipped(in: app)
        shoot("action-button")
    }

    func testCleanup() {
        let app = launch("cleanup")
        let toggle = require("watch.cleanup.clearFinished", in: app, "Clear finished books")
        XCTAssertEqual(toggle.value as? String, "1", "Clear finished books is not on by default")
        XCTAssertGreaterThan(
            share(of: Design.accent, in: toggle, app: app), 0.02, "a switch that is on is not the design's orange")
        expectText("A day after you finish a book, it's removed to free room.", in: app)
        expectNothingClipped(in: app)
        shoot("cleanup")
        scrollDown(app)
        let keep = require("watch.cleanup.keepAtMost", in: app, "Keep at most")
        XCTAssertTrue(keep.label.contains("2 GB"), "Keep at most shows \(keep.label)")
        expectText("When full, the book you've opened least recently goes first.", in: app)
        expectNothingClipped(in: app)
        shoot("cleanup-scrolled")
    }

    func testKeepAtMost() {
        let app = launch("keepAtMost")
        require("watch.choice.2 GB", in: app, "the sizes")
        expectNothingClipped(in: app)
        shoot("keep-at-most")
        element("watch.choice.4 GB", in: app).tap()
        goBack(app)
        let keep = require("watch.cleanup.keepAtMost", in: app, "Keep at most")
        XCTAssertTrue(keep.label.contains("4 GB"), "Cleanup still shows \(keep.label)")
    }

    func testSignOutOfThisWatch() {
        let app = launch("settings")
        require("watch.settings.Playback speed", in: app, "Settings")
        let signOut = element("watch.settings.signOut", in: app)
        bringIntoView(signOut, in: app)
        signOut.tap()
        shoot("sign-out-confirm")
        // A dialog's buttons are the system's, and may not carry an
        // identifier: by its name where they do not.
        let confirm = element("watch.settings.signOut.confirm", in: app)
        if confirm.waitForExistence(timeout: 10) {
            confirm.tap()
        } else {
            app.buttons["Sign out"].firstMatch.tap()
        }
        // Signed out, and the books are still there under the news.
        expectText("Signed out", in: app)
        expectText("Books already on this Watch stay until you remove them.", in: app)
        shoot("signed-out-after-settings")
    }

    func testSettingsSignedOut() {
        let app = launch("settingsSignedOut")
        require("watch.settings.Playback speed", in: app, "Settings")
        expectText("Not signed in", in: app)
        let signIn = element("watch.settings.signIn", in: app)
        bringIntoView(signIn, in: app)
        XCTAssertTrue(signIn.exists, "no way to sign in from Settings")
        XCTAssertFalse(element("watch.settings.signOut", in: app).exists, "Sign out is offered with nothing to sign out of")
        shoot("settings-signed-out")
    }

    // MARK: - Sound check

    /// The last row of Settings, under Sign out, opens the page; on a Watch
    /// that has asked for nothing it says so.
    func testSoundCheckIsSettingsLastRow() {
        let app = launch("settings")
        require("watch.settings.Playback speed", in: app, "Settings")
        let row = element("watch.settings.Sound check", in: app)
        bringIntoView(row, in: app)
        XCTAssertTrue(row.exists, "no Sound check row in Settings")
        let signOut = element("watch.settings.signOut", in: app)
        XCTAssertTrue(signOut.exists)
        XCTAssertLessThan(signOut.frame.minY, row.frame.minY, "Sound check is not below Sign out")
        expectNothingClipped(in: app)
        row.tap()
        let nothing = require("watch.soundCheck.nothing", in: app, "the Sound check page")
        XCTAssertEqual(nothing.label, "Nothing tried yet. Play a book, then come back.")
        expectText("Sound check", in: app)
    }

    func testSoundCheck() {
        let app = launch("soundCheck")
        let lastTry = require("watch.soundCheck.lastTry", in: app, "the Sound check page")
        // The time is the launch's, told on the Watch's own clock.
        XCTAssertTrue(lastTry.label.hasPrefix("Last try · "), "the first line says \(lastTry.label)")
        expectText("Sound check", in: app)
        expectNothingClipped(in: app)
        shoot("sound-check")
        let says: [(String, String)] = [
            ("answer", "Sound given"),
            ("askedTwice", "Asked twice · first refused, error 561017449"),
            ("through", "Through · AirPods Pro (BluetoothA2DPOutput)"),
            ("waited", "Waited for output · 0.4 s"),
            ("charging", "Charging · No"),
            ("speaker", "Watch speaker · Ask each session"),
            ("startedBy", "Started by · You"),
        ]
        // In the order they are read is the unit tests' to say; here, that
        // each is on the page, whole, and inside the glass.
        for (id, words) in says {
            let line = element("watch.soundCheck.\(id)", in: app)
            bringIntoView(line, in: app)
            XCTAssertTrue(line.exists, "no \(id) line")
            XCTAssertEqual(line.label, words, "the \(id) line")
            expectNothingClipped(in: app)
        }
        shoot("sound-check-end")
        XCTAssertFalse(element("watch.soundCheck.nothing", in: app).exists)
    }

    func testSoundCheckWithNothingTried() {
        let app = launch("soundCheckEmpty")
        let nothing = require("watch.soundCheck.nothing", in: app, "the Sound check page")
        XCTAssertEqual(nothing.label, "Nothing tried yet. Play a book, then come back.")
        XCTAssertFalse(element("watch.soundCheck.lastTry", in: app).exists)
        expectNothingClipped(in: app)
        shoot("sound-check-empty")
    }
}
