import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import IssaRender
import Testing

@testable import IssaReader_iOS

/// Every move of the page lands through one function, which is told why.
///
/// There were seventeen assignments of `pageIndex`, each knowing something
/// the others did not, so a rule about moving — a jump ends a visit to a
/// note, a scroll goes to the line and not to the top of its page — had
/// seventeen places to be forgotten in. These drive the app's own moves, one
/// for every reason there is, and ask what the landing said.
@Suite("Every move of the page says why", .serialized)
@MainActor
struct PageMoveTests {
    nonisolated static let pageSize = CGSize(width: 340, height: 560)
    nonisolated static let sentences = 30

    /// Three narrated chapters of several pages each, a sentence to a
    /// paragraph, every sentence with an id of its own.
    static func epub() -> Data {
        TestEPUB.data(
            chapters: (1 ... 3).map { chapter in
                TestEPUB.Chapter(
                    id: "ch\(chapter)", title: "Chapter \(chapter)",
                    body: (0 ..< sentences).map {
                        "<p><span id=\"c\(chapter)s\($0)\">Sentence \($0) of chapter \(chapter), set down at "
                            + "length so that only a handful of them stand on one page, and thirty run to "
                            + "several.</span></p>"
                    }.joined(),
                    narrated: (0 ..< sentences).map { "c\(chapter)s\($0)" })
            },
            audio: SilentAudio.wav(seconds: 3 * sentences))
    }

    static func href(_ chapter: Int) -> String { "OEBPS/ch\(chapter).xhtml" }

    static func place(_ chapter: Int, _ fragment: String, at timestamp: Double) -> StoredPosition {
        StoredPosition(
            locator: ReadiumLocator(
                href: href(chapter), type: "application/xhtml+xml",
                locations: .init(fragments: [fragment], totalProgression: Double(chapter) / 4)),
            timestamp: timestamp)
    }

    /// The book open where it was put down, part way through chapter one.
    static func opened() async throws -> (model: ReaderModel, opening: ReaderOpening) {
        let opening = try ReaderOpening(
            epub: epub(), position: place(1, "c1s12", at: ProgressService.now() - 3_600_000))
        let model = opening.model()
        model.enqueuePosition = { _, _, _ in true }
        await model.open(pageSize: pageSize)
        try #require(model.phase == .ready)
        try #require(model.chapterIndex == 0)
        try #require(model.pageCount >= 5, "a chapter has to run to several pages")
        return (model, opening)
    }

    /// The voice on a sentence, not playing. What the reader hears of it is
    /// what it hears of a voice that got there by itself.
    static func putVoice(on fragment: String, in chapter: Int, of model: ReaderModel) async throws {
        let entry = try #require(model.timeline?.exactEntry(forFragment: fragment, inDocument: href(chapter)))
        #expect(await model.readalong?.prepare(at: entry) == true)
    }

    /// Where a sentence begins in the chapter on screen.
    static func start(of fragment: String, in model: ReaderModel) throws -> Int {
        try #require(model.layout?.fragmentRange(for: fragment)).location
    }

    /// What a move should have come to: the chapter, and the character it was
    /// found from, or nil when it was to a page and to nothing on it.
    struct Arrival {
        let chapter: Int
        let page: Int?
        let offset: Int?
    }

