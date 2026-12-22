import CoreGraphics
import CoreText
import Foundation
import IssaUI
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Typography and layout the reader applies, matching the design's
/// "Reading & highlights" controls.
public struct ReaderStyle: Sendable, Hashable, Codable {
    public enum LineSpacing: String, CaseIterable, Sendable, Codable {
        case tight, normal, roomy

        /// Multiples of the font's natural line height. A serif reading face
        /// already carries generous internal leading, so these sit lower than a
        /// UI stack would use — 1.45 reads as airy, not comfortable.
        var multiple: CGFloat {
            switch self {
            case .tight: 1.05
            case .normal: 1.20
            case .roomy: 1.42
            }
        }
    }

    /// Granularity of the read-along highlight, from the design's Word /
    /// Sentence / Line control.
    public enum HighlightGranularity: String, CaseIterable, Sendable, Codable {
        case word, sentence, line
    }

    /// Which face the page is set in.
    ///
    /// A choice rather than a family name, because two of the three options
    /// are not names the app knows in advance: a custom face comes from a file
    /// the reader supplied, and the publisher's comes from inside the book.
    public enum Typeface: Sendable, Hashable, Codable {
        /// Whatever the book itself asks for, where it ships a usable font.
        case publisher
        /// One of the faces the app ships.
        case bundled(String)
        /// A face the reader installed or imported.
        case custom(String)

        /// Encoded as one string so an unknown case decodes to a default
        /// rather than failing the whole settings blob — the same reason
        /// `ReaderStyle` decodes field by field.
        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            if raw == "publisher" { self = .publisher }
            else if raw.hasPrefix("custom:") { self = .custom(String(raw.dropFirst(7))) }
            else if raw.hasPrefix("bundled:") { self = .bundled(String(raw.dropFirst(8))) }
            else { self = .bundled(raw) }
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(raw)
        }

        var raw: String {
            switch self {
            case .publisher: "publisher"
            case let .bundled(name): "bundled:\(name)"
            case let .custom(name): "custom:\(name)"
            }
        }

