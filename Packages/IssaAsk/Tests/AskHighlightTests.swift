import Foundation
import Testing

@testable import IssaAsk

struct AskHighlightTests {
    // MARK: - Boundary

    @Test("reaching lifts boundary to a later highlight in the same chapter only")
    func boundaryReaching() {
        let base = ReadingBoundary(spineIndex: 2, charOffset: 400, kind: .narratedSentence)
        let laterSame = AskHighlight(text: "rabbit", spineIndex: 2, end: 650)
        let earlierSame = AskHighlight(text: "alice", spineIndex: 2, end: 200)
        let nextChapter = AskHighlight(text: "future", spineIndex: 3, end: 900)

        #expect(base.reaching(laterSame).charOffset == 650)
        #expect(base.reaching(laterSame).spineIndex == 2)
        #expect(base.reaching(earlierSame).charOffset == 400)
        #expect(base.reaching(nextChapter).charOffset == 400)
        #expect(base.reaching(nextChapter).spineIndex == 2)
    }

    @Test("a highlight is cut to the boundary it is sent at")
    func highlightClamped() throws {
        let boundary = ReadingBoundary(spineIndex: 4, charOffset: 1_000)
        let earlier = AskHighlight(text: "Down, down, down.", spineIndex: 3, end: 9_000)
        #expect(earlier.clamped(to: boundary) == earlier, "an earlier chapter is all read")
        let later = AskHighlight(text: "She ran", spineIndex: 5, end: 10)
        #expect(later.clamped(to: boundary) == nil, "a later chapter is none of it read")
        let inside = AskHighlight(text: "all of it", spineIndex: 4, end: 1_000)
        #expect(inside.clamped(to: boundary) == inside)

        // Runs on four characters past the boundary: the four go, and the space before them.
        #expect(AskHighlight(text: "The Rabbit ran", spineIndex: 4, end: 1_004).clamped(to: boundary)
            == AskHighlight(text: "The Rabbit", spineIndex: 4, end: 1_000))
        // Wholly past it, in its own chapter.
        #expect(AskHighlight(text: "later", spineIndex: 4, end: 1_400).clamped(to: boundary) == nil)
        // Never through a surrogate pair: the emoji goes whole.
        #expect(AskHighlight(text: "ok 🐇!", spineIndex: 4, end: 1_002).clamped(to: boundary)?.text == "ok")
    }

    @Test("words past the reader's place never go out with a question", arguments: [
        (AskFixture.Spine.chapterII, 1_000_000), (AskFixture.Spine.chapterI, 1_000_000),
    ])
    func highlightPastTheBoundary(spine: Int, end: Int) async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [.answer("The White Rabbit is the hurried rabbit Alice followed down the hole.\nSources: 1")],
            contextSize: 200_000, runsItsOwnToolLoop: true)
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary,
            profile: AskProfile.provider(kind: .openAI, shape: .passages))
        let ahead = AskHighlight(text: "Zanzibarrel", spineIndex: spine, end: end)

        _ = await AskEngineTests.drain(
            engine.ask(question: "Who is the White Rabbit?", source: source, boundary: boundary, highlight: ahead))

        let calls = await model.received
        try #require(!calls.isEmpty)
        #expect(calls.allSatisfy { !$0.prompt.contains("Zanzibarrel") && !$0.prompt.contains("<highlight>") })
    }

    // MARK: - Window-proportional sizing

    @Test("fittedHighlight preserves whole sentences, never trims large windows, and bounds CJK on 4K")
    func fittedHighlightScalesWithContextSize() {
        let sentences = (1...120).map { "Sentence number \($0) describes an ordinary detail in the room." }
        let longParagraph = sentences.joined(separator: " ")

        // Real large-context models (32K Apple Cloud, 128K+ cloud/local) keep the full highlight intact.
        #expect(AskPromptBuilder.fittedHighlight(longParagraph, contextSize: 32_768) == longParagraph)
        #expect(AskPromptBuilder.fittedHighlight(longParagraph, contextSize: 128_000) == longParagraph)

        // Tiny 4K on-device window trims cleanly at sentence boundaries within ~1,024 tokens.
        let fitted4K = AskPromptBuilder.fittedHighlight(longParagraph, contextSize: 4_096)
        #expect(fitted4K != longParagraph)
        #expect(fitted4K.contains(". … "))
        #expect(fitted4K.hasPrefix("Sentence number 1 "))
        #expect(fitted4K.hasSuffix("Sentence number 120 describes an ordinary detail in the room."))
        #expect(AskPromptBuilder.conservativeTokens(fitted4K) <= 1_024)

        // Unspaced CJK paragraph (single long block) also stays strictly within the 4K quarter budget.
        let longCJK = String(repeating: "物語", count: 1_200) // 2,400 dense chars
        #expect(AskPromptBuilder.fittedHighlight(longCJK, contextSize: 32_768) == longCJK)
        let fittedCJK = AskPromptBuilder.fittedHighlight(longCJK, contextSize: 4_096)
        #expect(fittedCJK.contains(" … "))
        #expect(AskPromptBuilder.conservativeTokens(fittedCJK) <= 1_024)
    }

    // MARK: - Prompt framing & cache prefix

    @Test("highlight note separates dialogue with question marks from Question in all styles")
    func highlightNoteAllStyles() throws {
        let note = AskPromptBuilder.highlightNote(#""Where is the key?""#)
        for style in [AskPromptBuilder.PromptStyle.plain, .tagged, .sandwich] {
            let prompt = AskPromptBuilder.frame(
                question: "Why is she asking this?",
                excerpts: "[1] (Section 1) Sample passage.",
                style: style,
                contextNote: note,
            )
            let highlightRange = try #require(prompt.range(of: "<highlight>\n\"Where is the key?\"\n</highlight>"))
            let questionMarker = style == .tagged ? "<question>\nWhy is she asking this?\n</question>" : "Question: Why is she asking this?"
            let questionRange = try #require(prompt.range(of: questionMarker))
            #expect(highlightRange.upperBound < questionRange.lowerBound)
        }
    }

    @Test("highlight note leaves buildEverythingRead cacheablePrefix unchanged")
    func highlightPreservesCacheablePrefix() {
        let passages = [
            Passage(spineIndex: 0, ordinal: 0, start: 0, end: 40, words: 4, text: "Chapter one finished text."),
            Passage(spineIndex: 1, ordinal: 0, start: 0, end: 40, words: 4, text: "Chapter two current text."),
        ]
        let without = AskPromptBuilder.buildEverythingRead(
            question: "Who is this?", passages: passages, ceiling: 10_000, contextSize: 100_000,
            instructions: "Rules.", responseTokens: 1_000, finishedBefore: 1,
            style: .sandwich, contextNote: nil, render: \.displayText,
        )
        let withHighlight = AskPromptBuilder.buildEverythingRead(
            question: "Who is this?", passages: passages, ceiling: 10_000, contextSize: 100_000,
            instructions: "Rules.", responseTokens: 1_000, finishedBefore: 1,
            style: .sandwich, contextNote: AskPromptBuilder.highlightNote("Alice"),
            render: \.displayText,
        )
        #expect(without.cacheablePrefix == withHighlight.cacheablePrefix)
        #expect(withHighlight.prompt.contains("<highlight>\nAlice\n</highlight>"))
        #expect(!without.prompt.contains("<highlight>"))
    }

    // MARK: - Plain book-text extraction (no question hijacking, no 300-char clamp)

    @Test("isBookText skips recap/kinship classification, spoiler probe, and 300-char clamp")
    func bookTextExtractionIsGeneric() {
        let filler = Array(repeating: "quiet corridor", count: 30).joined(separator: " ")
        let dialogue = "\"Where am I?\" asked Alice's brother. \(filler) Dinah."
        let terms = QueryTerms.extract(
            from: dialogue,
            knownNames: ["Alice", "Dinah"],
            bookNames: ["alice", "dinah"],
            isBookText: true,
        )
        #expect(terms.kind == .general(nil))
        #expect(!terms.isRecap)
        #expect(terms.nameCandidates.isEmpty)
        #expect(terms.kinshipGroups.isEmpty)
        // Name past char 300 is still extracted and placed ahead of prose words.
        #expect(terms.terms.contains("dinah"))
        #expect(terms.terms.prefix(4).contains("dinah"))
    }

    // MARK: - Merged two-pass retrieval preserves question behavior and adds highlight evidence

    @Test("two-pass retrieval finds highlight passages even when question uses generic noun like 'this character'")
    func genericNounQuestionPlusHighlightedName() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [.answer("The White Rabbit rushed past checking a pocket-watch.\nSources: 1")],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let profile = AskProfile.provider(kind: .openAI, shape: .passages)
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary, profile: profile,
        )
        let highlight = AskHighlight(text: "White Rabbit", spineIndex: AskFixture.Spine.chapterI, end: 120)

        let (events, failure) = await AskEngineTests.drain(
            engine.ask(question: "Who is this character?", source: source, boundary: boundary, highlight: highlight),
        )
        #expect(failure == nil)
        #expect(try #require(AskEngineTests.answer(events)).notYetRevealed == false)

        let calls = await model.received
        try #require(calls.count == 1)
        let highlightMarker = try #require(calls[0].prompt.range(of: "<highlight>\nWhite Rabbit\n</highlight>"))
        let excerptsSection = String(calls[0].prompt[..<highlightMarker.lowerBound])
        #expect(excerptsSection.localizedCaseInsensitiveContains("Rabbit"))
        #expect(calls[0].prompt.contains("Question: Who is this character?"))
    }

    @Test("question naming an unread character is still withheld even with a valid highlight")
    func unreadCharacterInQuestionStillBlocked() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [.answer("Should never be called.\nSources: 1")],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let profile = AskProfile.provider(kind: .openAI, shape: .passages)
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary, profile: profile,
        )
        let highlight = AskHighlight(text: "White Rabbit", spineIndex: AskFixture.Spine.chapterI, end: 120)

        let (events, failure) = await AskEngineTests.drain(
            engine.ask(question: "Does this connect to the Cheshire Cat?", source: source, boundary: boundary, highlight: highlight),
        )
        #expect(failure == nil)
        #expect(try #require(AskEngineTests.answer(events)).notYetRevealed == true)
        #expect(await model.received.isEmpty)
    }

    // MARK: - Provider thread & Apple Cloud: Turn 1 highlight -> Turn 2 pivot

    @Test("provider thread attaches highlight to Turn 1 only and omits it on Turn 2")
    func providerHighlightTurn1Only() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("The White Rabbit is the hurried rabbit Alice followed down the hole.\nSources: 1"),
                .answer("Dinah is Alice's cat.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let profile = AskProfile.provider(kind: .openAI, shape: .passages)
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary, profile: profile,
        )
        let highlight = AskHighlight(text: "White Rabbit", spineIndex: AskFixture.Spine.chapterI, end: 120)

        let (events1, failure1) = await AskEngineTests.drain(
            engine.ask(question: "Who is this?", source: source, boundary: boundary, highlight: highlight),
        )
        #expect(failure1 == nil)
        #expect(try #require(AskEngineTests.answer(events1)).notYetRevealed == false)

        let (events2, failure2) = await AskEngineTests.drain(
            engine.followUp(question: "Wait, who is Dinah?"),
        )
        #expect(failure2 == nil)
        #expect(try #require(AskEngineTests.answer(events2)).notYetRevealed == false)

        let calls = await model.received
        try #require(calls.count == 2)
        #expect(calls[0].prompt.contains("<highlight>\nWhite Rabbit\n</highlight>"))
        #expect(calls[0].prompt.contains("Question: Who is this?"))
        #expect(!calls[1].prompt.contains("<highlight>"))
        #expect(calls[1].prompt.contains("Question: Wait, who is Dinah?"))
    }

    @Test("Apple Cloud restated follow-up keeps Turn 1 highlight in history only, not on Turn 2")
    func cloudRestatedHighlightThenPivot() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("The White Rabbit rushed past looking at a pocket-watch [1].\nSources: 1"),
                .answer("Dinah is Alice's cat.\nSources: 1"),
            ],
            contextSize: RestatedFollowUpTests.cloudWindow,
        )
        let engine = RestatedFollowUpTests.cloudEngine(model, store: store, source: source, boundary: boundary)
        let highlight = AskHighlight(text: "White Rabbit", spineIndex: AskFixture.Spine.chapterI, end: 120)

        let (events1, failure1) = await AskEngineTests.drain(
            engine.ask(question: "Who is this?", source: source, boundary: boundary, highlight: highlight),
        )
        #expect(failure1 == nil)
        #expect(try #require(AskEngineTests.answer(events1)).notYetRevealed == false)

        let (events2, failure2) = await AskEngineTests.drain(
            engine.followUp(question: "Wait, who is Dinah?"),
        )
        #expect(failure2 == nil)
        #expect(try #require(AskEngineTests.answer(events2)).notYetRevealed == false)

        let calls = await model.received
        try #require(calls.count == 2)
        #expect(calls[0].prompt.contains("<highlight>\nWhite Rabbit\n</highlight>"))

        let restated = calls[1].prompt
        #expect(!restated.contains("<highlight>"))
        let historyRange = try #require(restated.range(of: "Highlighted text: White Rabbit\nQuestion: Who is this?"))
        let turn2Question = try #require(restated.range(of: "Question: Wait, who is Dinah?"))
        #expect(historyRange.upperBound < turn2Question.lowerBound)
    }

    @Test("stopword-only highlight still brings in recent chapter passages instead of notYet")
    func stopwordOnlyHighlightDoesNotRefuse() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [.answer("She is reacting in surprise.\nSources: 1")],
            contextSize: RestatedFollowUpTests.cloudWindow,
        )
        let engine = RestatedFollowUpTests.cloudEngine(model, store: store, source: source, boundary: boundary)
        let highlight = AskHighlight(text: "Oh!", spineIndex: AskFixture.Spine.chapterI, end: 80)

        let (events, failure) = await AskEngineTests.drain(
            engine.ask(question: "Why?", source: source, boundary: boundary, highlight: highlight),
        )
        #expect(failure == nil)
        #expect(try #require(AskEngineTests.answer(events)).notYetRevealed == false)
        let calls = await model.received
        try #require(calls.count == 1)
        #expect(calls[0].prompt.contains("<highlight>\nOh!\n</highlight>"))
    }
}
