package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.layout.Box
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.text.TextLayoutResult
import com.benjaminissa.issareader.ui.IssaTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * A sheet's title row at the smallest phone and the largest text, where "Done"
 * was once cut to "Don", and at an ordinary size, where nothing about it
 * should have moved.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w320dp-h568dp-xhdpi")
class SheetInlineTitleTest {
    @get:Rule val compose = createComposeRule()

    private var done = 0

    private fun show(title: String, fontScale: Float = 1f) {
        RuntimeEnvironment.setFontScale(fontScale)
        compose.setContent {
            IssaTheme(darkTheme = false) {
                Box(Modifier.testTag("sheet")) { SheetInlineTitle(title, onDone = { done += 1 }) }
            }
        }
        compose.waitForIdle()
    }

    private val density get() = compose.density.density

    private fun node(words: String): SemanticsNode = compose.onNodeWithText(words, useUnmergedTree = true).fetchSemanticsNode()

    private fun bounds(words: String): Rect = node(words).boundsInRoot

    private val sheet: Rect get() = compose.onNodeWithTag("sheet").fetchSemanticsNode().boundsInRoot

    /** Whether every letter is drawn: asked of the lines, against the room the text was given. */
    private fun isDrawnWhole(words: String): Boolean {
        val results = mutableListOf<TextLayoutResult>()
        val node = node(words)
        node.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(results)
        val layout = results.single()
        return layout.getLineEnd(0, visibleEnd = true) == words.length &&
            layout.getLineRight(0) <= node.size.width + 0.5f &&
            layout.getLineBottom(0) <= node.size.height + 0.5f
    }

    @Test
    fun `at 200 per cent on the smallest phone, Done is drawn whole and so is a short title beside it`() {
        show("Look Up", fontScale = 2f)
        assertTrue("Done is cut", isDrawnWhole("Done"))
        assertTrue("the title is cut", isDrawnWhole("Look Up"))
        assertTrue("they overlap", bounds("Look Up").right <= bounds("Done").left)
        assertTrue("Done runs off the sheet", bounds("Done").right <= sheet.right)
        compose.onNodeWithText("Done").performClick()
        assertEquals(1, done)
    }

    @Test
    fun `at an ordinary size the title stands in the middle of the sheet`() {
        show("Look Up")
        assertTrue(isDrawnWhole("Done"))
        assertTrue(isDrawnWhole("Look Up"))
        assertEquals(sheet.center.x, bounds("Look Up").center.x, 1f)
        assertEquals("the row keeps its height", 52f * density, sheet.height, 1f)
    }

    @Test
    fun `a title too long for the row is cut in the middle of the sheet, clear of Done`() {
        val title = "The Autobiography of Benjamin Franklin, with an Introduction and Notes"
        show(title)
        assertFalse(isDrawnWhole(title))
        assertTrue(isDrawnWhole("Done"))
        val words = bounds(title)
        assertEquals(sheet.center.x, words.center.x, 1f)
        // Eight of the row's margin, and seventy-six to balance the button.
        assertTrue("the title has left the room it had: $words", words.left >= 84f * density - 1f)
        assertTrue(words.right <= sheet.right - 84f * density + 1f)
    }
}
