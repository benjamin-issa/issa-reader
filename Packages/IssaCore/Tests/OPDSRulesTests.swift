import Foundation
import Testing

@testable import IssaCore

@Suite("Reading a catalog's address")
struct OPDSAddressTests {
    private func urls(_ typed: String) -> [String] {
        OPDSAddress.candidates(for: typed).map(\.url.absoluteString)
    }

    /// "Typing https:// is not required."
    @Test("a bare address is tried over HTTPS first, then plain HTTP as a fallback")
    func bareAddress() {
        let candidates = OPDSAddress.candidates(for: "  books.example.org/opds ")
        #expect(candidates.map(\.url.absoluteString) == [
            "https://books.example.org/opds", "http://books.example.org/opds",
        ])
        #expect(candidates.map(\.isFallback) == [false, true])
        // No port is guessed: a catalog is not Storyteller.
        #expect(urls("192.168.1.10:8080") == ["https://192.168.1.10:8080", "http://192.168.1.10:8080"])
    }

    @Test("an address typed with a scheme is the only thing tried")
    func explicitScheme() {
        #expect(urls("http://192.168.1.10:8080/opds") == ["http://192.168.1.10:8080/opds"])
        #expect(urls("HTTPS://Books.Example.org/opds") == ["https://Books.Example.org/opds"])
        #expect(OPDSAddress.candidates(for: "http://192.168.1.10:8080/opds").map(\.isFallback) == [false])
        #expect(OPDSAddress.isExplicitCleartext(" http://192.168.1.10:8080 "))
        #expect(OPDSAddress.isExplicitCleartext("HTTP://host"))
        #expect(!OPDSAddress.isExplicitCleartext("192.168.1.10:8080"))
        #expect(!OPDSAddress.isExplicitCleartext("https://host"))
    }

    @Test("the path and query are kept; a fragment and a typed password are not")
    func whatIsKept() {
        #expect(urls("https://books.example.org/opds/?key=abc#top") == ["https://books.example.org/opds/?key=abc"])
        #expect(urls("https://ben:hunter2@books.example.org/opds") == ["https://books.example.org/opds"])
        #expect(urls("ben:hunter2@books.example.org") == ["https://books.example.org", "http://books.example.org"])
    }

    @Test("opds:// names no transport, and is read as a bare address")
    func opdsScheme() {
        #expect(urls("opds://books.example.org/catalog") == [
            "https://books.example.org/catalog", "http://books.example.org/catalog",
        ])
    }

    @Test("a URL inside a bare address's query is not mistaken for its scheme")
    func schemeInQuery() {
        #expect(urls("books.example.org/opds?next=http://other.example.org") == [
            "https://books.example.org/opds?next=http://other.example.org",
            "http://books.example.org/opds?next=http://other.example.org",
        ])
    }

    @Test("nothing, nonsense and other schemes give nothing to try")
    func refused() {
        for typed in ["", "   ", "http://", "ftp://books.example.org", "file:///etc/passwd"] {
            #expect(urls(typed).isEmpty, "\(typed)")
        }
        // Whatever is typed, what is tried is a web address.
        for typed in ["javascript:alert(1)", "data:text/html,x", "//books.example.org", "a b c", "@", ":"] {
            #expect(OPDSAddress.candidates(for: typed).allSatisfy { $0.url.isWebLink }, "\(typed)")
        }
    }
}

@Suite("A catalog's origin")
struct OPDSOriginTests {
    private func origin(_ text: String) -> OPDSOrigin? { OPDSOrigin(URL(string: text)!) }

    @Test("scheme, host and port together, with the scheme's own port filled in")
    func parts() throws {
        let plain = try #require(origin("http://192.168.1.10:8080/opds"))
        #expect(plain == OPDSOrigin(scheme: "http", host: "192.168.1.10", port: 8080))
        #expect(origin("https://Books.Example.org/a") == origin("https://books.example.org:443/b?c"))
        #expect(origin("http://books.example.org") == OPDSOrigin(scheme: "HTTP", host: "BOOKS.example.org", port: 80))
    }

