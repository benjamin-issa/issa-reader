import Foundation
import Testing

@testable import IssaEPUB

/// Where a link in a book may lead. `BookLinkTest` in `Android/epub` holds the
/// Kotlin client to the same rows.
@Suite("Where a link in a book leads")
struct BookLinkTests {
    /// A book of three chapters and one file that is not in the reading order.
    static func resolve(_ href: String, from base: String = "OEBPS/text/two.xhtml") -> BookLink? {
        let spine = ["OEBPS/text/one.xhtml", "OEBPS/text/two.xhtml", "OEBPS/text/three é.xhtml"]
        return BookLink.resolve(
            href, relativeTo: base, spineIndex: { spine.firstIndex(of: $0) },
            exists: { spine.contains($0) || $0 == "OEBPS/notes.xhtml" })
    }

    static func web(_ href: String) -> String? {
        guard case let .web(url)? = resolve(href) else { return nil }
        return url.absoluteString
    }

    @Test("a web address is opened as it is written", arguments: [
        ("https://www.example.org/lamps?page=2#top", "https://www.example.org/lamps?page=2#top"),
        ("http://example.org", "http://example.org"),
        ("  HTTPS://Example.ORG/Path ", "https://example.org/Path"),
        ("https://example.org:8443/a", "https://example.org:8443/a"),
        ("https://example.org:/a", "https://example.org/a"),
        ("https://example.org?q=1", "https://example.org?q=1"),
        // Written as an address may not be, and meant all the same.
        ("https://example.org/a b", "https://example.org/a%20b"),
        ("https://example.org/caf\u{E9}", "https://example.org/caf%C3%A9"),
        ("https://example.org/100%", "https://example.org/100%25"),
        ("https://example.org/a%20b", "https://example.org/a%20b"),
        ("https://example.org/#a#b", "https://example.org/#a%23b"),
        ("https://b\u{FC}cher.example/", "https://xn--bcher-kva.example/"),
        ("https://bu\u{308}cher.example/", "https://xn--bcher-kva.example/"),
        ("https://\u{4F8B}\u{3048}.example/", "https://xn--r8jz45g.example/"),
    ])
    func webAddress(_ written: String, _ opened: String) {
        #expect(Self.web(written) == opened)
    }

    @Test("a name before the host is not sent", arguments: [
        ("https://reader:secret@example.org/a", "https://example.org/a"),
        ("https://the-bank.example@elsewhere.example/", "https://elsewhere.example/"),
        ("https://a@b@example.org/", "https://example.org/"),
    ])
    func userInfo(_ written: String, _ opened: String) {
        #expect(Self.web(written) == opened)
    }

    @Test("a web address with no real host is refused", arguments: [
        "http://", "https:///path", "https:example.org", "https://?q", "http://localhost:8001/",
        "http://192.168.1.20/", "http://[::1]/", "http://127.1/", "https://example", "https://example..org/",
        "https://.example.org/", "https://exa mple.org/", "https://example.org\\@elsewhere.example/",
        "https://example.org:99999/", "https://example.org:80a/", "https://exam%70le.org/",
        "https://\(String(repeating: "a", count: 64)).example/",
        // A browser reads each of these as an address on the reader's own
        // network, or their own machine.
        "http://192.168.1.0x1/", "http://127.0.0.0x1:8001/", "http://127.0.0.0X7F/", "http://1.0x/",
        "http://x.localhost:8001/", "http://X.LocalHost/", "http://router.local/",
    ])
    func noRealHost(_ href: String) {
        #expect(Self.resolve(href) == nil)
    }

    @Test("a name that only looks like a number or the reader's own is a name", arguments: [
        "https://0x1.example/", "https://example.0xyz/", "https://localhost.example/", "https://local.example/",
        "https://example.x0/",
    ])
    func realHost(_ href: String) {
        #expect(Self.web(href) == href)
    }

