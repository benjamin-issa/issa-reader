import Foundation
import IssaCore
import NaturalLanguage

/// Finds the people in a passage.
///
/// Two jobs, both of which need the same answer: the suggestion chips offer
/// "Who is <the name you have seen most>?", and a question mentioning a name
/// the book knows promotes that token so retrieval weights it. Both are
/// bounded by the reading position, so the name table is per chapter and per
/// offset, not per book.
///
/// `NLTagger` with `.nameType` and `.joinNames` rather than a capital-letter
/// heuristic: prose is full of capitals that are not people — "Wonderland",
/// "The Queen's Croquet-Ground", the first word of every sentence — and a
/// heuristic offers "Who is Chapter?" as a suggestion chip.
public enum NameFinder {
    /// A person the book has mentioned, and where it first did.
    public struct Name: Sendable, Hashable {
        public var name: String
        public var spineIndex: Int
        /// UTF-16 offset of the first mention in that chapter, so the boundary
        /// can exclude a character the reader has not met yet.
        public var firstOffset: Int
        public var mentions: Int

        public init(name: String, spineIndex: Int, firstOffset: Int, mentions: Int) {
            self.name = name
            self.spineIndex = spineIndex
            self.firstOffset = firstOffset
            self.mentions = mentions
        }

        /// What two spellings of one person have in common.
        ///
        /// A book that shouts a name in a chapter heading and prints it
        /// normally in the prose — "RYN" and "Ryn" — otherwise makes two rows,
        /// splits the mention count between them, and drops its own
        /// protagonist out of the top of the name table. That table is what
        /// promotes a token the tagger missed, so losing the protagonist from
        /// it is a question answered from the wrong paragraphs.
        public var key: String { Name.key(for: name) }

        /// Lowercased and diacritics folded, to match the index's own
        /// `unicode61(diacritics: .remove)` tokeniser.
        public static func key(for name: String) -> String {
            name
                .folding(
                    options: [.diacriticInsensitive, .caseInsensitive],
                    locale: Locale(identifier: "en_US"),
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Honorifics that get joined onto a name and then make two spellings of
    /// one person. "Mr. Rabbit" and "Rabbit" must be the same row, or the most
    /// mentioned character is split in half and neither half wins.
    static let honorifics: Set<String> = [
        "mr", "mrs", "miss", "ms", "sir", "dr", "doctor", "lady", "lord",
        "madam", "madame", "master", "professor", "prof", "rev", "reverend",
        "st", "saint", "captain", "capt", "colonel", "major", "aunt", "uncle",
    ]

    public enum Availability: Sendable, Equatable {
        case ready
        case unsupported
        case unavailable
    }

    /// Ensures Apple's on-device `.nameType` asset is awake for `language`.
    /// Fast (<1 ms) when already listed in `availableTagSchemes`; requests the
    /// on-demand asset before constructing an `NLTagger` when cold.
    public static func prepare(language: String? = nil) async -> Availability {
        let target = nlLanguage(for: language) ?? .english
        if isReady(for: target) { return .ready }

        let (result, errorCode): (NLTagger.AssetsResult, String?) = await withCheckedContinuation { continuation in
            NLTagger.requestAssets(for: target, tagScheme: .nameType) { result, error in
                let code = error.map { err -> String in
                    let ns = err as NSError
                    return "\(ns.domain):\(ns.code)"
                }
                continuation.resume(returning: (result, code))
            }
        }
        if result == .available || isReady(for: target) {
            return .ready
        }
        var fields = [
            "language": target.rawValue,
            "result": assetResultName(result),
        ]
        if let errorCode { fields["error"] = errorCode }
        IssaLog.warning("ask name tagger unavailable", fields)
        return result == .notAvailable ? .unsupported : .unavailable
    }

    private static func assetResultName(_ result: NLTagger.AssetsResult) -> String {
        switch result {
        case .available: "available"
        case .notAvailable: "notAvailable"
        case .error: "error"
        @unknown default: "unknown"
        }
    }

    static func isReady(for language: NLLanguage) -> Bool {
        #if targetEnvironment(simulator)
        // Simulator has no MobileAsset daemon (`requestAssets` hangs for 5 min
        // and fails with error 7), while `NLTagger` works directly on the host.
        return true
        #else
        return NLTagger.availableTagSchemes(for: .word, language: language).contains(.nameType)
        #endif
    }

    static func nlLanguage(for bcp47: String?) -> NLLanguage? {
        guard let raw = bcp47?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let alpha2 = Locale.Language(identifier: raw).languageCode?.identifier(.alpha2), !alpha2.isEmpty {
            return NLLanguage(alpha2.lowercased())
        }
        let primary = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? raw
        guard !primary.isEmpty else { return nil }
        return NLLanguage(primary.lowercased())
    }

    /// Personal names in one chapter's rendered text, counted and located.
    ///
    /// - Parameter spineIndex: stamped onto the results; no I/O happens here.
    public static func names(in text: String, spineIndex: Int, language: String? = nil) -> [Name] {
        guard !text.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        if let lang = nlLanguage(for: language) {
            tagger.setLanguage(lang, range: text.startIndex ..< text.endIndex)
        }

        var found: [String: Name] = [:]
        tagger.enumerateTags(
            in: text.startIndex ..< text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitPunctuation, .omitWhitespace, .joinNames],
        ) { tag, range in
            // People only. `.placeName` and `.organizationName` are exactly the
            // rows that made suggestions offer "Who is Wonderland?".
            guard tag == .personalName else { return true }
            guard let cleaned = normalise(String(text[range])) else { return true }
            // Converted from the enumeration's own range, not searched for
            // again: the same name occurs dozens of times in a chapter and a
            // fresh search would report the first one every time, which is the
            // difference between "first met on page 40" and "first met on
            // page 1" — and therefore between hiding a character the reader
            // has not met and revealing them.
            let start = NSRange(range, in: text).location
            if var existing = found[cleaned.key] {
                if Self.isAllCaps(existing.name), !Self.isAllCaps(cleaned.display) {
                    existing.name = cleaned.display
                }
                existing.mentions += 1
                existing.firstOffset = min(existing.firstOffset, start)
                found[cleaned.key] = existing
            } else {
                found[cleaned.key] = Name(
                    name: cleaned.display,
                    spineIndex: spineIndex,
                    firstOffset: start,
                    mentions: 1,
                )
            }
            return true
        }
        return Array(found.values)
    }

    /// Strips the honorific, drops what is not worth indexing, and returns both
    /// the display spelling and the key the counts are pooled under.
    static func normalise(_ raw: String) -> (display: String, key: String)? {
        let trimmed = raw.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?'’\"“”()")),
        )
        guard !trimmed.isEmpty else { return nil }

        var words = trimmed.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\u{00A0}" })
        while let first = words.first {
            let bare = first.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if honorifics.contains(bare), words.count > 1 { words.removeFirst() } else { break }
        }
        let display = words.joined(separator: " ")
        guard display.count > 1 else { return nil }
        // A lowercase "name" is the tagger mis-firing on a common noun; an
        // initial on its own ("A.", "T.") is not a person anyone asks about.
        guard let initial = display.first, initial.isUppercase else { return nil }
        return (display, Name.key(for: display))
    }

