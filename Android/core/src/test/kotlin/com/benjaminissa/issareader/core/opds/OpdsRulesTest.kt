package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.networking.isWebLink
import com.benjaminissa.issareader.core.opds.OpdsCatalog.SignInScheme
import com.benjaminissa.issareader.core.opds.OpdsCredentialPolicy.Answer
import com.benjaminissa.issareader.core.opds.OpdsCredentialPolicy.Challenge
import com.benjaminissa.issareader.testing.Fixtures
import okhttp3.Request
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI

// Ported from `OPDSRulesTests.swift`, suite for suite.

/** Reading a catalog's address. */
class OpdsAddressTest {
    private fun urls(typed: String): List<String> = OpdsAddress.candidates(typed).map { it.url.toString() }

    /** "Typing https:// is not required." */
    @Test
    fun `a bare address is tried over HTTPS first, then plain HTTP as a fallback`() {
        val candidates = OpdsAddress.candidates("  books.example.org/opds ")
        assertEquals(
            listOf("https://books.example.org/opds", "http://books.example.org/opds"),
            candidates.map { it.url.toString() },
        )
        assertEquals(listOf(false, true), candidates.map { it.isFallback })
        // No port is guessed: a catalog is not Storyteller.
        assertEquals(listOf("https://192.168.1.10:8080", "http://192.168.1.10:8080"), urls("192.168.1.10:8080"))
    }

    @Test
    fun `an address typed with a scheme is the only thing tried`() {
        assertEquals(listOf("http://192.168.1.10:8080/opds"), urls("http://192.168.1.10:8080/opds"))
        assertEquals(listOf("https://Books.Example.org/opds"), urls("HTTPS://Books.Example.org/opds"))
        assertEquals(listOf(false), OpdsAddress.candidates("http://192.168.1.10:8080/opds").map { it.isFallback })
        assertTrue(OpdsAddress.isExplicitCleartext(" http://192.168.1.10:8080 "))
        assertTrue(OpdsAddress.isExplicitCleartext("HTTP://host"))
        assertFalse(OpdsAddress.isExplicitCleartext("192.168.1.10:8080"))
        assertFalse(OpdsAddress.isExplicitCleartext("https://host"))
    }

    @Test
    fun `the path and query are kept, a fragment and a typed password are not`() {
        assertEquals(listOf("https://books.example.org/opds/?key=abc"), urls("https://books.example.org/opds/?key=abc#top"))
        assertEquals(listOf("https://books.example.org/opds"), urls("https://ben:hunter2@books.example.org/opds"))
        assertEquals(listOf("https://books.example.org", "http://books.example.org"), urls("ben:hunter2@books.example.org"))
    }

    @Test
    fun `opds names no transport, and is read as a bare address`() {
        assertEquals(
            listOf("https://books.example.org/catalog", "http://books.example.org/catalog"),
            urls("opds://books.example.org/catalog"),
        )
    }

    @Test
    fun `a URL inside a bare address's query is not mistaken for its scheme`() {
        assertEquals(
            listOf(
                "https://books.example.org/opds?next=http://other.example.org",
                "http://books.example.org/opds?next=http://other.example.org",
            ),
            urls("books.example.org/opds?next=http://other.example.org"),
        )
    }

    @Test
    fun `nothing, nonsense and other schemes give nothing to try`() {
        for (typed in listOf("", "   ", "http://", "ftp://books.example.org", "file:///etc/passwd")) {
            assertTrue(typed, urls(typed).isEmpty())
        }
        // Whatever is typed, what is tried is a web address.
        for (typed in listOf("javascript:alert(1)", "data:text/html,x", "//books.example.org", "a b c", "@", ":")) {
            assertTrue(typed, OpdsAddress.candidates(typed).all { it.url.isWebLink })
        }
    }

    // Android's own: Foundation resolves a feed's links for the Swift client.

