import XCTest

/// The app lands on what is playing: the iPhone's book on Now Playing, the
/// Watch's own on its player, every time it comes to the front, from any
/// screen, over any question.
///
/// The rule behind it is unit tested in IssaWatchCoreTests
/// (`WatchListeningRouteTests`, `WatchRouterTests`), every order of events
/// included. What only the app shows is here: that the screens really move,
/// that a sheet or a question really closes first, and that what was under
/// them is still there, unread and unchanged, when the wearer goes back.
///
/// What is playing comes from the fixture's arguments: the iPhone's word
/// (`-IssaUITestPhoneNowPlaying`), watchOS's (`-IssaUITestPhoneStartsAudio`),
/// and the Watch's own player saying a book sounds
/// (`-IssaUITestWatchSounding`): the fixture's books are a second long, too
/// short to be caught sounding.
final class WatchListeningRouteTests: WatchSceneTestCase {
    static let nowPlaying = "watch.phoneNowPlaying"
    static let phoneRow = "watch.home.phoneNowPlaying"
    static let watchRow = "watch.home.watchPlaying"
    static let iPhonePlays = ["-IssaUITestPhoneNowPlaying", "now"]

    /// The iPhone's word arriving this long after the app is up.
    static func late(_ seconds: Int) -> [String] {
        ["-IssaUITestPhoneNowPlaying", "late", "-IssaUITestLateAfter", "\(seconds)"]
    }

    /// watchOS saying the iPhone has started, this long after the app is up.
    static func phoneStarts(after seconds: Int) -> [String] {
        ["-IssaUITestPhoneStartsAudio", "late", "-IssaUITestLateAfter", "\(seconds)"]
    }

    static func link(_ bookID: String) -> String { "issareader://book/\(bookID)?paused=1" }

    /// Waits out `seconds`, and then asserts Now Playing never came.
    func expectNoNowPlaying(
        for seconds: TimeInterval, in app: XCUIApplication, _ why: String,
        file: StaticString = #filePath, line: UInt = #line,
    ) {
        let shown = element(Self.nowPlaying, in: app)
        XCTAssertFalse(shown.waitForExistence(timeout: seconds), why, file: file, line: line)
    }

    // MARK: - Coming to the front

    func testLaunchedWhileTheIPhonePlaysOpensOnNowPlaying() {
        let app = launch("home", Self.iPhonePlays)
        require(Self.nowPlaying, in: app, "Now Playing, at launch")
        let resume = element("watch.home.resume", in: app)
        XCTAssertFalse(resume.exists && resume.isHittable, "Home is on top")
        Thread.sleep(forTimeInterval: 1.5)
        shoot("route-launch-now-playing")
        // Pushed once, over Home.
        goBack(app)
        require(Self.phoneRow, in: app, "Home, under Now Playing")
        XCTAssertFalse(element(Self.nowPlaying, in: app).exists, "Now Playing was pushed twice")
    }

    func testComingBackLandsOnNowPlayingAgain() {
        let app = launch("home", Self.iPhonePlays)
        backFromNowPlaying(app)
        // Somewhere else, as a wearer who went on into the app.
        require("watch.home.settings", in: app, "Settings on Home").tap()
        require("watch.settings.Playback speed", in: app, "Settings")

        leaveAndComeBack(app, away: 3)
        require(Self.nowPlaying, in: app, "Now Playing, back from the watch face")
        backFromNowPlaying(app)
        require("watch.settings.Playback speed", in: app, "Settings, still under Now Playing")

        // A short dip is a return like any other.
        leaveAndComeBack(app, away: 0.2)
        require(Self.nowPlaying, in: app, "Now Playing, after a short dip")
        shoot("route-back-again")
    }

    func testLateWordOpensNowPlaying() {
        let app = launch("home", Self.late(3))
        require("watch.home.resume", in: app, "Home, before the iPhone's word")
        require(Self.nowPlaying, in: app, "Now Playing, once the iPhone's word arrived")
        backFromNowPlaying(app)
        require(Self.phoneRow, in: app, "Home's row for the iPhone")
    }

