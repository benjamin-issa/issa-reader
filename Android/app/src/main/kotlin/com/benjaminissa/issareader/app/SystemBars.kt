package com.benjaminissa.issareader.app

import android.app.Activity
import android.content.res.Configuration
import android.view.WindowManager
import androidx.core.view.WindowCompat

/**
 * The window drawn edge to edge, under the status and navigation bars, set up
 * here rather than by AndroidX's `enableEdgeToEdge()`.
 *
 * That helper reaches `Window.setStatusBarColor`, `Window.setNavigationBarColor`
 * and `LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES`, which Android 15 deprecated,
 * and Google Play warns about all three even though the app's Android 11 and
 * later never ran the last. This does what the helper did for the app's two
 * styles on Android 11 to 16, without them:
 *
 * - The content is laid out under the bars.
 * - The bars are transparent, as the theme says (`values/themes.xml`). From
 *   Android 15 the platform draws no colour behind them, so `values-v35`
 *   keeps only the navigation bar's, which still decides whether
 *   three-button navigation gets its scrim.
 * - The status bar has no scrim of its own, the theme's
 *   `enforceStatusBarContrast` on Android 11 to 14 and the platform's default
 *   after.
 * - Three-button navigation keeps the system's translucent scrim behind its
 *   buttons in the ordinary style, as the helper's default asked. E-Ink mode
 *   has none: its paper is white whatever the system's appearance, as the
 *   helper's light style left it.
 * - The icons are dark on a light appearance and light on a dark one, by the
 *   system's dark theme; in E-Ink mode they are always dark.
 * - The window reaches into a display cutout on every edge, the mode the
 *   helper chose from Android 11.
 *
 * Called once, from `onCreate`, before the window is shown. The helper also
 * set itself up again on a configuration change; nothing here needs that,
 * since a change of dark theme recreates the activity (the manifest does not
 * take `uiMode` itself), and setting the icons again on any other change would
 * undo the reader's, which draws them for the page's colour (`ImmersiveBars`).
 */
internal fun Activity.drawEdgeToEdge(eink: Boolean) {
    // Created first, so the decor's own set-up cannot overwrite what follows.
    val decor = window.decorView
    WindowCompat.setDecorFitsSystemWindows(window, false)
    window.isNavigationBarContrastEnforced = !eink
    val dark = !eink && resources.configuration.isNightModeActive()
    WindowCompat.getInsetsController(window, decor).apply {
        isAppearanceLightStatusBars = !dark
        isAppearanceLightNavigationBars = !dark
    }
    window.attributes = window.attributes.apply {
        layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
    }
}

/** The system's dark theme, read as the helper read it: from the night bits of the UI mode. */
private fun Configuration.isNightModeActive(): Boolean =
    uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
