import Foundation

/// Single-page book numbering: embedded print pages when the EPUB carries a
/// valid page list, or text-calibrated simulated pages otherwise.
///
/// Built once per book open from the EPUB's page list and per-spine visible
/// character counts (never from raw file sizes, which read-along timing spans
/// nearly double). Never lays out any chapter other than the one on screen.
public struct BookPages: Sendable, Equatable {
    /// How the book's page numbers were derived.
    public enum Source: Sendable, Equatable {
        case real
        case simulated
    }

    /// Where a page begins in the book: an element anchor for real print pages,
    /// or a 0...1 progression into a spine item for simulated pages.
    public enum Target: Sendable, Equatable {
        case fragment(spineIndex: Int, fragment: String?)
        case progression(spineIndex: Int, progression: Double)
    }

    /// One resolved page readout for the screen currently on display.
    ///
    /// Always a single page — never a range. Non-numbered pages (Roman front
    /// matter, titled pages) omit `total` so the footer never prints `iv / 641`
    /// or `50 / iv`.
    public struct Display: Sendable, Equatable {
        public let label: String
        public let total: Int?

        public init(label: String, total: Int?) {
            self.label = label
            self.total = total
        }

        /// Whether the label is a page number, Arabic or Roman, rather than a
        /// titled page ("Cover Page").
        public var isNumber: Bool { total != nil || BookPages.isNumberLike(label) }

        public var footerText: String {
            if let total { return "\(label) / \(total)" }
            return label
        }

        public var spokenText: String {
            if let total { return "Page \(label) of \(total)" }
            return "Page \(label)"
        }
    }

    /// Visible characters per simulated page (~320 English words), calibrated
    /// against real print-edition page lists across trade books.
    public static let simulatedCharactersPerPage = 1800

    /// Books with fewer visible characters than this (e.g. image-only comics)
    /// skip simulated pagination and stay on book percentage.
    private static let minimumSimulatedCharacters = 200

    /// A real print page carries forward at most this many of the book's own
    /// average print pages past its marker before yielding to `%` on long
    /// unnumbered stretches (e.g. unpaginated back-matter or endnotes).
    private static let maxCarryPages = 3.0

    public let source: Source
    /// Highest plain Arabic page number (real) or total simulated pages.
    public let totalPages: Int

    private enum Backing: Sendable, Equatable {
        case real(Real)
        case simulated(Simulated)
    }

    private struct Marker: Sendable, Equatable {
        let label: String
        let arabicNumber: Int?
        let fragment: String?
    }

    private struct Real: Sendable, Equatable {
        let markersBySpine: [Int: [Marker]]
        let carriedIn: [Int: Marker]
        let carriedInGapChars: [Int: Int]
        let firstMarkedSpine: Int
        let lastMarkedSpine: Int
        let maxCarryChars: Int
        let targetByLabel: [String: Target]
        let arabicTargets: [ArabicTarget]
    }

    private struct ArabicTarget: Sendable, Equatable {
        let number: Int
        let target: Target
    }

    private struct Simulated: Sendable, Equatable {
        let spineChars: [Int]
        let cumulativeChars: [Int]
    }

    private let backing: Backing

    // MARK: - Building

    /// Counts visible text characters per spine item and builds real or
    /// simulated pagination. Safe to run off the main actor.
    public static func build(for package: EPUBPackage) -> BookPages? {
        build(for: package, textLengths: textLengths(in: package))
    }

    /// Testable entry point with precomputed per-spine visible character counts.
    public static func build(for package: EPUBPackage, textLengths: [Int]) -> BookPages? {
        let counts: [Int] = if textLengths.count == package.spine.count {
            textLengths
        } else {
            package.spine.indices.map { $0 < textLengths.count ? textLengths[$0] : 0 }
        }
        if let real = buildReal(for: package, textLengths: counts) {
            return real
        }
        return buildSimulated(textLengths: counts)
    }

