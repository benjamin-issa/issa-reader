import CoreGraphics
import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import IssaRender
import IssaUI
import SwiftUI
import Testing
import UIKit

@testable import IssaReader_iOS

/// A book whose first chapter ends every paragraph with a note's number, whose
/// second has a link of every other kind, and whose notes are its last file.
@MainActor
enum LinkedBook {
    static let ns = "xmlns:epub=\"http://www.idpf.org/2007/ops\""
    static let sentences = 24

    private static func spoken(_ chapter: Int, _ index: Int) -> String {
        "<span id=\"c\(chapter)s\(index)\">Sentence \(index) of chapter \(chapter), which runs on "
            + "until it has filled a line or two of the page.</span>"
    }

    static var chapters: [TestEPUB.Chapter] {
        let ids = { (chapter: Int) in (0 ..< sentences).map { "c\(chapter)s\($0)" } }
        return [
            .init(
                id: "ch1", title: "Chapter 1",
                body: (0 ..< sentences).map {
                    "<p>\(spoken(1, $0))<a \(ns) epub:type=\"noteref\" id=\"r\($0)\" "
                        + "href=\"notes.xhtml#n\($0)\">\($0)</a></p>"
                }.joined(),
                narrated: ids(1)),
            .init(
                id: "ch2", title: "Chapter 2",
                body: """
                <p>There is <a href="https://example.com/a page?q=1#top">a page on the web</a> about it.</p>
                <p>Or <a href="mailto:someone@example.com?subject=Hello">write to someone</a>.</p>
                <p>Not <a href="issareader://open?book=1">this one</a>, nor
                <a href="http://localhost:8001/">this</a>, nor <a href="javascript:alert(1)">that</a>.</p>
                <p>It is <a href="ch3.xhtml#c3s12">in the third chapter</a>.</p>
                <p>There is a loose one.<a \(ns) epub:type="noteref" href="loose.xhtml#x1">7</a></p>
                <p>And <a href="loose.xhtml#plain">a word</a> with no page.</p>
                """ + (0 ..< sentences).map { "<p>\(spoken(2, $0))</p>" }.joined(),
                narrated: ids(2)),
            .init(
                id: "ch3", title: "Chapter 3",
                body: (0 ..< sentences).map { "<p>\(spoken(3, $0))</p>" }.joined(), narrated: ids(3)),
            .init(
                id: "notes", title: "Notes",
                body: "<section \(ns) epub:type=\"footnotes\">" + (0 ..< sentences).map { index in
                    let more = index == 3
                        ? " See <a epub:type=\"noteref\" href=\"#n4\">note 4</a>, and "
                            + "<a href=\"https://example.org/three\">elsewhere</a>." : ""
                    return "<aside epub:type=\"footnote\" id=\"n\(index)\"><p><a epub:type=\"backlink\" "
                        + "href=\"ch1.xhtml#r\(index)\">\(index)</a> What there is to say of sentence \(index), "
                        + "in a few words of its own.\(more)</p></aside>"
                }.joined() + "</section>"),
        ]
    }

    /// Notes the publisher left out of the reading order.
    static let loose = """
    <?xml version="1.0" encoding="utf-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml" \(ns)><head><title>Loose</title></head><body>
    <aside epub:type="footnote" id="x1"><p>A note with no page of its own.</p></aside>
    <p id="plain">A paragraph with none either.</p>
    </body></html>
    """

    static func epub() -> Data {
        TestEPUB.data(
            chapters: chapters, audio: SilentAudio.wav(seconds: 3 * sentences + 5),
            extras: [("OEBPS/loose.xhtml", Data(loose.utf8))])
    }

