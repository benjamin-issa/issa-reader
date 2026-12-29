import XCTest

/// The Watch's player, on a Watch simulator.
///
/// Two kinds of test. The first shows every screen of the player from a
/// fixture scene, reads its words back and photographs it, at whatever size
/// of Watch it is run on; the pictures are kept in the checkout, under
/// `.build/watch-shots/<size>/`, to be laid beside the design. The second
/// plays a real read-along through the real engine and reads off the app
/// which chunks were opened and which were unpacked as it went.
///
/// `@MainActor` for the reason `WatchEmptyStateTests` gives.
@MainActor
final class WatchPlayerTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    // MARK: - Launching

    private func launch(scene: String, _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture", "-IssaUITestScene", scene] + extra
        app.launch()
        return app
    }

    /// Any element with this identifier, whatever kind the system made it.
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Taps a row, scrolling its list up to it first where it is below the
    /// bottom of the screen.
    private func tap(_ element: XCUIElement, scrolling app: XCUIApplication) {
        for _ in 0 ..< 4 where !element.isHittable { app.swipeUp() }
        element.tap()
    }

    private func assertTitle(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        // The title is a text of the screen's own, in the bar; a system bar
        // by that name is looked for only if no such text turns up.
        let found = app.staticTexts[title].waitForExistence(timeout: 20) || app.navigationBars[title].exists
        XCTAssertTrue(found, "the title bar does not say \(title)", file: file, line: line)
    }

    // MARK: - Pictures

    /// "42mm", "46mm" or "49mm", from the simulator's own name.
    private static var sizeLabel: String {
        let name = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        if let range = name.range(of: #"\d+mm"#, options: .regularExpression) { return String(name[range]) }
        let width = Int(XCUIScreen.main.screenshot().image.size.width)
        return "w\(width)"
    }

    /// Where the pictures go: the checkout this test was built from.
    private static var shotsDirectory: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 4 { root.deleteLastPathComponent() }
        return root.appendingPathComponent(".build/watch-shots/\(sizeLabel)", isDirectory: true)
    }

    private func photograph(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let directory = Self.shotsDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try screenshot.pngRepresentation.write(to: directory.appendingPathComponent("\(name).png"))
        } catch {
            XCTFail("could not keep the picture of \(name): \(error)")
        }
    }

    // MARK: - Every screen, from its fixture

    /// What each scene must say, by identifier. The words are the design's,
    /// stated here on their own account.
    private static let scenes: [(name: String, title: String, says: [String: String])] = [
        ("player.nowPlaying", "Now Playing", [
            "player.chapterLabel": "CHAPTER 12",
            "player.chapterTitle": "The Ferry at Dusk",
            "player.bookTitle": "The Salt Road",
            "player.elapsed": "6:20",
            "player.remaining": "\u{2212}12:20",
            "player.leftInBook": "4h 12m left in the book",
            "player.playPause": "Play",
            "player.back15": "Back 15 seconds",
            "player.forward30": "Forward 30 seconds",
        ]),
        ("player.nowPlaying.playing", "Now Playing", [
            "player.soundChip": "AirPods Pro",
            "player.chapterTitle": "The Ferry at Dusk",
            "player.playPause": "Pause",
        ]),
        ("player.nowPlaying.speakerBar", "Now Playing", [
            "player.speakerBar": "Watch speaker, Change",
            "player.playPause": "Pause",
        ]),
        ("player.nowPlaying.speakerChip", "Now Playing", [
            "player.soundChip": "Watch speaker, Uses more battery",
            "player.playPause": "Pause",
        ]),
        ("player.nowPlaying.disconnected", "Now Playing", [
            "player.disconnected": "Paused, AirPods Pro disconnected",
            "player.playPause": "Play",
        ]),
        ("player.nowPlaying.pickedUp", "Now Playing", [
            "player.pickedUp": "Picked up from iPhone",
            "player.goBack": "Back to 4h 12m",
        ]),
        ("player.nowPlaying.playFirst", "Now Playing", ["player.playFirst": "Play"]),
        ("player.nowPlaying.playFirst.pickedUp", "Now Playing", [
            "player.pickedUp": "Picked up from another device",
            "player.goBack": "Back to 4h 12m",
            "player.playFirst": "Play",
        ]),
        ("player.nowPlaying.volume", "Now Playing", ["player.playPause": "Pause"]),
        ("player.nowPlaying.dimmed", "Now Playing", [
            "player.chapterLabel": "CHAPTER 12",
            "player.elapsed": "6m",
            "player.remaining": "\u{2212}12m",
            "player.leftInBook": "4h 12m left in the book",
            "player.playPause": "Pause",
        ]),
        ("player.nowPlaying.dimmed.headphones", "Now Playing", [
            "player.soundChip": "AirPods Pro",
            "player.playPause": "Pause",
        ]),
        // However much of it there is room to draw, it is all read out.
        ("player.nowPlaying.longTitle", "Now Playing", [
            "player.chapterTitle": "In Which the Ferry Leans into the Current at Dusk",
        ]),
        ("player.more", "More", ["more.history": "Sync history"]),
        ("player.history", "Sync history", [:]),
        ("player.history.empty", "Sync history", [:]),
        ("player.speed", "Speed", [:]),
        ("player.chapters", "Chapters", [:]),
        ("player.sleepTimer", "Sleep timer", [:]),
        ("player.sound", "Sound", [:]),
        ("player.speakerQuestion", "Issa Reader", [
            "sound.heading": "Play on the Watch speaker?",
            "sound.body": "It uses noticeably more battery.",
            "sound.primary": "Play on speaker",
            "sound.secondary": "Choose headphones",
        ]),
        ("player.connectHeadphones", "Now Playing", [
            "sound.heading": "Connect headphones",
            "sound.body": "Open Control Centre, tap AirPlay and choose your headphones. The book starts when they connect.",
            "sound.primary": "Choose headphones",
        ]),
        ("player.connectInControlCentre", "Now Playing", [
            "sound.heading": "Connect headphones",
            "sound.body": "Open Control Centre, tap AirPlay and choose your headphones. The book starts when they connect.",
            "sound.primary": "Try again",
        ]),
        ("player.noSpeakerWhileCharging", "Now Playing", [
            "sound.heading": "No speaker while charging",
            "sound.body": "Connect headphones to listen.",
            "sound.primary": "Choose headphones",
        ]),
        ("player.soundBusy", "Now Playing", ["sound.primary": "Try again"]),
        ("player.bookmark", "Bookmark", [
            "bookmark.heading": "Bookmark added",
            "bookmark.body": "5h 02m, Chapter 15. It will show on your iPhone too.",
        ]),
        ("player.handoff.waiting", "The Salt Road", ["handoff.waiting": "Play on iPhone"]),
        ("player.handoff.playing", "The Salt Road", [
            "handoff.heading": "Playing on iPhone",
            "handoff.body": "From 5h 02m. The Watch has stopped.",
            "handoff.back": "Back to Watch",
        ]),
        ("player.handoff.ready", "The Salt Road", ["handoff.heading": "Ready on iPhone"]),
        ("player.wontPlay", "Now Playing", ["wontPlay.heading": "This book won't play"]),
        ("player.glances", "Glances", [:]),
        ("player.glances.face", "Glances", [:]),
    ]

    func testEveryPlayerScreenSaysWhatTheDesignSays() {
        for scene in Self.scenes {
            let app = launch(scene: scene.name)
            assertTitle(scene.title, in: app)
            for (identifier, words) in scene.says.sorted(by: { $0.key < $1.key }) {
                let found = element(identifier, in: app)
                guard found.waitForExistence(timeout: 20) else {
                    XCTFail("\(scene.name): nothing is identified as \(identifier)")
                    continue
                }
                XCTAssertEqual(found.label, words, "\(scene.name): \(identifier)")
            }
            // Settled before it is photographed: the title bar draws a
            // moment after the screen under it.
            _ = app.wait(for: .runningForeground, timeout: 5)
            Thread.sleep(forTimeInterval: 0.6)
            photograph(scene.name)
            app.terminate()
        }
    }

    /// The screens that say where to connect headphones carry the longest
    /// words of any notice. On every Watch all of them are read in order,
    /// under the title bar and inside the sides of the glass, and the button
    /// is on the screen or a scroll away, whole, and can be pressed: the
    /// notice gives up its picture, then scrolls, before it gives up any of
    /// that.
    func testTheHeadphoneNoticesFit() {
        for scene in ["player.connectHeadphones", "player.connectInControlCentre", "player.noSpeakerWhileCharging"] {
            let app = launch(scene: scene)
            let heading = element("sound.heading", in: app)
            XCTAssertTrue(heading.waitForExistence(timeout: 20), "\(scene): no heading")
            let body = element("sound.body", in: app)
            let button = element("sound.primary", in: app)
            XCTAssertTrue(body.exists && button.exists, "\(scene): the notice is not all there")
            let window = app.windows.element(boundBy: 0).frame
            let title = app.staticTexts["Now Playing"]
            XCTAssertTrue(title.exists, "\(scene): no title bar")
            XCTAssertGreaterThanOrEqual(
                heading.frame.minY, title.frame.maxY - 2,
                "\(scene): the heading is behind the title bar (\(heading.frame) under \(title.frame))")
            for (name, item) in [("heading", heading), ("body", body), ("button", button)] {
                XCTAssertGreaterThanOrEqual(item.frame.minX, window.minX - 0.5, "\(scene): the \(name) is off the leading edge")
                XCTAssertLessThanOrEqual(item.frame.maxX, window.maxX + 0.5, "\(scene): the \(name) is off the trailing edge")
            }
            XCTAssertLessThan(heading.frame.maxY, body.frame.minY + 0.5, "\(scene): the heading runs into the words")
            XCTAssertLessThan(body.frame.maxY, button.frame.minY + 0.5, "\(scene): the words run into the button")
            photograph("\(scene).fit")
            for _ in 0 ..< 3 where button.frame.maxY > window.maxY + 0.5 { app.swipeUp() }
            XCTAssertLessThanOrEqual(
                button.frame.maxY, window.maxY + 0.5, "\(scene): the button cannot be brought onto the screen")
            XCTAssertTrue(button.isHittable, "\(scene): the button cannot be pressed")
            XCTAssertGreaterThanOrEqual(button.frame.height, 30, "\(scene): the button is shorter than a finger")
            app.terminate()
        }
    }

    // MARK: - The Now Playing page's layout and colours

    func testNowPlayingKeepsItsThreeControlsInsideTheScreen() throws {
        for scene in ["player.nowPlaying", "player.nowPlaying.speakerChip", "player.nowPlaying.speakerBar",
                      "player.nowPlaying.longTitle", "player.nowPlaying.pickedUp", "player.nowPlaying.disconnected"] {
            let app = launch(scene: scene)
            let play = element("player.playPause", in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 30), "\(scene): no play button")
            let back = element("player.back15", in: app)
            let forward = element("player.forward30", in: app)
            XCTAssertTrue(back.exists && forward.exists, "\(scene): the row is not three buttons")
            let window = app.windows.element(boundBy: 0).frame
            for (name, control) in [("back", back), ("play", play), ("forward", forward)] {
                XCTAssertGreaterThanOrEqual(control.frame.minX, window.minX - 0.5, "\(scene): \(name) is off the leading edge")
                XCTAssertLessThanOrEqual(control.frame.maxX, window.maxX + 0.5, "\(scene): \(name) is off the trailing edge")
                XCTAssertLessThanOrEqual(control.frame.maxY, window.maxY + 0.5, "\(scene): \(name) is off the bottom")
                XCTAssertGreaterThanOrEqual(control.frame.width, 43.5, "\(scene): \(name) is narrower than a finger")
                XCTAssertGreaterThanOrEqual(control.frame.height, 43.5, "\(scene): \(name) is shorter than a finger")
            }
            // In reading order: back, play, forward, on one line.
            XCTAssertLessThan(back.frame.maxX, play.frame.minX + 0.5, "\(scene)")
            XCTAssertLessThan(play.frame.maxX, forward.frame.minX + 0.5, "\(scene)")
            XCTAssertEqual(back.frame.midY, play.frame.midY, accuracy: 1, "\(scene)")
            // The words are above the controls, never under them, and under
            // the title bar, never behind it. Whatever the page had to leave
            // out to fit, the chapter is not it.
            let chapter = element("player.chapterTitle", in: app)
            XCTAssertTrue(chapter.exists, "\(scene): no chapter title")
            XCTAssertLessThan(chapter.frame.maxY, play.frame.minY + 0.5, "\(scene): the titles run into the controls")
            let title = app.staticTexts["Now Playing"]
            XCTAssertTrue(title.exists, "\(scene): no title bar")
            for identifier in ["player.soundChip", "player.disconnected", "player.chapterLabel"] {
                let top = element(identifier, in: app)
                guard top.exists else { continue }
                XCTAssertGreaterThanOrEqual(
                    top.frame.minY, title.frame.maxY - 2,
                    "\(scene): \(identifier) is behind the title bar (\(top.frame) under \(title.frame))")
                XCTAssertLessThan(top.frame.maxY, play.frame.minY + 0.5, "\(scene): \(identifier) runs into the controls")
            }
            app.terminate()
        }
    }

    /// The page as the design draws it, with nothing above the cover, has
    /// room for all of it on every Watch: the cover, both clocks and the
    /// line about the book. What gives on the smaller ones is the cover's
    /// size.
    func testThePlainPageLeavesNothingOut() {
        let app = launch(scene: "player.nowPlaying")
        XCTAssertTrue(element("player.playPause", in: app).waitForExistence(timeout: 30))
        let cover = app.images["The Salt Road"]
        XCTAssertTrue(cover.exists, "no cover")
        XCTAssertGreaterThanOrEqual(cover.frame.width, 35.5, "a cover smaller than the smallest the page draws")
        XCTAssertEqual(cover.frame.width, cover.frame.height, accuracy: 0.5, "the cover is not square")
        for identifier in ["player.elapsed", "player.remaining", "player.leftInBook", "player.bookTitle"] {
            XCTAssertTrue(element(identifier, in: app).exists, "nothing is identified as \(identifier)")
        }
        let left = element("player.leftInBook", in: app)
        let play = element("player.playPause", in: app)
        XCTAssertLessThan(left.frame.maxY, play.frame.minY + 0.5, "the line about the book runs into the controls")
        app.terminate()
    }

    /// The words stand clear of one another however close they are set, which
    /// on the smallest Watch is closer than on the others (`NowPlayingPage`).
    /// Counted in ink and not in frames: a line's frame is taller than its
    /// letters, and frames may overlap where nothing on the glass does.
    func testTheLinesOfThePlainPageStandClear() throws {
        let app = launch(scene: "player.nowPlaying")
        XCTAssertTrue(element("player.playPause", in: app).waitForExistence(timeout: 30))
        let lines = [
            "player.chapterLabel", "player.chapterTitle", "player.bookTitle", "player.elapsed", "player.leftInBook",
        ]
        for identifier in lines {
            XCTAssertTrue(element(identifier, in: app).exists, "nothing is identified as \(identifier)")
        }
        // Up and down the words beside the cover, and then the ones under the
        // bar: between each line and the next, a row with nothing drawn on it.
        for (upper, lower) in zip(lines, lines.dropFirst()) {
            let above = element(upper, in: app).frame, below = element(lower, in: app).frame
            XCTAssertLessThan(above.midY, below.midY, "\(lower) is not under \(upper)")
            let left = max(above.minX, below.minX), right = min(above.maxX, below.maxX)
            guard right > left else { continue }
            // From the foot of the upper line's letters to the head of the
            // lower one's: a title of two lines has a gap of its own inside.
            let foot = above.maxY - 8, head = below.minY + 8
            let between = CGRect(x: left, y: foot, width: right - left, height: head - foot)
            XCTAssertTrue(
                try hasEmptyRow(in: between, of: app), "\(upper) runs into \(lower): \(above) over \(below)")
        }
        app.terminate()
    }

    /// Colour is nothing an accessibility query can see. Awake, Play is a
    /// disc of the accent; dimmed, the same screen has no accent on it at
    /// all, and the button is an outline.
    func testDimmedDropsTheAccentAndOutlinesPause() throws {
        let accent = [0xE2, 0x85, 0x3A]
        let awake = launch(scene: "player.nowPlaying.playing")
        let play = element("player.playPause", in: awake)
        XCTAssertTrue(play.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 0.6)
        var counts = try pixels(near: [accent], in: play.frame, of: awake)
        XCTAssertGreaterThan(
            counts.matches[0], counts.area / 2,
            "awake, the play button is not a disc of the accent: \(counts.matches[0]) of \(counts.area)")
        // Where things are with the wrist up, to hold the lowered wrist to.
        let places = ["player.soundChip", "player.chapterLabel", "player.chapterTitle", "player.playPause"]
        var awakeFrames: [String: CGRect] = [:]
        for identifier in places { awakeFrames[identifier] = element(identifier, in: awake).frame }
        awake.terminate()

        for scene in ["player.nowPlaying.dimmed", "player.nowPlaying.dimmed.headphones"] {
            let dimmed = launch(scene: scene)
            let pause = element("player.playPause", in: dimmed)
            XCTAssertTrue(pause.waitForExistence(timeout: 30))
            Thread.sleep(forTimeInterval: 0.6)
            let window = dimmed.windows.element(boundBy: 0).frame
            counts = try pixels(near: [accent, [0x3A, 0x35, 0x2C]], in: window, of: dimmed)
            XCTAssertEqual(counts.matches[0], 0, "\(scene): something is still drawn in the accent")
            XCTAssertGreaterThan(counts.matches[1], 40, "\(scene): the button has no outline")
            XCTAssertFalse(dimmed.images["The Salt Road"].exists, "\(scene): the cover is still drawn")
            // The same page as with the wrist up: nothing has moved.
            if scene == "player.nowPlaying.dimmed.headphones" {
                for identifier in places {
                    let now = element(identifier, in: dimmed)
                    XCTAssertTrue(now.exists, "\(scene): nothing is identified as \(identifier)")
                    guard now.exists, let before = awakeFrames[identifier] else { continue }
                    XCTAssertEqual(now.frame.minX, before.minX, accuracy: 1, "\(scene): \(identifier) moved sideways")
                    XCTAssertEqual(now.frame.minY, before.minY, accuracy: 1, "\(scene): \(identifier) moved up or down")
                }
            }
            dimmed.terminate()
        }
    }

    // MARK: - The real player

    /// The probe's reading, as a dictionary.
    private func reading(of app: XCUIApplication) -> [String: String] {
        let probe = app.otherElements["probe.player"]
        guard probe.waitForExistence(timeout: 30), let raw = probe.value as? String else { return [:] }
        var fields: [String: String] = [:]
        for pair in raw.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { fields[String(parts[0])] = String(parts[1]) }
        }
        return fields
    }

    private func waitForReading(
        of app: XCUIApplication, timeout: TimeInterval, _ condition: ([String: String]) -> Bool,
    ) -> [String: String] {
        let deadline = Date().addingTimeInterval(timeout)
        var last: [String: String] = [:]
        while Date() < deadline {
            last = reading(of: app)
            if condition(last) { return last }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return last
    }

    /// The fixture book is six chunks, and the window holds four. Played
    /// from the top, every chunk is opened in turn, each was unpacked before
    /// it was wanted, the window ends on the last two, and the book's end
    /// reaches the shelf.
    func testABookPlaysAcrossEveryChunkAndTheWindowFollows() {
        let app = launch(scene: "player.live", ["-IssaUITestSound", "headphones"])
        let end = waitForReading(of: app, timeout: 90) { $0["told"] == "1" }
        photograph("player.live.finished")
        XCTAssertEqual(end["tracks"], "0,1,2,3,4,5", "every chunk, in order: \(end)")
        XCTAssertEqual(end["finished"], "1", "\(end)")
        XCTAssertEqual(end["shelfFinished"], "1", "the shelf was not told the book ended: \(end)")
        XCTAssertEqual(end["saved"], "1", "no place was saved: \(end)")
        let windows = (end["windows"] ?? "").split(separator: "|").map(String.init)
        XCTAssertEqual(windows.last, "4,5", "the window did not end on the last two chunks: \(windows)")
        XCTAssertFalse(windows.isEmpty)
        for window in windows {
            let held = window.split(separator: ",").count
            XCTAssertLessThanOrEqual(held, 5, "more than a window and the chunk in hand were unpacked at once: \(window)")
        }
        XCTAssertTrue(windows.contains { !$0.split(separator: ",").contains("0") }, "the first chunk was never removed: \(windows)")
    }

    /// A tap from a complication opens the player and starts nothing.
    func testOpenedPausedPlaysNothingUntilPlayIsPressed() {
        let app = launch(scene: "player.live", ["-IssaUITestPaused"])
        let ready = waitForReading(of: app, timeout: 60) { $0["phase"] == "ready" }
        XCTAssertEqual(ready["phase"], "ready", "\(ready)")
        let play = element("player.playFirst", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 20), "no Play button on a player opened paused")
        XCTAssertEqual(play.label, "Play")
        photograph("player.live.openedPaused")
        Thread.sleep(forTimeInterval: 3)
        let still = reading(of: app)
        XCTAssertEqual(still["playing"], "0", "\(still)")
        XCTAssertEqual(still["tracks"], "0", "\(still)")

        play.tap()
        let end = waitForReading(of: app, timeout: 90) { $0["told"] == "1" }
        XCTAssertEqual(end["tracks"], "0,1,2,3,4,5", "\(end)")
    }

    /// The speaker is asked about before anything sounds, and plays on a yes.
    func testTheSpeakerIsAskedAboutFirst() {
        let app = launch(scene: "player.live", [
            "-IssaUITestPaused", "-IssaUITestSound", "speaker", "-IssaUITestSpeaker", "ask",
        ])
        let play = element("player.playFirst", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 60))
        play.tap()

        let heading = element("sound.heading", in: app)
        XCTAssertTrue(heading.waitForExistence(timeout: 30), "the question was not asked")
        XCTAssertEqual(heading.label, "Play on the Watch speaker?")
        assertTitle("Issa Reader", in: app)
        let asked = reading(of: app)
        XCTAssertEqual(asked["playing"], "0", "something sounded before the answer: \(asked)")
        XCTAssertEqual(asked["tracks"], "0", "\(asked)")
        photograph("player.live.speakerQuestion")

        element("sound.primary", in: app).tap()
        let end = waitForReading(of: app, timeout: 90) { $0["told"] == "1" }
        XCTAssertEqual(end["tracks"], "0,1,2,3,4,5", "\(end)")
    }

    /// Told never to use the speaker, Play stops at the screen that says
    /// where to connect headphones.
    func testNeverOnTheSpeaker() {
        let app = launch(scene: "player.live", [
            "-IssaUITestPaused", "-IssaUITestSound", "speaker", "-IssaUITestSpeaker", "never",
        ])
        let play = element("player.playFirst", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 60))
        play.tap()
        let body = element("sound.body", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 30))
        XCTAssertEqual(
            body.label, "Open Control Centre, tap AirPlay and choose your headphones. The book starts when they connect.")
        XCTAssertEqual(element("sound.primary", in: app).label, "Try again")
        Thread.sleep(forTimeInterval: 2)
        let after = reading(of: app)
        XCTAssertEqual(after["playing"], "0", "\(after)")
        XCTAssertEqual(after["tracks"], "0", "\(after)")
    }

    /// A chapter chosen from the list is the chapter that plays. Asked of a
    /// middle row and the last one, and answered by which chunk was opened:
    /// a list whose every row plays the first chapter passes any test that
    /// only presses the first.
    func testAChosenChapterIsTheOneThatPlays() {
        // The fixture's third chapter begins in its fourth chunk, and its
        // last in its sixth.
        for (row, expected) in [(2, "0,3,4,5"), (3, "0,5")] {
            let app = launch(scene: "player.live", ["-IssaUITestPaused"])
            XCTAssertTrue(element("player.playFirst", in: app).waitForExistence(timeout: 60))
            app.swipeUp()
            let chapters = element("more.chapters", in: app)
            XCTAssertTrue(chapters.waitForExistence(timeout: 20), "no Chapters row on the More page")
            XCTAssertTrue(chapters.label.contains("1 of 4"), "the row says \(chapters.label)")
            chapters.tap()
            let choice = element("chapter.\(row)", in: app)
            XCTAssertTrue(choice.waitForExistence(timeout: 20), "no row for chapter \(row + 1)")
            if row == 2 { photograph("player.live.chapters") }
            choice.tap()
            let end = waitForReading(of: app, timeout: 90) { $0["told"] == "1" }
            XCTAssertEqual(end["tracks"], expected, "row \(row) did not play its own chapter: \(end)")
            app.terminate()
        }
    }

    func testTheMorePageSetsSpeedAndSleepAndBookmarks() {
        let app = launch(scene: "player.live", ["-IssaUITestPaused", "-IssaUITestPhone", "playing"])
        XCTAssertTrue(element("player.playFirst", in: app).waitForExistence(timeout: 60))
        app.swipeUp()
        assertTitle("More", in: app)
        photograph("player.live.more")

        // Speed: a row that is neither the first nor the one in use.
        let speed = element("more.speed", in: app)
        XCTAssertTrue(speed.waitForExistence(timeout: 20))
        XCTAssertTrue(speed.label.contains("1.0×"), "the row says \(speed.label)")
        speed.tap()
        let faster = element("speed.1.5×", in: app)
        XCTAssertTrue(faster.waitForExistence(timeout: 20))
        faster.tap()
        XCTAssertTrue(speed.waitForExistence(timeout: 20))
        XCTAssertTrue(speed.label.contains("1.5×"), "after choosing 1.5×, the row says \(speed.label)")

        // Sleep timer: paused, it holds at the length chosen.
        let sleep = element("more.sleepTimer", in: app)
        XCTAssertTrue(sleep.label.contains("Off"), "the row says \(sleep.label)")
        tap(sleep, scrolling: app)
        let quarter = element("sleep.15 min", in: app)
        XCTAssertTrue(quarter.waitForExistence(timeout: 20))
        quarter.tap()
        XCTAssertTrue(sleep.waitForExistence(timeout: 20))
        XCTAssertTrue(sleep.label.contains("15:00"), "after choosing 15 min, the row says \(sleep.label)")

        // Add bookmark says so, and goes back by itself.
        tap(element("more.addBookmark", in: app), scrolling: app)
        let added = element("bookmark.heading", in: app)
        XCTAssertTrue(added.waitForExistence(timeout: 20))
        XCTAssertEqual(added.label, "Bookmark added")
        XCTAssertEqual(element("bookmark.body", in: app).label, "0m, Chapter 1. It will show on your iPhone too.")
        photograph("player.live.bookmark")
        XCTAssertTrue(element("player.playFirst", in: app).waitForExistence(timeout: 20), "the bookmark screen did not go away")

        // Play on iPhone, with an iPhone that says it is playing.
        app.swipeUp()
        let phone = element("more.playOnPhone", in: app)
        XCTAssertTrue(phone.waitForExistence(timeout: 20))
        tap(phone, scrolling: app)
        // The iPhone takes its time to answer. Until it has, the Watch
        // waits, and says nothing about what the iPhone is doing.
        XCTAssertTrue(
            element("handoff.waiting", in: app).waitForExistence(timeout: 10),
            "nothing shows that the iPhone is being waited for")
        XCTAssertFalse(element("handoff.heading", in: app).exists, "an outcome was claimed before the iPhone answered")
        let heading = element("handoff.heading", in: app)
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        XCTAssertEqual(heading.label, "Playing on iPhone")
        XCTAssertEqual(element("handoff.body", in: app).label, "From 0m. The Watch has stopped.")
        photograph("player.live.handoff")
        element("handoff.back", in: app).tap()
        XCTAssertTrue(element("player.playFirst", in: app).waitForExistence(timeout: 20), "Back to Watch did not come back")
        let after = reading(of: app)
        XCTAssertEqual(after["playing"], "0", "\(after)")
    }

    func testAnIPhoneOutOfReachIsLeftReady() {
        let app = launch(scene: "player.live", ["-IssaUITestPaused"])
        XCTAssertTrue(element("player.playFirst", in: app).waitForExistence(timeout: 60))
        app.swipeUp()
        let phone = element("more.playOnPhone", in: app)
        XCTAssertTrue(phone.waitForExistence(timeout: 20))
        tap(phone, scrolling: app)
        let heading = element("handoff.heading", in: app)
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        XCTAssertEqual(heading.label, "Ready on iPhone")
    }

    // MARK: - Pixels

    /// How many pixels of the screen inside `frame` lie near each colour.
    private func pixels(
        near colours: [[Int]], in frame: CGRect, of app: XCUIApplication, tolerance: Int = 14,
    ) throws -> (matches: [Int], area: Int) {
        let (data, width, height, scale) = try glass(of: app)
        let minX = max(0, Int(frame.minX * scale)), maxX = min(width, Int(frame.maxX * scale))
        let minY = max(0, Int(frame.minY * scale)), maxY = min(height, Int(frame.maxY * scale))
        var counts = colours.map { _ in 0 }
        guard minX < maxX, minY < maxY else { return (counts, 0) }
        for y in minY ..< maxY {
            for x in minX ..< maxX {
                let offset = (y * width + x) * 4
                let r = Int(data[offset]), g = Int(data[offset + 1]), b = Int(data[offset + 2])
                for (index, colour) in colours.enumerated()
                where abs(r - colour[0]) <= tolerance && abs(g - colour[1]) <= tolerance
                    && abs(b - colour[2]) <= tolerance {
                    counts[index] += 1
                }
            }
        }
        return (counts, (maxX - minX) * (maxY - minY))
    }

    /// Whether some row of pixels across the frame has nothing drawn on it.
    private func hasEmptyRow(in frame: CGRect, of app: XCUIApplication) throws -> Bool {
        let (data, width, height, scale) = try glass(of: app)
        let minX = max(0, Int(frame.minX * scale)), maxX = min(width, Int(frame.maxX * scale))
        let minY = max(0, Int(frame.minY * scale)), maxY = min(height, Int(frame.maxY * scale))
        guard minX < maxX, minY < maxY else { return false }
        return (minY ..< maxY).contains { y in
            (minX ..< maxX).allSatisfy { x in
                let offset = (y * width + x) * 4
                return data[offset] < 40 && data[offset + 1] < 40 && data[offset + 2] < 40
            }
        }
    }

    /// What is on the glass, four bytes to a pixel from the top, and how many
    /// pixels there are to a point.
    private func glass(of app: XCUIApplication) throws -> (data: [UInt8], width: Int, height: Int, scale: CGFloat) {
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage, "no screenshot pixels")
        let window = app.windows.element(boundBy: 0).frame
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (data, width, height, CGFloat(image.width) / window.width)
    }
}
