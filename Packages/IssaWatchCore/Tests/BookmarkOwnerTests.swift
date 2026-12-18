import Foundation
import Testing

@testable import IssaWatchCore

@Suite("Whose a bookmark made on the Watch is")
struct BookmarkOwnerTests {
    static let library = "https://library.example.com"

    /// The Watch's defaults, by the address an account was recorded under.
    static func recorded(_ accounts: [String: String]) -> (String) -> String? {
        { accounts[$0] }
    }

    @Test("an owner is a library and an account, both said, the library in the Watch's one form")
    func bothParts() throws {
        #expect(BookmarkOwner(server: nil, account: "account-1") == nil)
        #expect(BookmarkOwner(server: Self.library, account: nil) == nil)
        #expect(BookmarkOwner(server: "", account: "account-1") == nil)
        #expect(BookmarkOwner(server: Self.library, account: "") == nil)
        let owner = try #require(BookmarkOwner(server: "HTTPS://Library.Example.COM/", account: "account-1"))
        #expect(owner.server == Self.library)
        #expect(owner.account == "account-1")
        #expect(owner == BookmarkOwner(server: Self.library, account: "account-1"))
        #expect(owner != BookmarkOwner(server: Self.library, account: "account-2"))
        #expect(owner != BookmarkOwner(server: "https://other.example.com", account: "account-1"))
    }

    @Test("signed in, it is the session's library and the account last identified there")
    func signedIn() {
        let owner = BookmarkOwner.onWatch(
            session: Self.library, account: Self.library, knownServer: "https://other.example.com",
            lastAccount: Self.recorded([Self.library: "account-1", "https://other.example.com": "account-9"]))
        #expect(owner == BookmarkOwner(server: Self.library, account: "account-1"))
    }

    @Test("with a token but no session yet, it is the account's library")
    func accountWithoutSession() {
        let owner = BookmarkOwner.onWatch(
            session: nil, account: Self.library, knownServer: nil,
            lastAccount: Self.recorded([Self.library: "account-1"]))
        #expect(owner == BookmarkOwner(server: Self.library, account: "account-1"))
    }

    @Test("signed out, it is the last library named, in the form the account was recorded under")
    func signedOut() {
        let owner = BookmarkOwner.onWatch(
            session: nil, account: nil, knownServer: "HTTPS://Library.Example.COM/",
            lastAccount: Self.recorded([Self.library: "account-1"]))
        #expect(owner == BookmarkOwner(server: Self.library, account: "account-1"))
    }

    @Test("with no account ever identified there, or no library known, the Watch cannot say")
    func nothingRecorded() {
        #expect(BookmarkOwner.onWatch(
            session: Self.library, account: Self.library, knownServer: nil,
            lastAccount: Self.recorded(["https://other.example.com": "account-9"])) == nil)
        #expect(BookmarkOwner.onWatch(
            session: nil, account: nil, knownServer: nil,
            lastAccount: Self.recorded([Self.library: "account-1"])) == nil)
        #expect(BookmarkOwner.onWatch(
            session: nil, account: nil, knownServer: Self.library,
            lastAccount: Self.recorded([Self.library: ""])) == nil)
    }

    @Test("the iPhone's owner is the account it is signed in as, once that is known")
    func onThePhone() {
        var ledger = PhoneAuthLedger()
        #expect(ledger.bookmarkOwner == nil)
        ledger.observe(.signedIn(server: "HTTPS://Library.Example.COM/", accountID: nil, user: nil))
        #expect(ledger.bookmarkOwner == nil, "signed in, whose not yet known")
        ledger.observe(.signedIn(server: "HTTPS://Library.Example.COM/", accountID: "account-1", user: nil))
        #expect(ledger.bookmarkOwner == BookmarkOwner(server: Self.library, account: "account-1"))
        ledger.observe(.signedOut(lastServer: Self.library))
        #expect(ledger.bookmarkOwner == nil)
    }
}
