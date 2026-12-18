package com.benjaminissa.issareader.render

import com.benjaminissa.issareader.render.AdaptiveLayout.Insets
import com.benjaminissa.issareader.render.AdaptiveLayout.Pose
import com.benjaminissa.issareader.render.AdaptiveLayout.Region
import com.benjaminissa.issareader.render.AdaptiveLayout.Signals
import com.benjaminissa.issareader.render.AdaptiveLayout.Size
import com.benjaminissa.issareader.render.AdaptiveLayout.SizeClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Where the reader's pages go on a foldable, and that nothing moves anywhere
 * else. Ten of `ReaderLayoutTests.swift`'s fourteen, with their numbers (one
 * of them turned round: with no fold named, Android keeps one page); the four
 * about the Duo's rail are not ported, as Android has no rail. Then the
 * foldables Android readers hold.
 */
class ReaderLayoutTest {
    /** iPhone Duo's inner display held wide, the Swift suite's numbers: 951 by 669, 60 unsafe on the right. */
    private val inner = Size(951.0, 669.0)
    private val innerInsets = Insets(top = 0.0, leading = 0.0, bottom = 20.0, trailing = 60.0)
    private fun innerSignals(folds: List<Region> = emptyList()) =
        Signals(horizontal = SizeClass.REGULAR, vertical = SizeClass.REGULAR, folds = folds)

    private fun hinge(x: Double, height: Double, active: Boolean = false) =
        Region(PageRect(x, 0.0, 0.0, height), isActive = active)

    @Test
    fun `with nothing said, the layout is the one every other device has`() {
        for (size in listOf(Size(402.0, 874.0), Size(1180.0, 820.0), inner)) {
            val layout = ReaderLayout.resolve(Signals.NONE, size, Insets(top = 59.0, bottom = 34.0), margin = 24.0)
            assertEquals(ReaderLayout.STANDARD, layout)
            assertEquals(1, layout.pagesShown)
        }
    }

    @Test
    fun `a tablet, regular both ways but with no fold, keeps one page`() {
        val signals = Signals(horizontal = SizeClass.REGULAR, vertical = SizeClass.REGULAR)
        val layout = ReaderLayout.resolve(signals, Size(1180.0, 820.0), Insets(top = 24.0, bottom = 20.0), margin = 24.0)
        assertEquals(ReaderLayout.STANDARD, layout)
    }

    @Test
    fun `the inner display held wide is a spread mirrored around the fold`() {
        val fold = Region(PageRect(463.0, 0.0, 25.0, 669.0), isActive = false)
        val layout = ReaderLayout.resolve(innerSignals(listOf(fold)), inner, innerInsets, margin = 24.0)
        val spread = requireNotNull(layout.spread)
        // The design's numbers: two 367-dp pages, 24 clear of the fold's
        // centre at 475.5, the right one ending a margin short of the edge.
        assertEquals(475.5, spread.divider, 0.0)
        assertEquals(367.0, spread.pageWidth, 0.0)
        assertEquals(499.5, spread.rightX, 0.0)
        assertEquals(451.5, spread.leftX + spread.pageWidth, 0.0)
        assertEquals(2, layout.pagesShown)
    }

    /** Swift divides a window with its bars down a side at its centre; Android needs a hinge the system names. */
    @Test
    fun `with no fold named, there is no spread`() {
        val layout = ReaderLayout.resolve(innerSignals(), inner, innerInsets, margin = 24.0)
        assertNull(layout.spread)
        assertEquals(1, layout.pagesShown)
    }

    @Test
    fun `a fold wider than the clearance pushes both pages out to clear it`() {
        val fold = Region(PageRect(445.5, 0.0, 60.0, 669.0), isActive = true)
        val layout = ReaderLayout.resolve(innerSignals(listOf(fold)), inner, innerInsets, margin = 24.0)
        val spread = layout.spread!!
        assertEquals(30.0, spread.rightX - spread.divider, 0.0)
        assertEquals(Pose.BOOK, layout.pose)
    }

    @Test
    fun `a window too narrow for two good pages keeps one`() {
        val layout = ReaderLayout.resolve(innerSignals(listOf(hinge(350.0, 669.0))), Size(700.0, 669.0), innerInsets, margin = 24.0)
        assertNull(layout.spread)
    }

