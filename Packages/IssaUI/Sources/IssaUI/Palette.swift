import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The Issa Reader palette, taken from the design canvas.
///
/// Warm paper rather than stock system grey, so these are literal values rather
/// than semantic system colours — and every one of them is a light/dark pair.
///
/// It used to be light only. The dark halves existed but nothing referenced
/// them, so in Dark Mode the app painted its cream ground while the controls
/// that carry no explicit colour — a `Section` header, a `LabeledContent`
/// label, a `Toggle`'s title — resolved to the system's white label and
/// vanished. Making the tokens adaptive fixes both halves at once: the explicit
/// call sites follow, and the system-coloured ones become correct because their
/// background is finally dark.
public enum Palette {
    // Ground and surfaces
    public static let paper = Color(light: 0xEFE8DC, dark: 0x17150F)
    public static let surface = Color(light: 0xFFFDF8, dark: 0x1C1915)
    public static let surfaceRaised = Color(light: 0xF6F1E9, dark: 0x26302F)
    public static let border = Color(light: 0xE7DED0, dark: 0x3A342A)
    public static let borderStrong = Color(light: 0xD8CCB8, dark: 0x4A4133)

    // Ink
    public static let ink = Color(light: 0x221F1A, dark: 0xF4EFE3)
    public static let inkSecondary = Color(light: 0x5F584C, dark: 0xC9BEAC)
    public static let inkTertiary = Color(light: 0x8A8172, dark: 0x9A9080)
    public static let inkQuaternary = Color(light: 0xA89E8D, dark: 0x7A7263)

    // Accents. Lifted in the dark so they keep their contrast against a near
    // black ground rather than sinking into it.
    public static let tangerine = Color(light: 0xE2853A, dark: 0xEE9B57)
    public static let tangerinePressed = Color(light: 0xC26A25, dark: 0xF0AC74)
    public static let moss = Color(light: 0x7C8A5A, dark: 0x9DAE74)
    public static let slate = Color(light: 0x2F3A3F, dark: 0x8FA6B0)
    /// Something went wrong, or is missing. Was copy-pasted as a literal in
    /// five places before it had a name.
    public static let alert = Color(light: 0x7A2F2A, dark: 0xE08C84)

    /// Tangerine dark enough to be read as text: a link, a text button, the
    /// fill behind a primary button's white label. `tangerine` itself is
    /// 2.7:1 on the paper and is kept for fills and switches.
    public static let tangerineText = ColorPair(light: 0x9A4E14, dark: 0xF0AC74)
    /// The fill behind a primary button's white label: 6:1 in both modes.
    public static let tangerineButton = ColorPair(light: 0x9A4E14, dark: 0x9A4E14)

    /// Captions, helper lines and small-caps labels on the sign-in screen and
    /// the screens it leads to: 4.6:1 on the paper, where `inkTertiary` is
    /// 3.2:1 and was never meant for a sentence.
    public static let inkCaption = ColorPair(light: 0x6E6657, dark: 0xA89F8E)
    /// The border of an outlined button: strong enough to read as a control
    /// beside the filled one, which the card border is not.
    public static let outline = ColorPair(light: 0x8F8268, dark: 0x8A806E)
    /// The badge that says a catalog was found: its fill, and the tick on it.
    public static let foundBadge = ColorPair(light: 0xDDE3C8, dark: 0x2A3522)
    public static let foundMark = ColorPair(light: 0x3E4A22, dark: 0xC2D3A0)

    /// The tints of the band that says where a question goes, from the Ask
    /// AI settings design. Kept as numbers so a test can hold every ink to
    /// 4.5:1 against its fill, in both modes.
    public enum Band {
        /// Nothing leaves the device.
        public static let device = BandTone(
            fill: ColorPair(light: 0xEAF0E0, dark: 0x1E2618),
            ink: ColorPair(light: 0x3D4824, dark: 0xC2D3A0),
            badge: ColorPair(light: 0xE3EAD6, dark: 0x2A3522),
        )
        /// Sent to Apple.
        public static let apple = BandTone(
            fill: ColorPair(light: 0xE6ECEF, dark: 0x1C2529),
            ink: ColorPair(light: 0x263238, dark: 0xB6CAD3),
            badge: ColorPair(light: 0xDEE5E8, dark: 0x26333A),
        )
        /// Sent to a company under the reader's own account.
        public static let provider = BandTone(
            fill: ColorPair(light: 0xFBEEE2, dark: 0x2C2017),
            ink: ColorPair(light: 0x7A3B0B, dark: 0xF2B98A),
            badge: ColorPair(light: 0xF8E1CC, dark: 0x3B2A1B),
        )
        /// Cannot answer here.
        public static let warning = BandTone(
            fill: ColorPair(light: 0xF6E7E1, dark: 0x2E1C19),
            ink: ColorPair(light: 0x8C2F27, dark: 0xF0A49C),
            badge: ColorPair(light: 0xF6E7E1, dark: 0x2E1C19),
        )
        /// Neither: the search model's circle.
        public static let neutral = BandTone(
            fill: ColorPair(light: 0xF6F1E9, dark: 0x26302F),
            ink: ColorPair(light: 0x5F584C, dark: 0xC9BEAC),
            badge: ColorPair(light: 0xEDE6DA, dark: 0x2B2721),
        )
    }
}

