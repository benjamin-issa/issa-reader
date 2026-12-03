import Foundation
import IssaAsk
import IssaCore
import Testing

@testable import IssaReader_iOS

/// Follow-ups on Apple's servers, through the coordinator: the engine is kept
/// for the conversation, each follow-up is restated, and a follow-up the
/// servers cannot take is never answered on the device.
@Suite("Ask follow-ups on Apple's servers")
@MainActor
struct AskCloudFollowUpCoordinatorTests {
    /// The availability a test can change between two questions.
    final class Availability {
        var current: CloudAvailability = .available(
            CloudQuota(isLimitReached: false, isApproachingLimit: false, resetDate: nil),
        )
    }

    @MainActor
    struct Rig {
        let coordinator: AskCoordinator
        let device: ScriptedAnswerModel
        let cloud: ScriptedAnswerModel
        let availability: Availability
        let directory: URL
        let suite: String

        func cleanUp() { AskCoordinatorTests.cleanUp(directory, suite) }
    }

    static func rig(cloud cloudTurns: [ScriptedAnswerModel.Turn]) throws -> Rig {
        let directory = URL.temporaryDirectory.appending(path: "issa-ask-cloud-followup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        let device = ScriptedAnswerModel(turns: [.answer(AskAnswererTests.deviceAnswer)])
        let cloud = ScriptedAnswerModel(turns: cloudTurns, contextSize: 32_768)
        let availability = Availability()
        let coordinator = AskCoordinator(
            store: AskIndexStore(directory: directory),
            model: device,
            cloudModel: cloud,
            cloudAvailability: { availability.current },
            notifier: nil,
            defaults: defaults,
        )
        return Rig(
            coordinator: coordinator, device: device, cloud: cloud, availability: availability,
            directory: directory, suite: suite,
        )
    }

    @Test("Apple's servers take a follow-up, restated with the earlier turn, at the locked boundary")
    func cloudTakesRestatedFollowUps() async throws {
        let rig = try Self.rig(cloud: [
            .answer("On the server: Alice followed a white rabbit.\nSources: 1"),
            .answer("On the server: she fell down the rabbit-hole.\nSources: 1"),
        ])
        defer { rig.cleanUp() }
        let source = try AskCoordinatorTests.source()
        let boundary = AskCoordinatorTests.boundary()
        let first = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: boundary, answerer: .cloud,
        ))
        await first.task?.value
        #expect(first.answeredBy == .cloud)
        #expect(first.engine != nil)
        #expect(first.canFollowUp)

        let second = try #require(rig.coordinator.followUp("What happened next?", bookUUID: source.bookUUID))
        await second.task?.value
        #expect(second.state.isAnswered)
        #expect(second.answeredBy == .cloud)
        #expect(second.boundary == boundary)
        #expect(second.earlier.map(\.question) == ["What did Alice follow?"])
        #expect(second.canFollowUp)

        let calls = await rig.cloud.received
        try #require(calls.count == 2)
        #expect(calls[1].prompt.contains("Question: What did Alice follow?"))
        #expect(calls[1].options.thread == nil)
        #expect(await rig.device.received.isEmpty)
    }

    @Test("a question the device answered because Apple's servers could not offers no follow-up")
    func fallbackOffersNoFollowUp() async throws {
        let rig = try Self.rig(cloud: [ScriptedAnswerModel.Turn(failure: AskFailure.cloudUnreachable)])
        defer { rig.cleanUp() }
        let source = try AskCoordinatorTests.source()
        let job = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .cloud,
        ))
        await job.task?.value
        #expect(job.fellBackToDevice)
        #expect(job.state.isAnswered)
        #expect(job.engine == nil)
        #expect(!job.canFollowUp)
        #expect(rig.coordinator.followUp("Why?", bookUUID: source.bookUUID) == nil)
    }

    @Test("a follow-up Apple's servers are unavailable for says so and is not answered on the device")
    func unreachableFollowUpIsNotAnsweredOnTheDevice() async throws {
        let rig = try Self.rig(cloud: [.answer("On the server: Alice followed a white rabbit.\nSources: 1")])
        defer { rig.cleanUp() }
        let source = try AskCoordinatorTests.source()
        let first = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .cloud,
        ))
        await first.task?.value
        #expect(first.canFollowUp)

        rig.availability.current = .unavailable(reason: "test")
        let second = try #require(rig.coordinator.followUp("Why?", bookUUID: source.bookUUID))
        await second.task?.value
        // Unavailable rather than unreachable: "check your connection" is
        // wrong advice for a system that is not ready.
        guard case .failed(.unavailable) = second.state else {
            Issue.record("expected unavailable, got \(second.state)")
            return
        }
        #expect(second.earlier.count == 1)
        #expect(await rig.device.received.isEmpty)
        #expect(await rig.cloud.received.count == 1)
    }

    @Test("a follow-up that fails on Apple's servers mid-answer is not answered on the device")
    func failingFollowUpIsNotAnsweredOnTheDevice() async throws {
        let rig = try Self.rig(cloud: [
            .answer("On the server: Alice followed a white rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn(failure: AskFailure.declined),
        ])
        defer { rig.cleanUp() }
        let source = try AskCoordinatorTests.source()
        let first = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .cloud,
        ))
        await first.task?.value

        let second = try #require(rig.coordinator.followUp("Why?", bookUUID: source.bookUUID))
        await second.task?.value
        guard case .failed(.declined) = second.state else {
            Issue.record("expected declined, got \(second.state)")
            return
        }
        #expect(!second.fellBackToDevice)
        #expect(await rig.device.received.isEmpty)
    }

    @Test("a follow-up after Apple's allowance is spent says so and is not sent")
    func spentAllowanceStopsAFollowUp() async throws {
        let rig = try Self.rig(cloud: [.answer("On the server: Alice followed a white rabbit.\nSources: 1")])
        defer { rig.cleanUp() }
        let source = try AskCoordinatorTests.source()
        let first = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .cloud,
        ))
        await first.task?.value

        rig.availability.current = .limitReached(resetDate: nil)
        let second = try #require(rig.coordinator.followUp("Why?", bookUUID: source.bookUUID))
        await second.task?.value
        guard case .failed(.cloudLimitReached) = second.state else {
            Issue.record("expected cloudLimitReached, got \(second.state)")
            return
        }
        #expect(await rig.cloud.received.count == 1)
        #expect(await rig.device.received.isEmpty)
    }

    @Test("on-device answers stay single-turn beside Apple's servers")
    func deviceStaysSingleTurn() async throws {
        let rig = try Self.rig(cloud: [.answer("On the server: Alice followed a white rabbit.\nSources: 1")])
        defer { rig.cleanUp() }
        let source = try AskCoordinatorTests.source()
        let job = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: AskCoordinatorTests.boundary(), answerer: .device,
        ))
        await job.task?.value
        #expect(job.state.isAnswered)
        #expect(job.engine == nil)
        #expect(!job.canFollowUp)
    }
}
