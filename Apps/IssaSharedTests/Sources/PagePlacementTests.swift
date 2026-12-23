import CoreGraphics
import Foundation
import Testing

@testable import IssaReader_iOS
@testable import IssaRender

/// Where a page stands in the view that hears its touches, and back.
///
/// Taps, selection and the drawing of a spread all go by this, and Look Up and
/// a note's popover will. A rail, a top margin and the right page of a spread
/// are each a term that one of them could have left out.
@Suite("Where the page stands in its view", .serialized)
@MainActor
struct PagePlacementTests {
    /// One arrangement of the reader, with where its pages should be found.
    struct Arrangement: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let layout: ReaderLayout
        let sideMargin: CGFloat
        let topMargin: CGFloat
        let origin: CGPoint
        let facingOrigin: CGPoint?
    }

    nonisolated static let spread = ReaderLayout.Spread(leftX: 84, rightX: 474, pageWidth: 340, divider: 449)

    nonisolated static let arrangements: [Arrangement] = [
        Arrangement(
            testDescription: "one page under the reader's own bar",
            layout: .standard, sideMargin: 24, topMargin: 0,
            origin: CGPoint(x: 24, y: 0), facingOrigin: nil),
        Arrangement(
            testDescription: "one page with its top margin drawn, as on the Mac",
            layout: .standard, sideMargin: 40, topMargin: 40,
            origin: CGPoint(x: 40, y: 40), facingOrigin: nil),
        Arrangement(
            testDescription: "one page beside a leading rail, which is outside the view",
            layout: ReaderLayout(tools: .rail(side: .leading, width: 60, top: 0), spread: nil, pose: .flat),
            sideMargin: 24, topMargin: 24,
            origin: CGPoint(x: 24, y: 24), facingOrigin: nil),
        Arrangement(
            testDescription: "a spread beside a leading rail",
            layout: ReaderLayout(tools: .rail(side: .leading, width: 60, top: 0), spread: spread, pose: .flat),
            sideMargin: 24, topMargin: 24,
            origin: CGPoint(x: 24, y: 24), facingOrigin: CGPoint(x: 414, y: 24)),
        Arrangement(
            testDescription: "a spread beside a trailing rail",
            layout: ReaderLayout(tools: .rail(side: .trailing, width: 60, top: 0), spread: spread, pose: .flat),
            sideMargin: 24, topMargin: 24,
            origin: CGPoint(x: 84, y: 24), facingOrigin: CGPoint(x: 474, y: 24)),
        Arrangement(
            testDescription: "a spread under the reader's own bar",
            layout: ReaderLayout(tools: .topBar, spread: spread, pose: .flat),
            sideMargin: 24, topMargin: 0,
            origin: CGPoint(x: 84, y: 0), facingOrigin: CGPoint(x: 474, y: 0)),
    ]

    private func placement(_ arrangement: Arrangement) -> PagePlacement {
        PagePlacement(
            layout: arrangement.layout, sideMargin: arrangement.sideMargin, topMargin: arrangement.topMargin)
    }

    @Test("the corner of each page's text is where it is drawn", arguments: arrangements)
    func origins(arrangement: Arrangement) {
        let placement = placement(arrangement)
        #expect(placement.origin == arrangement.origin)
        #expect(placement.facingOrigin == arrangement.facingOrigin)
    }

    @Test("a point goes to its page and back to where it was", arguments: arrangements)
    func roundTrip(arrangement: Arrangement) {
        let placement = placement(arrangement)
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: 130, y: 90), CGPoint(x: 700, y: 611)] {
            let placed = placement.pagePoint(point)
            #expect(placement.viewPoint(placed) == point)
            let origin = placed.facing ? placement.facingOrigin : placement.origin
            #expect(placed.point.x == point.x - (origin?.x ?? 0))
            #expect(placed.point.y == point.y - (origin?.y ?? 0))
        }
    }

    @Test("a rectangle goes where its corner does, and keeps its size", arguments: arrangements)
    func rectangles(arrangement: Arrangement) {
        let placement = placement(arrangement)
        let rect = CGRect(x: 12, y: 30, width: 80, height: 22)
        for facing in [false, true] {
            let moved = placement.viewRect(rect, facing: facing)
            #expect(moved.origin == placement.viewPoint(.init(point: rect.origin, facing: facing)))
            #expect(moved.size == rect.size)
        }
    }

    /// The fold belongs to the right page, a point short of it to the left.
    @Test("the fold is where the right page begins to be touched")
    func theFold() {
        let placement = PagePlacement(
            layout: ReaderLayout(
                tools: .rail(side: .leading, width: 60, top: 0), spread: Self.spread, pose: .flat),
            sideMargin: 24, topMargin: 0)
        #expect(!placement.pagePoint(CGPoint(x: 388.5, y: 10)).facing)
        #expect(placement.pagePoint(CGPoint(x: 389, y: 10)).facing)
    }

    @Test("one page has no right-hand side, however wide")
    func onePageHasNoFold() {
        let placement = PagePlacement(layout: .standard, sideMargin: 24, topMargin: 0)
        #expect(!placement.pagePoint(CGPoint(x: 5000, y: 10)).facing)
    }

    // MARK: - From words to where they stand

    /// The sentences first, in the middle and last on each page shown, so a
    /// rectangle that is always the first line's cannot pass.
    @Test("a sentence's rectangles are over that sentence", arguments: [1, 2])
    func wordsAreUnderTheirRectangles(pagesShown: Int) async throws {
        let (model, directory) = try await SpreadPagingTests.opened(pagesShown: pagesShown)
        defer { try? FileManager.default.removeItem(at: directory) }
        await model.nextPage()
        let layout = try #require(model.layout)
        try #require(model.shownPages.count == pagesShown)
        let placement = PagePlacement(
            layout: ReaderLayout(tools: .topBar, spread: pagesShown == 2 ? Self.spread : nil, pose: .flat),
            sideMargin: 24, topMargin: 30)

        for (page, facing) in zip(model.shownPages, [false, true]) {
            // The sentences wholly on this page, in order down it.
            let sentences = layout.fragmentRanges.values
                .filter {
                    $0.length > 0 && $0.location >= page.characterRange.location
                        && NSMaxRange($0) <= NSMaxRange(page.characterRange)
                }
                .sorted { $0.location < $1.location }
            try #require(sentences.count >= 3)
            for sentence in [sentences[0], sentences[sentences.count / 2], sentences[sentences.count - 1]] {
                let rects = model.viewRects(forRange: sentence, placedBy: placement)
                let first = try #require(rects.first)
                let last = try #require(rects.last)
                #expect(last.minY >= first.minY)
                for rect in rects {
                    let placed = placement.pagePoint(CGPoint(x: rect.midX, y: rect.midY))
                    #expect(placed.facing == facing, "it is over the other page")
                    let index = try #require(layout.characterIndex(at: placed.point, on: page))
                    #expect(NSLocationInRange(index, sentence), "it is over another sentence")
                }
            }
        }
    }

    @Test("words that are not on screen have nowhere to stand")
    func wordsOutOfSight() async throws {
        let (model, directory) = try await SpreadPagingTests.opened(pagesShown: 2)
        defer { try? FileManager.default.removeItem(at: directory) }
        let layout = try #require(model.layout)
        let placement = PagePlacement(
            layout: ReaderLayout(tools: .topBar, spread: Self.spread, pose: .flat), sideMargin: 24, topMargin: 0)
        // The page after the two shown, and the chapter's last.
        for page in [layout.pages[2], try #require(layout.pages.last)] {
            #expect(model.viewRects(forRange: page.characterRange, placedBy: placement).isEmpty)
        }
    }

    /// A definition hung beside a sentence begun on the page before belongs at
    /// the top of this one, not above it.
    @Test("a sentence that runs over the page starts at this page's first line")
    func runningOver() async throws {
        let (model, directory) = try await SpreadPagingTests.opened(pagesShown: 1, sentenceLength: 6)
        defer { try? FileManager.default.removeItem(at: directory) }
        let layout = try #require(model.layout)
        let placement = PagePlacement(layout: .standard, sideMargin: 24, topMargin: 0)
        let crossing = try #require(layout.pages.dropFirst().compactMap { page -> (RenderedPage, NSRange)? in
            let start = page.characterRange.location
            return layout.fragmentRanges.values
                .first { $0.location < start && NSMaxRange($0) > start }
                .map { (page, $0) }
        }.first)
        model.pageIndex = crossing.0.index

        let rects = model.viewRects(forRange: crossing.1, placedBy: placement)

        let first = try #require(rects.first)
        #expect(first.maxY > 1)
        let index = try #require(layout.characterIndex(at: CGPoint(x: 2, y: first.midY), on: crossing.0))
        #expect(NSLocationInRange(index, crossing.1))
    }
}