    @Test
    fun `held tall, with the fold across the middle, the inner display keeps one page`() {
        val fold = Region(PageRect(0.0, 463.0, 669.0, 25.0), isActive = false)
        val signals = Signals(horizontal = SizeClass.REGULAR, vertical = SizeClass.REGULAR, folds = listOf(fold))
        val layout = ReaderLayout.resolve(signals, Size(669.0, 951.0), Insets(top = 30.0, bottom = 20.0), margin = 24.0)
        assertEquals(ReaderLayout.STANDARD, layout)
    }

    @Test
    fun `the footer counts one page, or the two of a spread`() {
        assertEquals("6 / 114", PageNumbering.text(first = 6, shown = 1, count = 114))
        assertEquals("6–7 / 114", PageNumbering.text(first = 6, shown = 2, count = 114))
        assertEquals("114 / 114", PageNumbering.text(first = 114, shown = 2, count = 114))
    }

    @Test
    fun `propped open like a laptop, the fold across the window is the table's`() {
        val fold = Region(PageRect(0.0, 310.0, 951.0, 48.0), isActive = true)
        val layout = ReaderLayout.resolve(innerSignals(listOf(fold)), inner, innerInsets, margin = 24.0)
        assertEquals(Pose.TABLE, layout.pose)
        assertNull("a horizontal fold divides nothing side by side", layout.spread)
        assertEquals(fold.frame, ReaderLayout.tableFold(innerSignals(listOf(fold)), inner))
        assertNull(ReaderLayout.tableFold(innerSignals(), inner))
        // Flat, the same fold is no table.
        assertNull(ReaderLayout.tableFold(innerSignals(listOf(fold.copy(isActive = false))), inner))
    }

    @Test
    fun `folds read in another window are not this one's`() {
        // The inner display's fold, still published a moment after closing.
        val fold = Region(PageRect(0.0, 310.0, 951.0, 48.0), isActive = true)
        val cover = Size(466.0, 678.0)
        val stale = Signals(horizontal = SizeClass.COMPACT, vertical = SizeClass.REGULAR, folds = listOf(fold), window = inner)
        val layout = ReaderLayout.resolve(stale, cover, Insets(bottom = 34.0), margin = 24.0)
        assertEquals(Pose.FLAT, layout.pose)
        assertNull(ReaderLayout.tableFold(stale, cover))
        // Read in this window, they count.
        val settled = stale.copy(window = cover)
        assertEquals(Pose.TABLE, ReaderLayout.resolve(settled, cover, Insets(bottom = 34.0), margin = 24.0).pose)
        // The table pose itself wants an expanded window, which a cover
        // display is not (a flip phone's, below): the same staleness on the
        // inner display, a moment after its window changed size.
        val expanded = Signals(horizontal = SizeClass.REGULAR, vertical = SizeClass.REGULAR, folds = listOf(fold), window = inner)
        val resized = Size(900.0, 669.0)
        assertNull(ReaderLayout.tableFold(expanded, resized))
        assertEquals(fold.frame, ReaderLayout.tableFold(expanded.copy(window = resized), resized))
    }

    /**
     * A flip phone half-folded, a Galaxy Z Flip or a Razr: an active fold
     * across a window about 411 dp wide, compact, where the player's row
     * would get half the room its transport needs. Android's own rule: it
     * keeps the ordinary reader, one page and no table pose.
     */
    @Test
    fun `a flip phone half-folded keeps the ordinary reader`() {
        val flip = Size(411.0, 1005.0)
        val signals = Signals.of(flip, listOf(Region(PageRect(0.0, 502.5, 411.0, 0.0), isActive = true)))
        assertEquals("the pose is still the table's", Pose.TABLE, signals.pose)
        assertNull(ReaderLayout.tableFold(signals, flip))
        val layout = ReaderLayout.resolve(signals, flip, Insets(top = 32.0, bottom = 24.0), margin = 24.0)
        assertNull(layout.spread)
        assertEquals(1, layout.pagesShown)
    }

    // Android's foldables

