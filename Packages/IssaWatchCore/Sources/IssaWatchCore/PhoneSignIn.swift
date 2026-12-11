import Foundation

// The iPhone's half of handing its sign-in to the Watch: what the app says of
// its own sign-in, the record kept of it between launches, and the answer to
// the Watch's "sign me in".

/// The iPhone's sign-in, as the app reports it.
///
/// Said by the app whenever it changes, and asked of it when the Watch wants
/// to be signed in. Never the token: that is read once, for the one reply
/// that carries it, and handed to `PhoneAuthLedger.reply(token:)`.
public struct PhoneSignIn: Equatable, Sendable {
    public enum State: Sendable, Equatable {
        /// Not known yet: the app is still launching, or a sign-in is under
        /// way. Nothing is concluded from it, and nothing is told the Watch.
        case unsettled
        case signedIn
        case signedOut
    }

    public var state: State
    /// The library's address: the one signed in to, or, signed out, the one
    /// last used, which saves the Watch asking for an address.
    public var server: String?
    /// The server's own identifier for the account, where it is known. An
    /// iPhone launched with no connection knows it is signed in before it
    /// can ask whose the sign-in is.
    public var accountID: String?
    /// The account's name, as the Watch shows it.
    public var user: String?

    public init(state: State, server: String? = nil, accountID: String? = nil, user: String? = nil) {
        self.state = state
        self.server = server
        self.accountID = accountID
        self.user = user
    }

    public static let unsettled = PhoneSignIn(state: .unsettled)

    public static func signedIn(server: String, accountID: String?, user: String?) -> PhoneSignIn {
        PhoneSignIn(state: .signedIn, server: server, accountID: accountID, user: user)
    }

    public static func signedOut(lastServer: String?) -> PhoneSignIn {
        PhoneSignIn(state: .signedOut, server: lastServer)
    }
}

/// Whether the app's "signed out" is a sign-out, or a phone that cannot know
/// yet.
///
/// Until an iPhone is unlocked for the first time after it starts, its
/// keychain and its preferences cannot be read, and the app may be launched
/// then, in the background, for the Watch. That launch finds no library and
/// no token, and lands where a phone that was never signed in does. Taken at
/// its word, it moved the epoch and told the Watch, which forgot the iPhone's
/// token; and the record of what the Watch had been told was saved over,
/// though the real one was only out of reach.
///
/// Locked is not enough to tell. A phone in a pocket, unlocked once since it
/// started, reads both, and that is most of the times the Watch asks. What
/// tells the two apart is the bridge's own record, kept from the first time
/// the sign-in is known: a launch that finds it could read, and one that
/// finds nothing while protected data is unavailable may not have been able
/// to.
///
/// A sign-in is believed whenever it is said: no launch reaches one without
/// reading both.
public struct PhoneSignOutCheck: Equatable, Sendable {
    public enum Sight: Equatable, Sendable {
        /// The launch read what it needed, or has shown since that it can.
        case clear
        /// Launched while protected data was unavailable, and found nothing
        /// kept: nothing it holds may have been read. Nothing is kept or said
        /// meanwhile, since the record that matters may be the one it could
        /// not read.
        case blind
        /// Unlocked since, and the record was there all along: the launch was
        /// blind. The app does not look again, and goes on saying what it
        /// concluded then until it is signed in.
        case stale
    }

    public private(set) var sight: Sight

    /// - Parameters:
    ///   - protectedDataAvailable: whether the iPhone's protected data could
    ///     be read as the app launched.
    ///   - foundKept: whether the bridge found its record.
    public init(protectedDataAvailable: Bool, foundKept: Bool) {
        sight = protectedDataAvailable || foundKept ? .clear : .blind
    }

    /// Whether the bridge's state may be saved and told the Watch.
    public var canKeep: Bool { sight != .blind }

    /// The iPhone's protected data can be read now.
    ///
    /// - Parameter foundKept: whether the bridge's record is there now.
    ///   Nothing there means nothing was kept to be read, and the launch
    ///   could see all there was.
    public mutating func protectedDataBecameAvailable(foundKept: Bool) {
        guard sight == .blind else { return }
        sight = foundKept ? .stale : .clear
    }

    /// The app's report, as far as it can be believed: a sign-out from a
    /// launch that could not read is a phone that cannot know yet.
    public mutating func check(_ signIn: PhoneSignIn) -> PhoneSignIn {
        switch signIn.state {
        case .unsettled:
            return signIn
        case .signedIn:
            sight = .clear
            return signIn
        case .signedOut:
            return sight == .clear ? signIn : .unsettled
        }
    }
}

/// The iPhone's record of its sign-in, as the Watch has been told of it.
///
/// The Watch holds the iPhone's token, and has to know when to stop trusting
/// the one it has. So the iPhone's application context carries a number, the
/// epoch, that moves on every sign-in, every sign-out, and every change of
/// account or of library: a Watch holding a token from another epoch asks
/// again. The record is kept between launches, because the number must not
/// move when nothing did (the Watch would ask again on every launch of the
/// iPhone app) and must never be one it has been before.
///
/// Never, including after the app is deleted and installed again, which
/// takes this record with it. Counting on from nothing, the new install
/// would say "epoch 1" to a Watch that remembers epoch 1 as the sign-in it
/// holds a token for, and the Watch would take a different sign-in, perhaps
/// another person's, for the one it knows. So a new epoch is never below the
/// time, in seconds: an install moves its epoch on by one at a change and
/// the clock moves on by one a second, so the next install begins above
/// anything the last can have reached.
///
/// There is no token here and no place for one. The record rests in the
/// app's preferences, outside the keychain.
public struct PhoneAuthLedger: Equatable, Sendable {
    public private(set) var epoch = 0
    /// Nil until the sign-in has once been known: a new install that has not
    /// finished launching has nothing to tell the Watch.
    public private(set) var state: AuthStatus.State?
    public private(set) var server: String?
    public private(set) var accountID: String?
    public private(set) var user: String?
    /// The library last used, kept through a sign-out.
    public private(set) var lastServer: String?

