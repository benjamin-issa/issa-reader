import Foundation
import IssaCore
import Testing

@testable import IssaAsk

/// The one more request an answer gets when the name check refuses it.
///
/// Two promises, and every test here is about one of them. The second answer is
/// held to exactly the test the first was, so nothing unmet reaches the reader
/// by being said twice. And the reader is never worse off for it: whatever goes
/// wrong with the second request, they are told what they would have been told
/// after the first.
///
/// The same cases as Android's `AskAgainTest`.
struct AskAgainTests {
    typealias Turn = ScriptedAnswerModel.Turn

    static let question = "What did Alice follow down the hole?"
    /// The Cheshire Cat is in Chapter VI; every boundary here is Chapter I
    /// unless a test says otherwise.
    static let spoiler =
        "Alice followed a white rabbit down the hole. She was later guided by the Cheshire Cat.\nSources: 1"
    static let safe = "Alice followed a white rabbit into a large hole under the hedge.\nSources: 1"
    static let safeProse = "Alice followed a white rabbit into a large hole under the hedge."

    /// One question, the turns the model was scripted with, and everything
    /// that came of it.
    static func run(
        _ turns: [Turn], question: String = AskAgainTests.question, profile: AskProfile = .shipped,
        asksAgain: Bool = AskEngine.asksAgainAfterNameCheck, contextSize: Int = 4_096,
        spine: Int = AskFixture.Spine.chapterI,
    ) async throws -> (events: [AskEvent], failure: (any Error)?, calls: [ScriptedAnswerModel.Received]) {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let model = ScriptedAnswerModel(turns: turns, contextSize: contextSize)
        let engine = AskEngine(model: model, store: store, asksAgain: asksAgain, profile: profile)
        let (events, failure) = await AskEngineTests.drain(engine.ask(
            question: question, source: source, boundary: try AskFixture.endOf(spine: spine),
        ))
        return (events, failure, await model.received)
    }

    /// The ordinary refusal, whole: the sentence, nothing cited, nothing shown.
    static func expectRefused(
        _ events: [AskEvent], _ failure: (any Error)?,
        _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation,
    ) throws {
        #expect(failure == nil, comment, sourceLocation: sourceLocation)
        let answer = try #require(AskEngineTests.answer(events), comment, sourceLocation: sourceLocation)
        #expect(answer.notYetRevealed, comment, sourceLocation: sourceLocation)
        #expect(answer.text == AskAnswerParser.notYetSentinel, comment, sourceLocation: sourceLocation)
        #expect(answer.citations.isEmpty, comment, sourceLocation: sourceLocation)
        #expect(answer.sources.isEmpty, comment, sourceLocation: sourceLocation)
        #expect(answer.origin == .withheld, comment, sourceLocation: sourceLocation)
    }

    /// `prompt` as `askingAgain` should have left it.
    static func withNote(_ prompt: String, plain: Bool) -> String {
        let note = "\n\n" + AskPromptBuilder.askAgainNote
        let cue = "\n\nAnswer:"
        return plain && prompt.hasSuffix(cue)
            ? String(prompt.dropLast(cue.count)) + note + cue
            : prompt + note
    }

    // MARK: - What the second answer decides

    @Test("a refused answer is asked for once more, and a good second one is the answer")
    func aRefusedAnswerIsAskedForOnceMore() async throws {
        let (events, failure, calls) = try await Self.run([.answer(Self.spoiler), .answer(Self.safe)])
        #expect(failure == nil)
        #expect(calls.count == 2)
        let answer = try #require(AskEngineTests.answer(events))
        #expect(!answer.notYetRevealed)
        #expect(answer.text == Self.safeProse)
        #expect(answer.origin == .model)
        #expect(answer.sources.map(\.ordinal) == [1], "with the excerpt the second answer cited")
        #expect(events.filter { if case .answered = $0 { true } else { false } }.count == 1)
    }

    @Test("a second refusal stands, and there is no third request")
    func aSecondRefusalStands() async throws {
        let (events, failure, calls) = try await Self.run([
            .answer(Self.spoiler),
            .answer("Alice followed the rabbit, and will play croquet with the Duchess.\nSources: 1"),
            .answer(Self.safe),
        ])
        #expect(calls.count == 2)
        try Self.expectRefused(events, failure)
    }

    @Test("a second answer that says not yet is the answer")
    func theSecondAnswerMayBeNotYet() async throws {
        let (events, failure, calls) = try await Self.run([
            .answer(Self.spoiler), .answer("The story hasn't revealed that yet.\nSources: 1"),
        ])
        #expect(calls.count == 2)
        try Self.expectRefused(events, failure)
    }

