import Foundation
import Testing

@testable import IssaAsk

/// Follow-ups on Apple's servers, which cannot keep a conversation: each one
/// is restated as a fresh prompt carrying the earlier turns as text, the
/// excerpts those turns cited, and its own retrieval — never a replay.
struct RestatedFollowUpTests {
    /// The server model's documented window, as `CloudAnswerModel` assumes
    /// until it has read the real one.
    static let cloudWindow = 32_768

    static func cloudEngine(
        _ model: ScriptedAnswerModel, store: AskIndexStore, source: BookSource, boundary: ReadingBoundary,
    ) -> AskEngine {
        AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary, profile: .cloud,
        )
    }

    // MARK: - Engine

    @Test("a cloud follow-up restates the conversation: history, the cited excerpt, numbering from 1, no thread")
    func cloudFollowUpIsRestated() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit down the rabbit-hole [1].\nSources: 1"),
                .answer("She found a little golden key on a glass table.\nSources: 1"),
            ],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)

        let (events1, failure1) = await AskEngineTests.drain(
            engine.ask(question: "Why did Alice fall down the rabbit hole?", source: source, boundary: boundary),
        )
        #expect(failure1 == nil)
        let answer1 = try #require(AskEngineTests.answer(events1))
        #expect(!answer1.notYetRevealed)
        let cited = try #require(answer1.sources.first?.passage)
        #expect(engine.canFollowUp)
        #expect(!engine.isConversationFull)

        let (events2, failure2) = await AskEngineTests.drain(
            engine.followUp(question: "What did she find at the bottom?"),
        )
        #expect(failure2 == nil)
        let answer2 = try #require(AskEngineTests.answer(events2))
        #expect(!answer2.notYetRevealed)
        #expect(answer2.sources.count == 1)

        let calls = await model.received
        try #require(calls.count == 2)
        let restated = calls[1].prompt
        #expect(restated.contains(AskFollowUp.restatedHistoryLead))
        #expect(restated.contains("Question: Why did Alice fall down the rabbit hole?"))
        // The earlier answer's own citation mark is not carried: its number
        // belonged to the first prompt.
        #expect(restated.contains("Answer: Alice followed the White Rabbit down the rabbit-hole."))
        #expect(!restated.contains("rabbit-hole [1]"))
        // Numbered afresh, and the excerpt turn 1 cited is in front of the model.
        #expect(restated.contains("[1] (Section"))
        #expect(restated.contains(String(cited.displayText.prefix(80))))
        // A single prompt, not a replayed conversation.
        #expect(calls[1].options.thread == nil)
        // The history goes before the new question, which ends the prompt.
        let history = try #require(restated.range(of: AskFollowUp.restatedHistoryLead))
        let question = try #require(restated.range(of: "Question: What did she find at the bottom?"))
        #expect(history.upperBound <= question.lowerBound)
        #expect(engine.canFollowUp)
    }

    @Test("a restated follow-up is retrieved like a first question, with the recent pages")
    func restatedFollowUpCarriesRecentPages() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [.answer("Alice followed the White Rabbit.\nSources: 1")],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)
        _ = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        _ = await AskEngineTests.drain(engine.followUp(question: "What did Alice do in the pool of tears?"))

        let calls = await model.received
        try #require(calls.count == 2)
        // The last passage the reader read is in both prompts: a restated
        // follow-up has nothing else to carry the recent pages with.
        let recent = try await store.recapPassages(in: source.bookUUID, before: boundary, limit: 1)
        let last = try #require(recent.last?.passage)
        #expect(calls[0].prompt.contains(String(last.displayText.prefix(60))))
        #expect(calls[1].prompt.contains(String(last.displayText.prefix(60))))
    }

    @Test("a follow-up withheld by the question gate is never restated")
    func withheldQuestionIsNeverRestated() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [.answer("Alice followed the White Rabbit.\nSources: 1")],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)
        _ = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )

        let (events2, _) = await AskEngineTests.drain(engine.followUp(question: "who is the cheshire cat?"))
        #expect(AskEngineTests.answer(events2)?.notYetRevealed == true)
        #expect(await model.received.count == 1)

        _ = await AskEngineTests.drain(engine.followUp(question: "What did Alice drink?"))
        let calls = await model.received
        try #require(calls.count == 2)
        #expect(!calls[1].prompt.lowercased().contains("cheshire"))
    }

    @Test("an answer withheld by vetting is never restated")
    func vettedOutAnswerIsNeverRestated() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1"),
                // Twice: a refused answer is asked for once more, and this one
                // comes back the same.
                .answer("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
                .answer("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
                .answer("She drank from a little bottle.\nSources: 1"),
            ],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)
        _ = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        let (events2, _) = await AskEngineTests.drain(engine.followUp(question: "What happens to Alice next?"))
        #expect(AskEngineTests.answer(events2)?.notYetRevealed == true)

        _ = await AskEngineTests.drain(engine.followUp(question: "What did Alice drink?"))
        let calls = await model.received
        try #require(calls.count == 4)
        #expect(!calls[3].prompt.contains("Cheshire"))
        // The withheld turn's question is not history either, however many
        // times it was asked.
        #expect(!calls[3].prompt.contains("What happens to Alice next?"))
        #expect(calls[3].prompt.contains("Question: Who did Alice follow?"))
    }

    @Test("a follow-up with no searchable words still goes, with the carried excerpt and the history")
    func vagueFollowUpCarriesTheEarlierEvidence() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit down the hole.\nSources: 1"),
                .answer("She was curious about its waistcoat-pocket and watch.\nSources: 1"),
            ],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)
        let (events1, _) = await AskEngineTests.drain(
            engine.ask(question: "What did Alice follow?", source: source, boundary: boundary),
        )
        let cited = try #require(AskEngineTests.answer(events1)?.sources.first?.passage)

        let (events2, failure2) = await AskEngineTests.drain(engine.followUp(question: "Why did she do that?"))
        #expect(failure2 == nil)
        #expect(AskEngineTests.answer(events2)?.notYetRevealed == false)
        let calls = await model.received
        try #require(calls.count == 2)
        #expect(calls[1].prompt.contains(String(cited.displayText.prefix(80))))
        #expect(calls[1].prompt.contains("Question: What did Alice follow?"))
    }

    @Test("a restated follow-up with no book text at all is not yet, without asking the model")
    func restatedFollowUpWithNothingToGoOn() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        // The first answer cites nothing, so nothing is carried.
        let model = ScriptedAnswerModel(
            turns: [.answer("Alice followed the White Rabbit."), .answer("It ends at a trial.")],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)
        let (events1, _) = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(AskEngineTests.answer(events1)?.sources.isEmpty == true)
        #expect(engine.canFollowUp)

        // A change of subject whose words appear nowhere before the reader's
        // place: nothing retrieved, nothing carried.
        let (events2, failure2) = await AskEngineTests.drain(
            engine.followUp(question: "Switching topics, does anyone plough a zeppelin?"),
        )
        #expect(failure2 == nil)
        #expect(AskEngineTests.answer(events2)?.notYetRevealed == true)
        #expect(await model.received.count == 1)
    }

    @Test("the device stays single-turn")
    func deviceStaysSingleTurn() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(turns: [.answer("Alice followed the White Rabbit.\nSources: 1")])
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary, profile: .device,
        )
        _ = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(!engine.canFollowUp)
        #expect(AskProfile.device.followUps == nil)
        #expect(AskProfile.cloud.withSemantic(.cloud).followUps == AskProfile.cloud.followUps)
    }

    @Test("a restated follow-up that cannot fit even two excerpts ends the conversation")
    func restatedFollowUpThatDoesNotFitMarksFull() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1"),
                ScriptedAnswerModel.Turn(failure: AskFailure.tooMuchContext),
            ],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)
        _ = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(engine.canFollowUp)

        let (_, failure) = await AskEngineTests.drain(engine.followUp(question: "What did Alice drink?"))
        #expect(failure as? AskFailure == .tooMuchContext)
        #expect(engine.isConversationFull)
        #expect(!engine.canFollowUp)
    }

    @Test("a first question that does not fit is not a full conversation")
    func firstQuestionThatDoesNotFitIsNotFull() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [ScriptedAnswerModel.Turn(failure: AskFailure.tooMuchContext)],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)
        let (_, failure) = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(failure as? AskFailure == .tooMuchContext)
        #expect(!engine.isConversationFull)
        #expect(!engine.canFollowUp)
    }

    @Test("a first answer from the book's own sentence is restated with the next question")
    func kinshipFirstAnswerIsRestated() async throws {
        let (store, source, boundary, directory) = try AskFixture.syntheticStore(
            chapters: [AskEngineTests.kinshipChapter],
        )
        defer { AskFixture.remove(directory) }
        let model = ScriptedAnswerModel(
            turns: [.answer("Dask trained Ryn to trust nobody.\nSources: 1")],
            contextSize: Self.cloudWindow,
        )
        let engine = Self.cloudEngine(model, store: store, source: source, boundary: boundary)
        let (events1, _) = await AskEngineTests.drain(engine.ask(
            question: "What is the name of Ryn's brother?", source: source, boundary: boundary,
        ))
        let answer1 = try #require(AskEngineTests.answer(events1))
        #expect(answer1.origin == .book)
        #expect(await model.received.isEmpty)
        #expect(engine.canFollowUp)

        let (events2, _) = await AskEngineTests.drain(engine.followUp(question: "What did he teach her?"))
        #expect(AskEngineTests.answer(events2)?.notYetRevealed == false)
        let calls = await model.received
        try #require(calls.count == 1)
        #expect(calls[0].prompt.contains("Question: What is the name of Ryn's brother?"))
        #expect(calls[0].prompt.contains("Answer: \(answer1.text)"))
    }

    // MARK: - History

    @Test("history keeps the newest three whole and shortens or drops the oldest past the budget")
    func historyBudget() {
        let long = String(repeating: "She walked on through the long dark hall and wondered. ", count: 12)
        let exchanges = (1 ... 6).map {
            AskConversation.Exchange(question: "Question number \($0)?", answer: "\(long)[\($0)]", cited: [])
        }
        let note = try! #require(AskFollowUp.restatedHistory(exchanges, tokenBudget: 700))
        // The newest three, whole and without their citation marks.
        for index in 4 ... 6 {
            #expect(note.contains("Question: Question number \(index)?\nAnswer: "))
        }
        #expect(!note.contains("[6]"))
        // Something older went short or went, never whole.
        #expect(!note.contains("Question: Question number 1?\nAnswer: "))
        // Oldest first.
        let fourth = try! #require(note.range(of: "Question number 4?"))
        let sixth = try! #require(note.range(of: "Question number 6?"))
        #expect(fourth.lowerBound < sixth.lowerBound)
        #expect(AskFollowUp.restatedHistory([], tokenBudget: 700) == nil)
    }

    @Test("citation marks are taken out of a restated answer")
    func citationMarksAreStripped() {
        #expect(AskFollowUp.withoutCitationMarks("Alice fell [1]. The Rabbit ran [2, 3].") == "Alice fell. The Rabbit ran.")
        #expect(AskFollowUp.withoutCitationMarks("Pages [2–4] say so.") == "Pages say so.")
        #expect(AskFollowUp.withoutCitationMarks("No marks here.") == "No marks here.")
        // Brackets that are not citations stay.
        #expect(AskFollowUp.withoutCitationMarks("The sign read [DRINK ME].") == "The sign read [DRINK ME].")
    }

    @Test("carried excerpts are the newest answer's first, without repeats, up to the limit")
    func carriedExcerptsOrder() throws {
        func passage(_ spine: Int, _ start: Int) -> Passage {
            Passage(
                spineIndex: spine, ordinal: start / 50, start: start, end: start + 10, words: 2,
                text: "text \(spine) \(start)",
            )
        }
        let conversation = AskConversation()
        conversation.append(.init(question: "a", answer: "a", cited: [passage(1, 0), passage(1, 50)]))
        conversation.append(.init(question: "b", answer: "b", cited: [passage(2, 0), passage(1, 0)]))
        let carried = conversation.carried(limit: 3)
        #expect(carried.map(\.passage) == [passage(2, 0), passage(1, 0), passage(1, 50)])
        #expect(carried.map(\.priority) == [0, 1, 2])
        #expect(conversation.carried(limit: 1).map(\.passage) == [passage(2, 0)])
    }
}
