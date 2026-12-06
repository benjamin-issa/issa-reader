import Foundation
import Testing

@testable import IssaWatchCore

@Suite("The Watch's colours")
struct WatchColorsTests {
    @Test("six hexadecimal digits become three components, and come back")
    func hexRoundTrips() {
        let accent = WatchRGB(hex: 0xE2853A)
        #expect(accent.red == 226.0 / 255)
        #expect(accent.green == 133.0 / 255)
        #expect(accent.blue == 58.0 / 255)
        for hex: UInt32 in [0x000000, 0xFFFFFF, 0xE2853A, 0x1A1208, 0x010203, 0xFEFDFC] {
            #expect(WatchRGB(hex: hex).hex == hex)
        }
    }

    @Test("digits above the low 24 bits are ignored")
    func alphaIsIgnored() {
        #expect(WatchRGB(hex: 0xFFE2_853A) == WatchRGB(hex: 0xE2853A))
    }

    /// The table in the design's colour reference, restated. A colour changed
    /// by accident in one place would otherwise only show on a contact sheet.
    @Test("each role is the colour the design names")
    func theDesignTable() {
        #expect(WatchColors.screen.hex == 0x000000)
        #expect(WatchColors.card.hex == 0x1F1C18)
        #expect(WatchColors.control.hex == 0x2B2824)
        #expect(WatchColors.selectedFill.hex == 0x241A10)
        #expect(WatchColors.selectedBorder.hex == 0xE2853A)
        #expect(WatchColors.accent.hex == 0xE2853A)
        #expect(WatchColors.onAccent.hex == 0x1A1208)
        #expect(WatchColors.secondaryText.hex == 0xA39B8A)
        #expect(WatchColors.progressTrack.hex == 0x2B2824)
        #expect(WatchColors.progressFill.hex == 0xE2853A)
        #expect(WatchColors.destructiveSwipe.hex == 0xD9453B)
        #expect(WatchColors.onDestructiveSwipe.hex == 0xFFFFFF)
        #expect(WatchColors.destructiveFill.hex == 0x3A1A17)
        #expect(WatchColors.destructiveText.hex == 0xFF7A6E)
        #expect(WatchColors.toggleOn.hex == 0xE2853A)
        #expect(WatchColors.Dimmed.title.hex == 0x8C8579)
        #expect(WatchColors.Dimmed.secondaryText.hex == 0x6B6558)
        #expect(WatchColors.Dimmed.progressTrack.hex == 0x1A1815)
        #expect(WatchColors.Dimmed.progressFill.hex == 0x7A4F2A)
        #expect(WatchColors.Dimmed.ghostBorder.hex == 0x3A352C)
        #expect(WatchColors.Dimmed.ghostText.hex == 0x7E7767)
    }
}