    /** RFC 3986 §5.4's examples, which `URI.resolve` gets wrong for a query alone. */
    @Test
    fun `a feed's link is read against the page it stands on`() {
        val base = URI("http://a/b/c/d;p?q")
        val expected = mapOf(
            "g" to "http://a/b/c/g", "./g" to "http://a/b/c/g", "g/" to "http://a/b/c/g/", "/g" to "http://a/g",
            "//g" to "http://g", "?y" to "http://a/b/c/d;p?y", "g?y" to "http://a/b/c/g?y",
            "#s" to "http://a/b/c/d;p?q#s", "g#s" to "http://a/b/c/g#s", ";x" to "http://a/b/c/;x",
            "." to "http://a/b/c/", ".." to "http://a/b/", "../g" to "http://a/b/g", "../.." to "http://a/",
            "../../g" to "http://a/g", "../../../g" to "http://a/g", "/./g" to "http://a/g", "g/../h" to "http://a/b/c/h",
            "https://other.example.org/x" to "https://other.example.org/x",
        )
        for ((reference, resolved) in expected) {
            assertEquals(reference, resolved, OpdsAddress.resolve(reference, base)?.toString())
        }
        assertNull(OpdsAddress.resolve("", base))
    }

    @Test
    fun `what an address cannot carry as it is goes percent-encoded`() {
        val base = URI("https://books.example.org/opds/")
        assertEquals(
            "https://books.example.org/opds/My%20Book%20%C3%A9.epub",
            OpdsAddress.resolve("My Book é.epub", base)?.toString(),
        )
        assertEquals("https://books.example.org/a%20b?q=1%7C2", OpdsAddress.resolve("/a%20b?q=1|2", base)?.toString())
        assertEquals("https://books.example.org/100%25", OpdsAddress.resolve("/100%", base)?.toString())
    }
}

/** A catalog's origin. */
class OpdsOriginTest {
    private fun origin(text: String): OpdsOrigin? = OpdsOrigin.of(URI(text))

    @Test
    fun `scheme, host and port together, with the scheme's own port filled in`() {
        assertEquals(OpdsOrigin("http", "192.168.1.10", 8080), origin("http://192.168.1.10:8080/opds"))
        assertEquals(origin("https://books.example.org:443/b?c"), origin("https://Books.Example.org/a"))
        assertEquals(OpdsOrigin("HTTP", "BOOKS.example.org", 80), origin("http://books.example.org"))
    }

    /** The whole of the same-origin rule, as a table. */
    @Test
    fun `another scheme, host or port is somewhere else`() {
        val home = origin("https://books.example.org/opds")!!
        assertTrue(home.contains(URI("https://books.example.org/covers/1.jpg")))
        assertTrue(home.contains(URI("https://BOOKS.example.org:443/x")))
        val elsewhere = listOf(
            "http://books.example.org/opds",
            "https://books.example.org:8443/opds",
            "https://cdn.example.org/covers/1.jpg",
            "https://books.example.org.evil.test/opds",
            "https://evil.test/books.example.org",
            "file:///books.example.org",
        )
        for (address in elsewhere) assertFalse(address, home.contains(URI(address)))
        assertNull(origin("mailto:someone@example.org"))
    }

    @Test
    fun `the address a plain-HTTP sign-in button names`() {
        assertEquals("http://192.168.1.10:8080", origin("http://192.168.1.10:8080/opds?x=1")?.address)
        assertEquals("http://books.example.org", origin("http://books.example.org:80/opds")?.address)
        assertEquals("https://books.example.org", origin("https://books.example.org/opds")?.address)
        assertEquals("http://[fe80::1]:8080", origin("http://[fe80::1]:8080/opds")?.address)
        assertEquals(false, origin("http://192.168.1.10:8080")?.isEncrypted)
        assertEquals(true, origin("https://books.example.org")?.isEncrypted)
    }
}

/** Building a catalog search. */
class OpdsSearchTest {
    private val base = URI("https://books.example.org/opds/root.xml")

    private fun search(template: String, query: String): String? = OpdsSearch.url(template, base, query)?.toString()

    @Test
    fun `OpenSearch - the words go where searchTerms is, encoded`() {
        assertEquals(
            "https://books.example.org/search?q=time%20machine",
            search("https://books.example.org/search?q={searchTerms}", "time machine"),
        )
        assertEquals(
            "https://books.example.org/search/Bront%C3%AB%20%26%20co/",
            search("https://books.example.org/search/{searchTerms}/", "Brontë & co"),
        )
    }

