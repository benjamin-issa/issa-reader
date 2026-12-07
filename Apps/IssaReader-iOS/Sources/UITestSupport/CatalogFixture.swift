#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore

/// Catalogs for the UI tests and the layout sweep, without a network.
///
/// `-IssaUITestFixtureCatalogs <which>` gives the app a local library of the
/// launch's own — its books, its catalog list, its passwords in memory, all
/// under the app's `tmp/` and emptied as the app starts — and a catalog
/// client whose every request is answered by `CatalogFixtureServer` below,
/// never the network. `<which>` says what is on the list to begin with:
/// `none`, `one` (an open catalog over HTTPS), `two` (that, and one on plain
/// HTTP that asks for a sign-in) or `three` (those, and one over HTTPS that
/// asks for a sign-in: a first, a middle and a last row).
///
/// A library of its own, not the app's: what one test adds or removes must
/// not be what the next one finds, and "Add your books" is only shown to a
/// reader with nothing here.
///
/// Excluded from Release with the rest of this directory (`project.yml`), and
/// the argument contains `UITestFixture`'s marker, so `scripts/release.sh`'s
/// binary grep fails a release that carried any of it.
enum CatalogFixture {
    static let argument = "-IssaUITestFixtureCatalogs"

    static let openCatalog = URL(string: "https://catalog.issa-fixture.test/opds")!
    /// The design's own example of a catalog on a home network.
    static let homeCatalog = URL(string: "http://192.168.1.10:8080/opds")!
    static let membersCatalog = URL(string: "https://signin.issa-fixture.test/opds")!
    static let username = "reader"
    static let password = "maple-street"

    /// The launch's own library, or nil on an ordinary launch.
    @MainActor
    static func libraryIfRequested(
        arguments: [String] = ProcessInfo.processInfo.arguments,
    ) -> LocalLibrary? {
        guard let flag = arguments.firstIndex(of: argument) else { return nil }
        let which = arguments.indices.contains(flag + 1) ? arguments[flag + 1] : "none"
        let base = FileManager.default.temporaryDirectory
            .appending(path: "UITestCatalogs", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: base)

        let store = CatalogStore(
            directory: base.appending(path: "Catalogs", directoryHint: .isDirectory),
            secrets: CatalogLibrary.MemorySecrets())
        let planted = ["one": 1, "two": 2, "three": 3][which] ?? 0
        if planted >= 1 {
            store.add(OPDSCatalog(name: "Maple Street Library", url: openCatalog))
        }
        if planted >= 2 {
            store.add(
                OPDSCatalog(
                    name: "Home Shelf", url: homeCatalog, needsSignIn: true, username: username,
                    signInScheme: .challenge),
                password: password)
        }
        if planted >= 3 {
            store.add(
                OPDSCatalog(
                    name: "Members' Reading Room", url: membersCatalog, needsSignIn: true, username: username,
                    signInScheme: .challenge),
                password: password)
        }
        let catalogs = CatalogLibrary(
            store: store, protocolClasses: [CatalogFixtureServer.self],
            scratch: base.appending(path: "Downloads", directoryHint: .isDirectory))
        return LocalLibrary(
            root: base.appending(path: "Local", directoryHint: .isDirectory),
            storeDirectory: base.appending(path: "Store", directoryHint: .isDirectory),
            catalogs: catalogs)
    }
}

/// Three catalogs that are not there, and one address that is not a catalog.
///
/// - `https://catalog.issa-fixture.test/opds`: open. Folders, a page of books
///   of every kind the format rule sorts, a second page, and search.
/// - `https://signin.issa-fixture.test/opds`: the same, behind a Basic
///   challenge.
/// - `http://192.168.1.10:8080/opds`: the same again, behind a Basic
///   challenge, over plain HTTP. Nothing answers HTTPS there, as on a home
///   network.
/// - `https://notcatalog.issa-fixture.test`: a web page.
///
/// Anything else is refused, as a host that is not there is. The one book
/// that downloads is the EPUB `scripts/layout-sweep.sh` plants in the app's
/// `tmp/` as `local-import.epub`; with none planted the download is a 404.
/// Covers are 404 on purpose, as the Storyteller fixture's are: every row
/// then draws its placeholder, and two runs produce the same pixels.
final class CatalogFixtureServer: URLProtocol, @unchecked Sendable {
    private enum Reply {
        case respond(Int, type: String, body: Data)
        case unreachable
        case challenge
    }