        /// The family name to ask CoreText for, where there is one in advance.
        public var familyName: String? {
            switch self {
            case .publisher: nil
            case let .bundled(name), let .custom(name): name
            }
        }
    }

    public var typeface: Typeface

    /// The family the current book embeds, once found.
    ///
    /// Not persisted: it belongs to the book, not to the reader's settings, and
    /// the reader may open a different book tomorrow. It *is* part of equality,
    /// so discovering it mid-open re-parses the chapter into the new face,
    /// which is exactly what should happen.
    public var publisherFamily: String?

    /// The face the app sets a page in when nothing else is chosen.
    public static let defaultFamily = "Literata"

    /// The face this used to be, kept so the one-time move off it can recognise
    /// its own work. Still bundled, still offered, and still the app's own UI
    /// serif — this is only about what a *book* is set in by default.
    public static let legacyDefaultFamily = "Newsreader"

    public var fontSize: CGFloat
    public var lineSpacing: LineSpacing
    public var theme: ReaderTheme

    /// Who decides whether a page is justified: the book, or the reader.
    ///
    /// This was a `Bool`, and a `Bool` cannot tell "I want ragged text" from "I
    /// have never touched this" — which matters now that a book's own
    /// `text-align` is read. Most trade fiction asks to be justified, and a
    /// reader who has expressed no view should see the book as its publisher
    /// set it; a reader who has expressed one should be obeyed everywhere.
    ///
    /// Only justification. Where a book centres an epigraph or ranges a
    /// signature line right, that is structure rather than taste and is honoured
    /// under every case here — see `HTMLContentParser.attributes(for:)`.
    public enum Justification: String, Codable, Sendable, CaseIterable {
        /// The book's own `text-align`, and ragged where it asks for nothing.
        case followBook
        case always
        case never

        public var title: String {
            switch self {
            case .followBook: "Follow the book"
            case .always: "Always"
            case .never: "Never"
            }
        }
    }

    public var justification: Justification
    public var pageMargin: CGFloat
    /// The margin above the first line and below the last, in points, when it
    /// is not the same as the sides'. Nil follows `pageMargin`.
    ///
    /// Only the full-screen page reads it (`ReaderChrome`): without that, the
    /// top bar and footer's bands stand in for these margins. Shared with the
    /// Android app's stored style under the same key.
    public var verticalMargin: CGFloat?
    /// Give the bands the reader keeps for its top bar and footer to the page.
    ///
    /// Off, the page stops short of both and the controls stand in the space
    /// they leave. On, the text runs to the hardware's edges and the controls
    /// are drawn over it when summoned; the page is the same size either way
    /// while they come and go.
    public var fillsScreen: Bool
    public var highlightGranularity: HighlightGranularity
    /// Keep the narrated sentence on screen while audio plays.
    public var followNarration: Bool
    /// Allow a page to turn part-way through a sentence rather than waiting
    /// for it to finish.
    public var turnPagesMidSentence: Bool
    /// What the always-visible progress readout shows.
    public enum ProgressDisplay: String, Codable, Sendable, CaseIterable {
        case book
        case bookPage
        case chapterPage

        public var title: String {
            switch self {
            case .book: "Book percentage"
            case .bookPage: "Book page"
            case .chapterPage: "Page in chapter"
            }
        }

        /// Tapping the footer readout flips between book percentage and book
        /// page (and from page-in-chapter back to percentage).
        public var toggled: ProgressDisplay {
            self == .book ? .bookPage : .book
        }
    }

    public var progressDisplay: ProgressDisplay

    /// Double-tapping a narrated sentence starts the audio there.
    ///
    /// Only ever consulted for a book that has narration. A single tap can no
    /// longer do this: it was indistinguishable from a page turn, and because
    /// it was tested first it made "tap left to go back" unreachable over any
    /// narrated text.
    public var tapToPlay: Bool

    /// One highlighter per page colour, for the sentence being read aloud.
    ///
    /// Sparse, like `ReaderStyleOverride`: a page colour absent from here is
    /// using its default, which is what `ReaderTheme.highlight` already paints.
    /// Storing all four resolved would freeze today's defaults into everyone's
    /// settings and make a later change to the table reach nobody.
    public var highlighters: [ReaderTheme: HighlighterChoice]

    /// Copy with display-only chrome fields normalised so `ReaderModel` can tell
    /// whether a style change actually affects laid-out text or neighbour cache.
    public var layoutProjection: ReaderStyle {
        var copy = self
        copy.highlighters = [:]
        copy.progressDisplay = .book
        return copy
    }

    public init(
        typeface: Typeface = .bundled(Self.defaultFamily),
        fontSize: CGFloat = 18,
        lineSpacing: LineSpacing = .normal,
        theme: ReaderTheme = .paper,
        justification: Justification = .followBook,
        pageMargin: CGFloat = 24,
        fillsScreen: Bool = false,
        verticalMargin: CGFloat? = nil,
        highlightGranularity: HighlightGranularity = .sentence,
        followNarration: Bool = true,
        turnPagesMidSentence: Bool = false,
        tapToPlay: Bool = true,
        progressDisplay: ProgressDisplay = .book,
        highlighters: [ReaderTheme: HighlighterChoice] = [:],
    ) {
        self.typeface = typeface
        publisherFamily = nil
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.theme = theme
        self.justification = justification
        self.pageMargin = pageMargin
        self.fillsScreen = fillsScreen
        self.verticalMargin = verticalMargin
        self.highlightGranularity = highlightGranularity
        self.followNarration = followNarration
        self.turnPagesMidSentence = turnPagesMidSentence
        self.tapToPlay = tapToPlay
        self.progressDisplay = progressDisplay
        self.highlighters = highlighters
    }

    // Spelled out rather than synthesised, because the decoder below names them.
    enum CodingKeys: String, CodingKey {
        case typeface, fontFamily, fontSize, lineSpacing, theme, justified, justification, pageMargin, fillsScreen, verticalMargin
        case highlightGranularity, followNarration, turnPagesMidSentence
        case tapToPlay, progressDisplay, highlighters
    }

    /// A page colour's raw value, used as a key inside `highlighters`.
    ///
    /// `[ReaderTheme: HighlighterChoice]` encoded the ordinary way becomes a
    /// flat array of alternating keys and values, because `Codable` only
    /// treats a dictionary as an object when its key is a `String` or an `Int`.
    /// That array is unreadable by hand and cannot be decoded one entry at a
    /// time, which is exactly what the rule below requires.
    private struct ThemeKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue _: Int) { nil }
        init(_ theme: ReaderTheme) { stringValue = theme.rawValue }
    }

    /// Decoded field by field, with a default for anything absent.
    ///
    /// The synthesised decoder fails the whole blob when a new field is missing,
    /// and `PlaybackSettings` falls back to a fresh `ReaderStyle()` on failure —
    /// so adding a property the ordinary way would silently reset the font,
    /// theme, margins and every read-along toggle of everyone already running
    /// the app.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = ReaderStyle()
        // `typeface` replaced `fontFamily`. A blob written before it still
        // names a family, and that family is what the reader chose — so it
        // becomes a bundled typeface rather than being reset to the default.
        if let stored = try? container.decodeIfPresent(Typeface.self, forKey: .typeface) {
            typeface = stored
        } else if let family = try? container.decodeIfPresent(String.self, forKey: .fontFamily) {
            typeface = .bundled(family)
        } else {
            typeface = fallback.typeface
        }
        // `try?` on every field, these five included: a value of the wrong
        // type — `"fontSize": "18"`, `"tapToPlay": "yes"` — costs that field
        // its default, not every preference the reader has. And the two
        // lengths are bounded, because nothing downstream is: a stored
        // `1e300` laid every page out at that size and trapped the Text size
        // stepper's label on every open of the sheet.
        fontSize = Self.decodeLength(from: container, key: .fontSize, in: Self.fontSizeRange)
            ?? fallback.fontSize
        lineSpacing = Self.decodeCase(LineSpacing.self, from: container, key: .lineSpacing)
            ?? fallback.lineSpacing
        theme = Self.decodeCase(ReaderTheme.self, from: container, key: .theme) ?? fallback.theme
        // `justification` replaced `justified`. A reader who deliberately
        // turned justification on keeps it everywhere; a stored `false` is the
        // untouched default of a control that only ever had two positions, so
        // it becomes "follow the book" rather than a standing refusal.
        if let stored = Self.decodeCase(Justification.self, from: container, key: .justification) {
            justification = stored
        } else if let legacy = try? container.decodeIfPresent(Bool.self, forKey: .justified) {
            justification = legacy ? .always : .followBook
        } else {
            justification = fallback.justification
        }
        pageMargin = Self.decodeLength(from: container, key: .pageMargin, in: Self.pageMarginRange)
            ?? fallback.pageMargin
        fillsScreen = (try? container.decodeIfPresent(Bool.self, forKey: .fillsScreen))
            ?? fallback.fillsScreen
        // Absent means "follow the side margin", which is what a style stored
        // before this existed should keep doing; it takes no fallback.
        verticalMargin = Self.decodeLength(from: container, key: .verticalMargin, in: Self.pageMarginRange)
        highlightGranularity = Self.decodeCase(
            HighlightGranularity.self, from: container, key: .highlightGranularity)
            ?? fallback.highlightGranularity
        followNarration = (try? container.decodeIfPresent(
            Bool.self, forKey: .followNarration)) ?? fallback.followNarration
        turnPagesMidSentence = (try? container.decodeIfPresent(
            Bool.self, forKey: .turnPagesMidSentence)) ?? fallback.turnPagesMidSentence
        tapToPlay = (try? container.decodeIfPresent(Bool.self, forKey: .tapToPlay))
            ?? fallback.tapToPlay
        progressDisplay = Self.decodeCase(
            ProgressDisplay.self, from: container, key: .progressDisplay) ?? fallback.progressDisplay
        highlighters = Self.decodeHighlighters(from: container)
        // Belongs to the book being read, not to the settings blob.
        publisherFamily = nil
    }

    /// Reads the highlighters one page colour at a time.
    ///
    /// Two `try?`s, both deliberate. The outer one covers a `highlighters` that
    /// is not an object at all — a string, a number, a blob half-written by a
    /// crash — which would otherwise throw and reset every reading preference
    /// the reader has. The inner one covers a single unreadable choice: a
    /// preset name a newer build introduced costs *that* page colour its
    /// highlighter and leaves the other three, and the font, and the margins,
    /// exactly as they were. It is the same rule as `decodeCase`, applied one
    /// level down.
    private static func decodeHighlighters(
        from container: KeyedDecodingContainer<CodingKeys>,
    ) -> [ReaderTheme: HighlighterChoice] {
        guard let nested = try? container.nestedContainer(
            keyedBy: ThemeKey.self, forKey: .highlighters)
        else { return [:] }
        var chosen: [ReaderTheme: HighlighterChoice] = [:]
        for key in nested.allKeys {
            guard let theme = ReaderTheme(rawValue: key.stringValue),
                  let choice = try? nested.decode(HighlighterChoice.self, forKey: key)
            else { continue }
            chosen[theme] = choice
        }
        return chosen
    }

    /// Written out by hand because `publisherFamily` must not be persisted:
    /// it is a property of the open book, and storing it would set the next
    /// book in the last one's face.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(typeface, forKey: .typeface)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(lineSpacing, forKey: .lineSpacing)
        try container.encode(theme, forKey: .theme)
        try container.encode(justification, forKey: .justification)
        // The key this replaced, written as well as the new one for a release.
        // A build that predates the three-position setting reads only this, and
        // without it a reader who moves back a build finds their justification
        // silently gone. That build had a switch, so it can be told "justified"
        // or "not", and both `.never` and `.followBook` are honestly "not" —
        // following the book is a thing it cannot do. Coming back up reads
        // `.followBook` rather than the `.never` someone may have chosen, which
        // is the most an older writer can say.
        try container.encode(justification == .always, forKey: .justified)
        try container.encode(pageMargin, forKey: .pageMargin)
        try container.encode(fillsScreen, forKey: .fillsScreen)
        try container.encodeIfPresent(verticalMargin, forKey: .verticalMargin)
        try container.encode(highlightGranularity, forKey: .highlightGranularity)
        try container.encode(followNarration, forKey: .followNarration)
        try container.encode(turnPagesMidSentence, forKey: .turnPagesMidSentence)
        try container.encode(tapToPlay, forKey: .tapToPlay)
        try container.encode(progressDisplay, forKey: .progressDisplay)
        // Written only when there is something to write, so a reader who has
        // touched no highlighter leaves the same blob as before this existed.
        if !highlighters.isEmpty {
            var themes = container.nestedContainer(keyedBy: ThemeKey.self, forKey: .highlighters)
            for (theme, choice) in highlighters {
                try themes.encode(choice, forKey: ThemeKey(theme))
            }
        }
    }

    /// Reads a string-backed case, treating an unrecognised one as absent.
    ///
    /// `decodeIfPresent` still throws when the key is there but the value is
    /// not a known case — so a blob written by a newer build, or one that has
    /// been corrupted, would fail the whole decode and reset every preference.
    /// A value this build does not understand should cost that one setting,
    /// not all of them.
    /// The text sizes a stored setting may hold. Wider than the Text size
    /// stepper's 12...32 and the television's fixed 40, so no size anyone
    /// chose is moved; narrow enough that a page always has a line on it.
    public static let fontSizeRange: ClosedRange<CGFloat> = 8 ... 96

    /// The margin the top and bottom actually use: their own when set, else
    /// the sides'.
    public var effectiveVerticalMargin: CGFloat { verticalMargin ?? pageMargin }

    /// The page margins a stored setting may hold.
    public static let pageMarginRange: ClosedRange<CGFloat> = 0 ... 200

    /// A stored length, bounded to `range`, or `nil` when there is none to
    /// use — absent, of the wrong type, or not a finite number.
    static func clampedLength(_ value: CGFloat?, to range: ClosedRange<CGFloat>) -> CGFloat? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private static func decodeLength(
        from container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys,
        in range: ClosedRange<CGFloat>,
    ) -> CGFloat? {
        // `try?` flattens the doubly-optional result, as in `decodeCase`.
        clampedLength(try? container.decodeIfPresent(CGFloat.self, forKey: key), to: range)
    }

    private static func decodeCase<T: RawRepresentable & Decodable>(
        _ type: T.Type,
        from container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys,
    ) -> T? where T.RawValue == String {
        // `try?` flattens the doubly-optional decodeIfPresent result, so this is
        // already the unwrapped string.
        guard let raw = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
        return T(rawValue: raw)
    }

    /// The face this book is actually set in, once the choice is resolved.
    ///
    /// `nil` for `.publisher` until the book has been opened and its own font
    /// found — and permanently, for a book that ships none.
    public var resolvedFamily: String? {
        switch typeface {
        case .publisher: publisherFamily
        case let .bundled(name), let .custom(name): name
        }
    }

    /// Body font: the chosen face, then the app's own, then the system serif,
    /// so early builds and previews still render. `weight` is honoured only
    /// by the system fallback; a named face is used as it comes.
    ///
    /// Not cached here, deliberately — see `HTMLContentParser.FontCache`, which
    /// caches for the length of one parse. A process-wide cache on this would
    /// be wrong: fonts are registered while the app runs, and the first answer
    /// given is not always the right one for ever.
    public func bodyFont(weight: PlatformFont.Weight = .regular, italic: Bool = false, scale: CGFloat = 1) -> PlatformFont {
        let size = fontSize * scale
        // The chosen face, then the app's own, then the system's. A book that
        // ships no usable font must still be set in something deliberate:
        // falling straight through to the system face changes the look of the
        // page for a setting the reader did not touch.
        for name in [resolvedFamily, Self.defaultFamily].compactMap({ $0 }) {
            guard let face = PlatformFont.upright(family: name, size: size) else { continue }
            return italic ? face.withItalicTrait() : face
        }
        let system = PlatformFont.systemFont(ofSize: size, weight: weight)
        return italic ? system.withItalicTrait() : system
    }

    public var textColor: PlatformColor { PlatformColor(theme.text) }

    /// The ink of a link in the book's text. See `ReaderTheme.link`.
    public var linkColor: PlatformColor { PlatformColor(theme.link) }

    /// The fill behind the narrated sentence, for the page colour in force.
    ///
    /// Resolved here rather than at each call site so the phone, the Mac and
    /// the television all ask one question and get one answer — and so a page
    /// colour with no highlighter of its own still lands on
    /// `ReaderTheme.highlight` rather than on a second copy of that rule.
    public var highlightColor: Color { theme.highlightColor(for: highlighters[theme]) }
}