    /// The whole of the same-origin rule, as a table.
    @Test("another scheme, host or port is somewhere else")
    func contains() throws {
        let home = try #require(origin("https://books.example.org/opds"))
        #expect(home.contains(URL(string: "https://books.example.org/covers/1.jpg")!))
        #expect(home.contains(URL(string: "https://BOOKS.example.org:443/x")!))
        for elsewhere in [
            "http://books.example.org/opds",
            "https://books.example.org:8443/opds",
            "https://cdn.example.org/covers/1.jpg",
            "https://books.example.org.evil.test/opds",
            "https://evil.test/books.example.org",
            "file:///books.example.org",
        ] {
            #expect(!home.contains(URL(string: elsewhere)!), "\(elsewhere)")
        }
        #expect(origin("mailto:someone@example.org") == nil)
    }

    @Test("the address a plain-HTTP sign-in button names")
    func address() throws {
        #expect(origin("http://192.168.1.10:8080/opds?x=1")?.address == "http://192.168.1.10:8080")
        #expect(origin("http://books.example.org:80/opds")?.address == "http://books.example.org")
        #expect(origin("https://books.example.org/opds")?.address == "https://books.example.org")
        #expect(origin("http://[fe80::1]:8080/opds")?.address == "http://[fe80::1]:8080")
        #expect(origin("http://192.168.1.10:8080")?.isEncrypted == false)
        #expect(origin("https://books.example.org")?.isEncrypted == true)
    }
}

@Suite("Building a catalog search")
struct OPDSSearchTests {
    private let base = URL(string: "https://books.example.org/opds/root.xml")!

    private func search(_ template: String, _ query: String) -> String? {
        OPDSSearch.url(template: template, base: base, query: query)?.absoluteString
    }

    @Test("OpenSearch: the words go where {searchTerms} is, encoded")
    func openSearch() {
        #expect(search("https://books.example.org/search?q={searchTerms}", "time machine")
            == "https://books.example.org/search?q=time%20machine")
        #expect(search("https://books.example.org/search/{searchTerms}/", "Brontë & co")
            == "https://books.example.org/search/Bront%C3%AB%20%26%20co/")
    }

    /// The words must not be able to add a parameter, a path or a fragment.
    @Test("reserved characters in the words are all encoded")
    func injection() {
        #expect(search("/search?q={searchTerms}&page=1", "a&page=9#x/../y?z=1+2")
            == "https://books.example.org/search?q=a%26page%3D9%23x%2F..%2Fy%3Fz%3D1%2B2&page=1")
    }

    @Test("optional OpenSearch parameters are left empty, required ones given their defaults")
    func otherParameters() {
        #expect(search("/s?q={searchTerms}&page={startPage?}&n={count?}", "x")
            == "https://books.example.org/s?q=x&page=&n=")
        #expect(search("/s?q={searchTerms}&page={startPage}&n={count}&i={startIndex}&l={language}&e={inputEncoding}", "x")
            == "https://books.example.org/s?q=x&page=1&n=20&i=1&l=%2A&e=UTF-8")
    }

    @Test("OPDS 2.0: a URI template's {?query} becomes the query string")
    func uriTemplate() {
        #expect(search("/opds2/search{?query}", "time machine") == "https://books.example.org/opds2/search?query=time%20machine")
        #expect(search("/opds2/search{?query,title,author}", "wells") == "https://books.example.org/opds2/search?query=wells")
        #expect(search("/opds2/search?lang=en{&query}", "wells") == "https://books.example.org/opds2/search?lang=en&query=wells")
        #expect(search("/opds2/search/{query}", "wells") == "https://books.example.org/opds2/search/wells")
    }

    @Test("a relative template is read against the document it came from")
    func relativeTemplate() {
        #expect(search("search?q={searchTerms}", "x") == "https://books.example.org/opds/search?q=x")
        #expect(search("/opds/search?q={searchTerms}", "  x  ") == "https://books.example.org/opds/search?q=x")
    }

    @Test("a template with nowhere for the words, or that is not a web address, gives no search")
    func refused() {
        #expect(search("/search?q=fixed", "x") == nil)
        #expect(search("/search?page={startPage}", "x") == nil)
        #expect(search("javascript:alert('{searchTerms}')", "x") == nil)
        #expect(search("file:///tmp/{searchTerms}", "x") == nil)
        #expect(OPDSSearch.hasTerms("/s?q={searchTerms}"))
        #expect(OPDSSearch.hasTerms("/s{?query}"))
        #expect(!OPDSSearch.hasTerms("/s?q={unclosed"))
    }
}