    @Test("neither attempt ever draws a name the reader has not met")
    func neitherAttemptDrawsAnUnmetName() async throws {
        let second = "Alice followed the rabbit, and will play croquet with the Duchess.\nSources: 1"
        let (events, failure, calls) = try await Self.run([
            Turn(partials: SpoilerGateTests.everyPrefix(of: Self.spoiler)),
            Turn(partials: SpoilerGateTests.everyPrefix(of: second)),
        ])
        #expect(calls.count == 2)
        let partials = AskEngineTests.partials(events)
        #expect(partials.contains { $0.hasPrefix("Alice followed a white") }, "the first was drawn as it came")
        #expect(partials.contains { $0.hasPrefix("Alice followed the rabbit") }, "and so was the second")
        for unmet in ["Ch", "Cheshire", "Du", "Duchess"] {
            #expect(!partials.contains { $0.split(separator: " ").contains { $0.hasPrefix(unmet) } }, "\(unmet)")
        }
        try Self.expectRefused(events, failure)
    }

    // MARK: - What the reader sees meanwhile

    @Test("the words of the first answer are taken back, and the sheet is thinking again")
    func theFirstAnswerIsTakenBack() async throws {
        let (events, _, _) = try await Self.run([.answer(Self.spoiler), .answer(Self.safe)])
        let cleared = try #require(events.firstIndex(of: .partial("")))
        #expect(events[events.index(after: cleared)] == .phase(.thinking))
        #expect(events.filter { $0 == .partial("") }.count == 1)
        #expect(events.filter { $0 == .phase(.thinking) }.count == 2)

        let before = events[..<cleared], after = events[(cleared + 1)...]
        #expect(!AskEngineTests.partials(Array(before)).isEmpty, "or there was nothing to take back")
        #expect(!before.contains { if case .answered = $0 { true } else { false } })
        // Then the second answer, drawn like any other.
        #expect(after.contains(.phase(.answering)))
        #expect(AskEngineTests.partials(Array(after)).allSatisfy { Self.safeProse.hasPrefix($0) && !$0.isEmpty })
    }

    // MARK: - Only the name check asks again

    @Test(
        "an answer the check passes, and one that says not yet, are asked for once",
        arguments: [
            (AskAgainTests.safe, false),
            ("The story hasn't revealed that yet.", true),
            ("The story hasn't revealed that yet.\nSources: 1, 2", true),
        ],
    )
    func nothingElseIsAskedAgain(scripted: String, isNotYet: Bool) async throws {
        let (events, failure, calls) = try await Self.run([.answer(scripted), .answer("Never asked for.")])
        #expect(failure == nil)
        #expect(calls.count == 1)
        #expect(AskEngineTests.answer(events)?.notYetRevealed == isNotYet)
        #expect(!events.contains(.partial("")))
        #expect(events.filter { $0 == .phase(.thinking) }.count == 1)
    }

    @Test("a first request that fails is a failure, asked once")
    func aFailedFirstRequestIsNotAskedAgain() async throws {
        let declined = try await Self.run([Turn(failure: AskFailure.declined), .answer(Self.safe)])
        #expect(declined.failure as? AskFailure == .declined)
        #expect(AskEngineTests.answer(declined.events) == nil)
        #expect(declined.calls.count == 1)

        // Nothing but a footer: a failure too, and not the check's doing.
        let blank = try await Self.run([Turn(partials: ["Sources: 1"]), .answer(Self.safe)])
        #expect(blank.failure as? AskFailure == .other(AskFailure.couldNotAnswer))
        #expect(blank.calls.count == 1)
    }

    @Test("a question refused before the model is not asked at all")
    func aRefusedQuestionIsNotAsked() async throws {
        let (events, failure, calls) = try await Self.run(
            [.answer(Self.safe)], question: "Who is the Cheshire Cat?",
        )
        #expect(calls.isEmpty)
        try Self.expectRefused(events, failure)
    }

    @Test("with the switch off, a refused answer is refused at once")
    func theSwitchOffAsksOnce() async throws {
        #expect(AskEngine.asksAgainAfterNameCheck, "what ships")
        let (events, failure, calls) = try await Self.run(
            [.answer(Self.spoiler), .answer(Self.safe)], asksAgain: false,
        )
        #expect(calls.count == 1)
        #expect(!events.contains(.partial("")))
        try Self.expectRefused(events, failure)
    }

    // MARK: - What is sent the second time

