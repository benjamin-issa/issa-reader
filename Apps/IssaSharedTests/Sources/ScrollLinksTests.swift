import CoreGraphics
import Foundation
import IssaCore
import IssaPlayback
import IssaRender
import SwiftUI
import Testing
import UIKit

@testable import IssaReader_iOS

/// The scrolling page in a window, with a hand on it and the links live: what
/// `ReaderView` puts on screen, less its bars.
@MainActor
final class ScrollScreen {
    let model: ReaderModel
    let window: UIWindow
    let scrollView: UIScrollView
    let scroller: ChapterScroller
    let touches: PageTouches
    let placement: PagePlacement
    private(set) var followed: [ChapterLink] = []
    private(set) var middles = 0
    /// Whether a link that is tapped is followed, or only noted.
    var follows = true

    init(_ model: ReaderModel) throws {
        self.model = model
        let above = Scrolling.setting.above
        let column = ScrollColumn(x: 24, width: Scrolling.size.width)
        placement = PagePlacement(column: column, above: above)
        touches = PageTouches(model: model, turner: PageTurner(model: model))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(
            x: 0, y: 0, width: Scrolling.size.width + 48,
            height: Scrolling.size.height + above + Scrolling.setting.below)
        final class Heard {
            var link: (ChapterLink) -> Void = { _ in }
            var middle: () -> Void = {}
        }
        let heard = Heard()
        let host = UIHostingController(rootView: ReaderScrollView(
            model: model, touches: touches, column: column, placement: placement, scroll: Scrolling.setting,
            topExtension: above, readsAloud: false, onLink: { heard.link($0) }) { _ in heard.middle() }
            .ignoresSafeArea())
        host.safeAreaRegions = []
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        func find(_ view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap(find).first
        }
        scrollView = try #require(find(host.view))
        scroller = try #require(scrollView.delegate as? ChapterScroller)
        heard.link = { [weak self] link in
            guard let self else { return }
            followed.append(link)
            guard follows else { return }
            Task { _ = await model.follow(link) }
        }
        heard.middle = { [weak self] in self?.middles += 1 }
    }

    func close() { window.isHidden = true }

    /// A finger taking the page to a height and leaving it there.
    func scroll(to top: CGFloat) {
        scrollView.delegate?.scrollViewWillBeginDragging?(scrollView)
        let offset = top - Scrolling.setting.above
        scrollView.contentOffset.y = (scrollView.contentOffset.y + offset) / 2
        scrollView.contentOffset.y = offset
        scrollView.delegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: false)
    }

    /// A tap, at a point in the page view.
    func tap(_ point: CGPoint) {
        scroller.tapped(at: CGPoint(x: point.x, y: point.y + Scrolling.setting.above))
    }

    /// Where a stretch of the chapter is in the page view, worked out from the
    /// whole chapter and how far it is scrolled, and from nothing the app asks.
    func rect(_ range: NSRange) throws -> CGRect {
        let layout = try #require(model.layout)
        let whole = layout.page(touching: 0, height: layout.contentHeight.rounded(.up))
        let rect = try #require(layout.rects(forRange: range, on: whole).first)
        let top = scrollView.contentOffset.y + Scrolling.setting.above
        return rect.offsetBy(dx: 24, dy: -top)
    }
}

extension LinkedBook {
    /// The same book, scrolling, at a paragraph of a chapter, with its links
    /// live and nothing left to save.
    static func scrolling(
        chapter: Int = 0, fragment: String? = nil, scrolls: Bool = true, style: ReaderStyle = ReaderStyle(),
    ) async throws -> (model: ReaderModel, opening: ReaderOpening, saves: Scrolling.Saves) {
        let (model, opening, saves) = try await Scrolling.opened(epub(), scrolls: scrolls, style: style)
        await model.go(toChapter: chapter, fragment: fragment)
        model.cancelPendingSave()
        await model.saveProgress()
        saves.made = []
        return (model, opening, saves)
    }
}

@Suite("A tap on a link, in a chapter that scrolls", .serialized)
@MainActor
struct ScrollLinkTests {
    enum Which: CaseIterable { case cut, middle, last }

    private func number(_ link: ChapterLink, in model: ReaderModel) throws -> String {
        (try #require(model.layout).attributedText.string as NSString).substring(with: link.range)
    }

    /// The links whose whole line is between the bars.
    private func inView(_ screen: ScrollScreen) throws -> [ChapterLink] {
        try #require(screen.model.layout).links.filter {
            guard let rect = try? screen.rect($0.range) else { return false }
            return rect.minY >= 0 && rect.maxY <= Scrolling.size.height
        }
    }

