import CoreGraphics
import Foundation
import IssaCore
import IssaEPUB
import IssaRender

/// The links in a book's text: which one is under a finger, what following it
/// comes to, and the note one can open over the page.
///
/// A link does one of three things. It leaves for the browser or the mail app,
/// it opens a note over the page, or it takes the reader somewhere else in the
/// book, which is a visit (`ReaderModel+Place.swift`).
extension ReaderModel {
    /// A note open over the page.
    struct OpenNote: Identifiable, Equatable {
        /// The panel it is in, which stays up when a link in one note opens
        /// another in its place.
        let id: Int
        /// Which note, of the ones that panel has held.
        let content: Int
        let note: BookNote
        /// The characters of the chapter that were tapped: the note's mark, and
        /// what a popover points at. The first one's, for a note opened from
        /// another.
        let mark: NSRange

        /// What the panel calls it: "Note 3", by the number the book gave it.
        var title: String { note.marker.map { "Note \($0)" } ?? "Note" }

        /// Whether the note has a page of its own to go to. A book can keep its
        /// notes in a file it left out of the reading order.
        var hasPage: Bool {
            if case .place = note.place { true } else { false }
        }

        static func == (lhs: OpenNote, rhs: OpenNote) -> Bool {
            lhs.id == rhs.id && lhs.content == rhs.content
        }
    }

    /// A note's text, set for one width in one style.
    struct NoteLayout {
        let content: Int
        let width: CGFloat
        let style: ReaderStyle
        let layout: ChapterLayout
    }

    /// How far outside a link's own words a tap still follows it. A note's
    /// number is some eight points across, so this makes it the 44 a finger is
    /// allowed; and little in the strips that turn the page, where the reader
    /// more often means that.
    static func linkReach(in zone: ReaderTapZone) -> CGFloat { zone == .middle ? 18 : 8 }

    // MARK: - On the page

    /// The link a tap on the page is meant for, if any.
    func link(at placed: PagePlacement.PagePoint, reach: CGFloat) -> ChapterLink? {
        guard followsLinks, let layout, let page = page(facing: placed.facing) else { return nil }
        return layout.link(at: placed.point, on: page, reach: reach)
    }

    /// The links on the pages being shown, in reading order.
    var shownLinks: [ChapterLink] {
        guard followsLinks, let layout else { return [] }
        var seen: Set<Int> = []
        return shownPages.flatMap { layout.links(on: $0) }.filter { seen.insert($0.ordinal).inserted }
    }

    /// The link the keyboard goes to next, from the one it is on, or nil past
    /// either end.
    func link(after current: ChapterLink?, forward: Bool) -> ChapterLink? {
        let links = shownLinks
        guard let current, let index = links.firstIndex(of: current) else {
            return forward ? links.first : links.last
        }
        let next = index + (forward ? 1 : -1)
        return links.indices.contains(next) ? links[next] : nil
    }

    /// What VoiceOver calls a link: "Note 3" for a note's number, and for any
    /// other its own words.
    func spokenName(of link: ChapterLink) -> String {
        layout.map { Self.spokenName(of: link, in: $0) } ?? "Link"
    }