    @Test(
        "the second request is the first with the note, whatever shape the prompt is",
        arguments: [
            (AskProfile.device, 4_096, true),
            (AskProfile(name: "plain-reminder", reminder: AskPromptBuilder.appleReminder), 4_096, true),
            (AskProfile.provider(kind: .anthropic, shape: .passages), 200_000, false),
            (AskProfile.provider(kind: .openAI, shape: .passages), 200_000, false),
        ],
    )
    func theSecondRequestAddsOnlyTheNote(profile: AskProfile, window: Int, plain: Bool) async throws {
        let (events, _, calls) = try await Self.run(
            [.answer(Self.spoiler), .answer(Self.safe)], profile: profile, contextSize: window,
        )
        try #require(calls.count == 2)
        #expect(calls[1].prompt == Self.withNote(calls[0].prompt, plain: plain))
        #expect(calls[0].prompt != calls[1].prompt)
        #expect(!calls[0].prompt.contains(AskPromptBuilder.askAgainNote))
        #expect(calls[1].instructions == calls[0].instructions)
        #expect(calls[1].options == calls[0].options)
        #expect(calls[1].toolNames == calls[0].toolNames)
        // Never told which word it was.
        #expect(!calls[1].prompt.localizedCaseInsensitiveContains("cheshire"))
        #expect(AskEngineTests.answer(events)?.text == Self.safeProse)
    }

    @Test("a prompt that had to shrink is asked again at the size that fitted")
    func aShrunkPromptIsAskedAgainAtItsOwnSize() async throws {
        let (events, _, calls) = try await Self.run([
            Turn(failure: AskFailure.tooMuchContext), .answer(Self.spoiler), .answer(Self.safe),
        ])
        try #require(calls.count == 3)
        #expect(calls[1].prompt.count < calls[0].prompt.count)
        #expect(calls[2].prompt == Self.withNote(calls[1].prompt, plain: true))
        #expect(AskEngineTests.answer(events)?.text == Self.safeProse)
    }

    /// A window so small that the rules and the answer alone are over it, so
    /// the one excerpt was sent anyway. The note would only push the prompt
    /// further past the end, and an excerpt dropped to make room would be a
    /// different question. A little more window, and there is room.
    @Test("with no room for the note, nothing is trimmed and nothing is asked again")
    func noRoomForTheNote() async throws {
        let (events, failure, calls) = try await Self.run(
            [.answer(Self.spoiler), .answer(Self.safe)], contextSize: 500,
        )
        #expect(calls.count == 1)
        #expect(!events.contains(.partial("")))
        try Self.expectRefused(events, failure)

        let roomier = try await Self.run([.answer(Self.spoiler), .answer(Self.safe)], contextSize: 800)
        #expect(roomier.calls.count == 2)
        #expect(AskEngineTests.answer(roomier.events)?.text == Self.safeProse)
    }

    // MARK: - When the second request fails