    /// Scrolled so that the line the sixth number ends is cut by the top.
    private func screenWithACutLine(_ model: ReaderModel) throws -> (screen: ScrollScreen, cut: ChapterLink) {
        let screen = try ScrollScreen(model)
        let layout = try #require(model.layout)
        let cut = layout.links[5]
        screen.scroll(to: layout.offset(ofCharacter: cut.range.location) + 9)
        let first = try Scrolling.firstLine(model)
        try #require(first > cut.range.location, "the line is not cut")
        return (screen, cut)
    }

    @Test("it opens that link's note, on every line of the screen, and the page stays", arguments: Which.allCases)
    func opensItsNote(which: Which) async throws {
        let (model, opening, saves) = try await LinkedBook.scrolling()
        defer { opening.tearDown() }
        let (screen, cut) = try screenWithACutLine(model)
        defer { screen.close() }
        let links = try inView(screen)
        try #require(links.count >= 3)
        let link = switch which {
        case .cut: cut
        case .middle: links[links.count / 2]
        case .last: links[links.count - 1]
        }
        let rect = try screen.rect(link.range)
        await model.saveProgress()
        let written = saves.made.count
        let top = model.scrollTop, offset = screen.scrollView.contentOffset, landing = model.landing?.serial
        let boundary = model.readingBoundary()

        // What a popover is hung from is where the mark is seen.
        let mark = try #require(model.viewRects(forRange: link.range, placedBy: screen.placement).first)
        #expect(abs(mark.minY - rect.minY) < 1 && abs(mark.minX - rect.minX) < 1)

        screen.tap(CGPoint(x: rect.midX, y: rect.midY))

        #expect(screen.followed == [link])
        #expect(await waitUntil { model.openNote != nil })
        #expect(model.openNote?.mark == link.range)
        #expect(try model.openNote?.title == "Note \(number(link, in: model))")
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.scrollTop == top)
        #expect(screen.scrollView.contentOffset == offset, "the page moved behind the note")
        #expect(model.landing?.serial == landing)
        #expect(model.readingBoundary() == boundary)
        #expect(!model.isVisiting)
        await model.saveProgress()
        #expect(saves.made.count == written)