    /** The words must not be able to add a parameter, a path or a fragment. */
    @Test
    fun `reserved characters in the words are all encoded`() {
        assertEquals(
            "https://books.example.org/search?q=a%26page%3D9%23x%2F..%2Fy%3Fz%3D1%2B2&page=1",
            search("/search?q={searchTerms}&page=1", "a&page=9#x/../y?z=1+2"),
        )
    }

    @Test
    fun `optional OpenSearch parameters are left empty, required ones given their defaults`() {
        assertEquals("https://books.example.org/s?q=x&page=&n=", search("/s?q={searchTerms}&page={startPage?}&n={count?}", "x"))
        assertEquals(
            "https://books.example.org/s?q=x&page=1&n=20&i=1&l=%2A&e=UTF-8",
            search("/s?q={searchTerms}&page={startPage}&n={count}&i={startIndex}&l={language}&e={inputEncoding}", "x"),
        )
    }

    @Test
    fun `OPDS 2 - a URI template's query expression becomes the query string`() {
        assertEquals("https://books.example.org/opds2/search?query=time%20machine", search("/opds2/search{?query}", "time machine"))
        assertEquals("https://books.example.org/opds2/search?query=wells", search("/opds2/search{?query,title,author}", "wells"))
        assertEquals("https://books.example.org/opds2/search?lang=en&query=wells", search("/opds2/search?lang=en{&query}", "wells"))
        assertEquals("https://books.example.org/opds2/search/wells", search("/opds2/search/{query}", "wells"))
    }

    @Test
    fun `a relative template is read against the document it came from`() {
        assertEquals("https://books.example.org/opds/search?q=x", search("search?q={searchTerms}", "x"))
        assertEquals("https://books.example.org/opds/search?q=x", search("/opds/search?q={searchTerms}", "  x  "))
    }

    @Test
    fun `a template with nowhere for the words, or that is not a web address, gives no search`() {
        assertNull(search("/search?q=fixed", "x"))
        assertNull(search("/search?page={startPage}", "x"))
        assertNull(search("javascript:alert('{searchTerms}')", "x"))
        assertNull(search("file:///tmp/{searchTerms}", "x"))
        assertTrue(OpdsSearch.hasTerms("/s?q={searchTerms}"))
        assertTrue(OpdsSearch.hasTerms("/s{?query}"))
        assertFalse(OpdsSearch.hasTerms("/s?q={unclosed"))
    }
}

/** The format rule. */
class OpdsFormatRuleTest {
    private fun link(type: String?, rel: String, url: String = "https://books.example.org/book"): OpdsAcquisitionLink =
        OpdsAcquisitionLink(URI(url), type, rel)

    @Test
    fun `an EPUB, by the plain or the open-access relation, can be downloaded`() {
        assertTrue(link("application/epub+zip", OpdsAcquisitionLink.ACQUISITION).isDownloadableEpub)
        assertTrue(link("application/epub+zip", OpdsAcquisitionLink.OPEN_ACCESS).isDownloadableEpub)
        assertTrue(link("Application/EPUB+ZIP ; charset=binary", OpdsAcquisitionLink.OPEN_ACCESS).isDownloadableEpub)
    }

    @Test
    fun `every other format, and every other way of offering one, cannot`() {
        val types = listOf(
            "application/pdf", "application/x-mobipocket-ebook", "application/kepub+zip",
            "application/vnd.amazon.ebook", "application/x-cbz", "application/zip", "text/html",
            "application/atom+xml;type=entry;profile=opds-catalog", "application/epub", "", null,
        )
        for (type in types) {
            assertFalse(type ?: "no type", link(type, OpdsAcquisitionLink.OPEN_ACCESS).isDownloadableEpub)
        }
        val relations = listOf(
            "http://opds-spec.org/acquisition/borrow", "http://opds-spec.org/acquisition/buy",
            "http://opds-spec.org/acquisition/sample", "http://opds-spec.org/acquisition/preview",
            "http://opds-spec.org/acquisition/subscribe", "alternate", "enclosure", "",
        )
        for (rel in relations) assertFalse(rel, link("application/epub+zip", rel).isDownloadableEpub)
    }