    /// Open in chapter one, some pages in, with what it tells everybody kept.
    static func opened() async throws
        -> (model: ReaderModel, told: LinkVisitTests.Told, opening: ReaderOpening) {
        let opening = try ReaderOpening(
            epub: epub(), position: PageMoveTests.place(1, "c1s8", at: ProgressService.now() - 3_600_000))
        let model = opening.model()
        let told = LinkVisitTests.Told()
        model.enqueuePosition = { [weak model] locator, _, origin in
            told.saves.append(.init(
                locator: locator, origin: origin, voice: model?.readalong?.activeEntry?.fragmentID))
            return true
        }
        model.publishReading = { told.widget.append($0) }
        await model.open(pageSize: PageMoveTests.pageSize)
        try #require(model.phase == .ready)
        try #require(model.pageIndex > 0)
        model.setReaderVisible(true)
        return (model, told, opening)
    }
}

/// A finger on a link, and on everything near one.
@Suite("A tap on a link", .serialized)
@MainActor
struct LinkTapTests {
    private let placement = PagePlacement(layout: .standard, sideMargin: 24, topMargin: 0)

    /// The finger, and what the page made of it.
    @MainActor
    private final class Hand {
        let touches: PageTouches
        let turner: PageTurner
        private(set) var followed: [ChapterLink] = []
        private(set) var middles = 0

        init(_ model: ReaderModel) {
            turner = PageTurner(model: model)
            turner.adopt(style: .instant)
            touches = PageTouches(model: model, turner: turner)
        }

        func tap(_ point: CGPoint, zone: ReaderTapZone, in placement: PagePlacement, live: Bool = true) {
            touches.tapped(
                in: zone, at: point, placement: placement,
                onLink: live ? { self.followed.append($0) } : nil) { self.middles += 1 }
        }
    }

    private func rect(_ link: ChapterLink, in model: ReaderModel) throws -> CGRect {
        try #require(model.viewRects(forRange: link.range, placedBy: placement).first)
    }

    enum Which: CaseIterable { case first, middle, last }

    private func link(_ which: Which, in model: ReaderModel) throws -> ChapterLink {
        let links = model.shownLinks
        try #require(links.count >= 3, "a page needs a middle link")
        return switch which {
        case .first: links[0]
        case .middle: links[links.count / 2]
        case .last: links[links.count - 1]
        }
    }

    @Test("a tap on a number follows that one, on every line of the page", arguments: Which.allCases,
          [ReaderTapZone.back, .middle, .forward])
    func onIt(which: Which, zone: ReaderTapZone) async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let here = model.pageKey
        let link = try link(which, in: model)
        let rect = try rect(link, in: model)
        let hand = Hand(model)

        hand.tap(CGPoint(x: rect.midX, y: rect.midY), zone: zone, in: placement)

