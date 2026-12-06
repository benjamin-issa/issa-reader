import Foundation
import Testing

@testable import IssaCore

/// The client against catalogs that are not there (`StubNetwork`): what it
/// asks for, in what order, and above all what it sends with the question.
@Suite("Talking to a catalog")
struct OPDSClientTests {
    private typealias Reply = StubNetwork.Reply

    private static let maple = "feed: Maple Street Library\nnav: Shelves | /opds/shelves\n"

    /// A server that wants "reader" and "maple-street", by a challenge.
    private static func guarded(
        _ granted: Reply, method: String = NSURLAuthenticationMethodHTTPBasic,
    ) -> Reply {
        .challenge(method: method) { username, password in
            if username == "reader", password == "maple-street" { return granted }
            // Refused, or nothing offered: ask once more, as a server does,
            // then give the 401.
            return .challenge(method: method) { _, _ in
                .respond(status: 401, headers: ["WWW-Authenticate": "Basic realm=\"Stub\""])
            }
        }
    }

    private func signIn(_ network: StubNetwork, host: String = "library") -> OPDSSignIn {
        OPDSSignIn(
            confirmedFor: OPDSOrigin(network.url(host: host))!, username: "reader", password: "maple-street")
    }

    // MARK: - Resolving a typed address

    @Test("a bare address is asked over HTTPS, and HTTP is never tried when HTTPS answers")
    func httpsFirst() async throws {
        let network = StubNetwork { request in
            request.url?.scheme == "https" ? .feed(Self.maple) : .feed("feed: The wrong one")
        }
        let probe = try await network.client().probe("\(network.host())/opds")
        #expect(probe == OPDSProbe(url: network.url(), title: "Maple Street Library", signIn: nil))
        #expect(network.requested == [network.url().absoluteString])
    }

    @Test("plain HTTP is tried only when nothing speaks HTTPS there")
    func fallsBackWhenHTTPSCannotConnect() async throws {
        let network = StubNetwork { request in
            request.url?.scheme == "https" ? .unreachable : .feed(Self.maple)
        }
        let probe = try await network.client().probe("\(network.host())/opds")
        #expect(probe.url == network.url(scheme: "http"))
        #expect(network.requested == [network.url().absoluteString, network.url(scheme: "http").absoluteString])
    }

    /// Any HTTPS answer means HTTPS is there: a 404, a web page and a server
    /// error are each the answer, and none of them sends the question again
    /// in the clear.
    @Test("an HTTPS answer of any kind is never given up for plain HTTP")
    func httpsAnswerIsFinal() async {
        let answers: [(Reply, OPDSError)] = [
            (.respond(status: 404), .notACatalog),
            (.respond(headers: ["Content-Type": "text/html"], body: Data("<html>Hello</html>".utf8)), .notACatalog),
            (.respond(status: 503), .server(status: 503)),
            (.respond(status: 401, headers: ["WWW-Authenticate": "Bearer realm=\"api\""]), .unsupportedSignIn),
        ]
        for (answer, expected) in answers {
            let network = StubNetwork { request in
                request.url?.scheme == "https" ? answer : .feed(Self.maple)
            }
            await #expect(throws: expected) { try await network.client().probe(network.host()) }
            #expect(network.requested == ["https://\(network.host())"], "\(expected)")
        }
    }

    @Test("an address typed with http:// is asked over HTTP and nothing else")
    func explicitHTTP() async throws {
        let network = StubNetwork { _ in .feed(Self.maple) }
        let probe = try await network.client().probe("http://\(network.host())/opds")
        #expect(probe.url == network.url(scheme: "http"))
        #expect(network.requested == [network.url(scheme: "http").absoluteString])
    }

