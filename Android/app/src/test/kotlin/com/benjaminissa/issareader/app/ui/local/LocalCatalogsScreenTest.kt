package com.benjaminissa.issareader.app.ui.local

import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import com.benjaminissa.issareader.app.ui.SettingsFixture
import com.benjaminissa.issareader.core.opds.OpdsCatalog
import com.benjaminissa.issareader.core.opds.OpdsCatalog.SignInScheme
import com.benjaminissa.issareader.core.opds.OpdsProbe
import com.benjaminissa.issareader.ui.IssaTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.net.URI

/**
 * The catalogs on "On this phone": a group of their own above the books, and
 * a row's actions reaching the row they were asked of.
 *
 * Every action is tried on the middle row and the last, never the first, and
 * each asserts which catalog it reached: a test that only ever presses the
 * first row passes while every row acts on the first.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class LocalCatalogsScreenTest {
    @get:Rule
    val compose = createComposeRule()

    private val fixture = SettingsFixture().withLocalBooks()
    private val catalogs get() = fixture.local.catalogs
    private val browsed = ArrayList<String>()
    private var addCatalogs = 0

    @After
    fun tearDown() = fixture.close()

    /** A first, a middle and a last row; the middle one on a home network, in the clear. */
    private fun plant(): List<OpdsCatalog> = listOf(
        "First" to "https://one.example.org/opds",
        "Middle" to "http://192.168.1.10:8080/opds",
        "Last" to "https://three.example.org/opds",
    ).map { (name, address) ->
        checkNotNull(catalogs.add(name, OpdsProbe(URI(address), name, SignInScheme.CHALLENGE), credentials = "reader" to "secret-$name"))
    }

    private fun show() {
        compose.setContent {
            IssaTheme(darkTheme = false) {
                LocalBooksContent(
                    fixture.environment, fixture.local, standalone = true, onConnectServer = {}, onBack = null,
                    sizes = SettingsFixture.localSizes, freeSpace = 1_000_000_000,
                    onAddCatalog = { addCatalogs += 1 }, onBrowse = { browsed += it.id },
                )
            }
        }
    }

    private fun row(index: Int) = compose.onAllNodesWithTag("localCatalog.row")[index]

    private fun tap(tag: String) {
        compose.onNodeWithTag(tag, useUnmergedTree = true).performClick()
        compose.waitForIdle()
    }

    @Test
    fun `the catalogs are a group of their own above the books, each with its address`() {
        plant()
        show()
        compose.onNodeWithText("CATALOGS").assertExists()
        compose.onNodeWithText("BOOKS").assertExists()
        compose.onAllNodesWithTag("localCatalog.row").assertCountEquals(3)
        compose.onAllNodesWithTag("localBook.row").assertCountEquals(2)
        compose.onNodeWithText("one.example.org/opds").assertExists()
        // The one spoken to in the clear says so, on its own row.
        compose.onNodeWithText("192.168.1.10:8080/opds · Not encrypted").assertExists()
        compose.onNodeWithText("Books are kept only on this phone. Issa Reader contacts a catalog only to browse and download.").assertExists()
    }

    @Test
    fun `with no catalogs there is no group, and the books are as they were`() {
        show()
        compose.onAllNodesWithTag("localCatalog.row").assertCountEquals(0)
        assertEquals(0, compose.onAllNodesWithTag("localBooks.noBooks").fetchSemanticsNodes().size)
        compose.onAllNodesWithTag("localBook.row").assertCountEquals(2)
    }

    @Test
    fun `a tap opens the catalog that was tapped`() {
        val planted = plant()
        show()
        row(1).performClick()
        row(2).performClick()
        assertEquals(listOf(planted[1].id, planted[2].id), browsed)
    }

    /** Renames the catalog on a row through its menu and the dialog, which must begin from that row's own name. */
    private fun rename(index: Int, expecting: String, to: String) {
        row(index).performTouchInput { longClick() }
        tap("menu.renameCatalog")
        compose.onNodeWithTag("field.renameCatalog").assertTextEquals(expecting)
        compose.onNodeWithTag("field.renameCatalog").performTextReplacement(to)
        tap("button.renameCatalog")
    }

    @Test
    fun `Rename reaches the row it was asked of - the middle one, then the last`() {
        val planted = plant()
        show()
        // The dialog begins from the name of the row pressed, not the first row's.
        rename(1, expecting = "Middle", to = "Evening Reading")
        assertEquals(listOf("First", "Evening Reading", "Last"), catalogs.catalogs.map { it.name })

        rename(2, expecting = "Last", to = "Shelf Three")
        assertEquals(listOf("First", "Evening Reading", "Shelf Three"), catalogs.catalogs.map { it.name })
        // The same three catalogs, each still at its own address.
        assertEquals(planted.map { it.id }, catalogs.catalogs.map { it.id })
        assertEquals(planted.map { it.url }, catalogs.catalogs.map { it.url })
    }

    @Test
    fun `Remove asks first, and removes the row it was asked of - the middle one, then the last`() {
        val planted = plant()
        show()
        row(1).performTouchInput { longClick() }
        tap("menu.removeCatalog")
        // Asked by name, and nothing is gone until the answer.
        compose.onNodeWithText("Remove “Middle”?").assertExists()
        compose.onNodeWithText("Its sign-in is forgotten. Books you downloaded from it stay on this phone.").assertExists()
        assertEquals(3, catalogs.catalogs.size)
        compose.onNodeWithText("Cancel").performClick()
        compose.waitForIdle()
        assertEquals(planted.map { it.id }, catalogs.catalogs.map { it.id })

        row(1).performTouchInput { longClick() }
        tap("menu.removeCatalog")
        tap("button.removeCatalog")
        assertEquals(listOf(planted[0].id, planted[2].id), catalogs.catalogs.map { it.id })
        assertNull("its password goes with it", catalogs.store.password(planted[1].id))

        // The last row, which is now the second.
        row(1).performTouchInput { longClick() }
        tap("menu.removeCatalog")
        compose.onNodeWithText("Remove “Last”?").assertExists()
        tap("button.removeCatalog")
        assertEquals(listOf(planted[0].id), catalogs.catalogs.map { it.id })
        assertEquals("secret-First", catalogs.store.password(planted[0].id))
        // The books downloaded or added stay.
        compose.onAllNodesWithTag("localBook.row").assertCountEquals(2)
    }

    @Test
    fun `the plus is a menu of both ways to add`() {
        show()
        compose.onNodeWithTag("button.addLocalBook").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Add an OPDS catalog").assertExists()
        compose.onNodeWithText("Choose EPUB files").assertExists()
        assertEquals("the menu's opening added something", 0, addCatalogs)
        tap("menu.addCatalog")
        assertEquals(1, addCatalogs)
    }

    @Test
    fun `a reader with a catalog and no books is told where a book comes from`() {
        plant()
        fixture.local.setBooksForTesting(emptyList())
        show()
        compose.onNodeWithTag("localBooks.noBooks").assertExists()
        compose.onNodeWithText("No books on this phone yet").assertExists()
        compose.onNodeWithText("Open a catalog to download one, or use + to choose EPUB files.").assertExists()
        assertEquals(0, compose.onAllNodesWithTag("localBooks.empty").fetchSemanticsNodes().size)
    }

    @Test
    fun `an emptied list offers both ways to add for itself`() {
        fixture.local.setBooksForTesting(emptyList())
        show()
        compose.onNodeWithTag("localBooks.empty").assertExists()
        compose.onNodeWithTag("localBooks.choose").assertExists()
        compose.onNodeWithTag("localBooks.addCatalog").performClick()
        assertEquals(1, addCatalogs)
    }
}
