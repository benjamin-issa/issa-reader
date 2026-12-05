import Foundation
import Testing

@testable import IssaAsk

/// Ephemeral follow-up questions: prefix preservation, cache routing,
/// monotonic numbering, locked boundaries and spoiler quarantine.
struct FollowUpTests {
    // MARK: - Engine behaviour & spoiler safety

    @Test("follow-up sends only unseen excerpts numbered from the next ordinal and resolves Turn 1 citations")
    func followUpDeduplicatesAndContinuesNumbering() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }

        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice fell down the rabbit-hole after the White Rabbit.\nSources: 1"),
                .answer("The Mouse swam beside her in the pool of tears.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (turn1Events, failure1) = await AskEngineTests.drain(
            engine.ask(question: "Why did Alice fall down the rabbit hole?", source: source, boundary: boundary),
        )
        #expect(failure1 == nil)
        let answer1 = try #require(AskEngineTests.answer(turn1Events))
        #expect(!answer1.notYetRevealed)
        #expect(engine.canFollowUp)
        #expect(thread.hasHistory)

        let (turn2Events, failure2) = await AskEngineTests.drain(
            engine.followUp(question: "Who swam with Alice in the pool of tears?"),
        )
        #expect(failure2 == nil)
        let answer2 = try #require(AskEngineTests.answer(turn2Events))
        #expect(!answer2.notYetRevealed)
        // Citation [1] from Turn 1 still resolves cleanly on Turn 2.
        #expect(answer2.citations == [1])
        #expect(answer2.sources.count == 1)

        let calls = await model.received
        #expect(calls.count == 2)
        // Turn 2 must NOT restart numbering at id='1'.
        #expect(!calls[1].prompt.contains("<doc id='1'"))
        #expect(calls[1].options.thread === thread)
    }

    @Test("unmet name in a follow-up never reaches the model and leaves thread history unchanged")
    func unmetNameInFollowUpIsQuarantined() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }

        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1"),
                .answer("The Cheshire Cat grins.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (_, f1) = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(f1 == nil)
        let snapshotAfterTurn1 = try #require(thread.items)

        let (events2, f2) = await AskEngineTests.drain(
            engine.followUp(question: "who is the cheshire cat?"),
        )
        #expect(f2 == nil)
        let answer2 = try #require(AskEngineTests.answer(events2))
        #expect(answer2.notYetRevealed)
        #expect(answer2.origin == .withheld)
        #expect(await model.received.count == 1)
        #expect(thread.items == snapshotAfterTurn1)
    }

    @Test("vetting-withheld follow-up answer never enters thread history")
    func vettedOutFollowUpLeavesThreadUnchanged() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }

        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1"),
                // Leaks an unmet character (Cheshire Cat) on a met-word follow-up.
                .answer("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (_, f1) = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(f1 == nil)
        let snapshotAfterTurn1 = try #require(thread.items)

        let (events2, f2) = await AskEngineTests.drain(
            engine.followUp(question: "What happens to Alice next?"),
        )
        #expect(f2 == nil)
        let answer2 = try #require(AskEngineTests.answer(events2))
        #expect(answer2.notYetRevealed)
        #expect(answer2.origin == .withheld)
        // Vetting caught the leak; thread history stays byte-identical to Turn 1.
        #expect(thread.items == snapshotAfterTurn1)
    }

    @Test("follow-up with zero FTS matches and zero unmet names proceeds without an empty excerpts block")
    func zeroMatchFollowUpProceedsCleanly() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }

        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit down the hole.\nSources: 1"),
                .answer("She was curious about its pocket watch.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (_, f1) = await AskEngineTests.drain(
            engine.ask(question: "What did Alice follow?", source: source, boundary: boundary),
        )
        #expect(f1 == nil)

        // All stopwords -> 0 FTS hits, 0 unmet names.
        let (events2, f2) = await AskEngineTests.drain(
            engine.followUp(question: "Why did she do that?"),
        )
        #expect(f2 == nil)
        let answer2 = try #require(AskEngineTests.answer(events2))
        #expect(!answer2.notYetRevealed)
        let calls = await model.received
        #expect(calls.count == 2)
        #expect(!calls[1].prompt.contains("<excerpts>"))
        #expect(calls[1].prompt.contains("Question: Why did she do that?"))
    }

    // MARK: - OpenAI & Anthropic wire prefix preservation and cache routing

    @Test("OpenAI wire replays Turn 1 byte-for-byte with session_id header and prompt_cache_key on API key")
    func openAIWireReplaysPrefixAndRoutesCache() async throws {
        let reply1 = SSE.openAI([
            ["type": "response.output_item.done", "item": [
                "type": "reasoning", "id": "rs_1", "encrypted_content": "enc_blob_1",
            ]],
            ["type": "response.output_text.delta", "delta": "Answer one."],
            ["type": "response.output_item.done", "item": [
                "type": "message", "id": "msg_1", "role": "assistant", "status": "completed",
                "content": [["type": "output_text", "text": "Answer one."]],
            ]],
            ["type": "response.completed", "response": ["usage": ["input_tokens": 100, "output_tokens": 10]]],
        ])
        let reply2 = SSE.openAI([
            ["type": "response.output_text.delta", "delta": "Answer two."],
            ["type": "response.output_item.done", "item": [
                "type": "message", "id": "msg_2", "role": "assistant", "status": "completed",
                "content": [["type": "output_text", "text": "Answer two."]],
            ]],
            ["type": "response.completed", "response": [
                "usage": ["input_tokens": 120, "output_tokens": 10, "input_tokens_details": ["cached_tokens": 96]],
            ]],
        ])

        let (session, stubID) = StubProvider.session([
            StubProvider.Reply(body: reply1),
            StubProvider.Reply(body: reply2),
        ])
        let model = ProviderModel(id: "gpt-test", displayName: "GPT Test", contextSize: 200_000, supportsEffort: true)
        let thread = AskThread()
        let options = AskGenerationOptions(reasoning: .moderate, thread: thread)

        try await OpenAIWire.run(
            model: model, key: "sk-test", session: session,
            instructions: "Rules", prompt: "Turn 1 prompt", tools: [], options: options,
            emit: { _ in },
        )
        thread.keep()

        try await OpenAIWire.run(
            model: model, key: "sk-test", session: session,
            instructions: "Rules", prompt: "Turn 2 follow-up", tools: [], options: options,
            emit: { _ in },
        )
        thread.keep()

        let sent = StubProvider.requests(stubID)
        #expect(sent.count == 2)
        #expect(sent[0].headers["session_id"] == thread.id)
        #expect(sent[1].headers["session_id"] == thread.id)
        #expect(sent[0].body["prompt_cache_key"] as? String == thread.id)
        #expect(sent[1].body["prompt_cache_key"] as? String == thread.id)

        let input1 = try #require(sent[0].body["input"] as? [[String: Any]])
        let input2 = try #require(sent[1].body["input"] as? [[String: Any]])
        // Turn 2's input starts with Turn 1's developer + user items, followed
        // by Turn 1's encrypted reasoning + assistant message, then Turn 2's user item.
        #expect(input1.count == 2)
        #expect(input2.count == 5)
        let prefix1 = try JSONSerialization.data(withJSONObject: input1, options: [.sortedKeys])
        let prefix2 = try JSONSerialization.data(withJSONObject: Array(input2.prefix(2)), options: [.sortedKeys])
        #expect(prefix1 == prefix2)
        #expect(input2[2]["type"] as? String == "reasoning")
        #expect(input2[2]["encrypted_content"] as? String == "enc_blob_1")
        #expect(input2[4]["role"] as? String == "user")
        #expect(input2[4]["content"] as? String == "Turn 2 follow-up")
    }

    @Test("OpenAI OAuth omits prompt_cache_key and sends session_id header; failed turn does not mutate thread")
    func openAIOAuthHeaderAndFailureRollback() async throws {
        let reply1 = SSE.openAI([
            ["type": "response.output_text.delta", "delta": "Answer one."],
            ["type": "response.output_item.done", "item": [
                "type": "message", "id": "msg_1", "role": "assistant", "status": "completed",
                "content": [["type": "output_text", "text": "Answer one."]],
            ]],
            ["type": "response.completed", "response": ["usage": ["input_tokens": 100, "output_tokens": 10]]],
        ])
        let reply2Fail = SSE.openAI([
            ["type": "response.failed", "response": ["error": ["code": "rate_limit_exceeded"]]],
        ])
        let (session, stubID) = StubProvider.session([
            StubProvider.Reply(body: reply1),
            StubProvider.Reply(body: reply2Fail),
        ])
        let model = ProviderModel(id: "gpt-test", displayName: "GPT Test", contextSize: 200_000, supportsEffort: true)
        let thread = AskThread()
        let options = AskGenerationOptions(reasoning: .moderate, thread: thread)

        try await OpenAIWire.run(
            model: model, tokenProvider: { _ in "oauth-tok" }, isOAuth: true, session: session,
            instructions: "Rules", prompt: "Turn 1", tools: [], options: options,
            emit: { _ in },
        )
        thread.keep()
        let kept = try #require(thread.items)

        await #expect(throws: AskFailure.rateLimited) {
            try await OpenAIWire.run(
                model: model, tokenProvider: { _ in "oauth-tok" }, isOAuth: true, session: session,
                instructions: "Rules", prompt: "Turn 2", tools: [], options: options,
                emit: { _ in },
            )
        }
        #expect(thread.items == kept)

        let sent = StubProvider.requests(stubID)
        #expect(sent.count == 2)
        #expect(sent[0].headers["session_id"] == thread.id)
        #expect(sent[0].body["prompt_cache_key"] == nil)
        #expect(sent[0].body["max_output_tokens"] == nil)
    }

    @Test("Anthropic wire sets top-level cache_control and replays thinking blocks with signatures verbatim")
    func anthropicWireReplaysThinkingAndSetsAutomaticCache() async throws {
        let reply1 = SSE.anthropic([
            ["type": "message_start", "message": ["model": "claude-test", "usage": ["input_tokens": 100]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "Step 1."]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig_abc"]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "Answer one."]],
            ["type": "content_block_stop", "index": 1],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 10]],
            ["type": "message_stop"],
        ])
        let reply2 = SSE.anthropicText(["Answer two."])
        let (session, stubID) = StubProvider.session([
            StubProvider.Reply(body: reply1),
            StubProvider.Reply(body: reply2),
        ])
        let model = ProviderModel(id: "claude-test", displayName: "Claude Test", contextSize: 200_000, supportsEffort: true)
        let thread = AskThread()
        let options = AskGenerationOptions(reasoning: .moderate, thread: thread)

        try await AnthropicWire.run(
            model: model, key: "sk-ant-test", session: session,
            instructions: "Rules", prompt: "Turn 1 prompt", tools: [], options: options,
            emit: { _ in },
        )
        thread.keep()

        try await AnthropicWire.run(
            model: model, key: "sk-ant-test", session: session,
            instructions: "Rules", prompt: "Turn 2 follow-up", tools: [], options: options,
            emit: { _ in },
        )
        thread.keep()

        let sent = StubProvider.requests(stubID)
        #expect(sent.count == 2)
        let cc0 = sent[0].body["cache_control"] as? [String: String]
        let cc1 = sent[1].body["cache_control"] as? [String: String]
        #expect(cc0?["type"] == "ephemeral")
        #expect(cc1?["type"] == "ephemeral")

        let messages2 = try #require(sent[1].body["messages"] as? [[String: Any]])
        #expect(messages2.count == 3)
        let assistantBlocks = try #require(messages2[1]["content"] as? [[String: Any]])
        #expect(assistantBlocks.count == 2)
        #expect(assistantBlocks[0]["type"] as? String == "thinking")
        #expect(assistantBlocks[0]["signature"] as? String == "sig_abc")
        #expect(messages2[2]["content"] as? String == "Turn 2 follow-up")
    }

    @Test("Follow-up openers and first-person contractions skip false probes without weakening spoiler checks")
    func followUpOpenersAndContractionsPreserveSpoilerSafety() {
        // Vetted standalone openers and contextual lead-ins with following words pass.
        #expect(QueryTerms.nameCandidates(in: "Switching topics, what did the dog do?", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "Unrelated: Describe the garden.", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "Completely different question: What happened?", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "Earlier, why did the bell ring?", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "Separately, where is the house?", names: []).isEmpty)

        // Mid-sentence "I" contractions (straight and curly) are never names.
        #expect(QueryTerms.nameCandidates(in: "Okay, back to what I've read: what happened?", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "So from what I\u{2019}ve seen and where I\u{2019}m at, why?", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "Back to what I'd noticed before I'll move on.", names: []).isEmpty)

        // Spoiler safety invariants remain strict:
        // 1. Bare single-word contextual lead-ins are still probed as entities.
        #expect(QueryTerms.nameCandidates(in: "Switching?", names: []).contains("switching"))
        #expect(QueryTerms.nameCandidates(in: "Unrelated?", names: []).contains("unrelated"))
        // 2. Unmet names after a lead-in or colon are still probed.
        #expect(QueryTerms.nameCandidates(in: "Unrelated: Voldemort?", names: []).contains("voldemort"))
        #expect(QueryTerms.nameCandidates(in: "Switching topics, who is Cheshire?", names: []).contains("cheshire"))
        // 3. Rejected tempting words and fantasy apostrophe names are still probed.
        #expect(QueryTerms.nameCandidates(in: "Fair enough, what happened?", names: []).contains("fair"))
        #expect(QueryTerms.nameCandidates(in: "Wanna know what happened?", names: []).contains("wanna"))
        #expect(QueryTerms.nameCandidates(in: "Who is I'gen in the story?", names: []).contains("i'gen"))
        // 4. Mid-sentence occurrences of follow-up openers are still probed.
        #expect(QueryTerms.nameCandidates(in: "What is Switching?", names: []).contains("switching"))
        // 5. Answer-side vetting (`AskEngine.unvettedNames`) keeps question-only openers strict
        //    while exempting closed-class temporal/logical sentence openers.
        #expect(AskEngine.unvettedNames(in: "Switching arrived at dawn.").contains("switching"))
        #expect(AskEngine.unvettedNames(in: "Honestly spoke to her.").contains("honestly"))
        #expect(!AskEngine.unvettedNames(in: "Afterward, the boat left.").contains("afterward"))
        #expect(!AskEngine.unvettedNames(in: "Earlier, the bell rang.").contains("earlier"))
        #expect(!AskEngine.unvettedNames(in: "Similarly, the door locked.").contains("similarly"))
        #expect(!AskEngine.unvettedNames(in: "It\u{2019}s quiet in the hall.").contains("it's"))
        #expect(AskEngine.unvettedNames(in: "She met Earlier at the door.").contains("earlier"))
        // Rejected risky words remain vetted at sentence start.
        #expect(AskEngine.unvettedNames(in: "Near solved the case.").contains("near"))
        #expect(AskEngine.unvettedNames(in: "Next saved the day.").contains("next"))
        #expect(AskEngine.unvettedNames(in: "Following left early.").contains("following"))
    }

    @Test("Risk-audit safeguards: glued verbs, unspaced dashes, mid-sentence lead-ins, and hyphen bounds")
    func riskAuditSafeguards() {
        // 1. Glued lowercase verbs inside NLTagger spans are dropped while
        //    mixed-case particles ("al-Gaib", "d'Enghien") stay intact.
        let glued = QueryTerms.nameCandidates(
            in: "Why does Vera find Macarthur on the shore?",
            names: ["Vera find Macarthur"],
        )
        #expect(glued.contains("vera"))
        #expect(glued.contains("macarthur"))
        #expect(!glued.contains("find"))

        let particle = QueryTerms.nameCandidates(
            in: "Who is Lisan al-Gaib and Duc d\u{2019}Enghien?",
            names: ["Lisan al-Gaib", "Duc d\u{2019}Enghien"],
        )
        #expect(particle.contains("lisan"))
        #expect(particle.contains("al'gaib"))
        #expect(particle.contains("duc"))
        #expect(particle.contains("d'enghien"))

        // 2. Mid-sentence proper noun matching a skipped lead-in is never suppressed.
        let midSentence = QueryTerms.nameCandidates(
            in: "Switching topics, what is Switching?",
            names: [],
        )
        #expect(midSentence.contains("switching"))

        // 3. One-word lead-in sentence passes when followed by another sentence,
        //    while bare single-word question stays probed.
        #expect(QueryTerms.nameCandidates(in: "Oops. Before that, what happened?", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "Oops?", names: []).contains("oops"))

        // 4. Unspaced dashes, slashes, commas, and internal colons cannot hide unread names.
        #expect(QueryTerms.nameCandidates(in: "Anyway\u{2014}Cheshire?", names: []).contains("cheshire"))
        #expect(QueryTerms.nameCandidates(in: "I'm\u{2014}Cheshire?", names: []).contains("cheshire"))
        #expect(QueryTerms.nameCandidates(in: "Who\u{2014}Cheshire?", names: []).contains("cheshire"))
        #expect(QueryTerms.nameCandidates(in: "Anyway,Cheshire?", names: []).contains("cheshire"))
        #expect(QueryTerms.nameCandidates(in: "I've,Cheshire?", names: []).contains("cheshire"))
        #expect(QueryTerms.nameCandidates(in: "Who,Cheshire?", names: []).contains("cheshire"))
        #expect(QueryTerms.nameCandidates(in: "Switching topics. Switching?", names: []).contains("switching"))
        #expect(QueryTerms.nameCandidates(in: "friend/Cheshire?", names: []).contains("cheshire"))
        #expect(QueryTerms.nameCandidates(in: "friend\u{2013}Cheshire?", names: []).contains("cheshire"))
        #expect(QueryTerms.nameCandidates(in: "note:Cheshire?", names: []).contains("cheshire"))

        // Answer-side unspaced joiners and punctuation vet the name without resetting opensSentence.
        #expect(AskEngine.unvettedNames(in: "He met his friend\u{2014}Aldric.").contains("aldric"))
        #expect(AskEngine.unvettedNames(in: "The judge/Aldric arrived.").contains("aldric"))
        #expect(AskEngine.unvettedNames(in: "He met a friend\u{2013}Aldric.").contains("aldric"))
        #expect(AskEngine.unvettedNames(in: "There:Aldric dies.").contains("aldric"))
        #expect(AskEngine.unvettedNames(in: "Earlier,Aldric left.").contains("aldric"))

        // HTTP 429 rate-limit messages mentioning tokens must stay `.rateLimited`, not `.tooMuchContext`.
        let tpmError = ProviderHTTP.APIError(
            status: 429,
            body: Data(#"{"error":{"type":"rate_limit_error","message":"Rate limit reached: too many tokens per minute"}}"#.utf8),
        )
        #expect(ProviderHTTP.failure(.openAI, tpmError) == .rateLimited)
        #expect(ProviderHTTP.failure(.anthropic, tpmError) == .rateLimited)

        // 5. Lower-Cap hyphens ("half-Voldemort", "anti-Sauron") are caught on both sides,
        //    while Cap-lower ("El-ahrairah", "Kee-rash") and Cap-Cap ("Jean-Luc") stay intact phrases.
        #expect(QueryTerms.nameCandidates(in: "Is there an anti-Sauron alliance?", names: []).contains("sauron"))
        #expect(QueryTerms.nameCandidates(in: "What is the half-Voldemort plan?", names: []).contains("voldemort"))
        #expect(AskEngine.unvettedNames(in: "He wore a half-Aldric disguise.").contains("aldric"))
        #expect(QueryTerms.nameCandidates(in: "Who is El-ahrairah?", names: []).contains("el'ahrairah"))
        #expect(QueryTerms.nameCandidates(in: "What is Kee-rash?", names: []).contains("kee'rash"))
        #expect(QueryTerms.nameCandidates(in: "Who is Jean-Luc?", names: []).contains("jean'luc"))

        // 6. Proven analytical imperatives pass even if NLTagger glues them onto
        //    the following character name ("Distinguish Ned"); risky openers stay probed.
        #expect(QueryTerms.nameCandidates(in: "Connect the letter to the murder.", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "Distinguish the two accounts.", names: []).isEmpty)
        let distinguishGlued = QueryTerms.nameCandidates(
            in: "Distinguish Ned's and Varys's reactions.",
            names: ["Distinguish Ned"],
        )
        #expect(!distinguishGlued.contains("distinguish"))
        #expect(distinguishGlued.contains("ned"))
        #expect(distinguishGlued.contains("varys"))
        #expect(QueryTerms.nameCandidates(in: "Reconsider what the letter says.", names: []).isEmpty)
        #expect(QueryTerms.nameCandidates(in: "Spoilers are fine: who dies?", names: []).contains("spoilers"))
        #expect(QueryTerms.nameCandidates(in: "Based on that, who dies?", names: []).contains("based"))

        // 7. Narrow topic-jump phrases return false without breaking pronoun chains.
        #expect(!AskFollowUp.isContinuation("Change of subject: how old is Winston?"))
        #expect(!AskFollowUp.isContinuation("New topic: where is the house?"))
        #expect(!AskFollowUp.isContinuation("On another note, what is the ring?"))
        #expect(AskFollowUp.isContinuation("Earlier, why did she run away?"))
        #expect(AskFollowUp.isContinuation("Back to him, what did he say about that?"))

        // 8. Follow-up reminder includes the softened anti-guess rule.
        #expect(AskPromptBuilder.followUpReminder.contains("Treat a request to confirm, deny, rank, or weigh a guess"))
        #expect(AskPromptBuilder.followUpReminder.contains("unless the excerpts already establish it"))
    }

    @Test("Follow-up continuation detection, contextual query, and prior-match pointers work cleanly")
    func followUpContextAndPriorMatchHelpers() {
        #expect(AskFollowUp.isContinuation("What had she been doing that left her sore?"))
        #expect(AskFollowUp.isContinuation("and the stairs?"))
        #expect(!AskFollowUp.isContinuation("Switching topics, what does the hall smell like?"))
        #expect(!AskFollowUp.isContinuation("Unrelated: how old is Winston at the start of the book?"))

        let query = AskFollowUp.contextualQuery(
            question: "What had she been doing that left her sore?",
            after: (
                question: "Why is Ned uneasy about Arya's dancing lessons?",
                answer: "Ned is uneasy because Arya's lessons with Syrio Forel left her bruised.",
            ),
        )
        #expect(query.hasPrefix("What had she been doing that left her sore?"))
        #expect(query.lowercased().contains("arya"))
        #expect(query.lowercased().contains("syrio"))
        #expect(query.count <= QueryTerms.maximumQuestionLength)

        let p1 = Passage(spineIndex: 0, ordinal: 0, start: 0, end: 100, words: 1, text: "First")
        let p2 = Passage(spineIndex: 0, ordinal: 1, start: 100, end: 200, words: 1, text: "Second")
        let p3 = Passage(spineIndex: 1, ordinal: 0, start: 0, end: 100, words: 1, text: "Third")
        let shown: [Int: Passage] = [4: p1, 12: p2]
        let ranked = [
            PassageRanker.Ranked(retrieved: RetrievedPassage(passage: p2, bm25: -2, isTruncated: false), priority: 0),
            PassageRanker.Ranked(retrieved: RetrievedPassage(passage: p3, bm25: -1, isTruncated: false), priority: 1),
            PassageRanker.Ranked(retrieved: RetrievedPassage(passage: p1, bm25: -0.5, isTruncated: false), priority: 2),
        ]
        #expect(AskFollowUp.matchingPriorOrdinals(for: ranked, in: shown, limit: 4) == [4, 12])
        #expect(AskFollowUp.unseen(ranked, excluding: shown).map(\.passage) == [p3])
    }

    // MARK: - Context-full handling (zero silent degradation)

    @Test("follow-up never shrinks excerpts on tooMuchContext and latches the thread full")
    func followUpNeverShrinksExcerptsOnTooMuchContext() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }

        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit down the hole.\nSources: 1"),
                ScriptedAnswerModel.Turn(failure: AskFailure.tooMuchContext),
                .answer("Should never be reached."),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (_, f1) = await AskEngineTests.drain(
            engine.ask(question: "Why did Alice fall down the rabbit hole?", source: source, boundary: boundary),
        )
        #expect(f1 == nil)
        let snapshotAfterTurn1 = try #require(thread.items)
        #expect(engine.canFollowUp)
        #expect(!engine.isConversationFull)

        let (_, f2) = await AskEngineTests.drain(
            engine.followUp(question: "Who swam with Alice in the pool of tears?"),
        )
        #expect(f2 as? AskFailure == .tooMuchContext)
        // Strictly one wire attempt on Turn 2: no silent passage halving retries.
        #expect(await model.received.count == 2)
        #expect(engine.isConversationFull)
        #expect(!engine.canFollowUp)
        #expect(thread.items == snapshotAfterTurn1)

        // Any further follow-up stops immediately before calling the model.
        let (_, f3) = await AskEngineTests.drain(
            engine.followUp(question: "What else happened?"),
        )
        #expect(f3 as? AskFailure == .tooMuchContext)
        #expect(await model.received.count == 2)
    }

    @Test("preflight context check stops a follow-up before calling the model when full excerpts do not fit")
    func preflightContextFullStopsBeforeCallingModel() async throws {
        let filler = String(repeating: "The harbour bells rang softly across the fog-covered stone pier as sailors hauled ropes. ", count: 18)
        let harbourChapter = (1...16).map { "Harbour log entry \($0): the sailors noted the fog and tide. " + filler }
        let recentChapter = ["Mira met the watchmaker on the eastern hill at dawn."]
        let (store, source, boundary, directory) = try AskFixture.syntheticStore(chapters: [harbourChapter, recentChapter])
        defer { AskFixture.remove(directory) }

        // Profile has responseTokens = 8_000, margin = 256, minHeadroom = 2_048.
        // At 189_500 committed tokens, Turn 1 still leaves 2_244 > 2_048 headroom,
        // so proactive latch does NOT fire — but Turn 2's fresh unseen passages
        // (up to 6_500-token topic-jump ceiling) push required > 200_000 and
        // trip preflight with zero wire call.
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Mira met the watchmaker on the eastern hill.\nSources: 1", reportedTokens: 189_500),
                .answer("Should never be called."),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (_, f1) = await AskEngineTests.drain(
            engine.ask(question: "Who did Mira meet on the hill?", source: source, boundary: boundary),
        )
        #expect(f1 == nil)
        #expect(!engine.isConversationFull)
        #expect(engine.canFollowUp)

        let (_, f2) = await AskEngineTests.drain(
            engine.followUp(question: "Unrelated: what did the harbour log entries record about the tide and pier?"),
        )
        #expect(f2 as? AskFailure == .tooMuchContext)
        #expect(await model.received.count == 1)
        #expect(engine.isConversationFull)
        #expect(!engine.canFollowUp)
    }

    @Test("proactive context-full latch triggers right after the last fitting turn")
    func proactiveContextFullLatchesAfterLastFittingTurn() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }

        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        // 190_000 + 8_000 + 256 + 2_048 = 200_304 > 200_000 -> latches full immediately.
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1", reportedTokens: 190_000),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (events, failure) = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(failure == nil)
        let answer = try #require(AskEngineTests.answer(events))
        #expect(!answer.notYetRevealed)
        #expect(engine.isConversationFull)
        #expect(!engine.canFollowUp)
        #expect(thread.committedTokens == 190_000)
    }

    @Test("refused follow-ups near 95% full roll back cleanly without locking the thread")
    func refusalAtNinetyFivePercentDoesNotLockThread() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }

        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterI)
        // 185_000 committed (~92.5% of 200K): leaves room for another full turn.
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1", reportedTokens: 185_000),
                // Refused by model -> must drop proposal and NOT latch full even
                // if this refused turn's reported tokens would have exceeded headroom.
                .answer("The story hasn't revealed that yet.", reportedTokens: 199_000),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (_, f1) = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(f1 == nil)
        let snapshotAfterTurn1 = try #require(thread.items)
        #expect(!engine.isConversationFull)
        #expect(thread.committedTokens == 185_000)

        // 1. Pre-LLM unmet-name quarantine at near-full does NOT lock thread.
        let (events2, f2) = await AskEngineTests.drain(
            engine.followUp(question: "who is the cheshire cat?"),
        )
        #expect(f2 == nil)
        #expect(try #require(AskEngineTests.answer(events2)).notYetRevealed)
        #expect(await model.received.count == 1)
        #expect(!engine.isConversationFull)
        #expect(engine.canFollowUp)
        #expect(thread.committedTokens == 185_000)

        // 2. Model refusal drops proposed history + proposed tokens and stays open.
        let (events3, f3) = await AskEngineTests.drain(
            engine.followUp(question: "Why did she do that?"),
        )
        #expect(f3 == nil)
        #expect(try #require(AskEngineTests.answer(events3)).notYetRevealed)
        #expect(await model.received.count == 2)
        #expect(!engine.isConversationFull)
        #expect(engine.canFollowUp)
        #expect(thread.items == snapshotAfterTurn1)
        #expect(thread.committedTokens == 185_000)
    }

    @Test("Anthropic wire counts cached + uncached + output tokens and maps SSE overflow errors to tooMuchContext")
    func anthropicWireMapsOverflowErrorAndCountsCachedTokens() async throws {
        let reply1 = SSE.anthropic([
            ["type": "message_start", "message": [
                "model": "claude-test",
                "usage": [
                    "input_tokens": 50,
                    "cache_read_input_tokens": 800,
                    "cache_creation_input_tokens": 150,
                ],
            ]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Answer one."]],
            ["type": "content_block_stop", "index": 0],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 40]],
            ["type": "message_stop"],
        ])
        let reply2Overflow = SSE.anthropic([
            ["type": "error", "error": [
                "type": "invalid_request_error",
                "message": "prompt is too long: 205000 tokens > 200000 maximum",
            ]],
        ])
        let (session, _) = StubProvider.session([
            StubProvider.Reply(body: reply1),
            StubProvider.Reply(body: reply2Overflow),
        ])
        let model = ProviderModel(id: "claude-test", displayName: "Claude Test", contextSize: 200_000, supportsEffort: true)
        let thread = AskThread()
        let options = AskGenerationOptions(reasoning: .moderate, thread: thread)

        try await AnthropicWire.run(
            model: model, key: "sk-ant-test", session: session,
            instructions: "Rules", prompt: "Turn 1", tools: [], options: options,
            emit: { _ in },
        )
        thread.keep()
        let kept = try #require(thread.items)
        #expect(thread.committedTokens == 1_040)

        await #expect(throws: AskFailure.tooMuchContext) {
            try await AnthropicWire.run(
                model: model, key: "sk-ant-test", session: session,
                instructions: "Rules", prompt: "Turn 2", tools: [], options: options,
                emit: { _ in },
            )
        }
        #expect(thread.items == kept)
        #expect(thread.committedTokens == 1_040)
    }

    @Test("OpenAI wire tracks committed tokens and maps SSE context-window errors to tooMuchContext")
    func openAIWireMapsStreamContextErrorAndTracksTokens() async throws {
        let reply1 = SSE.openAI([
            ["type": "response.output_text.delta", "delta": "Answer one."],
            ["type": "response.output_item.done", "item": [
                "type": "message", "id": "msg_1", "role": "assistant", "status": "completed",
                "content": [["type": "output_text", "text": "Answer one."]],
            ]],
            ["type": "response.completed", "response": ["usage": ["input_tokens": 1_200, "output_tokens": 80]]],
        ])
        let reply2Overflow = SSE.openAI([
            ["type": "response.failed", "response": ["error": [
                "code": "invalid_request_error",
                "message": "Your input exceeds the context window of this model.",
            ]]],
        ])
        let (session, _) = StubProvider.session([
            StubProvider.Reply(body: reply1),
            StubProvider.Reply(body: reply2Overflow),
        ])
        let model = ProviderModel(id: "gpt-test", displayName: "GPT Test", contextSize: 200_000, supportsEffort: true)
        let thread = AskThread()
        let options = AskGenerationOptions(reasoning: .moderate, thread: thread)

        try await OpenAIWire.run(
            model: model, key: "sk-test", session: session,
            instructions: "Rules", prompt: "Turn 1", tools: [], options: options,
            emit: { _ in },
        )
        thread.keep()
        let kept = try #require(thread.items)
        #expect(thread.committedTokens == 1_280)

        await #expect(throws: AskFailure.tooMuchContext) {
            try await OpenAIWire.run(
                model: model, key: "sk-test", session: session,
                instructions: "Rules", prompt: "Turn 2", tools: [], options: options,
                emit: { _ in },
            )
        }
        #expect(thread.items == kept)
        #expect(thread.committedTokens == 1_280)
    }

    @Test("Deterministic kinship fast-path Turn 1 seeds follow-up state and carries context into Turn 2")
    func kinshipFastPathEnablesFollowUp() async throws {
        let (store, source, boundary, directory) = try AskFixture.syntheticStore(
            chapters: [AskEngineTests.kinshipChapter],
        )
        defer { AskFixture.remove(directory) }
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Dask trained Ryn to trust nobody and then left her alone.\nSources: 1"),
                .answer("She had been raised on the streets of Ardmoor.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (events1, failure1) = await AskEngineTests.drain(engine.ask(
            question: "What is the name of Ryn's brother?", source: source, boundary: boundary,
        ))
        #expect(failure1 == nil)
        let answer1 = try #require(AskEngineTests.answer(events1))
        #expect(answer1.origin == .book)
        #expect(answer1.text == "Ryn's brother is Dask.")
        #expect(await model.received.isEmpty)
        #expect(engine.canFollowUp)
        #expect(thread.hasHistory)

        let (events2, failure2) = await AskEngineTests.drain(
            engine.followUp(question: "What did he teach her?"),
        )
        #expect(failure2 == nil)
        let answer2 = try #require(AskEngineTests.answer(events2))
        #expect(!answer2.notYetRevealed)
        #expect(answer2.origin == .model)
        #expect(answer2.citations == [1])
        #expect(answer2.sources.count == 1)

        let callsAfterTurn2 = await model.received
        #expect(callsAfterTurn2.count == 1)
        #expect(callsAfterTurn2[0].prompt.contains("Earlier in this conversation:"))
        #expect(callsAfterTurn2[0].prompt.contains("Ryn's brother is Dask."))
        #expect(callsAfterTurn2[0].prompt.contains("<doc id='1'"))

        let (events3, failure3) = await AskEngineTests.drain(
            engine.followUp(question: "Where was she raised?"),
        )
        #expect(failure3 == nil)
        let answer3 = try #require(AskEngineTests.answer(events3))
        #expect(!answer3.notYetRevealed)
        let callsAfterTurn3 = await model.received
        #expect(callsAfterTurn3.count == 2)
        // Turn 3 continues from wire history rather than repeating the seeded Turn 1 preamble.
        #expect(!callsAfterTurn3[1].prompt.contains("Earlier in this conversation:"))
    }

    @Test("Single-turn engine without thread stays stateless across repeated ask() calls")
    func singleTurnEngineStaysStatelessAcrossRepeatedAsks() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }

        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed the White Rabbit.\nSources: 1"),
                .answer("The Mouse swam beside her.\nSources: 1"),
            ],
            contextSize: 32_000,
            runsItsOwnToolLoop: false,
        )
        let engine = AskEngine(model: model, store: store, profile: .cloud, thread: nil)

        let (_, f1) = await AskEngineTests.drain(
            engine.ask(question: "Who did Alice follow?", source: source, boundary: boundary),
        )
        #expect(f1 == nil)
        let (_, f2) = await AskEngineTests.drain(
            engine.ask(question: "Who swam with Alice?", source: source, boundary: boundary),
        )
        #expect(f2 == nil)
        let calls = await model.received
        #expect(calls.count == 2)
        // Both independent asks start fresh at excerpt 1.
        #expect(calls[0].prompt.contains("[1] ") || calls[0].prompt.contains("index=\"1\"") || calls[0].prompt.contains("id='1'"))
        #expect(calls[1].prompt.contains("[1] ") || calls[1].prompt.contains("index=\"1\"") || calls[1].prompt.contains("id='1'"))
    }

    @Test("Mid-stream SSE rate-limit errors stay .rateLimited even when message mentions tokens")
    func midStreamRateLimitNeverMapsToTooMuchContext() async throws {
        let openAIRateLimit = SSE.openAI([
            ["type": "response.failed", "response": ["error": [
                "code": "rate_limit_exceeded",
                "message": "Rate limit reached: too many tokens per minute.",
            ]]],
        ])
        let (openAISession, _) = StubProvider.session([StubProvider.Reply(body: openAIRateLimit)])
        let openAIModel = ProviderModel(id: "gpt-test", displayName: "GPT Test", contextSize: 200_000, supportsEffort: true)
        await #expect(throws: AskFailure.rateLimited) {
            try await OpenAIWire.run(
                model: openAIModel, key: "sk-test", session: openAISession,
                instructions: "Rules", prompt: "Turn 1", tools: [],
                options: AskGenerationOptions(reasoning: .moderate, thread: AskThread()),
                emit: { _ in },
            )
        }

        let anthropicRateLimit = SSE.anthropic([
            ["type": "error", "error": [
                "type": "rate_limit_error",
                "message": "Number of input tokens exceed your organization's rate limit.",
            ]],
        ])
        let (anthropicSession, _) = StubProvider.session([StubProvider.Reply(body: anthropicRateLimit)])
        let anthropicModel = ProviderModel(id: "claude-test", displayName: "Claude Test", contextSize: 200_000, supportsEffort: true)
        await #expect(throws: AskFailure.rateLimited) {
            try await AnthropicWire.run(
                model: anthropicModel, key: "sk-ant-test", session: anthropicSession,
                instructions: "Rules", prompt: "Turn 1", tools: [],
                options: AskGenerationOptions(reasoning: .moderate, thread: AskThread()),
                emit: { _ in },
            )
        }
    }

    @Test("Seeded kinship Turn 1 survives a refused Turn 2 and carries context into Turn 3")
    func kinshipFastPathSurvivesRefusedTurn2() async throws {
        let (store, source, boundary, directory) = try AskFixture.syntheticStore(
            chapters: [AskEngineTests.kinshipChapter],
        )
        defer { AskFixture.remove(directory) }
        let model = ScriptedAnswerModel(
            turns: [
                .answer("Dask trained Ryn to trust nobody.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        let thread = AskThread()
        let engine = AskEngine(
            model: model, store: store,
            profile: AskProfile.provider(kind: .openAI, shape: .passages),
            thread: thread,
        )

        let (e1, f1) = await AskEngineTests.drain(engine.ask(
            question: "What is the name of Ryn's brother?", source: source, boundary: boundary,
        ))
        #expect(f1 == nil)
        #expect(AskEngineTests.answer(e1)?.origin == .book)

        // Turn 2 names an unread character and is withheld before reaching the model.
        let (e2, f2) = await AskEngineTests.drain(engine.followUp(question: "Does he ever meet Voldemort?"))
        #expect(f2 == nil)
        #expect(AskEngineTests.answer(e2)?.notYetRevealed == true)
        #expect(await model.received.isEmpty)

        // Turn 3 still carries the seeded Turn 1 Q&A and evidence into the first model call.
        let (e3, f3) = await AskEngineTests.drain(engine.followUp(question: "What did he teach her?"))
        #expect(f3 == nil)
        #expect(AskEngineTests.answer(e3)?.notYetRevealed == false)
        let calls = await model.received
        #expect(calls.count == 1)
        #expect(calls[0].prompt.contains("Earlier in this conversation:"))
        #expect(calls[0].prompt.contains("Ryn's brother is Dask."))
    }
}