        // Beside it, a tap puts it away and does nothing else.
        let other = try screen.rect(links[0].range)
        screen.tap(CGPoint(x: other.midX, y: other.midY))
        #expect(model.openNote == nil)
        #expect(screen.followed.count == 1)
        #expect(screen.middles == 0)
        #expect(model.scrollTop == top)
    }

    /// Every word a link, so that every line has one at each of its ends.
    private static let allLinks = TestEPUB.data(chapters: [
        .init(id: "ch1", title: "Chapter 1", body: (0 ..< 40).map { paragraph in
            "<p>" + (0 ..< 24).map { _ in "<a href=\"#p0\">lamp</a>" }.joined(separator: " ")
                + "</p><p id=\"p\(paragraph)\">A line with none.</p>"
        }.joined()),
    ])

    /// A page that turns gives a link little room at its edges, for the taps
    /// that turn it. There are none here.
    @Test("it has a finger's room round it, out to the edges of the screen", arguments: Which.allCases)
    func reach(which: Which) async throws {
        let (model, opening, _) = try await Scrolling.opened(Self.allLinks)
        defer { opening.tearDown() }
        let screen = try ScrollScreen(model)
        defer { screen.close() }
        screen.follows = false
        let layout = try #require(model.layout)
        let cut = layout.lineBoxes[30]
        screen.scroll(to: cut.top + 9)
        let onScreen = try layout.links.map { (link: $0, rect: try screen.rect($0.range)) }
            .filter { $0.rect.midY > 0 && $0.rect.midY < Scrolling.size.height }
        let zone = { (x: CGFloat) in ReaderTapZone.of(x: x, pageWidth: Scrolling.size.width, margin: 24) }
        // The lines that run from edge to edge, where a page would turn.
        let lines = Set(onScreen.map(\.rect.midY)).sorted().filter { height in
            let line = onScreen.filter { $0.rect.midY == height }.map(\.rect)
            return zone((line.map(\.minX).min() ?? 0) - 12) == .back
                && zone((line.map(\.maxX).max() ?? 0) + 12) == .forward
        }
        try #require(lines.count > 6)
        try #require(lines[0] == onScreen[0].rect.midY && onScreen[0].rect.minY < 0, "the first line is not cut")
        let height = switch which {
        case .cut: lines[0]
        case .middle: lines[lines.count / 2]
        case .last: lines[lines.count - 1]
        }
        let line = onScreen.filter { $0.rect.midY == height }
        let first = try #require(line.min { $0.rect.minX < $1.rect.minX })
        let last = try #require(line.max { $0.rect.minX < $1.rect.minX })
        for (end, x) in [(first, first.rect.minX - 12), (last, last.rect.maxX + 12)] {
            screen.tap(CGPoint(x: x, y: end.rect.midY))
            #expect(screen.followed.last == end.link)
        }
        #expect(screen.followed.count == 2)
        #expect(screen.middles == 0)
    }

    @Test("the last line's number is the note's, and under it the words at the end go on to the next chapter")
    func atTheEnd() async throws {
        let (model, opening, _) = try await LinkedBook.scrolling()
        defer { opening.tearDown() }
        let screen = try ScrollScreen(model)
        defer { screen.close() }
        screen.scroll(to: model.scrollExtent.furthest)
        let link = try #require(model.layout?.links.last)
        let rect = try screen.rect(link.range)

        // Under the line, where the footer already is.
        screen.tap(CGPoint(x: rect.midX, y: rect.maxY + 6))
        #expect(screen.followed == [link])
        #expect(await waitUntil { model.openNote != nil })

        // The footer with a note open: that is put away, and no more.
        let footer = CGPoint(x: 194, y: rect.maxY + 60)
        screen.tap(footer)
        #expect(model.openNote == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 0)

        screen.tap(footer)
        #expect(await waitUntil { model.chapterIndex == 1 })
        #expect(screen.followed.count == 1)
    }

    @Test("a link to another chapter is a visit there, with what it names at the top")
    func toAPlace() async throws {
        let (model, opening, saves) = try await LinkedBook.scrolling(chapter: 1)
        defer { opening.tearDown() }
        let screen = try ScrollScreen(model)
        defer { screen.close() }
        let link = try #require(model.layout?.links.first {
            try number($0, in: model) == "in the third chapter"
        })
        let rect = try screen.rect(link.range)

        screen.tap(CGPoint(x: rect.midX, y: rect.midY))

        #expect(await waitUntil { model.chapterIndex == 2 })
        #expect(model.isVisiting)
        #expect(model.visitReturnTitle?.hasPrefix("Back to") == true)
        let line = try Scrolling.firstLine(model)
        #expect(model.layout?.fragmentRange(for: "c3s12")?.location == line)
        await model.saveProgress()
        #expect(saves.made.isEmpty)
    }

    /// A drag that begins as the answer arrives is the last thing the reader did.
    @Test("a note is not opened over a page that is moving by then")
    func overAMovingPage() async throws {
        let (model, opening, _) = try await LinkedBook.scrolling()
        defer { opening.tearDown() }
        let link = model.shownLinks[1]
        async let followed = model.follow(link)
        await Task.yield()
        model.readerScrolled(to: model.scrollTop + 12)
        _ = await followed
        #expect(model.openNote == nil)
        model.readerScrollSettled()
    }

    // MARK: - Links that lead nowhere

    private static let lost = TestEPUB.data(chapters: [
        .init(id: "ch1", title: "Chapter 1", body: (0 ..< 40).map { "<p>\(prose($0))</p>" }.joined()
            + "<p>A place <a href=\"#nowhere\">in this chapter</a>, one <a href=\"ch2.xhtml#nowhere\">in the next</a>, "
            + "and <a xmlns:epub=\"http://www.idpf.org/2007/ops\" epub:type=\"noteref\" href=\"#gone\">9</a>.</p>"
            + (40 ..< 80).map { "<p>\(prose($0))</p>" }.joined()),
        .init(id: "ch2", title: "Chapter 2", body: (0 ..< 40).map { "<p>\(prose($0))</p>" }.joined()),
    ])

    private static func prose(_ index: Int) -> String {
        "Line \(index) of a chapter in which nothing is said, at enough length to fill the page."
    }

    @Test("a link to an id the open chapter does not have does nothing; in another chapter it leads to the top, as a visit",
          arguments: [true, false])
    func toAMissingId(scrolls: Bool) async throws {
        let (model, opening, saves) = try await Scrolling.opened(Self.lost, scrolls: scrolls)
        defer { opening.tearDown() }
        let layout = try #require(model.layout)
        let links = layout.links
        try #require(links.count == 3)
        await model.go(toChapter: 0, charOffset: links[0].range.location, marking: 1)
        model.clearSelection()
        model.cancelPendingSave()
        await model.saveProgress()
        saves.made = []
        let here = model.pageKey, top = model.scrollTop
        let place = try #require(model.placeOnScreen()).locator

        for link in [links[0], links[2]] {
            #expect(await model.follow(link) == nil)
            #expect(model.pageKey == here && model.scrollTop == top, "the page moved for a link that leads nowhere")
            #expect(model.visit == nil)
            #expect(model.openNote == nil)
        }

        #expect(await model.follow(links[1]) == nil)
        #expect(model.chapterIndex == 1)
        #expect(model.pageIndex == 0 && model.scrollTop == 0)
        #expect(model.isVisiting)
        await model.saveProgress()
        #expect(saves.made.isEmpty)
        await model.returnFromVisit()
        #expect(try #require(model.placeOnScreen()).locator == place)
        #expect(model.scrollTop == top)
    }
}