    /// Every way a model says it did not answer, and a few it never says. The
    /// reader asked one question, and the first answer already settled it.
    @Test("a second request that fails, however it fails, leaves the refusal")
    func aFailedSecondRequestLeavesTheRefusal() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let failures: [any Error & Sendable] = [
            AskFailure.declined, AskFailure.busy, AskFailure.modelDownloading, AskFailure.unsupportedLanguage,
            AskFailure.tooMuchContext, AskFailure.timedOut, AskFailure.unavailable, AskFailure.indexFailed,
            AskFailure.backgroundExpired, AskFailure.cloudLimitReached(resetDate: nil),
            AskFailure.cloudUnreachable, AskFailure.keyRefused, AskFailure.outOfCredit, AskFailure.rateLimited,
            AskFailure.modelUnavailable, AskFailure.providerUnreachable, AskFailure.other("Something else."),
            ScriptedAnswerModel.ScriptedError.scripted, URLError(.networkConnectionLost),
            // From the model, with nobody having cancelled anything: not the
            // reader's, so not a question that quietly disappears.
            CancellationError(),
        ]
        for failure in failures {
            // Some words first: a connection that drops mid-answer.
            let model = ScriptedAnswerModel(turns: [
                .answer(Self.spoiler),
                Turn(partials: ["Alice followed a white rabbit "], failure: failure),
                .answer(Self.safe),
            ])
            let turnstile = AskTurnstile()
            let engine = AskEngine(model: model, store: store, turnstile: turnstile)
            let (events, thrown) = await AskEngineTests.drain(engine.ask(
                question: Self.question, source: source, boundary: boundary,
            ))
            // Two, for `.tooMuchContext` as well: the second request's overflow
            // is not the shrinking loop's to act on.
            #expect(await model.received.count == 2, "\(failure)")
            try Self.expectRefused(events, thrown, "\(failure)")
            #expect(await turnstile.ifFree {}, "\(failure) kept the turn")
        }
    }

    @Test("a second answer with no prose in it leaves the refusal")
    func aBlankSecondAnswerLeavesTheRefusal() async throws {
        let (events, failure, calls) = try await Self.run([
            .answer(Self.spoiler), Turn(partials: ["Sources: 1"]), .answer(Self.safe),
        ])
        #expect(calls.count == 2)
        try Self.expectRefused(events, failure)
    }

    /// The first request took the last of the day's allowance. That is not what
    /// this question is told; the next one is.
    @Test("an allowance that runs out on the second request is the next question's to hear about")
    func theAllowanceRunsOutOnTheSecondRequest() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let spent = AskFailure.cloudLimitReached(resetDate: Date(timeIntervalSince1970: 1_800_000_000))
        let model = ScriptedAnswerModel(
            turns: [.answer("Alice followed a white rabbit.\nSources: 1"), .answer(Self.spoiler), Turn(failure: spent)],
            contextSize: RestatedFollowUpTests.cloudWindow,
        )
        let engine = RestatedFollowUpTests.cloudEngine(model, store: store, source: source, boundary: boundary)
        _ = await AskEngineTests.drain(engine.ask(question: Self.question, source: source, boundary: boundary))

        let (events, failure) = await AskEngineTests.drain(engine.followUp(question: "What happens to Alice next?"))
        try Self.expectRefused(events, failure)
        #expect(await model.received.count == 3)
        #expect(engine.canFollowUp, "the conversation is as it was")

        let (_, next) = await AskEngineTests.drain(engine.followUp(question: "What did Alice drink?"))
        #expect(next as? AskFailure == spent)
    }

    // MARK: - Cancelling

    @Test("cancelling during the second request ends without an answer, and gives the turn back", .timeLimit(.minutes(1)))
    func cancellingDuringTheSecondRequest() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let model = ScriptedAnswerModel(turns: [
            .answer(Self.spoiler),
            Turn(partials: ["Alice fell down "], holdsAfterPartials: 1),
        ])
        let turnstile = AskTurnstile()
        let engine = AskEngine(model: model, store: store, turnstile: turnstile)
        let stream = engine.ask(
            question: Self.question, source: source,
            boundary: try AskFixture.endOf(spine: AskFixture.Spine.chapterI),
        )
        let seen = AskEngineTests.Collected()
        let consumer = Task { await AskEngineTests.drain(stream, into: seen) }
        await model.waitUntilHolding()
        consumer.cancel()
        _ = await consumer.value

        // Waits for the turn, so this returns only once it has been given back.
        await turnstile.withTurn {}
        #expect(AskEngineTests.answer(await seen.events) == nil)
        #expect(await model.received.count == 2)
    }

    @Test("cancelling between the two requests never sends the second", .timeLimit(.minutes(1)))
    func cancellingBetweenTheRequests() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let model = ScriptedAnswerModel(turns: [.answer(Self.spoiler), .answer(Self.safe)])
        let turnstile = AskTurnstile()
        let gate = AskTurnstileTests.Gate()
        let engine = AskEngine(
            model: model, store: store, tools: [HoldingTool(gate: gate)], turnstile: turnstile,
        )
        let stream = engine.ask(
            question: Self.question, source: source,
            boundary: try AskFixture.endOf(spine: AskFixture.Spine.chapterI),
        )
        let seen = AskEngineTests.Collected()
        let consumer = Task { await AskEngineTests.drain(stream, into: seen) }
        // The first answer has been refused, and its tools are being given
        // their searches back: exactly between the two.
        await gate.waitUntilHeld()
        consumer.cancel()
        _ = await consumer.value
        await gate.open()

        await turnstile.withTurn {}
        #expect(AskEngineTests.answer(await seen.events) == nil)
        #expect(await model.received.count == 1)
    }

    /// A tool that stops the engine the second time it is made ready.
    actor HoldingTool: AskTool {
        nonisolated let name = "searchBook"
        nonisolated let toolDescription = "Search the part of the book the reader has already read."
        nonisolated let callLimit = 2
        private let gate: AskTurnstileTests.Gate
        private var times = 0

        init(gate: AskTurnstileTests.Gate) { self.gate = gate }

        func beginGeneration(numberingFrom _: Int) async {
            times += 1
            if times == 2 { await gate.wait() }
        }
    }

    // MARK: - One turn for both requests

    @Test("a question that is waiting does not get in between the two requests", .timeLimit(.minutes(1)))
    func bothRequestsAreOneTurn() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let model = ScriptedAnswerModel(turns: [
            Turn(partials: [Self.spoiler], holdsAfterPartials: 1), .answer(Self.safe),
            .answer("Alice landed on a heap of sticks.\nSources: 1"),
        ])
        let turnstile = AskTurnstile()
        let first = AskEngine(model: model, store: store, turnstile: turnstile)
        let second = AskEngine(model: model, store: store, turnstile: turnstile)
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)

        let firstTask = Task {
            await AskEngineTests.drain(first.ask(question: Self.question, source: source, boundary: boundary))
        }
        await model.waitUntilHolding()
        let seen = AskEngineTests.Collected()
        let secondTask = Task {
            await AskEngineTests.drain(second.ask(
                question: "Where did Alice land at the bottom?", source: source, boundary: boundary,
            ), into: seen)
        }
        try await AskEngineTests.expectQueued(behind: turnstile, model: model, seen: seen)
        await model.release()

        let (firstEvents, _) = await firstTask.value
        let (secondEvents, _) = await secondTask.value
        #expect(AskEngineTests.answer(firstEvents)?.text == Self.safeProse)
        #expect(AskEngineTests.answer(secondEvents)?.text == "Alice landed on a heap of sticks.")
        let calls = await model.received
        try #require(calls.count == 3)
        #expect(calls[1].prompt == Self.withNote(calls[0].prompt, plain: true))
        #expect(calls[2].prompt.contains("Where did Alice land at the bottom?"))
        #expect(await model.peakConcurrency == 1)
    }

    // MARK: - The search

    /// Searches until it is told there are no more, then gives its next answer,
    /// citing the first excerpt it found.
    actor SearchingModel: AnswerModel {
        nonisolated let contextSize = 200_000
        nonisolated let runsItsOwnToolLoop = true
        private let answers: [String]
        private(set) var searches: [[String]] = []

        init(answers: [String]) { self.answers = answers }

        func tokenCount(for text: String) async throws -> Int { AskPromptBuilder.conservativeTokens(text) }
        func prewarm() async {}
        nonisolated func answer(
            instructions _: String, prompt _: String, tools: [any AskTool], options _: AskGenerationOptions,
        ) -> AsyncThrowingStream<String, any Error> {
            AsyncThrowingStream { continuation in
                Task {
                    continuation.yield(await self.next(tools))
                    continuation.finish()
                }
            }
        }

        private func next(_ tools: [any AskTool]) async -> String {
            var found: [String] = []
            for _ in 0 ..< 10 where found.last != BookSearchTool.exhausted {
                found.append(await tools.first?.call(query: "rabbit") ?? "no tool")
            }
            searches.append(found)
            let cited = found.first.map { $0.dropFirst().prefix { $0 != "]" } } ?? ""
            return answers[min(searches.count, answers.count) - 1] + "\nSources: \(cited)"
        }
    }

    @Test(
        "the second request has its searches back, numbered as the first's were",
        arguments: [AskProfile.ContextShape.passages, .everythingRead],
    )
    func theSearchIsReadyAgain(shape: AskProfile.ContextShape) async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = SearchingModel(answers: [
            "Alice followed a white rabbit and met the Cheshire Cat.", Self.safeProse,
        ])
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary,
            profile: .provider(kind: .openAI, shape: shape), package: source.package,
        )
        let (events, failure) = await AskEngineTests.drain(engine.ask(
            question: Self.question, source: source, boundary: boundary,
        ))
        #expect(failure == nil)
        let searches = await model.searches
        try #require(searches.count == 2)
        #expect(searches[0].count == BookSearchTool.providerSizing.calls + 1, "all of them, then the refusal")
        #expect(searches[0].first?.hasPrefix("[") == true)
        #expect(searches[1] == searches[0])

        let answer = try #require(AskEngineTests.answer(events))
        #expect(answer.text == Self.safeProse)
        #expect(answer.sources.map(\.ordinal) == answer.citations)
        #expect(answer.sources.count == 1, "an excerpt the second request's search found")
    }

    // MARK: - Everything read

    /// A provider's window, and its own count of a long prompt.
    final class CountingModel: AnswerModel, @unchecked Sendable {
        let base: ScriptedAnswerModel
        private let lock = NSLock()
        private var counts = 0
        init(turns: [Turn]) { base = ScriptedAnswerModel(turns: turns, contextSize: 5_000_000) }
        var countsAsked: Int { lock.withLock { counts } }
        var contextSize: Int { 5_000_000 }
        /// High enough that Chapter I is over `AskEngine.countAbove`.
        var tokenScale: Double { 100 }
        var runsItsOwnToolLoop: Bool { true }
        func tokenCount(for text: String) async throws -> Int { AskPromptBuilder.conservativeTokens(text) }
        func prewarm() async {}
        func exactTokenCount(instructions _: String, prompt: String, tools _: [any AskTool]) async -> Int? {
            lock.withLock { counts += 1 }
            return AskPromptBuilder.conservativeTokens(prompt) * 100
        }
        func answer(
            instructions: String, prompt: String, tools: [any AskTool], options: AskGenerationOptions,
        ) -> AsyncThrowingStream<String, any Error> {
            base.answer(instructions: instructions, prompt: prompt, tools: tools, options: options)
        }
    }

    @Test("everything read is sent again as it was, without counting the book twice")
    func everythingReadIsAskedAgain() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        for (last, isAnswered) in [
            (Turn.answer(Self.safe), true),
            // An overflow the second time does not start the passages over.
            (Turn(failure: AskFailure.tooMuchContext), false),
        ] {
            let model = CountingModel(turns: [.answer(Self.spoiler), last])
            let engine = AskEngine.forQuestion(
                model: model, store: store, bookUUID: source.bookUUID, boundary: boundary,
                profile: .provider(kind: .anthropic, shape: .everythingRead, ceiling: 5_000_000),
                package: source.package,
            )
            let (events, failure) = await AskEngineTests.drain(engine.ask(
                question: Self.question, source: source, boundary: boundary,
            ))
            #expect(failure == nil)
            #expect(AskEngineTests.answer(events)?.notYetRevealed == !isAnswered)
            let calls = await model.base.received
            try #require(calls.count == 2)
            #expect(calls[1].prompt == Self.withNote(calls[0].prompt, plain: false))
            #expect(calls[1].options == calls[0].options)
            let prefix = try #require(calls[1].options.cacheablePrefix)
            #expect(prefix > 0)
            #expect(calls[1].prompt.utf16.prefix(prefix).elementsEqual(calls[0].prompt.utf16.prefix(prefix)))
            #expect(model.countsAsked == 1)
        }
    }

    // MARK: - Follow-ups

    static func providerEngine(_ model: any AnswerModel, store: AskIndexStore, thread: AskThread) -> AskEngine {
        AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages), thread: thread,
        )
    }

    @Test("a follow-up asked twice adds one turn to the conversation, the one the reader was shown")
    func onlyTheKeptAnswerEntersTheThread() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1"),
                .answer("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
                .answer("She found a little bottle marked for drinking.\nSources: 1"),
            ],
            contextSize: 200_000, runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = Self.providerEngine(model, store: store, thread: thread)
        _ = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        let (events, failure) = await AskEngineTests.drain(
            engine.followUp(question: "What happens to Alice next?"),
        )
        #expect(failure == nil)
        #expect(AskEngineTests.answer(events)?.text == "She found a little bottle marked for drinking.")

        let calls = await model.received
        try #require(calls.count == 3)
        #expect(calls[2].prompt == Self.withNote(calls[1].prompt, plain: false))
        #expect(calls[2].options.thread === thread)
        // Question, answer, question, answer: the refused one is in neither.
        let history = thread.decoded.compactMap { $0["content"] as? String }
        #expect(history == [
            calls[0].prompt, "Alice followed the White Rabbit.\nSources: 1",
            calls[2].prompt, "She found a little bottle marked for drinking.\nSources: 1",
        ])
        #expect(engine.canFollowUp)
    }

    /// `ChatCompletionsWire` closes the conversation itself when a server says
    /// the prompt did not fit, or reports fewer tokens than were sent — which
    /// one that counts only what it had not cached does on a second, almost
    /// identical request.
    final class LatchingModel: AnswerModel, @unchecked Sendable {
        let base: ScriptedAnswerModel
        private let latchingCall: Int
        private let lock = NSLock()
        private var calls = 0
        init(turns: [Turn], latchingCall: Int) {
            base = ScriptedAnswerModel(turns: turns, contextSize: 200_000, runsItsOwnToolLoop: true)
            self.latchingCall = latchingCall
        }
        var contextSize: Int { 200_000 }
        var runsItsOwnToolLoop: Bool { true }
        func tokenCount(for text: String) async throws -> Int { AskPromptBuilder.conservativeTokens(text) }
        func prewarm() async {}
        func answer(
            instructions: String, prompt: String, tools: [any AskTool], options: AskGenerationOptions,
        ) -> AsyncThrowingStream<String, any Error> {
            let call = lock.withLock { calls += 1; return calls }
            if call == latchingCall { options.thread?.markFull() }
            return base.answer(instructions: instructions, prompt: prompt, tools: tools, options: options)
        }
    }

    @Test("a second request that did not fit does not end the conversation")
    func aFailedSecondRequestLeavesTheConversationOpen() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = LatchingModel(turns: [
            .answer("Alice followed the White Rabbit.\nSources: 1"),
            .answer("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
            Turn(failure: AskFailure.tooMuchContext),
            .answer("She drank from a little bottle.\nSources: 1"),
        ], latchingCall: 3)
        let thread = AskThread()
        let engine = Self.providerEngine(model, store: store, thread: thread)
        _ = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        let kept = try #require(thread.items)

        let (events, failure) = await AskEngineTests.drain(
            engine.followUp(question: "What happens to Alice next?"),
        )
        try Self.expectRefused(events, failure)
        #expect(thread.items == kept)
        #expect(!engine.isConversationFull)
        #expect(engine.canFollowUp)

        let (next, _) = await AskEngineTests.drain(engine.followUp(question: "What did Alice drink?"))
        #expect(AskEngineTests.answer(next)?.text == "She drank from a little bottle.")
        #expect(await model.base.received.count == 4)
    }

    @Test("a restated follow-up asked twice is remembered by its second answer, without the note")
    func aRestatedFollowUpIsRememberedByItsSecondAnswer() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1"),
                .answer("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
                .answer("She found a little bottle marked for drinking.\nSources: 1"),
                .answer("She grew very small.\nSources: 1"),
            ],
            contextSize: RestatedFollowUpTests.cloudWindow,
        )
        let engine = RestatedFollowUpTests.cloudEngine(model, store: store, source: source, boundary: boundary)
        _ = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        let (events, _) = await AskEngineTests.drain(engine.followUp(question: "What happens to Alice next?"))
        #expect(AskEngineTests.answer(events)?.text == "She found a little bottle marked for drinking.")
        _ = await AskEngineTests.drain(engine.followUp(question: "What did it do to her?"))

        let calls = await model.received
        try #require(calls.count == 4)
        #expect(calls[2].prompt == Self.withNote(calls[1].prompt, plain: true))
        #expect(calls[3].prompt.contains("Answer: She found a little bottle marked for drinking."))
        #expect(!calls[3].prompt.contains("Cheshire"))
        #expect(!calls[3].prompt.contains(AskPromptBuilder.askAgainNote))
    }

    // MARK: - Series

    /// Varek and Mirella are in Book 2's unread chapter, and in the preview of
    /// it at the back of Book 1. Torin is only in Book 1.
    @Test("a series question's second answer is held to every book the reader has read, and no more")
    func aSeriesQuestionIsAskedAgain() async throws {
        let dir = try AskFixture.temporaryDirectory()
        defer { AskFixture.remove(dir) }
        let (book1, book2) = try SeriesAskTests.makeSeriesBooks(in: dir)
        let store = AskIndexStore(directory: dir, paratextFilteringEnabled: false)
        let boundary = ReadingBoundary(spineIndex: 0, charOffset: 100_000)
        let scope = SeriesAskTests.makeScope(book1: book1, book2: book2, book2Boundary: boundary)

        for (second, isAnswered) in [
            ("Torin was the captain of the Iron Watch, and taught Kestrel to read the stars.\nSources: 1", true),
            ("Torin was a captain, and is avenged when Mirella is found.\nSources: 1", false),
        ] {
            let model = ScriptedAnswerModel(
                turns: [.answer("Torin warned Kestrel about Varek.\nSources: 1"), .answer(second), .answer(Self.safe)],
                contextSize: 200_000, runsItsOwnToolLoop: true,
            )
            let engine = AskEngine.forQuestion(
                model: model, store: store, scope: scope,
                profile: .provider(kind: .openAI, shape: .passages),
            )
            let (events, failure) = await AskEngineTests.drain(engine.ask(
                question: "Who is Torin?", source: book2, boundary: boundary,
            ))
            #expect(failure == nil)
            let answer = try #require(AskEngineTests.answer(events))
            #expect(answer.notYetRevealed == !isAnswered, "\(second)")
            #expect(answer.sources.isEmpty == !isAnswered, "\(second)")
            let calls = await model.received
            try #require(calls.count == 2, "\(second)")
            #expect(calls[1].prompt == Self.withNote(calls[0].prompt, plain: false))
        }
    }

    // MARK: - The word itself

    /// The word is invented here and written nowhere else, so finding it in the
    /// log at all, from any test, is this answer's leak.
    @Test("the refused word reaches no log line, no second prompt and no event")
    func theRefusedWordGoesNowhere() async throws {
        let name = "asked-again-log-check"
        func mine() -> [Substring] {
            IssaLog.export().split(separator: "\n").filter { $0.contains("provider=\(name)") }
        }
        let logged = mine().count
        let (events, failure, calls) = try await Self.run([
            .answer("Alice followed a white rabbit, and Quillomere waits below with Vantrisk.\nSources: 1"),
            Turn(partials: ["Alice followed Quillomere and"], failure: AskFailure.providerUnreachable),
        ], profile: AskProfile(name: name))
        try Self.expectRefused(events, failure)
        try #require(calls.count == 2)

        let lines = mine().dropFirst(logged)
        #expect(lines.count == 2)
        #expect(lines.first?.contains("ask asked again after the name check") == true)
        #expect(lines.first?.contains("attempt=2") == true)
        #expect(lines.first?.contains("unmet=2") == true, "how many, and nothing about which")
        #expect(lines.last?.contains("ask second attempt failed") == true)
        for word in ["quillomere", "vantrisk"] {
            #expect(!IssaLog.export().localizedCaseInsensitiveContains(word))
            #expect(!calls[1].prompt.localizedCaseInsensitiveContains(word))
            #expect(!"\(events)".localizedCaseInsensitiveContains(word))
        }
    }

    // MARK: - The note

    @Test("the note is the sentence both platforms send, and ends on the exact not-yet reply")
    func theNoteIsWordForWord() {
        #expect(AskPromptBuilder.askAgainNote == """
        Answer only from the book text above, in its own words where you can. Leave out anything it does \
        not state, and use a name only if it is written there. If that leaves no answer, reply with \
        exactly: The story hasn't revealed that yet.
        """)
        #expect(AskPromptBuilder.askAgainNote.hasSuffix(AskAnswerParser.notYetSentinel))
    }

    @Test("the note goes before the plain style's cue, after everything else, and only where it fits")
    func theNoteIsPlaced() throws {
        let note = AskPromptBuilder.askAgainNote
        func built(_ prompt: String, spare: Int = 70) -> AskPromptBuilder.Built {
            AskPromptBuilder.Built(
                prompt: prompt, passages: [], promptTokens: 100, dropped: 0, cacheablePrefix: 12, spareTokens: spare,
            )
        }
        let plain = "Excerpts:\n[1] (Section 1) One.\n\nQuestion: Who?\n\nAnswer:"
        let again = try #require(AskPromptBuilder.askingAgain(built(plain), noteTokens: 70, style: .plain))
        #expect(again.prompt == "Excerpts:\n[1] (Section 1) One.\n\nQuestion: Who?\n\n\(note)\n\nAnswer:")
        #expect(again.promptTokens == 170)
        #expect(again.spareTokens == 0)
        #expect(again.cacheablePrefix == 12)

        let reminded = "Question: Who?\n\nTwo sentences."
        #expect(AskPromptBuilder.askingAgain(built(reminded), noteTokens: 70, style: .plain)?.prompt
            == reminded + "\n\n" + note)
        // A question that happens to end on the cue is still a question.
        let tagged = "<question>\nWhat did she\n\nAnswer:"
        for style in [AskPromptBuilder.PromptStyle.tagged, .sandwich] {
            #expect(AskPromptBuilder.askingAgain(built(tagged), noteTokens: 70, style: style)?.prompt
                == tagged + "\n\n" + note)
        }

        #expect(AskPromptBuilder.askingAgain(built(plain, spare: 69), noteTokens: 70, style: .plain) == nil)
    }

    @Test("a packed prompt knows what the window has left, and the note fits what the builder keeps back")
    func spareTokensAreWhatIsLeft() async throws {
        let passages = (0 ..< 40).map { AskPromptBuilderTests.passage($0) }
        let counter = AskPromptBuilderTests.counter
        let built = await AskPromptBuilder.build(
            question: "Who?", ranked: AskPromptBuilderTests.ranked(passages), contextSize: 3_000,
            hasTool: false, tokenCount: counter,
        )
        #expect(built.dropped > 0, "or the window was never the limit")
        let instructions = try await counter(AskPromptBuilder.instructions)
        #expect(built.spareTokens
            == 3_000 - instructions - AskPromptBuilder.Budget.responseTokens - built.promptTokens)
        #expect(built.spareTokens >= AskPromptBuilder.Budget.margin)

        let everything = AskPromptBuilder.buildEverythingRead(
            question: "Who?", passages: passages, ceiling: 1_000_000, contextSize: 3_000,
            instructions: AskPromptBuilder.instructions, responseTokens: 250, finishedBefore: 3,
            render: { $0.displayText },
        )
        #expect(everything.dropped > 0)
        #expect(everything.spareTokens
            == 3_000 - AskPromptBuilder.conservativeTokens(AskPromptBuilder.instructions) - 250
            - everything.promptTokens)
        #expect(everything.spareTokens >= AskPromptBuilder.Budget.margin)
        // Whatever the tokeniser, up to Claude's one and a half to the estimate.
        #expect(Double(AskPromptBuilder.conservativeTokens(AskPromptBuilder.askAgainNote)) * 1.5
            < Double(AskPromptBuilder.Budget.margin))
    }
}
