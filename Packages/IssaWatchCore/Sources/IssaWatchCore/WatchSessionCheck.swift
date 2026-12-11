import Foundation

/// Whether a session the Watch began is still the one to use when it
/// answers.
///
/// A session is begun for the account the sign-in holds, and then asked
/// something, a restore at launch or a token adopted, which takes as long as
/// the library takes to answer. Much can land in that time: the iPhone's
/// "Sign out of Watch", the wearer's own sign-out, or another account. Its
/// answer is used only if nothing did: it is still the session most
/// recently begun, and the sign-in still names its library. Otherwise a
/// sign-out the screen has already shown would be undone, the session and
/// its token back in use behind it.
public enum WatchSessionCheck {
    /// - Parameters:
    ///   - server: the library the session was begun for.
    ///   - isNewest: no session has been begun since this one, and none of
    ///     them has been closed.
    ///   - account: the account the sign-in holds now.
    public static func isCurrent(server: URL, isNewest: Bool, account: WatchAccount?) -> Bool {
        // The account's address read as the app reads it to begin a session,
        // so that the two are compared in one form, whatever form it is in.
        guard isNewest, let account, let named = URL(string: account.server) else { return false }
        return named.absoluteString == server.absoluteString
    }
}