    @Test
    fun `an entry is downloaded through its first EPUB link, and a folder through none`() {
        val pdf = link("application/pdf", OpdsAcquisitionLink.OPEN_ACCESS)
        val borrowed = link("application/epub+zip", "http://opds-spec.org/acquisition/borrow")
        val epub = link("application/epub+zip", OpdsAcquisitionLink.ACQUISITION, url = "https://books.example.org/the.epub")
        val book = OpdsEntry(id = "b", title = "B", content = OpdsEntry.Content.Publication(listOf(pdf, borrowed, epub)))
        assertEquals(epub, book.download)
        assertNull(OpdsEntry(id = "c", title = "C", content = OpdsEntry.Content.Publication(listOf(pdf, borrowed))).download)
        assertNull(OpdsEntry(id = "d", title = "D", content = OpdsEntry.Content.Publication(emptyList())).download)
        val folder = OpdsEntry(
            id = "f", title = "F", content = OpdsEntry.Content.Navigation(URI("https://books.example.org/f.epub")),
        )
        assertNull(folder.download)
        assertFalse(folder.isPublication)
    }
}

/** Catalog text. */
class OpdsTextTest {
    @Test
    fun `markup goes, entities are decoded, and paragraphs stay apart`() {
        assertEquals(
            "One & two.\n\nThree four — five — six.",
            OpdsText.plain("<p>One &amp; two.</p>\n<p>Three&nbsp;four &#8212; five &#x2014; six.</p>"),
        )
        assertEquals("A\nB\nC", OpdsText.plain("A<br>B<br/>C"))
        assertEquals("One\nTwo", OpdsText.plain("<ul><li>One</li><li>Two</li></ul>"))
        assertEquals("plain text with spaces", OpdsText.plain("  plain   text\twith   spaces  "))
    }

    @Test
    fun `what is not a tag or an entity is kept as the text it is`() {
        assertEquals("2 < 3 and 5 > 4", OpdsText.plain("2 < 3 and 5 > 4"))
        assertEquals("Tom & Jerry &unknown; &#xZZ; &", OpdsText.plain("Tom & Jerry &unknown; &#xZZ; &"))
        assertEquals("an <unclosed tag", OpdsText.plain("an <unclosed tag"))
    }

    @Test
    fun `scripts and styles are dropped with what is in them`() {
        assertEquals("Before after.", OpdsText.plain("Before<script>alert('x')</script> after<STYLE>p{}</STYLE>."))
    }

    @Test
    fun `a line has no line breaks, and both are cut to length`() {
        assertEquals("Title on two lines", OpdsText.line("Title<br>on two\n\nlines"))
        assertEquals(OpdsText.LINE_LIMIT + 1, OpdsText.line("a".repeat(900)).length)
        assertEquals("word word word word…", OpdsText.plain("word ".repeat(2000), limit = 20))
        assertEquals("", OpdsText.plain(""))
    }

    // Android's own: Swift counts and cuts by `Character`, which a Kotlin
    // string's units are not.

    @Test
    fun `a cut never lands inside a character, and a Windows line break is one break`() {
        // Each family is one character to a reader, and eleven UTF-16 units.
        val family = "\uD83D\uDC68\u200D\uD83D\uDC69\u200D\uD83D\uDC67\u200D\uD83D\uDC66"
        assertEquals(family.repeat(3) + "…", OpdsText.plain(family.repeat(5), limit = 3))
        assertEquals(family.repeat(3), OpdsText.plain(family.repeat(3), limit = 3))
        assertEquals("One\nTwo", OpdsText.plain("One\r\nTwo"))
        assertEquals("One Two", OpdsText.line("One\r\nTwo"))
    }
}

/** What a catalog's 401 asks for. */
class OpdsSignInDemandTest {
    private fun fixture(name: String): ByteArray = Fixtures.core("opds/$name.json").readBytes()

    @Test
    fun `a Basic or Digest challenge asks for a username and password`() {
        val headers = listOf(
            "Basic realm=\"Library\"",
            "Digest realm=\"calibre\", nonce=\"abc\", qop=\"auth\"",
            "Negotiate, Basic realm=\"Library, Main Branch\"",
            "digest realm=\"x\",nonce=\"y\"",
        )
        for (header in headers) {
            assertEquals(
                header, OpdsSignInDemand.Password(SignInScheme.CHALLENGE, null),
                OpdsSignInDemand.read(header, ByteArray(0)),
            )
        }
    }

