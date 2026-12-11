import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// A server that answers the device grant as a test says it should.
private final class ScriptedGrantServer: DeviceGrantTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [String]
    private var answers: [DevicePollResult]
    private let whenExhausted: DevicePollResult
    private let lifetime: Int
    private let pause: Duration
    private var failsToStart: Bool
    private var started = 0
    private var asked: [String] = []

    /// - Parameters:
    ///   - codes: the user codes handed out, in order; the last is repeated.
    ///   - answers: what each poll is told, in order; then `whenExhausted`.
    ///   - pause: how long the wait between polls really takes.
    init(
        codes: [String] = ["AAAA-BBBB"], answers: [DevicePollResult] = [],
        whenExhausted: DevicePollResult = .error(.authorizationPending), lifetime: Int = 900,
        pause: Duration = .milliseconds(1), failsToStart: Bool = false,
    ) {
        self.codes = codes
        self.answers = answers
        self.whenExhausted = whenExhausted
        self.lifetime = lifetime
        self.pause = pause
        self.failsToStart = failsToStart
    }

    var startCount: Int { lock.withLock { started } }
    /// The device codes polled, in order.
    var polled: [String] { lock.withLock { asked } }

    func start() async throws -> DeviceAuthorization {
        let code: String = try lock.withLock {
            if failsToStart { throw StorytellerError.transport("The server is not answering.") }
            started += 1
            return codes.count > 1 ? codes.removeFirst() : codes[0]
        }
        let json = """
            {"device_code": "device-\(code)", "user_code": "\(code)",
             "verification_uri": "https://library.example.com/device",
             "verification_uri_complete": "https://library.example.com/device?device_code=device-\(code)",
             "expires_in": \(lifetime), "interval": 5}
            """
        return try JSONDecoder().decode(DeviceAuthorization.self, from: Data(json.utf8))
    }

    func poll(deviceCode: String) async -> DevicePollResult {
        lock.withLock {
            asked.append(deviceCode)
            return answers.isEmpty ? whenExhausted : answers.removeFirst()
        }
    }

    /// Not the server's interval, but a real suspension, so a cancellation
    /// can land.
    func wait(seconds _: Double) async {
        try? await Task.sleep(for: pause)
    }
}

@Suite("Signing the Watch in with a code")
@MainActor
struct DeviceCodeModelTests {
    static let server = URL(string: "https://library.example.com")!