extension PlatformFont {
    /// The upright, regular member of a family, or nil when the family is
    /// not registered.
    ///
    /// Not `init(name:)`. That takes a PostScript name, and handed a family
    /// name it falls back to *some* member — under concurrent lookups it
    /// handed back Literata-Italic for "Literata" about one time in five, so
    /// a page could be set entirely in italic and the italic trait then had
    /// nothing to add. And not `NSFontManager`, which is a main-thread object
    /// and deadlocked CoreText when the parser asked from two threads.
    /// CoreText descriptor matching is thread-safe and names the member by
    /// its PostScript name, which `init(name:)` resolves unambiguously.
    static func upright(family: String, size: CGFloat) -> PlatformFont? {
        let attributes: [CFString: Any] = [
            kCTFontFamilyNameAttribute: family,
            kCTFontTraitsAttribute: [kCTFontSymbolicTrait: 0] as CFDictionary,
        ]
        let wanted = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let mandatory: Set<CFString> = [kCTFontFamilyNameAttribute, kCTFontTraitsAttribute]
        return fontMatchingLock.withLock {
            guard let matched = CTFontDescriptorCreateMatchingFontDescriptor(wanted, mandatory as CFSet),
                  let name = CTFontDescriptorCopyAttribute(matched, kCTFontNameAttribute) as? String
            else { return nil }
            return PlatformFont(name: name, size: size)
        }
    }