    @Test
    fun `a scheme this app cannot answer is an unsupported sign-in`() {
        for (header in listOf("Bearer realm=\"api\"", "Negotiate", "NTLM", "", null)) {
            assertEquals(
                header ?: "no header", OpdsSignInDemand.Unsupported,
                OpdsSignInDemand.read(header, "<html>Sign in</html>".encodeToByteArray()),
            )
        }
        // A parameter that merely contains the word is not a challenge.
        assertEquals(
            OpdsSignInDemand.Unsupported,
            OpdsSignInDemand.read("Bearer realm=\"basic\", error=\"digest\"", ByteArray(0)),
        )
    }

    @Test
    fun `an Authentication Document offering Basic asks for a password, sent unasked`() {
        val basic = fixture("auth-document-basic")
        assertEquals(
            OpdsSignInDemand.Password(SignInScheme.BASIC_HEADER, "Maple Street Library"),
            OpdsSignInDemand.read(null, basic),
        )
        // With a challenge as well, the challenge is what is answered.
        assertEquals(
            OpdsSignInDemand.Password(SignInScheme.CHALLENGE, "Maple Street Library"),
            OpdsSignInDemand.read("Basic realm=\"x\"", basic),
        )
    }

    @Test
    fun `an Authentication Document offering only OAuth is an unsupported sign-in`() {
        assertEquals(OpdsSignInDemand.Unsupported, OpdsSignInDemand.read(null, fixture("auth-document-oauth")))
        assertEquals(
            OpdsSignInDemand.Unsupported,
            OpdsSignInDemand.read(null, """{"authentication": "none"}""".encodeToByteArray()),
        )
    }

    @Test
    fun `the schemes in a header are the words that begin a challenge`() {
        assertEquals(
            setOf("digest", "basic"),
            OpdsSignInDemand.challengeSchemes("Digest realm=\"a\", nonce=\"b\", Basic realm=\"c\""),
        )
        assertTrue(OpdsSignInDemand.challengeSchemes("").isEmpty())
    }
}

/** Where a catalog's sign-in goes. */
class OpdsCredentialPolicyTest {
    private val origin = OpdsOrigin("https", "books.example.org", 443)
    private val signIn = OpdsSignIn(confirmedFor = origin, username = "reader", password = "maple-street")
    private val unasked = OpdsSignIn(
        confirmedFor = origin, username = "reader", password = "maple-street", scheme = SignInScheme.BASIC_HEADER,
    )

    private fun challenge(
        method: String = OpdsCredentialPolicy.BASIC, scheme: String? = "https", host: String = "books.example.org",
        port: Int = 443, isProxy: Boolean = false, failures: Int = 0,
    ) = Challenge(method, scheme, host, port, isProxy, failures)

    @Test
    fun `a Basic or Digest challenge from the catalog's own origin is answered`() {
        val expected = Answer.Credential("reader", "maple-street")
        assertEquals(expected, OpdsCredentialPolicy.answer(challenge(), signIn))
        assertEquals(expected, OpdsCredentialPolicy.answer(challenge(OpdsCredentialPolicy.DIGEST), signIn))
        assertEquals(expected, OpdsCredentialPolicy.answer(challenge(host = "BOOKS.Example.ORG"), signIn))
    }

    /** Nothing is sent before the reader has pressed the button. */
    @Test
    fun `with no confirmed sign-in, no challenge is answered`() {
        assertEquals(Answer.Nothing, OpdsCredentialPolicy.answer(challenge(), null))
        assertEquals(Answer.Nothing, OpdsCredentialPolicy.answer(challenge(OpdsCredentialPolicy.DIGEST), null))
    }

    @Test
    fun `a challenge from anywhere but the confirmed origin is not answered`() {
        val elsewhere = listOf(
            challenge(host = "cdn.example.org"),
            challenge(scheme = "http", port = 80),
            challenge(port = 8443),
            challenge(scheme = null),
            challenge(host = "books.example.org.evil.test"),
            challenge(isProxy = true),
        )
        for (asked in elsewhere) assertEquals(asked.toString(), Answer.Nothing, OpdsCredentialPolicy.answer(asked, signIn))
    }