    private var challengeSender: FixtureChallengeSender?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        perform(reply(isSignedIn: false))
    }

    // MARK: - Routing

    private func reply(isSignedIn: Bool) -> Reply {
        guard let url = request.url, let host = url.host() else { return .unreachable }
        let isHome = host == "192.168.1.10" && url.port == 8080
        switch (url.scheme, host) {
        case ("https", "catalog.issa-fixture.test"):
            return page(url, catalog: "Maple Street Library")
        case ("https", "signin.issa-fixture.test"):
            return isSignedIn ? page(url, catalog: "Members' Reading Room") : .challenge
        case ("http", _) where isHome:
            return isSignedIn ? page(url, catalog: "Home Shelf") : .challenge
        case ("https", "notcatalog.issa-fixture.test"):
            return .respond(200, type: "text/html", body: Data("<html><body>Hello</body></html>".utf8))
        default:
            return .unreachable
        }
    }

    private func page(_ url: URL, catalog: String) -> Reply {
        let atom = "application/atom+xml;profile=opds-catalog"
        switch url.path {
        case "/opds", "/opds/":
            return .respond(200, type: atom, body: Data(Self.root(catalog).utf8))
        case "/opds/all":
            return .respond(200, type: atom, body: Data(Self.books("All Books", Self.shelf, next: "/opds/more").utf8))
        case "/opds/more":
            return .respond(200, type: atom, body: Data(Self.books("All Books", Self.secondShelf, next: nil).utf8))
        case "/opds/search":
            let words = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "q" }?.value?.lowercased() ?? ""
            let found = (Self.shelf + Self.secondShelf).filter { $0.title.lowercased().contains(words) }
            return .respond(200, type: atom, body: Data(Self.books("Results", found, next: nil).utf8))
        case "/opds/books/patient-record.epub":
            let planted = FileManager.default.temporaryDirectory.appending(path: "local-import.epub")
            guard let data = try? Data(contentsOf: planted) else { break }
            return .respond(200, type: "application/epub+zip", body: data)
        default:
            break
        }
        return .respond(404, type: "text/plain", body: Data("Not in this catalog.".utf8))
    }

    private func perform(_ reply: Reply) {
        guard let url = request.url else { return }
        switch reply {
        case let .respond(status, type, body):
            var headers = ["Content-Type": type, "Content-Length": String(body.count)]
            if status == 401 { headers["WWW-Authenticate"] = "Basic realm=\"Fixture\"" }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
            client?.urlProtocolDidFinishLoading(self)
        case .unreachable:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        case .challenge:
            let space = URLProtectionSpace(
                host: url.host() ?? "", port: url.port ?? (url.scheme == "https" ? 443 : 80),
                protocol: url.scheme, realm: "Fixture", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            let me = WeakBox(object: self)
            let sender = FixtureChallengeSender(
                answer: { me.object?.answered($0) },
                refuse: {
                    guard let stub = me.object else { return }
                    stub.client?.urlProtocol(stub, didFailWithError: URLError(.userCancelledAuthentication))
                })
            // Held for as long as the request is: the challenge may not hold it.
            challengeSender = sender
            client?.urlProtocol(self, didReceive: URLAuthenticationChallenge(
                protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
                failureResponse: nil, error: nil, sender: sender))
        }
    }

    /// What came back for the challenge: the right credential signs in, and
    /// anything else, nothing included, is the 401.
    private func answered(_ credential: URLCredential?) {
        if credential?.user == CatalogFixture.username, credential?.password == CatalogFixture.password {
            perform(reply(isSignedIn: true))
        } else {
            perform(.respond(401, type: "text/plain", body: Data("Sign in.".utf8)))
        }
    }

    // MARK: - The catalog

    private struct Book {
        let id: String
        let title: String
        let author: String
        let summary: String
        /// `rel|type|href`, as the feed is to offer it.
        let offer: String
    }

    /// The book that downloads is the second that offers to, so a flow test
    /// can press a row other than the first and see which book arrived.
    private static let shelf = [
        Book(id: "alice", title: "Alice's Adventures in Wonderland", author: "Lewis Carroll",
             summary: "Alice follows a white rabbit down a hole and into Wonderland.",
             offer: "http://opds-spec.org/acquisition|application/epub+zip|books/alice.epub"),
        Book(id: "patient-record", title: "The Patient Record of the Days", author: "A. Fixture",
             summary: "An invented read-along, short enough to download in a test.",
             offer: "http://opds-spec.org/acquisition/open-access|application/epub+zip|books/patient-record.epub"),
        Book(id: "dracula", title: "Dracula", author: "Bram Stoker",
             summary: "Jonathan Harker's journal, and what came of his visit to Transylvania.",
             offer: "http://opds-spec.org/acquisition/open-access|application/pdf|books/dracula.pdf"),
        Book(id: "peter-and-wendy", title: "Peter and Wendy", author: "J. M. Barrie",
             summary: "The boy who would not grow up.",
             offer: "http://opds-spec.org/acquisition/borrow|application/epub+zip|borrow/peter-and-wendy"),
    ]

    private static let secondShelf = [
        Book(id: "time-machine", title: "The Time Machine", author: "H. G. Wells",
             summary: "A Victorian inventor travels to the year 802,701.",
             offer: "http://opds-spec.org/acquisition|application/epub+zip|books/time-machine.epub"),
        Book(id: "frankenstein", title: "Frankenstein; or, The Modern Prometheus", author: "Mary Shelley",
             summary: "A young scientist makes a creature, and abandons it.",
             offer: "http://opds-spec.org/acquisition|application/x-mobipocket-ebook|books/frankenstein.mobi"),
    ]

    private static func root(_ title: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <id>urn:fixture:root</id>
          <title>\(title)</title>
          <link rel="search" href="/opds/search?q={searchTerms}" type="application/atom+xml"/>
          <entry>
            <id>urn:fixture:all</id>
            <title>All Books</title>
            <content type="text">Every book in the library, by title.</content>
            <link rel="subsection" href="/opds/all" type="application/atom+xml;profile=opds-catalog;kind=acquisition"/>
          </entry>
          <entry>
            <id>urn:fixture:more</id>
            <title>New Arrivals</title>
            <content type="text">Added this month.</content>
            <link rel="subsection" href="/opds/more" type="application/atom+xml;profile=opds-catalog;kind=acquisition"/>
          </entry>
        </feed>
        """
    }

    private static func books(_ title: String, _ books: [Book], next: String?) -> String {
        let entries = books.map { book -> String in
            let offer = book.offer.split(separator: "|").map(String.init)
            return """
              <entry>
                <id>urn:fixture:book:\(book.id)</id>
                <title>\(book.title)</title>
                <author><name>\(book.author)</name></author>
                <summary>\(book.summary)</summary>
                <link rel="\(offer[0])" type="\(offer[1])" href="/opds/\(offer[2])"/>
              </entry>
            """
        }.joined(separator: "\n")
        let more = next.map { "<link rel=\"next\" href=\"\($0)\" type=\"application/atom+xml\"/>" } ?? ""
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <id>urn:fixture:\(title)</id>
          <title>\(title)</title>
          <link rel="search" href="/opds/search?q={searchTerms}" type="application/atom+xml"/>
          \(more)
        \(entries)
        </feed>
        """
    }
}

/// A protocol instance, handed to a `@Sendable` closure. `URLProtocol` is
/// declared never to be `Sendable`, and a subclass cannot say otherwise; the
/// loading system calls it from one thread at a time all the same.
private struct WeakBox<Object: AnyObject>: @unchecked Sendable {
    weak var object: Object?
}

/// Where a challenge's answer comes back to.
///
/// An object of its own, not the protocol: `URLAuthenticationChallengeSender`
/// is `Sendable`, and `URLProtocol` is declared never to be.
private final class FixtureChallengeSender: NSObject, URLAuthenticationChallengeSender, @unchecked Sendable {
    private let answer: @Sendable (URLCredential?) -> Void
    private let refuse: @Sendable () -> Void

    init(answer: @escaping @Sendable (URLCredential?) -> Void, refuse: @escaping @Sendable () -> Void) {
        self.answer = answer
        self.refuse = refuse
    }

    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) { answer(credential) }
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) { answer(nil) }
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) { answer(nil) }
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) { answer(nil) }
    func cancel(_ challenge: URLAuthenticationChallenge) { refuse() }
}
#endif