    /// Waits for something that happens on another task, without waiting for
    /// ever when it does not.
    static func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 2000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return condition()
    }

    @Test("the code on screen is the server's, with the server's lifetime")
    func showsTheCode() async throws {
        let issued = Date(timeIntervalSince1970: 1_796_500_000)
        let grantServer = ScriptedGrantServer(codes: ["K7FQ-29QX"], lifetime: 600)
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer, now: { issued })
        #expect(model.stage == .starting)
        #expect(model.expiresAt == nil)

        await model.begin()
        guard case let .awaitingApproval(authorization) = model.stage else {
            Issue.record("no code on screen: \(model.stage)")
            return
        }
        #expect(authorization.userCode == "K7FQ-29QX")
        #expect(authorization.verificationURI == "https://library.example.com/device")
        #expect(authorization.expiresIn == 600)
        #expect(model.issuedAt == issued)
        #expect(model.expiresAt == issued.addingTimeInterval(600))
        model.cancel()
    }

    @Test("approval signs in with the token the server hands over")
    func granted() async {
        let grantServer = ScriptedGrantServer(answers: [
            .error(.authorizationPending), .error(.slowDown), .token("code-token"),
        ])
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer)
        await model.begin()
        #expect(await Self.eventually { model.stage == .granted("code-token") })
        #expect(grantServer.startCount == 1)
        #expect(grantServer.polled.count == 3)
    }

    @Test("a code that runs out is replaced by a fresh one, and the asking carries on")
    func renewsOnExpiry() async {
        let grantServer = ScriptedGrantServer(
            codes: ["AAAA-BBBB", "CCCC-DDDD"],
            answers: [.error(.authorizationPending), .error(.expiredToken), .error(.authorizationPending), .token("code-token")])
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer)
        await model.begin()
        #expect(await Self.eventually { model.stage == .granted("code-token") })
        // Two codes, and the token came from asking after the second.
        #expect(grantServer.startCount == 2)
        #expect(grantServer.polled == [
            "device-AAAA-BBBB", "device-AAAA-BBBB", "device-CCCC-DDDD", "device-CCCC-DDDD",
        ])
        #expect(model.renewals == 1)
        #expect(!model.isRenewing)
    }

    @Test("the fresh code is shown while it waits")
    func showsTheFreshCode() async {
        let grantServer = ScriptedGrantServer(
            codes: ["AAAA-BBBB", "CCCC-DDDD"], answers: [.error(.expiredToken)])
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer)
        await model.begin()
        let renewed = await Self.eventually {
            if case let .awaitingApproval(authorization) = model.stage { return authorization.userCode == "CCCC-DDDD" }
            return false
        }
        #expect(renewed)
        model.cancel()
    }

    @Test("after eight fresh codes nobody looked at, the Watch stops asking")
    func stopsRenewing() async {
        let grantServer = ScriptedGrantServer(whenExhausted: .error(.expiredToken))
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer)
        await model.begin()
        #expect(await Self.eventually { model.stage == .failed("The code expired. Try again.") })
        #expect(model.renewals == DeviceCodeModel.maxRenewals)
        // The first code and eight replacements.
        #expect(grantServer.startCount == DeviceCodeModel.maxRenewals + 1)
    }

    @Test("a refusal is said, and not retried")
    func denied() async {
        let grantServer = ScriptedGrantServer(answers: [.error(.accessDenied)])
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer)
        await model.begin()
        #expect(await Self.eventually { model.stage == .failed("Sign-in was denied.") })
        #expect(grantServer.startCount == 1)
    }

    @Test("a server that cannot be asked for a code is a failure with words in it")
    func cannotStart() async {
        let grantServer = ScriptedGrantServer(failsToStart: true)
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer)
        await model.begin()
        guard case let .failed(reason) = model.stage else {
            Issue.record("expected a failure, found \(model.stage)")
            return
        }
        #expect(!reason.isEmpty)
        #expect(grantServer.polled.isEmpty)
    }

    @Test("leaving the screen stops the asking")
    func cancel() async {
        let grantServer = ScriptedGrantServer()
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer)
        await model.begin()
        #expect(await Self.eventually { grantServer.polled.count >= 2 })
        model.cancel()
        // Whatever was in flight lands; nothing after it is sent.
        try? await Task.sleep(for: .milliseconds(50))
        let settled = grantServer.polled.count
        try? await Task.sleep(for: .milliseconds(100))
        #expect(grantServer.polled.count == settled)
        #expect(grantServer.startCount == 1)
    }

    @Test("leaving the screen while a code is being replaced stops the replacing too")
    func cancelDuringRenewal() async {
        // Slow enough that the eight replacements could not all have been
        // made by the time the second is seen.
        let grantServer = ScriptedGrantServer(whenExhausted: .error(.expiredToken), pause: .milliseconds(40))
        let model = DeviceCodeModel(serverURL: Self.server, transport: grantServer)
        await model.begin()
        #expect(await Self.eventually { model.renewals >= 2 })
        model.cancel()
        try? await Task.sleep(for: .milliseconds(100))
        let settled = grantServer.startCount
        try? await Task.sleep(for: .milliseconds(300))
        #expect(grantServer.startCount == settled)
        #expect(grantServer.startCount < DeviceCodeModel.maxRenewals + 1)
        #expect(model.stage != .failed("The code expired. Try again."))
    }
}
