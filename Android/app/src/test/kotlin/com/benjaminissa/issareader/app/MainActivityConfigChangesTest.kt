package com.benjaminissa.issareader.app

import android.content.ComponentName
import android.content.Context
import android.content.pm.ActivityInfo
import android.os.Looper
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ApplicationProvider
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.abs

/**
 * A fold, an unfold, a turn or a resize is the activity's own to handle
 * (1.12.1): the manifest says so, and the activity that was showing is the
 * one still showing afterwards, laid out at the new size. Before, each one
 * recreated it, and an open book outside narration was opened again from the
 * saved position behind a spinner.
 *
 * Beside `AppLaunchTest`, on its application: the app started as a phone
 * starts it.
 */
@RunWith(RobolectricTestRunner::class)
@Config(application = LaunchTestApplication::class, qualifiers = "w369dp-h905dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MainActivityConfigChangesTest {
    @get:Rule val compose = createEmptyComposeRule()

    private val context: Context get() = ApplicationProvider.getApplicationContext()

    private var controller: ActivityController<MainActivity>? = null

    @After
    fun tearDown() {
        controller?.pause()?.stop()?.destroy()
    }

    private fun waitFor(what: String, condition: () -> Boolean) {
        val deadline = System.currentTimeMillis() + 20_000
        while (!condition()) {
            check(System.currentTimeMillis() < deadline) { "timed out waiting for $what" }
            shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            Thread.sleep(25)
        }
    }

    /** The sign-in screen's width, in dp, or null while it is not showing. */
    private fun signInWidth(): Float? {
        val nodes = compose.onAllNodes(hasTestTag("screen.signIn"), useUnmergedTree = true).fetchSemanticsNodes()
        val node = nodes.firstOrNull() ?: return null
        return node.size.width / context.resources.displayMetrics.density
    }

    @Test
    fun `the activity handles a fold, an unfold, a turn and a resize itself`() {
        val info = context.packageManager.getActivityInfo(ComponentName(context, MainActivity::class.java), 0)
        val handled = ActivityInfo.CONFIG_ORIENTATION or ActivityInfo.CONFIG_SCREEN_SIZE or
            ActivityInfo.CONFIG_SMALLEST_SCREEN_SIZE or ActivityInfo.CONFIG_SCREEN_LAYOUT or ActivityInfo.CONFIG_DENSITY
        assertEquals("every change a fold makes", handled, info.configChanges and handled)
        // And nothing else: these still restart the activity, as they always have.
        for (restarts in listOf(
            ActivityInfo.CONFIG_UI_MODE, ActivityInfo.CONFIG_FONT_SCALE, ActivityInfo.CONFIG_LOCALE,
            ActivityInfo.CONFIG_KEYBOARD, ActivityInfo.CONFIG_KEYBOARD_HIDDEN,
        )) {
            assertEquals("0x${Integer.toHexString(restarts)} is handled", 0, info.configChanges and restarts)
        }
    }

    /**
     * Opened and closed three times, from a cover display's size to an inner
     * display's and back: the same activity throughout, and the screen drawn
     * at each new width.
     */
    @Test
    fun `folding or unfolding keeps the activity`() {
        val launcher = context.packageManager.getLaunchIntentForPackage(context.packageName)!!
        val launched = Robolectric.buildActivity(MainActivity::class.java, launcher).setup().also { controller = it }
        waitFor("the sign-in screen") { signInWidth() != null }
        val activity = launched.get()
        repeat(3) { round ->
            for ((qualifiers, width) in listOf("+w707dp-h823dp" to 707f, "+w369dp-h905dp" to 369f)) {
                RuntimeEnvironment.setQualifiers(qualifiers)
                launched.configurationChange()
                waitFor("the sign-in screen at $width dp") { signInWidth()?.let { abs(it - width) <= 1f } == true }
                assertSame("round ${round + 1}: the activity was recreated", activity, launched.get())
                assertTrue(!activity.isDestroyed)
            }
        }
    }
}