/// A light/dark pair kept as its two 0xRRGGBB numbers, for a colour whose
/// contrast a test has to be able to measure.
public struct ColorPair: Sendable, Hashable {
    public let light: UInt32
    public let dark: UInt32

    public init(light: UInt32, dark: UInt32) {
        self.light = light
        self.dark = dark
    }

    public var color: Color { Color(light: light, dark: dark) }

    /// WCAG contrast between two sRGB values, 1 to 21.
    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let value = Double((hex >> shift) & 0xFF) / 255
                return value <= 0.039_28 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

/// One of the band's tints: its fill, the ink drawn on it, and the circle
/// behind a card's icon.
public struct BandTone: Sendable, Hashable {
    public let fill: ColorPair
    public let ink: ColorPair
    public let badge: ColorPair

    public init(fill: ColorPair, ink: ColorPair, badge: ColorPair) {
        self.fill = fill
        self.ink = ink
        self.badge = badge
    }
}

/// Reading themes offered in the reader, from the design's "Page theme" control.
public enum ReaderTheme: String, CaseIterable, Sendable, Codable {
    case paper
    case sepia
    case night
    case slate

    // Fixed values, deliberately not `Palette` tokens. The page's appearance is
    // the reader's own choice: someone who picks Paper while the system is in
    // Dark Mode has asked for a light page, and should get one. Drawing these
    // from the adaptive palette made Paper and Sepia turn dark with the system,
    // so the four themes collapsed to two and the picker offered a choice that
    // did nothing.
    public var background: Color {
        switch self {
        case .paper: Color(hex: 0xFFFDF8)
        case .sepia: Color(hex: 0xF4EFE3)
        case .night: Color(hex: 0x17150F)
        case .slate: Color(hex: 0x1C2422)
        }
    }

    public var text: Color {
        switch self {
        case .paper, .sepia: Color(hex: 0x221F1A)
        case .night: Color(hex: 0xE0D6C6)
        case .slate: Color(hex: 0x9FB3AF)
        }
    }

    /// Quieter inks, for the reader's own furniture.
    ///
    /// The progress readout, the controls and the messages shown while a book
    /// is opening are all drawn *on the page*, so they take their colour from
    /// the page. A `Palette` token there is white on cream for anyone reading
    /// `paper` in Dark Mode — the same failure as the themes themselves, one
    /// layer up.
    public var textSecondary: Color { text.opacity(0.75) }
    public var textTertiary: Color { text.opacity(0.55) }

    /// The accent for anything interactive drawn on the page.
    public var accent: Color {
        switch self {
        case .paper, .sepia: Color(hex: 0xE2853A)
        case .night, .slate: Color(hex: 0xEE9B57)
        }
    }

    /// The ink of a link in the book's own text: `Palette.tangerineText`, taken
    /// for the page's colour and not the system's.
    ///
    /// `accent` is for a button. It is 2.7:1 on paper, and these are words the
    /// reader has to be able to read: at least 5:1 on every page.
    public var link: Color { Color(hex: linkHex) }

    /// The number behind `link`, so a test can measure its contrast.
    public var linkHex: UInt32 { isDark ? Palette.tangerineText.dark : Palette.tangerineText.light }

    /// Fill behind the currently-narrated sentence, when the reader has not
    /// chosen a highlighter of their own.
    ///
    /// Stated as "the default preset at this ground's alpha" rather than as
    /// its own literal, so the swatch the picker draws first and the colour an
    /// untouched page paints are the same value by construction. Written out
    /// per theme they drifted the moment either table was edited.
    public var highlight: Color {
        Color(hex: defaultHighlighter.hex, opacity: highlightAlpha)
    }

    /// Fill behind selected text.
    public var selection: Color { accent.opacity(0.28) }

    public var isDark: Bool { self == .night || self == .slate }

    /// The name to put under the swatch. Written out rather than derived from
    /// `rawValue`, so the label is a translatable string and not an
    /// implementation detail of the case name.
    public var title: String {
        switch self {
        case .paper: "Paper"
        case .sepia: "Sepia"
        case .night: "Night"
        case .slate: "Slate"
        }
    }
}

public extension Color {
    /// A light/dark pair, resolved by the view's own appearance.
    ///
    /// Built on the platform colour rather than SwiftUI's asset-catalogue
    /// colours because the palette is code, not a catalogue — and because this
    /// keeps every call site written as `Palette.ink`, so making the app
    /// adaptive changed no view.
    init(light: UInt32, dark: UInt32) {
        #if canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(hex: dark) : UIColor(hex: light)
        })
        #elseif canImport(AppKit)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(hex: dark) : NSColor(hex: light)
        })
        #else
        self.init(hex: light)
        #endif
    }

    /// 0xRRGGBB literal, which is how the design canvas expresses every color.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity,
        )
    }

    /// A "#RRGGBB" string, which is how the server states a source's colour.
    ///
    /// Fails rather than defaulting to black: a colour that could not be read is
    /// better replaced by a palette token at the call site than drawn wrong.
    init?(hex string: String?) {
        guard var text = string?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(hex: value)
    }
}

#if canImport(UIKit)
extension UIColor {
    /// The same 0xRRGGBB literal the canvas uses.
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1,
        )
    }
}
#elseif canImport(AppKit)
extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1,
        )
    }
}
#endif
