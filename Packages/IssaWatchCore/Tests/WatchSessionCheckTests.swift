import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// A session's answer, a restore at launch or a token adopted, can arrive
/// after the sign-in it was begun for has ended. These are the endings, each
/// landing while the session was being asked.
@Suite("Whether a session's answer is still the Watch's to use")
struct WatchSessionCheckTests {
    static let library = "https://library.example.com"
    static let elsewhere = "https://other-library.example.com"

    /// A Watch signed in from the iPhone's sign-in at epoch 3.
    static func signedIn() -> CredentialHandshake {
        CredentialHandshake(account: WatchAccount(server: library, origin: .phone, epoch: 3), phoneEpoch: 3)
    }

    /// The session the app begins for an address, as it begins one.
    static func session(for server: String) throws -> URL {
        try #require(URL(string: server))
    }

    @Test("the session begun for the account the sign-in holds is the one to use, until another is begun")
    func current() throws {
        let handshake = Self.signedIn()
        let server = try Self.session(for: Self.library)
        #expect(WatchSessionCheck.isCurrent(server: server, isNewest: true, account: handshake.account))
        #expect(!WatchSessionCheck.isCurrent(server: server, isNewest: false, account: handshake.account))
    }

    @Test("a sign-out that lands while the session is being asked has the last word", arguments: [
        CredentialHandshake.Event.phoneAskedToSignOut, .signOutHere,
        .phoneSaid(AuthStatus(epoch: 4, state: .signedOut)),
        .phoneAnswered(.notSignedIn(lastServer: "https://library.example.com")),
    ])
    func signedOutMeanwhile(_ event: CredentialHandshake.Event) throws {
        var handshake = Self.signedIn()
        let server = try Self.session(for: Self.library)
        _ = handshake.handle(event)
        #expect(handshake.account == nil)
        #expect(!WatchSessionCheck.isCurrent(server: server, isNewest: true, account: handshake.account))
    }

    @Test("a session for a library the sign-in has moved away from is not used")
    func anotherLibrary() throws {
        var handshake = Self.signedIn()
        _ = handshake.handle(.phoneSaid(AuthStatus(epoch: 4, state: .signedIn, server: Self.elsewhere)))
        _ = handshake.handle(.phoneAnswered(.grant(AuthGrant(server: Self.elsewhere, token: "sample-token-2b"))))
        let last = try Self.session(for: Self.library)
        let next = try Self.session(for: Self.elsewhere)
        #expect(!WatchSessionCheck.isCurrent(server: last, isNewest: true, account: handshake.account))
        #expect(WatchSessionCheck.isCurrent(server: next, isNewest: true, account: handshake.account))
    }

    /// The address is a key, put in one form as it arrives, and the session
    /// is begun on the form the sign-in's own effect gives. A check that
    /// compared another form would refuse every sign-in.
    @Test("a session begun on the address a sign-in adopts is that sign-in's, however the address arrived")
    func addressForms() throws {
        for typed in ["HTTPS://Library.Example.com:443/", "https://library.example.com/", Self.library] {
            var handshake = CredentialHandshake()
            let effects = handshake.handle(.phoneAnswered(.grant(AuthGrant(server: typed, token: "sample-token-5d"))))
            guard case let .adopt(grant, _) = effects.last else {
                Issue.record("\(typed) adopted nothing")
                continue
            }
            let server = try Self.session(for: grant.server)
            #expect(WatchSessionCheck.isCurrent(server: server, isNewest: true, account: handshake.account), "\(typed)")
        }
        // A token from a code, the same.
        var handshake = CredentialHandshake()
        let effects = handshake.handle(.codeGranted(server: "https://Library.Example.com/", token: "sample-token-9e"))
        guard case let .adopt(grant, _) = effects.last else {
            Issue.record("the code adopted nothing")
            return
        }
        let server = try Self.session(for: grant.server)
        #expect(WatchSessionCheck.isCurrent(server: server, isNewest: true, account: handshake.account))
    }
}
