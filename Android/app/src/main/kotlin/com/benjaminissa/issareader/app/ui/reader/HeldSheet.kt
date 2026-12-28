package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.dismiss
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.ui.Palette
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * How tall a sheet that holds its height is: half the screen, all of it, or
 * wherever a finger on its handle has it.
 *
 * Not Material's half-height state. That one lays a sheet out at its full
 * height and hangs the lower half off the screen, counting on a swipe over the
 * rows to pull it up. The Aa sheet turns that swipe off, so that its rows
 * scroll and the page stays in view above it, and then rows that fitted the
 * full height had nothing to scroll and the last of them could not be reached:
 * always in E-Ink mode, whose list is the shorter (a Boox Palma, 1.14.0).
 */
@Stable
internal class HeldSheetHeight {
    /** 0 at half the screen, 1 at all of it; below 0 on the way out. */
    private val pulled = Animatable(HALF)

    /** From half the screen to all of it, in pixels, once it has been laid out. */
    private var reach by mutableFloatStateOf(0f)

    val isFull: Boolean get() = pulled.targetValue == FULL

    /**
     * The sheet's content at the height it has now. Below half it is still
     * laid out at half and cut off, so that nothing in it moves as it leaves.
     *
     * @param below what lies under the content: the navigation bar's height.
     */
    fun bounding(below: Int): Modifier = Modifier.layout { measurable, constraints ->
        val full = constraints.maxHeight
        val half = (full - (full + below) / 2).coerceAtLeast(0)
        reach = (full - half).toFloat()
        val height = (half + pulled.value * reach).roundToInt().coerceIn(0, full)
        val shown = height.coerceAtLeast(half)
        val placeable = measurable.measure(constraints.copy(minHeight = shown, maxHeight = shown))
        layout(placeable.width, height) { placeable.place(0, 0) }
    }

    /** Follows a finger; [delta] is negative on the way up. */
    suspend fun drag(delta: Float) {
        if (reach > 0) pulled.snapTo((pulled.value - delta / reach).coerceAtMost(FULL))
    }

    /** @return false when the sheet was let go on its way out. */
    suspend fun release(velocity: Float, fling: Float, animated: Boolean): Boolean {
        val value = pulled.value
        val target = when {
            velocity <= -fling -> FULL
            velocity >= fling -> if (value > HALF) HALF else return false
            value > (FULL + HALF) / 2 -> FULL
            value < HALF - LETS_GO -> return false
            else -> HALF
        }
        moveTo(target, animated)
        return true
    }

    suspend fun toggle(animated: Boolean) = moveTo(if (isFull) HALF else FULL, animated)

    suspend fun moveTo(full: Boolean, animated: Boolean) = moveTo(if (full) FULL else HALF, animated)

    private suspend fun moveTo(target: Float, animated: Boolean) {
        if (animated) pulled.animateTo(target) else pulled.snapTo(target)
    }

    private companion object {
        const val HALF = 0f
        const val FULL = 1f

        /** How far below half the sheet is pulled before letting go closes it. */
        const val LETS_GO = 0.25f
    }
}

/**
 * The handle of a sheet that holds its height: dragged, tapped, or worked from
 * TalkBack's actions, it takes the sheet to its full height, back to half, and
 * away.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun HeldSheetHandle(height: HeldSheetHeight, onDismiss: () -> Unit) {
    val scope = rememberCoroutineScope()
    // E-Ink draws every frame of a move as a ghost of itself.
    val animated = !Palette.isEInk
    val fling = with(LocalDensity.current) { FLING.toPx() }
    val drag = rememberDraggableState { delta -> scope.launch { height.drag(delta) } }
    val full = height.isFull
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxWidth()
            .testTag("sheet.handle")
            .draggable(
                drag,
                Orientation.Vertical,
                onDragStopped = { velocity ->
                    scope.launch { if (!height.release(velocity, fling, animated)) onDismiss() }
                },
            )
            .clickable(onClickLabel = if (full) "Make smaller" else "Make taller") {
                scope.launch { height.toggle(animated) }
            }
            .semantics {
                contentDescription = "Sheet handle"
                if (full) {
                    collapse { scope.launch { height.moveTo(full = false, animated) }; true }
                } else {
                    expand { scope.launch { height.moveTo(full = true, animated) }; true }
                }
                dismiss { onDismiss(); true }
            },
    ) {
        BottomSheetDefaults.DragHandle(color = Palette.borderStrong)
    }
}

/** What lies under a sheet's content on the screen. */
@Composable
internal fun navigationBarHeight(): Int = WindowInsets.navigationBars.getBottom(LocalDensity.current)

@Composable
internal fun rememberHeldSheetHeight(): HeldSheetHeight = remember { HeldSheetHeight() }

/** Material's own threshold for a flung sheet. */
private val FLING = 125.dp
