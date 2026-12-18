package com.benjaminissa.issareader.app.ui.shell

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.render.PageRect

/**
 * A foldable's display, for a test: the signals WindowManager would hand the
 * app for a window the size of this box, with its hinge down the middle — or
 * across it, held the other way — as a line with no width, the way a Galaxy Z
 * Fold or a Pixel Fold reports it.
 *
 * Robolectric has no WindowManager extensions, so nothing reports a fold on
 * its own; this is what `ProvideAdaptiveSignals` publishes on a real one.
 */
object FoldedDisplay {
    fun signals(
        window: AdaptiveLayout.Size,
        halfOpened: Boolean = false,
        across: Boolean = false,
    ): AdaptiveLayout.Signals {
        val hinge = if (across) {
            PageRect(0.0, window.height / 2, window.width, 0.0)
        } else {
            PageRect(window.width / 2, 0.0, 0.0, window.height)
        }
        return AdaptiveLayout.Signals.of(window, listOf(AdaptiveLayout.Region(hinge, isActive = halfOpened)))
    }
}

/**
 * [content] on a foldable's display the size of the space it is given, open
 * flat unless [halfOpened], its hinge down the middle unless [across].
 */
@Composable
fun FoldedDisplay(halfOpened: Boolean = false, across: Boolean = false, content: @Composable () -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize(), propagateMinConstraints = true) {
        val window = AdaptiveLayout.Size(maxWidth.value.toDouble(), maxHeight.value.toDouble())
        CompositionLocalProvider(LocalAdaptiveSignals provides FoldedDisplay.signals(window, halfOpened, across)) {
            content()
        }
    }
}