    /** A Galaxy Z Fold 6 open: 707 by 823, its hinge down the middle with no width. */
    private val fold6 = Size(707.0, 823.0)

    @Test
    fun `a Galaxy Z Fold 6 at the Standard margin is two 305-dp pages`() {
        val signals = Signals.of(fold6, listOf(hinge(353.5, 823.0)))
        val layout = ReaderLayout.resolve(signals, fold6, Insets(top = 24.0, bottom = 24.0), margin = 24.0)
        val spread = layout.spread!!
        assertEquals(305.0, spread.pageWidth, 0.0)
        assertEquals(353.5, spread.divider, 0.0)
        assertEquals(24.5, spread.leftX, 0.0)
        assertEquals(377.5, spread.rightX, 0.0)
        assertEquals(Pose.FLAT, layout.pose)
        // Bent like a book, the same two pages.
        val bent = ReaderLayout.resolve(Signals.of(fold6, listOf(hinge(353.5, 823.0, active = true))), fold6, Insets(), margin = 24.0)
        assertEquals(spread, bent.spread)
        assertEquals(Pose.BOOK, bent.pose)
    }

    /** The minimum is 280 dp so that these get two pages: at the iPhone's 300 they would keep one. */
    @Test
    fun `the 673 and 690-dp Folds get two pages at the Standard margin`() {
        for ((width, page) in listOf(673.0 to 288.0, 690.0 to 297.0)) {
            val window = Size(width, 829.0)
            val layout = ReaderLayout.resolve(Signals.of(window, listOf(hinge(width / 2, 829.0))), window, Insets(), margin = 24.0)
            assertEquals("$width dp", page, layout.spread?.pageWidth)
        }
        assertEquals(280.0, ReaderLayout.MINIMUM_SPREAD_PAGE, 0.0)
    }

    @Test
    fun `the Wide margin on a 690-dp Fold keeps one page`() {
        val window = Size(690.0, 829.0)
        val layout = ReaderLayout.resolve(Signals.of(window, listOf(hinge(345.0, 829.0))), window, Insets(), margin = 48.0)
        assertNull(layout.spread)
        // And the Narrow one, two.
        assertNotNull(ReaderLayout.resolve(Signals.of(window, listOf(hinge(345.0, 829.0))), window, Insets(), margin = 12.0).spread)
    }

    @Test
    fun `a Pixel Fold held wide is a spread, held tall one page`() {
        val wide = Size(841.0, 701.0)
        val spread = ReaderLayout.resolve(Signals.of(wide, listOf(hinge(420.5, 701.0))), wide, Insets(), margin = 24.0).spread
        assertEquals(372.0, spread?.pageWidth)
        val tall = Size(701.0, 841.0)
        val across = Region(PageRect(0.0, 420.5, 701.0, 0.0), isActive = false)
        assertEquals(ReaderLayout.STANDARD, ReaderLayout.resolve(Signals.of(tall, listOf(across)), tall, Insets(), margin = 24.0))
    }

    /** Split screen, the app in one half: the hinge is on the window's edge, or outside it, and there is one page. */
    @Test
    fun `a window in split screen beside the hinge keeps one page`() {
        val half = Size(353.0, 823.0)
        for (x in listOf(353.0, 400.0)) {
            val signals = Signals.of(half, listOf(hinge(x, 823.0)))
            assertEquals("hinge at $x", ReaderLayout.STANDARD, ReaderLayout.resolve(signals, half, Insets(), margin = 24.0))
        }
    }

    @Test
    fun `the cover display reports no fold and keeps one page`() {
        val cover = Size(369.0, 905.0)
        assertEquals(ReaderLayout.STANDARD, ReaderLayout.resolve(Signals.of(cover), cover, Insets(top = 32.0, bottom = 24.0), margin = 24.0))
    }

    @Test
    fun `a window within a dp of the one the fold was read in is the same window`() {
        val signals = Signals.of(fold6, listOf(hinge(353.5, 823.0)))
        assertNotNull(ReaderLayout.resolve(signals, Size(707.4, 822.6), Insets(), margin = 24.0).spread)
        assertNull(ReaderLayout.resolve(signals, Size(705.0, 823.0), Insets(), margin = 24.0).spread)
    }
}
