import Foundation

/// What Look Up asks a dictionary for, worked out from the text on the page.
///
/// A long press selects the whole sentence, because that is what a reader
/// quotes; a dictionary defines words. So the word that was pressed is what is
/// looked up, and a selection the reader has drawn down to three words or
/// fewer is tried as a phrase first: "ice cream" is not "ice". Nothing longer
/// ever leaves here. The answer goes to the system's dictionary, and on
/// Android to whichever app the reader picks, and a sentence of the book is
/// not theirs to have.
///
/// Pure, and ported to Kotlin with the same tests (`LookUpTerm.kt`).
public struct LookUpTerm: Equatable, Sendable {
    /// One thing to ask for, and the characters of the chapter it came from.
    public struct Candidate: Equatable, Sendable {
        /// The words as a dictionary spells them: no soft hyphens, one space
        /// between two words, composed accents.
        public let text: String
        /// Where they are in the chapter, for narrowing the selection to what
        /// was looked up. Longer than `text` where a soft hyphen was dropped.
        public let range: NSRange

        public init(text: String, range: NSRange) {
            self.text = text
            self.range = range
        }
    }

    /// What to try, in order: the phrase, then the word, each whole and then
    /// without its possessive. Never empty, and never the same text twice.
    public let candidates: [Candidate]

    /// What to show when no candidate has an entry: the pressed word, or the
    /// phrase where no word was pressed, in its plainest form. "Pemberley"
    /// rather than "Pemberley’s" is what the next dictionary along may know.
    public let unanswered: Candidate

    /// The longest selection that is tried as a phrase.
    public static let longestPhrase = 3

    /// - Parameters:
    ///   - chapter: the chapter's text, which `selection` and `pressed` are
    ///     offsets into. The chapter and not `ReaderModel.selectedText`: that
    ///     is trimmed, and no longer lines up with its own range.
    ///   - selection: the characters selected.
    ///   - pressed: the character under the finger. `nil` for a selection
    ///     nobody pressed, a Find hit or a passage Ask cited.
    /// - Returns: `nil` where there is no one thing to look up: more than
    ///   three words with none of them pressed, or no words at all.
    public init?(in chapter: String, selection: NSRange, pressed: Int?) {
        let whole = chapter as NSString
        guard selection.location >= 0, selection.length > 0,
              selection.length <= whole.length - selection.location else { return nil }
        let text = whole.substring(with: selection) as NSString
        let words = Self.words(in: text)
        let phrase = Self.phrase(of: words, in: text)
        let word = pressed.flatMap { Self.word(at: $0 - selection.location, of: words, length: text.length) }

        var found: [Candidate] = []
        for span in [phrase, word].compactMap(\.self) {
            for candidate in Self.candidates(for: span, in: text, startingAt: selection.location)
                where !found.contains(where: { $0.text == candidate.text }) {
                found.append(candidate)
            }
        }
        guard let span = word ?? phrase,
              let plainest = Self.candidates(for: span, in: text, startingAt: selection.location).last
        else { return nil }
        candidates = found
        unanswered = plainest
    }

    /// The first candidate a dictionary has an entry for, or `unanswered`.
    public func chosen(where hasEntry: (String) -> Bool) -> Candidate {
        candidates.first { hasEntry($0.text) } ?? unanswered
    }

    // MARK: - Words

    /// A word's characters, counted from the start of the selection.
    private struct Span: Equatable {
        var start: Int
        var end: Int
    }

    private enum Kind {
        /// Part of a word.
        case letter
        /// Part of a word between two letters, and punctuation at its edge.
        case apostrophe, hyphen
        /// Printed as nothing: a soft hyphen, a zero-width space.
        case unseen
        /// Between two words.
        case separator
    }

    private static func kind(of scalar: Unicode.Scalar) -> Kind {
        switch scalar.value {
        case 0x27, 0x2019: return .apostrophe
        // The hyphen, and Unicode's own hyphen and non-breaking hyphen.
        case 0x2D, 0x2010, 0x2011: return .hyphen
        case 0xAD, 0x200B, 0x2060, 0xFEFF: return .unseen
        default: break
        }
        if scalar.properties.isWhitespace { return .separator }
        switch scalar.properties.generalCategory {
        // Symbols with the punctuation: a grave accent standing alone is a
        // typewriter's quotation mark, and U+FFFC is a picture in the text.
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol, .control:
            return .separator
        default:
            return .letter
        }
    }