    func testLateWordLeavesAWearerWhoHasMoved() {
        let app = launch("home", Self.late(8))
        require("watch.home.settings", in: app, "Settings on Home").tap()
        require("watch.settings.Playback speed", in: app, "Settings")
        expectNoNowPlaying(for: 12, in: app, "late word took a wearer who had moved to Now Playing")
        XCTAssertTrue(element("watch.settings.Playback speed", in: app).exists, "Settings went")
        goBack(app)
        // The way there is on Home.
        require(Self.phoneRow, in: app, "Home's row for the iPhone")
    }

    /// The delegate's word before there was a model: kept, and acted on.
    /// The iPhone's context never came, so the row has no book under it.
    func testWordHeardBeforeTheModelIsKept() {
        let app = launch("home", ["-IssaUITestPhoneStartsAudio", "beforeModel"])
        require(Self.nowPlaying, in: app, "Now Playing, on word heard before the model")
        backFromNowPlaying(app)
        let row = require(Self.phoneRow, in: app, "Home's row for the iPhone")
        XCTAssertTrue(row.label.contains("Playing on iPhone"), "the row says \(row.label)")
        XCTAssertFalse(row.label.contains("Little Women"), "a book named that nobody said: \(row.label)")
        shoot("route-untitled-row")
    }

    // MARK: - Sheets and questions

    /// The Finished screen is the wearer's news: held under Now Playing,
    /// unread, and there when they go back.
    func testTheFinishedScreenIsHeldAndComesBack() {
        let app = launch("finished", Self.iPhonePlays)
        require(Self.nowPlaying, in: app, "Now Playing, over the Finished screen")
        XCTAssertFalse(element("watch.finished.ok", in: app).exists, "the Finished screen is over Now Playing")
        backFromNowPlaying(app)
        expectText("You finished Dracula", in: app)
        require("watch.finished.ok", in: app, "OK on the Finished screen")
        shoot("route-finished-back")
    }

    func testTheSignedOutNewsIsHeldAndComesBack() {
        let app = launch("signedOutWithBooks", Self.iPhonePlays)
        require(Self.nowPlaying, in: app, "Now Playing, over the news")
        backFromNowPlaying(app)
        expectText("Signed out", in: app)
        expectText("Books already on this Watch stay until you remove them.", in: app)
    }

    /// On the middle row, and by identity: the question closes, and nothing
    /// is removed, least of all the book it asked about.
    func testTheRemoveQuestionClosesAndRemovesNothing() {
        let app = launch("onWatch", Self.iPhonePlays)
        backFromNowPlaying(app)
        let row = require("watch.onWatch.book.\(Book.alice)", in: app, "Alice's row")
        bringIntoView(row, in: app)
        row.swipeLeft()
        require("watch.onWatch.remove.\(Book.alice)", in: app, "the red remove button", timeout: 10).tap()
        expectText("Remove Alice's Adventures in Wonderland?", in: app)

        leaveAndComeBack(app)
        require(Self.nowPlaying, in: app, "Now Playing, over the question")
        XCTAssertFalse(element("watch.remove.confirm", in: app).exists, "the question is still up")
        shoot("route-over-remove")
        backFromNowPlaying(app)
        require("watch.onWatch.book.\(Book.alice)", in: app, "On Watch, under Now Playing")
        XCTAssertFalse(element("watch.remove.confirm", in: app).exists, "the question came back")
        for id in [Book.timeMachine, Book.dracula, Book.alice, Book.peterAndWendy] {
            let kept = element("watch.onWatch.book.\(id)", in: app)
            for _ in 0 ..< 3 where !kept.exists { scrollDown(app) }
            XCTAssertTrue(kept.exists, "\(id) was removed")
        }
    }

