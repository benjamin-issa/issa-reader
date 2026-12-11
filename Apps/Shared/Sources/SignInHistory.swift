import Foundation

/// Whether this install has ever been signed in to a server, which is all
/// that decides between "Welcome." and "Welcome back.".
///
/// One flag in the defaults, written when a sign-in succeeds. Not the stored
/// server address: that is written as soon as an address answers, before
/// anyone has signed in, so a new reader who typed an address and backed out
/// of the browser would be welcomed back to an app they have never used.
///
/// An install that predates the flag is the one case the address has to
/// stand in for it. The first time the flag is asked for and found missing,
/// it is settled from the address: a reader updating from an earlier build
/// has one, and is welcomed back; a fresh install has none.
public enum SignInHistory {
    static let key = "issa.signedInBefore"

    public static func hasSignedInBefore(_ defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: key) == nil {
            defaults.set(InstallMarker.hasEarlierUse(defaults), forKey: key)
        }
        return defaults.bool(forKey: key)
    }

    /// A sign-in has succeeded: from here on this reader is coming back.
    public static func noteSignedIn(_ defaults: UserDefaults = .standard) {
        if !defaults.bool(forKey: key) { defaults.set(true, forKey: key) }
    }
}

/// The sign-in form's heading and the line under it.
public enum SignInGreeting: Equatable, Sendable {
    /// Nobody has signed in on this install.
    case first
    /// Somebody has.
    case returning

    public init(signedInBefore: Bool) {
        self = signedInBefore ? .returning : .first
    }

    public var title: String {
        switch self {
        case .first: "Welcome."
        case .returning: "Welcome back."
        }
    }

    public var lead: String {
        switch self {
        case .first: "Connect to your Storyteller server for your library, sync and read-along."
        case .returning: "Connect to your server and pick up exactly where the narrator left off."
        }
    }
}
