import Foundation
import Testing

@testable import IssaCore
@testable import IssaReader_iOS

extension WidgetStorage {
    /// A session whose identity call got no answer is asked again by the next
    /// refresh.
    ///
    /// An offline cold launch restores the stored token, fails the identity call
    /// and settles on `.failed`, and nothing asked again: the capabilities are
    /// probed only once an identity answers, so the session kept its baseline —
    /// Settings hid the server version and the account, and the rule's
    /// permission guard failed open — for the rest of its life, however well
    /// its refreshes went once the network came back. Nor was it ever confirmed
    /// whose library those refreshes fetched into and drained from.
    ///
    /// Through `AppModel.refreshLibrary`, the pull to refresh and the Try again
    /// button, against `LifecycleServer`, whose identity route is made to fail
    /// for the launch with a 404 — not retried, so `.failed` at once.
    ///
    /// `.serialized`: each test writes the account key for its own server into
    /// `UserDefaults.standard`.
    @Suite("A session the server could not identify is asked again", .serialized)
    @MainActor
    struct ReidentifyTests {
        /// What an offline launch leaves: reader A's token restored and its
        /// identity call failed, the cached shelf on screen.
        static func failedLaunch(storing token: String) async throws -> StoredTokenHandOverTests.Fixture {
            let fixture = try await StoredTokenHandOverTests.fixture(storing: token)
            LifecycleServer.answerIdentity(on: fixture.server, with: [404])
            let session = try #require(fixture.app.session)
            await session.restore()
            guard case .failed = session.state else {
                Issue.record("the launch's identity call has to have failed, not \(session.state)")
                return fixture
            }
            fixture.app.phase = .ready
            return fixture
        }

        static func reader(of session: Session?) -> String? {
            guard case let .signedIn(user)? = session?.state else { return nil }
            return user.id
        }

