import Foundation
import IssaAsk
import IssaCore
import Testing

@testable import IssaReader_iOS

@Suite("Ask follow-up conversations")
@MainActor
struct AskFollowUpCoordinatorTests {
    @Test("provider follow-up reuses locked boundary and accumulates earlier exchanges")
    func followUpReusesBoundaryAndEngine() async throws {
        let rig = try AskProviderTests.Rig()
        defer { rig.cleanUp() }
        // Make the scripted provider look like a provider wire (`runsItsOwnToolLoop == true`).
        let scripted = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed a white rabbit.\nSources: 1"),
                .answer("She fell down the rabbit-hole.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        rig.providers[.openAI] = scripted
        rig.register(.openAI)

        let source = try AskCoordinatorTests.source()
        let lockedBoundary = AskCoordinatorTests.boundary()
        let first = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: lockedBoundary, answerer: .openAI,
        ))
        await first.task?.value
        #expect(first.canFollowUp)
        #expect(first.earlier.isEmpty)

        let second = try #require(rig.coordinator.followUp("What happened next?", bookUUID: source.bookUUID))
        await second.task?.value
        #expect(second.boundary == lockedBoundary)
        #expect(second.earlier.count == 1)
        #expect(second.earlier[0].question == "What did Alice follow?")
        #expect(second.canFollowUp)
        #expect(rig.built.count == 1)
    }

    @Test("cancelling a working follow-up restores the earlier answered exchange")
    func cancellingFollowUpRestoresPriorTurn() async throws {
        let rig = try AskProviderTests.Rig()
        defer { rig.cleanUp() }
        let scripted = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed a white rabbit.\nSources: 1"),
                ScriptedAnswerModel.Turn(partials: ["Partial answer…"], holdsAfterPartials: 1),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        rig.providers[.openAI] = scripted
        rig.register(.openAI)

        let source = try AskCoordinatorTests.source()
        let first = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .openAI,
        ))
        await first.task?.value

        let second = try #require(rig.coordinator.followUp("Why?", bookUUID: source.bookUUID))
        await scripted.waitUntilHolding()
        rig.coordinator.cancel(bookUUID: source.bookUUID)
        await second.task?.value

        let restored = try #require(rig.coordinator.job(for: source.bookUUID))
        #expect(restored.question == "What did Alice follow?")
        #expect(restored.earlier.isEmpty)
        #expect(restored.state.isAnswered)
        #expect(restored.canFollowUp)
    }

    @Test("Apple on-device answers stay single-turn and dismissing clears provider conversations")
    func deviceStaysSingleTurnAndDismissClears() async throws {
        let rig = try AskProviderTests.Rig()
        defer { rig.cleanUp() }
        let scripted = ScriptedAnswerModel(
            turns: [.answer("Alice followed a white rabbit.\nSources: 1")],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        rig.providers[.openAI] = scripted
        rig.register(.openAI)

        let source = try AskCoordinatorTests.source()
        let deviceJob = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .device,
        ))
        await deviceJob.task?.value
        #expect(!deviceJob.canFollowUp)
        #expect(rig.coordinator.followUp("Why?", bookUUID: source.bookUUID) == nil)

        let providerJob = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .openAI,
        ))
        await providerJob.task?.value
        #expect(providerJob.canFollowUp)

        rig.coordinator.sheetDismissed(bookUUID: source.bookUUID)
        #expect(rig.coordinator.job(for: source.bookUUID) == nil)
    }

    @Test("provider conversation allows up to 20 follow-ups and stops cleanly at the limit")
    func followUpAllowsUpToTwentyTurnsAndStopsCleanly() async throws {
        let rig = try AskProviderTests.Rig()
        defer { rig.cleanUp() }
        let scripted = ScriptedAnswerModel(
            turns: [.answer("Alice followed the white rabbit.\nSources: 1")],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        rig.providers[.openAI] = scripted
        rig.register(.openAI)

        let source = try AskCoordinatorTests.source()
        let boundary = AskCoordinatorTests.boundary()
        var current = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: boundary, answerer: .openAI,
        ))
        await current.task?.value
        #expect(current.canFollowUp)

        for step in 1...AskJob.followUpLimit {
            let next = try #require(rig.coordinator.followUp(
                "Follow-up number \(step)?", bookUUID: source.bookUUID,
            ))
            await next.task?.value
            current = next
            if step < AskJob.followUpLimit {
                #expect(current.canFollowUp)
                #expect(!current.reachedFollowUpLimit)
            }
        }

        #expect(AskJob.followUpLimit == 20)
        #expect(current.earlier.count == 20)
        #expect(!current.canFollowUp)
        #expect(current.reachedFollowUpLimit)
        #expect(!current.isConversationFull)
        #expect(rig.coordinator.followUp("Turn 22?", bookUUID: source.bookUUID) == nil)
        #expect(rig.built.count == 1)
    }

    /// `bookCacheKeys` is private; read it the way a debugger would.
    /// `@Observable` renames stored properties with a leading underscore.
    static func cacheKeys(_ coordinator: AskCoordinator) -> [String: String]? {
        for child in Mirror(reflecting: coordinator).children
        where child.label == "bookCacheKeys" || child.label == "_bookCacheKeys" {
            return child.value as? [String: String]
        }
        return nil
    }

    @Test("signing out forgets every book's caching identifier, and the next question gets a new one")
    func signOutForgetsCacheIdentifiers() async throws {
        let rig = try AskProviderTests.Rig()
        defer { rig.cleanUp() }
        rig.register(.openAI)
        let source = try AskCoordinatorTests.source()
        let first = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .openAI,
        ))
        await first.task?.value
        let before = try #require(Self.cacheKeys(rig.coordinator)?[source.bookUUID])

        // What sign-out calls. Kept books included: the policy says the link
        // ends at sign-out.
        rig.coordinator.purgeAll(keeping: [source.bookUUID])
        #expect(Self.cacheKeys(rig.coordinator)?.isEmpty == true)
        // The kept book's open conversation takes no more follow-ups, which
        // would carry the old identifier; its answer stays on screen.
        let kept = try #require(rig.coordinator.job(for: source.bookUUID))
        #expect(kept.state.isAnswered)
        #expect(kept.engine == nil)
        #expect(rig.coordinator.followUp("And then?", bookUUID: source.bookUUID) == nil)

        let again = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .openAI,
        ))
        await again.task?.value
        let after = try #require(Self.cacheKeys(rig.coordinator)?[source.bookUUID])
        #expect(after != before)
    }

    @Test("context-full follow-up preserves earlier turns and allows starting a fresh chat")
    func coordinatorHandlesContextFullAndStartsFreshChat() async throws {
        let rig = try AskProviderTests.Rig()
        defer { rig.cleanUp() }
        let scripted = ScriptedAnswerModel(
            turns: [
                .answer("Alice followed a white rabbit.\nSources: 1"),
                ScriptedAnswerModel.Turn(failure: AskFailure.tooMuchContext),
                .answer("In a fresh chat, she fell down the rabbit-hole.\nSources: 1"),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        rig.providers[.openAI] = scripted
        rig.register(.openAI)

        let source = try AskCoordinatorTests.source()
        let boundary = AskCoordinatorTests.boundary()
        let first = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: boundary, answerer: .openAI,
        ))
        await first.task?.value

        let full = try #require(rig.coordinator.followUp("What happened next?", bookUUID: source.bookUUID))
        await full.task?.value
        #expect(full.isConversationFull)
        #expect(!full.canFollowUp)
        #expect(full.earlier.count == 1)
        #expect(full.earlier[0].question == "What did Alice follow?")
        #expect(full.question == "What happened next?")
        #expect(rig.coordinator.followUp("Still trying?", bookUUID: source.bookUUID) == nil)

        // Tapping "Ask in a new chat" starts a clean conversation with the same question.
        let fresh = try #require(rig.coordinator.ask(
            full.question, source: source, boundary: boundary, answerer: full.answerer,
        ))
        await fresh.task?.value
        #expect(fresh.earlier.isEmpty)
        #expect(fresh.state.isAnswered)
        #expect(!fresh.isConversationFull)
        #expect(fresh.canFollowUp)
        #expect(fresh.engine !== full.engine)
    }
}