        #expect(hand.followed == [link])
        #expect(hand.middles == 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.pageKey == here, "the edge turned the page as well")
    }

    /// A line that ends in a number has blank after it to the margin, and a
    /// lookup by the nearest character made all of it the number.
    @Test("the blank after a number that ends a line is the page", arguments: Which.allCases)
    func theBlankAfterIt(which: Which) async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let rect = try rect(link(which, in: model), in: model)
        let hand = Hand(model)

        hand.tap(CGPoint(x: rect.maxX + 40, y: rect.midY), zone: .middle, in: placement)
        #expect(hand.followed.isEmpty)
        #expect(hand.middles == 1)

        // As near as a finger is wide it is the number.
        hand.tap(CGPoint(x: rect.maxX + 12, y: rect.midY), zone: .middle, in: placement)
        #expect(hand.followed.count == 1)
    }

    @Test("a link has less room where a tap turns the page")
    func theEdges() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let page = model.pageIndex
        let rect = try rect(link(.middle, in: model), in: model)
        let hand = Hand(model)

        hand.tap(CGPoint(x: rect.maxX + 6, y: rect.midY), zone: .forward, in: placement)
        #expect(hand.followed.count == 1)

        hand.tap(CGPoint(x: rect.maxX + 12, y: rect.midY), zone: .forward, in: placement)
        #expect(hand.followed.count == 1)
        #expect(await waitUntil { model.pageIndex == page + 1 })
    }

    @Test("a tap on a link lets go of a selection first")
    func aSelectionFirst() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let rect = try rect(link(.middle, in: model), in: model)
        let hand = Hand(model)
        hand.touches.held(at: CGPoint(x: rect.minX - 60, y: rect.midY), in: placement)
        try #require(model.selection != nil)
        hand.touches.released()

        hand.tap(CGPoint(x: rect.midX, y: rect.midY), zone: .middle, in: placement)
        #expect(model.selection == nil)
        #expect(hand.followed.isEmpty)

        hand.tap(CGPoint(x: rect.midX, y: rect.midY), zone: .middle, in: placement)
        #expect(hand.followed.count == 1)
    }

    @Test("with a sheet up, or the switch off, a number is only text")
    func notLive() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let rect = try rect(link(.last, in: model), in: model)
        let point = CGPoint(x: rect.midX, y: rect.midY)
        let hand = Hand(model)

        hand.tap(point, zone: .middle, in: placement, live: false)
        #expect(hand.middles == 1)

        let revision = model.layoutRevision
        model.followsLinks = false
        #expect(await waitUntil { model.layoutRevision != revision })
        hand.tap(point, zone: .middle, in: placement)
        #expect(hand.middles == 2)
        #expect(hand.followed.isEmpty)
    }

    @Test("a page still sliding is at rest before its links are read")
    func aPageMoving() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let turner = PageTurner(model: model)
        turner.width = 340
        turner.adopt(style: .slide)
        let touches = PageTouches(model: model, turner: turner)
        let page = model.pageIndex
        turner.requestTurn(forward: true)
        #expect(await waitUntil { model.pageIndex == page + 1 && turner.scene != nil })
        let link = try link(.middle, in: model)
        let rect = try rect(link, in: model)
        var followed: ChapterLink?

        touches.tapped(
            in: .middle, at: CGPoint(x: rect.midX, y: rect.midY), placement: placement,
            onLink: { followed = $0 }) {}

        #expect(followed == link)
        #expect(turner.scene == nil)
    }

    @Test("beside an open note a tap puts it away, and does nothing else",
          arguments: [ReaderTapZone.back, .middle, .forward])
    func besideANote(zone: ReaderTapZone) async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let here = model.pageKey
        let links = model.shownLinks
        #expect(await model.follow(links[1]) == nil)
        try #require(model.openNote != nil)
        let rect = try rect(links[2], in: model)
        let hand = Hand(model)

        hand.tap(CGPoint(x: rect.midX, y: rect.midY), zone: zone, in: placement)
        try await Task.sleep(for: .milliseconds(50))

        #expect(model.openNote == nil)
        #expect(hand.followed.isEmpty)
        #expect(hand.middles == 0)
        #expect(model.pageKey == here)
    }
}

