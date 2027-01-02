import Foundation

/// A position inside a publication, in the shape Storyteller stores and returns.
///
/// Verified against `applications/web/src/database/positions.ts` at tag `web-v2.14.21`:
/// the server persists this verbatim as JSON and compares stored vs incoming
/// locators with a deep equality check. (So do 2.14.27 and 3.0.1, which keep
/// `textOffset`, a key neither knows.) That comparison is why this client always
/// authors its own locators rather than echoing one the server returned: an equal
/// timestamp paired with a structurally different locator is rejected with a 409.
public struct ReadiumLocator: Codable, Hashable, Sendable {
    /// Href of the resource this locator points into, as it appears in the
    /// publication manifest (e.g. `OEBPS/text/ch01.xhtml`).
    public var href: String
    /// Media type of the resource, e.g. `application/xhtml+xml`.
    public var type: String
    public var title: String?
    public var locations: Locations?
    public var text: Text?

    public struct Locations: Codable, Hashable, Sendable {
        /// Fragment identifiers within the resource. For a Storyteller readaloud
        /// this carries the media-overlay sentence id (`{chapterId}-s{n}`).
        public var fragments: [String]?
        /// Progress within the resource, 0...1.
        public var progression: Double?
        /// 1-based index into the publication's synthetic page list.
        public var position: Int?
        /// Progress through the whole publication, 0...1. This is what a UI
        /// should show as "percent complete".
        public var totalProgression: Double?
        public var cssSelector: String?
        public var partialCfi: String?
        public var domRange: DOMRange?
        /// Character index into the rendered text of the resource: the words as
        /// this app draws them, with the markup's indentation gone.
        ///
        /// An Issa extension. It is the tie-breaker when the same sentence
        /// appears twice in a chapter, and it survives a font change, which a
        /// page number does not.
        ///
        /// **Written as `textOffset`.** It used to go out as `charOffset`, a
        /// name no one else read until Storyteller 3.0 gave it a meaning of its
        /// own (`sourceOffset`, below) and began to open books there.
        public var charOffset: Int?
        /// Character index into the resource's own text, counted as Storyteller
        /// 3.0 counts it: every UTF-16 unit of every text node under `<body>`,
        /// indentation and all, and one for each element with nothing in it.
        /// See `TextOffsetMap`, which turns one into the other.
        ///
        /// **Written as `charOffset`**, which is the server's name for it.
        public var sourceOffset: Int?

        public init(
            fragments: [String]? = nil,
            progression: Double? = nil,
            position: Int? = nil,
            totalProgression: Double? = nil,
            cssSelector: String? = nil,
            partialCfi: String? = nil,
            domRange: DOMRange? = nil,
            charOffset: Int? = nil,
            sourceOffset: Int? = nil,
        ) {
            self.fragments = fragments
            self.progression = progression
            self.position = position
            self.totalProgression = totalProgression
            self.cssSelector = cssSelector
            self.partialCfi = partialCfi
            self.domRange = domRange
            self.charOffset = charOffset
            self.sourceOffset = sourceOffset
        }

        private enum CodingKeys: String, CodingKey {
            case fragments, progression, position, totalProgression
            case cssSelector, partialCfi, domRange
            case charOffset = "textOffset"
            case sourceOffset = "charOffset"
        }

        /// Puts right an offset this app wrote before 1.15.0, when it sent the
        /// rendered one under the name the server now uses for the other.
        ///
        /// Told apart by what came with it. This app has always quoted the words
        /// at its place, and never named a node; a place Storyteller works out
        /// names the node and quotes nothing.
        mutating func settleOffsets(quoted: Bool) {
            guard charOffset == nil, let written = sourceOffset, quoted,
                  cssSelector == nil, partialCfi == nil, domRange == nil
            else { return }
            charOffset = written
            sourceOffset = nil
        }
    }

    public struct DOMRange: Codable, Hashable, Sendable {
        public var start: Point
        public var end: Point?

        public struct Point: Codable, Hashable, Sendable {
            public var cssSelector: String
            public var textNodeIndex: Int
            public var charOffset: Int?

            public init(cssSelector: String, textNodeIndex: Int, charOffset: Int? = nil) {
                self.cssSelector = cssSelector
                self.textNodeIndex = textNodeIndex
                self.charOffset = charOffset
            }
        }

        public init(start: Point, end: Point? = nil) {
            self.start = start
            self.end = end
        }
    }

    /// Surrounding text, used to re-anchor a position if the resource changes.
    public struct Text: Codable, Hashable, Sendable {
        public var before: String?
        public var highlight: String?
        public var after: String?

        public init(before: String? = nil, highlight: String? = nil, after: String? = nil) {
            self.before = before
            self.highlight = highlight
            self.after = after
        }
    }

    public init(
        href: String,
        type: String,
        title: String? = nil,
        locations: Locations? = nil,
        text: Text? = nil,
    ) {
        self.href = href
        self.type = type
        self.title = title
        self.locations = locations
        self.text = text
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        href = try container.decode(String.self, forKey: .href)
        type = try container.decode(String.self, forKey: .type)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        text = try container.decodeIfPresent(Text.self, forKey: .text)
        locations = try container.decodeIfPresent(Locations.self, forKey: .locations)
        locations?.settleOffsets(quoted: text?.highlight != nil)
    }
}

public extension ReadiumLocator {
    /// Book-level completion, 0...1, or `nil` when the server has not computed it.
    var totalProgression: Double? { locations?.totalProgression }

