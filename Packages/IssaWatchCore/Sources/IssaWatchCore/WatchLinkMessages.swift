import Foundation
import IssaCore

// Interactive messages and their replies: sent to an app that is running (the
// iPhone's is launched for one from the Watch), answered straight away, and
// never written anywhere by the system.

// MARK: - Watch to iPhone

/// What the Watch asks of the iPhone.
public enum WatchRequest: WatchLinkMessage {
    /// "Sign me in": answered with an `AuthReply`.
    case authRequest
    /// "Carry this book on": answered with a `HandoffReply`.
    case handoffPlay(Handoff)

    public var propertyList: [String: Any] {
        switch self {
        case .authRequest:
            return LinkWriter.payload(type: Name.authRequest).values
        case let .handoffPlay(handoff):
            var writer = LinkWriter.payload(type: Name.handoffPlay)
            handoff.write(to: &writer)
            return writer.values
        }
    }

    public init(propertyList: [String: Any]) throws {
        let fields = try LinkFields(payload: propertyList)
        switch try fields.type() {
        case Name.authRequest: self = .authRequest
        case Name.handoffPlay: self = .handoffPlay(try Handoff(fields))
        case let other: throw WatchLinkError.unknownType(other)
        }
    }

    private enum Name {
        static let authRequest = "auth.request"
        static let handoffPlay = "handoff.play"
    }
}

/// A book handed from the Watch to the iPhone, and the place to carry on from.
public struct Handoff: Equatable, Sendable {
    public var bookID: String
    /// Seconds into the book, on the book's own clock.
    public var bookTime: TimeInterval
    /// The same place as an audio file and an offset into it, where the Watch
    /// has one: what lets the iPhone start on the exact word.
    public var anchor: AudioAnchor?
    /// The timestamp of the position the Watch wrote as it stopped, in
    /// milliseconds since 1970.
    public var timestamp: Double

    public init(bookID: String, bookTime: TimeInterval, anchor: AudioAnchor? = nil, timestamp: Double) {
        self.bookID = bookID
        self.bookTime = bookTime.isFinite ? max(0, bookTime) : 0
        self.anchor = anchor
        self.timestamp = timestamp
    }

    func write(to writer: inout LinkWriter) {
        writer.set(Key.bookID, bookID)
        writer.set(Key.bookTime, bookTime)
        writer.set(Key.timestamp, timestamp)
        if let anchor {
            var inner = LinkWriter()
            inner.set(Key.audioHref, anchor.audioHref)
            inner.set(Key.offset, anchor.offset)
            inner.set(Key.writtenAt, anchor.writtenAt)
            writer.set(Key.anchor, inner.values)
        }
    }

    init(_ fields: LinkFields) throws {
        // An anchor this version cannot read is no anchor: the book's own
        // clock still says where to start.
        let anchor = fields.optionalFields(Key.anchor).flatMap { anchor -> AudioAnchor? in
            guard let href = anchor.optionalString(Key.audioHref),
                  let offset = anchor.optionalDouble(Key.offset),
                  let writtenAt = anchor.optionalDouble(Key.writtenAt)
            else { return nil }
            return AudioAnchor(audioHref: href, offset: offset, writtenAt: writtenAt)
        }
        try self.init(
            bookID: fields.string(Key.bookID), bookTime: fields.double(Key.bookTime),
            anchor: anchor, timestamp: fields.double(Key.timestamp))
    }

    private enum Key {
        static let bookID = "bookID"
        static let bookTime = "bookTime"
        static let anchor = "anchor"
        static let timestamp = "timestamp"
        static let audioHref = "audioHref"
        static let offset = "offset"
        static let writtenAt = "writtenAt"
    }
}

/// The iPhone's answer to `WatchRequest.authRequest`.
///
/// The only payload on the link that holds the sign-in token, and a reply,
/// so the only place it can be put is the reply handler of the message that
/// asked for it.
public enum AuthReply: WatchLinkReply {
    case grant(AuthGrant)
    /// The iPhone is not signed in. It may still know which library it last
    /// used, which saves the Watch asking for an address.
    case notSignedIn(lastServer: String?)