    @Test
    fun `a refused answer is not repeated`() {
        assertEquals(Answer.Nothing, OpdsCredentialPolicy.answer(challenge(failures = 1), signIn))
    }

    /**
     * Swift's test also holds that a certificate question is left to the
     * system. OkHttp never puts one to the client as a challenge, so there is
     * no such answer here to hold.
     */
    @Test
    fun `other password schemes get nothing`() {
        for (method in listOf("ntlm", "negotiate", "bearer", "", "Basic")) {
            assertEquals(method, Answer.Nothing, OpdsCredentialPolicy.answer(challenge(method), signIn))
        }
    }

    @Test
    fun `the Basic header is set unasked only for a catalog that never challenges, at its own origin`() {
        val home = URI("https://books.example.org/opds/new")
        // "reader:maple-street"
        assertEquals("Basic cmVhZGVyOm1hcGxlLXN0cmVldA==", OpdsCredentialPolicy.header(home, unasked))
        assertNull("a challenge is waited for", OpdsCredentialPolicy.header(home, signIn))
        assertNull(OpdsCredentialPolicy.header(home, null))
        assertNull(OpdsCredentialPolicy.header(URI("https://cdn.example.org/cover.jpg"), unasked))
        assertNull(OpdsCredentialPolicy.header(URI("http://books.example.org/opds"), unasked))
    }

    @Test
    fun `a redirect is followed with what a fresh request there would carry`() {
        val header = "Basic cmVhZGVyOm1hcGxlLXN0cmVldA=="
        val sent = Request.Builder().url("https://books.example.org/opds").header("Authorization", header).build()
        val away = OpdsCredentialPolicy.redirect("https://cdn.example.org/opds", sent, unasked)!!
        assertNull("another origin gets no header", away.header("Authorization"))
        assertEquals("https://cdn.example.org/opds", away.url.toString())

        // Within the catalog's own origin the header goes on, and a relative
        // Location is read against the request it answers.
        val within = OpdsCredentialPolicy.redirect("/opds/", sent, unasked)!!
        assertEquals(header, within.header("Authorization"))
        assertEquals("https://books.example.org/opds/", within.url.toString())
        // A challenge's answer is not carried on: the next address asks for itself.
        assertNull(OpdsCredentialPolicy.redirect("/opds/", sent, signIn)!!.header("Authorization"))
        assertNull(OpdsCredentialPolicy.redirect("/opds/", sent, null)!!.header("Authorization"))

        assertNull(OpdsCredentialPolicy.redirect("file:///etc/passwd", sent, null))
        assertNull(OpdsCredentialPolicy.redirect("itms-apps://example", sent, signIn))
        assertNull(OpdsCredentialPolicy.redirect("intent://example#Intent;end", sent, signIn))
    }

    /** What a log line or a failed assertion prints of a sign-in. */
    @Test
    fun `a sign-in never prints its password`() {
        assertFalse(signIn.toString().contains("maple-street"))
        assertFalse(Answer.Credential("reader", "maple-street").toString().contains("maple-street"))
        assertNotEquals(signIn, unasked)
    }
}

/**
 * Android's own: the Digest answer `URLSession` works out for the Swift
 * client, against the vectors its RFCs print.
 */
class OpdsDigestTest {
    // Built as a server's header arrives, which may hold what OkHttp would refuse to send.
    private fun challenge(header: String): OpdsDigest? =
        OpdsDigest.strongest(okhttp3.Headers.Builder().addUnsafeNonAscii("WWW-Authenticate", header).build().let { headers ->
            okhttp3.Response.Builder()
                .request(Request.Builder().url("http://www.example.org/dir/index.html").build())
                .protocol(okhttp3.Protocol.HTTP_1_1).code(401).message("").headers(headers).build().challenges()
        })

    private fun field(header: String, name: String): String? =
        Regex("""\b$name=(?:"([^"]*)"|([^,\s]+))""").find(header)?.let { it.groups[1]?.value ?: it.groupValues[2] }

