import Foundation
import Testing

@testable import IssaCore
@testable import IssaReader_iOS

extension WidgetStorage {
    /// IR-21: a server whose plain-HTTP address sends every request on to
    /// HTTPS.
    ///
    /// A redirect carries no sign-in, so every request made at the `http`
    /// address was refused at the `https` one, and the refusal signed the
    /// reader out. The address the server is really at is the one to use and
    /// to remember, with everything this device keeps for the old one.
    ///
    /// Under `WidgetStorage`, and serialised, for the reason
    /// `ServerAddressAdoptionTests` gives: the stored address is the process's.
    @Suite("An http address that leads to https", .serialized)
    @MainActor
    struct SecureRedirectTests {
        /// A Storyteller on HTTPS, and the same host's plain-HTTP address,
        /// which only leads to it.
        @MainActor
        private final class Moved {
            let https: URL
            let http: URL
            let tokens = LifecycleTokens()
            private let storedBefore = UserDefaults.standard.object(forKey: "issa.lastServer")

            init(_ label: String, leadingTo host: String? = nil, signedIn: Bool = true) throws {
                https = LifecycleServer.make("moved-\(label)")
                http = try #require(URL(string: "http://\(https.host() ?? "")"))
                LifecycleServer.sendHTTPOn(from: https, to: host)
                UserDefaults.standard.set(http.absoluteString, forKey: "issa.lastServer")
                guard signedIn else { return }
                tokens.write("token-A", account: http.absoluteString)
                UserDefaults.standard.set("reader-A", forKey: "issa.account.\(http.absoluteString)")
            }

            /// The app as it launches.
            func app() -> AppModel {
                let app = AppModel(keychain: tokens, notificationCentre: NotificationCenter())
                app.sessionTransport = LifecycleServer.transport()
                return app
            }

            func tearDown() {
                LifecycleServer.forget(https)
                for address in [http.absoluteString, https.absoluteString] {
                    for key in ["issa.account.", "issa.library."] {
                        UserDefaults.standard.removeObject(forKey: key + address)
                    }
                    let file = "library-\(LibraryStore.filename(for: address)).sqlite"
                    for suffix in ["", "-wal", "-shm"] {
                        try? FileManager.default.removeItem(
                            at: LibraryStore.defaultDirectory().appending(path: file + suffix))
                    }
                }
                if let storedBefore { UserDefaults.standard.set(storedBefore, forKey: "issa.lastServer") }
                else { UserDefaults.standard.removeObject(forKey: "issa.lastServer") }
            }
        }

        private static let highlight = Annotation(
            bookUUID: LifecycleServer.first, kind: .highlight,
            locator: ReadiumLocator(
                href: "OEBPS/ch1.xhtml", type: "application/xhtml+xml",
                locations: .init(progression: 0.1, totalProgression: 0.1)),
            excerpt: "All children, except one, grow up.")

        /// What this device already holds for the server, filed under its
        /// `http` address.
        private func keepLibrary(_ moved: Moved) async throws {
            let store = try LibraryStore(serverKey: moved.http.absoluteString)
            try await store.setAccount("reader-A")
            try await store.replaceCatalogue([SharedFixtures.book("First", uuid: LifecycleServer.first)])
            try await store.save(Self.highlight)
        }

        private func isSignedIn(_ app: AppModel) -> Bool {
            if case .signedIn = app.session?.state { true } else { false }
        }

        private func highlights(_ app: AppModel) async throws -> [String] {
            try await app.store?.annotations(for: LifecycleServer.first).map(\.id) ?? []
        }

