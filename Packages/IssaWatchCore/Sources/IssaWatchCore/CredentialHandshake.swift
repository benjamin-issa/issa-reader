import Foundation
import IssaCore

/// Whose library the Watch is signed in to, and how it came to be.
public struct WatchAccount: Equatable, Sendable, Codable {
    /// Where the Watch's token came from.
    public enum Origin: String, Sendable, Codable {
        /// The iPhone's own token, handed over in the reply to the Watch's
        /// request. One credential on two devices: the Watch may forget it,
        /// and must never tell the server to revoke it, because that signs
        /// the iPhone out as well.
        case phone
        /// A token the Watch was granted by a code. The Watch's own, which it
        /// revokes when it signs out.
        case code
    }

    /// The library's address: the account the token is filed under in the
    /// Watch's keychain.
    public var server: String
    /// The account's name, where anything has said it.
    public var user: String?
    public var origin: Origin
    /// The iPhone's sign-in epoch the token was handed over in. Nil for a
    /// token from a code, and for one handed over before the iPhone had said
    /// which epoch it was in.
    public var epoch: Int?

    public init(server: String, user: String? = nil, origin: Origin, epoch: Int? = nil) {
        self.server = server
        self.user = user
        self.origin = origin
        self.epoch = epoch
    }

    /// A library's address in the one form the Watch files things under.
    ///
    /// On the Watch the address is a key three times over: the account the
    /// token is under in the keychain, the name of its copy of the
    /// catalogue, and what one sign-in is told from another by. A key has to
    /// be the same string every time, and nothing promises that of what
    /// arrives. The iPhone sends its session's address as a URL prints it,
    /// the same for as long as that session lasts; signed out and in again
    /// with the address typed another way, a capital in the host or a slash
    /// on the end, it is the same library under another string. And
    /// `Session` files a token under the address as a URL prints it, which
    /// is not always the string the URL was made from.
    ///
    /// So every address that names an account is put into this form as it
    /// arrives: the scheme and host in lower case, the scheme's own port
    /// left out, no slash on the end, and nothing but what
    /// `ServerAddress.normalize` keeps. Read back as a URL and printed, it
    /// is the same string, so the Watch and `Session` file under one name.
    ///
    /// An address that is not one comes back as it was, trimmed: the
    /// sign-in then fails as it would have, on an address nothing answers.
    public static func canonicalServer(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // An address with no scheme is not an account's: `normalize` would
        // guess one, and a guess is not a key.
        guard trimmed.contains("://"), let url = ServerAddress.normalize(trimmed),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return trimmed }
        let scheme = parts.scheme?.lowercased()
        parts.scheme = scheme
        parts.encodedHost = parts.encodedHost?.lowercased()
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        return parts.url?.absoluteString ?? url.absoluteString
    }

    /// Whether `new` is the HTTPS address of the library `old` named over
    /// plain HTTP: the same host and path. Where a server sends its `http`
    /// address on to `https`, the iPhone moves to the second, and its next
    /// grant names that one (`AppModel.connect`). It is the same library.
    static func isMovedToHTTPS(from old: String, to new: String) -> Bool {
        guard let old = URLComponents(string: canonicalServer(old)), old.scheme == "http",
              let new = URLComponents(string: canonicalServer(new)), new.scheme == "https"
        else { return false }
        return old.encodedHost != nil && old.encodedHost == new.encodedHost && old.path == new.path
    }
}

