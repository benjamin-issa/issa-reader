package com.benjaminissa.issareader.render

import com.benjaminissa.issareader.render.AdaptiveLayout.Mode
import com.benjaminissa.issareader.render.AdaptiveLayout.Pose
import com.benjaminissa.issareader.render.AdaptiveLayout.Region
import com.benjaminissa.issareader.render.AdaptiveLayout.Signals
import com.benjaminissa.issareader.render.AdaptiveLayout.Size
import com.benjaminissa.issareader.render.AdaptiveLayout.SizeClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The rule that decides a foldable's layouts, and that nothing else reaches
 * them. Ported from `AdaptiveLayoutTests.swift`; its fold-clearance test is
 * not, because nothing on either platform calls the rule it tests, and its
 * bar-edge default is not, because Android has no bar edge to default.
 */
class AdaptiveLayoutTest {
    /** iPhone Duo's inner display held wide, the Swift suite's numbers: 951 by 669, its fold down the middle. */
    private val innerWide = PageRect(0.0, 0.0, 951.0, 669.0)
    private val openFold = Region(PageRect(463.0, 0.0, 25.0, 669.0), isActive = false)
    private val bookFold = Region(PageRect(451.0, 0.0, 49.0, 669.0), isActive = true)
    private val tableFold = Region(PageRect(0.0, 310.0, 951.0, 48.0), isActive = true)

    @Test
    fun `expanded only when both size classes are regular`() {
        val classes = listOf(null, SizeClass.COMPACT, SizeClass.REGULAR)
        for (horizontal in classes) {
            for (vertical in classes) {
                val expected = if (horizontal == SizeClass.REGULAR && vertical == SizeClass.REGULAR) Mode.EXPANDED else Mode.STANDARD
                assertEquals("$horizontal × $vertical", expected, AdaptiveLayout.mode(horizontal, vertical))
            }
        }
    }

    @Test
    fun `no fold in force is flat, whether there is a fold or not`() {
        assertEquals(Pose.FLAT, AdaptiveLayout.pose(emptyList()))
        assertEquals(Pose.FLAT, AdaptiveLayout.pose(listOf(openFold)))
    }

    @Test
    fun `a vertical fold in force is the book pose, a horizontal one the table`() {
        assertEquals(Pose.BOOK, AdaptiveLayout.pose(listOf(bookFold)))
        assertEquals(Pose.TABLE, AdaptiveLayout.pose(listOf(tableFold)))
        assertEquals(Pose.TABLE, AdaptiveLayout.pose(listOf(openFold, tableFold)))
    }

    @Test
    fun `the dividing fold is a vertical one, active or not, inside the bounds`() {
        assertEquals(openFold, AdaptiveLayout.verticalFold(listOf(openFold), innerWide))
        assertNull(AdaptiveLayout.verticalFold(listOf(tableFold), innerWide))
        assertNull(AdaptiveLayout.verticalFold(emptyList(), innerWide))
        val elsewhere = PageRect(1_000.0, 0.0, 400.0, 669.0)
        assertNull(AdaptiveLayout.verticalFold(listOf(openFold), elsewhere))
    }

    @Test
    fun `signals default to saying nothing`() {
        val signals = Signals()
        assertTrue(signals.folds.isEmpty())
        assertNull(signals.horizontal)
        assertNull(signals.vertical)
        assertEquals(Size.ZERO, signals.window)
        assertEquals(Signals.NONE, signals)
        assertEquals(Mode.STANDARD, signals.mode)
        assertEquals(Pose.FLAT, signals.pose)
        assertNull(signals.divider)
    }

    // Android's own

    @Test
    fun `regular from 600 dp wide and 480 dp tall`() {
        assertEquals(SizeClass.COMPACT, SizeClass.horizontal(599.9))
        assertEquals(SizeClass.REGULAR, SizeClass.horizontal(600.0))
        assertEquals(SizeClass.COMPACT, SizeClass.vertical(479.9))
        assertEquals(SizeClass.REGULAR, SizeClass.vertical(480.0))
    }

    /**
     * Most foldables report their hinge as a line with no width. It is still
     * a fold down the middle of the window, where an intersection that wanted
     * an area in common would have lost it.
     */
    @Test
    fun `a hinge with no width inside the window divides it`() {
        val window = Size(707.0, 823.0)
        val hinge = Region(PageRect(353.5, 0.0, 0.0, 823.0), isActive = false)
        assertTrue(hinge.isVertical)
        val signals = Signals.of(window, listOf(hinge))
        assertEquals(353.5, signals.divider!!, 0.0)
        assertEquals(Pose.FLAT, signals.pose)
        assertEquals(Pose.BOOK, Signals.of(window, listOf(hinge.copy(isActive = true))).pose)
    }

    /** A window beside another in split screen can have the hinge on its edge, and then it divides nothing. */
    @Test
    fun `a hinge on the window's edge does not divide it`() {
        val window = Size(707.0, 823.0)
        for (x in listOf(0.0, 707.0)) {
            val edge = Region(PageRect(x, 0.0, 0.0, 823.0), isActive = false)
            assertNull("hinge at $x", AdaptiveLayout.verticalFold(listOf(edge), PageRect(0.0, 0.0, window.width, window.height)))
            assertNull("hinge at $x", Signals.of(window, listOf(edge)).divider)
        }
    }

    /**
     * What real devices report, as WindowManager would hand them in, in dp at
     * their default display size. Only an inner display held like a book,
     * with both size classes regular, is divided; a tablet, a cover display
     * and a flip phone never are.
     */
    @Test
    fun `the devices, as they report themselves`() {
        data class Device(val name: String, val window: Size, val folds: List<Region>, val divider: Double?)
        fun hinge(x: Double, height: Double) = Region(PageRect(x, 0.0, 0.0, height), isActive = false)
        val devices = listOf(
            Device("Galaxy Z Fold 6, inner", Size(707.0, 823.0), listOf(hinge(353.5, 823.0)), 353.5),
            Device("Galaxy Z Fold 5, inner", Size(690.0, 829.0), listOf(hinge(345.0, 829.0)), 345.0),
            Device("Galaxy Z Fold 4, inner", Size(673.0, 841.0), listOf(hinge(336.5, 841.0)), 336.5),
            Device("Pixel Fold, inner, held wide", Size(841.0, 701.0), listOf(hinge(420.5, 701.0)), 420.5),
            Device("Pixel 9 Pro Fold, inner", Size(791.0, 820.0), listOf(hinge(395.5, 820.0)), 395.5),
            // Turned, the hinge runs across: no spread, and a table pose when bent.
            Device("Galaxy Z Fold 6, inner, turned", Size(823.0, 707.0), listOf(Region(PageRect(0.0, 353.5, 823.0, 0.0), false)), null),
            Device("Galaxy Z Fold 6, cover", Size(369.0, 905.0), emptyList(), null),
            Device("Pixel Fold, cover", Size(411.0, 797.0), emptyList(), null),
            Device("Galaxy Z Flip 6, open", Size(412.0, 1006.0), listOf(Region(PageRect(0.0, 503.0, 412.0, 0.0), false)), null),
            Device("Pixel Tablet", Size(1280.0, 800.0), emptyList(), null),
            Device("Pixel 9 Pro, sideways", Size(916.0, 412.0), emptyList(), null),
        )
        for (device in devices) {
            assertEquals(device.name, device.divider, Signals.of(device.window, device.folds).divider)
        }
    }
}
