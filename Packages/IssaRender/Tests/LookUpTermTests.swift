import Foundation
import Testing

@testable import IssaRender

/// What Look Up asks a dictionary for. Ported in `LookUpTermTest.kt`, case for
/// case.
///
/// The word is always found from the text itself, so each test says which
/// words were selected and which was pressed, and checks the range as well:
/// the page narrows its selection to that range, and a range one character out
/// marks the wrong letters.
@Suite("What Look Up looks up")
struct LookUpTermTests {
    private static let page = "Down the Rabbit-Hole. “Curiouser and curiouser!” cried Alice’s sister. The end."

    /// The range of some words in a chapter.
    private func range(of words: String, in chapter: String) -> NSRange {
        (chapter as NSString).range(of: words)
    }

    /// Looks up with the whole of `selected` selected and the first character
    /// of `pressed` under the finger, both found in the chapter.
    private func term(_ selected: String, pressed: String? = nil, in chapter: String = page) -> LookUpTerm? {
        LookUpTerm(
            in: chapter, selection: range(of: selected, in: chapter),
            pressed: pressed.map { range(of: $0, in: chapter).location },
        )
    }

    private func texts(_ term: LookUpTerm?) -> [String]? { term?.candidates.map(\.text) }

    /// What the candidate's range covers in the chapter.
    private func covered(_ candidate: LookUpTerm.Candidate?, in chapter: String = page) -> String? {
        candidate.map { (chapter as NSString).substring(with: $0.range) }
    }

    // MARK: - The pressed word

    @Test("a word in the middle of a sentence")
    func middleWord() {
        let term = term("“Curiouser and curiouser!” cried Alice’s sister.", pressed: "cried")
        #expect(texts(term) == ["cried"])
        #expect(covered(term?.candidates.first) == "cried")
    }

    @Test("the last word of a sentence, without its full stop")
    func lastWord() {
        let term = term("“Curiouser and curiouser!” cried Alice’s sister.", pressed: "sister")
        #expect(texts(term) == ["sister"])
        #expect(covered(term?.candidates.first) == "sister")
    }

    @Test("the first word, without its opening quotation mark")
    func firstWord() {
        let term = term("“Curiouser and curiouser!” cried Alice’s sister.", pressed: "“Curiouser")
        #expect(texts(term) == ["Curiouser"])
        #expect(covered(term?.candidates.first) == "Curiouser")
    }

    @Test("a press on the last letter of a word is a press on the word")
    func lastLetter() {
        let chapter = Self.page
        let cried = range(of: "cried", in: chapter)
        let term = LookUpTerm(
            in: chapter, selection: range(of: "“Curiouser and curiouser!” cried Alice’s sister.", in: chapter),
            pressed: NSMaxRange(cried) - 1)
        #expect(texts(term) == ["cried"])
    }

    @Test("a press on the space after a word is a press on the word")
    func spaceAfterAWord() {
        let term = term("“Curiouser and curiouser!” cried Alice’s sister.", pressed: " Alice")
        #expect(texts(term) == ["cried"])
    }

    @Test("a press on the full stop is a press on the last word")
    func fullStop() {
        let chapter = Self.page
        let sentence = range(of: "“Curiouser and curiouser!” cried Alice’s sister.", in: chapter)
        let term = LookUpTerm(in: chapter, selection: sentence, pressed: NSMaxRange(sentence) - 1)
        #expect(texts(term) == ["sister"])
    }

    @Test("a hyphenated word is one word")
    func hyphenated() {
        let term = term("Down the Rabbit-Hole.", pressed: "Hole")
        #expect(texts(term)?.last == "Rabbit-Hole")
        #expect(covered(term?.unanswered) == "Rabbit-Hole")
    }

    @Test("Unicode's own hyphens are looked up as a hyphen")
    func unicodeHyphens() {
        let chapter = "the well\u{2010}known and the well\u{2011}worn paths of home"
        #expect(texts(term(chapter, pressed: "known", in: chapter)) == ["well-known"])
        #expect(texts(term(chapter, pressed: "worn", in: chapter)) == ["well-worn"])
    }

