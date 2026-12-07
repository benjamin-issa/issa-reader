package com.benjaminissa.issareader.app.ui

import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import com.benjaminissa.issareader.app.local.LocalBooksRoute
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.fixture.CatalogFixture
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

/**
 * An OPDS catalog, end to end, as a reader with no server meets it: the
 * sign-in screen's button, "Add your books", the catalog form, the list, the
 * catalog's pages, and a book downloaded from it onto that list. Ported from
 * `CatalogsFlowTests.swift`.
 *
 * No network: the app runs whole over a local library of the test's own,
 * whose catalogs are answered by [CatalogFixture]. The one book that
 * downloads is the read-along the suites already carry.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class CatalogsFlowTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule val temp = TemporaryFolder()

    private val driver by lazy { AppDriver(compose, temp.root, "build/sweep/catalogs-timed-out.png") }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    @After
    fun tearDown() = scope.cancel()

    private fun launch(catalogs: Int): LocalLibrary {
        val library = CatalogFixture.library(File(temp.root, "device"), scope, planted = catalogs)
        scope.launch { library.load() }
        driver.launch(signedIn = false, local = library, localRoute = LocalBooksRoute(InMemoryKeyValueStore()))
        driver.waitFor { library.isLoaded }
        return library
    }

    private fun showing(tag: String): Boolean = driver.exists(hasTestTag(tag))

    private fun tap(tag: String) {
        compose.onNodeWithTag(tag, useUnmergedTree = true).performClick()
        driver.settle()
    }

    private fun back() {
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        driver.settle()
    }

    /** Types into a field and lets the pause before a look-up run out. */
    private fun type(text: String, tag: String) {
        compose.onNodeWithTag(tag).performTextReplacement(text)
        compose.mainClock.advanceTimeBy(1_000)
        driver.waitFor { true }
    }

    /** What a field holds, as the accessibility tree says it. */
    private fun fieldText(tag: String): String? =
        compose.onNodeWithTag(tag).fetchSemanticsNode().config.getOrNull(SemanticsProperties.EditableText)?.text

    /** From the sign-in screen to a downloaded book on the list. */
    @Test
    fun `add a catalog and download a book`() {
        val library = launch(catalogs = 0)
        driver.waitForNode(hasTestTag("button.withoutStoryteller"))
        tap("button.withoutStoryteller")
        assertTrue("the first press did not lead to Add your books", showing("screen.addBooks"))

        // Back is the sign-in form; the button leads here again.
        tap("button.addBooksBack")
        assertTrue("Back did not return to sign-in", showing("field.serverAddress"))
        assertFalse(showing("screen.addBooks"))
        tap("button.withoutStoryteller")
        // The system's Back does the same.
        back()
        assertTrue("the system's Back did not return to sign-in", showing("field.serverAddress"))
        tap("button.withoutStoryteller")
        tap("addBooks.catalog")
        driver.waitForNode(hasTestTag("screen.addCatalog"))

        // The address, typed without a scheme.
        type("catalog.issa-fixture.test/opds", "field.catalogAddress")
        driver.waitForNode(hasTestTag("addCatalog.found"))
        assertEquals("the name was not filled in from the catalog", "Maple Street Library", fieldText("field.catalogName"))
        tap("button.addCatalog")

        // The list, with the catalog on it, and "Add your books" behind us.
        driver.waitForNode(hasTestTag("screen.localBooks"))
        driver.settle()
        assertFalse(showing("screen.addCatalog"))
        assertEquals(listOf("Maple Street Library"), library.catalogs.catalogs.map { it.name })
        compose.onAllNodesWithTag("localCatalog.row")[0].assertExists()
        compose.onNodeWithText("Maple Street Library").assertExists()

        // Into the catalog, to its books.
        compose.onAllNodesWithTag("localCatalog.row")[0].performClick()
        driver.waitForNode(hasTestTag("catalog.folder"))
        compose.onAllNodesWithTag("catalog.folder")[0].performClick()
        driver.waitForNode(hasTestTag("catalog.download"))
        driver.settle()
        // Every kind the format rule sorts is on the page, and only the EPUBs offer a download.
        assertTrue(driver.exists(hasTestTag("catalog.notSupported")))
        val first = compose.onAllNodesWithTag("catalog.download", useUnmergedTree = true)[0]
        val label = first.fetchSemanticsNode().config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString()
        assertTrue("the first download is $label", label?.contains("The Patient Record of the Days") == true)
        first.performClick()
        driver.waitForNode(hasTestTag("catalog.onDevice"))

        // The book that landed is the one pressed, and it knows where it came from.
        val added = library.books.single()
        assertEquals("The Patient Record of the Days", added.title)
        assertEquals("urn:fixture:book:patient-record", added.localCopy?.catalog?.entryId)
        assertEquals("Maple Street Library", added.localCopy?.catalog?.catalogName)

        // Back out to the list: the book is on it, a book like any other.
        back()
        back()
        driver.waitForNode(hasTestTag("localBook.row"))
        assertTrue(driver.exists(hasText("The Patient Record of the Days")))
        assertFalse(showing("screen.catalogBrowser"))
    }

    /**
     * By identity, on the middle and the last of three rows: the catalog
     * renamed or removed is the one pressed, never the first.
     */
    @Test
    fun `rename and remove reach the catalog pressed`() {
        val library = launch(catalogs = 3)
        // An app with catalogs and no server opens on the list.
        driver.waitForNode(hasTestTag("screen.localBooks"))
        driver.waitForNode(hasTestTag("localCatalog.row"))
        val planted = library.catalogs.catalogs
        assertEquals(listOf("Maple Street Library", "Home Shelf", "Members' Reading Room"), planted.map { it.name })

        // Rename the middle one.
        compose.onAllNodesWithTag("localCatalog.row")[1].performTouchInput { longClick() }
        driver.settle()
        tap("menu.renameCatalog")
        assertEquals("Rename began from another catalog's name", "Home Shelf", fieldText("field.renameCatalog"))
        compose.onNodeWithTag("field.renameCatalog").performTextReplacement("Attic")
        tap("button.renameCatalog")
        assertEquals(listOf("Maple Street Library", "Attic", "Members' Reading Room"), library.catalogs.catalogs.map { it.name })
        assertEquals(planted.map { it.id }, library.catalogs.catalogs.map { it.id })

        // Remove the last one.
        compose.onAllNodesWithTag("localCatalog.row")[2].performTouchInput { longClick() }
        driver.settle()
        tap("menu.removeCatalog")
        assertTrue("removing a catalog was not confirmed first", showing("button.removeCatalog"))
        assertTrue("the confirmation names another catalog", driver.exists(hasText("Remove “Members' Reading Room”?")))
        assertEquals(3, library.catalogs.catalogs.size)
        tap("button.removeCatalog")
        assertEquals(listOf("Maple Street Library", "Attic"), library.catalogs.catalogs.map { it.name })
        assertEquals(listOf(planted[0].id, planted[1].id), library.catalogs.catalogs.map { it.id })
        assertNull("its password goes with it", library.catalogs.store.password(planted[2].id))
        assertEquals(CatalogFixture.PASSWORD, library.catalogs.store.password(planted[1].id))
        assertEquals(2, compose.onAllNodesWithTag("localCatalog.row").fetchSemanticsNodes().size)
    }

    /**
     * Board 3 over plain HTTP: the warning, the button that names the
     * address, a refused password said as one, and the catalog added with
     * its row saying it is not encrypted.
     */
    @Test
    fun `sign in over plain HTTP`() {
        val library = launch(catalogs = 1)
        driver.waitForNode(hasTestTag("screen.localBooks"))
        tap("button.addLocalBook")
        assertTrue("the + menu has no catalog row", driver.exists(hasText("Add an OPDS catalog")))
        tap("menu.addCatalog")
        driver.waitForNode(hasTestTag("screen.addCatalog"))

        type("192.168.1.10:8080/opds", "field.catalogAddress")
        driver.waitForNode(hasTestTag("button.addCatalog"))
        assertTrue("a plain-http catalog carries no warning", showing("addCatalog.notEncrypted"))
        compose.onNodeWithText("Sign in over http://192.168.1.10:8080 (not encrypted)").assertExists()
        compose.onNodeWithTag("button.addCatalog").assertIsNotEnabled()

        type("reader", "field.catalogUsername")
        compose.onNodeWithTag("button.addCatalog").assertIsEnabled()
        type("a-wrong-guess", "field.catalogPassword")
        tap("button.addCatalog")
        driver.waitForNode(hasTestTag("addCatalog.problem"))
        compose.onNodeWithText("That username or password wasn't accepted.").assertExists()
        assertEquals(1, library.catalogs.catalogs.size)

        type("maple-street", "field.catalogPassword")
        tap("button.addCatalog")
        driver.waitFor { library.catalogs.catalogs.size == 2 }
        driver.settle()
        assertFalse("the right password did not add the catalog", showing("screen.addCatalog"))
        // Signed in, the catalog could say its own name.
        assertEquals(listOf("Maple Street Library", "Home Shelf"), library.catalogs.catalogs.map { it.name })
        assertEquals(2, compose.onAllNodesWithTag("localCatalog.row").fetchSemanticsNodes().size)
        compose.onNodeWithText("192.168.1.10:8080/opds · Not encrypted").assertExists()
        compose.onNodeWithText("catalog.issa-fixture.test/opds").assertExists()
    }

    /** Android's own: a sign-in that has stopped working is asked for again where the reader is. */
    @Test
    fun `a catalog whose password is refused asks again in place, and opens once it is right`() {
        val library = CatalogFixture.library(File(temp.root, "device"), scope, planted = 3, password = "forgotten")
        scope.launch { library.load() }
        driver.launch(signedIn = false, local = library, localRoute = LocalBooksRoute(InMemoryKeyValueStore()))
        driver.waitForNode(hasTestTag("localCatalog.row"))
        // The last row, which is over HTTPS.
        val members = library.catalogs.catalogs[2]
        compose.onAllNodesWithTag("localCatalog.row")[2].performClick()
        driver.waitForNode(hasTestTag("catalog.signInAgain"))

        type(CatalogFixture.PASSWORD, "field.catalogPassword")
        tap("button.catalogSignIn")
        driver.waitForNode(hasTestTag("catalog.folder"))
        assertEquals(CatalogFixture.PASSWORD, library.catalogs.store.password(members.id))
        // The other catalog's password is as it was: the one pressed is the one signed in to.
        assertEquals("forgotten", library.catalogs.store.password(library.catalogs.catalogs[1].id))
    }
}