    /// Pools per-chapter results into one table, summing mentions and keeping
    /// the earliest sighting so the boundary can hide a character not yet met.
    public static func merge(_ names: [Name]) -> [Name] {
        // Two passes, because choosing which spelling to show is a comparison
        // of two complete counts. Fold straight into the key and the incumbent
        // is a running total while the challenger is one chapter's — which
        // makes the answer depend on the order the chapters arrived in.
        var bySpelling: [String: Name] = [:]
        for name in names {
            let identity = name.key + "\u{0}" + name.name
            guard var existing = bySpelling[identity] else {
                bySpelling[identity] = name
                continue
            }
            existing.mentions += name.mentions
            if earlier(name, than: existing) {
                existing.spineIndex = name.spineIndex
                existing.firstOffset = name.firstOffset
            }
            bySpelling[identity] = existing
        }

        // The spelling is chosen from complete per-spelling counts, before
        // anything is added up.
        //
        // The second pass used to compare each challenger against the
        // incumbent's *running total*, walking an unordered
        // `Dictionary.values`. From the third spelling onwards "which does the
        // book print more often?" was therefore asked of a number that was
        // already two spellings added together — and the answer depended on the
        // order the values happened to come out in. Swift seeds its hasher per
        // process, so BRONTE(9), Bronte(10), Brontë(5) pooled to "Bronte" on
        // some launches and "BRONTE" on others: a chapter heading became the
        // name a suggestion chip offered, on the same book, for no reason the
        // reader could see.
        var byKey: [String: [Name]] = [:]
        for spelling in bySpelling.values { byKey[spelling.key, default: []].append(spelling) }

        var pooled: [Name] = []
        // Sorted keys, so nothing downstream can inherit the dictionary's
        // order either.
        for key in byKey.keys.sorted() {
            guard let spellings = byKey[key], !spellings.isEmpty else { continue }
            // Whichever spelling the book prints more often wins the row, so
            // "RYN" in a heading does not become the name a chip offers.
            // `prefers` is a total order — count, then not-shouting, then
            // alphabetical — so this picks one answer and always the same one.
            var winner = spellings.sorted {
                prefers($0.name, over: $1.name, mentions: $0.mentions, against: $1.mentions)
            }[0]
            winner.mentions = spellings.reduce(0) { $0 + $1.mentions }
            for spelling in spellings where earlier(spelling, than: winner) {
                winner.spineIndex = spelling.spineIndex
                winner.firstOffset = spelling.firstOffset
            }
            pooled.append(winner)
        }
        return pooled.sorted {
            $0.mentions == $1.mentions ? $0.name < $1.name : $0.mentions > $1.mentions
        }
    }

    /// Whichever sighting the reader would have reached first, which is the one
    /// the boundary has to compare against.
    static func earlier(_ candidate: Name, than incumbent: Name) -> Bool {
        (candidate.spineIndex, candidate.firstOffset) < (incumbent.spineIndex, incumbent.firstOffset)
    }

    /// Which of two spellings of one name to show.
    ///
    /// Never a shouted all-capitals chapter heading over an ordinary spelling;
    /// otherwise whichever the book prints more often, then alphabetical.
    public static func prefers(
        _ candidate: String, over incumbent: String, mentions: Int, against existing: Int,
    ) -> Bool {
        let candidateShouts = isAllCaps(candidate)
        let incumbentShouts = isAllCaps(incumbent)
        if candidateShouts != incumbentShouts { return incumbentShouts }
        if mentions != existing { return mentions > existing }
        return candidate < incumbent
    }

    static func isAllCaps(_ name: String) -> Bool {
        let letters = name.filter(\.isLetter)
        return !letters.isEmpty && letters.allSatisfy(\.isUppercase)
    }
}