    private static func words(in text: NSString) -> [Span] {
        var found: [Span] = []
        var run: [(at: Int, length: Int, kind: Kind, scalar: Unicode.Scalar)] = []

        func close() {
            // Quotation marks and dashes round the word go. One apostrophe
            // after it stays for now: it may be the end of the word ("goin’")
            // or a closing quotation mark, and which is settled by trying both.
            while let first = run.first, first.kind != .letter { run.removeFirst() }
            var closing = run.endIndex
            while closing > run.startIndex, run[closing - 1].kind != .letter { closing -= 1 }
            let tail = run[closing...].filter { $0.kind != .unseen }
            let keepsApostrophe = tail.count == 1 && tail[tail.startIndex].kind == .apostrophe
            if let first = run.first, run.contains(where: { isWordlike($0.scalar) }) {
                let last = keepsApostrophe ? tail[tail.startIndex] : run[closing - 1]
                found.append(Span(start: first.at, end: last.at + last.length))
            }
            run.removeAll(keepingCapacity: true)
        }

        var at = 0
        for scalar in (text as String).unicodeScalars {
            let length = scalar.value > 0xFFFF ? 2 : 1
            let kind = kind(of: scalar)
            if kind == .separator {
                close()
            } else if kind == .hyphen, let last = run.last, last.kind == .hyphen {
                // Two hyphens are a typewriter's dash, and it joins nothing.
                close()
            } else {
                run.append((at, length, kind, scalar))
            }
            at += length
        }
        close()
        return found.flatMap { divided($0, in: text) }
    }

    /// Whether a character can be a word by itself, which an accent cannot.
    private static func isWordlike(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            true
        default:
            false
        }
    }

    /// The words inside a run of a script that writes none of the spaces
    /// between them, as the system divides it: a Japanese sentence is one run,
    /// and would otherwise be looked up whole.
    private static func divided(_ span: Span, in text: NSString) -> [Span] {
        let run = text.substring(with: NSRange(location: span.start, length: span.end - span.start))
        guard run.unicodeScalars.contains(where: writesNoSpaces) else { return [span] }
        var found: [Span] = []
        (run as NSString).enumerateSubstrings(
            in: NSRange(location: 0, length: (run as NSString).length),
            options: [.byWords, .substringNotRequired],
        ) { _, range, _, _ in
            found.append(Span(start: span.start + range.location, end: span.start + NSMaxRange(range)))
        }
        return found
    }

    /// Thai, Lao, Myanmar, Khmer, and the scripts of Chinese and Japanese.
    private static func writesNoSpaces(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF:
            true
        default:
            false
        }
    }

    /// The pressed word, or the nearest to where the finger came down: a press
    /// lands on the space or the comma after a word as easily as on it.
    private static func word(at index: Int, of words: [Span], length: Int) -> Span? {
        guard index >= 0, index < length else { return nil }
        func distance(_ span: Span) -> Int {
            index < span.start ? span.start - index : max(0, index - (span.end - 1))
        }
        // The first of two as near, which is the word before the space.
        return words.min { distance($0) < distance($1) }
    }

    /// The whole selection, where it is a phrase: three words or fewer with
    /// nothing but spaces between them. A comma, a full stop or a new
    /// paragraph means the words were only next to each other.
    private static func phrase(of words: [Span], in text: NSString) -> Span? {
        guard let first = words.first, let last = words.last, words.count <= longestPhrase else { return nil }
        for (word, next) in zip(words, words.dropFirst()) {
            let gap = text.substring(with: NSRange(location: word.end, length: next.start - word.end))
            guard gap.unicodeScalars.allSatisfy({ isSpace($0) || kind(of: $0) == .unseen }) else { return nil }
        }
        return Span(start: first.start, end: last.end)
    }

    /// A space that does not end a line or a paragraph.
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x09 || scalar.properties.generalCategory == .spaceSeparator
    }

    // MARK: - Candidates

    /// A span as it stands, and then without ’s, 's or a trailing apostrophe.
    /// "n’t" is no possessive: "don’t" is asked for as it is written.
    private static func candidates(for span: Span, in text: NSString, startingAt origin: Int) -> [Candidate] {
        let raw = text.substring(with: NSRange(location: span.start, length: span.end - span.start))
        var found = [Candidate(text: clean(raw), range: NSRange(location: origin + span.start, length: span.end - span.start))]
        if let kept = lengthWithoutPossessive(raw) {
            let base = (raw as NSString).substring(to: kept)
            found.append(Candidate(text: clean(base), range: NSRange(location: origin + span.start, length: kept)))
        }
        return found
    }

    /// How many UTF-16 units of a word are left without its possessive, or
    /// `nil` where it has none. Soft hyphens are stepped over: a book may have
    /// one anywhere in the ending.
    private static func lengthWithoutPossessive(_ raw: String) -> Int? {
        var rest = Array(raw.unicodeScalars)
        func dropUnseen() { while let last = rest.last, kind(of: last) == .unseen { rest.removeLast() } }
        dropUnseen()
        if rest.last == "s" || rest.last == "S" {
            rest.removeLast()
            dropUnseen()
        }
        guard let last = rest.last, kind(of: last) == .apostrophe else { return nil }
        rest.removeLast()
        dropUnseen()
        guard rest.contains(where: isWordlike) else { return nil }
        return rest.reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) }
    }

    private static func clean(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch kind(of: scalar) {
            case .unseen: continue
            case .hyphen: out.append("-")
            case .separator: if out.last != " " { out.append(" ") }
            case .letter, .apostrophe: out.append(scalar)
            }
        }
        return String(out).precomposedStringWithCanonicalMapping
    }
}
