package com.benjaminissa.issareader.app

import android.content.Context
import android.graphics.Color
import android.os.Build
import android.os.Looper
import android.util.TypedValue
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.core.view.WindowCompat
import androidx.core.view.children
import androidx.test.core.app.ApplicationProvider
import com.benjaminissa.issareader.testing.Fixtures
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.util.ReflectionHelpers

/**
 * The window edge to edge, set up by `drawEdgeToEdge` (`SystemBars.kt`) now
 * that AndroidX's `enableEdgeToEdge()` is gone: Google Play warned about the
 * deprecated calls it reached (1.12.1).
 *
 * Each style through the real activity, on Android 11 (the Boox Palma's, and
 * the oldest the app runs on), 14 (the last that reads the theme's bar
 * colours) and 16: the content laid out under the bars, the icons drawn for
 * the appearance, the scrim behind three-button navigation kept where the
 * helper kept it, the cutout mode the helper chose, and no trace of the helper
 * itself. What the bars look like on a screen is the emulator's to show; these
 * hold the window to the settings that draw them.
 */
@RunWith(RobolectricTestRunner::class)
@Config(application = LaunchTestApplication::class, sdk = [30, 34, 36])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SystemBarsTest {
    @get:Rule val compose = createEmptyComposeRule()

    private val application: IssaApplication get() = ApplicationProvider.getApplicationContext<Context>() as IssaApplication

    private var controller: ActivityController<MainActivity>? = null

    @After
    fun tearDown() {
        controller?.pause()?.stop()?.destroy()
        application.graph.settings.einkMode = false
    }

    /** Started from the launcher in the style asked for, as a phone starts it. */
    private fun launch(eink: Boolean): Window {
        application.graph.settings.einkMode = eink
        val launcher = application.packageManager.getLaunchIntentForPackage(application.packageName)!!
        val launched = Robolectric.buildActivity(MainActivity::class.java, launcher).setup()
        controller = launched
        repeat(3) {
            shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
        }
        return launched.get().window
    }

    @Test
    fun `the ordinary style draws under the bars with dark icons on a light appearance`() {
        val window = launch(eink = false)
        assertEdgeToEdge(window)
        assertIcons(window, light = true)
        assertTrue("three-button navigation keeps the system's scrim, as the helper's default did", window.isNavigationBarContrastEnforced)
    }

    @Test
    @Config(qualifiers = "night")
    fun `the ordinary style draws light icons on a dark appearance`() {
        val window = launch(eink = false)
        assertEdgeToEdge(window)
        assertIcons(window, light = false)
        assertTrue("three-button navigation keeps the system's scrim, as the helper's default did", window.isNavigationBarContrastEnforced)
    }

    @Test
    fun `E-Ink mode draws dark icons on nothing`() {
        val window = launch(eink = true)
        assertEdgeToEdge(window)
        assertIcons(window, light = true)
        assertFalse("E-Ink mode's paper has no scrim behind the buttons, as the helper's light style left it", window.isNavigationBarContrastEnforced)
    }

    @Test
    @Config(qualifiers = "night")
    fun `E-Ink mode keeps dark icons on a dark appearance, since its paper is white in both`() {
        val window = launch(eink = true)
        assertEdgeToEdge(window)
        assertIcons(window, light = true)
        assertFalse("E-Ink mode's paper has no scrim behind the buttons, as the helper's light style left it", window.isNavigationBarContrastEnforced)
    }

    /**
     * What every style shares: content under the bars, the bars transparent
     * where the platform still reads a colour, no scrim behind the status bar,
     * every edge of a cutout, and none of the helper's set-up in the decor.
     */
    @Suppress("DEPRECATION")
    private fun assertEdgeToEdge(window: Window) {
        assertFalse("the content is laid out under the bars", ReflectionHelpers.getField<Boolean>(window, "mDecorFitsSystemWindows"))
        assertEquals(
            "the window reaches into a cutout on every edge",
            WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS,
            window.attributes.layoutInDisplayCutoutMode,
        )
        assertFalse("the status bar has no scrim", window.isStatusBarContrastEnforced)
        if (Build.VERSION.SDK_INT < 35) {
            // From the theme, which Android 11 to 14 read for the colours.
            assertEquals("the status bar is transparent", Color.TRANSPARENT, window.statusBarColor)
            assertEquals("the navigation bar is transparent", Color.TRANSPARENT, window.navigationBarColor)
        }
        // Android 15 and later draw no colour behind either bar and report
        // none, but still give three-button navigation its translucent scrim
        // only when the theme's navigation bar colour is transparent (seen on
        // the API 36 emulator), so the theme itself is held on every version.
        val navigationBar = TypedValue()
        assertTrue(window.context.theme.resolveAttribute(android.R.attr.navigationBarColor, navigationBar, true))
        assertEquals("the theme's navigation bar colour is transparent", Color.TRANSPARENT, navigationBar.data)
        val helper = (window.decorView as ViewGroup).children.filter { it.tag?.javaClass?.name.orEmpty().startsWith("androidx.activity.EdgeToEdge") }
        assertEquals("AndroidX's helper leaves a view of its own in the decor; nothing may", 0, helper.count())
    }

    private fun assertIcons(window: Window, light: Boolean) {
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        assertEquals("status bar icons for a light appearance", light, bars.isAppearanceLightStatusBars)
        assertEquals("navigation bar icons for a light appearance", light, bars.isAppearanceLightNavigationBars)
    }

    /**
     * The same rule the release script holds the bundle to (its edge-to-edge
     * guard), held earlier and on the sources: no module calls the helper, sets
     * a bar colour or asks for the short-edges cutout mode. Comments may name
     * them, as `SystemBars.kt`'s does.
     */
    @Test
    @Config(sdk = [36])
    fun `no module's own code calls the helper, sets a bar colour or asks for short edges`() {
        val forbidden = Regex("""\benableEdgeToEdge\s*\(|\.(statusBarColor|navigationBarColor)\s*=|\bset(StatusBar|NavigationBar)Color\s*\(|LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES""")
        val android = java.io.File(Fixtures.repoRoot, "Android")
        val sources = android.listFiles().orEmpty()
            .map { java.io.File(it, "src/main") }
            .filter { it.isDirectory }
            .flatMap { main -> main.walkTopDown().filter { it.isFile && (it.extension == "kt" || it.extension == "java") }.toList() }
        assertTrue("no sources found under ${android.path}", sources.size > 50)
        val found = sources.flatMap { file ->
            file.readLines().mapIndexedNotNull { index, line ->
                val code = line.substringBefore("//").trim()
                if (code.startsWith("*") || code.startsWith("/*")) return@mapIndexedNotNull null
                if (forbidden.containsMatchIn(code)) "${file.relativeTo(android)}:${index + 1}: ${line.trim()}" else null
            }
        }
        assertEquals("draw edge to edge through SystemBars.kt:\n${found.joinToString("\n")}", emptyList<String>(), found)
    }
}