/// What following a link comes to.
@Suite("Following a link", .serialized)
@MainActor
struct LinkFollowingTests {
    private func link(saying words: String, in model: ReaderModel) throws -> ChapterLink {
        let layout = try #require(model.layout)
        return try #require(layout.links.first {
            (layout.attributedText.string as NSString).substring(with: $0.range) == words
        }, "no link says it")
    }

    private func words(of open: ReaderModel.OpenNote?, in model: ReaderModel) -> String {
        open.map { model.layout(of: $0, width: 300).attributedText.string } ?? ""
    }

    // MARK: - Notes

    @Test("a note's number opens that note, and the page stays", arguments: [0, 1, 2])
    func aNoteOpens(which: Int) async throws {
        let (model, told, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let here = model.pageKey
        let links = model.shownLinks
        let link = [links[0], links[links.count / 2], links[links.count - 1]][which]
        let number = (try #require(model.layout).attributedText.string as NSString).substring(with: link.range)
        let boundary = model.readingBoundary()

        #expect(await model.follow(link) == nil)

        let open = try #require(model.openNote)
        #expect(open.title == "Note \(number)")
        #expect(open.mark == link.range)
        #expect(open.hasPage)
        // Its own words, without the number it opens with.
        #expect(words(of: open, in: model).hasPrefix("What there is to say of sentence \(number),"))
        #expect(model.pageKey == here)
        #expect(model.visit == nil)
        #expect(model.readingBoundary() == boundary)
        #expect(model.readersPlace()?.offset == model.currentPage?.characterRange.location)

        model.closeNote()
        await model.saveProgress()
        #expect(model.openNote == nil)
        #expect(model.pageKey == here)
        #expect(told.saves.isEmpty)
    }

    @Test("a note is set in the reader's own type, and colours")
    func aNotesType() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        #expect(await model.follow(model.shownLinks[1]) == nil)
        let open = try #require(model.openNote)

        let small = model.layout(of: open, width: 300)
        #expect(model.layout(of: open, width: 300) === small, "set again for every drawing")
        #expect(small.contentHeight > 0)
        model.style.fontSize += 8
        let large = model.layout(of: open, width: 300)
        #expect(large !== small)
        #expect(large.contentHeight > small.contentHeight)
        model.style.theme = .night
        let ink = model.layout(of: open, width: 300).attributedText
            .attribute(.foregroundColor, at: 0, effectiveRange: nil) as? PlatformColor
        #expect(ink == model.style.textColor)
    }

    @Test("a link in a note to another note takes its place, in the same panel")
    func aNoteInANote() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 0, fragment: "c1s3")
        #expect(try await model.follow(link(saying: "3", in: model)) == nil)
        let first = try #require(model.openNote)
        let inside = model.layout(of: first, width: 300)
        try #require(inside.links.count == 2)

        // The last of the two leaves the book, and the note stays open.
        #expect(await model.followInNote(inside.links[1])?.absoluteString == "https://example.org/three")
        #expect(model.openNote == first)

        #expect(await model.followInNote(inside.links[0]) == nil)
        let second = try #require(model.openNote)
        #expect(second.id == first.id, "a panel on top of a panel")
        #expect(second.content != first.content)
        #expect(second.mark == first.mark)
        #expect(second.title == "Note 4" || second.title == "Note")
        #expect(words(of: second, in: model).contains("sentence 4,"))
    }

    @Test("Go to note is a visit, and one that is never read on from")
    func goToNote() async throws {
        let (model, told, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let left = (model.chapterIndex, model.pageIndex)
        #expect(await model.follow(model.shownLinks[1]) == nil)
        let boundary = model.readingBoundary()

        await model.goToOpenNote()

        #expect(model.openNote == nil)
        #expect(model.chapterIndex == 3)
        #expect(model.isVisiting)
        for _ in 0 ..< 3 { await model.nextPage() }
        await model.previousPage()
        await model.saveProgress()
        #expect(model.isVisiting)
        #expect(told.saves.isEmpty)
        #expect(model.readingBoundary() == boundary)

        await model.returnFromVisit()
        #expect((model.chapterIndex, model.pageIndex) == left)
    }

    @Test("a note in a file with no pages opens, and has nowhere to go to")
    func aLooseNote() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        let here = model.pageKey
        #expect(try await model.follow(link(saying: "7", in: model)) == nil)
        #expect(words(of: model.openNote, in: model) == "A note with no page of its own.")
        #expect(model.openNote?.hasPage == false)
        await model.goToOpenNote()
        #expect(model.pageKey == here)

        // And a link there that is no note shows what it leads to all the same:
        // no page has it, and the link is marked.
        model.closeNote()
        #expect(try await model.follow(link(saying: "a word", in: model)) == nil)
        #expect(words(of: model.openNote, in: model) == "A paragraph with none either.")
        #expect(model.openNote?.hasPage == false)
        #expect(model.visit == nil)
        #expect(model.pageKey == here)
    }

    @Test("closing the book, or turning the page, puts the note away")
    func whatClosesIt() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        #expect(await model.follow(model.shownLinks[1]) == nil)
        try #require(model.openNote != nil)
        await model.nextPage()
        #expect(model.openNote == nil)
        #expect(model.voiceMovesPage)

        #expect(await model.follow(model.shownLinks[1]) == nil)
        try #require(model.openNote != nil)
        model.setReaderVisible(false)
        #expect(model.openNote == nil)
    }

    // MARK: - A note over a voice

    @Test("the voice reads on under a note without turning the page, which catches up after")
    func aNoteOverTheVoice() async throws {
        let (model, told, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s8", in: 1, of: model)
        #expect(await model.follow(model.shownLinks[1]) == nil)
        let here = model.pageKey
        try #require(model.openNote != nil)

        try await LinkVisitTests.speak("c1s20", in: 1, of: model)
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(model.pageKey == here, "the voice turned the page behind the note")
        #expect(model.openNote != nil)
        #expect(told.saves.last?.locator.locations?.fragments?.first == told.saves.last?.voice)

        model.closeNote()

        #expect(await waitUntil {
            model.readalong?.activeEntry.map {
                model.layout?.page(containingFragment: $0.fragmentID)?.index == model.pageIndex
            } == true && model.pageKey != here
        })
        #expect(model.voiceMovesPage)
    }

    /// The hook that loads the next chapter fires once, as the voice crosses.
    @Test("a voice that crossed into the next chapter under a note is caught up with")
    func aNoteOverACrossing() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s8", in: 1, of: model)
        #expect(await model.follow(model.shownLinks[1]) == nil)
        try await LinkVisitTests.speak("c2s15", in: 2, of: model)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 0)

        model.closeNote()

        #expect(await waitUntil { model.chapterIndex == 1 })
    }

    @Test("closing a note over a voice that has not moved leaves the page alone")
    func aNoteOverAPausedVoice() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        try await PageMoveTests.putVoice(on: "c1s20", in: 1, of: model)
        await model.go(toChapter: 0, fragment: "c1s8")
        let here = model.pageKey
        #expect(await model.follow(model.shownLinks[1]) == nil)
        #expect(model.readersPlace()?.offset == model.currentPage?.characterRange.location)
        model.closeNote()
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.pageKey == here)
    }

    @Test("Play under a note leaves it open; a place named to the voice does not")
    func playUnderANote() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        try await PageMoveTests.putVoice(on: "c1s8", in: 1, of: model)
        #expect(await model.follow(model.shownLinks[1]) == nil)

        await model.togglePlayback()
        #expect(model.isPlaying)
        #expect(model.openNote != nil)

        await model.readalong?.skipBook(by: 8)
        #expect(await waitUntil { model.openNote == nil })
    }

    // MARK: - Everywhere else

    @Test("a web link and an email address are handed to the system, as the book meant them")
    func leavingTheBook() async throws {
        let (model, told, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        model.cancelPendingSave()
        told.saves = []
        let here = model.pageKey

        let web = try await model.follow(link(saying: "a page on the web", in: model))
        #expect(web?.absoluteString == "https://example.com/a%20page?q=1#top")
        // Without the subject: that would be the book's words in the reader's mail.
        let mail = try await model.follow(link(saying: "write to someone", in: model))
        #expect(mail?.absoluteString == "mailto:someone@example.com")

        #expect(model.pageKey == here)
        #expect(model.visit == nil)
        #expect(model.openNote == nil)
        #expect(told.saves.isEmpty)
    }

    @Test("a link the app refuses is not marked, and does nothing if it is followed")
    func refused() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        let layout = try #require(model.layout)
        let text = layout.attributedText.string as NSString
        #expect(layout.links.map { text.substring(with: $0.range) } == [
            "a page on the web", "write to someone", "in the third chapter", "7", "a word",
        ])
        let here = model.pageKey
        for href in ["issareader://open?book=1", "http://localhost:8001/", "javascript:alert(1)", ""] {
            let link = ChapterLink(range: NSRange(location: 0, length: 3), href: href, ordinal: 2, isMarkedNote: false)
            #expect(await model.follow(link) == nil)
        }
        #expect(model.pageKey == here)
        #expect(model.visit == nil)
    }

    @Test("a link to another chapter is a visit to the place it names")
    func toAnotherChapter() async throws {
        let (model, told, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        model.cancelPendingSave()
        await model.saveProgress()
        told.saves = []

        #expect(try await model.follow(link(saying: "in the third chapter", in: model)) == nil)

        #expect(model.isVisiting)
        #expect(model.chapterIndex == 2)
        #expect(model.layout?.page(containingFragment: "c3s12")?.index == model.pageIndex)
        #expect(model.visitReturnTitle?.hasPrefix("Back to") == true)
        await model.saveProgress()
        #expect(told.saves.isEmpty)
    }

    @Test("a link followed from a page the reader has since left is dropped")
    func tooLate() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let link = model.shownLinks[1]
        async let followed = model.follow(link)
        await Task.yield()
        await model.go(toChapter: 2)
        _ = await followed
        #expect(model.openNote == nil)
        #expect(model.chapterIndex == 2)
    }

    // MARK: - VoiceOver, and the keyboard

    @Test("Tab goes down the links on the page, and off either end")
    func theKeyboard() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let links = model.shownLinks
        try #require(links.count >= 3)
        var visited: [ChapterLink] = []
        var here: ChapterLink?
        while let next = model.link(after: here, forward: true) {
            visited.append(next)
            here = next
        }
        #expect(visited == links)
        #expect(model.link(after: links[1], forward: false) == links[0])
        #expect(model.link(after: links[0], forward: false) == nil)
        #expect(model.link(after: nil, forward: false) == links.last)
    }

    @Test("VoiceOver is given every link on the page, by name")
    func spokenLinks() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let layout = try #require(model.layout)
        let numbers = model.shownLinks.map {
            (layout.attributedText.string as NSString).substring(with: $0.range)
        }
        try #require(numbers.count >= 3)
        #expect(model.shownLinks.map(model.spokenName) == numbers.map { "Note \($0)" })

        await model.go(toChapter: 1)
        #expect(model.shownLinks.map(model.spokenName).prefix(3) == [
            "Link: a page on the web", "Link: write to someone", "Link: in the third chapter",
        ])
    }
}

