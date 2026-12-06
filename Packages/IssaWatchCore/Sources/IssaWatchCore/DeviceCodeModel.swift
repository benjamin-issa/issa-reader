import Foundation
import IssaCore
import Observation

/// Signing the Watch in with a code, for a Watch that has no iPhone to follow.
///
/// The same device grant the Apple TV signs in with, and the same rules for a
/// code that lapses as the iPhone's `DeviceSignInModel`: the code is replaced
/// where it stands and the asking carries on, so the wearer sees a number
/// change and not a failure. That type cannot be compiled into the Watch, as
/// it reaches for the iPhone's app model to word an error, so the rules are
/// written again here, where they can be tested without a screen.
@Observable
@MainActor
public final class DeviceCodeModel {
    public enum Stage: Equatable, Sendable {
        case starting
        case awaitingApproval(DeviceAuthorization)
        case granted(String)
        case failed(String)
    }

    public private(set) var stage: Stage = .starting
    /// When the code on screen was issued.
    public private(set) var issuedAt: Date?
    /// True while a lapsed code is being replaced.
    public private(set) var isRenewing = false

    /// The server the grant is asked of.
    public let serverURL: URL
    private let transport: any DeviceGrantTransport
    private let now: @Sendable () -> Date
    private var pollTask: Task<Void, Never>?
    /// The renewal in flight, kept so that leaving the screen can stop it.
    private var renewalTask: Task<Void, Never>?
    /// How many codes have replaced a lapsed one. Internal, for the tests.
    private(set) var renewals = 0

    /// A code lives fifteen minutes on a default server, so this is about two
    /// hours of a sign-in screen nobody is looking at. Past that, the server
    /// is left alone.
    public static let maxRenewals = 8

    /// - Parameters:
    ///   - transport: how the server is asked. The real one unless a test
    ///     wants a server that answers as it says.
    ///   - now: the clock `issuedAt` is read from.
    public init(
        serverURL: URL, transport: (any DeviceGrantTransport)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
    ) {
        self.serverURL = serverURL
        self.transport = transport ?? HTTPDeviceGrantTransport(baseURL: serverURL)
        self.now = now
    }

    /// The moment the code on screen stops being accepted.
    public var expiresAt: Date? {
        guard case let .awaitingApproval(authorization) = stage, let issuedAt else { return nil }
        return issuedAt.addingTimeInterval(TimeInterval(authorization.expiresIn))
    }

    /// Asks the server for a code, and begins asking whether it was approved.
    public func begin() async {
        // A fresh code replaces any asking still in flight: two loops asking
        // after two codes is one too many.
        pollTask?.cancel()
        pollTask = nil

        let flow = DeviceGrantFlow(transport: transport)
        do {
            let authorization = try await flow.begin()
            // The screen went while the server was answering. Without this
            // the code would be shown to nobody and asked after for as long
            // as it lived.
            guard !Task.isCancelled else { return }
            stage = .awaitingApproval(authorization)
            issuedAt = now()
            isRenewing = false
            pollTask = Task { [weak self] in
                let outcome = await flow.awaitApproval(for: authorization)
                self?.finish(outcome)
            }
        } catch {
            IssaLog.failure("watch code sign-in", error, ["server": serverURL.absoluteString])
            isRenewing = false
            stage = .failed(AppFacingError.text(for: error))
        }
    }

    /// What the asking's answer means for the screen.
    private func finish(_ outcome: DeviceGrantOutcome) {
        switch outcome {
        case let .granted(token): stage = .granted(token)
        case .denied: stage = .failed("Sign-in was denied.")
        case .cancelled: break
        case let .failed(reason): stage = .failed(reason)
        case .expired:
            guard renewals < Self.maxRenewals else {
                stage = .failed("The code expired. Try again.")
                return
            }
            renewals += 1
            isRenewing = true
            // Let go of before renewing, and renewed from a task of its own.
            // This runs inside `pollTask`, which `begin()` opens by
            // cancelling: renewed from here, every renewal cancelled itself
            // and failed at once, which is what the iPhone's model did until
            // it was caught.
            pollTask = nil
            renewalTask?.cancel()
            renewalTask = Task { [weak self] in await self?.begin() }
        }
    }

    /// The screen has gone: stop asking, and stop renewing.
    public func cancel() {
        pollTask?.cancel()
        pollTask = nil
        renewalTask?.cancel()
        renewalTask = nil
    }
}