    /// Adds an italic trait where the face has one, otherwise returns self.
    /// Never synthesises an oblique — a faked italic in a serif reading face
    /// looks visibly wrong.
    func withItalicTrait() -> PlatformFont {
        fontMatchingLock.withLock {
            #if canImport(UIKit)
            guard let descriptor = fontDescriptor.withSymbolicTraits(
                fontDescriptor.symbolicTraits.union(.traitItalic),
            ) else { return self }
            return UIFont(descriptor: descriptor, size: pointSize)
            #elseif canImport(AppKit)
            let descriptor = fontDescriptor.withSymbolicTraits(.italic)
            return NSFont(descriptor: descriptor, size: pointSize) ?? self
            #endif
        }
    }

    func withBoldTrait() -> PlatformFont {
        fontMatchingLock.withLock {
            #if canImport(UIKit)
            guard let descriptor = fontDescriptor.withSymbolicTraits(
                fontDescriptor.symbolicTraits.union(.traitBold),
            ) else { return self }
            return UIFont(descriptor: descriptor, size: pointSize)
            #elseif canImport(AppKit)
            // Union, not a bare `.bold`: AppKit's `withSymbolicTraits(_:)` REPLACES
            // the descriptor's traits, so passing the trait alone strips italic
            // from an already-italic face — `<strong><em>` rendered bold upright on
            // the Mac while the identical book was bold italic on iOS.
            let descriptor = fontDescriptor.withSymbolicTraits(
                fontDescriptor.symbolicTraits.union(.bold),
            )
            return NSFont(descriptor: descriptor, size: pointSize) ?? self
            #endif
        }
    }
}