        @Test("a launch moves to the https address, and the reader stays signed in with their highlights")
        func aLaunchMoves() async throws {
            let moved = try Moved("launch")
            defer { moved.tearDown() }
            try await keepLibrary(moved)
            let app = moved.app()

            await app.connect(to: app.serverAddress)

            #expect(isSignedIn(app), "signed out by the redirect: \(String(describing: app.session?.state))")
            #expect(app.phase == .ready)
            #expect(app.session?.serverURL == moved.https)
            #expect(app.serverAddress == moved.https.absoluteString)
            #expect(UserDefaults.standard.string(forKey: "issa.lastServer") == moved.https.absoluteString)
            #expect(moved.tokens.read(account: moved.https.absoluteString) == "token-A")
            #expect(moved.tokens.read(account: moved.http.absoluteString) == nil,
                    "the sign-in was left under the unencrypted address")
            #expect(try await highlights(app) == [Self.highlight.id], "the highlights stayed behind")
            #expect(await waitUntil { app.books.contains { $0.title.hasPrefix("First, for") } },
                    "the library was not read from there")

            // What is written from now on reaches the server.
            await app.writePosition(
                Self.highlight.locator, timestamp: ProgressService.now(), for: LifecycleServer.first, origin: .chosen)
            #expect(await waitUntil {
                LifecycleServer.writes(to: moved.https, bearer: "token-A")
                    .contains { $0.path == Endpoint.positions(LifecycleServer.first) }
            }, "the place never reached the server")
        }

        /// The launch after: the address is the https one, and the library is
        /// still the one it always was.
        @Test("the next launch finds the same library")
        func theNextLaunchFindsTheLibrary() async throws {
            let moved = try Moved("next")
            defer { moved.tearDown() }
            try await keepLibrary(moved)
            let before = moved.app()
            await before.connect(to: before.serverAddress)

            let app = moved.app()
            await app.connect(to: app.serverAddress)

            #expect(app.session?.serverURL == moved.https)
            #expect(try await highlights(app) == [Self.highlight.id])
        }

        @Test("an http address typed for the first time connects to where it leads")
        func aTypedAddressConnectsToWhereItLeads() async throws {
            let moved = try Moved("typed", signedIn: false)
            defer { moved.tearDown() }
            UserDefaults.standard.removeObject(forKey: "issa.lastServer")
            let app = moved.app()

            await app.connect(to: moved.http.absoluteString)
            #expect(app.serverAddress == moved.https.absoluteString)
            await app.adopt(token: "token-A")

            #expect(isSignedIn(app), "the sign-in did not hold: \(String(describing: app.session?.state))")
            #expect(moved.tokens.read(account: moved.https.absoluteString) == "token-A")
        }

        /// The reader this already happened to: no sign-in left, the library
        /// still here.
        @Test("signing in again after being signed out brings the highlights back")
        func signingInAgainBringsTheLibraryBack() async throws {
            let moved = try Moved("again")
            defer { moved.tearDown() }
            try await keepLibrary(moved)
            moved.tokens.delete(account: moved.http.absoluteString)
            let app = moved.app()

            await app.connect(to: app.serverAddress)
            #expect(app.phase == .chooseServer)
            #expect(app.serverAddress == moved.https.absoluteString)
            await app.adopt(token: "token-A")

            #expect(app.phase == .ready)
            #expect(try await highlights(app) == [Self.highlight.id])
        }

        /// Another host is not this server vouching for somewhere else, and
        /// the refusal there is no verdict on the sign-in.
        @Test("a redirect to another host is not taken, and signs no one out")
        func anotherHostIsNotTaken() async throws {
            let other = LifecycleServer.make("moved-elsewhere")
            defer { LifecycleServer.forget(other) }
            let moved = try Moved("other", leadingTo: other.host())
            defer { moved.tearDown() }
            try await keepLibrary(moved)
            let app = moved.app()

            await app.connect(to: app.serverAddress)

            #expect(app.session?.serverURL == moved.http)
            #expect(app.serverAddress == moved.http.absoluteString)
            #expect(moved.tokens.read(account: moved.http.absoluteString) == "token-A", "the sign-in was thrown away")
            #expect(app.phase == .ready, "the shelf was taken away")
            #expect(!app.books.isEmpty)
            #expect(LifecycleServer.requests(to: other).allSatisfy { $0.bearer == nil },
                    "a sign-in was sent to another host")
        }
    }
}