@Suite("The reader's place while a link has them elsewhere, in a chapter that scrolls", .serialized)
@MainActor
struct ScrollVisitPlaceTests {
    /// Open at a line in the middle of chapter one, saved.
    private func reading() async throws
        -> (model: ReaderModel, opening: ReaderOpening, saves: Scrolling.Saves, line: Int, top: CGFloat)
    {
        let (model, opening, saves) = try await Scrolling.opened()
        Scrolling.hand(model, to: 1500)
        let line = try Scrolling.firstLine(model)
        // On the line exactly, which is where Back will put it.
        Scrolling.hand(model, to: try #require(model.layout).top(openingOn: line))
        model.cancelPendingSave()
        await model.saveProgress()
        saves.made = []
        return (model, opening, saves, line, model.scrollTop)
    }

    /// A sentence that begins so far from the top of the screen, in points.
    private func sentence(_ distance: ClosedRange<CGFloat>, in model: ReaderModel) throws -> String {
        let layout = try #require(model.layout)
        return try #require((0 ..< Scrolling.sentences).map { "c1s\($0)" }.first {
            guard let range = layout.fragmentRange(for: $0) else { return false }
            return distance.contains(layout.offset(ofCharacter: range.location) - model.scrollTop)
        }, "no sentence begins there")
    }

    enum Led: CaseIterable { case aLittleUp, aLittleDown, farUp, anotherChapter }

    private func visit(_ led: Led, isNote: Bool = false, in model: ReaderModel) async throws {
        let (chapter, fragment) = switch led {
        case .aLittleUp: (0, try sentence(-380 ... -200, in: model))
        case .aLittleDown: (0, try sentence(480 ... 640, in: model))
        case .farUp: (0, "c1s0")
        case .anotherChapter: (1, "c2s20")
        }
        #expect(await model.visit(chapter: chapter, fragment: fragment, isNote: isNote))
        let layout = try #require(model.layout)
        let landed = try #require(layout.fragmentRange(for: fragment)).location
        #expect(model.scrollTop == model.scrollExtent.clamped(layout.top(openingOn: landed)))
    }

    @Test("less than a screen from where it led is a look, however near that is to their place, and Back is the same line",
          arguments: Led.allCases, [false, true])
    func looking(led: Led, isNote: Bool) async throws {
        let (model, opening, saves, line, top) = try await reading()
        defer { opening.tearDown() }
        let boundary = try #require(model.readingBoundary())
        let progress = model.placeProgress

        try await visit(led, isNote: isNote, in: model)
        try #require(model.isVisiting, "the link was over as soon as it was followed")
        #expect(model.scrollTop != top || model.chapterIndex != 0)
        let landed = model.scrollTop
        // A nudge towards their place and back, and most of a screen away.
        let height = Scrolling.size.height
        let steps: [CGFloat] = led == .aLittleUp ? [12, -8, -height * 0.7] : [-12, 8, height * 0.7]
        for step in steps {
            Scrolling.hand(model, to: landed + step)
            #expect(model.isVisiting, "over after \(step) points")
            #expect(model.readingBoundary() == boundary, "Ask may read past the reader's place")
            #expect(model.placeProgress == progress)
        }
        // Going to the background, as well as the debounce.
        await model.saveProgress()
        #expect(saves.made.isEmpty)
        #expect(model.visitReturnTitle != nil)
        #expect(model.askHighlight() == nil)

        await model.returnFromVisit()
        let back = try Scrolling.firstLine(model)
        #expect(back == line)
        #expect(model.chapterIndex == 0 && model.scrollTop == top)
        #expect(model.visit == nil)
        await model.saveProgress()
        #expect(saves.made.isEmpty)
        #expect(model.readingBoundary() == boundary)
    }

    @Test("however far the notes are scrolled, or past their chapter, they are not the reader's place")
    func aNoteNeverIs() async throws {
        let (model, opening, saves, line, _) = try await reading()
        defer { opening.tearDown() }
        let boundary = try #require(model.readingBoundary())
        try await visit(.anotherChapter, isNote: true, in: model)
        for share in [0.9, 0.1, 0.6] {
            Scrolling.hand(model, to: model.scrollExtent.furthest * share)
            #expect(model.isVisiting)
        }
        #expect(await model.turnChapter(forward: true))
        #expect(model.chapterIndex == 2)
        Scrolling.hand(model, to: 900)
        #expect(model.isVisiting)
        #expect(model.readingBoundary() == boundary)
        await model.saveProgress()
        #expect(saves.made.isEmpty)
        await model.returnFromVisit()
        let back = try Scrolling.firstLine(model)
        #expect(model.chapterIndex == 0 && back == line)
    }

    /// Nobody scrolls back to a line exactly, and a visit that waited for that
    /// would never save again: the notes' own page is not read on from.
    @Test("scrolled back by hand to about where they were, the visit is over and reading is saved again",
          arguments: [-120, -50, 50, 150] as [CGFloat], [true, false])
    func backByHand(off: CGFloat, isNote: Bool) async throws {
        let (model, opening, saves, _, top) = try await reading()
        defer { opening.tearDown() }
        try await visit(.farUp, isNote: isNote, in: model)
        try #require(model.isVisiting)
        // Without a rest on the way.
        Scrolling.hand(model, to: top + off)
        #expect(!model.isVisiting)
        await model.saveProgress()
        let line = try Scrolling.firstLine(model)
        #expect(saves.made.last?.locator.locations?.charOffset == line)
        #expect(saves.made.last?.origin == .chosen)
    }

    @Test("scrolled past where they were in one throw, the visit is over too")
    func pastIt() async throws {
        let (model, opening, saves, _, top) = try await reading()
        defer { opening.tearDown() }
        try await visit(.aLittleUp, isNote: true, in: model)
        try #require(model.isVisiting)
        Scrolling.hand(model, to: top + 420)
        #expect(!model.isVisiting)
        await model.saveProgress()
        let line = try Scrolling.firstLine(model)
        #expect(saves.made.last?.locator.locations?.charOffset == line)
    }

    @Test("going on to the next chapter by its end is reading on", arguments: [true, false])
    func thePull(forward: Bool) async throws {
        let (model, opening, saves, _, _) = try await reading()
        defer { opening.tearDown() }
        try await visit(.anotherChapter, in: model)
        #expect(await model.turnChapter(forward: forward))
        #expect(model.isVisiting == false)
        await model.saveProgress()
        let line = try Scrolling.firstLine(model)
        #expect(saves.made.last?.locator.href == PageMoveTests.href(forward ? 3 : 1))
        #expect(saves.made.last?.locator.locations?.charOffset == line)
        #expect(saves.made.last?.origin == .chosen)
    }

    @Test("a note's own link back to its mark is the way back to the line they were on")
    func theBacklink() async throws {
        let (model, opening, saves) = try await LinkedBook.scrolling(fragment: "c1s8")
        defer { opening.tearDown() }
        let line = try Scrolling.firstLine(model), top = model.scrollTop
        let marks = model.shownLinks
        let mark = marks[marks.count - 2]
        #expect(await model.follow(mark) == nil)
        await model.goToOpenNote()
        #expect(model.chapterIndex == 3)
        try #require(model.isVisiting)
        // The first link in view is the number the note opens with.
        let backlink = try #require(model.shownLinks.first)
        #expect(await model.follow(backlink) == nil)

        #expect(model.chapterIndex == 0)
        let back = try Scrolling.firstLine(model)
        #expect(back == line && model.scrollTop == top)
        #expect(!model.isVisiting)
        await model.saveProgress()
        #expect(saves.made.isEmpty)
    }

    @Test("closing the book there leaves it on their line, though that was in view", arguments: Led.allCases)
    func closing(led: Led) async throws {
        let (model, opening, saves, line, _) = try await reading()
        defer { opening.tearDown() }
        try await visit(led, in: model)
        model.setReaderVisible(false)
        await model.saveProgress()
        let back = try Scrolling.firstLine(model)
        #expect(model.chapterIndex == 0 && back == line)
        #expect(saves.made.isEmpty)
    }

    @Test("what a link names in full view moves nothing")
    func inFront() async throws {
        let (model, opening, _, _, top) = try await reading()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 0, fragment: try sentence(120 ... 300, in: model)))
        #expect(model.scrollTop == top)
        #expect(model.visit == nil)
    }

    // MARK: - For a reader who cannot see it

    /// The page is one element, so what can be done with it is what is named:
    /// `PageAccessibility` offers these, whichever way the chapter is read.
    @Test("the links in view and the way back are there to be named, wherever the page is scrolled to")
    func spokenActions() async throws {
        let (model, opening, _) = try await LinkedBook.scrolling(fragment: "c1s8")
        defer { opening.tearDown() }
        for top in [model.scrollTop, model.scrollTop + 333] {
            Scrolling.hand(model, to: top)
            let layout = try #require(model.layout)
            let whole = layout.links.filter { link in
                layout.heights(of: link.range).map { model.scrollExtent.isWhole($0, from: model.scrollTop) } == true
            }
            try #require(whole.count > 3)
            let names = model.shownLinks.map(model.spokenName(of:))
            #expect(whole.allSatisfy { names.contains(model.spokenName(of: $0)) })
            #expect(names.contains("Note \(whole.count / 2 + whole[0].ordinal)"), "the middle one by its number")
        }

        #expect(await model.visit(chapter: 1, fragment: "c2s17"))
        #expect(model.isScrolling && model.hasChapter(forward: true) && model.hasChapter(forward: false))
        #expect(model.visitReturnTitle?.hasPrefix("Back to ") == true)
        await model.returnFromVisit()
        #expect(model.chapterIndex == 0 && model.visitReturnTitle == nil)
    }

    // MARK: - Choosing another layout meanwhile

    @Test("Pages chosen while looking, or Scroll, keeps the visit and their place", arguments: [true, false])
    func layoutDuringAVisit(scrolls: Bool) async throws {
        let (model, opening, saves) = try await Scrolling.opened(scrolls: scrolls)
        defer { opening.tearDown() }
        await model.go(toChapter: 0, fragment: "c1s14")
        model.cancelPendingSave()
        await model.saveProgress()
        saves.made = []
        let place = try #require(model.readersPlace()), boundary = model.readingBoundary()
        let start = try #require(place.offset)
        #expect(await model.visit(chapter: 1, fragment: "c2s17"))

        for turn in 0 ..< 3 {
            let toScroll = turn.isMultiple(of: 2) != scrolls
            await model.show(toScroll ? Scrolling.setting : nil, size: Scrolling.size)
            #expect(model.isScrolling == toScroll)
            #expect(model.isVisiting)
            #expect(model.chapterIndex == 1)
            #expect(model.readersPlace()?.locator == place.locator)
            #expect(model.readingBoundary() == boundary)
            if toScroll {
                // The link's own line can be a whole page below the top of the
                // page it was on, and that is not reading on.
                Scrolling.hand(model, to: model.scrollTop + 30)
                #expect(model.isVisiting, "a nudge was taken for a screen")
            }
        }
        await model.saveProgress()
        #expect(saves.made.isEmpty)

        await model.returnFromVisit()
        #expect(model.chapterIndex == 0)
        let page = try #require(model.currentPage).characterRange
        #expect(NSLocationInRange(start, page))
        if model.isScrolling { #expect(page.location == start) }
        #expect(model.visit == nil)
    }

    @Test("a visit begun in pages and gone on with scrolling is adopted a screen from there")
    func adoptedAfterChanging() async throws {
        let (model, opening, saves) = try await Scrolling.opened(scrolls: false)
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 1, fragment: "c2s17"))
        await model.show(Scrolling.setting, size: Scrolling.size)
        let from = model.scrollTop
        Scrolling.hand(model, to: from + Scrolling.size.height * 0.9)
        #expect(model.isVisiting)
        Scrolling.hand(model, to: from + Scrolling.size.height * 1.1)
        #expect(!model.isVisiting)
        await model.saveProgress()
        #expect(saves.made.last?.locator.href == PageMoveTests.href(2))
    }

    @Test("Pages chosen under an open note, or Scroll, keeps the note and the place", arguments: [true, false])
    func layoutUnderANote(scrolls: Bool) async throws {
        let (model, opening, saves) = try await LinkedBook.scrolling(fragment: "c1s8", scrolls: scrolls)
        defer { opening.tearDown() }
        let start = try #require(model.currentPage).characterRange.location
        #expect(await model.follow(model.shownLinks[1]) == nil)
        let open = try #require(model.openNote)
        for turn in 0 ..< 3 {
            let toScroll = turn.isMultiple(of: 2) != scrolls
            await model.show(toScroll ? Scrolling.setting : nil, size: Scrolling.size)
            #expect(model.openNote == open)
            #expect(NSLocationInRange(start, try #require(model.currentPage).characterRange))
        }
        model.closeNote()
        await model.saveProgress()
        #expect(saves.made.isEmpty)
        #expect(NSLocationInRange(start, try #require(model.currentPage).characterRange))
    }
}

