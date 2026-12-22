import Foundation
import SwiftUI
import Testing

@testable import IssaUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The palette adapts to the system. The reading themes deliberately do not.
///
/// These two facts are in tension, and the app got them the wrong way round
/// once already: making `Palette` adaptive silently dragged `ReaderTheme.paper`
/// and `.sepia` along with it, because they were defined in terms of palette
/// tokens. In Dark Mode all four themes then rendered as two, and the reader
/// could not ask for a light page.
@Suite("Palette")
struct PaletteTests {
    /// Resolves a colour the way the screen would, under a chosen appearance.
    static func srgb(_ color: Color, dark: Bool) -> (Double, Double, Double) {
        #if canImport(UIKit)
        let resolved = UIColor(color)
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b))
        #elseif canImport(AppKit)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        var out = (0.0, 0.0, 0.0)
        appearance.performAsCurrentDrawingAppearance {
            let resolved = NSColor(color).usingColorSpace(.sRGB)!
            out = (Double(resolved.redComponent),
                   Double(resolved.greenComponent),
                   Double(resolved.blueComponent))
        }
        return out
        #endif
    }

    /// Rough luminance, only ever used to ask "is this light or dark?".
    static func luminance(_ color: Color, dark: Bool) -> Double {
        let (r, g, b) = srgb(color, dark: dark)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    @Test("a reading theme is the same colour whatever the system is doing",
          arguments: ReaderTheme.allCases)
    func themesIgnoreAppearance(_ theme: ReaderTheme) {
        for (name, color) in [("background", theme.background), ("text", theme.text),
                              ("highlight", theme.highlight), ("link", theme.link)] {
            let light = Self.srgb(color, dark: false)
            let dark = Self.srgb(color, dark: true)
            #expect(light == dark, "\(theme).\(name) followed the system appearance")
        }
    }

    /// The failure this is really guarding against: a light theme that has gone
    /// dark reads as white-on-white in the renderer, which draws nothing at all.
    @Test("the light themes stay light and the dark ones stay dark",
          arguments: [true, false])
    func themesKeepTheirPolarity(_ dark: Bool) {
        for theme in ReaderTheme.allCases {
            let background = Self.luminance(theme.background, dark: dark)
            let text = Self.luminance(theme.text, dark: dark)
            if theme.isDark {
                #expect(background < 0.3, "\(theme) should have a dark page")
                #expect(text > background, "\(theme) needs light text on its dark page")
            } else {
                #expect(background > 0.7, "\(theme) should have a light page")
                #expect(text < background, "\(theme) needs dark text on its light page")
            }
        }
    }

    /// A link is words, so it is held to what words are held to, on its own page.
    @Test("a link in the book can be read on every page", arguments: ReaderTheme.allCases)
    func linksAreLegible(_ theme: ReaderTheme) {
        let ratio = ColorPair.contrast(theme.linkHex, Self.hex(theme.background, dark: false))
        #expect(ratio >= 4.5, "\(theme): \(ratio)")
        #expect(theme.linkHex != Self.hex(theme.text, dark: false))
    }

    /// The other half: the app's own chrome *must* follow the system, which is
    /// what the reading themes must not do.
    @Test("the palette does follow the system")
    func paletteAdapts() {
        #expect(Self.luminance(Palette.paper, dark: false) > 0.7)
        #expect(Self.luminance(Palette.paper, dark: true) < 0.3)
        #expect(Self.luminance(Palette.ink, dark: false) < 0.3)
        #expect(Self.luminance(Palette.ink, dark: true) > 0.7)
    }

    /// A palette colour as the number a contrast is measured from.
    static func hex(_ color: Color, dark: Bool) -> UInt32 {
        let (r, g, b) = srgb(color, dark: dark)
        func channel(_ value: Double) -> UInt32 { UInt32((value * 255).rounded()) }
        return channel(r) << 16 | channel(g) << 8 | channel(b)
    }

    /// The tokens the sign-in screen and the screens after it were given in
    /// 1.11.0, each held to what it was chosen for: 4.5:1 for anything read
    /// as a sentence, 3:1 for the edge of a control. Colour is the one thing
    /// no layout test can see.
    @Test("the sign-in screen's inks can be read on its grounds, light and dark",
          arguments: [true, false])
    func signInContrast(_ dark: Bool) {
        let grounds = [Self.hex(Palette.paper, dark: dark), Self.hex(Palette.surface, dark: dark)]
        func value(_ pair: ColorPair) -> UInt32 { dark ? pair.dark : pair.light }
        for ground in grounds {
            #expect(ColorPair.contrast(value(Palette.inkCaption), ground) >= 4.5, "captions")
            #expect(ColorPair.contrast(value(Palette.tangerineText), ground) >= 4.5, "the eyebrow and links")
            #expect(ColorPair.contrast(Self.hex(Palette.inkSecondary, dark: dark), ground) >= 4.5, "the sub-line")
            #expect(ColorPair.contrast(Self.hex(Palette.alert, dark: dark), ground) >= 4.5, "the warning")
            #expect(ColorPair.contrast(value(Palette.outline), ground) >= 3, "the outlined button's edge")
        }
        #expect(ColorPair.contrast(0xFFFFFF, value(Palette.tangerineButton)) >= 4.5, "the filled button's label")
        #expect(ColorPair.contrast(value(Palette.foundMark), value(Palette.foundBadge)) >= 4.5, "the found tick")
    }

    /// The design's own values, so a later edit to a pair cannot drift from
    /// the board without a test saying so.
    @Test("the light halves are the design's")
    func designValues() {
        #expect(Palette.inkCaption.light == 0x6E6657)
        #expect(Palette.outline.light == 0x8F8268)
        #expect(Palette.foundBadge.light == 0xDDE3C8)
        #expect(Palette.foundMark.light == 0x3E4A22)
        #expect(Palette.tangerineButton.light == 0x9A4E14)
        #expect(Self.hex(Palette.paper, dark: false) == 0xEFE8DC)
        #expect(Self.hex(Palette.surface, dark: false) == 0xFFFDF8)
        #expect(Self.hex(Palette.borderStrong, dark: false) == 0xD8CCB8)
        #expect(Self.hex(Palette.border, dark: false) == 0xE7DED0)
        #expect(Self.hex(Palette.alert, dark: false) == 0x7A2F2A)
    }
}