    /// Every link is resolved as its chapter is opened, so what one costs is
    /// what a book can make the reader wait.
    @Test("a host too long to be one is refused before it is spelled out")
    func hostileHost() {
        let long = String(String.UnicodeScalarView((0x4E00 ..< 0x4E00 + 20_000).compactMap(Unicode.Scalar.init)))
        let began = ContinuousClock.now
        for _ in 0 ..< 5 { #expect(Self.resolve("http://\(long).com/") == nil) }
        let took = ContinuousClock.now - began
        #expect(took < .seconds(2), "five links took \(took)")
        // The longest there is room for is still followed.
        #expect(Self.web("https://\(String(repeating: "\u{E9}", count: 50)).example/")?.hasPrefix("https://xn--") == true)
    }

    @Test("an address too long to have been printed is refused")
    func longAddress() {
        let room = BookLink.longestAddress - "https://example.org/".count
        #expect(Self.web("https://example.org/" + String(repeating: "a", count: room)) != nil)
        #expect(Self.resolve("https://example.org/" + String(repeating: "a", count: room + 1)) == nil)
    }

    @Test("mail keeps the address and nothing else", arguments: [
        ("mailto:keeper@example.org", "keeper@example.org"),
        ("mailto:keeper@example.org?subject=Lamps&body=Hello", "keeper@example.org"),
        ("MAILTO:keeper%40example.org", "keeper@example.org"),
        ("mailto:first.last+lamps@Example.org", "first.last+lamps@example.org"),
    ])
    func mail(_ written: String, _ address: String) {
        #expect(Self.resolve(written) == .mail(address))
    }

    @Test("mail to nobody, to several, or with something hidden in it is refused", arguments: [
        "mailto:", "mailto:?subject=x", "mailto:keeper", "mailto:@example.org", "mailto:keeper@localhost",
        "mailto:a@example.org,b@example.org", "mailto:a@example.org%0ABcc:b@example.org",
        "mailto:a%26cc=b@example.org",
    ])
    func badMail(_ href: String) {
        #expect(Self.resolve(href) == nil)
    }

    @Test("every other scheme is refused, and the app's own first", arguments: [
        "issareader:", "issareader://open", "issareader://book/1", "ISSAREADER:x", " issareader:x",
        "javascript:void(0)", "JavaScript:alert(1)", "data:text/html,x", "file:///etc/passwd",
        "tel:5550100", "sms:5550100", "ftp://example.org/x", "intent://x#Intent;end", "content://x/y",
        "blob:x", "about:blank", "x-safari-https://example.org", "kindle:embed:0001", "epub:x",
        "//example.org/x", "", "   ", "#",
    ])
    func refused(_ href: String) {
        #expect(Self.resolve(href) == nil)
    }

    @Test("a link inside the book is a chapter and an id")
    func places() {
        #expect(Self.resolve("one.xhtml") == .place(spineIndex: 0, fragment: nil))
        #expect(Self.resolve("one.xhtml#n1") == .place(spineIndex: 0, fragment: "n1"))
        #expect(Self.resolve("#n1") == .place(spineIndex: 1, fragment: "n1"))
        #expect(Self.resolve("three%20%C3%A9.xhtml#end") == .place(spineIndex: 2, fragment: "end"))
        #expect(Self.resolve("../text/one.xhtml#") == .place(spineIndex: 0, fragment: nil))
    }

    @Test("a file that is not in the reading order is told apart from one that is not there")
    func offSpine() {
        #expect(Self.resolve("../notes.xhtml#x1") == .offSpine(href: "OEBPS/notes.xhtml", fragment: "x1"))
        #expect(Self.resolve("gone.xhtml#x1") == nil)
        // With no id there is no note to show, and no page to turn to either.
        #expect(Self.resolve("../notes.xhtml") == nil)
        // Climbing out of the book finds nothing either.
        #expect(Self.resolve("../../../../etc/passwd") == nil)
        // A path with a colon in it is a scheme nobody allowed.
        #expect(Self.resolve("one:two.xhtml") == nil)
    }

    @Test("an id is looked for as written, and only then decoded")
    func identifiers() {
        #expect(BookLink.identifier(for: "caf%C3%A9") { $0 == "caf\u{E9}" } == "caf\u{E9}")
        #expect(BookLink.identifier(for: "a%20b") { ["a%20b", "a b"].contains($0) } == "a%20b")
        #expect(BookLink.identifier(for: "100%") { $0 == "100" } == nil)
        #expect(BookLink.identifier(for: "gone") { _ in false } == nil)
    }
}
