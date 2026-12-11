package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.opds.OpdsCatalog.SignInScheme
import com.benjaminissa.issareader.core.temporaryDirectory
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.URI
import java.time.Instant

/** The reader's saved catalogs. Ported from `CatalogStoreTests.swift`. */
class CatalogStoreTest {
    private class Scratch {
        val directory: File = temporaryDirectory("catalog-store")
        val secrets = MemorySecrets()

        fun store(): CatalogStore = CatalogStore(directory, secrets)
        val file: File get() = File(directory, "catalogs.json")
    }

    private val scratches = ArrayList<Scratch>()

    private fun scratch(): Scratch = Scratch().also { scratches.add(it) }

    @After
    fun tearDown() {
        for (scratch in scratches) scratch.directory.deleteRecursively()
    }

    private fun catalog(
        name: String, address: String = "https://books.example.org/opds", signsIn: Boolean = false,
    ): OpdsCatalog = OpdsCatalog(
        name = name, url = URI(address), addedAt = Instant.ofEpochSecond(1_800_000_000),
        needsSignIn = signsIn, username = if (signsIn) "reader" else null,
        signInScheme = if (signsIn) SignInScheme.CHALLENGE else null,
    )

    @Test
    fun `a catalog added is there on the next launch, in the order added`() {
        val scratch = scratch()
        val maple = catalog("Maple Street Library")
        val home = catalog("Home", "http://192.168.1.10:8080/opds", signsIn = true)
        val store = scratch.store()
        assertTrue(store.catalogs.isEmpty())
        assertTrue(store.add(maple))
        assertTrue(store.add(home, password = "maple-street"))

        val relaunched = scratch.store()
        assertEquals(listOf(maple, home), relaunched.catalogs)
        assertEquals("reader", relaunched.catalog(home.id)?.username)
        assertEquals(SignInScheme.CHALLENGE, relaunched.catalog(home.id)?.signInScheme)
        assertNull(relaunched.catalog("nobody"))
    }

    @Test
    fun `the password is in the secret store, under the catalog's id, and never in the file`() {
        val scratch = scratch()
        val home = catalog("Home", "http://192.168.1.10:8080/opds", signsIn = true)
        assertTrue(scratch.store().add(home, password = "maple-street"))
        assertEquals(mapOf(home.id to "maple-street"), scratch.secrets.all)
        assertEquals("maple-street", scratch.store().password(home.id))
        val written = scratch.file.readText()
        assertFalse(written.contains("maple-street"))
        assertTrue("the username is not a secret, and is kept with the catalog", written.contains("reader"))
    }

    /**
     * By identity, on the middle catalog of three: the one removed is the
     * one named, and only its password goes.
     */
    @Test
    fun `removing a catalog removes its password, and no other's`() {
        val scratch = scratch()
        val store = scratch.store()
        val first = catalog("First", "https://one.example.org/opds", signsIn = true)
        val middle = catalog("Middle", "https://two.example.org/opds", signsIn = true)
        val last = catalog("Last", "https://three.example.org/opds", signsIn = true)
        for ((entry, password) in listOf(first to "one", middle to "two", last to "three")) {
            assertTrue(store.add(entry, password))
        }

        assertTrue(store.remove(middle.id))
        assertEquals(listOf("First", "Last"), store.catalogs.map { it.name })
        assertEquals(mapOf(first.id to "one", last.id to "three"), scratch.secrets.all)
        assertEquals(listOf(first.id, last.id), scratch.store().catalogs.map { it.id })

        assertTrue(store.remove(last.id))
        assertEquals(mapOf(first.id to "one"), scratch.secrets.all)
        assertEquals(listOf(first.id), scratch.store().catalogs.map { it.id })
    }

    @Test
    fun `a rename is kept, reaches the named catalog only, and keeps its password`() {
        val scratch = scratch()
        val store = scratch.store()
        val first = catalog("First", "https://one.example.org/opds")
        val last = catalog("Last", "https://two.example.org/opds", signsIn = true)
        assertTrue(store.add(first))
        assertTrue(store.add(last, password = "two"))

        assertTrue(store.update(last.copy(name = "Evening Reading")))
        assertEquals(listOf("First", "Evening Reading"), scratch.store().catalogs.map { it.name })
        assertEquals("two", scratch.store().password(last.id))
        assertFalse(store.update(catalog("Never added")))
    }