    func testTheSignOutQuestionClosesAndSignsNothingOut() {
        let app = launch("settings", Self.iPhonePlays)
        backFromNowPlaying(app)
        require("watch.settings.Playback speed", in: app, "Settings")
        let signOut = element("watch.settings.signOut", in: app)
        bringIntoView(signOut, in: app)
        signOut.tap()
        let confirm = element("watch.settings.signOut.confirm", in: app)
        let asked = confirm.waitForExistence(timeout: 10) || app.buttons["Sign out"].firstMatch.exists
        XCTAssertTrue(asked, "the question never came")

        leaveAndComeBack(app)
        require(Self.nowPlaying, in: app, "Now Playing, over the question")
        shoot("route-over-sign-out")
        backFromNowPlaying(app)
        // Settings, where the wearer left it: scrolled down to Sign out,
        // which is still there to press.
        require("watch.settings.signOut", in: app, "Settings, under Now Playing, still signed in")
        XCTAssertFalse(confirm.exists, "the question came back")
        XCTAssertFalse(hasText("Signed out", in: app), "the Watch was signed out")
        shoot("route-over-sign-out-back")
    }

    /// The code screen is gone over like any other; the code stays good
    /// under Now Playing, and the QR code's sheet is closed.
    ///
    /// The fixture's library approves the first code it handed out once it
    /// has been asked after six times, half a minute after it was handed
    /// out: well after the wearer is back from Now Playing. A code stopped
    /// when it was covered is never asked after again, and a fresh one is
    /// another code and never approved, so the Watch signs in only if the
    /// code it showed went on being asked after under Now Playing.
    func testTheQRCodeClosesAndTheCodeStays() {
        let app = launch("qr", Self.phoneStarts(after: 6) + ["-IssaUITestCodeApprovedAfter", "6"])
        expectText("Scan with your iPhone's camera", in: app)
        require(Self.nowPlaying, in: app, "Now Playing, once the iPhone started", timeout: 30)
        XCTAssertFalse(element("watch.qr.code", in: app).exists, "the QR code is over Now Playing")
        backFromNowPlaying(app)
        let code = require("watch.code.code", in: app, "the code, under Now Playing")
        XCTAssertEqual(code.label, "K 7 F Q 2 9 Q X", "another code: \(code.label)")
        XCTAssertFalse(element("watch.qr.code", in: app).exists, "the QR code came back")
        shoot("route-code-under")
        require("watch.empty.heading", in: app, "No books yet: signed in by the code shown under Now Playing", timeout: 60)
        XCTAssertFalse(element("watch.code.code", in: app).exists, "the code screen stayed after signing in")
        shoot("route-code-under-signed-in")
    }

    /// One of the player's lists, closed before Now Playing goes over the
    /// player.
    func testThePlayersListCloses() {
        let app = launch("home", ["-IssaUITestOpenURL", Self.link(Book.dracula)] + Self.phoneStarts(after: 20))
        require("player.playFirst", in: app, "the player, from the link")
        app.swipeUp()
        let speed = require("more.speed", in: app, "Speed on the More page")
        speed.tap()
        require("speed.1.5×", in: app, "the Speed list")

        require(Self.nowPlaying, in: app, "Now Playing, once the iPhone started", timeout: 40)
        XCTAssertFalse(element("speed.1.5×", in: app).exists, "the Speed list is over Now Playing")
        backFromNowPlaying(app)
        let player = element("player.playFirst", in: app)
        let more = element("more.speed", in: app)
        XCTAssertTrue(player.waitForExistence(timeout: 10) || more.exists, "the player is not under Now Playing")
        XCTAssertFalse(element("speed.1.5×", in: app).exists, "the Speed list came back")
    }

    // MARK: - A complication's link

    /// The app comes to the front on Now Playing, and the link then opens
    /// the book tapped, over it: as a link delivered once the app is up.
    func testALinkWhileTheIPhonePlaysShowsTheBookTapped() {
        let app = launch("home", Self.iPhonePlays + ["-IssaUITestOpenURL", Self.link(Book.dracula)])
        expectTheBookTappedThenNowPlaying(app)
    }

