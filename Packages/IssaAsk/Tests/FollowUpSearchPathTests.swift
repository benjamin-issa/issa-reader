import Foundation
import Synchronization
import Testing

@testable import IssaAsk

/// The follow-up search path and the threaded tool replay (review findings
/// L1/R18): what the 1.10.0 stress test found had no tests. A provider's
/// follow-ups widen the `searchBook` tool and carry its excerpts from turn to
/// turn, and none of that was exercised — the scripted model never calls a
/// tool.
struct FollowUpSearchPathTests {
    /// The app's own provider profile for a 200K-window model: everything read
    /// so far, the provider prompt, the search tool.
    static func appProfile(_ kind: ProviderKind = .openAI) -> AskProfile {
        AskProfile.provider(
            for: ProviderModel(id: "gpt-6.2-sol", displayName: "GPT", contextSize: 200_000, supportsEffort: true),
            kind: kind,
        )
    }

    /// Words that first appear in *Alice* well after Chapter II.
    static let laterMarkers = ["Cheshire", "Pig and Pepper", "Mad Tea-Party", "Hatter", "Dormouse",
                               "Mock Turtle", "Gryphon", "flamingo", "Knave", "tarts"]

    @Test("six follow-ups at the end of Chapter II never put later text in any prompt")
    func followUpsNeverSeePastTheBoundary() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: Array(repeating: .answer("She was in the pool of tears.\nSources: 1"), count: 8),
            contextSize: 200_000, runsItsOwnToolLoop: true,
        )
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary,
            profile: Self.appProfile(), package: source.package, threadCacheKey: "follow-up-path",
        )
        let asked = ["Where is Alice?", "And then?", "Who else is there?", "What does the cat do later?",
                     "Switching topics, who is the Hatter?", "Does she ever play croquet?",
                     "Unrelated: tell me about the Duchess and the baby"]
        _ = await AskEngineTests.drain(engine.ask(question: asked[0], source: source, boundary: boundary))
        for question in asked.dropFirst() {
            _ = await AskEngineTests.drain(engine.followUp(question: question))
        }
        let calls = await model.received
        #expect(calls.count >= 2)
        // Only words that truly first appear after Chapter II, and never the
        // reader's own question text.
        let early = try (0 ... AskFixture.Spine.chapterII).map { try AskFixture.text(spine: $0) }.joined()
        let markers = Self.laterMarkers.filter { !early.contains($0) }
        #expect(!markers.isEmpty)
        for (index, call) in calls.enumerated() {
            var prompt = call.prompt
            for question in asked { prompt = prompt.replacingOccurrences(of: question, with: "") }
            for marker in markers {
                #expect(!prompt.contains(marker), "call \(index) carried later text: \(marker)")
            }
        }
        // Every model call in the conversation went out on the one thread.
        let threads = Set(calls.compactMap { $0.options.thread.map(ObjectIdentifier.init) })
        #expect(threads.count == 1)
    }

    @Test("the search tool, widened for follow-ups, still stops at a mid-chapter boundary")
    func followUpSearchStaysInsideTheBoundary() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let chapter = try AskFixture.text(spine: AskFixture.Spine.chapterII) as NSString
        let boundary = ReadingBoundary(spineIndex: AskFixture.Spine.chapterII, charOffset: chapter.length / 2)
        // A distinctive late stretch of the chapter, past the boundary.
        let late = chapter.substring(with: NSRange(location: chapter.length * 85 / 100, length: 120))
        let words = late.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count > 4 }
        let query = words.prefix(6).joined(separator: " ")
        let probe = words.prefix(3).joined(separator: " ")
        try #require(!probe.isEmpty)

        let tool = BookSearchTool(store: store, bookUUID: source.bookUUID, boundary: boundary,
                                  callLimit: 5, passageLimit: 12, tokenCap: 20_000)
        let early = try await store.retrieve(terms: QueryTerms.extract(from: "Alice rabbit"),
                                             in: source.bookUUID, before: boundary)
        await tool.beginGeneration(numberingFrom: 9, excluding: early.prefix(3).map(\.passage))
        #expect(!(await tool.call(query: query)).contains(probe), "the follow-up search returned text past the boundary")
        let plain = BookSearchTool(store: store, bookUUID: source.bookUUID, boundary: boundary)
        await plain.beginGeneration(numberingFrom: 1)
        #expect(!(await plain.call(query: query)).contains(probe))
    }

    @Test("a cancelled follow-up's clean-up never discards the next follow-up's history")
    func cancelledTurnDoesNotDropTheNextTurn() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1"),
                ScriptedAnswerModel.Turn(partials: ["She"], holdsAfterPartials: 1),
                .answer("She swam in the pool of tears.\nSources: 1"),
                .answer("The Mouse swam too.\nSources: 1"),
            ],
            contextSize: 200_000, runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(model: model, store: store, profile: AskProfile.provider(kind: .openAI),
                               thread: thread)
        _ = await AskEngineTests.drain(engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary))
        let afterTurn1 = thread.decoded.count

        let held = Task { await AskEngineTests.drain(engine.followUp(question: "Why?")) }
        await model.waitUntilHolding()
        held.cancel()
        // Asked at once, while the cancelled turn may still be unwinding.
        let (events3, failure3) = await AskEngineTests.drain(engine.followUp(question: "Where did she swim?"))
        _ = await held.value
        #expect(failure3 == nil)
        #expect(AskEngineTests.answer(events3)?.notYetRevealed == false)
        let afterTurn3 = thread.decoded.count
        #expect(afterTurn3 == afterTurn1 + 2, "turn 3's exchange must be kept (\(afterTurn1) -> \(afterTurn3))")

        _ = await AskEngineTests.drain(engine.followUp(question: "Who swam with her?"))
        #expect(thread.decoded.count == afterTurn3 + 2)
    }

    @Test("a follow-up's search continues the numbering and leaves out what the conversation has shown")
    func followUpSearchContinuesAndExcludes() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = SearchingModel(query: "rabbit")
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary,
            profile: AskProfile.provider(kind: .openAI, shape: .passages), threadCacheKey: "search-path",
        )

        let (events1, failure1) = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(failure1 == nil)
        let answer1 = try #require(AskEngineTests.answer(events1))
        let results = model.results
        try #require(results.count == 1)
        let first = try #require(SearchingModel.ordinals(in: results[0]).first)
        // The searched excerpt is cited and shown: the tool's numbering
        // continues the prompt's, so the citation resolves to it.
        #expect(answer1.sources.map(\.ordinal) == [first])

        let (events2, failure2) = await AskEngineTests.drain(engine.followUp(question: "And then what?"))
        #expect(failure2 == nil)
        let answer2 = try #require(AskEngineTests.answer(events2))
        let after = model.results
        try #require(after.count == 2)
        let second = SearchingModel.ordinals(in: after[1])
        // A second "rabbit" search finds new text, numbered past everything
        // the conversation has shown, or says the matches were already shown.
        if let next = second.first {
            #expect(next > first, "turn 2's search reused turn 1's numbering")
            #expect(answer2.sources.first?.ordinal == next)
        } else {
            #expect(after[1] == BookSearchTool.alreadyShown || after[1] == BookSearchTool.noMatches)
        }
        // Turn 1's searched excerpt is not handed over again.
        let firstText = try #require(answer1.sources.first?.passage.displayText.prefix(60))
        #expect(!after[1].contains(firstText))
        // The two turns are one thread.
        #expect(model.threads.count == 1)
    }
}

