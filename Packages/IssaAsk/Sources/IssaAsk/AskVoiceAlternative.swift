import Foundation

/// A single non-destructive 1-tap `"Did you mean <Name>?"` chip sourced solely
/// from Apple Speech's own runner-up `alternatives` intersected with the book's
/// spoiler-bounded already-read names.
///
/// Zero hand-coded phonetic/grammar rule towers and zero silent auto-rewrites:
/// Apple's recognizer did the acoustic matching; we only check membership
/// against names the reader has already met.
public struct AskVoiceAlternative: Equatable, Hashable, Sendable {
    public struct Segment: Equatable, Hashable, Sendable {
        public let text: String
        public let alternatives: [String]

        public init(text: String, alternatives: [String]) {
            self.text = text
            self.alternatives = alternatives
        }
    }

    public let original: String
    public let replacement: String
    public let matchUTF16Range: Range<Int>

    public init(original: String, replacement: String, matchUTF16Range: Range<Int>) {
        self.original = original
        self.replacement = replacement
        self.matchUTF16Range = matchUTF16Range
    }

    /// Applies this single chip cleanly to `text` without touching any other
    /// occurrence in the sentence.
    public func applied(to text: String) -> String {
        guard matchUTF16Range.lowerBound >= 0,
              matchUTF16Range.upperBound <= text.utf16.count,
              let swiftRange = Range(
                  NSRange(location: matchUTF16Range.lowerBound, length: matchUTF16Range.count),
                  in: text,
              ),
              String(text[swiftRange]) == original
        else { return text }
        var updated = text
        updated.replaceSubrange(swiftRange, with: replacement)
        return updated
    }

    /// Extracts up to `limit` chips by aligning each finalized segment's Apple
    /// `alternatives` against that segment's own text (stripping shared prefix
    /// and suffix), never misaligning across separate sentences.
    public static func suggestions(
        for transcript: String,
        segments: [Segment],
        readNames: [String],
        limit: Int = 2,
    ) -> [AskVoiceAlternative] {
        guard !segments.isEmpty, !readNames.isEmpty else { return [] }
        let baseTokens = Set(Words.split(transcript).map(\.token))

        var byToken: [String: String] = [:]
        for name in readNames {
            for word in Words.split(name)
                where word.token.count >= 3
                && word.isCapitalised
                && !QueryTerms.stopWords.contains(word.token)
                && !NameFinder.honorifics.contains(word.token)
                && byToken[word.token] == nil {
                byToken[word.token] = word.display
            }
        }
        guard !byToken.isEmpty else { return [] }

        var results: [AskVoiceAlternative] = []
        var seenReplacements: Set<String> = []
        var usedRanges: Set<Range<Int>> = []

        for segment in segments where !segment.alternatives.isEmpty {
            let segSpans = wordSpans(in: segment.text)
            guard !segSpans.isEmpty,
                  let segOffset = segmentUTF16Offset(segment.text, in: transcript)
            else { continue }

            for alt in segment.alternatives {
                let altWords = Words.split(alt)
                guard !altWords.isEmpty else { continue }

                // Trim identical leading and trailing words between this segment
                // and its alternative (e.g. "Who is coastal?" vs "Who is Kestrel?",
                // or tail-only ["coastal?", "Kestrel?"]).
                var p = 0
                while p < segSpans.count, p < altWords.count,
                      segSpans[p].word.token == altWords[p].token,
                      segSpans[p].word.isPossessive == altWords[p].isPossessive {
                    p += 1
                }
                var sEnd = segSpans.count
                var aEnd = altWords.count
                while sEnd > p, aEnd > p,
                      segSpans[sEnd - 1].word.token == altWords[aEnd - 1].token,
                      segSpans[sEnd - 1].word.isPossessive == altWords[aEnd - 1].isPossessive {
                    sEnd -= 1
                    aEnd -= 1
                }
                guard sEnd > p, aEnd > p else { continue }

                let diffOrig = segSpans[p ..< sEnd]
                let diffAlt = altWords[p ..< aEnd]
                // Accept only clean 1-to-1 or 1-to-2/2-to-1 differing spans so
                // mismatched segment lengths never rewrite unrelated words.
                guard diffOrig.count <= 2, diffAlt.count <= 2 else { continue }

                // Require every differing alternative word to be a read book name
                // not already in the transcript, so a 2-word diff never drops an
                // ordinary verb or function word.
                let matchedNames = diffAlt.compactMap { w -> String? in
                    guard !baseTokens.contains(w.token) else { return nil }
                    return byToken[w.token]
                }
                guard matchedNames.count == diffAlt.count else { continue }
                let replacement = matchedNames.joined(separator: " ")
                let origPhrase = sliceText(segment.text, from: diffOrig.first!.utf16Range.lowerBound, to: diffOrig.last!.utf16Range.upperBound)
                guard !origPhrase.isEmpty else { continue }

                let fullRange = (segOffset + diffOrig.first!.utf16Range.lowerBound)
                    ..< (segOffset + diffOrig.last!.utf16Range.upperBound)
                guard !usedRanges.contains(fullRange) else { continue }
                guard seenReplacements.insert(NameFinder.Name.key(for: replacement)).inserted else { continue }
                usedRanges.insert(fullRange)

                results.append(
                    AskVoiceAlternative(
                        original: origPhrase,
                        replacement: replacement,
                        matchUTF16Range: fullRange,
                    ),
                )
                if results.count >= limit { return results }
            }
        }
        return results
    }

    private struct WordSpan {
        let word: Words.Word
        let utf16Range: Range<Int>
    }

    private static func segmentUTF16Offset(_ segment: String, in transcript: String) -> Int? {
        guard let r = transcript.range(of: segment) else { return nil }
        return r.lowerBound.utf16Offset(in: transcript)
    }

    private static func sliceText(_ text: String, from lower: Int, to upper: Int) -> String {
        guard lower >= 0, upper <= text.utf16.count, lower < upper,
              let r = Range(NSRange(location: lower, length: upper - lower), in: text)
        else { return "" }
        return String(text[r])
    }

    private static func wordSpans(in text: String) -> [WordSpan] {
        var spans: [WordSpan] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            while idx < text.endIndex, text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            guard idx < text.endIndex else { break }
            let start = idx
            while idx < text.endIndex, !text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            let raw = String(text[start ..< idx])
            guard let word = Words.word(from: raw) else { continue }
            let baseOffset = start.utf16Offset(in: text)
            let range: Range<Int> = if let r = raw.range(of: word.display) {
                (baseOffset + r.lowerBound.utf16Offset(in: raw))
                    ..< (baseOffset + r.upperBound.utf16Offset(in: raw))
            } else {
                baseOffset ..< (baseOffset + raw.utf16.count)
            }
            spans.append(WordSpan(word: word, utf16Range: range))
        }
        return spans
    }
}