        /// The finding. The server answers now, so the refresh identifies the
        /// session — and the capabilities a session only learns on an identity
        /// that answers are probed.
        @Test("a refresh asks again, and a session that answers is signed in and probed")
        func aRefreshIdentifiesTheSession() async throws {
            let fixture = try await Self.failedLaunch(storing: "token-A")
            defer { fixture.tearDown() }
            let session = try #require(fixture.app.session)
            #expect(session.capabilities.generation == nil, "the launch cannot have probed anything")

            await fixture.app.refreshLibrary()

            #expect(Self.reader(of: fixture.app.session) == "reader-A",
                    "the session stayed unidentified however well its refresh went")
            let probed = await waitUntil { fixture.app.session?.capabilities.generation == .v3 }
            #expect(probed, "Settings would go on saying nothing about the server")
            #expect(fixture.app.bookByUUID[StoredTokenHandOverTests.first]?.title == "First, for reader-A",
                    "the refresh itself has to go on")
        }

        /// A token the server now refuses. The expired notice keeps the server
        /// and makes signing in again one tap; the library refresh, which would
        /// be refused the same way, is not sent.
        @Test("a refresh the server refuses the token for shows the expired notice")
        func aRefusedTokenShowsTheExpiredNotice() async throws {
            let fixture = try await Self.failedLaunch(storing: "token-A")
            defer { fixture.tearDown() }
            LifecycleServer.answerIdentity(on: fixture.server, with: [401])

            await fixture.app.refreshLibrary()

            #expect(fixture.app.session?.state == .expired)
            #expect(fixture.app.phase == .expired, "a dead session went on presenting a signed-in library")
            #expect(!LifecycleServer.requests(to: fixture.server).contains { $0.path == Endpoint.books },
                    "the catalogue was asked for with a token the server had just refused")
        }

        /// The token a failed adopt left is reader B's, under a device reader A
        /// last used. The refresh is the first to learn whose it is, and it hands
        /// over before fetching anything — before this, it fetched B's catalogue
        /// into A's library and drained A's queued writes with B's bearer.
        @Test("a refresh that finds the token is another account's hands over before anything is sent")
        func aRefreshThatFindsAnotherAccountHandsOver() async throws {
            let fixture = try await Self.failedLaunch(storing: "token-B")
            defer { fixture.tearDown() }

            await fixture.app.refreshLibrary()
            await fixture.app.drainPendingWrites(waitingForInFlight: true)

            #expect(Self.reader(of: fixture.app.session) == "reader-B")
            #expect(LifecycleServer.writes(to: fixture.server, bearer: "token-B").isEmpty,
                    "A's queued writes went out with B's token")
            #expect(try await fixture.queued().isEmpty, "A's queue outlived the hand-over")
            #expect(fixture.app.ratings.isEmpty, "A's rating was shown as B's")
            #expect(fixture.app.bookByUUID[StoredTokenHandOverTests.first]?.position == nil,
                    "A's place in the book was kept on B's copy")
            #expect(UserDefaults.standard.string(forKey: fixture.accountKey) == "reader-B",
                    "the next identity would be compared with the departed account")
        }

        /// Still no answer. Nothing more is known than before, and the refresh
        /// goes on exactly as it did — the session stays `.failed`, and the
        /// catalogue is fetched with the stored token.
        @Test("a session still without an answer refreshes as it always has")
        func aStillUnansweredSessionRefreshesAsBefore() async throws {
            let fixture = try await Self.failedLaunch(storing: "token-A")
            defer { fixture.tearDown() }
            LifecycleServer.answerIdentity(on: fixture.server, with: [404])

            await fixture.app.refreshLibrary()

            guard case .failed = fixture.app.session?.state else {
                Issue.record("the session should still be failed, not \(String(describing: fixture.app.session?.state))")
                return
            }
            #expect(fixture.app.phase == .ready)
            #expect(LifecycleServer.requests(to: fixture.server).contains { $0.path == Endpoint.books })
        }

        // MARK: - Asked again while the network stays up

        /// How many times the server has been asked whose token this is.
        static func identityRequests(_ fixture: StoredTokenHandOverTests.Fixture) -> Int {
            LifecycleServer.requests(to: fixture.server).filter { $0.path == Endpoint.user }.count
        }

        /// A launch that could not reach the server, on a device whose network
        /// never went away: nothing asked again, and A's page turns, status and
        /// rating waited behind the gate until a pull to refresh. Coming back
        /// to the app asks, and A's own rows go with A's token.
        @Test("coming to the front asks again, and the reader's own writes go")
        func comingToTheFrontAsksAgain() async throws {
            let fixture = try await Self.failedLaunch(storing: "token-A")
            defer { fixture.tearDown() }

            fixture.app.setForeground(false)
            fixture.app.setForeground(true)
            let sent = await waitUntil {
                LifecycleServer.writes(to: fixture.server, bearer: "token-A").count == 3
            }

            #expect(Self.reader(of: fixture.app.session) == "reader-A",
                    "coming back to the app did not ask whose token it was")
            #expect(sent, "the reader's own queued writes stayed behind the gate")
        }

        /// A page turn's write ends in a drain, and the gate refusing it is the
        /// sign that writes are held back: it asks from there.
        @Test("a drain the gate refuses asks again, and the reader's own writes go")
        func aRefusedDrainAsksAgain() async throws {
            let fixture = try await Self.failedLaunch(storing: "token-A")
            defer { fixture.tearDown() }

            await fixture.app.drainPendingWrites()
            let sent = await waitUntil {
                LifecycleServer.writes(to: fixture.server, bearer: "token-A").count == 3
            }

            #expect(Self.reader(of: fixture.app.session) == "reader-A",
                    "a refused drain did not ask whose token it was")
            #expect(sent, "the reader's own queued writes stayed behind the gate")
        }

        /// A server still out of reach is asked at most once per cooldown,
        /// however many page turns end in a refused drain, and nothing else is
        /// fetched while it cannot say whose token this is. With the gap at
        /// zero, the next refusal asks again.
        @Test("a server still out of reach is asked once per cooldown, and nothing is fetched")
        func theCooldownLimitsTheQuestions() async throws {
            let fixture = try await Self.failedLaunch(storing: "token-A")
            defer { fixture.tearDown() }
            LifecycleServer.answerIdentity(on: fixture.server, with: [404, 404])
            let app = fixture.app
            try #require(Self.identityRequests(fixture) == 1, "the launch asks once")

            await app.drainPendingWrites()
            let askedOnce = await waitUntil {
                guard Self.identityRequests(fixture) == 2, case .failed = app.session?.state
                else { return false }
                return true
            }
            try #require(askedOnce, "the first refusal did not ask")
            // Past the re-identify's own tail, where the queue's pause is let
            // go of, so the question below is a new one and not that one.
            try await Task.sleep(for: .milliseconds(300))

            await app.drainPendingWrites()
            app.setForeground(false)
            app.setForeground(true)
            await app.drainPendingWrites()
            try await Task.sleep(for: .milliseconds(300))
            #expect(Self.identityRequests(fixture) == 2, "the server was asked again inside the cooldown")
            #expect(!LifecycleServer.requests(to: fixture.server).contains { $0.path == Endpoint.books },
                    "the catalogue was fetched for a session nobody could identify")

            app.identityRetryCooldown = 0
            await app.drainPendingWrites()
            let askedAgain = await waitUntil { Self.identityRequests(fixture) == 3 }
            #expect(askedAgain, "with no cooldown, the next refusal did not ask")
        }
    }
}