/// A provider-shaped model that searches once per turn and cites the first
/// excerpt the search returned, proposing the turn to the thread as the
/// scripted model does.
private final class SearchingModel: AnswerModel, @unchecked Sendable {
    let query: String
    private let state = Mutex<(results: [String], threads: Set<ObjectIdentifier>)>(([], []))

    init(query: String) { self.query = query }

    var results: [String] { state.withLock { $0.results } }
    var threads: Set<ObjectIdentifier> { state.withLock { $0.threads } }

    var contextSize: Int { 200_000 }
    var runsItsOwnToolLoop: Bool { true }
    func tokenCount(for text: String) async throws -> Int { text.count / 4 }
    func prewarm() async {}

    static func ordinals(in result: String) -> [Int] {
        result.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
            return Int(line[line.index(after: line.startIndex) ..< close])
        }
    }

    func answer(
        instructions: String, prompt: String, tools: [any AskTool], options: AskGenerationOptions,
    ) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            Task {
                let result = await tools.first?.call(query: query) ?? ""
                state.withLock {
                    $0.results.append(result)
                    if let thread = options.thread { $0.threads.insert(ObjectIdentifier(thread)) }
                }
                let cited = Self.ordinals(in: result).first
                let text = "The rabbit hurried on.\nSources: \(cited.map(String.init) ?? "1")"
                if let thread = options.thread {
                    var history = thread.decoded
                    history.append(["role": "user", "content": prompt])
                    history.append(["role": "assistant", "content": text])
                    if let data = try? JSONSerialization.data(withJSONObject: history, options: [.sortedKeys]) {
                        thread.propose(data)
                    }
                }
                continuation.yield(text)
                continuation.finish()
            }
        }
    }
}