/// "Links and footnotes" in Settings › Reading.
@Suite("The switch for links and footnotes", .serialized)
@MainActor
struct LinksSettingTests {
    @Test("it is on until it is turned off, and stays as it was left")
    func stored() {
        let suite = "links-setting-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = PlaybackSettings(suiteName: suite)
        #expect(settings.followsLinks)
        settings.followsLinks = false
        #expect(!PlaybackSettings(suiteName: suite).followsLinks)
        settings.followsLinks = true
        #expect(PlaybackSettings(suiteName: suite).followsLinks)
    }

    @Test("off takes the marks out of the page being read, and leaves the words and the place")
    func offAndOn() async throws {
        let (model, told, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let layout = try #require(model.layout)
        let text = layout.attributedText.string
        let place = try #require(model.currentPage).characterRange.location
        let mark = try #require(model.shownLinks.first).range
        #expect(await model.follow(model.shownLinks[0]) == nil)
        try #require(model.openNote != nil)

        model.followsLinks = false

        #expect(model.openNote == nil)
        #expect(model.shownLinks.isEmpty, "at once, before the page is drawn again")
        #expect(await waitUntil { model.layout !== layout })
        let plain = try #require(model.layout)
        #expect(plain.links.isEmpty)
        #expect(plain.attributedText.string == text)
        #expect(plain.attributedText.attribute(.issaLink, at: mark.location, effectiveRange: nil) == nil)
        #expect(NSLocationInRange(place, try #require(model.currentPage).characterRange))

        model.followsLinks = true
        #expect(await waitUntil { !model.shownLinks.isEmpty })
        #expect(NSLocationInRange(place, try #require(model.currentPage).characterRange))
        await model.saveProgress()
        #expect(told.saves.isEmpty)
    }

    /// The chapter either side is got ready before it is turned to.
    @Test("the next chapter is not turned to with marks the reader has turned off")
    func theNextChapter() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        model.keepsNeighbours = true
        model.pageIndex = model.pageCount - 1
        model.prefetchNeighbours()
        await model.neighbourSettled(forward: true)
        model.followsLinks = false
        #expect(await waitUntil { model.shownLinks.isEmpty && model.layout?.links.isEmpty == true })
        model.pageIndex = model.pageCount - 1

        await model.nextPage()

        #expect(model.chapterIndex == 1)
        #expect(model.layout?.links.isEmpty == true)
        model.followsLinks = true
        #expect(await waitUntil { model.layout?.links.isEmpty == false })
    }