    /// Makes one move the way the app makes it.
    ///
    /// A `switch` with no default, so a new reason cannot be added without
    /// saying here how the app comes to move for it.
    private func make(_ reason: PageMove, on model: ReaderModel) async throws -> Arrival {
        switch reason {
        case .pageTurn:
            let before = model.pageIndex
            await model.nextPage()
            return Arrival(chapter: 0, page: before + 1, offset: nil)

        case .nextChapter:
            model.pageIndex = model.pageCount - 1
            await model.nextPage()
            return Arrival(chapter: 1, page: 0, offset: nil)

        case .previousChapter:
            await model.go(toChapter: 1)
            await model.previousPage()
            return Arrival(chapter: 0, page: model.pageCount - 1, offset: nil)

        case .opened:
            // It has just opened, on the sentence the server had.
            return try Arrival(chapter: 0, page: nil, offset: Self.start(of: "c1s12", in: model))

        case .latestPlace:
            model.fetchLatestPosition = { Self.place(2, "c2s20", at: ProgressService.now()) }
            model.checkLatestPlace()
            await model.latestPlaceTask?.value
            try model.answerLatestPlace(#require(model.latestPlaceOffer), goThere: true)
            await model.latestPlaceTask?.value
            return try Arrival(chapter: 1, page: nil, offset: Self.start(of: "c2s20", in: model))

        case .reflow:
            let words = try #require(model.currentPage).characterRange.location
            await model.resize(to: CGSize(width: Self.pageSize.width - 40, height: Self.pageSize.height))
            return Arrival(chapter: 0, page: nil, offset: words)

        case .narration:
            try await Self.putVoice(on: "c1s28", in: 1, of: model)
            return try Arrival(chapter: 0, page: nil, offset: Self.start(of: "c1s28", in: model))

        case .returnToVoice:
            // The voice goes on while the page is not following, and then the
            // reader comes back to the book.
            model.style.followNarration = false
            try await Self.putVoice(on: "c1s28", in: 1, of: model)
            await model.syncToNarration()
            return try Arrival(chapter: 0, page: nil, offset: Self.start(of: "c1s28", in: model))

        case .contents:
            await model.go(toChapter: 1, fragment: "c2s15")
            return try Arrival(chapter: 1, page: nil, offset: Self.start(of: "c2s15", in: model))

        case .pageNumber:
            #expect(await waitUntil { model.bookPages != nil })
            #expect(await model.go(toPage: "1"))
            return Arrival(chapter: 0, page: 0, offset: model.landing?.offset)

        case .search:
            try await model.go(to: hit("Sentence 17 of", in: model), matching: "Sentence 17 of")
            return try Arrival(chapter: 0, page: nil, offset: Self.start(of: "c1s17", in: model))

        case .askSource:
            let offset = try Self.start(of: "c1s25", in: model)
            await model.go(toChapter: 0, charOffset: offset, marking: 8)
            return Arrival(chapter: 0, page: nil, offset: offset)

        case .mark:
            model.pageIndex = 3
            model.toggleBookmark()
            let bookmark = try #require(model.annotations.first)
            model.pageIndex = 0
            await model.go(to: bookmark)
            return Arrival(chapter: 0, page: 3, offset: model.currentPage?.characterRange.location)

        case .link:
            // Nothing in the app follows a link yet. This is the call that
            // will be made when it does.
            #expect(model.land(onFragment: "c1s28", because: .link))
            return try Arrival(chapter: 0, page: nil, offset: Self.start(of: "c1s28", in: model))
        }
    }

    private func hit(_ words: String, in model: ReaderModel) throws -> ReaderModel.SearchHit {
        let layout = try #require(model.layout)
        return try #require(BookSearch.hits(
            for: words, in: layout.attributedText.string, chapterIndex: model.chapterIndex,
            chapterTitle: "", navigation: [], fragmentRanges: layout.fragmentRanges).first)
    }

    @Test("a move lands for its own reason, on its own page", arguments: PageMove.allCases)
    func everyReason(reason: PageMove) async throws {
        let (model, opening) = try await Self.opened()
        defer { opening.tearDown() }
        model.cancelPendingSave()

        let arrival = try await make(reason, on: model)

        let landing = try #require(model.landing)
        #expect(landing.reason == reason)
        #expect(landing.key == model.pageKey, "the landing names another page than the one on screen")
        #expect(model.chapterIndex == arrival.chapter)
        #expect(landing.offset == arrival.offset)
        if let page = arrival.page { #expect(model.pageIndex == page) }
        if let offset = arrival.offset {
            #expect(model.layout?.page(containingOffset: offset)?.index == model.pageIndex,
                    "the character it was found from is not on the page")
        }
    }

    /// The jumps from a list, to a row in the middle and to the last one: a
    /// jump that always reached the first would pass a test of the first.
    @Test("a jump reaches the sentence it was for", arguments: [15, PageMoveTests.sentences - 1])
    func jumpsReachTheirSentence(sentence: Int) async throws {
        let (model, opening) = try await Self.opened()
        defer { opening.tearDown() }

        await model.go(toChapter: 1, fragment: "c2s\(sentence)")
        try expect(model, on: "c2s\(sentence)", because: .contents)

        await model.go(toChapter: 0)
        let words = "Sentence \(sentence) of"
        try await model.go(to: hit(words, in: model), matching: words)
        try expect(model, on: "c1s\(sentence)", because: .search)

        // From the marks list: three highlights, and the one asked for.
        for marked in [0, 15, Self.sentences - 1] {
            let range = try #require(model.layout?.fragmentRange(for: "c1s\(marked)"))
            await model.go(toChapter: 0, charOffset: range.location, marking: range.length)
            model.annotate(kind: .highlight)
        }
        model.pageIndex = 0
        let mark = try #require(model.annotations.first { $0.excerpt.hasPrefix(words) })
        await model.go(to: mark)
        try expect(model, on: "c1s\(sentence)", because: .mark)
    }

    private func expect(
        _ model: ReaderModel, on fragment: String, because reason: PageMove,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) throws {
        #expect(model.landing?.reason == reason, sourceLocation: sourceLocation)
        #expect(try model.landing?.offset == Self.start(of: fragment, in: model), sourceLocation: sourceLocation)
        #expect(model.layout?.page(containingFragment: fragment)?.index == model.pageIndex,
                sourceLocation: sourceLocation)
    }

    @Test("a change of type is a reflow, not a jump")
    func aChangeOfTypeIsAReflow() async throws {
        let (model, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let sentence = try #require(model.currentPage.flatMap { model.layout?.firstFragment(beginningOn: $0) })
        let revision = model.layoutRevision

        model.style.fontSize += 4

        #expect(await waitUntil { model.layoutRevision != revision })
        try expect(model, on: sentence, because: .reflow)
    }

    @Test("the voice crossing into the next chapter lands as the voice")
    func theVoiceCrossesAChapter() async throws {
        let (model, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.putVoice(on: "c1s12", in: 1, of: model)

        try await Self.putVoice(on: "c2s20", in: 2, of: model)

        #expect(await waitUntil { model.chapterIndex == 1 })
        try expect(model, on: "c2s20", because: .narration)
    }

    /// Two jumps to one place are two landings: whatever scrolls to a landing
    /// has to be told again when the reader has scrolled off it since.
    @Test("landing twice on the same page is two landings")
    func theSamePageTwice() async throws {
        let (model, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(model.land(onFragment: "c1s28", because: .mark))
        let first = try #require(model.landing)

        #expect(model.land(onFragment: "c1s28", because: .mark))

        let second = try #require(model.landing)
        #expect(second.key == first.key)
        #expect(second != first)
        #expect(second.serial == first.serial + 1)
    }

    @Test("an element that is not in the chapter moves nothing")
    func nowhereToLand() async throws {
        let (model, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let before = model.landing

        #expect(!model.land(onFragment: "c3s1", because: .link))

        #expect(model.landing == before)
    }
}