    /// The media-overlay sentence id this locator points at, when there is one.
    /// Not a time: in a place inside an audio file the fragment says when.
    var sentenceID: String? {
        locations?.fragments?.first.flatMap { Self.seconds(inFragment: $0) == nil ? $0 : nil }
    }

    /// How far into its audio file this locator is, in seconds, when it says:
    /// the `t=` of a media fragment, which is how Readium and Storyteller both
    /// write it.
    var audioOffset: TimeInterval? {
        isAudioScaled ? locations?.fragments?.lazy.compactMap { Self.seconds(inFragment: $0) }.first : nil
    }

    /// A time as the fragment an audio locator carries. Storyteller 3.0 reads a
    /// listening place by this and nothing else: without it a place in an
    /// audiobook reached none of its other apps.
    ///
    /// To the millisecond, and never in exponent form or with a comma.
    static func fragment(atSeconds seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return nil }
        // 64 bits by name: an older Apple Watch's `Int` has 32.
        let thousandths = Int64((seconds * 1000).rounded())
        let (whole, part) = thousandths.quotientAndRemainder(dividingBy: 1000)
        guard part > 0 else { return "t=\(whole)" }
        var digits = String(part)
        digits = String(repeating: "0", count: 3 - digits.count) + digits
        while digits.hasSuffix("0") { digits.removeLast() }
        return "t=\(whole).\(digits)"
    }

    /// The seconds a `t=` fragment begins at, or nil for any other fragment.
    static func seconds(inFragment fragment: String) -> TimeInterval? {
        guard fragment.hasPrefix("t=") else { return nil }
        let value = fragment.dropFirst(2).split(separator: ",", omittingEmptySubsequences: false).first ?? ""
        let stripped = value.hasPrefix("npt:") ? value.dropFirst(4) : value
        // Digits and a point, and nothing else `Double` would take: an id can
        // begin "t=" as well.
        guard !stripped.isEmpty, stripped.allSatisfy({ $0 == "." || ("0" ... "9").contains($0) }),
              let seconds = TimeInterval(String(stripped)), seconds.isFinite
        else { return nil }
        return seconds
    }

    /// Whether `totalProgression` is a fraction of the **audio** rather than of
    /// the text.
    ///
    /// One field, two clocks. `ReaderModel` writes a text progression with
    /// `type: "application/xhtml+xml"`; `AppModel.audioLocator` writes an audio
    /// progression with the track's own type. Both have always written the type
    /// correctly — nothing was reading it, so each side helpfully interpreted
    /// the other's number on its own scale. That is how a reading position
    /// resumed an audiobook tens of minutes early, and how an audiobook
    /// position dropped the reader into the wrong chapter.
    ///
    /// Deliberately a property of the locator rather than a new field on the
    /// wire: the evidence is already there and already round-trips.
    var isAudioScaled: Bool { type.lowercased().hasPrefix("audio/") }

    /// Matches this locator's href against a publication's spine hrefs.
    ///
    /// The href a locator carries is not reliably the one the OPF spine uses.
    /// Storyteller's Readium manifest serves absolute, percent-encoded paths,
    /// the official client writes those back, and an EPUB's own spine hrefs are
    /// relative to the package document. Comparing the strings directly means a
    /// position written by any other client silently resolves to nothing and the
    /// reader opens at chapter one.
    func matchesHref(_ candidate: String) -> Bool {
        Self.normalizeHref(href) == Self.normalizeHref(candidate)
    }

    static func normalizeHref(_ href: String) -> String {
        // Compare on the last two components: enough to tell `text/ch01.xhtml`
        // from `images/ch01.xhtml`, tolerant of differing package roots.
        pathComponents(href).suffix(2).joined(separator: "/")
    }

    /// The path of `href` as lowercase components, without the addressing
    /// within the resource, `.` segments or empty ones.
    private static func pathComponents(_ href: String) -> [String] {
        // Query and fragment are addressing within the resource, not the
        // resource itself.
        var value = href
        if let hash = value.firstIndex(of: "#") { value = String(value[value.startIndex ..< hash]) }
        if let query = value.firstIndex(of: "?") { value = String(value[value.startIndex ..< query]) }
        value = value.removingPercentEncoding ?? value
        return value.split(separator: "/").filter { $0 != "." && !$0.isEmpty }.map { $0.lowercased() }
    }

    /// Which of `hrefs` this locator names, best first.
    ///
    /// `matchesHref` compares the last two components, which cannot tell
    /// `vol1/text/ch01.xhtml` from `vol2/text/ch01.xhtml` in an omnibus: both
    /// are `text/ch01.xhtml`. Taking the first match put a position in volume 2
    /// into volume 1, and the next page turn saved that over the real one. So
    /// every href that matches is ranked by how many trailing components it
    /// shares with the locator's — the whole path, where the locator has it —
    /// and equal ranks keep the book's order, which is what the first-match
    /// lookups did before.
    func rankedMatches(in hrefs: [String]) -> [Int] {
        let wanted = Self.pathComponents(href)
        func shared(_ candidate: String) -> Int {
            zip(wanted.reversed(), Self.pathComponents(candidate).reversed())
                .prefix { $0 == $1 }.count
        }
        return hrefs.indices
            .filter { matchesHref(hrefs[$0]) }
            .map { (index: $0, rank: shared(hrefs[$0])) }
            .sorted { $0.rank != $1.rank ? $0.rank > $1.rank : $0.index < $1.index }
            .map(\.index)
    }

    /// The index in `hrefs` this locator names; see `rankedMatches(in:)`.
    func bestMatch(in hrefs: [String]) -> Int? {
        rankedMatches(in: hrefs).first
    }
}
