import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// The Watch's sign-in, one ending at a time.
///
/// The one rule that must never break is checked in every test that ends a
/// sign-in, and once across all of them: a token that came from the iPhone is
/// forgotten, never revoked, because the server revoking it signs the iPhone
/// out too.
@Suite("The Watch's sign-in")
struct CredentialHandshakeTests {
    static let server = "https://library.example.com"
    static let grant = AuthGrant(server: server, token: "sample-token-7f3a9c", user: "reader")

    static func signedIn(_ epoch: Int) -> AuthStatus { grant.status(epoch: epoch) }
    static func signedOut(_ epoch: Int) -> AuthStatus { AuthStatus(epoch: epoch, state: .signedOut) }

    /// A Watch that has followed the iPhone's sign-in at this epoch.
    static func following(epoch: Int = 3) -> CredentialHandshake {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        _ = handshake.handle(.phoneSaid(signedIn(epoch)))
        _ = handshake.handle(.phoneAnswered(.grant(grant)))
        _ = handshake.handle(.serverAcceptedToken(user: "reader"))
        return handshake
    }

    static func revokes(_ effects: [CredentialHandshake.Effect]) -> Bool {
        effects.contains { if case .revoke = $0 { true } else { false } }
    }

    // MARK: - Adopt

    @Test("a Watch with no token asks the iPhone at launch, and is signed in by its answer")
    func adopt() {
        var handshake = CredentialHandshake()
        #expect(handshake.phase == .asking)
        #expect(handshake.handle(.launched) == [.askPhone])
        // The context says the same; the question is already asked.
        #expect(handshake.handle(.phoneSaid(Self.signedIn(3))) == [])
        #expect(handshake.handle(.phoneAnswered(.grant(Self.grant))) == [.adopt(Self.grant, origin: .phone)])

        let account = WatchAccount(server: Self.server, user: "reader", origin: .phone, epoch: 3)
        #expect(handshake.phase == .signedIn(account))
        #expect(handshake.account == account)
        #expect(handshake.stored == .init(
            account: account, waitsForTap: false, knownServer: Self.server, phoneEpoch: 3))
    }

    @Test("a Watch that kept its token asks nothing at launch, nor when the same context arrives again")
    func keptToken() {
        let account = WatchAccount(server: Self.server, user: "reader", origin: .phone, epoch: 3)
        var handshake = CredentialHandshake(account: account)
        #expect(handshake.phase == .signedIn(account))
        #expect(handshake.handle(.launched) == [])
        #expect(handshake.handle(.phoneSaid(Self.signedIn(3))) == [])
        #expect(handshake.handle(.phoneSaid(Self.signedIn(3))) == [])
        #expect(handshake.phase == .signedIn(account))
    }

    @Test("the server's own name for the account is kept when it gives one")
    func accountName() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        _ = handshake.handle(.phoneAnswered(.grant(AuthGrant(server: Self.server, token: "t", user: nil))))
        #expect(handshake.account?.user == nil)
        _ = handshake.handle(.serverAcceptedToken(user: "Wendy"))
        #expect(handshake.account?.user == "Wendy")
        // No name is not a reason to lose one.
        _ = handshake.handle(.serverAcceptedToken(user: nil))
        #expect(handshake.account?.user == "Wendy")
    }

    @Test("a sign-in moved to another account on the iPhone is asked for again")
    func epochMoved() {
        var handshake = Self.following(epoch: 3)
        #expect(handshake.handle(.phoneSaid(Self.signedIn(4))) == [.askPhone])
        let other = AuthGrant(server: Self.server, token: "another-token", user: "wendy")
        #expect(handshake.handle(.phoneAnswered(.grant(other))) == [.adopt(other, origin: .phone)])
        #expect(handshake.account?.epoch == 4)
        #expect(handshake.account?.user == "wendy")
    }

    @Test("a sign-in moved to another library forgets the token for the old one")
    func anotherLibrary() {
        var handshake = Self.following(epoch: 3)
        _ = handshake.handle(.phoneSaid(AuthStatus(epoch: 4, state: .signedIn, server: "https://other.example.com")))
        let other = AuthGrant(server: "https://other.example.com", token: "another-token")
        let effects = handshake.handle(.phoneAnswered(.grant(other)))
        #expect(effects == [.forget(server: Self.server), .adopt(other, origin: .phone)])
        #expect(!Self.revokes(effects))
    }

    // MARK: - An http address that leads to https (IR-21)

    private static func following(server: String) -> CredentialHandshake {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        _ = handshake.handle(.phoneSaid(AuthStatus(epoch: 3, state: .signedIn, server: server)))
        _ = handshake.handle(.phoneAnswered(.grant(AuthGrant(server: server, token: "t", user: "ada"))))
        return handshake
    }

    /// The iPhone has moved to its server's HTTPS address. What the Watch had
    /// not sent yet was left behind in the library it kept for the other one.
    @Test("the same library at its https address keeps what the Watch holds for it")
    func movedToHTTPS() {
        var handshake = Self.following(server: "http://library.example.com:8001/books")
        _ = handshake.handle(.phoneSaid(AuthStatus(epoch: 4, state: .signedIn, server: nil)))
        let grant = AuthGrant(server: "https://library.example.com/books", token: "t", user: "ada")
        #expect(handshake.handle(.phoneAnswered(.grant(grant))) == [
            .carryOver(from: "http://library.example.com:8001/books", to: "https://library.example.com/books"),
            .forget(server: "http://library.example.com:8001/books"),
            .adopt(grant, origin: .phone),
        ])
    }

    @Test("another host, another path, or a step back to http carries nothing over", arguments: [
        ("http://library.example.com", "https://other.example.com"),
        ("http://library.example.com", "https://library.example.com/books"),
        ("https://library.example.com", "http://library.example.com"),
    ])
    func notTheSameLibrary(from old: String, to new: String) {
        var handshake = Self.following(server: old)
        let grant = AuthGrant(server: new, token: "t", user: "ada")
        #expect(handshake.handle(.phoneAnswered(.grant(grant)))
            == [.forget(server: old), .adopt(grant, origin: .phone)])
    }

    /// Found out by the Watch itself, whose own sign-in it may be: nothing is
    /// asked, forgotten or revoked, and the account is the same one.
    @Test("an address the Watch finds has moved is replaced, and stays signed in")
    func theWatchMoves() {
        var handshake = Self.following(server: "http://library.example.com")
        #expect(handshake.handle(.serverMoved(to: "https://library.example.com")) == [
            .carryOver(from: "http://library.example.com", to: "https://library.example.com"),
        ])
        #expect(handshake.account == WatchAccount(
            server: "https://library.example.com", user: "ada", origin: .phone, epoch: 3))
        #expect(handshake.phase == handshake.account.map(CredentialHandshake.Phase.signedIn))
        #expect(handshake.stored.knownServer == "https://library.example.com")
        #expect(handshake.handle(.serverMoved(to: "https://other.example.com")) == [])
    }

    // MARK: - None

    @Test("an iPhone that is not signed in leaves the Watch at Sign in on iPhone, with its last library")
    func none() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        #expect(handshake.handle(.phoneAnswered(.notSignedIn(lastServer: Self.server))) == [])
        #expect(handshake.phase == .signInOnPhone)
        #expect(handshake.knownServer == Self.server)
        #expect(handshake.account == nil)
    }

    @Test("an iPhone that cannot be reached leaves the Watch at Sign in on iPhone")
    func unreachable() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        #expect(handshake.handle(.phoneUnreachable) == [])
        #expect(handshake.phase == .signInOnPhone)
        // Try again asks again.
        #expect(handshake.handle(.tryAgain) == [.askPhone])
        #expect(handshake.phase == .asking)
    }

    /// An iPhone that cannot read the question answers with nothing, at
    /// once, and one that is cold may not answer in time. Neither is a
    /// sign-out.
    @Test("no answer leaves a signed-in Watch signed in, to ask again when the iPhone next speaks")
    func noAnswerWhileSignedIn() {
        var handshake = Self.following(epoch: 3)
        let before = handshake.phase
        #expect(handshake.handle(.phoneSaid(Self.signedIn(4))) == [.askPhone])
        #expect(handshake.handle(.phoneUnreachable) == [])
        #expect(handshake.phase == before)
        #expect(handshake.account?.epoch == 3)
        // The epoch is still not the token's: the next context asks again.
        #expect(handshake.handle(.phoneSaid(Self.signedIn(4))) == [.askPhone])
    }

    @Test("when the iPhone then signs in, the Watch follows without a tap")
    func followsLater() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        _ = handshake.handle(.phoneAnswered(.notSignedIn(lastServer: nil)))
        #expect(handshake.handle(.phoneSaid(Self.signedIn(1))) == [.askPhone])
        // The screen does not change under the wearer while it asks.
        #expect(handshake.phase == .signInOnPhone)
        _ = handshake.handle(.phoneAnswered(.grant(Self.grant)))
        #expect(handshake.phase == .signedIn(WatchAccount(server: Self.server, user: "reader", origin: .phone, epoch: 1)))
    }

    // MARK: - The iPhone signs out

    @Test("the iPhone signing out forgets the token on the Watch, and tells the server nothing")
    func phoneSignsOut() {
        var handshake = Self.following(epoch: 3)
        let effects = handshake.handle(.phoneSaid(Self.signedOut(4)))
        #expect(effects == [.forget(server: Self.server)])
        #expect(handshake.phase == .signedOut)
        #expect(handshake.account == nil)
        // Not the wearer's choice, so the Watch follows the next sign-in.
        #expect(!handshake.waitsForTap)
        #expect(handshake.handle(.phoneSaid(Self.signedIn(5))) == [.askPhone])
        _ = handshake.handle(.phoneAnswered(.grant(Self.grant)))
        #expect(handshake.account?.epoch == 5)
    }

    @Test("the iPhone answering that it has no sign-in ends the Watch's too")
    func phoneAnswersNone() {
        var handshake = Self.following(epoch: 3)
        _ = handshake.handle(.phoneSaid(Self.signedIn(4)))
        let effects = handshake.handle(.phoneAnswered(.notSignedIn(lastServer: Self.server)))
        #expect(effects == [.forget(server: Self.server)])
        #expect(handshake.phase == .signedOut)
    }

    @Test("an old context saying signed out, seen again, does not undo the sign-in made under it")
    func staleSignedOutContext() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        // The context waiting at launch is from before the iPhone signed in.
        _ = handshake.handle(.phoneSaid(Self.signedOut(2)))
        _ = handshake.handle(.phoneAnswered(.grant(Self.grant)))
        #expect(handshake.account?.epoch == 2)
        #expect(handshake.handle(.phoneSaid(Self.signedOut(2))) == [])
        #expect(handshake.account != nil)
    }

    // MARK: - A 401

    @Test("a refused token asks the iPhone once more, without a word, and carries on if that one works")
    func refusedThenRenewed() {
        var handshake = Self.following()
        let before = handshake.phase
        #expect(handshake.handle(.serverRefusedToken) == [.askPhone])
        #expect(handshake.phase == before)
        let fresh = AuthGrant(server: Self.server, token: "fresh-token", user: "reader")
        #expect(handshake.handle(.phoneAnswered(.grant(fresh))) == [.adopt(fresh, origin: .phone)])
        #expect(handshake.handle(.serverAcceptedToken(user: "reader")) == [])
        #expect(handshake.phase == before)
        // And a refusal long afterwards is a new one, with its own second try.
        #expect(handshake.handle(.serverRefusedToken) == [.askPhone])
    }

    @Test("refused twice is Library session ended")
    func refusedTwice() {
        var handshake = Self.following()
        _ = handshake.handle(.serverRefusedToken)
        _ = handshake.handle(.phoneAnswered(.grant(Self.grant)))
        let effects = handshake.handle(.serverRefusedToken)
        #expect(effects == [.forget(server: Self.server)])
        #expect(handshake.phase == .sessionEnded)
        #expect(handshake.account == nil)
        // The same sign-in on the iPhone is not worth asking for a third time.
        #expect(handshake.handle(.phoneSaid(Self.signedIn(3))) == [])
        #expect(handshake.phase == .sessionEnded)
    }

    @Test("refused, with the iPhone out of reach, is Library session ended")
    func refusedAndUnreachable() {
        var handshake = Self.following()
        _ = handshake.handle(.serverRefusedToken)
        #expect(handshake.handle(.phoneUnreachable) == [.forget(server: Self.server)])
        #expect(handshake.phase == .sessionEnded)
    }

    @Test("Library session ended corrects itself when the iPhone's context lands")
    func endedSessionCorrects() {
        var ended = Self.following()
        _ = ended.handle(.serverRefusedToken)
        _ = ended.handle(.phoneUnreachable)

        // The iPhone had signed out: that is what it was.
        var signedOut = ended
        #expect(signedOut.handle(.phoneSaid(Self.signedOut(4))) == [])
        #expect(signedOut.phase == .signedOut)

        // The iPhone has signed in afresh: follow it.
        var renewed = ended
        #expect(renewed.handle(.phoneSaid(Self.signedIn(4))) == [.askPhone])
        _ = renewed.handle(.phoneAnswered(.grant(Self.grant)))
        _ = renewed.handle(.serverAcceptedToken(user: nil))
        #expect(renewed.phase == .signedIn(WatchAccount(server: Self.server, user: "reader", origin: .phone, epoch: 4)))
    }

    // MARK: - Signing out on the Watch

    @Test("Sign out of this Watch forgets a shared token and sends no logout")
    func signOutHere() {
        var handshake = Self.following()
        let effects = handshake.handle(.signOutHere)
        #expect(effects == [.forget(server: Self.server)])
        #expect(!Self.revokes(effects))
        #expect(handshake.phase == .signedOut)
        #expect(handshake.waitsForTap)
        #expect(handshake.stored.account == nil)
    }

    /// The iPhone's context goes on saying "signed in" after the Watch is
    /// signed out, at every launch. That is not a reason to ask.
    @Test("a Watch signed out on purpose waits for a tap, at this launch and the next")
    func waitsForTap() {
        var handshake = Self.following(epoch: 3)
        _ = handshake.handle(.signOutHere)
        #expect(handshake.waitEpoch == 3)
        #expect(handshake.handle(.phoneSaid(Self.signedIn(3))) == [])
        #expect(handshake.handle(.phoneSaid(Self.signedIn(3))) == [])
        #expect(handshake.phase == .signedOut)

        var relaunched = CredentialHandshake(handshake.stored, hasToken: false)
        #expect(relaunched.phase == .signedOut)
        #expect(relaunched.handle(.launched) == [])
        #expect(relaunched.handle(.phoneSaid(Self.signedIn(3))) == [])
        #expect(relaunched.handle(.phoneUnreachable) == [])
        #expect(relaunched.phase == .signedOut)

        // "Sign in again".
        #expect(relaunched.handle(.tryAgain) == [.askPhone])
        _ = relaunched.handle(.phoneAnswered(.grant(Self.grant)))
        #expect(relaunched.account != nil)
        #expect(!relaunched.waitsForTap)
        #expect(relaunched.waitEpoch == nil)
    }

    @Test("a new sign-in on the iPhone ends the wait, at this launch or a later one")
    func newSignInEndsTheWait() {
        var handshake = Self.following(epoch: 3)
        _ = handshake.handle(.signOutHere)
        var relaunched = CredentialHandshake(handshake.stored, hasToken: false)

        // Signed out of the iPhone and in again, or in as someone else.
        #expect(handshake.handle(.phoneSaid(Self.signedOut(4))) == [])
        #expect(!handshake.waitsForTap)
        #expect(handshake.phase == .signedOut)
        #expect(handshake.handle(.phoneSaid(Self.signedIn(5))) == [.askPhone])

        #expect(relaunched.handle(.launched) == [])
        #expect(relaunched.handle(.phoneSaid(Self.signedIn(5))) == [.askPhone])
        _ = relaunched.handle(.phoneAnswered(.grant(Self.grant)))
        #expect(relaunched.account?.epoch == 5)
    }

    /// The iPhone's "Sign out of Watch" can be the first thing a launch
    /// hears, before any context.
    @Test("signed out before the iPhone has said which sign-in it is in, the first one heard is the one waited out")
    func signedOutBeforeAnyContext() {
        let account = WatchAccount(server: Self.server, user: "reader", origin: .phone, epoch: 7)
        var handshake = CredentialHandshake(account: account)
        #expect(handshake.handle(.phoneAskedToSignOut) == [.forget(server: Self.server)])
        #expect(handshake.waitEpoch == nil)
        #expect(handshake.handle(.phoneSaid(Self.signedIn(7))) == [])
        #expect(handshake.waitEpoch == 7)
        #expect(handshake.handle(.phoneSaid(Self.signedIn(7))) == [])
        #expect(handshake.handle(.phoneSaid(Self.signedIn(8))) == [.askPhone])
    }

    @Test("an answer to a question asked before the wearer signed out does not sign the Watch back in")
    func lateGrant() {
        var handshake = Self.following(epoch: 3)
        #expect(handshake.handle(.phoneSaid(Self.signedIn(4))) == [.askPhone])
        _ = handshake.handle(.signOutHere)
        #expect(handshake.handle(.phoneAnswered(.grant(Self.grant))) == [])
        #expect(handshake.phase == .signedOut)
        #expect(handshake.account == nil)
    }

    @Test("the iPhone's Sign out of Watch does what the Watch's own does, and is not undone by its unchanged context")
    func phoneAsksToSignOut() {
        var handshake = Self.following(epoch: 3)
        let effects = handshake.handle(.phoneAskedToSignOut)
        #expect(effects == [.forget(server: Self.server)])
        #expect(handshake.phase == .signedOut)
        #expect(handshake.waitsForTap)
        // The iPhone is still signed in, and still says so.
        #expect(handshake.handle(.phoneSaid(Self.signedIn(3))) == [])
        #expect(handshake.handle(.launched) == [])
        #expect(handshake.account == nil)
    }

    // MARK: - A code

    @Test("a code signs the Watch in on its own account, which the iPhone's sign-in does not touch")
    func code() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        _ = handshake.handle(.phoneUnreachable)
        let effects = handshake.handle(.codeGranted(server: Self.server, token: "code-token"))
        #expect(effects == [.adopt(AuthGrant(server: Self.server, token: "code-token"), origin: .code)])
        let account = WatchAccount(server: Self.server, user: nil, origin: .code, epoch: nil)
        #expect(handshake.phase == .signedIn(account))

        #expect(handshake.handle(.phoneSaid(Self.signedOut(7))) == [])
        #expect(handshake.handle(.phoneSaid(Self.signedIn(8))) == [])
        #expect(handshake.phase == .signedIn(account))
    }

    @Test("signing out a Watch that signed in by code revokes its own token")
    func codeSignOut() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.codeGranted(server: Self.server, token: "code-token"))
        #expect(handshake.handle(.signOutHere) == [.revoke(server: Self.server)])
        #expect(handshake.phase == .signedOut)
    }

    @Test("a code's token refused, with no iPhone sign-in to take its place, is Library session ended")
    func codeExpired() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.codeGranted(server: Self.server, token: "code-token"))
        _ = handshake.handle(.serverAcceptedToken(user: "reader"))
        #expect(handshake.handle(.serverRefusedToken) == [.askPhone])
        #expect(handshake.handle(.phoneAnswered(.notSignedIn(lastServer: nil))) == [.forget(server: Self.server)])
        #expect(handshake.phase == .sessionEnded)
    }

    // MARK: - The rule

    /// Every event, in every order three deep, from a Watch holding the
    /// iPhone's token. Whatever happens, the server is never told to revoke
    /// it, until the Watch holds a token of its own.
    @Test("no sequence of events revokes a token that came from the iPhone")
    func neverRevokesASharedToken() {
        let events: [CredentialHandshake.Event] = [
            .launched, .phoneSaid(Self.signedIn(3)), .phoneSaid(Self.signedIn(4)), .phoneSaid(Self.signedOut(5)),
            .phoneAnswered(.grant(Self.grant)),
            .phoneAnswered(.grant(AuthGrant(server: "https://other.example.com", token: "t"))),
            .phoneAnswered(.notSignedIn(lastServer: nil)), .phoneUnreachable,
            .serverAcceptedToken(user: nil), .serverRefusedToken, .signOutHere, .phoneAskedToSignOut, .tryAgain,
        ]
        var sequences = 0
        for first in events {
            for second in events {
                for third in events {
                    var handshake = Self.following()
                    for event in [first, second, third] {
                        let effects = handshake.handle(event)
                        #expect(!Self.revokes(effects), "\(first), \(second), \(third) revoked the iPhone's token")
                    }
                    sequences += 1
                }
            }
        }
        #expect(sequences == events.count * events.count * events.count)
    }

    // MARK: - The address as a key

    // Typed out, so the compiler is not asked to work a table of tuples out.
    static let addresses: [(given: String, filed: String)] = [
        ("https://library.example.com", "https://library.example.com"),
        ("https://library.example.com/", "https://library.example.com"),
        ("HTTPS://Library.Example.COM", "https://library.example.com"),
        ("https://library.example.com:443/", "https://library.example.com"),
        ("http://library.example.com:80", "http://library.example.com"),
        ("https://library.example.com:8443", "https://library.example.com:8443"),
        ("http://192.168.1.20:8001/", "http://192.168.1.20:8001"),
        // A library under a path keeps it, as it was typed: a path is not
        // the same path in another case.
        ("https://Home.Example.com/Books/", "https://home.example.com/Books"),
        ("  https://library.example.com/api/v2  ", "https://library.example.com"),
        ("https://reader:secret@library.example.com", "https://library.example.com"),
    ]

    @Test("an account's address is put into one form, and stays in it")
    func oneFormOfAddress() throws {
        for (given, filed) in Self.addresses {
            #expect(WatchAccount.canonicalServer(given) == filed, "\(given)")
            // In that form already, it is left alone.
            #expect(WatchAccount.canonicalServer(filed) == filed, "\(filed)")
            // And it is what a URL made from it prints, which is the name
            // `Session` files the token under.
            #expect(try #require(URL(string: filed)).absoluteString == filed, "\(filed)")
        }
    }

    @Test("what is not an address with a scheme is left as it was, trimmed")
    func notAnAddress() {
        #expect(WatchAccount.canonicalServer(" library.example.com ") == "library.example.com")
        #expect(WatchAccount.canonicalServer("") == "")
        #expect(WatchAccount.canonicalServer("https://") == "https://")
    }

    /// The iPhone signed out and in again, and its address came back with a
    /// slash and a capital. It is the same library, and the same account in
    /// the Watch's keychain.
    @Test("the same library under another spelling is the same account, and nothing is forgotten for it")
    func sameLibraryAnotherSpelling() {
        var handshake = Self.following(epoch: 3)
        _ = handshake.handle(.phoneSaid(AuthStatus(epoch: 4, state: .signedIn, server: "https://Library.Example.com/")))
        let again = AuthGrant(server: "https://Library.Example.com/", token: "another-token", user: "reader")
        let effects = handshake.handle(.phoneAnswered(.grant(again)))
        #expect(effects == [.adopt(AuthGrant(server: Self.server, token: "another-token", user: "reader"), origin: .phone)])
        #expect(handshake.account?.server == Self.server)
        #expect(handshake.account?.epoch == 4)
    }

    @Test("a first grant, and a code, are filed under the address in its one form")
    func filedInOneForm() {
        var handshake = CredentialHandshake()
        _ = handshake.handle(.launched)
        let spelled = AuthGrant(server: "HTTPS://Library.Example.com:443/", token: "sample-token-7f3a9c")
        #expect(handshake.handle(.phoneAnswered(.grant(spelled)))
            == [.adopt(AuthGrant(server: Self.server, token: "sample-token-7f3a9c"), origin: .phone)])
        #expect(handshake.account?.server == Self.server)
        // Signing out forgets the token under the same name it was kept by.
        #expect(handshake.handle(.signOutHere) == [.forget(server: Self.server)])

        var coded = CredentialHandshake()
        _ = coded.handle(.launched)
        _ = coded.handle(.phoneUnreachable)
        #expect(coded.handle(.codeGranted(server: "https://library.example.com/", token: "code-token"))
            == [.adopt(AuthGrant(server: Self.server, token: "code-token"), origin: .code)])
        #expect(coded.handle(.signOutHere) == [.revoke(server: Self.server)])
    }

    // MARK: - Kept between launches

    @Test("the account is kept in the defaults, and the token is not")
    func stored() throws {
        let suite = "watch-account-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WatchAccountStore(defaults: defaults)
        #expect(store.load() == CredentialHandshake.Stored())

        let handshake = Self.following()
        store.save(handshake.stored)
        #expect(store.load() == handshake.stored)
        let data = try #require(defaults.data(forKey: WatchAccountStore.key))
        #expect(String(decoding: data, as: UTF8.self).contains(Self.grant.token) == false)
    }

    @Test("the gate hands out the session's token while open, and none once closed")
    func gate() async {
        struct Fixed: TokenProviding {
            func currentToken() async -> String? { "sample-token-7f3a9c" }
            func invalidate() async {}
        }
        let gate = WatchTokenGate()
        #expect(await gate.currentToken() == nil)
        await gate.open(onto: Fixed())
        #expect(await gate.currentToken() == "sample-token-7f3a9c")
        await gate.open(onto: nil)
        #expect(await gate.currentToken() == nil)
    }
}
