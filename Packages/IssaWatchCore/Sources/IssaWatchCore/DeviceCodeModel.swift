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
    /// The asking for a code in flight, the first or a renewal: a task of
    /// the model's own (`start()`), kept so that leaving the screen can stop
    /// it.
    private var askingTask: Task<Void, Never>?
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

    /// Asks the server for a code, and begins asking whether it was approved,
    /// from a task of the model's own.
    ///
    /// Not from the screen's: a screen covered while the server answers (by
    /// Now Playing, which the app goes to on its own) has its `.task`
    /// cancelled, and the code it asked for came back as a failure, or never
    /// came at all, leaving the screen turning when the wearer came back to
    /// it. Only `cancel()` stops this, as the code screen leaves the stack.
    public func start() {
        askingTask?.cancel()
        askingTask = Task { [weak self] in await self?.begin() }
    }

    /// Asks the server for a code, and begins asking whether it was approved.
    ///
    /// In whatever task calls it, and stopped with it: screens call
    /// `start()`. Internal, for the tests that wait for the answer.
    func begin() async {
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
            // Stopped, not failed: nobody is left to read a failure, and a
            // cancelled request is not news to log.
            guard !Task.isCancelled else { return }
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
            start()
        }
    }

    /// The screen has gone: stop asking, and stop renewing.
    public func cancel() {
        pollTask?.cancel()
        pollTask = nil
        askingTask?.cancel()
        askingTask = nil
    }

    /// Let go of, by a screen SwiftUI has dropped without a word: whatever
    /// it was asking stops with it. Its tasks hold it weakly, so this runs
    /// while a code is still being asked after.
    isolated deinit {
        pollTask?.cancel()
        askingTask?.cancel()
    }
}

/// The code screen's asking, held where the stack of screens is kept.
///
/// A screen hears that it has gone through `onDisappear`, and only while it
/// is on top: a code screen covered by Now Playing and then taken out of the
/// stack with it (a complication's book replacing the whole stack) hears
/// nothing more, and would go on asking after its code for as long as the
/// code lived, for a token nothing on the Watch would receive. The app's
/// model sees every change to the stack, whoever made it and whichever order
/// SwiftUI tells the screen and writes the stack back in, so it stops the
/// asking when the code screen leaves.
@MainActor
public final class DeviceCodeKeeper {
    /// The code screen's model. Weak: the screen owns it, and a model the
    /// screen has let go of stops itself.
    private weak var held: DeviceCodeModel?

    public init() {}

    /// The model the code screen asks with. One held before it is stopped:
    /// there is one code screen, and its newest code is the one shown.
    public func hold(_ code: DeviceCodeModel) {
        if let held, held !== code { held.cancel() }
        held = code
    }

    /// The stack of screens went from `old` to `new`. A code screen that was
    /// in it and is not now stops asking.
    public func stackChanged<Route: Equatable>(from old: [Route], to new: [Route], codeScreen: Route) {
        guard old.contains(codeScreen), !new.contains(codeScreen) else { return }
        held?.cancel()
        held = nil
    }
}