    @Test("a dash joins nothing, printed or typed", arguments: ["—", " – ", "--", "---"])
    func dashes(dash: String) {
        let chapter = "they went home\(dash)and then came all the way back"
        #expect(texts(term(chapter, pressed: "home", in: chapter)) == ["home"])
        #expect(texts(term(chapter, pressed: "and", in: chapter)) == ["and"])
    }

    @Test("a hyphen at the edge of a word goes, and one inside it stays")
    func edgeHyphens() {
        let chapter = "both the pre- and the post-war years of the -ing form"
        #expect(texts(term(chapter, pressed: "pre", in: chapter)) == ["pre"])
        #expect(texts(term(chapter, pressed: "war", in: chapter)) == ["post-war"])
        #expect(texts(term(chapter, pressed: "ing", in: chapter)) == ["ing"])
    }

    // MARK: - Possessives

    @Test("a possessive is tried whole, and then without it", arguments: ["Alice’s", "Alice's", "ALICE’S"])
    func possessive(written: String) {
        let chapter = "It was \(written) sister who read the book on the bank."
        let term = term(chapter, pressed: written, in: chapter)
        let base = String(written.dropLast(2))
        #expect(texts(term) == [written, base])
        #expect(term?.candidates.map { covered($0, in: chapter) } == [written, base])
        #expect(term?.unanswered.text == base)
    }

    @Test("a trailing apostrophe is tried, and then without it", arguments: ["Dickens’", "Dickens'", "goin’"])
    func trailingApostrophe(written: String) {
        let chapter = "It was \(written) habit to walk by night through London."
        let term = term(chapter, pressed: written, in: chapter)
        #expect(texts(term) == [written, String(written.dropLast())])
        #expect(covered(term?.unanswered, in: chapter) == String(written.dropLast()))
    }

    @Test("n’t is no possessive", arguments: ["don’t", "can't", "WON’T"])
    func negatives(written: String) {
        let chapter = "You \(written) say so, the Hatter remarked at once."
        let term = term(chapter, pressed: written, in: chapter)
        #expect(texts(term) == [written])
        #expect(term?.unanswered.text == written)
    }

    @Test("a word that only ends in s keeps it")
    func plainPlural() {
        let chapter = "All the cards rose up into the air at once."
        #expect(texts(term(chapter, pressed: "cards", in: chapter)) == ["cards"])
    }

    // MARK: - An apostrophe before a word

    @Test("a word that begins with an apostrophe is tried with it first", arguments: ["’em", "'em", "’Tis", "’cause", "’twill", "’prentice"])
    func leadingApostrophe(written: String) {
        // Pressed in the middle of the sentence and as its last word.
        for chapter in ["Tell \(written) all to sit down at once.", "The Hatter said \(written)."] {
            let term = term(chapter, pressed: written, in: chapter)
            let plain = String(written.dropFirst())
            #expect(texts(term) == [written, plain])
            #expect(term?.candidates.map { covered($0, in: chapter) } == [written, plain])
            #expect(term?.unanswered.text == plain)
            #expect(term?.chosen { $0 == written }.text == written)
            #expect(term?.chosen { $0 == plain }.text == plain)
        }
    }

    @Test("an apostrophe at each end, and a possessive, are both tried")
    func leadingApostropheAndEnding() {
        let chapter = "It was the ’prentice’s own work, and rock ’n’ roll besides."
        #expect(texts(term(chapter, pressed: "prentice", in: chapter)) == ["’prentice’s", "’prentice", "prentice’s", "prentice"])
        #expect(texts(term(chapter, pressed: "n’", in: chapter)) == ["’n’", "’n", "n’", "n"])
        #expect(texts(term("rock ’n’ roll", pressed: "roll", in: chapter)) == ["rock ’n’ roll", "roll"])
    }

    @Test("a phrase that begins with an apostrophe is tried with it first")
    func leadingApostropheOfAPhrase() {
        let chapter = "’Twas brillig, and the slithy toves were out."
        let term = term("’Twas brillig", pressed: "Twas", in: chapter)
        #expect(texts(term) == ["’Twas brillig", "Twas brillig", "’Twas", "Twas"])
        #expect(term?.candidates.map { covered($0, in: chapter) } == ["’Twas brillig", "Twas brillig", "’Twas", "Twas"])
    }