@Suite("A note open over a chapter that scrolls", .serialized)
@MainActor
struct ScrollNoteTests {
    /// The voice on a sentence in view, and the second note on screen open.
    private func openNote(playing: String = "c1s8") async throws
        -> (model: ReaderModel, opening: ReaderOpening, saves: Scrolling.Saves, screen: ScrollScreen)
    {
        let (model, opening, saves) = try await LinkedBook.scrolling(fragment: "c1s8")
        try await LinkVisitTests.speak(playing, in: 1, of: model)
        let screen = try ScrollScreen(model)
        #expect(await model.follow(model.shownLinks[1]) == nil)
        try #require(model.openNote != nil)
        return (model, opening, saves, screen)
    }

    @Test("the voice reads on under it without moving the page, which goes after it when the note is closed")
    func theVoiceUnderIt() async throws {
        let (model, opening, saves, screen) = try await openNote()
        defer { opening.tearDown(); screen.close() }
        let top = model.scrollTop, offset = screen.scrollView.contentOffset
        try await LinkVisitTests.speak("c1s20", in: 1, of: model)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.scrollTop == top && screen.scrollView.contentOffset == offset)
        #expect(model.openNote != nil)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(saves.made.last?.locator.locations?.fragments?.first?.hasPrefix("c1s2") == true)

