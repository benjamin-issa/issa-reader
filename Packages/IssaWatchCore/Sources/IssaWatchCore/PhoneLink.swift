import Foundation
import IssaCore

// The iPhone's side of the link, as the three things the bridge stands
// between: the link itself (`PhoneLinkTransport`, which in the app is
// WatchConnectivity and in a test is a loopback), the app (`PhoneBridgeHost`),
// and somewhere to keep its state between launches (`PhoneBridgeStorage`).

/// Whether there is an Apple Watch to talk to, as WatchConnectivity says.
public struct WatchPresence: Equatable, Sendable {
    /// False on an iPad, which pairs with no Watch.
    public var isSupported: Bool
    public var isPaired: Bool
    /// Whether Issa Reader is installed on the paired Watch.
    public var isWatchAppInstalled: Bool
    /// Whether the Watch app can be sent a message now: it is running, in
    /// range.
    public var isReachable: Bool

    public init(isSupported: Bool, isPaired: Bool, isWatchAppInstalled: Bool, isReachable: Bool) {
        self.isSupported = isSupported
        self.isPaired = isPaired
        self.isWatchAppInstalled = isWatchAppInstalled
        self.isReachable = isReachable
    }

    public static let none = WatchPresence(
        isSupported: false, isPaired: false, isWatchAppInstalled: false, isReachable: false)

    /// Whether an Apple Watch with Issa Reader on it is found: the rule for
    /// everything the iPhone shows about the Watch. Without one, Settings and
    /// every book's screen look as they always have.
    public var isWatchAppFound: Bool { isSupported && isPaired && isWatchAppInstalled }
}

/// The link, from the iPhone's end.
///
/// What goes out is typed: a context, a transfer, a request. None of the
/// three has anywhere to hold the sign-in token (see `WatchLink`), so a
/// transport has no call through which one could be written to disk. The one
/// payload that carries it is what `PhoneLinkReceiver.received(message:)`
/// returns, which a transport hands to the reply handler of the message that
/// asked and to nothing else.
@MainActor
public protocol PhoneLinkTransport: AnyObject {
    var receiver: (any PhoneLinkReceiver)? { get set }
    var presence: WatchPresence { get }
    /// The Watch's application context as the system last kept it: what the
    /// Watch said while this app was not running to hear it.
    var receivedContext: [String: Any]? { get }

    func activate()
    /// Replaces the iPhone's application context. False when the link would
    /// not take it: not yet open, or no Watch app to take it.
    @discardableResult
    func publish(_ context: PhoneContext) -> Bool
    /// Queues a transfer, delivered whenever the Watch can take it.
    func queue(_ transfer: PhoneTransfer)
    /// Sends a message to a Watch app that is running, and waits for its
    /// reply. Nil when it could not be reached, or did not answer.
    func ask(_ request: PhoneRequest) async -> [String: Any]?
}

/// What a transport tells of: the bridge.
///
/// Payloads arrive as WatchConnectivity carried them, unread. Reading them
/// is the bridge's, so that what it does with one it cannot read is tested.
@MainActor
public protocol PhoneLinkReceiver: AnyObject {
    /// The Watch was paired or unpaired, the app installed or removed, or
    /// the Watch came within reach or left it.
    func watchPresenceChanged()
    func received(context: [String: Any])
    func received(transfer: [String: Any]) async
    /// A message from the Watch, and the reply to hand straight back. Nil
    /// for a message this version cannot read, and for a request for the
    /// sign-in while the app cannot yet say what it is.
    func received(message: [String: Any]) async -> [String: Any]?
}

/// What the bridge needs of the iPhone app.
@MainActor
public protocol PhoneBridgeHost: AnyObject {
    /// The sign-in, once the app knows it, and the token where it is signed
    /// in: read together, so the token is the one for that sign-in. Waits
    /// for a launch still under way, since the Watch's message may be what
    /// launched the app, and gives up as `.unsettled` if it never settles.
    ///
    /// The token is for the reply to the Watch's request and is kept nowhere.
    func settledSignIn() async -> (signIn: PhoneSignIn, token: String?)
    /// What the iPhone knows of a book it is being handed.
    func handoffState(for bookID: String) -> PhoneHandoff.Phone
    /// Remembers the place a hand-off names, before the book is started.
    func keepPlace(anchor: AudioAnchor?, refreshingPosition: Bool, for bookID: String) async
    /// Starts the book for listening, as a car does, with no window needed.
    func startListening(to bookID: String) async
    /// Opens the book's own screen, for when the iPhone is next looked at.
    func showBook(_ bookID: String)
    /// Saves a bookmark made on the Watch. False when there is nowhere to
    /// save it.
    func save(bookmark: Annotation) -> Bool
}

/// Where the bridge keeps its state between launches: a property list, with
/// no credential in it.
@MainActor
public protocol PhoneBridgeStorage: AnyObject {
    func load() -> [String: Any]?
    func save(_ state: [String: Any])
}
