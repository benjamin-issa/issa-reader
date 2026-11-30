import XCTest

extension XCUIApplication {
    /// Back one page: the navigation bar's back button, or where the system
    /// runs its bars down a side (iPhone Duo) and the button is not in a
    /// navigation bar to find, the system's back button found by its
    /// identifier, whatever type it reports, and failing that the edge swipe
    /// that pops the same page.
    ///
    /// On iOS 27.1 a sheet's back button reports itself as Other, not Button
    /// ("automation type mismatch"), and the edge swipe does not pop a page
    /// inside a sheet, so on iPhone Duo a back step in a sheet needs the
    /// identifier.
    @MainActor
    func goBack() {
        let barBack = navigationBars.buttons.firstMatch
        if barBack.exists {
            barBack.tap()
            return
        }
        let backs = descendants(matching: .any).matching(identifier: "BackButton").allElementsBoundByIndex
        if let back = backs.reversed().first(where: { $0.exists && $0.isHittable }) {
            back.tap()
            return
        }
        coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
    }
}
