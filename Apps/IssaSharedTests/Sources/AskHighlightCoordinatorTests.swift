import Foundation
import IssaAsk
import IssaCore
import Testing

@testable import IssaReader_iOS

@Suite("Ask highlight conversations")
@MainActor
struct AskHighlightCoordinatorTests {
    @Test("highlight stays on Turn 1, moves into earlier history on Turn 2, and restores on cancel")
    func highlightLifecycleAcrossFollowUpAndCancel() async throws {
        let rig = try AskProviderTests.Rig()
        defer { rig.cleanUp() }
        let scripted = ScriptedAnswerModel(
            turns: [
                .answer("The White Rabbit rushed past Alice.\nSources: 1"),
                ScriptedAnswerModel.Turn(partials: ["Thinking…"], holdsAfterPartials: 1),
            ],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        rig.providers[.openAI] = scripted
        rig.register(.openAI)

        let source = try AskCoordinatorTests.source()
        let boundary = AskCoordinatorTests.boundary()
        let highlight = AskHighlight(text: "White Rabbit", spineIndex: boundary.spineIndex, end: boundary.charOffset)

        let first = try #require(rig.coordinator.ask(
            "Who is this?", source: source, boundary: boundary, answerer: .openAI, highlight: highlight,
        ))
        await first.task?.value
        #expect(first.highlight == highlight)
        #expect(first.canFollowUp)

        let second = try #require(rig.coordinator.followUp("Wait, who is Dinah?", bookUUID: source.bookUUID))
        #expect(second.highlight == nil)
        #expect(second.earlier.count == 1)
        #expect(second.earlier[0].highlight == highlight)

        await scripted.waitUntilHolding()
        rig.coordinator.cancel(bookUUID: source.bookUUID)
        await second.task?.value

        let restored = try #require(rig.coordinator.job(for: source.bookUUID))
        #expect(restored.highlight == highlight)
        #expect(restored.earlier.isEmpty)
        #expect(restored.state.isAnswered)
    }
}
