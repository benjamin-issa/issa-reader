import Foundation
import IssaCore
import IssaWatchCore
import WatchConnectivity

/// The Watch's end of the link to the iPhone: the one place in the Watch app
/// that touches WatchConnectivity.
///
/// Everything it carries is one of `IssaWatchCore`'s payloads, read and
/// written by that module's codec, so nothing here knows a key. What arrives
/// is decoded on the queue it arrives on, where a property list is still a
/// property list, and handed to the main actor as a value; a payload this
/// version cannot read is logged and dropped there, and never reaches the
/// app.
///
/// The token crosses only in `send`: an interactive message's reply, in
/// memory, to an app that is running. Nothing this type publishes or queues
/// has anywhere to hold one.
@MainActor
final class WatchPhoneLink: NSObject, WatchPhoneLinking {
    /// The iPhone said where it stands: its sign-in, its copy of the
    /// settings, the books it wants on the Watch.
    var onPhoneContext: ((PhoneContext) -> Void)?
    /// The iPhone left something to do.
    var onCommand: ((PhoneTransfer) -> Void)?
    /// What to answer the iPhone's "what is on you now?" with.
    var status: (() -> WatchStatus)?
    /// The iPhone came within reach.
    var onReachable: (() -> Void)?

    /// The context to send once the session is up, when one was published
    /// before it was.
    private var pendingContext: WatchContext?
    /// The session's answer to being brought up.
    private var activation = WatchLinkActivation.pending
    private var isActivated: Bool { activation == .activated }

    // How long an interactive message may go unanswered is the message's
    // own (`WatchLinkWait`): the iPhone's app is launched for it if it is
    // not running, and what it must do before it can answer differs. Past
    // that the Watch stops waiting and says the iPhone could not be reached.
    /// How long to wait for the session to come up and find the iPhone
    /// before saying it cannot be reached. The first question is asked the
    /// moment the app starts, which is before either has happened.
    private static let reachTimeout: Duration = .seconds(6)

    /// Returns once the session is up and has handed over everything the
    /// iPhone sent while the app was not running; once it has come up in
    /// any other state, or not within `WatchLinkWait.delivery`
    /// (`WatchLinkWait.awaitsDelivery`); or once the task waiting is
    /// cancelled, which is how the system says its time is up.
    ///
    /// For a wake for the link (`.backgroundTask(.watchConnectivity)`): the
    /// system takes its return to mean the app is done, and returning with
    /// something still to come would leave a book added on the iPhone
    /// unbegun until the app is next opened.
    func waitUntilDelivered() async {
        guard WCSession.isSupported() else { return }
        let began = Date()
        while !Task.isCancelled, WatchLinkWait.awaitsDelivery(
            activation, hasContentPending: WCSession.default.hasContentPending,
            waited: Date().timeIntervalSince(began))
        {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Each delivery reaches the app through a hop to the main actor,
        // which may not have run by the moment nothing is pending.
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// Brings the session up. What the iPhone last said is read as soon as
    /// it is.
    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    var isPhoneReachable: Bool {
        WCSession.isSupported() && isActivated && WCSession.default.isReachable
    }

    func send(_ request: WatchRequest) async throws -> [String: Any] {
        guard WCSession.isSupported() else { throw WatchLinkFailure.unavailable }
        let session = WCSession.default
        guard await isReachable(within: Self.reachTimeout) else {
            throw isActivated ? WatchLinkFailure.notReachable : WatchLinkFailure.unavailable
        }

        let message = request.propertyList
        let answer = Answer()
        // The reply and the error arrive on WatchConnectivity's own queue,
        // and whichever comes first is the answer; the timeout is a third
        // voice, for an iPhone that takes the message and says nothing.
        let wait = WatchLinkWait.reply(to: request)
        let timeout = Task {
            try? await Task.sleep(for: .seconds(wait))
            answer.settle(.failure(WatchLinkFailure.timedOut))
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            answer.wait(continuation)
            Self.transmit(message, over: session, answer: answer)
        }.value
    }

    /// Hands the message to WatchConnectivity.
    ///
    /// Not isolated, on purpose. The two handlers are called on the
    /// framework's own queue, and a closure written inside a main-actor
    /// method is taken to be the main actor's: called anywhere else, it
    /// stops the app. Written here, they belong to no actor.
    private nonisolated static func transmit(_ message: [String: Any], over session: WCSession, answer: Answer) {
        session.sendMessage(
            message,
            replyHandler: { reply in answer.settle(.success(Carried(reply))) },
            errorHandler: { error in
                answer.settle(.failure(WatchLinkFailure.failed(error.localizedDescription)))
            })
    }

    /// Waits, briefly, for the session to be up and the iPhone in reach.
    private func isReachable(within timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !isPhoneReachable, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return isPhoneReachable
    }

    func queue(_ transfer: WatchTransfer) {
        guard WCSession.isSupported(), isActivated else { return }
        WCSession.default.transferUserInfo(transfer.propertyList)
    }

    func publish(_ context: WatchContext) {
        guard WCSession.isSupported() else { return }
        guard isActivated else {
            pendingContext = context
            return
        }
        do {
            try WCSession.default.updateApplicationContext(context.propertyList)
        } catch {
            IssaLog.failure("watch context", error)
        }
    }

    private func activated() {
        activation = .activated
        if let pendingContext {
            self.pendingContext = nil
            publish(pendingContext)
        }
    }
}

extension WatchPhoneLink: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?,
    ) {
        if let error { IssaLog.failure("watch link activation", error) }
        guard activationState == .activated else {
            // Nothing will be handed over: a wake waiting for it stops.
            Task { @MainActor in self.activation = .notActivated }
            return
        }
        // What the iPhone said while this app was not running is waiting
        // here, and is the first thing the app needs to hear.
        let waiting = Self.phoneContext(session.receivedApplicationContext)
        Task { @MainActor in
            self.activated()
            if let waiting { self.onPhoneContext?(waiting) }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in self.onReachable?() }
    }