/// One lock around every CoreText descriptor match this file makes.
///
/// `upright`'s note above says descriptor matching is thread-safe, and under
/// load it is not reliably so: the second review wedged the test process at
/// 0 % CPU inside `CTFontDescriptorCreateMatchingFontDescriptor`, entered from
/// two suites at once. That is not only a test problem. This branch moved
/// in-book search off the main actor, so production now asks CoreText from two
/// threads — the search parser on the global executor while `loadChapter`
/// parses on the main actor.
///
/// Every `.serialized` trait in the test tree was documented as the cure for
/// that hang, and is not: the trait serialises the cases *within* one suite,
/// not suites against each other, so two suites that both build a
/// `ReaderStyle` still race. This lock is the guard; the traits are left in
/// place for the ordinary reason — shared static state in a stub — where they
/// have one.
private let fontMatchingLock = NSLock()

public extension ReaderStyle {
    /// Moves a style still sitting on the old default face onto the new one.
    ///
    /// `readerStyle` is persisted as one blob whenever *any* reading setting
    /// changes, so nearly every existing reader has `bundled:Newsreader` stored
    /// whether they ever chose it or not, and simply changing `defaultFamily`
    /// would have reached none of them. Run once, behind a flag.
    ///
    /// The cost, accepted deliberately: someone who really did pick Newsreader
    /// is moved too, because nothing recorded the difference between a choice
    /// and a default. They can pick it back, and it is still in the list.
    func replacingLegacyDefaultFace() -> ReaderStyle {
        guard typeface == .bundled(Self.legacyDefaultFamily) else { return self }
        var moved = self
        moved.typeface = .bundled(Self.defaultFamily)
        return moved
    }
}

public extension ReaderStyleOverride {
    /// The same move, for a book that took the old default as its own.
    func replacingLegacyDefaultFace() -> ReaderStyleOverride {
        guard typeface == .bundled(ReaderStyle.legacyDefaultFamily) else { return self }
        var moved = self
        moved.typeface = .bundled(ReaderStyle.defaultFamily)
        return moved
    }
}
