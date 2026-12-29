package com.benjaminissa.issareader.app.ui.local

import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.requestFocus
import androidx.compose.ui.test.withKeyDown
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.longClick
import com.benjaminissa.issareader.app.ui.SettingsFixture
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * "On this phone" as the live check and a screen reader meet it: the
 * identifiers the iPhone's carry, a row's menu, and a removal taken back from
 * its toast.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class LocalBooksScreenTest {
    @get:Rule
    val compose = createComposeRule()

    private val fixture = SettingsFixture().withLocalBooks()

    @After
    fun tearDown() = fixture.close()

    private fun show(standalone: Boolean = false) {
        compose.setContent {
            IssaTheme(darkTheme = false) {
                LocalBooksContent(
                    fixture.environment, fixture.local, standalone = standalone, onConnectServer = {}, onBack = if (standalone) null else ({}),
                    sizes = SettingsFixture.localSizes, freeSpace = 1_000_000_000,
                )
            }
        }
    }

    @Test
    fun `the list carries the iPhone's identifiers`() {
        show(standalone = true)
        compose.onNodeWithTag("screen.localBooks").assertExists()
        compose.onNodeWithTag("button.addLocalBook").assertExists()
        compose.onNodeWithTag("button.localSettings").assertExists()
        compose.onNodeWithTag("localBooks.storage").assertExists()
        compose.onAllNodesWithTag("localBook.row").assertCountEquals(2)
        compose.onNodeWithTag("localBook.noticeAction").assertExists()
        compose.onNodeWithTag("link.connectToServer").assertExists()
    }

    @Test
    fun `a long press offers the row's menu, and Remove comes back from its toast`() {
        show()
        val first = SettingsFixture.localBooks[0]
        compose.onAllNodesWithTag("localBook.row")[0].performTouchInput { longClick() }
        compose.onNodeWithText("Book Info").assertExists()
        compose.onNodeWithText("Remove from this phone").performClick()
        compose.waitUntil(5_000) { fixture.local.pendingRemoval != null }
        assertEquals(listOf(first.uuid), fixture.local.pendingRemoval?.books?.map { it.uuid })
        compose.onNodeWithTag("toast.action").performClick()
        compose.waitForIdle()
        assertEquals(null, fixture.local.pendingRemoval)
        assertEquals(SettingsFixture.localBooks.map { it.uuid }.toSet(), fixture.local.books.map { it.uuid }.toSet())
    }

    /** Ctrl+Delete removes the row the keyboard is on, and nothing when it is on none. */
    @OptIn(ExperimentalTestApi::class)
    @Test
    fun `the keyboard removes only the row it is on`() {
        show()
        val second = SettingsFixture.localBooks[1]
        compose.onRoot().performKeyInput { withKeyDown(Key.CtrlLeft) { pressKey(Key.Delete) } }
        assertEquals(null, fixture.local.pendingRemoval)
        compose.onAllNodes(hasClickAction() and hasAnyDescendant(hasTestTag("localBook.row")), useUnmergedTree = true)[1].requestFocus()
        compose.onRoot().performKeyInput { withKeyDown(Key.CtrlLeft) { pressKey(Key.Delete) } }
        compose.waitUntil(5_000) { fixture.local.pendingRemoval != null }
        assertEquals(listOf(second.uuid), fixture.local.pendingRemoval?.books?.map { it.uuid })
    }

    /**
     * IR-10: removing a book deletes the highlights and bookmarks in it, and
     * nothing said so until they were gone. On the last row, so that a
     * question about another book would show.
     */
    @Test
    fun `a book with highlights is asked about before it goes`() {
        val book = SettingsFixture.localBooks.last()
        mark(book.uuid, Annotation.Kind.HIGHLIGHT, Annotation.Kind.HIGHLIGHT, Annotation.Kind.NOTE, Annotation.Kind.BOOKMARK)
        show()
        removeFromMenu(SettingsFixture.localBooks.size - 1)

        compose.waitUntil(5_000) { compose.onAllNodesWithText("Remove “${book.title}”?").fetchSemanticsNodes().isNotEmpty() }
        assertEquals("the book went before the question was answered", null, fixture.local.pendingRemoval)
        compose.onNodeWithText("Your 3 highlights, 1 bookmark and place will be deleted too.").assertExists()

        compose.onNodeWithText("Cancel").performClick()
        compose.waitForIdle()
        assertEquals("Cancel removed it", null, fixture.local.pendingRemoval)
        assertEquals(SettingsFixture.localBooks.size, fixture.local.books.size)

        removeFromMenu(SettingsFixture.localBooks.size - 1)
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("button.removeLocalBook", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("button.removeLocalBook", useUnmergedTree = true).performClick()
        compose.waitUntil(5_000) { fixture.local.pendingRemoval != null }
        assertEquals(listOf(book.uuid), fixture.local.pendingRemoval?.books?.map { it.uuid })
        assertTrue("the question was left up", compose.onAllNodesWithTag("button.removeLocalBook", useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
    }

    /** The keyboard's removal asks the same question. */
    @OptIn(ExperimentalTestApi::class)
    @Test
    fun `the keyboard asks first too`() {
        val book = SettingsFixture.localBooks[1]
        mark(book.uuid, Annotation.Kind.BOOKMARK)
        show()
        compose.onAllNodes(hasClickAction() and hasAnyDescendant(hasTestTag("localBook.row")), useUnmergedTree = true)[1].requestFocus()
        compose.onRoot().performKeyInput { withKeyDown(Key.CtrlLeft) { pressKey(Key.Delete) } }
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Your 1 bookmark and place will be deleted too.").fetchSemanticsNodes().isNotEmpty() }
        assertEquals(null, fixture.local.pendingRemoval)
    }

    private fun removeFromMenu(row: Int) {
        compose.onAllNodesWithTag("localBook.row")[row].performTouchInput { longClick() }
        compose.onNodeWithText("Remove from this phone").performClick()
        compose.waitForIdle()
    }

    /** Leaves marks of these kinds in the book, on disk. */
    private fun mark(uuid: String, vararg kinds: Annotation.Kind) = runBlocking {
        kinds.forEachIndexed { index, kind ->
            fixture.local.store!!.save(
                Annotation(
                    bookUuid = uuid,
                    kind = kind,
                    locator = ReadiumLocator(
                        href = "OEBPS/ch01.xhtml", type = "application/xhtml+xml",
                        locations = ReadiumLocator.Locations(progression = index / 10.0, totalProgression = index / 100.0),
                    ),
                    excerpt = "All children, except one, grow up.",
                ),
            )
        }
    }

    @Test
    fun `an empty list offers the picker`() {
        fixture.local.setBooksForTesting(emptyList())
        show()
        compose.onNodeWithTag("localBooks.empty").assertExists()
        compose.onNodeWithTag("localBooks.choose").assertExists()
    }
}