    // MARK: - The number of a note

    @Test("the number of a note is not part of the word", arguments: ["1", "12", "¹", "¹²", "⁴"])
    func noteNumber(number: String) {
        for (chapter, word) in [("He kept forty lamps\(number) burning by night.", "lamps"), ("He was as dead as a dodo\(number).", "dodo")] {
            // The press lands on the word, or on the number itself.
            for pressed in [word, "\(word.last!)\(number)", number] {
                let term = term(chapter, pressed: pressed, in: chapter)
                #expect(texts(term) == [word + number, word])
                #expect(term?.candidates.map { covered($0, in: chapter) } == [word + number, word])
                #expect(term?.unanswered == term?.candidates.last)
            }
        }
    }

    @Test("a note after a possessive, a quotation or a phrase is taken off too")
    func noteNumberAndEndings() {
        let chapter = "The keeper’s2 ‘hearth’3 stood by forty lamps1 and the inn’s well-lit4 door."
        #expect(texts(term(chapter, pressed: "keeper", in: chapter)) == ["keeper’s2", "keeper’s", "keeper"])
        #expect(texts(term(chapter, pressed: "hearth", in: chapter)) == ["hearth’3", "hearth’", "hearth"])
        #expect(texts(term(chapter, pressed: "lit", in: chapter)) == ["well-lit4", "well-lit"])
        let phrase = term("forty lamps1", pressed: "lamps", in: chapter)
        #expect(texts(phrase) == ["forty lamps1", "forty lamps", "lamps1", "lamps"])
        #expect(phrase?.selected.text == "forty lamps")
    }

    @Test("digits that are part of the word stay", arguments: ["1st", "F16", "1865", "covid-19", "H2O", "24"])
    func digitsOfTheWord(written: String) {
        let chapter = "They wrote of \(written) in the letter that evening."
        #expect(texts(term(chapter, pressed: written, in: chapter)) == [written])
    }

    @Test("a word that ends in a digit is asked for whole first")
    func wordEndingInADigit() {
        let chapter = "They sent an mp3 of the song that evening."
        #expect(texts(term(chapter, pressed: "mp3", in: chapter)) == ["mp3", "mp"])
        #expect(texts(term("an mp3", pressed: "mp3", in: chapter)) == ["an mp3", "an mp", "mp3", "mp"])
    }

    // MARK: - Quotation marks

    @Test("quotation marks go, curly and straight", arguments: [("“", "”"), ("\"", "\""), ("‘", "’"), ("'", "'"), ("«", "»"), ("`", "'"), ("„", "“")])
    func quotationMarks(open: String, close: String) {
        let chapter = "She called it \(open)jam\(close) and would hear of no other word."
        let term = term(chapter, pressed: "jam", in: chapter)
        #expect(term?.unanswered.text == "jam")
        #expect(covered(term?.unanswered, in: chapter) == "jam")
        // A single closing mark could be the word's own apostrophe, so it is
        // tried, and so could a straight opening one; a double one could not.
        let tried = (open == "'" ? ["'jam'"] : []) + (["’", "'"].contains(close) ? ["jam\(close)"] : []) + ["jam"]
        #expect(texts(term) == tried)
    }

    @Test("a word in straight quotation marks is not taken for one that begins with an apostrophe")
    func straightlyQuoted() {
        let chapter = "She called it the 'cause' of all their trouble, and 'only a cat'."
        #expect(texts(term(chapter, pressed: "cause", in: chapter)) == ["'cause'", "cause'", "cause"])
        #expect(texts(term(chapter, pressed: "only", in: chapter)) == ["'only", "only"])
    }

    @Test("two single marks are a double one")
    func doubledSingleMarks() {
        let chapter = "She called it ‘‘jam’’ and would hear of no other word."
        #expect(texts(term(chapter, pressed: "jam", in: chapter)) == ["jam"])
    }

    // MARK: - What is written but not read

    @Test("a soft hyphen is not part of the word, and is part of its range")
    func softHyphen() {
        let chapter = "a most un\u{AD}com\u{AD}mon sort of tea-party in the garden"
        let term = term(chapter, pressed: "un", in: chapter)
        #expect(texts(term) == ["uncommon"])
        #expect(covered(term?.unanswered, in: chapter) == "un\u{AD}com\u{AD}mon")
    }