    private static func buildReal(for package: EPUBPackage, textLengths: [Int]) -> BookPages? {
        guard !package.pageList.isEmpty, !package.spine.isEmpty else { return nil }

        var spineIndexByHref: [String: Int] = [:]
        spineIndexByHref.reserveCapacity(package.spine.count)
        for (index, item) in package.spine.enumerated() where spineIndexByHref[item.href] == nil {
            spineIndexByHref[item.href] = index
        }

        // Resolve to spine indices and stable-sort into reading order so
        // out-of-order NCX page lists follow the spine.
        var resolved: [(spineIndex: Int, order: Int, marker: Marker)] = []
        resolved.reserveCapacity(package.pageList.count)
        for (order, point) in package.pageList.enumerated() {
            guard let spineIndex = spineIndexByHref[point.href] else { continue }
            let cleaned = cleanLabel(point.title)
            guard !cleaned.isEmpty else { continue }
            let marker = Marker(
                label: cleaned,
                arabicNumber: plainArabicNumber(cleaned),
                fragment: point.fragment,
            )
            resolved.append((spineIndex, order, marker))
        }
        guard !resolved.isEmpty else { return nil }
        resolved.sort {
            if $0.spineIndex != $1.spineIndex { return $0.spineIndex < $1.spineIndex }
            return $0.order < $1.order
        }

        var maxArabic = 0
        var distinctArabic: Set<Int> = []
        var markersBySpine: [Int: [Marker]] = [:]
        var targetByLabel: [String: Target] = [:]
        var arabicByNumber: [Int: Target] = [:]

        for entry in resolved {
            markersBySpine[entry.spineIndex, default: []].append(entry.marker)
            let target = Target.fragment(spineIndex: entry.spineIndex, fragment: entry.marker.fragment)
            let key = entry.marker.label.lowercased()
            if targetByLabel[key] == nil {
                targetByLabel[key] = target
            }
            if let number = entry.marker.arabicNumber {
                if number > maxArabic { maxArabic = number }
                distinctArabic.insert(number)
                if arabicByNumber[number] == nil {
                    arabicByNumber[number] = target
                }
            }
        }

        // Reject broken/stub page lists (e.g. a single "iv", a 6-page closing
        // bonus excerpt, or a sparse list of chapter starts) so they fall back
        // cleanly to simulated pages.
        guard maxArabic > 0, distinctArabic.count * 2 >= maxArabic else { return nil }

        let totalTextChars = textLengths.reduce(0, +)
        let markedTextChars = markersBySpine.keys.reduce(0) { $0 + textLengths[$1] }
        if totalTextChars > 0 {
            guard markedTextChars * 2 >= totalTextChars else { return nil }
        } else {
            let totalWeight = package.spineWeights.reduce(0, +)
            let markedWeight = markersBySpine.keys.reduce(0.0) { $0 + package.spineWeights[$1] }
            guard totalWeight == 0 || markedWeight * 2 >= totalWeight else { return nil }
        }

        guard let firstMarked = markersBySpine.keys.min(),
              let lastMarked = markersBySpine.keys.max()
        else { return nil }

        var carriedIn: [Int: Marker] = [:]
        var carriedInGapChars: [Int: Int] = [:]
        var lastMarker: Marker?
        var gapChars = 0
        for index in package.spine.indices {
            if let lastMarker {
                carriedIn[index] = lastMarker
                carriedInGapChars[index] = gapChars
            }
            if let markers = markersBySpine[index], let tail = markers.last {
                lastMarker = tail
                gapChars = 0
            } else if lastMarker != nil {
                gapChars += textLengths[index]
            }
        }

        let avgCharsPerPage: Double = if markedTextChars > 0 {
            max(1, Double(markedTextChars) / Double(maxArabic))
        } else {
            Double(simulatedCharactersPerPage)
        }
        let maxCarryChars = max(simulatedCharactersPerPage, Int((avgCharsPerPage * maxCarryPages).rounded()))

        let arabicTargets = arabicByNumber
            .sorted { $0.key < $1.key }
            .map { ArabicTarget(number: $0.key, target: $0.value) }

        return BookPages(
            source: .real,
            totalPages: maxArabic,
            backing: .real(Real(
                markersBySpine: markersBySpine,
                carriedIn: carriedIn,
                carriedInGapChars: carriedInGapChars,
                firstMarkedSpine: firstMarked,
                lastMarkedSpine: lastMarked,
                maxCarryChars: maxCarryChars,
                targetByLabel: targetByLabel,
                arabicTargets: arabicTargets,
            )),
        )
    }

