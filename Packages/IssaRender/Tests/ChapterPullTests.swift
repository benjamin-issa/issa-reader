import CoreGraphics
import Foundation
import Testing

@testable import IssaRender

/// Every pull the chapter must not change for, by name, and the ones it must.
/// `ChapterPullTest` in `Android/render` is the same table.
@Suite("Pulling a chapter past its end")
struct ChapterPullTests {
    static let screen: CGFloat = 700
    static let here = ChapterPull.Source(chapter: 3, revision: 7)

    /// What a finger did, step by step: how far the page is drawn past its end
    /// (above its start when negative), and when.
    struct Pull: CustomTestStringConvertible, Sendable {
        var name: String
        /// How long the page had been still, or nil when it was moving.
        var rested: TimeInterval? = 1
        var ends: Set<ChapterPull.Edge> = [.bottom]
        var steps: [(over: CGFloat, at: TimeInterval)]
        var lifted: TimeInterval
        var endsOn = ChapterPullTests.here
        var goes: ChapterPull.Edge?
        var taps: Int

        var testDescription: String { name }
    }

    static let pulls: [Pull] = [
        Pull(name: "drawn far enough, held and let go", steps: [(20, 0.1), (60, 0.2), (85, 0.3), (90, 0.5)],
             lifted: 0.6, goes: .bottom, taps: 1),
        Pull(name: "drawn down from the start, for the chapter before", ends: [.top],
             steps: [(-40, 0.1), (-81, 0.3)], lifted: 0.5, goes: .top, taps: 1),
        Pull(name: "a short chapter, pulled up", ends: [.top, .bottom],
             steps: [(81, 0.3)], lifted: 0.5, goes: .bottom, taps: 1),
        Pull(name: "a short chapter, pulled down", ends: [.top, .bottom],
             steps: [(-81, 0.3)], lifted: 0.5, goes: .top, taps: 1),
        Pull(name: "eased back a little and still far enough", steps: [(90, 0.3), (70, 0.4)],
             lifted: 0.6, goes: .bottom, taps: 1),
        Pull(name: "eased back, and drawn out again", steps: [(90, 0.3), (50, 0.4), (90, 0.5)],
             lifted: 0.7, goes: .bottom, taps: 2),

        Pull(name: "not drawn far enough", steps: [(30, 0.1), (79, 0.4)], lifted: 0.9, goes: nil, taps: 0),
        Pull(name: "eased back before letting go", steps: [(90, 0.3), (63, 0.5)], lifted: 0.6, goes: nil, taps: 1),
        Pull(name: "a throw, over the line and gone", steps: [(90, 0.30)], lifted: 0.35, goes: nil, taps: 1),
        Pull(name: "the page had only just stopped", rested: 0.2, steps: [(90, 0.3)], lifted: 0.6, goes: nil, taps: 0),
        Pull(name: "the page was still running", rested: nil, steps: [(90, 0.3)], lifted: 0.6, goes: nil, taps: 0),
        Pull(name: "the finger went down in the middle of the chapter and arrived at the end", ends: [],
             steps: [(0, 0.1), (90, 0.4)], lifted: 0.8, goes: nil, taps: 0),
        Pull(name: "it went down at the start, and pulled past the end", ends: [.top],
             steps: [(90, 0.4)], lifted: 0.8, goes: nil, taps: 0),
        Pull(name: "the end of the book", ends: [], steps: [(120, 0.4)], lifted: 0.8, goes: nil, taps: 0),
        Pull(name: "a tap", steps: [], lifted: 0.1, goes: nil, taps: 0),
        Pull(name: "the chapter changed under the finger", steps: [(90, 0.3)], lifted: 0.6,
             endsOn: ChapterPull.Source(chapter: 4, revision: 8), goes: nil, taps: 1),
        Pull(name: "the page was laid out again under the finger", steps: [(90, 0.3)], lifted: 0.6,
             endsOn: ChapterPull.Source(chapter: 3, revision: 8), goes: nil, taps: 1),
    ]

    @Test("what a pull comes to", arguments: pulls)
    func table(_ pull: Pull) {
        var state = ChapterPull()
        state.began(at: 10, stillSince: pull.rested.map { 10 - $0 }, ends: pull.ends, source: Self.here)
        var taps = 0
        for step in pull.steps where state.moved(overscroll: step.over, viewport: Self.screen, at: 10 + step.at) {
            taps += 1
        }
        #expect(taps == pull.taps)
        let goes = state.ended(at: 10 + pull.lifted, source: pull.endsOn)
        #expect(goes == pull.goes)
        #expect(state.phase == .idle)
    }

    @Test("a touch taken away changes nothing, however far it had gone")
    func cancelled() {
        var state = ChapterPull()
        state.began(at: 10, stillSince: 0, ends: [.bottom], source: Self.here)
        let armed = state.moved(overscroll: 100, viewport: Self.screen, at: 10.2)
        #expect(armed)
        state.cancelled()
        #expect(state.phase == .idle)
        let goes = state.ended(at: 11, source: Self.here)
        #expect(goes == nil)
    }

    /// Every flick is a finger that goes down again. Two in a row are not a
    /// pull, and neither is the third.
    @Test("a second flick at the end does no more than the first")
    func secondFlick() {
        var state = ChapterPull()
        for flick in 0 ..< 3 {
            let start = 10 + Double(flick) * 0.25
            state.began(at: start, stillSince: start - 0.1, ends: [.bottom], source: Self.here)
            let armed = state.moved(overscroll: 120, viewport: Self.screen, at: start + 0.1)
            #expect(!armed)
            let goes = state.ended(at: start + 0.2, source: Self.here)
            #expect(goes == nil)
        }
    }

    @Test("it asks less of a small screen, and never more than eighty points")
    func thresholds() {
        #expect(ChapterPull.threshold(viewport: 900) == 80)
        #expect(ChapterPull.threshold(viewport: 300) == 54)
        var state = ChapterPull()
        state.began(at: 10, stillSince: 0, ends: [.bottom], source: Self.here)
        let early = state.moved(overscroll: 53, viewport: 300, at: 10.1)
        #expect(!early)
        #expect(state.phase == .pulling(.bottom))
        let armed = state.moved(overscroll: 54, viewport: 300, at: 10.2)
        #expect(armed)
        #expect(state.phase == .armed(.bottom))
    }
}