    @Test("a chapter got ready ahead has its links, and they keep their ink when the page changes colour")
    func aheadAndInNewInk() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        model.keepsNeighbours = true
        model.pageIndex = model.pageCount - 1
        model.prefetchNeighbours()
        await model.neighbourSettled(forward: true)
        await model.nextPage()
        try #require(model.chapterIndex == 1)
        let link = try #require(model.shownLinks.first)

        model.style.theme = .night

        let text = try #require(model.layout).attributedText
        #expect(text.attribute(.foregroundColor, at: link.range.location, effectiveRange: nil) as? PlatformColor
            == model.style.linkColor)
        #expect(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? PlatformColor
            == model.style.textColor)
        #expect(model.style.linkColor != model.style.textColor)
    }

    @Test("a note is a panel in a narrow window and a popover in a wide one, whatever the device",
          arguments: [
              (320.0, NotePresentation.panel), (440, .panel), (507, .panel), (599, .panel),
              (600, .popover), (744, .popover), (956, .popover), (1366, .popover),
          ])
    func panelOrPopover(width: Double, presentation: NotePresentation) {
        #expect(NotePresentation.of(windowWidth: width) == presentation)
    }
}

/// The note itself, in a window with one side kept clear for the cameras, as
/// an iPhone Duo's is when it is held closed.
@Suite("A note beside the cameras", .serialized)
@MainActor
struct NoteBesideTheCamerasTests {
    /// The columns of a picture that anything is drawn in.
    private func inked(_ view: UIView) throws -> (first: CGFloat, last: CGFloat) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let picture = try #require(image.cgImage)
        let width = picture.width, height = picture.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // The page's own colour, from under the note.
        let page = (height - 4) * width * 4 + 4 * (width / 2)
        let columns = (0 ..< width).filter { x in
            (0 ..< height).contains { y in
                let at = (y * width + x) * 4
                return (0 ..< 3).contains { abs(Int(bytes[at + $0]) - Int(bytes[page + $0])) > 40 }
            }
        }
        return (CGFloat(try #require(columns.first)), CGFloat(try #require(columns.last)))
    }

    /// The Duo's cameras' side, and a phone with nothing at its sides.
    @Test("a note's panel keeps its words and its buttons clear of both sides", arguments: [84.0, 0])
    func clearOfBothSides(side: CGFloat) async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        #expect(await model.follow(model.shownLinks[1]) == nil)
        let open = try #require(model.openNote)
        let window = CGSize(width: 466, height: 678)
        let view = ReaderNoteView(
            model: model, open: open, presentation: .panel, window: window, sides: side, onFollow: { _ in })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let shown = UIWindow(windowScene: scene)
        shown.frame = CGRect(x: 0, y: 0, width: window.width, height: 340)
        let host = UIHostingController(rootView: view)
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: side)
        shown.rootViewController = host
        shown.isHidden = false
        defer { shown.isHidden = true }
        shown.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        let ink = try inked(host.view)
        #expect(ink.first >= Metrics.spacing24 - 2, "it is cut off at its left edge")
        #expect(ink.last <= window.width - side - Metrics.spacing24 + 2, "it runs under the cameras")
        #expect(ink.last > window.width - side - 3 * Metrics.spacing24, "it does not fill its room")
    }
}