    private static func buildSimulated(textLengths: [Int]) -> BookPages? {
        let totalChars = textLengths.reduce(0, +)
        guard totalChars >= minimumSimulatedCharacters else { return nil }
        var cumulative: [Int] = []
        cumulative.reserveCapacity(textLengths.count)
        var running = 0
        for length in textLengths {
            cumulative.append(running)
            running += length
        }
        let total = max(1, (totalChars + simulatedCharactersPerPage - 1) / simulatedCharactersPerPage)
        return BookPages(
            source: .simulated,
            totalPages: total,
            backing: .simulated(Simulated(spineChars: textLengths, cumulativeChars: cumulative)),
        )
    }

    // MARK: - Resolving the screen's single page

    /// Resolves the single page to display for the visible range on screen.
    ///
    /// Uses the unified **first page starting on screen** rule (falling back to
    /// the running page carried into the screen). Returns `nil` on unnumbered
    /// sections of a real-page book (e.g. cover or unpaginated back matter),
    /// telling the footer to show book percentage instead.
    public func display(
        spineIndex: Int,
        screenStart: Int,
        screenEnd: Int,
        chapterLength: Int,
        fragmentOffset: (String) -> Int?,
    ) -> Display? {
        switch backing {
        case let .real(real):
            return realDisplay(
                real,
                spineIndex: spineIndex,
                screenStart: max(0, screenStart),
                screenEnd: max(screenStart, screenEnd),
                fragmentOffset: fragmentOffset,
            )
        case let .simulated(sim):
            return simulatedDisplay(
                sim,
                spineIndex: spineIndex,
                screenStart: max(0, screenStart),
                screenEnd: max(screenStart, screenEnd),
                chapterLength: chapterLength,
            )
        }
    }

    private func realDisplay(
        _ real: Real,
        spineIndex: Int,
        screenStart: Int,
        screenEnd: Int,
        fragmentOffset: (String) -> Int?,
    ) -> Display? {
        let markers = real.markersBySpine[spineIndex] ?? []
        var positioned: [(offset: Int, order: Int, marker: Marker)] = []
        positioned.reserveCapacity(markers.count)
        for (order, marker) in markers.enumerated() {
            let offset: Int? = if let fragment = marker.fragment {
                fragmentOffset(fragment)
            } else {
                0
            }
            if let offset {
                positioned.append((offset, order, marker))
            }
        }
        positioned.sort {
            if $0.offset != $1.offset { return $0.offset < $1.offset }
            return $0.order < $1.order
        }

        // Collapse stacked markers at the exact same offset (blank print pages)
        // to the last one at that position so chapter openings don't show a
        // skipped blank page.
        var collapsed: [(offset: Int, marker: Marker)] = []
        collapsed.reserveCapacity(positioned.count)
        for item in positioned {
            if let last = collapsed.last, last.offset == item.offset {
                collapsed[collapsed.count - 1] = (item.offset, item.marker)
            } else {
                collapsed.append((item.offset, item.marker))
            }
        }

        // 1. First marker that begins inside the visible range.
        let startsOnScreen = collapsed.first { item in
            screenEnd > screenStart
                ? (item.offset >= screenStart && item.offset < screenEnd)
                : item.offset == screenStart
        }
        if let hit = startsOnScreen {
            return makeDisplay(hit.marker)
        }

        // 2. Last marker earlier in this same document (within the carry cap).
        if let earlier = collapsed.last(where: { $0.offset <= screenStart }) {
            guard screenStart - earlier.offset <= real.maxCarryChars else { return nil }
            return makeDisplay(earlier.marker)
        }

        // 3. Carried in from an earlier spine item — only inside the book's
        // numbered stretch and within the carry cap, never into unnumbered
        // front matter or trailing previews.
        guard spineIndex >= real.firstMarkedSpine, spineIndex <= real.lastMarkedSpine,
              let carried = real.carriedIn[spineIndex]
        else { return nil }
        let gap = (real.carriedInGapChars[spineIndex] ?? 0) + screenStart
        guard gap <= real.maxCarryChars else { return nil }
        return makeDisplay(carried)
    }

