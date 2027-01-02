import Testing

@testable import IssaUI

@Suite("Grades and shelf colours")
struct PersonalTonesTests {
    @Test("every grade Storyteller gives has its colours")
    func grades() {
        #expect(Set(Palette.grades.keys) == ["S", "A", "B", "C", "D", "F"])
        #expect(Palette.grade("E") == nil)
        #expect(Palette.grade("A")?.ink == ColorPair(light: 0x31983D, dark: 0x68C36D))
    }

    /// 3:1, what a large letter needs, is not reached by all of Storyteller's
    /// own. They are kept, and the letter is never the only way to tell: the
    /// words beside it say the same.
    @Test("in the dark a grade's letter can be read on its circle", arguments: ["S", "A", "B", "C", "D", "F"])
    func contrast(letter: String) throws {
        let tone = try #require(Palette.grade(letter))
        #expect(ColorPair.contrast(tone.ink.dark, tone.fill.dark) >= 4.5)
    }

    @Test("a shelf's mark can be told from any colour there is")
    func ink() throws {
        for red in stride(from: 0, through: 255, by: 15) {
            for green in stride(from: 0, through: 255, by: 15) {
                for blue in stride(from: 0, through: 255, by: 15) {
                    let hex = String((1 << 24) + (red << 16) + (green << 8) + blue, radix: 16).dropFirst()
                    let tint = try #require(ShelfTint("#\(hex)"))
                    #expect(ColorPair.contrast(tint.fill, tint.ink) >= 4.5, "#\(hex)")
                }
            }
        }
    }

    @Test("a colour as the server writes it, and what is not one")
    func reads() {
        #expect(ShelfTint("#31983D")?.fill == 0x31983D)
        #expect(ShelfTint("31983d")?.fill == 0x31983D)
        #expect(ShelfTint("#fa0")?.fill == 0xFFAA00)
        #expect(ShelfTint("#FFFFFF")?.ink != 0xFFFFFF)
        for text in [nil, "", "red", "#12345", "rgb(1,2,3)", "+12345"] { #expect(ShelfTint(text) == nil, "\(text ?? "nil")") }
    }
}