    public init() {}

    /// What the application context says of the sign-in. Nil until it has
    /// once been known.
    public var status: AuthStatus? {
        switch state {
        case .signedIn: AuthStatus(epoch: epoch, state: .signedIn, server: server, user: user)
        case .signedOut: AuthStatus(epoch: epoch, state: .signedOut)
        case nil: nil
        }
    }

    /// Whose library the iPhone is signed in to, as one key: what the books
    /// switched on for the Watch belong to. Nil while signed out, and while
    /// the account is not yet known.
    public var owner: String? {
        guard state == .signedIn, let server, let accountID else { return nil }
        return "\(accountID)@\(server)"
    }

    /// What a report of the sign-in changed.
    public enum Change: Equatable, Sendable {
        case none
        /// The same sign-in, with more known of it: a name, or whose it is.
        case detail
        /// A different sign-in. The epoch moved.
        case epoch
    }

    /// Takes in the app's report of its sign-in.
    ///
    /// The same sign-in is the same library and the same account. An account
    /// not yet known is taken to be the one already recorded: the iPhone
    /// launched without a connection, and it is the stored token of that
    /// account it is using.
    ///
    /// - Parameter now: when it was reported, which a new epoch is never
    ///   below. Left out, the epoch only counts on.
    @discardableResult
    public mutating func observe(_ signIn: PhoneSignIn, at now: Date? = nil) -> Change {
        switch signIn.state {
        case .unsettled:
            return .none
        case .signedOut:
            let before = self
            if let known = signIn.server, !known.isEmpty { lastServer = known }
            guard state != .signedOut else { return self == before ? .none : .detail }
            epoch = Self.next(epoch, at: now)
            state = .signedOut
            server = nil
            accountID = nil
            user = nil
            return .epoch
        case .signedIn:
            guard let address = signIn.server, !address.isEmpty else { return .none }
            let sameAccount = accountID == nil || signIn.accountID == nil || accountID == signIn.accountID
            if state == .signedIn, server == address, sameAccount {
                let before = self
                accountID = signIn.accountID ?? accountID
                user = signIn.user ?? user
                return self == before ? .none : .detail
            }
            epoch = Self.next(epoch, at: now)
            state = .signedIn
            server = address
            accountID = signIn.accountID
            user = signIn.user
            lastServer = address
            return .epoch
        }
    }

    /// The answer to the Watch's "sign me in".
    ///
    /// - Parameter token: the sign-in token, read for this reply and for
    ///   nothing else. It goes into the grant and nowhere in this record.
    public func reply(token: String?) -> AuthReply {
        guard state == .signedIn, let server, let token, !token.isEmpty else {
            return .notSignedIn(lastServer: lastServer)
        }
        return .grant(AuthGrant(server: server, token: token, user: user))
    }

    /// The epoch after `epoch`: one more, and not below the time.
    ///
    /// The time is whole seconds since the reference date, while that is a
    /// number a Watch whose `Int` is 32 bits can read: such a Watch refuses
    /// a context whose epoch it cannot hold, and counting on is better than
    /// that.
    private static func next(_ epoch: Int, at now: Date?) -> Int {
        let counted = epoch == .max ? epoch : epoch + 1
        guard let seconds = now?.timeIntervalSinceReferenceDate, seconds >= 1, seconds < Double(Int32.max)
        else { return counted }
        return max(counted, Int(seconds))
    }
}

// MARK: - Kept between launches

extension PhoneAuthLedger {
    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.epoch, epoch)
        writer.set(Key.state, state?.rawValue)
        writer.set(Key.server, server)
        writer.set(Key.accountID, accountID)
        writer.set(Key.user, user)
        writer.set(Key.lastServer, lastServer)
        return writer.values
    }

    /// Reads a kept record. One that cannot be read is no record: the next
    /// report of the sign-in starts from nothing, and moves the epoch on from
    /// whatever number could still be read.
    init(_ fields: LinkFields?) {
        self.init()
        guard let fields else { return }
        epoch = max(0, (try? fields.int(Key.epoch)) ?? 0)
        lastServer = fields.optionalString(Key.lastServer)
        guard let state = fields.optionalString(Key.state).flatMap(AuthStatus.State.init(rawValue:)) else { return }
        if state == .signedIn {
            // A sign-in with no library is not one this version can describe.
            guard let server = fields.optionalString(Key.server) else { return }
            self.server = server
            accountID = fields.optionalString(Key.accountID)
            user = fields.optionalString(Key.user)
        }
        self.state = state
    }

    private enum Key {
        static let epoch = "epoch"
        static let state = "state"
        static let server = "server"
        static let accountID = "account"
        static let user = "user"
        static let lastServer = "lastServer"
    }
}