    /// The link first, then the app coming to the front.
    func testALinkBeforeTheAppComesToTheFrontShowsTheBookTapped() {
        let app = launch(
            "home", Self.iPhonePlays + ["-IssaUITestOpenURL", Self.link(Book.dracula), "-IssaUITestOpenURLFirst"])
        expectTheBookTappedThenNowPlaying(app)
    }

    private func expectTheBookTappedThenNowPlaying(
        _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line,
    ) {
        require("player.playFirst", in: app, "the player, from the link", file: file, line: line)
        expectPlayer(on: "Dracula", in: app, file: file, line: line)
        expectNoNowPlaying(for: 4, in: app, "Now Playing went over the book tapped", file: file, line: line)
        XCTAssertFalse(hasFinishedABook(app), "the link started the book", file: file, line: line)
        shoot("route-link-book-tapped")

        // The next return shows what is playing, over the book.
        leaveAndComeBack(app, file: file, line: line)
        require(Self.nowPlaying, in: app, "Now Playing, at the next return", file: file, line: line)
        backFromNowPlaying(app, file: file, line: line)
        expectPlayer(on: "Dracula", in: app, file: file, line: line)
    }

    // MARK: - The Watch's own book

    /// A middle book and the last, by identity: the player that opens is
    /// the sounding book's, and opening it plays and pauses nothing.
    func testTheWatchsOwnBookOpensItsPlayer() {
        for (book, title) in [
            (Book.alice, "Alice's Adventures in Wonderland"), (Book.peterAndWendy, "Peter and Wendy"),
        ] {
            let app = launch("home", ["-IssaUITestWatchSounding", book])
            let play = require("player.playFirst", in: app, "\(title)'s player, opened without playing")
            XCTAssertEqual(play.label, "Play")
            expectPlayer(on: title, in: app)
            Thread.sleep(forTimeInterval: 3)
            XCTAssertFalse(hasFinishedABook(app), "routing played \(title)")
            shoot("route-watch-player-\(book.prefix(8))")

            // Home's way back to it names it, and leads to the same book.
            goBack(app)
            let row = require(Self.watchRow, in: app, "Playing on Watch")
            XCTAssertTrue(row.label.contains("Playing on Watch"), "the row says \(row.label)")
            XCTAssertTrue(row.label.contains(title), "the row names another book: \(row.label)")
            // Above the book the wearer was last in, as Playing on iPhone is.
            let hero = require("watch.home.hero.book", in: app, "the hero's book")
            XCTAssertLessThan(row.frame.maxY, hero.frame.minY, "the row is not above the hero")
            expectNothingClipped(in: app)
            shoot("route-home-watch-playing-\(book.prefix(8))")
            row.tap()
            require("player.playFirst", in: app, "\(title)'s player, from the row")
            expectPlayer(on: title, in: app)
            app.terminate()
        }
    }

    func testTheWatchsBookOutranksTheIPhone() {
        let app = launch("home", ["-IssaUITestWatchSounding", Book.dracula] + Self.iPhonePlays)
        require("player.playFirst", in: app, "the Watch's player")
        expectPlayer(on: "Dracula", in: app)
        expectNoNowPlaying(for: 3, in: app, "Now Playing went over the Watch's own book")
    }

    func testTheIPhoneStartingWhileTheWatchPlaysOpensTheWatchsPlayer() {
        let app = launch("home", ["-IssaUITestWatchSounding", Book.dracula] + Self.phoneStarts(after: 4))
        require("player.playFirst", in: app, "the Watch's player")
        expectNoNowPlaying(for: 8, in: app, "the iPhone starting took the Watch's player away")
        expectPlayer(on: "Dracula", in: app)
    }

    /// Whether any text on screen says this.
    func hasText(_ text: String, in app: XCUIApplication) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
    }
}
