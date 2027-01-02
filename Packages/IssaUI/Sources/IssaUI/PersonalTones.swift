import SwiftUI

/// How one of Storyteller's read-along grades is drawn: the letter, the circle
/// it stands on, and the line round that.
///
/// Its own colours, as the website has them, so the same book looks the same in
/// both. The letter says the grade; the colour only helps.
public struct GradeTone: Sendable, Hashable {
    public let ink: ColorPair
    public let fill: ColorPair
    public let line: ColorPair
}

public extension Palette {
    /// A grade by its letter, and nil for one this version has not heard of.
    static func grade(_ letter: String) -> GradeTone? { grades[letter] }

    static let grades: [String: GradeTone] = [
        "S": .init(ink: .init(light: 0x007ACB, dark: 0x4DACF6), fill: .init(light: 0xDFF1FF, dark: 0x172B3B),
                   line: .init(light: 0xA5D0F6, dark: 0x244B6B)),
        "A": .init(ink: .init(light: 0x31983D, dark: 0x68C36D), fill: .init(light: 0xDFF6DE, dark: 0x1A2F1B),
                   line: .init(light: 0xAAD9AB, dark: 0x29532B)),
        "B": .init(ink: .init(light: 0xBF9100, dark: 0xE6B731), fill: .init(light: 0xFEEFCB, dark: 0x382C0C),
                   line: .init(light: 0xECCE83, dark: 0x614900)),
        "C": .init(ink: .init(light: 0xE46A00, dark: 0xFF8D39), fill: .init(light: 0xFFE9D5, dark: 0x412615),
                   line: .init(light: 0xFFBF94, dark: 0x733D18)),
        "D": .init(ink: .init(light: 0xD7352D, dark: 0xFD7466), fill: .init(light: 0xFFE6E2, dark: 0x41211D),
                   line: .init(light: 0xFEBAB1, dark: 0x773730)),
        "F": .init(ink: .init(light: 0x9B0C28, dark: 0xE75F66), fill: .init(light: 0xFFE3E1, dark: 0x3B1C1C),
                   line: .init(light: 0xF2A7A6, dark: 0x703133)),
    ]
}

/// A shelf's own colour, chosen on Storyteller's website from every colour there
/// is, and the mark drawn on it.
public struct ShelfTint: Sendable, Hashable {
    public let fill: UInt32

    /// Nil for a shelf with no colour, or one that cannot be read.
    public init?(_ text: String?) {
        guard var text = text?.trimmingCharacters(in: .whitespaces) else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        fill = value
    }

    /// White or black, whichever can be told from it. One of the two is
    /// always 4.5:1 or better.
    public var ink: UInt32 {
        ColorPair.contrast(fill, 0xFFFFFF) >= ColorPair.contrast(fill, Self.dark) ? 0xFFFFFF : Self.dark
    }

    private static let dark: UInt32 = 0x000000
}
