package com.benjaminissa.issareader.app.ui.reader

import android.content.Context
import android.view.accessibility.AccessibilityManager
import androidx.compose.foundation.focusable
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import com.benjaminissa.issareader.app.reader.PageMove
import com.benjaminissa.issareader.app.reader.ReaderLinks
import com.benjaminissa.issareader.app.reader.ReaderModel
import kotlinx.coroutines.flow.drop

/** Whether TalkBack is reading the screen by touch, now. */
@Composable
internal fun rememberTouchExploration(): Boolean {
    val context = LocalContext.current
    val manager = remember(context) { context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager }
    var exploring by remember(manager) { mutableStateOf(manager?.isTouchExplorationEnabled == true) }
    DisposableEffect(manager) {
        val listener = AccessibilityManager.TouchExplorationStateChangeListener { exploring = it }
        manager?.addTouchExplorationStateChangeListener(listener)
        onDispose { manager?.removeTouchExplorationStateChangeListener(listener) }
    }
    return exploring
}

/**
 * Brings TalkBack back to the page when a note closes. What it was reading is
 * gone, and left to itself it starts again at the top of the screen.
 *
 * TalkBack follows the input focus, so the page takes that, and only while
 * TalkBack is on: the page is not a stop for a keyboard, which has keys of its
 * own for turning it.
 */
@Composable
internal fun Modifier.takesFocusAfterNote(links: ReaderLinks): Modifier {
    if (!rememberTouchExploration()) return this
    val page = remember { FocusRequester() }
    val focus = LocalFocusManager.current
    LaunchedEffect(links) {
        snapshotFlow { links.note != null }.drop(1).collect { open ->
            if (open) focus.clearFocus(force = true) else runCatching { page.requestFocus() }
        }
    }
    return focusRequester(page).focusable()
}

/** Says where a followed link has come to, as a page turned by TalkBack does. The page's own words change under it without a sound. */
@Composable
internal fun LinkAnnouncements(model: ReaderModel) {
    if (!rememberTouchExploration()) return
    val view = LocalView.current
    LaunchedEffect(model, view) {
        snapshotFlow { model.landing }.drop(1).collect {
            @Suppress("DEPRECATION")
            if (it?.reason == PageMove.LINK) view.announceForAccessibility(model.spokenPagePosition)
        }
    }
}