    private func makeDisplay(_ marker: Marker) -> Display {
        Display(
            label: marker.label,
            total: marker.arabicNumber != nil ? totalPages : nil,
        )
    }

    private func simulatedDisplay(
        _ sim: Simulated,
        spineIndex: Int,
        screenStart: Int,
        screenEnd: Int,
        chapterLength: Int,
    ) -> Display? {
        guard sim.spineChars.indices.contains(spineIndex) else { return nil }
        let chapterChars = Double(sim.spineChars[spineIndex])
        let startFraction: Double = chapterLength > 0
            ? min(max(Double(screenStart) / Double(chapterLength), 0), 1)
            : 0
        let endFraction: Double = chapterLength > 0
            ? min(max(Double(screenEnd) / Double(chapterLength), startFraction), 1)
            : 1

        let base = Double(sim.cumulativeChars[spineIndex])
        let startGlobal = base + startFraction * chapterChars
        let endGlobal = base + endFraction * chapterChars
        let step = Double(Self.simulatedCharactersPerPage)

        // Same first-boundary-on-screen rule as real pages: page `k + 1` starts
        // at global character `k * step`.
        let nextBoundary = max(0, Int(ceil(startGlobal / step)))
        let page: Int
        if Double(nextBoundary) * step < endGlobal, nextBoundary + 1 <= totalPages {
            page = nextBoundary + 1
        } else {
            page = min(totalPages, max(1, Int(floor(startGlobal / step)) + 1))
        }
        return Display(label: "\(page)", total: totalPages)
    }

    // MARK: - Go to Page

    /// Resolves a user-entered page string (`"50"`, `"iv"`, `"p. 12"`) to a
    /// navigation target, or `nil` if the input doesn't name a page in this book.
    public func target(for query: String) -> Target? {
        let cleaned = Self.cleanLabel(query)
        guard !cleaned.isEmpty else { return nil }

        switch backing {
        case let .real(real):
            if let exact = real.targetByLabel[cleaned.lowercased()] {
                return exact
            }
            // If the reader typed a skipped blank Arabic page (e.g. 14 when the
            // print book only tagged 13 and 15), land on the nearest lower page.
            if let number = Self.plainArabicNumber(cleaned), number <= totalPages {
                return real.arabicTargets.last(where: { $0.number <= number })?.target
            }
            return nil

        case let .simulated(sim):
            guard let number = Self.plainArabicNumber(cleaned),
                  number >= 1, number <= totalPages
            else { return nil }
            let globalOffset = (number - 1) * Self.simulatedCharactersPerPage
            var fallbackIndex: Int?
            for index in sim.spineChars.indices {
                let length = sim.spineChars[index]
                guard length > 0 else { continue }
                fallbackIndex = index
                let start = sim.cumulativeChars[index]
                if start + length > globalOffset {
                    let fraction = Double(max(0, globalOffset - start)) / Double(length)
                    return .progression(spineIndex: index, progression: min(max(fraction, 0), 0.9999))
                }
            }
            if let fallbackIndex {
                return .progression(spineIndex: fallbackIndex, progression: 0.9999)
            }
            return nil
        }
    }