@Suite("The format rule")
struct OPDSFormatRuleTests {
    private func link(_ type: String?, _ rel: String) -> OPDSAcquisitionLink {
        OPDSAcquisitionLink(url: URL(string: "https://books.example.org/book")!, type: type, rel: rel)
    }

    @Test("an EPUB, by the plain or the open-access relation, can be downloaded")
    func downloadable() {
        #expect(link("application/epub+zip", OPDSAcquisitionLink.acquisition).isDownloadableEPUB)
        #expect(link("application/epub+zip", OPDSAcquisitionLink.openAccess).isDownloadableEPUB)
        #expect(link("Application/EPUB+ZIP ; charset=binary", OPDSAcquisitionLink.openAccess).isDownloadableEPUB)
    }

    @Test("every other format, and every other way of offering one, cannot")
    func notSupported() {
        for type in [
            "application/pdf", "application/x-mobipocket-ebook", "application/kepub+zip",
            "application/vnd.amazon.ebook", "application/x-cbz", "application/zip", "text/html",
            "application/atom+xml;type=entry;profile=opds-catalog", "application/epub", "", nil,
        ] {
            #expect(!link(type, OPDSAcquisitionLink.openAccess).isDownloadableEPUB, "\(type ?? "no type")")
        }
        for rel in [
            "http://opds-spec.org/acquisition/borrow", "http://opds-spec.org/acquisition/buy",
            "http://opds-spec.org/acquisition/sample", "http://opds-spec.org/acquisition/preview",
            "http://opds-spec.org/acquisition/subscribe", "alternate", "enclosure", "",
        ] {
            #expect(!link("application/epub+zip", rel).isDownloadableEPUB, "\(rel)")
        }
    }

    @Test("an entry is downloaded through its first EPUB link, and a folder through none")
    func entry() {
        let pdf = link("application/pdf", OPDSAcquisitionLink.openAccess)
        let borrowed = link("application/epub+zip", "http://opds-spec.org/acquisition/borrow")
        var epub = link("application/epub+zip", OPDSAcquisitionLink.acquisition)
        epub.url = URL(string: "https://books.example.org/the.epub")!
        let book = OPDSEntry(id: "b", title: "B", content: .publication([pdf, borrowed, epub]))
        #expect(book.download == epub)
        #expect(OPDSEntry(id: "c", title: "C", content: .publication([pdf, borrowed])).download == nil)
        #expect(OPDSEntry(id: "d", title: "D", content: .publication([])).download == nil)
        let folder = OPDSEntry(id: "f", title: "F", content: .navigation(URL(string: "https://books.example.org/f.epub")!))
        #expect(folder.download == nil)
        #expect(!folder.isPublication)
    }
}

@Suite("Catalog text")
struct OPDSTextTests {
    @Test("markup goes, entities are decoded, and paragraphs stay apart")
    func plain() {
        #expect(OPDSText.plain("<p>One &amp; two.</p>\n<p>Three&nbsp;four &#8212; five &#x2014; six.</p>")
            == "One & two.\n\nThree four — five — six.")
        #expect(OPDSText.plain("A<br>B<br/>C") == "A\nB\nC")
        #expect(OPDSText.plain("<ul><li>One</li><li>Two</li></ul>") == "One\nTwo")
        #expect(OPDSText.plain("  plain   text\twith   spaces  ") == "plain text with spaces")
    }

    @Test("what is not a tag or an entity is kept as the text it is")
    func literals() {
        #expect(OPDSText.plain("2 < 3 and 5 > 4") == "2 < 3 and 5 > 4")
        #expect(OPDSText.plain("Tom & Jerry &unknown; &#xZZ; &") == "Tom & Jerry &unknown; &#xZZ; &")
        #expect(OPDSText.plain("an <unclosed tag") == "an <unclosed tag")
    }

    @Test("scripts and styles are dropped with what is in them")
    func scripts() {
        #expect(OPDSText.plain("Before<script>alert('x')</script> after<STYLE>p{}</STYLE>.") == "Before after.")
    }

    @Test("a line has no line breaks, and both are cut to length")
    func limits() {
        #expect(OPDSText.line("Title<br>on two\n\nlines") == "Title on two lines")
        #expect(OPDSText.line(String(repeating: "a", count: 900)).count == OPDSText.lineLimit + 1)
        #expect(OPDSText.plain(String(repeating: "word ", count: 2000), limit: 20) == "word word word word…")
        #expect(OPDSText.plain("") == "")
    }
}