/// The Watch's sign-in, as a machine with no side effects of its own.
///
/// The Watch opens signed in when the iPhone is. It never asks for a password:
/// it asks the iPhone (`WatchRequest.authRequest`), and the iPhone answers
/// with its own token or with the news that it has none. Everything the Watch
/// then does follows from five things that can happen: the iPhone says where
/// its sign-in stands (its application context), the iPhone answers the
/// request, the iPhone cannot be reached, the server refuses the token, and
/// the wearer signs out or in on the Watch itself.
///
/// Each of those is an `Event`. `handle(_:)` moves the machine and returns
/// what must now be done (`Effect`), and the app does it: sends the request,
/// puts a token in the keychain, takes one out. Nothing here touches a
/// keychain, a network or a clock, which is what lets every ending be tested.
///
/// The one rule that must never break is in the effects themselves: a token
/// that came from the iPhone is only ever forgotten (`.forget`). There is no
/// path from a `.phone` account to `.revoke`.
public struct CredentialHandshake: Equatable, Sendable {
    /// Where the sign-in stands, as the first screen shows it.
    public enum Phase: Equatable, Sendable {
        /// Asked the iPhone, and waiting to hear.
        case asking
        case signedIn(WatchAccount)
        /// "Sign in on iPhone": the Watch has no token, and the iPhone had
        /// none to give or could not be reached.
        case signInOnPhone
        /// "Library session ended": the server stopped accepting the token,
        /// and asking the iPhone again did not produce one that works.
        case sessionEnded
        /// "Signed out": the iPhone signed out, or the wearer signed this
        /// Watch out.
        case signedOut
    }

    public enum Event: Equatable, Sendable {
        /// The app has started. The stored account and whether to wait for a
        /// tap were given to `init`.
        case launched
        /// The iPhone's application context arrived, or was found waiting.
        case phoneSaid(AuthStatus)
        /// The iPhone answered `auth.request`.
        case phoneAnswered(AuthReply)
        /// `auth.request` could not be delivered, or was not answered.
        case phoneUnreachable
        /// The server answered a request made with the token: who it is.
        case serverAcceptedToken(user: String?)
        /// The server refused the token (a 401).
        case serverRefusedToken
        /// "Sign out of this Watch".
        case signOutHere
        /// The iPhone's "Sign out of Watch" (`PhoneTransfer.signOut`).
        case phoneAskedToSignOut
        /// "Try again", or "Sign in again".
        case tryAgain
        /// The code screen was approved.
        case codeGranted(server: String, token: String)
        /// The library's plain-HTTP address was asked, and led to this HTTPS
        /// one.
        case serverMoved(to: String)
    }

    public enum Effect: Equatable, Sendable {
        /// Send `WatchRequest.authRequest`.
        case askPhone
        /// Keep this token and start using it.
        case adopt(AuthGrant, origin: WatchAccount.Origin)
        /// The library kept under the first address is kept under the second
        /// from now on: its books, whose they are, and what has not been sent.
        case carryOver(from: String, to: String)
        /// Drop the token held for this library, on the Watch only. The
        /// server is told nothing.
        case forget(server: String)
        /// Drop the Watch's own token for this library and have the server
        /// revoke it. Never produced for a token that came from the iPhone.
        case revoke(server: String)
    }

    public private(set) var phase: Phase
    /// The account a token is held for. Kept between launches by the caller.
    public private(set) var account: WatchAccount?
    /// The Watch was signed out on purpose, here or from the iPhone's Watch
    /// Settings, so it waits for a tap before it follows the iPhone again:
    /// the iPhone's context goes on saying "signed in", and asking on the
    /// strength of that would sign the Watch straight back in. A new sign-in
    /// on the iPhone, a new epoch, ends the wait. Kept between launches.
    public private(set) var waitsForTap: Bool
    /// The last library address anything named: for the code screen, when
    /// there is no account. Kept between launches.
    public private(set) var knownServer: String?

    /// The epoch the iPhone last said it was in. Kept between launches: a
    /// sign-out that arrives before this launch has heard from the iPhone
    /// still has to know which sign-in it is waiting out.
    public private(set) var phoneEpoch: Int?
    /// The epoch the Watch was signed out under, which it does not follow.
    /// Nil while not waiting, and while waiting with no epoch yet heard, in
    /// which case the first one heard is taken to be it.
    public private(set) var waitEpoch: Int?
    /// The token was refused and the iPhone has been asked for another, once.
    private var askedAfterRefusal = false
    /// The request now in flight is that one.
    private var askingAfterRefusal = false
    /// The epoch whose token the server refused twice: its token is not
    /// worth asking for again.
    private var refusedEpoch: Int?