    /** RFC 7616 §3.9.1, both hashes of it. */
    @Test
    fun `RFC 7616's example, with MD5 and with SHA-256`() {
        val nonce = "7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v"
        val opaque = "FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS"
        val cnonce = "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ"
        val expected = mapOf(
            "MD5" to "8ca523f5e9506fed4657c9700eebdbec",
            "SHA-256" to "753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1",
        )
        for ((algorithm, response) in expected) {
            val asked = challenge(
                "Digest realm=\"http-auth@example.org\", qop=\"auth, auth-int\", algorithm=$algorithm, " +
                    "nonce=\"$nonce\", opaque=\"$opaque\"",
            )!!
            val header = checkNotNull(asked.authorization("Mufasa", "Circle of Life", "GET", "/dir/index.html", cnonce))
            assertEquals(algorithm, response, field(header, "response"))
            assertEquals("Mufasa", field(header, "username"))
            assertEquals("http-auth@example.org", field(header, "realm"))
            assertEquals("/dir/index.html", field(header, "uri"))
            assertEquals(algorithm, field(header, "algorithm"))
            assertEquals("auth", field(header, "qop"))
            assertEquals("00000001", field(header, "nc"))
            assertEquals(cnonce, field(header, "cnonce"))
            assertEquals(opaque, field(header, "opaque"))
            assertTrue(header.startsWith("Digest "))
            assertFalse("the password is never sent", header.contains("Circle of Life"))
        }
    }

    /** RFC 2617 §3.5: no algorithm named, which is MD5. */
    @Test
    fun `RFC 2617's example, with no algorithm named`() {
        val asked = challenge(
            "Digest realm=\"testrealm@host.com\", qop=\"auth,auth-int\", " +
                "nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\", opaque=\"5ccc069c403ebaf9f0171e9517f40e41\"",
        )!!
        val header = checkNotNull(asked.authorization("Mufasa", "Circle Of Life", "GET", "/dir/index.html", "0a4f113b"))
        assertEquals("6629fae49393a05397450978507c4ef1", field(header, "response"))
        assertEquals("MD5", field(header, "algorithm"))
    }

    /**
     * RFC 2069's example, for a server that sends no `qop` at all. The
     * response is the one its erratum gives; the RFC's own print of it is
     * wrong.
     */
    @Test
    fun `a challenge with no qop is answered the old way`() {
        val asked = challenge(
            "Digest realm=\"testrealm@host.com\", nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\", " +
                "opaque=\"5ccc069c403ebaf9f0171e9517f40e41\"",
        )!!
        val header = checkNotNull(asked.authorization("Mufasa", "CircleOfLife", "GET", "/dir/index.html", "0a4f113b"))
        assertEquals("1949323746fe6a43ef61f9606e7febea", field(header, "response"))
        assertNull(field(header, "qop"))
        assertNull(field(header, "nc"))
        assertNull(field(header, "cnonce"))
    }

    @Test
    fun `the strongest hash offered is the one answered`() {
        val both = challenge(
            "Digest realm=\"r\", nonce=\"n\", qop=\"auth\", algorithm=MD5, " +
                "Digest realm=\"r\", nonce=\"n\", qop=\"auth\", algorithm=SHA-256, Basic realm=\"r\"",
        )!!
        assertEquals(OpdsDigest.Algorithm.SHA_256, both.algorithm)
        assertEquals(OpdsDigest.Algorithm.MD5_SESSION, challenge("Digest realm=\"r\", nonce=\"n\", algorithm=md5-sess")?.algorithm)
    }

    @Test
    fun `what cannot be answered is not`() {
        assertNull("no Digest challenge", challenge("Basic realm=\"r\""))
        assertNull("a hash this cannot compute", challenge("Digest realm=\"r\", nonce=\"n\", algorithm=SHA-512-256"))
        assertNull("only a signed body", challenge("Digest realm=\"r\", nonce=\"n\", qop=\"auth-int\""))
        assertNull("no nonce", challenge("Digest realm=\"r\""))
    }