@Suite("What a catalog's 401 asks for")
struct OPDSSignInDemandTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/opds/\(name)", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    @Test("a Basic or Digest challenge asks for a username and password")
    func challenges() {
        for header in [
            "Basic realm=\"Library\"",
            "Digest realm=\"calibre\", nonce=\"abc\", qop=\"auth\"",
            "Negotiate, Basic realm=\"Library, Main Branch\"",
            "digest realm=\"x\",nonce=\"y\"",
        ] {
            #expect(OPDSSignInDemand.read(wwwAuthenticate: header, body: Data())
                == .password(scheme: .challenge, title: nil), "\(header)")
        }
    }

    @Test("a scheme this app cannot answer is an unsupported sign-in")
    func unsupported() {
        for header in ["Bearer realm=\"api\"", "Negotiate", "NTLM", "", nil] {
            #expect(OPDSSignInDemand.read(wwwAuthenticate: header, body: Data("<html>Sign in</html>".utf8))
                == .unsupported, "\(header ?? "no header")")
        }
        // A parameter that merely contains the word is not a challenge.
        #expect(OPDSSignInDemand.read(wwwAuthenticate: "Bearer realm=\"basic\", error=\"digest\"", body: Data())
            == .unsupported)
    }

    @Test("an Authentication Document offering Basic asks for a password, sent unasked")
    func authenticationDocument() throws {
        let basic = try fixture("auth-document-basic")
        #expect(OPDSSignInDemand.read(wwwAuthenticate: nil, body: basic)
            == .password(scheme: .basicHeader, title: "Maple Street Library"))
        // With a challenge as well, the challenge is what is answered.
        #expect(OPDSSignInDemand.read(wwwAuthenticate: "Basic realm=\"x\"", body: basic)
            == .password(scheme: .challenge, title: "Maple Street Library"))
    }

    @Test("an Authentication Document offering only OAuth is an unsupported sign-in")
    func oauthDocument() throws {
        let oauth = try fixture("auth-document-oauth")
        #expect(OPDSSignInDemand.read(wwwAuthenticate: nil, body: oauth) == .unsupported)
        #expect(OPDSSignInDemand.read(wwwAuthenticate: nil, body: Data(#"{"authentication": "none"}"#.utf8)) == .unsupported)
    }

    @Test("the schemes in a header are the words that begin a challenge")
    func schemes() {
        #expect(OPDSSignInDemand.challengeSchemes(in: "Digest realm=\"a\", nonce=\"b\", Basic realm=\"c\"")
            == ["digest", "basic"])
        #expect(OPDSSignInDemand.challengeSchemes(in: "").isEmpty)
    }
}

@Suite("Where a catalog's sign-in goes")
struct OPDSCredentialPolicyTests {
    private let origin = OPDSOrigin(scheme: "https", host: "books.example.org", port: 443)
    private var signIn: OPDSSignIn {
        OPDSSignIn(confirmedFor: origin, username: "reader", password: "maple-street")
    }

    private func challenge(
        _ method: String = NSURLAuthenticationMethodHTTPBasic, scheme: String? = "https",
        host: String = "books.example.org", port: Int = 443, isProxy: Bool = false, failures: Int = 0,
    ) -> OPDSCredentialPolicy.Challenge {
        .init(method: method, scheme: scheme, host: host, port: port, isProxy: isProxy, previousFailures: failures)
    }

    @Test("a Basic or Digest challenge from the catalog's own origin is answered")
    func answered() {
        let expected = OPDSCredentialPolicy.Answer.credential(username: "reader", password: "maple-street")
        #expect(OPDSCredentialPolicy.answer(challenge(), signIn: signIn) == expected)
        #expect(OPDSCredentialPolicy.answer(challenge(NSURLAuthenticationMethodHTTPDigest), signIn: signIn) == expected)
        #expect(OPDSCredentialPolicy.answer(challenge(host: "BOOKS.Example.ORG"), signIn: signIn) == expected)
    }