    // MARK: - Label cleaning

    /// Tidies common publisher wrapper chrome (`[Pg 12]`, `{xiv}`, `p. 5`,
    /// `Page i`) while leaving the underlying page label intact.
    public static func cleanLabel(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }

        // Strip one matching enclosing bracket pair if non-empty inside.
        let pairs: [(Character, Character)] = [("[", "]"), ("{", "}"), ("(", ")")]
        for (open, close) in pairs where value.first == open && value.last == close && value.count > 2 {
            let inner = value.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { value = inner }
            break
        }

        // Strip a leading "page", "pg.", "pg", "pp.", or "p." prefix if a
        // label remains after it.
        let lower = value.lowercased()
        for prefix in ["page ", "page.", "pg. ", "pg.", "pg ", "pp. ", "pp.", "p. ", "p."] {
            if lower.hasPrefix(prefix) {
                let rest = value.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { value = rest }
                break
            }
        }
        return value
    }

    /// Plain positive Arabic page number (`"1"`…`"9999"`), rejecting leading
    /// zeros (`"02"`), signs (`"-1"`), Roman numerals, and alphanumeric labels.
    static func plainArabicNumber(_ label: String) -> Int? {
        guard !label.isEmpty, label.first != "0",
              label.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let number = Int(label), number > 0
        else { return nil }
        return number
    }

    /// Whether a label is a page number in either numeral system: what "p." may
    /// go before. A Roman numeral in either case ("iv", "XIV"), and not
    /// "Civil", which only shares its letters.
    static func isNumberLike(_ label: String) -> Bool {
        if plainArabicNumber(label) != nil { return true }
        let numeral = /m{0,4}(?:cm|cd|d?c{0,3})(?:xc|xl|l?x{0,3})(?:ix|iv|v?i{0,3})/.ignoresCase()
        return !label.isEmpty && label.wholeMatch(of: numeral) != nil
    }

    // MARK: - Fast visible-text length scanner

    /// Counts visible text characters in every spine document in one fast UTF-8
    /// byte pass per file, ignoring HTML tags, comments, `<head>`, `<script>`,
    /// and `<style>`.
    public static func textLengths(in package: EPUBPackage) -> [Int] {
        package.spine.map { item in
            guard let data = try? package.archive.read(item.href) else { return 0 }
            return visibleTextLength(of: data)
        }
    }

    static func visibleTextLength(of data: Data) -> Int {
        data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            let count = raw.count
            var i = 0
            var total = 0
            var lastWasSpace = true
            var skipTag: SkipTag?

            while i < count {
                let b = bytes[i]

                if b == 60 { // '<'
                    // XML comment <!-- ... -->
                    if i + 3 < count, bytes[i + 1] == 33, bytes[i + 2] == 45, bytes[i + 3] == 45 {
                        i += 4
                        while i + 2 < count {
                            if bytes[i] == 45, bytes[i + 1] == 45, bytes[i + 2] == 62 {
                                i += 3
                                break
                            }
                            i += 1
                        }
                        continue
                    }

                    // Tag name scan
                    var j = i + 1
                    let isClosing = j < count && bytes[j] == 47 // '/'
                    if isClosing { j += 1 }
                    let nameStart = j
                    while j < count {
                        let c = bytes[j]
                        if c == 62 || c == 47 || c == 32 || c == 9 || c == 10 || c == 13 { break }
                        j += 1
                    }
                    let nameLen = j - nameStart

                    // Advance past '>' (respecting quoted attributes)
                    var quote: UInt8 = 0
                    var selfClosing = false
                    while j < count {
                        let c = bytes[j]
                        if quote != 0 {
                            if c == quote { quote = 0 }
                        } else if c == 34 || c == 39 {
                            quote = c
                        } else if c == 62 { // '>'
                            selfClosing = j > i + 1 && bytes[j - 1] == 47
                            j += 1
                            break
                        }
                        j += 1
                    }

                    if let tag = SkipTag.match(bytes: bytes, start: nameStart, length: nameLen) {
                        if isClosing {
                            if skipTag == tag { skipTag = nil }
                        } else if !selfClosing, skipTag == nil {
                            skipTag = tag
                        }
                    }

                    // Block boundaries separate adjacent words just like
                    // rendered paragraphs do.
                    if skipTag == nil, !lastWasSpace, isBlockTag(bytes: bytes, start: nameStart, length: nameLen) {
                        total += 1
                        lastWasSpace = true
                    }

                    i = j
                    continue
                }

                if skipTag != nil {
                    i += 1
                    continue
                }

                // HTML entity (&nbsp;, &mdash;, &#8212;) -> 1 character
                if b == 38 { // '&'
                    var j = i + 1
                    let limit = min(count, i + 14)
                    var closed = false
                    while j < limit {
                        let c = bytes[j]
                        if c == 59 { // ';'
                            closed = true
                            j += 1
                            break
                        }
                        if c == 60 || c == 32 || c == 10 || c == 13 || c == 9 { break }
                        j += 1
                    }
                    if closed {
                        total += 1
                        lastWasSpace = false
                        i = j
                        continue
                    }
                }

                // ASCII whitespace collapses to a single space
                if b == 32 || b == 9 || b == 10 || b == 13 {
                    if !lastWasSpace {
                        total += 1
                        lastWasSpace = true
                    }
                    i += 1
                    continue
                }

                // Count each UTF-8 scalar once (skip continuation bytes 10xxxxxx)
                if (b & 0xC0) != 0x80 {
                    total += 1
                    lastWasSpace = false
                }
                i += 1
            }

            // Trim trailing collapsed space
            if total > 0, lastWasSpace { total -= 1 }
            return total
        }
    }

    private enum SkipTag {
        case head, script, style

        static func match(bytes: UnsafePointer<UInt8>, start: Int, length: Int) -> SkipTag? {
            switch length {
            case 4:
                if eq(bytes, start, [104, 101, 97, 100]) { return .head } // head
            case 5:
                if eq(bytes, start, [115, 116, 121, 108, 101]) { return .style } // style
            case 6:
                if eq(bytes, start, [115, 99, 114, 105, 112, 116]) { return .script } // script
            default:
                break
            }
            return nil
        }

        private static func eq(_ bytes: UnsafePointer<UInt8>, _ start: Int, _ target: [UInt8]) -> Bool {
            for k in 0 ..< target.count {
                let c = bytes[start + k]
                let lower = (c >= 65 && c <= 90) ? c + 32 : c
                if lower != target[k] { return false }
            }
            return true
        }
    }

    private static func isBlockTag(bytes: UnsafePointer<UInt8>, start: Int, length: Int) -> Bool {
        switch length {
        case 1:
            let c = lowerASCII(bytes[start])
            return c == 112 // p
        case 2:
            let c0 = lowerASCII(bytes[start]), c1 = lowerASCII(bytes[start + 1])
            return (c0 == 104 && c1 >= 49 && c1 <= 54) // h1..h6
                || (c0 == 108 && c1 == 105) // li
                || (c0 == 98 && c1 == 114) // br
                || (c0 == 116 && (c1 == 114 || c1 == 100 || c1 == 104)) // tr, td, th
        case 3:
            return lowerASCII(bytes[start]) == 100 && lowerASCII(bytes[start + 1]) == 105 && lowerASCII(bytes[start + 2]) == 118 // div
        default:
            return false
        }
    }

    @inline(__always)
    private static func lowerASCII(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? b + 32 : b
    }
}
