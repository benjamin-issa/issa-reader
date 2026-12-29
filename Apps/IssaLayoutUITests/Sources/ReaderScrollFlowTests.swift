import XCTest

/// Reading with chapters that scroll: a finger scrolls, a throw at the end of a
/// chapter goes nowhere, a pull that stops short goes nowhere, and one drawn
/// out and let go goes to the next chapter.
///
/// The page is one element to accessibility and says where it is ("Page 3 of 9
/// in Chapter 1"), which is what every step here is judged by.
@MainActor
final class ReaderScrollFlowTests: XCTestCase {
    private var deviceSlug: String {
        ProcessInfo.processInfo.environment["ISSA_SWEEP_DEVICE"] ?? "device"
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(deviceSlug)__scroll-\(name).png"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func openReader(
        _ extra: [String] = [], scrolls: Bool = true,
    ) throws -> (app: XCUIApplication, page: XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture", "-issa.library.mode", "all"]
            + (scrolls ? ["-issa.pageLayout", "scroll"] : []) + extra
        app.launch()
        let inBar = app.tabBars.buttons["Library"].firstMatch
        let tab = inBar.waitForExistence(timeout: 30) ? inBar : app.buttons["Library"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "no Library tab")
        tab.tap()
        let search = app.textFields["Title, author, narrator, series, tag"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), "no library search field")
        search.tap()
        search.typeText("Peter and Wendy\n")
        let book = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                  "cell.book.", "Peter and Wendy")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 15), "the book is not on the shelf")
        book.tap()
        let read = app.descendants(matching: .any)["action.read"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 15), "no Read action")
        read.tap()
        let coach = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@",
                                  "Reading gestures", "This book is narrated")).firstMatch
        if coach.waitForExistence(timeout: 15) {
            XCTAssertEqual(coach.label.contains("Scroll to read"), scrolls, "the guide teaches the other way of reading")
            capture(app, "guide")
            coach.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let page = app.descendants(matching: .any)
            .matching(NSPredicate(format: "value BEGINSWITH %@", "Page ")).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 60), "the reader never drew a page")
        return (app, page)
    }

    /// A reading style as a launch argument, where data is written as its bytes.
    private func style(_ json: String) -> [String] {
        ["-issa.readerStyle", "<" + Data(json.utf8).map { String(format: "%02x", $0) }.joined() + ">"]
    }

    /// "Page 3 of 9 in Chapter 1", in its parts.
    private func place(_ page: XCUIElement) -> (page: Int, count: Int, chapter: String) {
        let value = page.value as? String ?? ""
        let words = value.split(separator: " ")
        guard words.count >= 4, let number = Int(words[1]), let count = Int(words[3]) else { return (0, 0, value) }
        return (number, count, words.dropFirst(5).joined(separator: " "))
    }

    private func drag(_ page: XCUIElement, from: CGFloat, to: CGFloat, hold: TimeInterval) {
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
            .press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)),
                   withVelocity: .slow, thenHoldForDuration: hold)
    }

    private func rest() { Thread.sleep(forTimeInterval: 1.2) }

    /// Throws the page to the end of its chapter.
    private func throwToTheEnd(_ page: XCUIElement) {
        // On an iPad a throw can come to less than a page of type this large,
        // so it is the page's own count that says when to stop.
        for _ in 0 ..< max(30, place(page).count * 2) where place(page).page < place(page).count {
            page.swipeUp(velocity: .fast)
            rest()
        }
        XCTAssertEqual(place(page).page, place(page).count, "never reached the end of the chapter")
        // Its last page is reached a little before its end is.
        page.swipeUp(velocity: .fast)
        rest()
    }

    /// The start of the book's first chapter, from wherever an earlier test on
    /// this device left it.
    private func openFirstChapter(_ page: XCUIElement) {
        for _ in 0 ..< 4 {
            // By the page's own count, as in `throwToTheEnd`: type this large
            // makes a chapter of a hundred pages on a phone, and giving up part
            // of the way left the pull below scrolling and taken for the start.
            for _ in 0 ..< max(30, place(page).count * 2) where place(page).page > 1 {
                page.swipeDown(velocity: .fast)
                rest()
            }
            page.swipeDown(velocity: .fast)
            rest()
            let here = place(page).chapter
            drag(page, from: 0.2, to: 0.85, hold: 1)
            rest()
            rest()
            if place(page).chapter == here { return }
        }
    }

    private func waitForChapter(_ page: XCUIElement, _ message: String, where test: @escaping (String) -> Bool) {
        let moved = NSPredicate { _, _ in test(self.place(page).chapter) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 8),
                       .completed, message)
        rest()
    }

    func testScrollShortPullThrowAndPullThrough() throws {
        // Type large enough that the planted book's few sentences are pages.
        let (app, page) = try openReader(style(#"{"fontSize":60}"#))
        rest()
        openFirstChapter(page)
        let start = place(page)
        XCTAssertEqual(start.page, 1)
        XCTAssertGreaterThan(start.count, 2, "the chapter is too short to scroll")
        capture(app, "chapter-start")

        // A finger scrolls it.
        drag(page, from: 0.8, to: 0.2, hold: 0.2)
        drag(page, from: 0.8, to: 0.2, hold: 0.2)
        rest()
        XCTAssertGreaterThan(place(page).page, 1, "the page did not scroll")
        XCTAssertEqual(place(page).chapter, start.chapter)
        capture(app, "middle")

        // Throws carry it to the end and no further, however many there are.
        throwToTheEnd(page)
        for _ in 0 ..< 3 { page.swipeUp(velocity: .fast) }
        rest()
        XCTAssertEqual(place(page).chapter, start.chapter, "a throw changed the chapter")
        XCTAssertEqual(place(page).page, start.count)
        capture(app, "chapter-end")

        // A pull that stops short.
        drag(page, from: 0.6, to: 0.52, hold: 0.4)
        rest()
        XCTAssertEqual(place(page).chapter, start.chapter, "a short pull changed the chapter")

        // Drawn out, held and let go.
        drag(page, from: 0.85, to: 0.2, hold: 1.5)
        waitForChapter(page, "the pull did not go on to the next chapter") { $0 != start.chapter }
        XCTAssertEqual(place(page).page, 1)
        capture(app, "next-chapter")

        // And back, from the top: to the end of the one it came from.
        drag(page, from: 0.2, to: 0.85, hold: 1.5)
        waitForChapter(page, "pulling down did not go back a chapter") { $0 == start.chapter }
        XCTAssertEqual(place(page).page, start.count, "back at the end of it, not the start")

        // And by the button at the end, which is the same way on.
        app.descendants(matching: .any)["reader.nextChapter"].firstMatch.tap()
        waitForChapter(page, "the button did not go on to the next chapter") { $0 != start.chapter }
        XCTAssertEqual(place(page).page, 1)
    }

    /// The pictures: the page with and without its bars, both ends of a chapter,
    /// and the sheet that holds the choice.
    func testScrollScreens() throws {
        let (app, page) = try openReader()
        rest()
        openFirstChapter(page)
        capture(app, "chapter-start-plain")
        // A short drag. This chapter fits on one screen, so half a screen of it
        // is a pull past the end: it went on to the last chapter, and the pull
        // below had nowhere left to go.
        let first = place(page).chapter
        drag(page, from: 0.6, to: 0.52, hold: 0.2)
        rest()
        XCTAssertEqual(place(page).chapter, first, "a short drag changed the chapter")
        let back = app.buttons["Back to the book"].firstMatch
        let shown = back.exists && back.isHittable
        capture(app, shown ? "bars" : "no-bars")
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        rest()
        XCTAssertNotEqual(back.exists && back.isHittable, shown, "a tap did not toggle the bars")
        capture(app, shown ? "no-bars" : "bars")

        throwToTheEnd(page)
        capture(app, "chapter-end-plain")
        let chapter = place(page).chapter
        drag(page, from: 0.85, to: 0.2, hold: 1.5)
        waitForChapter(page, "the pull did not go on to the next chapter") { $0 != chapter }
        capture(app, "next-chapter-plain")

        if !(back.exists && back.isHittable) {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            rest()
        }
        app.buttons["Text options for this book"].firstMatch.tap()
        rest()
        capture(app, "aa-sheet")
    }

    /// Held, the page is for selecting: the same drag that scrolls it moves the
    /// end of the selection, and the page stays where it is.
    func testHoldingSelectsAndDoesNotScroll() throws {
        let (app, page) = try openReader(style(#"{"fontSize":60}"#))
        rest()
        openFirstChapter(page)
        let start = place(page)
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.88))
            .press(forDuration: 0.8, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.4)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
        let highlight = app.buttons["Highlight"].firstMatch
        XCTAssertTrue(highlight.waitForExistence(timeout: 5), "holding selected nothing")
        capture(app, "selecting")
        XCTAssertEqual(place(page).page, start.page, "selecting scrolled the page")
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(highlight.waitForNonExistence(timeout: 5), "a tap did not let go of the selection")
        drag(page, from: 0.8, to: 0.2, hold: 0.2)
        drag(page, from: 0.8, to: 0.2, hold: 0.2)
        rest()
        XCTAssertGreaterThan(place(page).page, start.page, "the page does not scroll after a selection")
    }

    /// The choice itself, made while reading, in the sheet: the page stays on
    /// its words, there and back.
    func testChoosingScrollWhileReading() throws {
        let (app, page) = try openReader(style(#"{"fontSize":60}"#), scrolls: false)
        rest()
        // To a page in the middle of the first chapter, by its edges.
        for _ in 0 ..< 12 { page.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap() }
        rest()
        for _ in 0 ..< 2 {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            rest()
        }
        let start = place(page)
        XCTAssertGreaterThan(start.page, 1)
        choose("Scroll", in: app, page: page)
        XCTAssertEqual(place(page).page, start.page, "choosing Scroll moved the page")
        XCTAssertEqual(place(page).chapter, start.chapter)
        capture(app, "chosen-scroll")
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        rest()
        XCTAssertEqual(place(page).page, start.page, "a tap at the edge turned a page that scrolls")
        choose("Pages", in: app, page: page)
        XCTAssertEqual(place(page).page, start.page, "choosing Pages again moved the page")
        XCTAssertEqual(place(page).chapter, start.chapter)
        capture(app, "chosen-pages")
    }

    private func choose(_ layout: String, in app: XCUIApplication, page: XCUIElement) {
        let options = app.buttons["Text options for this book"].firstMatch
        if !(options.exists && options.isHittable) {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(options.waitForExistence(timeout: 10), "the reader's bars never showed")
        }
        options.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Layout")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no Layout in the Aa sheet")
        row.tap()
        let choice = app.buttons[layout].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 10), "no \(layout) to choose")
        choice.tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10), "the Aa sheet has no Done")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 10), "the Aa sheet did not close")
        rest()
    }

    /// And in Settings, where Page turn is not to be chosen while it is on.
    func testLayoutInSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture", "-issa.pageLayout", "scroll"]
        app.launch()
        let inBar = app.tabBars.buttons["Settings"].firstMatch
        let tab = inBar.waitForExistence(timeout: 30) ? inBar : app.buttons["Settings"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "no Settings tab")
        tab.tap()
        let list = app.descendants(matching: .any)["screen.settings"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Settings did not open")
        let reading = list.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reading")).firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 10), "no Reading row")
        reading.tap()
        let layout = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Layout")).firstMatch
        let turn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Page turn")).firstMatch
        for _ in 0 ..< 8 where !(layout.exists && layout.isHittable && turn.exists && turn.isHittable) {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(layout.exists && turn.exists, "the rows cannot be reached")
        XCTAssertLessThan(layout.frame.midY, turn.frame.midY, "Layout is above Page turn")
        XCTAssertFalse(turn.isEnabled, "Page turn can be chosen while there are no pages")
        capture(app, "settings")
    }

    /// The ends of a chapter on dark paper, where the quiet words there have the
    /// least to stand out from.
    func testScrollScreensAtNight() throws {
        let (app, page) = try openReader(style(#"{"theme":"night"}"#))
        rest()
        openFirstChapter(page)
        capture(app, "night-chapter-start")
        throwToTheEnd(page)
        capture(app, "night-chapter-end")
        let chapter = place(page).chapter
        drag(page, from: 0.85, to: 0.2, hold: 1.5)
        waitForChapter(page, "the pull did not go on to the next chapter") { $0 != chapter }
        capture(app, "night-next-chapter")
    }
}
