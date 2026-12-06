import CoreGraphics

/// Where the reader's read-along tip stands in the window, and where its arrow
/// points.
///
/// The tip hangs from the menu button, and the button is not always in the
/// same place: last in the top bar on a phone, somewhere along it in a narrow
/// iPad window, and on iPhone Duo in a rail down the side. So the tip is
/// placed from the button's own frame, and this is the arithmetic, apart from
/// the view so the edges can be tested: a card that runs off a 375-point
/// phone, or an arrow drawn on the curve of its corner, is the kind of fault
/// only a contact sheet would otherwise catch.
public struct ReadAlongTipPlacement: Equatable, Sendable {
    /// The card's width where the window has room for it.
    public static let width: CGFloat = 308
    /// How far the card stands from the window's edge, or from a rail.
    public static let edgeGap: CGFloat = 12
    public static let cornerRadius: CGFloat = 22
    public static let arrowWidth: CGFloat = 18
    public static let arrowHeight: CGFloat = 9
    /// From the button's bottom edge to the tip of the arrow: where the
    /// button's own menu opens.
    public static let gapBelowButton: CGFloat = 6
    /// The least room kept between the card and the bottom of the window.
    public static let bottomGap: CGFloat = 24

    /// The card's leading edge, in the window's coordinates.
    public let x: CGFloat
    /// The card's top edge. The arrow, when there is one, stands above it.
    public let top: CGFloat
    public let width: CGFloat
    /// The arrow's centre along the card's top edge, from the card's leading
    /// edge. Nil where the button is beside the card, not above it: a rail.
    public let arrowX: CGFloat?
    /// The most the card may be tall before it has to scroll, so that it
    /// never runs off the bottom of the window at a large text size.
    public let maxHeight: CGFloat

    /// - Parameters:
    ///   - window: the reader's whole window.
    ///   - button: the menu button's frame in the window, when it is known.
    ///     The rail takes its tools away with the chrome, so for a moment
    ///     after the tip has asked for them back there is none.
    ///   - barBottom: where the top bar ends, for a button not yet known.
    ///   - rail: the side and width of the rail the tools stand in, or nil
    ///     with a top bar.
    public static func resolve(
        window: CGSize,
        button: CGRect?,
        barBottom: CGFloat,
        rail: (side: ReaderLayout.Side, width: CGFloat)? = nil,
    ) -> ReadAlongTipPlacement {
        let room = max(window.width - (rail?.width ?? 0) - edgeGap * 2, 0)
        let width = min(Self.width, room)

        if let rail {
            // Beside the rail, level with the button, with no arrow: the
            // button is to the side, and the card is as close as it can stand.
            let x = rail.side == .trailing
                ? window.width - rail.width - edgeGap - width
                : rail.width + edgeGap
            let top = max(button?.minY ?? barBottom, edgeGap)
            return ReadAlongTipPlacement(
                x: x, top: top, width: width, arrowX: nil,
                maxHeight: max(window.height - top - bottomGap, 0))
        }

        // Against the trailing edge, where the button is on every phone.
        let x = window.width - edgeGap - width
        let top = (button?.maxY ?? barBottom) + gapBelowButton + arrowHeight
        // The arrow under the button's middle, but only along the straight
        // part of the edge: any nearer the corner and it would stand on the
        // curve, joined to the card on one side only.
        let inset = cornerRadius + arrowWidth / 2
        let wanted = (button?.midX ?? window.width) - x
        let arrowX = width >= inset * 2 ? min(max(wanted, inset), width - inset) : width / 2
        return ReadAlongTipPlacement(
            x: x, top: top, width: width, arrowX: arrowX,
            maxHeight: max(window.height - top - bottomGap, 0))
    }
}
