package com.benjaminissa.issareader.app.ui.shell

import com.benjaminissa.issareader.app.ui.shell.AdaptiveSignalsAdapter.Fold
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.render.ReaderLayout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * WindowManager's word, made the app's (1.12.1): a window in pixels and its
 * folds, into the signals every layout rule reads, in dp.
 */
class AdaptiveSignalsTest {
    /** A Galaxy Z Fold 6's inner display at its default density: 1856 by 2160 pixels at 2.625. */
    private val width = 1856
    private val height = 2160
    private val density = 2.625f

    @Test
    fun `a window and its hinge, in pixels, are the signals in dp`() {
        val signals = AdaptiveSignalsAdapter.signals(width, height, density, listOf(Fold(928, 0, 928, 2160, halfOpened = false)))
        assertEquals(1856 / 2.625, signals.window.width, 1e-9)
        assertEquals(2160 / 2.625, signals.window.height, 1e-9)
        assertEquals(AdaptiveLayout.SizeClass.REGULAR, signals.horizontal)
        assertEquals(AdaptiveLayout.SizeClass.REGULAR, signals.vertical)
        val fold = signals.folds.single()
        assertEquals(928 / 2.625, fold.frame.x, 1e-9)
        assertEquals(0.0, fold.frame.width, 0.0)
        assertEquals(signals.window.height, fold.frame.height, 1e-9)
        assertTrue(fold.isVertical)
        assertEquals(928 / 2.625, signals.divider!!, 1e-9)
    }

    @Test
    fun `open flat the fold is there and not in force, and partly folded it is`() {
        val flat = AdaptiveSignalsAdapter.signals(width, height, density, listOf(Fold(928, 0, 928, 2160, halfOpened = false)))
        assertEquals(AdaptiveLayout.Pose.FLAT, flat.pose)
        val bent = AdaptiveSignalsAdapter.signals(width, height, density, listOf(Fold(928, 0, 928, 2160, halfOpened = true)))
        assertEquals(AdaptiveLayout.Pose.BOOK, bent.pose)
        // Turned, the hinge runs across: the table.
        val turned = AdaptiveSignalsAdapter.signals(height, width, density, listOf(Fold(0, 928, 2160, 928, halfOpened = true)))
        assertEquals(AdaptiveLayout.Pose.TABLE, turned.pose)
        assertTrue(ReaderLayout.tableFold(turned, turned.window) != null)
    }

    @Test
    fun `a phone reports no fold, and is the layout it always had`() {
        val signals = AdaptiveSignalsAdapter.signals(1080, 2424, 2.625f, emptyList())
        assertEquals(AdaptiveLayout.SizeClass.COMPACT, signals.horizontal)
        assertNull(signals.divider)
        assertEquals(ReaderLayout.STANDARD, ReaderLayout.resolve(signals, signals.window, AdaptiveLayout.Insets(), margin = 24.0))
    }

    /** What the reader does with it: two 305-dp pages, as the layout's own test has them. */
    @Test
    fun `the reader reads the Fold's signals as a spread`() {
        val signals = AdaptiveSignalsAdapter.signals(width, height, density, listOf(Fold(928, 0, 928, 2160, halfOpened = false)))
        val layout = ReaderLayout.resolve(signals, signals.window, AdaptiveLayout.Insets(), margin = 24.0)
        assertEquals(305.0, layout.spread?.pageWidth)
    }

    @Test
    fun `pixels are dp at the density, and a density of nothing leaves them as they are`() {
        assertEquals(100.0, AdaptiveSignalsAdapter.dp(300, 3f), 0.0)
        assertEquals(300.0, AdaptiveSignalsAdapter.dp(300, 0f), 0.0)
    }
}