    @Test("a soft hyphen in a possessive does not hide it")
    func softHyphenInPossessive() {
        let chapter = "it was the gar\u{AD}dener’\u{AD}s own rose that they had painted"
        let term = term(chapter, pressed: "dener", in: chapter)
        #expect(texts(term) == ["gardener’s", "gardener"])
        #expect(covered(term?.unanswered, in: chapter) == "gar\u{AD}dener")
    }

    @Test("an accent written as its own character is composed")
    func composed() {
        let chapter = "they met at the cafe\u{301} by the river that evening"
        let term = term(chapter, pressed: "caf", in: chapter)
        #expect(term?.unanswered.text.unicodeScalars.map(\.value) == "caf\u{E9}".unicodeScalars.map(\.value))
        #expect(term?.unanswered.range.length == 5)
    }

    @Test("a picture in the text is not part of the word beside it")
    func besideAPicture() {
        let chapter = "\u{FFFC}Once upon a time there were three little sisters"
        #expect(texts(term(chapter, pressed: "Once", in: chapter)) == ["Once"])
    }

    @Test("offsets hold after a character outside the first plane")
    func afterAnEmoji() {
        let chapter = "The 😀 cat’s 𝒢rin remained some time after the rest"
        let term = term(chapter, pressed: "cat", in: chapter)
        #expect(texts(term) == ["cat’s", "cat"])
        #expect(term?.candidates.map { covered($0, in: chapter) } == ["cat’s", "cat"])
        #expect(covered(self.term(chapter, pressed: "rin", in: chapter)?.unanswered, in: chapter) == "𝒢rin")
    }

    // MARK: - Phrases

    @Test("three words or fewer are tried as a phrase before the pressed word")
    func phrase() {
        let chapter = "She had never tasted ice cream in all her life."
        let term = term("ice cream", pressed: "cream", in: chapter)
        #expect(texts(term) == ["ice cream", "cream"])
        #expect(term?.candidates.map { covered($0, in: chapter) } == ["ice cream", "cream"])
        #expect(term?.chosen { $0 == "ice cream" }.text == "ice cream")
        #expect(term?.chosen { $0 == "cream" }.text == "cream")
        #expect(term?.chosen { _ in false }.text == "cream")
    }

    @Test("a phrase the reader drew is what is shown when nothing has an entry")
    func drawnPhrase() {
        let chapter = "Elle voulait une pomme de terre, et rien d’autre."
        let drawn = term("pomme de terre", pressed: "pomme", in: chapter)
        #expect(drawn?.selected.text == "pomme de terre")
        #expect(covered(drawn?.selected, in: chapter) == "pomme de terre")
        #expect(drawn?.chosen(drawn: true) { _ in false }.text == "pomme de terre")
        #expect(drawn?.chosen(drawn: false) { _ in false }.text == "pomme")
        #expect(drawn?.chosen(drawn: true) { $0 == "pomme" }.text == "pomme")
        // Pressed on its last word, and on one in the middle.
        #expect(term("pomme de terre", pressed: "terre", in: chapter)?.selected.text == "pomme de terre")
        #expect(term("pomme de terre", pressed: "de", in: chapter)?.selected.text == "pomme de terre")
        // More than a phrase is never handed on whole, drawn or not.
        let long = term("voulait une pomme de terre", pressed: "pomme", in: chapter)
        #expect(long?.chosen(drawn: true) { _ in false }.text == "pomme")
    }

    @Test("a phrase's possessive is tried without it, before the word")
    func phrasePossessive() {
        let chapter = "It was the March Hare’s house, by the look of it."
        let term = term("March Hare’s", pressed: "March", in: chapter)
        #expect(texts(term) == ["March Hare’s", "March Hare", "March"])
    }

    @Test("four words are not a phrase")
    func fourWords() {
        let chapter = "She had never tasted ice cream in all her life."
        #expect(texts(term("tasted ice cream in", pressed: "cream", in: chapter)) == ["cream"])
        #expect(texts(term("tasted ice cream", pressed: "cream", in: chapter)) == ["tasted ice cream", "cream"])
    }

