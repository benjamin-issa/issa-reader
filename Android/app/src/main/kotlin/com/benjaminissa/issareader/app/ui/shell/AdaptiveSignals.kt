package com.benjaminissa.issareader.app.ui.shell

import androidx.compose.runtime.compositionLocalOf
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.render.PageRect

/**
 * What the window says about itself: its size, and the folds Jetpack
 * WindowManager reports across it (1.12.1). [AdaptiveLayout.Signals.NONE]
 * wherever nothing provides it, which is every test that draws a screen by
 * itself and every device without a hinge, so the layouts a foldable gets are
 * reached only through what a foldable reports.
 */
val LocalAdaptiveSignals = compositionLocalOf { AdaptiveLayout.Signals.NONE }

/**
 * WindowManager's word, made the app's: a window in pixels, and its folds,
 * into [AdaptiveLayout.Signals] in dp. Ported from `AdaptiveSignals.swift`'s
 * reading of the scene, which on Android is this one call.
 *
 * A fold open flat (FLAT) is present but not in force; partly folded
 * (HALF_OPENED) it is. The window is stamped at each reading, so that folds
 * read in the window before a fold, an unfold or a turn are known for what
 * they are ([com.benjaminissa.issareader.render.ReaderLayout.resolve] drops
 * them).
 */
object AdaptiveSignalsAdapter {
    /**
     * A fold as WindowManager reports it: its bounds in the window's pixels,
     * and whether it is partly folded.
     */
    data class Fold(val left: Int, val top: Int, val right: Int, val bottom: Int, val halfOpened: Boolean)

    /** Pixels to dp, the one conversion everything here goes through. */
    fun dp(px: Int, density: Float): Double = if (density > 0f) px.toDouble() / density else px.toDouble()

    /** The signals for a window [widthPx] by [heightPx], at [density], with [folds] across it. */
    fun signals(widthPx: Int, heightPx: Int, density: Float, folds: List<Fold>): AdaptiveLayout.Signals {
        val window = AdaptiveLayout.Size(dp(widthPx, density), dp(heightPx, density))
        val regions = folds.map { fold ->
            AdaptiveLayout.Region(
                PageRect(
                    x = dp(fold.left, density),
                    y = dp(fold.top, density),
                    width = dp(fold.right - fold.left, density),
                    height = dp(fold.bottom - fold.top, density),
                ),
                isActive = fold.halfOpened,
            )
        }
        return AdaptiveLayout.Signals.of(window, regions)
    }
}