    @Test
    fun `a session hash folds the nonces in, and a hashed username is sent hashed`() {
        val asked = challenge("Digest realm=\"r\", nonce=\"n\", qop=\"auth\", algorithm=SHA-256-sess, userhash=true")!!
        val header = checkNotNull(asked.authorization("reader", "maple-street", "GET", "/opds", "c"))
        fun sha(text: String) = java.security.MessageDigest.getInstance("SHA-256")
            .digest(text.encodeToByteArray()).joinToString("") { "%02x".format(it) }
        val ha1 = sha(sha("reader:r:maple-street") + ":n:c")
        assertEquals(sha("$ha1:n:00000001:c:auth:" + sha("GET:/opds")), field(header, "response"))
        assertEquals(sha("reader:r"), field(header, "username"))
        assertEquals("true", field(header, "userhash"))
        assertEquals("SHA-256-sess", field(header, "algorithm"))
    }

    @Test
    fun `a quote in a name does not end the field it is in`() {
        val asked = challenge("Digest realm=\"r\", nonce=\"n\", qop=\"auth\"")!!
        val header = checkNotNull(asked.authorization("rea\"der", "p", "GET", "/opds", "c"))
        assertTrue(header, header.contains("username=\"rea\\\"der\""))
    }

    private fun sha(text: String) = java.security.MessageDigest.getInstance("SHA-256")
        .digest(text.encodeToByteArray()).joinToString("") { "%02x".format(it) }

    /**
     * RFC 7616 §3.4 and §4: a username a quoted string cannot carry is sent
     * as `username*`, in RFC 5987's form, or hashed where the server asked
     * for that, to a server that has said it takes UTF-8. Either way the
     * header is one OkHttp sends.
     */
    @Test
    fun `a username outside ASCII is sent in the extended form, or hashed, to a server that takes UTF-8`() {
        val asked = challenge("Digest realm=\"r\", nonce=\"n\", qop=\"auth\", algorithm=SHA-256, charset=UTF-8")!!
        val header = checkNotNull(asked.authorization("Jäsøn Doe", "maple-street", "GET", "/opds", "c"))
        // RFC 7616 §3.9.2's own name, as it writes it.
        assertTrue(header, header.contains("username*=UTF-8''J%C3%A4s%C3%B8n%20Doe"))
        assertNull("a username and a username* together", field(header, "username"))
        val ha1 = sha("Jäsøn Doe:r:maple-street")
        assertEquals(sha("$ha1:n:00000001:c:auth:" + sha("GET:/opds")), field(header, "response"))
        okhttp3.Headers.headersOf("Authorization", header)

        val hashing = challenge("Digest realm=\"r\", nonce=\"n\", qop=\"auth\", algorithm=SHA-256, charset=UTF-8, userhash=true")!!
        val hashed = checkNotNull(hashing.authorization("josé", "maple-street", "GET", "/opds", "c"))
        assertEquals(sha("josé:r"), field(hashed, "username"))
        assertFalse(hashed, hashed.contains("username*"))
        okhttp3.Headers.headersOf("Authorization", hashed)
    }

    /**
     * What a header cannot carry is not answered: a username outside ASCII
     * to a server that has not said it takes UTF-8, and a realm, nonce or
     * opaque the server wrote outside printable ASCII, which would be sent
     * back as it came.
     */
    @Test
    fun `what a header cannot carry is not answered`() {
        val plain = challenge("Digest realm=\"r\", nonce=\"n\", qop=\"auth\"")!!
        assertNull(plain.authorization("josé", "p", "GET", "/opds", "c"))
        assertNull(plain.authorization("rea\nder", "p", "GET", "/opds", "c"))
        // A password is only ever hashed, so it may be anything.
        assertNotNull(plain.authorization("reader", "contraseña", "GET", "/opds", "c"))

        for (challenge in listOf(
            "Digest realm=\"Bibliothèque\", nonce=\"n\", qop=\"auth\", charset=UTF-8",
            "Digest realm=\"r\", nonce=\"nç\", qop=\"auth\", charset=UTF-8",
            "Digest realm=\"r\", nonce=\"n\", qop=\"auth\", opaque=\"o\u0001p\", charset=UTF-8",
            "Digest realm=\"r\tr\", nonce=\"n\", qop=\"auth\", charset=UTF-8",
        )) {
            val asked = checkNotNull(challenge(challenge)) { challenge }
            assertNull(challenge, asked.authorization("reader", "p", "GET", "/opds", "c"))
        }
    }
}