        model.closeNote()
        #expect(await waitUntil { model.scrollTop != top })
        #expect(model.voiceMovesPage)
    }

    @Test("scrolling the page puts it away, and the page stays in the reader's hand")
    func scrolling() async throws {
        let (model, opening, _, screen) = try await openNote()
        defer { opening.tearDown(); screen.close() }
        try await LinkVisitTests.speak("c1s20", in: 1, of: model)
        let top = model.scrollTop

        let delegate = try #require(screen.scrollView.delegate)
        delegate.scrollViewWillBeginDragging?(screen.scrollView)
        screen.scrollView.contentOffset.y -= 60
        #expect(model.openNote == nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(abs(model.scrollTop - top + 60) < 1, "the page went to the voice from under the finger")
        delegate.scrollViewDidEndDragging?(screen.scrollView, willDecelerate: false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(abs(model.scrollTop - top + 60) < 1, "and when it lifted")
        // The voice is somewhere below, and keeps the place.
        #expect(model.followSuspended)
        #expect(!model.voiceMovesPage)
    }

    @Test("pulled at and let go where it was, the page goes after the voice as closing the note would send it")
    func bounced() async throws {
        let (model, opening, _, screen) = try await openNote()
        defer { opening.tearDown(); screen.close() }
        try await LinkVisitTests.speak("c1s20", in: 1, of: model)
        let top = model.scrollTop
        model.readerScrolled(to: top + 9)
        model.readerScrolled(to: top)
        #expect(model.openNote == nil)
        model.readerScrollSettled()
        #expect(await waitUntil { model.scrollTop > top + 100 })
        #expect(!model.followSuspended)
    }

    @Test("a screen on by a key puts it away as well, and stays where it went")
    func aScreenOn() async throws {
        let (model, opening, _, screen) = try await openNote()
        defer { opening.tearDown(); screen.close() }
        let top = model.scrollTop
        try await LinkVisitTests.speak("c1s1", in: 1, of: model)
        model.scrollAScreen(forward: true)
        let there = model.scrollTop
        #expect(there > top)
        #expect(model.openNote == nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.scrollTop == there)
    }

    @Test("neither end of the chapter can be pulled past while it is open")
    func thePull() async throws {
        let (model, opening, _) = try await LinkedBook.scrolling(chapter: 0)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest)
        #expect(model.endsToPull == [.bottom], "the first chapter has none before it")
        #expect(await model.follow(try #require(model.shownLinks.last)) == nil)
        try #require(model.openNote != nil)
        #expect(model.endsToPull.isEmpty)
        model.closeNote()
        #expect(model.endsToPull == [.bottom])
        await model.go(toChapter: 1)
        #expect(model.endsToPull == [.top])
        Scrolling.hand(model, to: 300)
        #expect(model.endsToPull.isEmpty)
    }

    /// The reader went there by themselves while the voice read on elsewhere,
    /// or was with it when it left.
    @Test("closed, it sends the page to the next chapter only after a voice that went there from this one",
          arguments: [true, false], [true, false])
    func intoAnotherChapter(scrolls: Bool, voiceWasHere: Bool) async throws {
        let (model, opening, _) = try await LinkedBook.scrolling(fragment: "c1s8", scrolls: scrolls)
        defer { opening.tearDown() }
        if voiceWasHere {
            try await LinkVisitTests.speak("c1s8", in: 1, of: model)
        } else {
            try await LinkVisitTests.speak("c2s15", in: 2, of: model)
        }
        try #require(model.chapterIndex == 0)
        let here = model.pageKey
        #expect(await model.follow(model.shownLinks[1]) == nil)
        try #require(model.openNote != nil)
        try await LinkVisitTests.speak("c2s17", in: 2, of: model)
        #expect(model.openNote != nil && model.pageKey == here)
        model.closeNote()
        if voiceWasHere {
            #expect(await waitUntil { model.chapterIndex == 1 })
        } else {
            try await Task.sleep(for: .milliseconds(200))
            #expect(model.pageKey == here, "the page went to a chapter the reader had left")
        }
    }

    @Test("its marks taken away and put back, the chapter stays on its line", arguments: [0.4, 0.8])
    func theSwitch(share: Double) async throws {
        let (model, opening, saves) = try await LinkedBook.scrolling()
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest * share)
        await model.saveProgress()
        saves.made = []
        let line = try Scrolling.firstLine(model)
        for on in [false, true] {
            let landed = model.landing?.serial
            model.followsLinks = on
            #expect(await waitUntil { model.landing?.serial != landed })
            try await Task.sleep(for: .milliseconds(80))
            let layout = try #require(model.layout)
            #expect(layout.links.isEmpty != on)
            let now = try layout.line(ofCharacter: Scrolling.firstLine(model))
            #expect(NSLocationInRange(line, now) || model.scrolled?.character == line)
        }
        await model.saveProgress()
        #expect(saves.made.isEmpty)
    }
}