    /// - Parameters:
    ///   - account: the account stored at the last launch, when its token is
    ///     still in the keychain; nil otherwise.
    public init(
        account: WatchAccount? = nil, waitsForTap: Bool = false, knownServer: String? = nil,
        phoneEpoch: Int? = nil, waitEpoch: Int? = nil,
    ) {
        self.account = account
        self.waitsForTap = waitsForTap
        self.knownServer = knownServer ?? account?.server
        self.phoneEpoch = phoneEpoch
        self.waitEpoch = waitsForTap ? waitEpoch : nil
        if let account {
            phase = .signedIn(account)
        } else {
            phase = waitsForTap ? .signedOut : .asking
        }
    }

    /// What is kept between launches.
    public struct Stored: Equatable, Sendable, Codable {
        public var account: WatchAccount?
        public var waitsForTap: Bool
        public var knownServer: String?
        public var phoneEpoch: Int?
        public var waitEpoch: Int?

        public init(
            account: WatchAccount? = nil, waitsForTap: Bool = false, knownServer: String? = nil,
            phoneEpoch: Int? = nil, waitEpoch: Int? = nil,
        ) {
            self.account = account
            self.waitsForTap = waitsForTap
            self.knownServer = knownServer
            self.phoneEpoch = phoneEpoch
            self.waitEpoch = waitEpoch
        }
    }

    public var stored: Stored {
        Stored(
            account: account, waitsForTap: waitsForTap, knownServer: knownServer, phoneEpoch: phoneEpoch,
            waitEpoch: waitEpoch)
    }

    /// The machine as it was left at the last launch.
    ///
    /// - Parameter hasToken: whether the keychain still holds the stored
    ///   account's token. An account without one is no sign-in.
    public init(_ stored: Stored, hasToken: Bool) {
        self.init(
            account: hasToken ? stored.account : nil, waitsForTap: stored.waitsForTap,
            knownServer: stored.knownServer ?? stored.account?.server, phoneEpoch: stored.phoneEpoch,
            waitEpoch: stored.waitEpoch)
    }

    // MARK: - Events