    static func spokenName(of link: ChapterLink, in layout: ChapterLayout) -> String {
        guard link.range.length > 0, NSMaxRange(link.range) <= layout.attributedText.length else { return "Link" }
        let text = layout.attributedText.attributedSubstring(from: link.range)
        if let alt = text.attribute(.issaImageAlt, at: 0, effectiveRange: nil) as? String {
            return "Link: \(alt)"
        }
        let words = text.string.replacingOccurrences(of: "\u{FFFC}", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return "Link: image" }
        // A raised number is a note's whether or not the publisher said so.
        let raised = (text.attribute(.baselineOffset, at: 0, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
        guard link.isMarkedNote || raised > 0 else { return "Link: \(words)" }
        return "Note \(words.trimmingCharacters(in: CharacterSet(charactersIn: "[](). ")))"
    }

    // MARK: - Following one

    /// Follows a link on the page.
    ///
    /// - Returns: an address for the system to open, in the reader's browser or
    ///   mail app. Nil when the book has answered the tap itself, and when the
    ///   link leads nowhere, which is nothing to tell the reader about.
    func follow(_ link: ChapterLink) async -> URL? {
        guard followsLinks, let package, package.spine.indices.contains(chapterIndex) else { return nil }
        return await follow(link, in: package.spine[chapterIndex].href, mark: link.range)
    }

    /// Follows a link in the note that is open. Another note takes its place;
    /// notes are never stacked.
    func followInNote(_ link: ChapterLink) async -> URL? {
        guard let openNote else { return nil }
        return await follow(link, in: openNote.note.href, mark: openNote.mark)
    }

    private func follow(_ link: ChapterLink, in document: String, mark: NSRange) async -> URL? {
        guard let package, let target = package.link(link.href, from: document) else { return nil }
        switch target {
        case let .web(address): return address
        case let .mail(address): return URL(string: "mailto:\(address)")
        case .place, .offSpine: break
        }
        // Two files may have to be read to tell a note from a jump, so not on
        // the main actor; and the reader may have done something else by then.
        linkSerial &+= 1
        let asked = (serial: linkSerial, page: pageKey, note: openNote)
        let ordinal = link.ordinal
        let note = await Task.detached(priority: .userInitiated) {
            NoteFinder.note(forLink: ordinal, in: document, of: package)
        }.value
        guard asked.serial == linkSerial, asked.page == pageKey, asked.note == openNote, !scrollIsHeld
        else { return nil }
        if let note {
            open(note, at: mark)
        } else if case let .place(index, fragment) = target {
            await visit(chapter: index, fragment: fragment, isNote: link.isMarkedNote)
        }
        return nil
    }

    // MARK: - A note

    /// Opens a note over the page, or puts it in the panel that is open.
    private func open(_ note: BookNote, at mark: NSRange) {
        openNote = OpenNote(id: openNote?.id ?? linkSerial, content: linkSerial, note: note, mark: mark)
        IssaLog.info("note opened", ["book": book.uuid, "chapter": String(chapterIndex)])
    }

    /// The reader has closed the note, and is back on the page.
    ///
    /// The voice may have read on under it, and the page then goes where it
    /// would have been turned to. The same for a voice stopped since, whose
    /// place was kept (`keepVoicesPlaceBeforeClearing`).
    func closeNote() {
        let kept = readalong?.activeEntry == nil && !followSuspended && !isVisiting ? placeKept : nil
        if putNoteAway() {
            catchUpWithVoice()
        } else if let kept, !isShown(kept), land(on: kept) {
            positionOrigin = .derived
            scheduleSave()
        }
    }

    /// The reader has opened something over the page that is not a note. A link
    /// still being looked up is not what they are waiting for any more, and its
    /// note would come up unbidden when that is closed.
    func forgetLinkBeingFollowed() { linkSerial &+= 1 }

    /// Takes the note off the page, and leaves the page where it is.
    ///
    /// - Returns: whether the voice has read on under it.
    @discardableResult
    func putNoteAway() -> Bool {
        guard openNote != nil else { return false }
        let goes = voiceHasCarriedOn && !followSuspended && !isVisiting
        openNote = nil
        return goes
    }

    /// Sends the page after a voice that read on while something held it still
    /// (`voiceHasGoneOn(since:)`).
    func catchUpWithVoice() {
        guard let entry = readalong?.activeEntry else { return }
        if entry.textHref == currentSpineHref {
            let shown = layout?.page(containingFragment: entry.fragmentID)
                .map { isShown(fragment: entry.fragmentID, on: $0) } ?? false
            guard style.followNarration, !shown else { return }
        }
        Task { await turnToNarration() }
    }

    /// Goes to the page the open note is printed on, which is a visit like any
    /// other but one the reader cannot read on from.
    func goToOpenNote() async {
        guard let open = openNote, case let .place(index, fragment) = open.note.place else { return }
        await visit(chapter: index, fragment: fragment, isNote: true)
        // It may have been on the page already, under the panel.
        if openNote == open { closeNote() }
    }

    /// A note opened, or the last one closed.
    func noteOpennessChanged() {
        if openNote == nil { noteLayout = nil }
        // Already away from the page for another reason, or still.
        guard !followSuspended, !isVisiting else { return }
        if openNote == nil { forgetPlaceKept() } else { voiceWhenKept = voiceAtPage() }
    }

    /// The open note's text, set to a width in the reader's own type and page
    /// colours, as a column of pages short enough to draw one at a time.
    func layout(of open: OpenNote, width: CGFloat) -> ChapterLayout {
        let style = style.layoutProjection
        if let noteLayout, noteLayout.content == open.content, noteLayout.width == width,
           noteLayout.style == style { return noteLayout.layout }
        let width = max(width, 1)
        let images = package.map { ArchiveImageSource(archive: $0.archive) }
        let sheets = styleSheets
        let package = package
        let parsed = HTMLContentParser(
            style: self.style,
            maxImageWidth: width,
            maxImageHeight: Self.noteSliceHeight,
            columnWidth: width,
            loadImage: { images?.image(for: $0) },
            loadStyleSheet: { sheets[$0] },
            isLiveLink: { package?.link($0, from: open.note.href) != nil },
        ).parse(elements: open.note.elements, in: open.note.document, baseHref: open.note.href)
        let layout = ChapterLayout(text: parsed.text, fragmentRanges: parsed.fragmentRanges, links: parsed.links)
        layout.layout(pageSize: CGSize(width: width, height: Self.noteSliceHeight))
        noteLayout = NoteLayout(content: open.content, width: width, style: style, layout: layout)
        return layout
    }

    /// One drawing can only be so tall, and a long note in large type is taller.
    private static let noteSliceHeight: CGFloat = 900

    // MARK: - The switch

    /// "Links and footnotes" was turned on or off with a book open: its marks
    /// are part of the chapter's type, so the chapter is set again, on the same
    /// words.
    func linksSettingChanged() {
        if !followsLinks { closeNote() }
        dropNeighbours()
        setAgain(reparsing: true)
    }
}
