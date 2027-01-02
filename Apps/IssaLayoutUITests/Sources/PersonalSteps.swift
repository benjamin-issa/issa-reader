import XCTest

/// Getting about the screens Storyteller 3 brought, for the sweep and for the
/// flow tests.
@MainActor
extension XCUIApplication {
    /// By identifier, or by what it is called.
    func element(_ name: String) -> XCUIElement { descendants(matching: .any)[name].firstMatch }

    /// Scrolls until an element can be pressed. By the window, not by a scroll
    /// view: half of these screens are lists, and a list is a collection view.
    func reveal(_ element: XCUIElement) {
        _ = element.waitForExistence(timeout: 5)
        for _ in 0 ..< 10 where !(element.exists && element.isHittable) { swipeUp(velocity: .slow) }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) never came into view")
    }

    /// Presses one thing and waits for another.
    func press(_ name: String, thenWaitFor next: String) {
        let target = element(name)
        reveal(target)
        target.tap()
        XCTAssertTrue(element(next).waitForExistence(timeout: 15), "pressing \(name) did not bring \(next)")
    }

    /// Back, inside a sheet: the page under it has a bar of its own.
    func backInSheet() {
        let backs = descendants(matching: .any).matching(identifier: "BackButton").allElementsBoundByIndex
        guard let back = backs.last(where: { $0.exists && $0.isHittable }) else { return XCTFail("no way back in the sheet") }
        back.tap()
    }

    /// A book's page, by way of the library's search.
    func openBookPage(_ title: String) {
        let inBar = tabBars.buttons["Library"].firstMatch
        let tab = inBar.exists ? inBar : buttons["Library"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "no Library tab")
        tab.tap()
        let search = textFields["Title, author, narrator, series, tag"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15), "no library search field")
        // What the last search left there.
        let clear = buttons["Clear search"].firstMatch
        if clear.exists { clear.tap() }
        search.tap()
        search.typeText(title + "\n")
        let cell = descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "cell.book.", title)).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 15), "no \(title) in the library")
        cell.tap()
        XCTAssertTrue(element("screen.bookDetail").waitForExistence(timeout: 15), "\(title)'s page never opened")
    }

    /// Swipes a rail along until one of its tiles is whole.
    func scrollRail(_ rail: String, to tile: String) {
        reveal(element(rail))
        for _ in 0 ..< 4 where !element(tile).isHittable || element(tile).frame.maxX > frame.maxX { element(rail).swipeLeft(velocity: .slow) }
    }
}
