import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// The link with nothing in between: what the iPhone sends is kept as it
/// would arrive, and a test plays the Watch.
///
/// Everything crosses as WatchConnectivity would carry it (`crossed`), so a
/// payload that is not a property list fails here as it would there.
@MainActor
final class LoopbackTransport: PhoneLinkTransport {
    weak var receiver: (any PhoneLinkReceiver)?
    var presence = WatchPresence(isSupported: true, isPaired: true, isWatchAppInstalled: true, isReachable: true)
    var receivedContext: [String: Any]?
    private(set) var isActivated = false

    /// Every application context the iPhone published, oldest first.
    private(set) var contexts: [[String: Any]] = []
    /// Every transfer it queued.
    private(set) var transfers: [[String: Any]] = []
    /// Every message it sent.
    private(set) var requests: [[String: Any]] = []
    /// What the Watch answers when asked what is on it. Nil: no answer.
    var statusAnswer: WatchStatus?
    /// A link that will not take a context: not yet open.
    var refusesContexts = false

    func activate() { isActivated = true }

    @discardableResult
    func publish(_ context: PhoneContext) -> Bool {
        guard !refusesContexts, let arrived = try? crossed(context.propertyList) else { return false }
        contexts.append(arrived)
        return true
    }

    func queue(_ transfer: PhoneTransfer) {
        if let arrived = try? crossed(transfer.propertyList) { transfers.append(arrived) }
    }

    func ask(_ request: PhoneRequest) async -> [String: Any]? {
        if let arrived = try? crossed(request.propertyList) { requests.append(arrived) }
        guard let statusAnswer else { return nil }
        return try? crossed(StatusReply(status: statusAnswer).propertyList)
    }

    // MARK: - The Watch's side

    /// The last context the iPhone published, read as the Watch reads it.
    var lastContext: PhoneContext? {
        contexts.last.flatMap { try? PhoneContext(propertyList: $0) }
    }

    var commands: [PhoneTransfer] {
        transfers.compactMap { try? PhoneTransfer(propertyList: $0) }
    }

    func watchSends(_ context: WatchContext) throws {
        receiver?.received(context: try crossed(context.propertyList))
    }

    func watchSends(_ transfer: WatchTransfer) async throws {
        await receiver?.received(transfer: try crossed(transfer.propertyList))
    }

    func watchAsks(_ request: WatchRequest) async throws -> [String: Any]? {
        guard let reply = await receiver?.received(message: try crossed(request.propertyList)) else { return nil }
        return try crossed(reply)
    }

    /// The Watch was paired, or its app installed, or it came within reach.
    func watchBecomes(_ presence: WatchPresence) {
        self.presence = presence
        receiver?.watchPresenceChanged()
    }
}

/// The iPhone app, as far as the bridge knows it.
@MainActor
final class StubHost: PhoneBridgeHost {
    var signIn = PhoneSignIn.unsettled
    var token: String?
    /// The library: each book's position timestamp, where it has one.
    var library: [String: Double?] = [:]
    /// The book playing now.
    var playing: String?
    /// Whether starting a book produces sound, as it may not for an app
    /// launched in the background.
    var startsSound = true
    var savesBookmarks = true

    private(set) var keptPlaces: [(anchor: AudioAnchor?, refreshing: Bool, bookID: String)] = []
    private(set) var started: [String] = []
    private(set) var shown: [String] = []
    private(set) var saved: [Annotation] = []
    private(set) var signInQuestions = 0

    func settledSignIn() async -> (signIn: PhoneSignIn, token: String?) {
        signInQuestions += 1
        // A real host suspends here, waiting for the launch.
        await Task.yield()
        return (signIn, signIn.state == .signedIn ? token : nil)
    }

    func handoffState(for bookID: String) -> PhoneHandoff.Phone {
        PhoneHandoff.Phone(
            isSignedIn: signIn.state == .signedIn, hasBook: library[bookID] != nil,
            positionTimestamp: library[bookID] ?? nil, playingBookID: playing)
    }

    func keepPlace(anchor: AudioAnchor?, refreshingPosition: Bool, for bookID: String) async {
        keptPlaces.append((anchor, refreshingPosition, bookID))
    }

    func startListening(to bookID: String) async {
        started.append(bookID)
        if startsSound { playing = bookID }
    }

    func showBook(_ bookID: String) { shown.append(bookID) }

    func save(bookmark: Annotation) -> Bool {
        guard savesBookmarks else { return false }
        saved.append(bookmark)
        return true
    }
}

/// The app's preferences, in memory.
@MainActor
final class MemoryStorage: PhoneBridgeStorage {
    private(set) var kept: [String: Any]?
    private(set) var saves = 0
    /// Preferences before the iPhone's first unlock after a restart: there,
    /// and read as nothing.
    var isUnreadable = false

    func load() -> [String: Any]? { isUnreadable ? nil : kept }

    func save(_ state: [String: Any]) {
        // As a preferences file would hold it.
        kept = try? crossed(state)
        saves += 1
    }
}

/// A bridge on a loopback, with the pieces a test reaches for.
@MainActor
struct BridgeRig {
    let transport = LoopbackTransport()
    let host = StubHost()
    let storage = MemoryStorage()
    let clock = TestClock()
    let bridge: PhoneBridge

    init(start: Bool = true) {
        bridge = PhoneBridge(transport: transport, storage: storage, now: clock.read)
        bridge.host = host
        if start { bridge.start() }
    }

    /// The epoch of the first sign-in the rig reports: the clock's time, in
    /// seconds since the reference date.
    var firstEpoch: Int { Int(clock.now.timeIntervalSinceReferenceDate) }

    /// A second launch of the app: a new bridge over the same link and the
    /// same preferences.
    func relaunched(protectedDataAvailable: Bool = true) -> PhoneBridge {
        let next = PhoneBridge(transport: transport, storage: storage, now: clock.read)
        next.host = host
        next.start(protectedDataAvailable: protectedDataAvailable)
        return next
    }

    /// Signs the iPhone in, as the app would report it.
    func signIn(
        server: String = LinkSamples.server, accountID: String? = "account-1", user: String? = LinkSamples.user,
        token: String = LinkSamples.token,
    ) {
        host.signIn = .signedIn(server: server, accountID: accountID, user: user)
        host.token = token
        bridge.signInChanged(host.signIn)
    }

    func signOut() {
        host.signIn = .signedOut(lastServer: host.signIn.server)
        host.token = nil
        bridge.signInChanged(host.signIn)
    }
}

/// A clock a test moves by hand.
@MainActor
final class TestClock {
    var now = Date(timeIntervalSince1970: 1_796_500_000)

    var read: @MainActor () -> Date { { [self] in now } }

    func advance(_ seconds: TimeInterval) { now.addTimeInterval(seconds) }
}