@Suite("Look Up, in a chapter that scrolls", .serialized)
@MainActor
struct ScrollLookUpTests {
    /// "Sentence 14 of chapter 1, set down at length so that it runs over more
    /// than one line of the page and is cut by its edge."
    @Test("the word pressed is looked up, in the middle of a sentence and at its end, and its definition hangs where it is seen",
          arguments: ["length", "edge"], [0.31, 0.62])
    func theWordPressed(word: String, share: Double) async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        let screen = try ScrollScreen(model)
        defer { screen.close() }
        let layout = try #require(model.layout)
        let text = layout.attributedText.string as NSString
        // Between two lines, so that the first is cut.
        let line = layout.lineBoxes[Int(Double(layout.lineBoxes.count) * share)]
        screen.scroll(to: line.top + 8)
        await model.saveProgress()
        saves.made = []
        let top = model.scrollTop

        // Every sentence with that word on screen, the ones cut by an edge too.
        var pressed = 0
        for sentence in 0 ..< Scrolling.sentences {
            let whole = try #require(layout.fragmentRange(for: "c1s\(sentence)"))
            let range = text.range(of: word, options: .backwards, range: whole)
            let rect = try screen.rect(range)
            guard rect.midY > 0, rect.midY < Scrolling.size.height else { continue }
            pressed += 1
            screen.touches.began()
            screen.touches.held(at: CGPoint(x: rect.midX, y: rect.midY), in: screen.placement)
            #expect(model.selection == whole, "a press selects the sentence")
            var asked: [String] = []
            let found = try #require(model.lookUp { asked.append($0); return true })
            #expect(found.text == word && asked == [word])
            #expect(model.selection == range)

            let anchor = try #require(model.definitionAnchor(for: found.range, placedBy: screen.placement))
            #expect(abs(anchor.baseline.x - rect.minX) < 1)
            #expect(abs(anchor.baseline.y - (rect.maxY + anchor.font.descender)) < 1,
                    "it hangs \(anchor.baseline.y - rect.maxY) from the word")
            model.clearSelection()
        }
        #expect(pressed >= 3)
        #expect(model.scrollTop == top)
        await model.saveProgress()
        #expect(saves.made.isEmpty)
    }

    @Test("a word that is not on screen has nowhere to hang a definition")
    func offScreen() async throws {
        let (model, opening, _) = try await Scrolling.opened()
        defer { opening.tearDown() }
        let screen = try ScrollScreen(model)
        defer { screen.close() }
        let last = try #require(model.layout?.fragmentRange(for: "c1s39"))
        #expect(model.definitionAnchor(for: last, placedBy: screen.placement) == nil)
    }
}
