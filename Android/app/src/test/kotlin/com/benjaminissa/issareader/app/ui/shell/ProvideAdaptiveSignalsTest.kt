package com.benjaminissa.issareader.app.ui.shell

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.window.layout.FoldingFeature
import androidx.window.testing.layout.FoldingFeature
import androidx.window.testing.layout.TestWindowLayoutInfo
import androidx.window.testing.layout.WindowLayoutInfoPublisherRule
import com.benjaminissa.issareader.render.AdaptiveLayout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * What WindowManager says reaches the app (1.12.1): a fold it publishes for
 * the activity's window is in [LocalAdaptiveSignals] below
 * [ProvideAdaptiveSignals], in dp, with the window it was read in. Through
 * window-testing's publisher, which stands in for a foldable's extensions.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w707dp-h823dp-xxhdpi")
class ProvideAdaptiveSignalsTest {
    private val publisher = WindowLayoutInfoPublisherRule()
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule val rules: RuleChain = RuleChain.outerRule(publisher).around(compose)

    private var seen: AdaptiveLayout.Signals = AdaptiveLayout.Signals.NONE

    private fun show() {
        compose.setContent { ProvideAdaptiveSignals { seen = LocalAdaptiveSignals.current } }
        compose.waitForIdle()
    }

    @Test
    fun `a hinge open flat reaches the composition, inactive, and divides the window`() {
        show()
        val feature = FoldingFeature(compose.activity, state = FoldingFeature.State.FLAT, orientation = FoldingFeature.Orientation.VERTICAL)
        publisher.overrideWindowLayoutInfo(TestWindowLayoutInfo(listOf(feature)))
        compose.waitForIdle()
        val fold = seen.folds.single()
        assertTrue(fold.isVertical)
        assertEquals(false, fold.isActive)
        assertEquals(AdaptiveLayout.Pose.FLAT, seen.pose)
        assertEquals("the window, in dp", 707.0, seen.window.width, 1.0)
        assertEquals("the hinge, down the middle", seen.window.width / 2, seen.divider!!, 1.0)
    }

    @Test
    fun `partly folded across, it is the table`() {
        show()
        val feature = FoldingFeature(compose.activity, state = FoldingFeature.State.HALF_OPENED, orientation = FoldingFeature.Orientation.HORIZONTAL)
        publisher.overrideWindowLayoutInfo(TestWindowLayoutInfo(listOf(feature)))
        compose.waitForIdle()
        assertEquals(AdaptiveLayout.Pose.TABLE, seen.pose)
        assertTrue(seen.folds.single().isActive)
    }

    @Test
    fun `no fold, as every phone says, is the window alone`() {
        show()
        publisher.overrideWindowLayoutInfo(TestWindowLayoutInfo(emptyList()))
        compose.waitForIdle()
        assertTrue(seen.folds.isEmpty())
        assertEquals(null, seen.divider)
    }
}