    @Test
    fun `a password storage refuses fails the add, and nothing is listed`() {
        val scratch = scratch()
        scratch.secrets.refusesWrites = true
        val store = scratch.store()
        assertFalse(store.add(catalog("Home", signsIn = true), password = "maple-street"))
        assertTrue(store.catalogs.isEmpty())
        assertTrue(scratch.store().catalogs.isEmpty())
    }

    @Test
    fun `a new password replaces the old one`() {
        val scratch = scratch()
        val store = scratch.store()
        val home = catalog("Home", signsIn = true)
        assertTrue(store.add(home, password = "old"))
        assertTrue(store.setPassword("new", home.id))
        assertEquals("new", store.password(home.id))
    }

    @Test
    fun `a damaged or foreign file is an empty list, not a crash`() {
        for (body in listOf("", "not json", "[]", """{"catalogs": "none"}""", """{"catalogs": [1, "two", null]}""")) {
            val scratch = scratch()
            scratch.directory.mkdirs()
            scratch.file.writeText(body)
            assertTrue(body, scratch.store().catalogs.isEmpty())
        }
    }

    /**
     * A row a later build wrote in a shape this one cannot read is neither
     * shown nor lost: an older build saving the list must not drop it.
     */
    @Test
    fun `a row this build cannot read is kept in the file and out of the list`() {
        val scratch = scratch()
        scratch.directory.mkdirs()
        scratch.file.writeText(
            """
            {"version": 2, "catalogs": [
              {"id": "future", "name": 7, "url": "https://later.example.org/opds", "shape": "new"},
              {"id": "a1", "name": "Readable", "url": "https://books.example.org/opds",
               "addedAt": "2026-12-01T09:00:00Z", "needsSignIn": false, "somethingNew": true},
              {"id": "js", "name": "Not a web address", "url": "javascript:alert(1)",
               "addedAt": "2026-12-01T09:00:00Z", "needsSignIn": false},
              {"id": "scheme", "name": "A sign-in this build has no name for", "url": "https://other.example.org/opds",
               "addedAt": "2026-12-01T09:00:00Z", "needsSignIn": true, "signInScheme": "passkey"}
            ]}
            """.trimIndent(),
        )

        val store = scratch.store()
        assertEquals(listOf("Readable"), store.catalogs.map { it.name })
        assertEquals(Instant.parse("2026-12-01T09:00:00Z"), store.catalogs.single().addedAt)
        assertTrue(store.add(catalog("Added by this build")))
        val written = scratch.file.readText()
        assertTrue("the unreadable row is written back", written.contains("later.example.org"))
        assertTrue(written.contains("javascript:alert(1)"))
        assertTrue(written.contains("passkey"))
        assertEquals(listOf("Readable", "Added by this build"), scratch.store().catalogs.map { it.name })
    }

    /** The file's shape is Swift's, key for key, so the two lists read alike. */
    @Test
    fun `the file is the shape the Swift client writes`() {
        val scratch = scratch()
        val home = catalog("Home", "http://192.168.1.10:8080/opds", signsIn = true).copy(id = "c-1")
        assertTrue(scratch.store().add(home, password = "maple-street"))
        assertTrue(scratch.store().add(catalog("Open").copy(id = "c-2")))
        assertEquals(
            """{"catalogs":[{"addedAt":"2027-01-15T08:00:00Z","id":"c-1","name":"Home","needsSignIn":true,""" +
                """"signInScheme":"challenge","url":"http://192.168.1.10:8080/opds","username":"reader"},""" +
                """{"addedAt":"2027-01-15T08:00:00Z","id":"c-2","name":"Open","needsSignIn":false,""" +
                """"url":"https://books.example.org/opds"}],"version":1}""",
            scratch.file.readText(),
        )
    }

    @Test
    fun `what a row shows for a catalog - host and path, the port when it is unusual, and never the query`() {
        assertEquals("books.example.org/opds", catalog("A", "https://books.example.org/opds/").displayAddress)
        assertEquals("192.168.1.10:8080/opds", catalog("B", "http://192.168.1.10:8080/opds?key=secret").displayAddress)
        assertEquals("books.example.org", catalog("C", "https://books.example.org:443").displayAddress)
        assertTrue(catalog("B", "http://192.168.1.10:8080/opds").isCleartext)
        assertFalse(catalog("A").isCleartext)
        assertEquals(OpdsOrigin("https", "books.example.org", 443), catalog("A").origin)
    }
}
