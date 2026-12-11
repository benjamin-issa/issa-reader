import CoreGraphics
import Testing

@testable import IssaRender

/// Where the read-along tip stands, from the menu button's own frame.
///
/// The sums are worked out beside each expectation rather than written into
/// it: inside `#expect`, a right-hand side such as `390 - 12` is typed on its
/// own, as an `Int`, and never equals the `CGFloat` it is compared with.
@Suite("Placing the read-along tip")
struct ReadAlongTipPlacementTests {
    /// The top bar's last square on a phone: 44 points, 4 from the edge,
    /// under a 59-point sensor housing.
    private func moreButton(in width: CGFloat, top: CGFloat = 59) -> CGRect {
        CGRect(x: width - 4 - 44, y: top, width: 44, height: 44)
    }

    @Test("on the 390-point phone the design is drawn on: 308 wide, 12 from the right edge, top 118")
    func theDesignsPhone() {
        let window = CGSize(width: 390, height: 844)
        let placement = ReadAlongTipPlacement.resolve(
            window: window, button: moreButton(in: 390), barBottom: 103)
        #expect(placement.width == 308)
        #expect(placement.x == 70)
        // 12 from the right edge of 390.
        #expect(placement.x + placement.width == 378)
        #expect(placement.top == 118)
        // The arrow's tip is where the button's own menu opens, 6 under the
        // bar's 103.
        #expect(placement.top - ReadAlongTipPlacement.arrowHeight == 109)
    }

    @Test("the card holds on a 375-point phone, with its margins")
    func aNarrowPhone() {
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 375, height: 667), button: moreButton(in: 375, top: 20), barBottom: 64)
        #expect(placement.width == 308)
        #expect(placement.x == 55)
        #expect(placement.x >= 12)
        // 12 from the right edge of 375, and 15 under the bar's 64.
        #expect(placement.x + placement.width == 363)
        #expect(placement.top == 79)
    }

    @Test("a window narrower than the card keeps 12 points either side")
    func aSlimWindow() {
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 320, height: 568), button: moreButton(in: 320, top: 20), barBottom: 64)
        #expect(placement.width == 296)
        #expect(placement.x == 12)
    }

    /// Nearer the corner it would stand on the curve, joined on one side only.
    @Test("the arrow is under the button, as near its middle as the straight edge reaches")
    func theArrowKeepsOffTheCorner() throws {
        let button = moreButton(in: 390)
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 390, height: 844), button: button, barBottom: 103)
        let arrowX = try #require(placement.arrowX)
        let inset = ReadAlongTipPlacement.cornerRadius + ReadAlongTipPlacement.arrowWidth / 2
        #expect(arrowX == placement.width - inset)
        // Still under the button's own square.
        let absolute = placement.x + arrowX
        #expect(absolute >= button.minX && absolute <= button.maxX)
    }

    @Test("with the button further in, the arrow is under its middle exactly")
    func theArrowFollowsTheButton() throws {
        // A narrow iPad window, the menu not at the very end.
        let button = CGRect(x: 500, y: 24, width: 44, height: 44)
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 640, height: 900), button: button, barBottom: 68)
        let arrowX = try #require(placement.arrowX)
        #expect(placement.x + arrowX == button.midX)
    }

    @Test("a button left of the card still gets an arrow on the card's straight edge")
    func theArrowIsClampedOnTheLeft() throws {
        let button = CGRect(x: 100, y: 24, width: 44, height: 44)
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 820, height: 1180), button: button, barBottom: 68)
        let arrowX = try #require(placement.arrowX)
        #expect(arrowX == ReadAlongTipPlacement.cornerRadius + ReadAlongTipPlacement.arrowWidth / 2)
    }

    @Test("before the button's frame is known, the tip stands under the bar's end")
    func noButtonYet() throws {
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 390, height: 844), button: nil, barBottom: 103)
        #expect(placement.top == 118)
        #expect(placement.x == 70)
        let arrowX = try #require(placement.arrowX)
        // 31 from the card's right edge: its 22-point corner and half the arrow.
        #expect(arrowX == 277)
    }

    @Test("the card never reaches the bottom of the window")
    func heightIsBounded() {
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 390, height: 844), button: moreButton(in: 390), barBottom: 103)
        // The window's 844, less the card's top at 118 and 24 kept clear below.
        #expect(placement.maxHeight == 702)
        let squat = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 390, height: 100), button: moreButton(in: 390), barBottom: 103)
        #expect(squat.maxHeight == 0)
    }

    // MARK: - A rail down the side (iPhone Duo)

    @Test("beside a trailing rail: clear of it, level with the button, and no arrow")
    func besideATrailingRail() {
        let button = CGRect(x: 466 - 84 + 20, y: 300, width: 44, height: 44)
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 466, height: 900), button: button, barBottom: 0,
            rail: (.trailing, 84))
        #expect(placement.arrowX == nil)
        #expect(placement.width == 308)
        // 12 clear of a rail 84 wide, in a window of 466.
        #expect(placement.x + placement.width == 370)
        #expect(placement.top == 300)
        #expect(placement.maxHeight == 576)
    }

    @Test("beside a leading rail the card starts clear of it")
    func besideALeadingRail() {
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 466, height: 900),
            button: CGRect(x: 20, y: 300, width: 44, height: 44), barBottom: 0,
            rail: (.leading, 84))
        #expect(placement.x == 96)
        #expect(placement.arrowX == nil)
    }

    @Test("a rail leaves the card only the room beside it")
    func aRailNarrowsTheCard() {
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 390, height: 844),
            button: CGRect(x: 320, y: 200, width: 44, height: 44), barBottom: 0,
            rail: (.trailing, 84))
        // 390, less the rail's 84 and 12 either side.
        #expect(placement.width == 282)
        #expect(placement.x == 12)
    }

    @Test("beside a rail whose tools are still coming back, the card starts at the top")
    func aRailWithNoButtonYet() {
        let placement = ReadAlongTipPlacement.resolve(
            window: CGSize(width: 466, height: 900), button: nil, barBottom: 70,
            rail: (.trailing, 84))
        #expect(placement.top == 70)
    }
}
