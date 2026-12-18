import Foundation

/// Whose a bookmark made on the Watch is: the library and the account it was
/// made under.
///
/// The iPhone files a bookmark in the library it is signed in to, under the
/// account it is signed in as. A bookmark that arrives while it is signed out,
/// or signed in as somebody else, cannot be filed by that rule, and nothing
/// else in it says whose it is. So the Watch says, and the iPhone keeps the
/// bookmark until that account is signed in there again (`PhoneBridge`). It
/// is never given to another account.
public struct BookmarkOwner: Equatable, Sendable {
    /// The library's address, in the one form the Watch files things under
    /// (`WatchAccount.canonicalServer`): the iPhone's address for a library,
    /// as a URL prints it, and the Watch's, compare equal however either was
    /// typed.
    public let server: String
    /// The server's own identifier for the account.
    public let account: String

    /// Nil when either is missing or empty: an owner half known is no owner.
    public init?(server: String?, account: String?) {
        guard let server, let account, !account.isEmpty else { return nil }
        let canonical = WatchAccount.canonicalServer(server)
        guard !canonical.isEmpty else { return nil }
        self.server = canonical
        self.account = account
    }

    /// Whose a bookmark made on the Watch now is.
    ///
    /// The library is the session's, else the account the Watch holds a
    /// token for, else the last library anything named. The account is the
    /// one the Watch last identified on that library. Signed out matters
    /// most: the iPhone's sign-out signs out a Watch that took its token from
    /// it, so the Watch is usually signed out too when the iPhone is, and the
    /// last account it identified is the one the book was being listened to
    /// under.
    ///
    /// - Parameters:
    ///   - session: the signed-in session's address, as its URL prints it.
    ///   - account: the address of the account the Watch holds a token for.
    ///   - knownServer: the last library address anything named, in
    ///     whatever form it arrived.
    ///   - lastAccount: the account last identified on a library, by the
    ///     address it was recorded under.
    /// - Returns: nil where no library is known, or no account has been
    ///   identified on it: the bookmark then goes as an older Watch's does.
    public static func onWatch(
        session: String?, account: String?, knownServer: String?, lastAccount: (String) -> String?,
    ) -> BookmarkOwner? {
        // The address the account was recorded under is the session's, as
        // its URL prints it, which is the canonical form: one only named is
        // put into that form before it is looked up.
        guard let library = session ?? account ?? knownServer.map(WatchAccount.canonicalServer),
              !library.isEmpty
        else { return nil }
        return BookmarkOwner(server: library, account: lastAccount(library))
    }
}

public extension PhoneAuthLedger {
    /// Whose a bookmark the iPhone saves now is filed under: the library and
    /// account it is signed in to. Nil while signed out, and while the
    /// account is not yet known.
    var bookmarkOwner: BookmarkOwner? {
        guard state == .signedIn else { return nil }
        return BookmarkOwner(server: server, account: accountID)
    }
}