    nonisolated func session(_: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let context = Self.phoneContext(applicationContext) else { return }
        Task { @MainActor in self.onPhoneContext?(context) }
    }

    nonisolated func session(_: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let command: PhoneTransfer
        do {
            command = try PhoneTransfer(propertyList: userInfo)
        } catch {
            // A command from a later version, or not a command: nothing is
            // done where the Watch does not know what was asked.
            IssaLog.warning("watch link: transfer not understood", ["error": String(describing: error)])
            return
        }
        Task { @MainActor in self.onCommand?(command) }
    }

    nonisolated func session(
        _: WCSession, didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void,
    ) {
        guard (try? PhoneRequest(propertyList: message)) == .statusRequest else {
            // Answered with nothing rather than left to time out.
            replyHandler([:])
            return
        }
        let reply = Carried(replyHandler)
        Task { @MainActor in
            let status = self.status?() ?? WatchStatus(signedIn: false)
            reply.value(StatusReply(status: status).propertyList)
        }
    }

    /// The iPhone's context, read; nil for none, and for one this version
    /// cannot read.
    private nonisolated static func phoneContext(_ propertyList: [String: Any]) -> PhoneContext? {
        guard !propertyList.isEmpty else { return nil }
        do {
            return try PhoneContext(propertyList: propertyList)
        } catch {
            IssaLog.warning("watch link: context not understood", ["error": String(describing: error)])
            return nil
        }
    }
}

/// Something WatchConnectivity handed over on its own queue, carried to
/// where it is used.
///
/// A property list and a reply handler are neither of them `Sendable`, and
/// both are used exactly once, by one reader, after the queue that produced
/// them has let go: which is what makes carrying them sound.
private struct Carried<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// The one answer to an interactive message: the first of the reply, the
/// error and the timeout, and no other.
private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Carried<[String: Any]>, any Error>?
    private var early: Result<Carried<[String: Any]>, any Error>?
    private var settled = false

    func wait(_ continuation: CheckedContinuation<Carried<[String: Any]>, any Error>) {
        let early: Result<Carried<[String: Any]>, any Error>? = lock.withLock {
            if let early = self.early { return early }
            self.continuation = continuation
            return nil
        }
        if let early { continuation.resume(with: early) }
    }

    func settle(_ result: Result<Carried<[String: Any]>, any Error>) {
        let waiting: CheckedContinuation<Carried<[String: Any]>, any Error>? = lock.withLock {
            guard !settled else { return nil }
            settled = true
            guard let continuation else {
                early = result
                return nil
            }
            self.continuation = nil
            return continuation
        }
        waiting?.resume(with: result)
    }
}
