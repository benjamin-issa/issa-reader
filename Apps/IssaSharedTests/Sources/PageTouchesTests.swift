import CoreGraphics
import Foundation
import Testing

@testable import IssaReader_iOS
@testable import IssaRender

/// What a touch on the page does, apart from the view that hears it.
///
/// The rules were closures in the reader's body, where nothing could ask them
/// anything. Each here is one of them as it stood.
@Suite("What a touch on the page does", .serialized)
@MainActor
struct PageTouchesTests {
    private let turning = PageTurnerTests()
    private let placement = PagePlacement(layout: .standard, sideMargin: 24, topMargin: 0)

    /// A narrated book part way through its first chapter, its turner and its
    /// touches. The turner's clock is held, so a slide lasts until it is ended.
    private func opened(style: PageTurnStyle = .slide) async throws
        -> (model: ReaderModel, turner: PageTurner, touches: PageTouches, opening: ReaderOpening) {
        let (model, opening) = try await PageMoveTests.opened()
        model.setReaderVisible(true)
        model.pageIndex = 2
        let turner = turning.turner(model, PageTurnerTests.Clock(), style: style)
        return (model, turner, PageTouches(model: model, turner: turner), opening)
    }

    /// The middle of a sentence's first line, in the page view.
    private func point(on fragment: String, in model: ReaderModel) throws -> CGPoint {
        let range = try #require(model.layout?.fragmentRange(for: fragment))
        let rect = try #require(model.viewRects(forRange: range, placedBy: placement).first)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    /// The sentences wholly on the page, down it: three at least, so that there
    /// is one in the middle and a last.
    private func sentencesShown(_ model: ReaderModel) throws -> [String] {
        let layout = try #require(model.layout), page = try #require(model.currentPage)
        let shown = layout.fragmentRanges
            .filter {
                $0.value.location >= page.characterRange.location
                    && NSMaxRange($0.value) <= NSMaxRange(page.characterRange)
            }
            .sorted { $0.value.location < $1.value.location }
            .map(\.key)
        try #require(shown.count >= 3)
        return shown
    }

    /// A finger that goes down and moves by `x`, without lifting.
    private func drag(_ touches: PageTouches, from start: CGPoint, by x: CGFloat, down y: CGFloat = 0) {
        touches.dragged(from: start, to: start, translation: .zero, in: placement)
        touches.dragged(
            from: start, to: CGPoint(x: start.x + x, y: start.y + y),
            translation: CGSize(width: x, height: y), in: placement)
    }

    // MARK: - Taps

    @Test("a tap turns the page from its edges, and is handed on from the middle",
          arguments: [(ReaderTapZone.back, 1, 0), (.forward, 3, 0), (.middle, 2, 1)])
    func zones(zone: ReaderTapZone, page: Int, middles: Int) async throws {
        let (model, _, touches, opening) = try await opened()
        defer { opening.tearDown() }
        var handedOn = 0

        touches.tapped(in: zone) { handedOn += 1 }

        await turning.until { model.pageIndex == page }
        #expect(handedOn == middles)
    }

    @Test("a tap with something selected lets it go and does nothing else",
          arguments: [ReaderTapZone.back, .forward, .middle])
    func aTapLetsGo(zone: ReaderTapZone) async throws {
        let (model, _, touches, opening) = try await opened()
        defer { opening.tearDown() }
        let here = model.pageKey
        try touches.held(at: point(on: sentencesShown(model)[1], in: model), in: placement)
        try #require(model.selection != nil)
        var handedOn = false

        touches.tapped(in: zone) { handedOn = true }
        try await Task.sleep(for: .milliseconds(100))

        #expect(model.selection == nil)
        #expect(!handedOn)
        #expect(model.pageKey == here)
    }

    /// A quick, sloppy tap travels far enough to be a drag as well.
    @Test("a touch that has moved the page is not also a tap or a hold")
    func aDragIsNotATap() async throws {
        let (model, _, touches, opening) = try await opened()
        defer { opening.tearDown() }
        let start = try point(on: sentencesShown(model)[1], in: model)
        drag(touches, from: start, by: -PageTurn.trackingSlop)
        var handedOn = false

        touches.tapped(in: .middle) { handedOn = true }
        touches.held(in: placement)

        #expect(!handedOn)
        #expect(model.selection == nil)
        #expect(!touches.selecting)

        // The next touch starts afresh.
        touches.released()
        touches.dragged(from: start, to: start, translation: .zero, in: placement)
        touches.tapped(in: .middle) { handedOn = true }
        #expect(handedOn)
    }

    // MARK: - Holding, and selecting

    /// A sentence in the middle of the page and the last one on it, on a page
    /// that is not the chapter's first.
    @Test("a hold selects the sentence it is on", arguments: [false, true])
    func aHoldSelects(last: Bool) async throws {
        let (model, _, touches, opening) = try await opened()
        defer { opening.tearDown() }
        let sentences = try sentencesShown(model)
        let sentence = last ? sentences[sentences.count - 1] : sentences[sentences.count / 2]
        let finger = try point(on: sentence, in: model)
        touches.dragged(from: finger, to: finger, translation: .zero, in: placement)

        touches.held(in: placement)

        #expect(model.selection == model.layout?.fragmentRange(for: sentence))
        #expect(touches.selecting)
    }

    /// The order an iPad has them in for a finger that keeps quite still. Going
    /// by the last place a finger was selected the sentence tapped before.
    @Test("a hold recognised before the finger is placed selects where it is, not where the last one was",
          arguments: [false, true])
    func aHoldBeforeItsPlace(last: Bool) async throws {
        let (model, _, touches, opening) = try await opened()
        defer { opening.tearDown() }
        let sentences = try sentencesShown(model)
        let before = try point(on: sentences[0], in: model)
        touches.dragged(from: before, to: before, translation: .zero, in: placement)
        touches.lifted(from: before, translation: .zero, velocity: 0)
        touches.released()
        let sentence = last ? sentences[sentences.count - 1] : sentences[sentences.count / 2]
        let finger = try point(on: sentence, in: model)

        touches.held(in: placement)
        #expect(model.selection == nil, "nobody has said where it is")
        touches.dragged(from: finger, to: finger, translation: .zero, in: placement)

        #expect(model.selection == model.layout?.fragmentRange(for: sentence))
        #expect(touches.selecting)
        // Said once: the next touch is not a hold.
        touches.released()
        model.clearSelection()
        touches.dragged(from: before, to: before, translation: .zero, in: placement)
        #expect(model.selection == nil)
    }

    @Test("dragging on after a hold moves the selection's end, and lifting leaves both alone")
    func aHoldThenADrag() async throws {
        let (model, turner, touches, opening) = try await opened()
        defer { opening.tearDown() }
        let here = model.pageKey
        let sentences = try sentencesShown(model)
        let start = try point(on: sentences[0], in: model)
        let end = try point(on: sentences[2], in: model)
        touches.dragged(from: start, to: start, translation: .zero, in: placement)
        touches.held(in: placement)

        let moved = CGSize(width: end.x - start.x - 60, height: end.y - start.y)
        touches.dragged(from: start, to: end, translation: moved, in: placement)
        touches.lifted(from: start, translation: moved, velocity: -2000)
        try await Task.sleep(for: .milliseconds(100))

        let selection = try #require(model.selection)
        let last = try #require(model.layout?.fragmentRange(for: sentences[2]))
        #expect(NSLocationInRange(NSMaxRange(selection) - 1, last))
        #expect(turner.scene == nil)
        #expect(model.pageKey == here)
        #expect(touches.selecting, "a page UIKit curls would take the touch back too soon")
    }

    @Test("a hold where there are no words claims nothing, and the finger can still turn the page")
    func aHoldOnNothing() async throws {
        let (model, turner, touches, opening) = try await opened()
        defer { opening.tearDown() }
        // The right-hand page of two, while the model has only one to show, as
        // it does for a moment when the phone opens.
        let spread = PagePlacement(
            layout: ReaderLayout(tools: .topBar, spread: PagePlacementTests.spread, pose: .flat),
            sideMargin: 24, topMargin: 0)
        touches.dragged(from: CGPoint(x: 600, y: 100), to: CGPoint(x: 600, y: 100), translation: .zero, in: spread)

        touches.held(in: spread)

        #expect(model.selection == nil)
        #expect(!touches.selecting)
        touches.dragged(
            from: CGPoint(x: 600, y: 100), to: CGPoint(x: 500, y: 100),
            translation: CGSize(width: -100, height: 0), in: spread)
        #expect(turner.scene != nil, "the page did not follow the finger")
    }

    // MARK: - A finger moving

    @Test("the page follows the finger once it has moved far enough, and lets go of a selection")
    func theDragThreshold() async throws {
        let (model, turner, touches, opening) = try await opened()
        defer { opening.tearDown() }
        let finger = try point(on: sentencesShown(model)[1], in: model)
        touches.dragged(from: finger, to: finger, translation: .zero, in: placement)
        touches.held(at: finger, in: placement)
        touches.lifted(from: finger, translation: .zero, velocity: 0)
        touches.released()
        try #require(model.selection != nil)

        drag(touches, from: CGPoint(x: 300, y: 200), by: -(PageTurn.trackingSlop - 1))
        #expect(turner.scene == nil)
        #expect(model.selection != nil)

        drag(touches, from: CGPoint(x: 300, y: 200), by: -(PageTurn.trackingSlop + 30))
        #expect(turner.scene != nil)
        #expect(model.selection == nil)
    }

    @Test("with nothing following the finger, the swipe is decided as it lifts",
          arguments: [(-PageTurn.liftOffDistance, 3), (PageTurn.liftOffDistance, 1)])
    func liftOff(translation: CGFloat, page: Int) async throws {
        let (model, turner, touches, opening) = try await opened(style: .instant)
        defer { opening.tearDown() }
        let start = CGPoint(x: 200, y: 200)
        drag(touches, from: start, by: translation)
        try #require(turner.style == .instant)
        #expect(model.pageIndex == 2)

        touches.lifted(from: start, translation: CGSize(width: translation, height: 0), velocity: 0)

        await turning.until { model.pageIndex == page }
    }

    @Test("a swipe too short, or from the edge that closes the book, turns nothing",
          arguments: [(CGFloat(200), PageTurn.liftOffDistance - 1), (PageTurn.dismissEdge, CGFloat(200))])
    func notASwipe(start x: CGFloat, translation: CGFloat) async throws {
        let (model, _, touches, opening) = try await opened(style: .instant)
        defer { opening.tearDown() }
        let here = model.pageKey
        let start = CGPoint(x: x, y: 200)
        drag(touches, from: start, by: translation)

        touches.lifted(from: start, translation: CGSize(width: translation, height: 0), velocity: 0)
        try await Task.sleep(for: .milliseconds(100))

        #expect(model.pageKey == here)
    }

    /// The curl's own recogniser turns the page; all this has to know is that
    /// the touch was one, and only a sideways one is.
    @Test("a page UIKit curls is left to UIKit, and the touch is still not a tap",
          arguments: [(CGSize(width: -40, height: 5), false), (CGSize(width: -20, height: 60), true)])
    func curl(translation: CGSize, isStillATap: Bool) async throws {
        let (model, turner, touches, opening) = try await opened(style: .curl)
        defer { opening.tearDown() }
        try #require(turner.style == .curl)
        let here = model.pageKey
        let start = CGPoint(x: 300, y: 200)
        var tapped = false

        drag(touches, from: start, by: translation.width, down: translation.height)
        touches.lifted(from: start, translation: translation, velocity: -2000)
        touches.tapped(in: .middle) { tapped = true }
        try await Task.sleep(for: .milliseconds(100))

        #expect(tapped == isStillATap)
        #expect(turner.scene == nil)
        #expect(model.pageKey == here)
    }

    /// The system can take a touch away and never say it lifted.
    @Test("a touch taken away puts the page back, and the next one starts afresh")
    func takenAway() async throws {
        let (model, turner, touches, opening) = try await opened()
        defer { opening.tearDown() }
        let here = model.pageKey
        drag(touches, from: CGPoint(x: 300, y: 200), by: -80)
        try #require(turner.scene != nil)

        touches.released()
        turner.finish()

        #expect(turner.scene == nil)
        #expect(model.pageKey == here)
        var tapped = false
        touches.dragged(
            from: CGPoint(x: 200, y: 200), to: CGPoint(x: 200, y: 200), translation: .zero, in: placement)
        touches.tapped(in: .middle) { tapped = true }
        #expect(tapped)
    }

    // MARK: - Two taps

    @Test("two taps read aloud from the sentence under them", arguments: [false, true])
    func readsAloud(last: Bool) async throws {
        let (model, _, touches, opening) = try await opened()
        defer { opening.tearDown() }
        let sentences = try sentencesShown(model)
        let sentence = last ? sentences[sentences.count - 1] : sentences[sentences.count / 2]

        try touches.doubleTapped(at: point(on: sentence, in: model), in: placement)

        await turning.until { model.readalong?.activeEntry?.fragmentID == sentence }
        model.readalong?.player.pause()
    }
}