    public mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .launched: launched()
        case let .phoneSaid(status): phoneSaid(status)
        case let .phoneAnswered(reply): phoneAnswered(reply)
        case .phoneUnreachable: phoneUnreachable()
        case let .serverAcceptedToken(user): serverAcceptedToken(user: user)
        case .serverRefusedToken: serverRefusedToken()
        case .signOutHere, .phoneAskedToSignOut: signOut()
        case .tryAgain: tryAgain()
        case let .codeGranted(server, token): codeGranted(server: server, token: token)
        case let .serverMoved(server): serverMoved(to: server)
        }
    }

    /// With a token, there is nothing to ask: the iPhone's context says if
    /// its sign-in has moved. Without one the Watch asks at once, unless the
    /// wearer signed it out and it is waiting for their tap.
    private mutating func launched() -> [Effect] {
        guard account == nil, !waitsForTap else { return [] }
        phase = .asking
        return [.askPhone]
    }

    private mutating func phoneSaid(_ status: AuthStatus) -> [Effect] {
        let moved = status.epoch != phoneEpoch
        phoneEpoch = status.epoch
        if let server = status.server { knownServer = server }
        if moved { askedAfterRefusal = false }
        if waitsForTap {
            if let waitEpoch {
                // A new sign-in on the iPhone is not the one the Watch was
                // signed out of.
                if waitEpoch != status.epoch {
                    waitsForTap = false
                    self.waitEpoch = nil
                }
            } else {
                // Signed out before the iPhone had said which sign-in it was
                // in: this is the one.
                waitEpoch = status.epoch
            }
        }

        switch status.state {
        case .signedOut:
            guard let account else {
                // Nothing held: all this changes is which words are shown.
                if phase == .asking || phase == .sessionEnded {
                    phase = phase == .sessionEnded ? .signedOut : .signInOnPhone
                }
                return []
            }
            // A token from a code is the Watch's own, and outlives the
            // iPhone's sign-in. So does one from the iPhone when this is the
            // very context it was handed over under, seen again.
            guard account.origin == .phone, account.epoch != status.epoch else { return [] }
            self.account = nil
            phase = .signedOut
            return [.forget(server: account.server)]

        case .signedIn:
            guard !waitsForTap else { return [] }
            if let account {
                // The same sign-in the token came from, or a Watch signed in
                // on its own account: nothing to fetch.
                guard account.origin == .phone, account.epoch != status.epoch else { return [] }
                return [.askPhone]
            }
            // A token already refused twice is the one this epoch would hand
            // over again. Asked without a change of screen: the wearer is
            // reading "Sign in on iPhone", and may be doing just that.
            guard status.epoch != refusedEpoch, phase != .asking else { return [] }
            return [.askPhone]
        }
    }

    private mutating func phoneAnswered(_ reply: AuthReply) -> [Effect] {
        switch reply {
        case let .grant(grant):
            // An answer to a request made before the wearer signed this
            // Watch out is not a reason to sign it back in.
            guard !waitsForTap else { return [] }
            askingAfterRefusal = false
            // The address is a key from here on (`canonicalServer`).
            let grant = AuthGrant(
                server: WatchAccount.canonicalServer(grant.server), token: grant.token, user: grant.user)
            var effects: [Effect] = []
            // A token for another library is not replaced by this one in the
            // keychain: it is filed under its own address, and would stay.
            if let old = account, old.server != grant.server {
                if WatchAccount.isMovedToHTTPS(from: old.server, to: grant.server) {
                    effects.append(.carryOver(from: old.server, to: grant.server))
                }
                effects.append(old.origin == .phone ? .forget(server: old.server) : .revoke(server: old.server))
            }
            let account = WatchAccount(server: grant.server, user: grant.user, origin: .phone, epoch: phoneEpoch)
            self.account = account
            knownServer = grant.server
            phase = .signedIn(account)
            return effects + [.adopt(grant, origin: .phone)]

        case let .notSignedIn(lastServer):
            if let lastServer { knownServer = lastServer }
            let wasAfterRefusal = askingAfterRefusal
            askingAfterRefusal = false
            guard let account else {
                if phase == .asking { phase = .signInOnPhone }
                return []
            }
            self.account = nil
            switch account.origin {
            case .phone:
                // The iPhone has signed out, and its token went with it.
                phase = .signedOut
                return [.forget(server: account.server)]
            case .code:
                // Only ever asked after the server refused the Watch's own
                // token, and the iPhone has none to offer in its place.
                phase = wasAfterRefusal ? .sessionEnded : .signedOut
                return [.forget(server: account.server)]
            }
        }
    }

    private mutating func phoneUnreachable() -> [Effect] {
        if askingAfterRefusal {
            // The silent second try came to nothing.
            askingAfterRefusal = false
            return endSession()
        }
        if account == nil, phase == .asking { phase = .signInOnPhone }
        return []
    }

    private mutating func serverAcceptedToken(user: String?) -> [Effect] {
        guard var account else { return [] }
        askedAfterRefusal = false
        askingAfterRefusal = false
        refusedEpoch = nil
        if let user, !user.isEmpty { account.user = user }
        self.account = account
        phase = .signedIn(account)
        return []
    }

    /// The first refusal asks the iPhone once more, without a word to the
    /// wearer: its token may simply be newer than the Watch's. The second,
    /// with no answer between them that worked, is the end of the session.
    private mutating func serverRefusedToken() -> [Effect] {
        guard account != nil else { return [] }
        guard askedAfterRefusal else {
            askedAfterRefusal = true
            askingAfterRefusal = true
            return [.askPhone]
        }
        return endSession()
    }

    private mutating func endSession() -> [Effect] {
        guard let account else { return [] }
        self.account = nil
        refusedEpoch = phoneEpoch
        phase = .sessionEnded
        return [.forget(server: account.server)]
    }

    private mutating func signOut() -> [Effect] {
        waitsForTap = true
        waitEpoch = phoneEpoch
        askingAfterRefusal = false
        phase = .signedOut
        guard let account else { return [] }
        self.account = nil
        switch account.origin {
        case .phone: return [.forget(server: account.server)]
        case .code: return [.revoke(server: account.server)]
        }
    }

    private mutating func tryAgain() -> [Effect] {
        waitsForTap = false
        waitEpoch = nil
        refusedEpoch = nil
        askedAfterRefusal = false
        guard account == nil else { return [] }
        phase = .asking
        return [.askPhone]
    }

    /// The same sign-in at another address, so nothing about it changes but
    /// where it is filed.
    private mutating func serverMoved(to server: String) -> [Effect] {
        let server = WatchAccount.canonicalServer(server)
        guard var account, WatchAccount.isMovedToHTTPS(from: account.server, to: server) else { return [] }
        let old = account.server
        account.server = server
        self.account = account
        knownServer = server
        phase = .signedIn(account)
        return [.carryOver(from: old, to: server)]
    }

    private mutating func codeGranted(server: String, token: String) -> [Effect] {
        let server = WatchAccount.canonicalServer(server)
        var effects: [Effect] = []
        if let old = account, old.server != server {
            if WatchAccount.isMovedToHTTPS(from: old.server, to: server) {
                effects.append(.carryOver(from: old.server, to: server))
            }
            effects.append(old.origin == .phone ? .forget(server: old.server) : .revoke(server: old.server))
        }
        let account = WatchAccount(server: server, user: nil, origin: .code, epoch: nil)
        self.account = account
        knownServer = server
        waitsForTap = false
        waitEpoch = nil
        askedAfterRefusal = false
        askingAfterRefusal = false
        refusedEpoch = nil
        phase = .signedIn(account)
        return effects + [.adopt(AuthGrant(server: server, token: token, user: nil), origin: .code)]
    }
}

