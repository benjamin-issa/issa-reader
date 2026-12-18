package com.benjaminissa.issareader.app.ui.shell

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import androidx.window.layout.WindowLayoutInfo
import androidx.window.layout.WindowMetrics
import androidx.window.layout.WindowMetricsCalculator
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.render.PageRect
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map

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

/**
 * Publishes [LocalAdaptiveSignals] below it, from WindowManager's word about
 * the activity's window: around `IssaRoot`, which is the window's size. Read
 * afresh at each word WindowManager sends — a fold, an unfold, a turn, a
 * resize — and stamped with the window it was read in.
 *
 * Where nothing reports a fold, as on every phone and tablet, the window
 * alone, which no layout divides.
 */
@Composable
fun ProvideAdaptiveSignals(content: @Composable () -> Unit) {
    val context = LocalContext.current
    val activity = remember(context) { context.adaptiveActivity() }
    val signals by produceState(AdaptiveLayout.Signals.NONE, activity) {
        if (activity == null) return@produceState
        AdaptiveSignalsAdapter.signals(activity).collect { value = it }
    }
    CompositionLocalProvider(LocalAdaptiveSignals provides signals, content)
}

/** WindowManager's word for [activity]'s window, as signals, each time it changes. */
fun AdaptiveSignalsAdapter.signals(activity: Activity): Flow<AdaptiveLayout.Signals> =
    WindowInfoTracker.getOrCreate(activity).windowLayoutInfo(activity).map { info ->
        signals(WindowMetricsCalculator.getOrCreate().computeCurrentWindowMetrics(activity), info)
    }

/** One reading: the window's metrics, and the folds across it. */
fun AdaptiveSignalsAdapter.signals(metrics: WindowMetrics, info: WindowLayoutInfo): AdaptiveLayout.Signals {
    val folds = info.displayFeatures.filterIsInstance<FoldingFeature>().map { feature ->
        val bounds = feature.bounds
        AdaptiveSignalsAdapter.Fold(
            bounds.left, bounds.top, bounds.right, bounds.bottom,
            halfOpened = feature.state == FoldingFeature.State.HALF_OPENED,
        )
    }
    return signals(metrics.bounds.width(), metrics.bounds.height(), metrics.density, folds)
}

private tailrec fun Context.adaptiveActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.adaptiveActivity()
    else -> null
}