    @Test("an address typed with https:// is not retried in the clear")
    func explicitHTTPS() async {
        let network = StubNetwork { request in
            request.url?.scheme == "https" ? .unreachable : .feed(Self.maple)
        }
        await #expect(throws: OPDSError.unreachable) {
            try await network.client().probe("https://\(network.host())/opds")
        }
        #expect(network.requested == [network.url().absoluteString])
    }

    @Test("an address nothing answers at, either way, is unreachable")
    func nothingAnswers() async {
        let network = StubNetwork { _ in .unreachable }
        await #expect(throws: OPDSError.unreachable) { try await network.client().probe(network.host()) }
        #expect(network.requested.count == 2)
    }

    @Test("a catalog that never answers is given up at the deadline")
    func deadline() async {
        let network = StubNetwork { _ in .hang }
        await #expect(throws: OPDSError.unreachable) {
            try await network.client(deadline: .milliseconds(200)).probe("https://\(network.host())")
        }
    }

    @Test("a probe that follows a redirect reports where the catalog answered")
    func probeFollowsRedirect() async throws {
        let network = StubNetwork { request in
            request.url?.path == "/opds" ? .redirect(URL(string: "/catalog/", relativeTo: request.url)!.absoluteURL)
                : .feed(Self.maple)
        }
        let probe = try await network.client().probe("https://\(network.host())/opds")
        #expect(probe.url == network.url("/catalog/"))
    }

    // MARK: - A catalog that asks for a sign-in

    /// Board 3's promise: the chip can say "This catalog asks you to sign in"
    /// with nothing having been sent.
    @Test("a probe reports the sign-in from the 401, and sends no credential to learn it",
          arguments: [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest])
    func probeSendsNothing(method: String) async throws {
        let network = StubNetwork { _ in Self.guarded(.feed(Self.maple), method: method) }
        let probe = try await network.client().probe("https://\(network.host())/opds")
        #expect(probe == OPDSProbe(url: network.url(), title: nil, signIn: .challenge))
        #expect(network.credentials.allSatisfy { $0 == nil }, "a credential was offered: \(network.credentials)")
        #expect(!network.credentials.isEmpty, "the challenge was never put to the client")
        #expect(network.authorizations.isEmpty)
    }

    @Test("an Authentication Document offering Basic is a sign-in; one offering only OAuth is unsupported")
    func authenticationDocuments() async throws {
        let basic = #"{"title": "Maple Street Library", "authentication": [{"type": "http://opds-spec.org/auth/basic"}]}"#
        let network = StubNetwork { _ in
            .respond(status: 401, headers: ["Content-Type": "application/opds-authentication+json"], body: Data(basic.utf8))
        }
        let probe = try await network.client().probe("https://\(network.host())/opds")
        #expect(probe == OPDSProbe(url: network.url(), title: "Maple Street Library", signIn: .basicHeader))
        #expect(network.authorizations.isEmpty)

        let oauth = #"{"authentication": [{"type": "http://opds-spec.org/auth/oauth/implicit"}]}"#
        let other = StubNetwork { _ in .respond(status: 401, body: Data(oauth.utf8)) }
        await #expect(throws: OPDSError.unsupportedSignIn) {
            try await other.client().probe("https://\(other.host())/opds")
        }
    }

    /// The same request twice: once before the reader has pressed the
    /// button, once after.
    @Test("a challenge is answered only once the reader has confirmed the sign-in")
    func answeredOnlyAfterConfirmation() async throws {
        let network = StubNetwork { _ in Self.guarded(.feed(Self.maple)) }
        let client = network.client()

        await #expect(throws: OPDSError.signInRequired) { try await client.feed(at: network.url(), signIn: nil) }
        #expect(network.credentials.allSatisfy { $0 == nil })
        let before = network.events.count

        let feed = try await client.feed(at: network.url(), signIn: signIn(network))
        #expect(feed.title == "Maple Street Library")
        #expect(network.credentials.last == "reader:maple-street")
        #expect(network.events.count > before)
        // Answered, not volunteered: no request set the header for itself.
        #expect(network.authorizations.isEmpty)
    }

    @Test("a refused username or password is offered once, then reported")
    func wrongPassword() async {
        let network = StubNetwork { _ in Self.guarded(.feed(Self.maple)) }
        let wrong = OPDSSignIn(confirmedFor: OPDSOrigin(network.url())!, username: "reader", password: "guess")
        await #expect(throws: OPDSError.signInRequired) {
            try await network.client().feed(at: network.url(), signIn: wrong)
        }
        #expect(network.credentials == ["reader:guess", nil])
    }

    // MARK: - The same-origin rule

    /// A cover, a book and a feed, each on a host the reader did not add and
    /// each asking for a password: none gets one.
    @Test("another host that challenges is sent nothing", arguments: ["cover", "book", "feed"])
    func crossHostGetsNothing(kind: String) async {
        let network = StubNetwork { _ in Self.guarded(.feed(Self.maple)) }
        let client = network.client()
        let elsewhere = network.url("/thing", host: "cdn")
        let confirmed = signIn(network)
        switch kind {
        case "cover":
            await #expect(throws: OPDSError.signInRequired) { try await client.image(at: elsewhere, signIn: confirmed) }
        case "book":
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).epub")
            await #expect(throws: OPDSError.signInRequired) {
                try await client.download(elsewhere, signIn: confirmed, to: file)
            }
            #expect(!FileManager.default.fileExists(atPath: file.path))
        default:
            await #expect(throws: OPDSError.signInRequired) { try await client.feed(at: elsewhere, signIn: confirmed) }
        }
        #expect(network.credentials.allSatisfy { $0 == nil }, "\(kind): \(network.credentials)")
        #expect(!network.credentials.isEmpty)
        #expect(network.authorizations.isEmpty)
    }

    @Test("the same host over the other scheme, or on another port, is another origin")
    func schemeAndPort() async {
        let network = StubNetwork { _ in Self.guarded(.feed(Self.maple)) }
        let client = network.client()
        let confirmed = signIn(network)
        let plain = network.url(scheme: "http")
        let otherPort = URL(string: "https://\(network.host()):8443/opds")!
        for elsewhere in [plain, otherPort] {
            await #expect(throws: OPDSError.signInRequired) { try await client.feed(at: elsewhere, signIn: confirmed) }
        }
        #expect(network.credentials.allSatisfy { $0 == nil })
    }

    @Test("a redirect to another host drops the sign-in")
    func redirectDropsCredentials() async {
        let network = StubNetwork { request in
            let host = request.url?.host() ?? ""
            if host.hasPrefix("library") {
                return Self.guarded(.redirect(URL(string: "https://\(host.replacingOccurrences(of: "library", with: "cdn"))/opds")!))
            }
            return Self.guarded(.feed(Self.maple))
        }
        await #expect(throws: OPDSError.signInRequired) {
            try await network.client().feed(at: network.url(), signIn: signIn(network))
        }
        // The catalog's own host was answered; the host it redirected to was not.
        let answers = network.events.compactMap { event -> String? in
            guard case let .answered(url, username, _) = event else { return nil }
            return "\(URL(string: url)!.host()!.prefix(3)):\(username ?? "-")"
        }
        #expect(answers.first == "lib:reader")
        #expect(answers.dropFirst().allSatisfy { $0 == "cdn:-" }, "\(answers)")
        #expect(answers.count >= 2)
    }

    /// For the catalog whose 401 is an Authentication Document: the header is
    /// set unasked, so the rule has to be kept by hand.
    @Test("the unasked Basic header goes to the catalog's origin, survives a redirect within it, and stops at its edge")
    func unaskedHeader() async throws {
        let network = StubNetwork { request in
            let host = request.url?.host() ?? ""
            switch request.url?.path {
            case "/opds": return .redirect(URL(string: "https://\(host)/catalog")!)
            case "/away": return .redirect(URL(string: "https://\(host.replacingOccurrences(of: "library", with: "cdn"))/landed")!)
            default: return .feed(Self.maple)
            }
        }
        let client = network.client()
        let unasked = OPDSSignIn(
            confirmedFor: OPDSOrigin(network.url())!, username: "reader", password: "maple-street", scheme: .basicHeader)
        let header = "Basic cmVhZGVyOm1hcGxlLXN0cmVldA=="

        _ = try await client.feed(at: network.url("/opds"), signIn: unasked)
        #expect(network.events == [
            .request(network.url("/opds").absoluteString, authorization: header),
            .request(network.url("/catalog").absoluteString, authorization: header),
        ])

        _ = try await client.feed(at: network.url("/away"), signIn: unasked)
        #expect(network.events.last == .request(network.url("/landed", host: "cdn").absoluteString, authorization: nil))

        _ = try await client.image(at: network.url("/cover.png", host: "cdn"), signIn: unasked)
        #expect(network.events.last == .request(network.url("/cover.png", host: "cdn").absoluteString, authorization: nil))

        // And with no sign-in confirmed, nothing sets it at all.
        _ = try await client.feed(at: network.url("/catalog"), signIn: nil)
        #expect(network.events.last == .request(network.url("/catalog").absoluteString, authorization: nil))
    }

    // MARK: - Paging and search

    @Test("pages are followed by their next links until one has none")
    func paging() async throws {
        let network = StubNetwork { request in
            switch request.url?.query() {
            case nil: .feed("feed: New\nnext: ?page=2\nbook: One | /b/1.epub | application/epub+zip")
            case "page=2": .feed("feed: New\nnext: /opds?page=3\nbook: Two | /b/2.epub | application/epub+zip")
            default: .feed("feed: New\nbook: Three | /b/3.epub | application/epub+zip")
            }
        }
        let client = network.client()
        var titles: [String] = []
        var page: URL? = network.url()
        while let url = page {
            let feed = try await client.feed(at: url, signIn: nil)
            titles += feed.entries.map(\.title)
            page = feed.next
        }
        #expect(titles == ["One", "Two", "Three"])
        #expect(network.requested == [
            network.url().absoluteString, network.url("/opds?page=2").absoluteString,
            network.url("/opds?page=3").absoluteString,
        ])
    }

    @Test("a templated search link is filled in without asking the catalog anything")
    func templatedSearch() async throws {
        let network = StubNetwork { _ in .feed(Self.maple) }
        let url = try await network.client().searchURL(
            for: .template("/opds/search{?query}", base: network.url()), query: "time machine", signIn: nil)
        #expect(url == network.url("/opds/search?query=time%20machine"))
        #expect(network.requested.isEmpty)
    }

    @Test("an OpenSearch description is fetched once, and its template read against its own address")
    func describedSearch() async throws {
        let network = StubNetwork { _ in .respond(body: Data("template: results?q={searchTerms}".utf8)) }
        let client = network.client()
        let link = OPDSSearchLink.description(network.url("/opds/meta/opensearch.xml"))
        let first = try await client.searchURL(for: link, query: "alice", signIn: nil)
        let second = try await client.searchURL(for: link, query: "dracula", signIn: nil)
        #expect(first == network.url("/opds/meta/results?q=alice"))
        #expect(second == network.url("/opds/meta/results?q=dracula"))
        #expect(network.requested == [network.url("/opds/meta/opensearch.xml").absoluteString])
    }

    @Test("a description with no catalog template, or a template with no place for the words, is no search")
    func noSearch() async {
        let network = StubNetwork { _ in .respond(body: Data("<html>Search</html>".utf8)) }
        let client = network.client()
        await #expect(throws: OPDSError.notACatalog) {
            try await client.searchURL(for: .description(network.url("/os.xml")), query: "x", signIn: nil)
        }
        await #expect(throws: OPDSError.notACatalog) {
            try await client.searchURL(for: .template("/search?q=fixed", base: network.url()), query: "x", signIn: nil)
        }
    }

    // MARK: - Reading

    @Test("only web addresses are ever asked")
    func onlyWebAddresses() async {
        let network = StubNetwork { _ in .feed(Self.maple) }
        let client = network.client()
        for address in ["file:///etc/passwd", "ftp://\(network.host())/opds", "data:text/plain,feed"] {
            let url = URL(string: address)!
            await #expect(throws: OPDSError.notACatalog) { try await client.feed(at: url, signIn: nil) }
            await #expect(throws: OPDSError.notACatalog) { try await client.image(at: url, signIn: nil) }
            await #expect(throws: OPDSError.notABook) {
                try await client.download(url, signIn: nil, to: FileManager.default.temporaryDirectory.appending(path: "x.epub"))
            }
        }
        #expect(network.requested.isEmpty)
    }

    @Test("a redirect to something that is not a web address is not followed")
    func redirectToAnotherScheme() async {
        let network = StubNetwork { _ in .redirect(URL(string: "file:///etc/passwd")!) }
        // Whether the redirect itself comes back as the answer or the load
        // simply ends is the system's business; what matters is that nothing
        // was read from where it pointed.
        await #expect(throws: (any Error).self) {
            try await network.client(deadline: .seconds(1)).feed(at: network.url(), signIn: nil)
        }
        #expect(network.requested == [network.url().absoluteString])
    }

    @Test("a feed larger than a feed may be is refused part-way")
    func tooLarge() async {
        let network = StubNetwork { _ in .feed("feed: Big\n" + String(repeating: "nav: A | /a\n", count: 5000)) }
        await #expect(throws: OPDSError.tooLarge) {
            try await network.client(feedLimit: 4096).feed(at: network.url(), signIn: nil)
        }
    }

    @Test("what answers and is not a feed is not a catalog; a server's own failure is said as one")
    func notACatalog() async {
        let html = StubNetwork { _ in .respond(headers: ["Content-Type": "text/html"], body: Data("<html/>".utf8)) }
        await #expect(throws: OPDSError.notACatalog) { try await html.client().feed(at: html.url(), signIn: nil) }
        let missing = StubNetwork { _ in .respond(status: 404) }
        await #expect(throws: OPDSError.notACatalog) { try await missing.client().feed(at: missing.url(), signIn: nil) }
        let broken = StubNetwork { _ in .respond(status: 502) }
        await #expect(throws: OPDSError.server(status: 502)) { try await broken.client().feed(at: broken.url(), signIn: nil) }
    }

    // MARK: - Downloading

    private static let zip = Data([0x50, 0x4B, 0x03, 0x04]) + Data("mimetypeapplication/epub+zip".utf8)

    @Test("a book is fetched to the file asked for, with the sign-in its catalog's challenge is owed")
    func download() async throws {
        let network = StubNetwork { _ in
            Self.guarded(.respond(headers: ["Content-Type": "application/epub+zip"], body: Self.zip))
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "opds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Alice.epub")
        try await network.client().download(network.url("/books/alice.epub"), signIn: signIn(network), to: file)
        #expect(try Data(contentsOf: file) == Self.zip)
        #expect(network.credentials == ["reader:maple-street"])
    }

    @Test("a download that is not a ZIP, or not there, leaves no file")
    func downloadRefusals() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "opds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "book.epub")

        let page = StubNetwork { _ in .respond(headers: ["Content-Type": "text/html"], body: Data("<html>Sign in</html>".utf8)) }
        await #expect(throws: OPDSError.notABook) { try await page.client().download(page.url(), signIn: nil, to: file) }
        let missing = StubNetwork { _ in .respond(status: 404, body: Self.zip) }
        await #expect(throws: OPDSError.notABook) { try await missing.client().download(missing.url(), signIn: nil, to: file) }
        let down = StubNetwork { _ in .unreachable }
        await #expect(throws: OPDSError.unreachable) { try await down.client().download(down.url(), signIn: nil, to: file) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("a cancelled download says so, and leaves no file")
    func cancelledDownload() async {
        let network = StubNetwork { _ in .hang }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).epub")
        let client = network.client()
        let task = Task { () -> OPDSError? in
            do throws(OPDSError) {
                try await client.download(network.url(), signIn: nil, to: file)
                return nil
            } catch {
                return error
            }
        }
        try? await Task.sleep(for: .milliseconds(200))
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
