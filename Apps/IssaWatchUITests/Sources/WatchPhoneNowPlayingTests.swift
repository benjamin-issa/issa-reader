import XCTest

/// Now Playing for audio on the iPhone: the Home screen's row that leads to
/// it, the screen watchOS's word opens, and the button after Play on iPhone.
///
/// The screen is the system's own `NowPlayingView`. On a simulator with no
/// iPhone behind it, it shows whatever it shows, and is photographed as it
/// is; what is checked is that it is the screen on top, and how the app gets
/// there and back.
final class WatchPhoneNowPlayingTests: WatchSceneTestCase {
    static let screen = "watch.phoneNowPlaying"
    static let row = "watch.home.phoneNowPlaying"

    func testHomeSaysWhatIsPlayingOnTheIPhone() {
        let app = launch("homePhonePlaying")
        // The app opens on what is playing; the row is under it.
        backFromNowPlaying(app)
        let row = require(Self.row, in: app, "the Playing on iPhone row")
        XCTAssertTrue(row.label.contains("Playing on iPhone"), "the row says \(row.label)")
        XCTAssertTrue(row.label.contains("Little Women"), "the row names another book: \(row.label)")
        // At the very top, above the book the wearer was last in.
        let hero = require("watch.home.hero.book", in: app, "the hero's book")
        XCTAssertLessThan(row.frame.maxY, hero.frame.minY, "the row is not above the hero")
        expectNothingClipped(in: app)
        shoot("home-phone-playing")
    }

    func testHomeHasNoRowWhileTheIPhoneSaysNothingIsPlaying() {
        let app = launch("home")
        require("watch.home.resume", in: app, "the home screen")
        XCTAssertFalse(element(Self.row, in: app).exists, "a row for audio the iPhone never said was playing")
    }

    /// The system hands the Watch the iPhone's last context at every launch,
    /// and an iPhone app killed while it played never said it stopped. Its
    /// word, half an hour old, is not believed.
    func testHomeHasNoRowForWordTheIPhoneHasNotRepeated() {
        let app = launch("homePhonePlayingStale")
        require("watch.home.resume", in: app, "the home screen")
        XCTAssertFalse(element(Self.row, in: app).exists, "a row for audio the iPhone said half an hour ago")
    }

    /// Now Playing is opened over whichever first screen is up, and each has
    /// the way back to it: here the one with no books on the Watch.
    func testNoBooksYetHasTheRow() {
        let app = launch("emptyPhonePlaying")
        backFromNowPlaying(app)
        let row = require("watch.empty.phoneNowPlaying", in: app, "the Playing on iPhone row")
        XCTAssertTrue(row.label.contains("Playing on iPhone"), "the row says \(row.label)")
        XCTAssertTrue(row.label.contains("Little Women"), "the row names another book: \(row.label)")
        let heading = require("watch.empty.heading", in: app, "No books yet")
        XCTAssertLessThan(row.frame.maxY, heading.frame.minY, "the row is not at the top")
        expectNothingClipped(in: app)
        shoot("empty-phone-playing")
        row.tap()
        require(Self.screen, in: app, "Now Playing, from No books yet")
        goBack(app)
        require("watch.empty.phoneNowPlaying", in: app, "No books yet, back from Now Playing")
    }

    /// And the message screens': "Sign in on iPhone" stands for those, for
    /// the session ended and for signed out, which draw the row the same way.
    func testSignInOnPhoneHasTheRow() {
        let app = launch("signInOnPhonePhonePlaying")
        backFromNowPlaying(app)
        let row = require("watch.message.phoneNowPlaying", in: app, "the Playing on iPhone row")
        XCTAssertTrue(row.label.contains("Playing on iPhone"), "the row says \(row.label)")
        let heading = require("watch.message.heading", in: app, "Sign in on iPhone")
        XCTAssertEqual(heading.label, "Sign in on iPhone")
        XCTAssertLessThan(row.frame.maxY, heading.frame.minY, "the row is not at the top")
        expectNothingClipped(in: app)
        shoot("signInOnPhone-phone-playing")
        row.tap()
        require(Self.screen, in: app, "Now Playing, from Sign in on iPhone")
        goBack(app)
        require("watch.message.phoneNowPlaying", in: app, "Sign in on iPhone, back from Now Playing")
    }

    func testTheRowOpensNowPlaying() {
        let app = launch("homePhonePlaying")
        backFromNowPlaying(app)
        require(Self.row, in: app, "the Playing on iPhone row").tap()
        require(Self.screen, in: app, "Now Playing for the iPhone")
        let resume = element("watch.home.resume", in: app)
        XCTAssertFalse(resume.exists && resume.isHittable, "the home screen is still up")
        // The system's screen draws its controls a moment after it opens.
        Thread.sleep(forTimeInterval: 1.5)
        shoot("phone-now-playing")
        goBack(app)
        require(Self.row, in: app, "the home screen, back from Now Playing")
    }

    /// Through the delegate WatchKit calls, by its own method: the scene says
    /// the iPhone started audio as watchOS does, and nothing is tapped. The
    /// app came to the front with the iPhone playing already, and is there:
    /// the delegate's word does not open it a second time.
    func testTheIPhoneStartingAudioOpensNowPlaying() {
        let app = launch("phoneStartedAudio")
        require(Self.screen, in: app, "Now Playing, opened by the iPhone's audio")
        Thread.sleep(forTimeInterval: 1.5)
        shoot("phone-now-playing-pushed")
        // Opened once, over Home: one step back is Home.
        goBack(app)
        require(Self.row, in: app, "the home screen under it")
        XCTAssertFalse(element(Self.screen, in: app).exists, "Now Playing was opened twice")
    }

    func testPlayingOnIPhoneOffersNowPlaying() {
        let app = launch("player.handoff.playing")
        XCTAssertEqual(require("handoff.heading", in: app, "Playing on iPhone").label, "Playing on iPhone")
        let button = require("handoff.nowPlaying", in: app, "Now Playing")
        XCTAssertEqual(button.label, "Now Playing")
        XCTAssertEqual(require("handoff.back", in: app, "Back to Watch").label, "Back to Watch")
        expectNothingClipped(in: app)
        shoot("handoff-playing")
        bringIntoView(button, in: app)
        button.tap()
        require(Self.screen, in: app, "Now Playing, from Playing on iPhone")
        Thread.sleep(forTimeInterval: 1.5)
        shoot("handoff-now-playing")
    }

    /// Handed the same way to Now Playing, and not offering it: the iPhone
    /// has the book open, and nothing is playing there to control.
    func testReadyOnIPhoneOffersNoNowPlaying() {
        let app = launch("player.handoff.ready")
        XCTAssertEqual(require("handoff.heading", in: app, "Ready on iPhone").label, "Ready on iPhone")
        require("handoff.back", in: app, "Back to Watch")
        XCTAssertFalse(element("handoff.nowPlaying", in: app).exists, "Now Playing offered for a book not playing")
    }
}
