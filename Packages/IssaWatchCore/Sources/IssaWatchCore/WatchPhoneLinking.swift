import Foundation
import IssaCore

/// The Watch's side of the link to the iPhone, as the rest of the Watch app
/// sees it.
///
/// WatchConnectivity is behind this, in the app target. What is here is the
/// three things a part of the app may do with the link, in the link's own
/// types, so that the sign-in, the player and the settings can each be
/// handed one without importing the framework, and a UI test can hand them
/// one that goes nowhere.
@MainActor
public protocol WatchPhoneLinking: AnyObject {
    /// Whether an interactive message would reach the iPhone now.
    var isPhoneReachable: Bool { get }

    /// Sends an interactive message and waits for the iPhone's answer, as
    /// the property list it sent.
    ///
    /// - Throws: `WatchLinkFailure` when the iPhone could not be reached or
    ///   did not answer.
    func send(_ request: WatchRequest) async throws -> [String: Any]

    /// Leaves something for the iPhone, to arrive whenever it can.
    func queue(_ transfer: WatchTransfer)

    /// Replaces what the Watch last said about itself.
    func publish(_ context: WatchContext)
}

public extension WatchPhoneLinking {
    /// Sends an interactive message and reads the iPhone's answer as the
    /// reply it should be.
    ///
    /// - Throws: `WatchLinkFailure`, or `WatchLinkError` for an answer that
    ///   is not that reply.
    func send<Reply: WatchLinkReply>(_ request: WatchRequest, expecting _: Reply.Type) async throws -> Reply {
        try Reply(propertyList: try await send(request))
    }
}

/// Why an interactive message got no answer.
public enum WatchLinkFailure: Error, Equatable, Sendable {
    /// This device has no link: a simulator with no paired iPhone.
    case unavailable
    /// The iPhone is out of reach, or locked since it was restarted.
    case notReachable
    /// The iPhone did not answer in time.
    case timedOut
    /// The system refused the message, and said why.
    case failed(String)
}

/// A link that goes nowhere: for a Watch with no session to speak of, and
/// for the screens drawn from a fixture.
@MainActor
public final class UnlinkedPhone: WatchPhoneLinking {
    /// What was last published, for a test that wants to see it.
    public private(set) var published: WatchContext?
    public private(set) var queued: [WatchTransfer] = []

    public init() {}

    public var isPhoneReachable: Bool { false }

    public func send(_: WatchRequest) async throws -> [String: Any] {
        throw WatchLinkFailure.unavailable
    }

    public func queue(_ transfer: WatchTransfer) { queued.append(transfer) }

    public func publish(_ context: WatchContext) { published = context }
}

/// A link that opens the Watch app at a book: the Smart Stack card's, a
/// complication's.
///
/// The app's own scheme, as the iPhone's widgets use it
/// (`CurrentBookSnapshotStore.deepLink`), with one addition the Watch's card
/// makes: `paused=1`, which opens the player at the place without starting
/// it, so that a stray tap never starts sound.
public struct WatchDeepLink: Equatable, Sendable {
    public var bookID: String
    /// False for a link that says to open paused.
    public var autoplay: Bool

    public init(bookID: String, autoplay: Bool) {
        self.bookID = bookID
        self.autoplay = autoplay
    }

    /// Reads `issareader://book/<id>` and `issareader://book/<id>?paused=1`.
    /// Nil for anything else, and for an identifier that is not one.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == "issareader", url.host?.lowercased() == "book" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 1, let id = parts.first, id.isBareUUID else { return nil }
        let paused = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "paused" }?.value
        bookID = id
        autoplay = paused != "1"
    }

    /// The link the Watch's own widgets write.
    public var url: URL? {
        guard var components = CurrentBookSnapshotStore.deepLink(bookID: bookID)
            .flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        else { return nil }
        if !autoplay { components.queryItems = [URLQueryItem(name: "paused", value: "1")] }
        return components.url
    }
}
