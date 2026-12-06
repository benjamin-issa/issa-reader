import Foundation

/// A colour as three sRGB components, with no interface framework behind it.
///
/// The Watch app and its widget extension draw the same colours, and neither
/// links IssaUI: its fonts and reading themes are the iPhone's. So the Watch's
/// colours are written down once, here, as numbers, and each target turns them
/// into the colour type it draws with.
public struct WatchRGB: Hashable, Sendable {
    /// 0…1 each, in sRGB.
    public let red: Double
    public let green: Double
    public let blue: Double

    /// From the six hexadecimal digits a design names a colour by: `0xE2853A`.
    /// Anything above the low 24 bits is ignored.
    public init(hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    /// The same six digits back, for a test or a log.
    public var hex: UInt32 {
        func byte(_ component: Double) -> UInt32 { UInt32((component * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }
}

/// The Watch's colours, by role. The Watch is always dark.
public enum WatchColors {
    /// The screen behind everything.
    public static let screen = WatchRGB(hex: 0x000000)
    /// A card: a list row, a sheet's panel.
    public static let card = WatchRGB(hex: 0x1F1C18)
    /// A grey button, and a chip.
    public static let control = WatchRGB(hex: 0x2B2824)
    /// The Watch's accent: the title of a screen in its title bar, a primary
    /// button's fill, progress, a switch that is on.
    public static let accent = WatchRGB(hex: 0xE2853A)
    /// Text and glyphs drawn on the accent.
    public static let onAccent = WatchRGB(hex: 0x1A1208)
    /// Text that is not the main thing on its screen.
    public static let secondaryText = WatchRGB(hex: 0xA39B8A)

    /// A selected or highlighted card's fill. Its border is `accent`, at
    /// `WatchMetrics.selectedBorderWidth`.
    public static let selectedFill = WatchRGB(hex: 0x241A10)
    public static let selectedBorder = accent

    /// Behind a progress bar or ring; what has been covered is `progressFill`.
    public static let progressTrack = WatchRGB(hex: 0x2B2824)
    public static let progressFill = accent

    /// A switch that is on.
    public static let toggleOn = accent

    /// The round button a swiped row reveals, and the glyph on it.
    public static let destructiveSwipe = WatchRGB(hex: 0xD9453B)
    public static let onDestructiveSwipe = WatchRGB(hex: 0xFFFFFF)
    /// The button that confirms a removal, and its label.
    public static let destructiveFill = WatchRGB(hex: 0x3A1A17)
    public static let destructiveText = WatchRGB(hex: 0xFF7A6E)

    /// What the same screen is drawn in while the wrist is down.
    public enum Dimmed {
        public static let title = WatchRGB(hex: 0x8C8579)
        public static let secondaryText = WatchRGB(hex: 0x6B6558)
        public static let progressTrack = WatchRGB(hex: 0x1A1815)
        public static let progressFill = WatchRGB(hex: 0x7A4F2A)
        /// A button reduced to its outline, and the label inside it.
        public static let ghostBorder = WatchRGB(hex: 0x3A352C)
        public static let ghostText = WatchRGB(hex: 0x7E7767)
    }
}

/// The Watch's sizes, in points, as the design intends them on a 46 mm screen.
///
/// Type sizes are the intent behind the system's own text styles, which is
/// what a screen uses so that larger text settings still apply; the rest are
/// the numbers a layout is built from.
public enum WatchMetrics {
    /// The title bar's text, semibold.
    public static let titleBarText: Double = 14
    /// A heading, semibold.
    public static let headingText: Double = 17
    public static let bodyText: Double = 15
    public static let captionText: Double = 13
    /// A full-width pill button's height, where the system's own minimum is
    /// not taller.
    public static let pillHeight: Double = 36
    /// From the edge of the screen to the content.
    public static let edgePadding: Double = 13
    /// The border of a selected or highlighted card.
    public static let selectedBorderWidth: Double = 2
}