    public var propertyList: [String: Any] {
        switch self {
        case let .grant(grant):
            var writer = LinkWriter.payload(type: Name.grant)
            writer.set(Key.server, grant.server)
            writer.set(Key.token, grant.token)
            writer.set(Key.user, grant.user)
            return writer.values
        case let .notSignedIn(lastServer):
            var writer = LinkWriter.payload(type: Name.notSignedIn)
            writer.set(Key.lastServer, lastServer)
            return writer.values
        }
    }

    public init(propertyList: [String: Any]) throws {
        let fields = try LinkFields(payload: propertyList)
        switch try fields.type() {
        case Name.grant:
            let token = try fields.string(Key.token)
            // A grant of nothing is not a sign-in.
            guard !token.isEmpty else { throw WatchLinkError.malformed(Key.token) }
            self = .grant(AuthGrant(
                server: try fields.string(Key.server), token: token,
                user: fields.optionalString(Key.user)))
        case Name.notSignedIn:
            self = .notSignedIn(lastServer: fields.optionalString(Key.lastServer))
        case let other:
            throw WatchLinkError.unknownType(other)
        }
    }

    private enum Name {
        static let grant = "auth.grant"
        static let notSignedIn = "auth.none"
    }

    private enum Key {
        static let server = "server"
        static let token = "token"
        static let user = "user"
        static let lastServer = "lastServer"
    }
}

/// A sign-in, handed to the Watch: the library, the token, and whose it is.
public struct AuthGrant: Equatable, Sendable {
    public var server: String
    public var token: String
    public var user: String?

    public init(server: String, token: String, user: String? = nil) {
        self.server = server
        self.token = token
        self.user = user
    }

    /// What may be said about this sign-in in an application context:
    /// everything but the token.
    public func status(epoch: Int) -> AuthStatus {
        AuthStatus(epoch: epoch, state: .signedIn, server: server, user: user)
    }
}

// Printed, logged or dumped, a grant never shows its token: a log line is one
// more place a credential can rest, and the one nobody thinks to look.
extension AuthGrant: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "AuthGrant(server: \(server), user: \(user ?? "nil"), token: <redacted>)"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["server": server, "user": user as Any, "token": "<redacted>"])
    }
}

/// The iPhone's answer to `WatchRequest.handoffPlay`.
public enum HandoffReply: String, WatchLinkReply, CaseIterable {
    /// The book is playing on the iPhone.
    case playing
    /// The iPhone has the book open at the place, and is waiting for a press.
    case ready

    public var propertyList: [String: Any] {
        var writer = LinkWriter.payload(type: Self.name)
        writer.set(Self.outcomeKey, rawValue)
        return writer.values
    }

    public init(propertyList: [String: Any]) throws {
        let fields = try LinkFields(payload: propertyList)
        let type = try fields.type()
        guard type == Self.name else { throw WatchLinkError.unknownType(type) }
        guard let reply = Self(rawValue: try fields.string(Self.outcomeKey)) else {
            throw WatchLinkError.malformed(Self.outcomeKey)
        }
        self = reply
    }

    private static let name = "handoff.result"
    private static let outcomeKey = "outcome"
}

// MARK: - iPhone to Watch

/// What the iPhone asks of the Watch.
public enum PhoneRequest: WatchLinkMessage {
    /// "What is on you now?": answered with a `StatusReply`. The Watch's
    /// application context says the same, as of whenever it last ran; this is
    /// for a page that is open and wants it as of now.
    case statusRequest

    public var propertyList: [String: Any] {
        LinkWriter.payload(type: Self.name).values
    }

    public init(propertyList: [String: Any]) throws {
        let type = try LinkFields(payload: propertyList).type()
        guard type == Self.name else { throw WatchLinkError.unknownType(type) }
        self = .statusRequest
    }

    private static let name = "status.request"
}

/// The Watch's answer to `PhoneRequest.statusRequest`.
public struct StatusReply: WatchLinkReply {
    public var status: WatchStatus

    public init(status: WatchStatus) {
        self.status = status
    }

    public var propertyList: [String: Any] {
        var writer = LinkWriter.payload(type: Self.name)
        writer.set(Self.statusKey, status.fields)
        return writer.values
    }

    public init(propertyList: [String: Any]) throws {
        let fields = try LinkFields(payload: propertyList)
        let type = try fields.type()
        guard type == Self.name else { throw WatchLinkError.unknownType(type) }
        status = try WatchStatus(fields.fields(Self.statusKey))
    }

    private static let name = "status"
    private static let statusKey = "status"
}