    @Test("however the space between them is written, a phrase has one")
    func phraseSpaces() {
        let chapter = "She had never tasted ice\u{A0} cream in all her life."
        let term = term("ice\u{A0} cream", pressed: "ice", in: chapter)
        #expect(texts(term) == ["ice cream", "ice"])
        #expect(term?.candidates.first?.range.length == 10)
    }

    @Test("words with a comma, a full stop or a paragraph between them are not a phrase", arguments: [", ", ". ", "\n", "—", "” “"])
    func notAPhrase(between: String) {
        let chapter = "She asked for ice\(between)cream was not to be had."
        #expect(texts(term("ice\(between)cream", pressed: "cream", in: chapter)) == ["cream"])
        #expect(term("ice\(between)cream", in: chapter) == nil)
    }

    @Test("one selected word is asked for once")
    func oneWord() {
        #expect(texts(term("cried", pressed: "cried")) == ["cried"])
    }

    // MARK: - Nothing pressed

    @Test("a Find hit of three words or fewer is looked up as it is")
    func noPressedCharacter() {
        let term = term("Alice’s sister")
        #expect(texts(term) == ["Alice’s sister"])
        #expect(term?.unanswered.text == "Alice’s sister")
    }

    @Test("more than three words with none pressed is nothing to look up")
    func longAndNotPressed() {
        #expect(term("Curiouser and curiouser!” cried") == nil)
        #expect(term("Down the Rabbit-Hole")?.unanswered.text == "Down the Rabbit-Hole")
    }

    @Test("a character outside the selection is not one that was pressed")
    func pressedElsewhere() {
        #expect(term("“Curiouser and curiouser!” cried Alice’s sister.", pressed: "Down") == nil)
        #expect(term("“Curiouser and curiouser!” cried Alice’s sister.", pressed: " The end") == nil)
    }

    // MARK: - Nothing to look up

    @Test("a selection with no words in it", arguments: ["—", "…", " ", "* * *", "’", "\u{FFFC}", "\u{AD}"])
    func noWords(selected: String) {
        let chapter = "one \(selected) two"
        let selection = NSRange(location: 4, length: (selected as NSString).length)
        #expect(LookUpTerm(in: chapter, selection: selection, pressed: 4) == nil)
        #expect(LookUpTerm(in: chapter, selection: selection, pressed: nil) == nil)
    }

    @Test("a selection that is not in the chapter")
    func outOfBounds() {
        for selection in [
            NSRange(location: 0, length: 0), NSRange(location: 2, length: 9), NSRange(location: 9, length: 1),
            NSRange(location: -1, length: 2), NSRange(location: NSNotFound, length: 1),
        ] {
            #expect(LookUpTerm(in: "Alice", selection: selection, pressed: 2) == nil)
        }
        #expect(LookUpTerm(in: "", selection: NSRange(location: 0, length: 0), pressed: 0) == nil)
    }

    // MARK: - Never a sentence

    @Test("whatever is pressed in a sentence, one word is all that leaves")
    func neverASentence() {
        let chapter = "“I can’t explain myself, I’m afraid, sir,” said Alice, “because I’m not myself, you see.”"
        let all = NSRange(location: 0, length: (chapter as NSString).length)
        for pressed in 0..<all.length {
            let term = LookUpTerm(in: chapter, selection: all, pressed: pressed)
            #expect(term != nil)
            for candidate in term?.candidates ?? [] {
                #expect(!candidate.text.contains(" ") && candidate.text.count < 10, "\(pressed)")
            }
        }
    }

    @Test("a sentence with no spaces in it is not one word")
    func noSpaces() {
        let chapter = "吾輩は猫である。名前はまだ無い。"
        let sentence = range(of: "吾輩は猫である。", in: chapter)
        let cat = range(of: "猫", in: chapter).location
        let term = LookUpTerm(in: chapter, selection: sentence, pressed: cat)
        #expect(term.map { NSLocationInRange(cat, $0.unanswered.range) } == true)
        #expect(term.map { $0.unanswered.range.length < sentence.length - 1 } == true)
    }
}