    /// Nothing is sent before the reader has pressed the button.
    @Test("with no confirmed sign-in, no challenge is answered")
    func unconfirmed() {
        #expect(OPDSCredentialPolicy.answer(challenge(), signIn: nil) == .nothing)
        #expect(OPDSCredentialPolicy.answer(challenge(NSURLAuthenticationMethodHTTPDigest), signIn: nil) == .nothing)
    }

    @Test("a challenge from anywhere but the confirmed origin is not answered")
    func otherOrigins() {
        let elsewhere = [
            challenge(host: "cdn.example.org"),
            challenge(scheme: "http", port: 80),
            challenge(port: 8443),
            challenge(scheme: nil),
            challenge(host: "books.example.org.evil.test"),
            challenge(isProxy: true),
        ]
        for asked in elsewhere {
            #expect(OPDSCredentialPolicy.answer(asked, signIn: signIn) == .nothing, "\(asked)")
        }
    }

    @Test("a refused answer is not repeated")
    func refused() {
        #expect(OPDSCredentialPolicy.answer(challenge(failures: 1), signIn: signIn) == .nothing)
    }

    @Test("other password schemes get nothing; a certificate question is the system's")
    func otherMethods() {
        #expect(OPDSCredentialPolicy.answer(challenge(NSURLAuthenticationMethodNTLM), signIn: signIn) == .nothing)
        #expect(OPDSCredentialPolicy.answer(challenge(NSURLAuthenticationMethodNegotiate), signIn: signIn) == .nothing)
        #expect(OPDSCredentialPolicy.answer(challenge(NSURLAuthenticationMethodServerTrust), signIn: signIn) == .systemDefault)
        #expect(OPDSCredentialPolicy.answer(challenge(NSURLAuthenticationMethodClientCertificate), signIn: nil) == .systemDefault)
    }

    @Test("the Basic header is set unasked only for a catalog that never challenges, at its own origin")
    func header() {
        let unasked = OPDSSignIn(confirmedFor: origin, username: "reader", password: "maple-street", scheme: .basicHeader)
        let home = URL(string: "https://books.example.org/opds/new")!
        // "reader:maple-street"
        #expect(OPDSCredentialPolicy.header(for: home, signIn: unasked) == "Basic cmVhZGVyOm1hcGxlLXN0cmVldA==")
        #expect(OPDSCredentialPolicy.header(for: home, signIn: signIn) == nil, "a challenge is waited for")
        #expect(OPDSCredentialPolicy.header(for: home, signIn: nil) == nil)
        #expect(OPDSCredentialPolicy.header(for: URL(string: "https://cdn.example.org/cover.jpg")!, signIn: unasked) == nil)
        #expect(OPDSCredentialPolicy.header(for: URL(string: "http://books.example.org/opds")!, signIn: unasked) == nil)
    }

    @Test("a redirect is followed with what a fresh request there would carry")
    func redirects() throws {
        let unasked = OPDSSignIn(confirmedFor: origin, username: "reader", password: "maple-street", scheme: .basicHeader)
        var away = URLRequest(url: URL(string: "https://cdn.example.org/opds")!)
        away.setValue("Basic cmVhZGVyOm1hcGxlLXN0cmVldA==", forHTTPHeaderField: "Authorization")
        let followed = try #require(OPDSCredentialPolicy.redirect(away, signIn: unasked))
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil, "another origin gets no header")
        #expect(followed.url == away.url)

        // URLSession drops the header on a redirect, the same origin included.
        let within = URLRequest(url: URL(string: "https://books.example.org/opds/")!)
        #expect(OPDSCredentialPolicy.redirect(within, signIn: unasked)?.value(forHTTPHeaderField: "Authorization")
            == "Basic cmVhZGVyOm1hcGxlLXN0cmVldA==")
        #expect(OPDSCredentialPolicy.redirect(within, signIn: signIn)?.value(forHTTPHeaderField: "Authorization") == nil)

        #expect(OPDSCredentialPolicy.redirect(URLRequest(url: URL(string: "file:///etc/passwd")!), signIn: nil) == nil)
        #expect(OPDSCredentialPolicy.redirect(URLRequest(url: URL(string: "itms-apps://example")!), signIn: signIn) == nil)
    }
}
