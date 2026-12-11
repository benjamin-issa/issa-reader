import Foundation
import IssaCore
import IssaWatchCore
import WatchConnectivity

/// WatchConnectivity, as the bridge sees it.
///
/// As little as a `WCSession` delegate can be. What goes out arrives here
/// already typed (`PhoneLinkTransport`), and what comes in is handed to the
/// bridge unread: every decision, and everything a test can reach, is on the
/// other side of the protocol.
///
/// The one thing to notice is where a reply goes. What the bridge answers to
/// a message from the Watch is given to that message's reply handler and to
/// nothing else. The grant of the sign-in is such an answer, and the handler
/// is the only way the system offers that keeps it in memory: an application
/// context and a user-info transfer are both written to disk.
@MainActor
final class WatchSessionTransport: NSObject, PhoneLinkTransport {
    weak var receiver: (any PhoneLinkReceiver)?
    private(set) var presence = WatchPresence.none

    /// Nil on an iPad, which pairs with no Watch.
    private let session: WCSession?
    /// Held here: a session keeps its delegate weakly.
    private var relay: Relay?

    override init() {
        session = WCSession.isSupported() ? WCSession.default : nil
        super.init()
    }

    /// The session, once it can be used. Everything but `activate` is an
    /// error to ask of one that is not activated.
    private var active: WCSession? {
        guard let session, session.activationState == .activated else { return nil }
        return session
    }

    var receivedContext: [String: Any]? {
        guard let context = active?.receivedApplicationContext, !context.isEmpty else { return nil }
        return context
    }

    func activate() {
        guard let session, relay == nil else { return }
        let relay = Relay(owner: self)
        self.relay = relay
        session.delegate = relay
        session.activate()
    }

    @discardableResult
    func publish(_ context: PhoneContext) -> Bool {
        guard let active else { return false }
        do {
            try active.updateApplicationContext(context.propertyList)
            return true
        } catch {
            IssaLog.failure("update the Watch's context", error)
            return false
        }
    }

    func queue(_ transfer: PhoneTransfer) {
        guard let active else {
            IssaLog.warning("command for the Watch dropped: the link is not open")
            return
        }
        active.transferUserInfo(transfer.propertyList)
    }

    func ask(_ request: PhoneRequest) async -> [String: Any]? {
        guard let active, active.isReachable else { return nil }
        let answer: Handed<[String: Any]>? = await withCheckedContinuation { continuation in
            // `@Sendable`, said out loud: the session calls these on a queue
            // of its own, and a closure written here would otherwise be taken
            // for the main actor's and trap when it was called off it.
            active.sendMessage(
                request.propertyList,
                replyHandler: { @Sendable reply in continuation.resume(returning: Handed(reply)) },
                errorHandler: { @Sendable _ in continuation.resume(returning: nil) })
        }
        return answer?.value
    }

    // MARK: - From the session

    /// The session was activated, or the Watch was paired, had the app
    /// installed, or came within reach: any of them may change what the
    /// iPhone shows, and whether there is anybody to tell.
    fileprivate func stateChanged() {
        presence = WatchPresence(
            isSupported: session != nil,
            isPaired: active?.isPaired ?? false,
            isWatchAppInstalled: active?.isWatchAppInstalled ?? false,
            isReachable: active?.isReachable ?? false)
        receiver?.watchPresenceChanged()
    }

    fileprivate func received(context: [String: Any]) {
        receiver?.received(context: context)
    }

    fileprivate func received(transfer: [String: Any]) {
        // The iPhone may have been launched in the background for this, with
        // a few seconds to run: held, until the bookmark is saved or the book
        // left ready.
        let held = BackgroundAssertion()
        held.begin(name: "issa.watch.transfer")
        Task {
            await receiver?.received(transfer: transfer)
            held.end()
        }
    }

    fileprivate func received(message: [String: Any], reply: (([String: Any]) -> Void)?) {
        let held = BackgroundAssertion()
        held.begin(name: "issa.watch.message")
        Task {
            let answer = await receiver?.received(message: message)
            // Straight back to the Watch app that asked, in memory. A message
            // this version cannot read, or a request for a sign-in the app
            // cannot yet tell, is answered with nothing in it, so the Watch
            // hears at once and does not wait out a timeout. It reads that
            // as no answer, never as a sign-out.
            reply?(answer ?? [:])
            held.end()
        }
    }
}

/// A value handed from the session's queue to the main actor.
///
/// What WatchConnectivity delivers is a property list it has finished with,
/// or a reply handler it means to be called from anywhere, and neither is
/// declared `Sendable`. Each is handed over once and never touched again on
/// the side it came from.
private struct Handed<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// The session's delegate: called on a queue of the session's own, it does
/// nothing there but pass each event to the main actor, in the order they
/// came.
private final class Relay: NSObject, WCSessionDelegate {
    private weak var owner: WatchSessionTransport?

    init(owner: WatchSessionTransport) {
        self.owner = owner
    }

    /// `DispatchQueue.main`, not a `Task`: the queue keeps events in order,
    /// and a context is state that an older one must not arrive over.
    private func onMain(_ work: @escaping @MainActor @Sendable (WatchSessionTransport) -> Void) {
        DispatchQueue.main.async { [owner] in
            MainActor.assumeIsolated {
                if let owner { work(owner) }
            }
        }
    }

    func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?,
    ) {
        if let error { IssaLog.failure("open the link to the Watch", error) }
        onMain { $0.stateChanged() }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // The wearer has switched to another Watch. The session is opened
        // again, for that one.
        session.activate()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        onMain { $0.stateChanged() }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        onMain { $0.stateChanged() }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let context = Handed(applicationContext)
        onMain { $0.received(context: context.value) }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let transfer = Handed(userInfo)
        onMain { $0.received(transfer: transfer.value) }
    }

    func session(
        _ session: WCSession, didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void,
    ) {
        let message = Handed(message)
        let reply = Handed(replyHandler)
        onMain { $0.received(message: message.value, reply: reply.value) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let message = Handed(message)
        onMain { $0.received(message: message.value, reply: nil) }
    }
}