/// Keeps the handshake's account between launches, in the app's own defaults.
///
/// The token is not here: it is in the keychain, filed under the account's
/// address. This is what says which address that is, whose library it is, and
/// whether the Watch is waiting for a tap before it follows the iPhone again.
public struct WatchAccountStore: Sendable {
    public static let key = "issa.watch.account"
    // `UserDefaults` is documented as safe to use from any thread.
    private nonisolated(unsafe) let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> CredentialHandshake.Stored {
        guard let data = defaults.data(forKey: Self.key),
              let stored = try? JSONDecoder().decode(CredentialHandshake.Stored.self, from: data)
        else { return CredentialHandshake.Stored() }
        return stored
    }

    public func save(_ stored: CredentialHandshake.Stored) {
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

/// The token the Watch's downloads are sent with: the signed-in session's,
/// or none.
///
/// The download managers are built once, at launch, and outlive any one
/// sign-in. They are handed this in place of a session's own token store, so
/// that signing out closes the gate for all of them at once, and a transfer
/// started afterwards carries no credential the Watch was told to forget.
public actor WatchTokenGate: TokenProviding {
    private var source: (any TokenProviding)?

    public init() {}

    /// Opens the gate onto a session's token, or closes it with nil.
    public func open(onto source: (any TokenProviding)?) {
        self.source = source
    }

    public func currentToken() async -> String? {
        await source?.currentToken()
    }

    public func invalidate() async {
        await source?.invalidate()
    }
}
