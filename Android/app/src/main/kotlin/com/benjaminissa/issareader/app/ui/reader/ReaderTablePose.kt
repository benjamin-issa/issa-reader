package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.NowPlayingController
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.placeTitle
import com.benjaminissa.issareader.app.ui.player.NarrationFromPage
import com.benjaminissa.issareader.app.ui.player.PlayerArrangement
import com.benjaminissa.issareader.app.ui.player.PlayerView
import com.benjaminissa.issareader.app.ui.player.readerOwnsPlayback
import com.benjaminissa.issareader.render.PageRect
import com.benjaminissa.issareader.ui.color

/**
 * Takes every touch on the table pose from the page beneath it, which is
 * still there, keeping its place, but hidden. A background takes no touch in
 * Compose, as SwiftUI's does, so without this a tap on the fold, beside the
 * player or between its controls fell through to the page and turned it, a
 * long press selected hidden text, and a tap low down could reach the
 * footer's buttons.
 *
 * Being hit is what stops the page: Compose asks the topmost sibling a touch
 * lands on and no other. The presses and lifts the pose's own controls left
 * are consumed as well, after them, so nothing it sits in takes them either.
 * A move is left alone: consuming one would cancel a control's own tap
 * part-way through a press.
 */
private fun Modifier.blocksThePageBeneath(): Modifier = pointerInput(Unit) {
    awaitPointerEventScope {
        while (true) {
            val event = awaitPointerEvent(PointerEventPass.Main)
            for (change in event.changes) {
                if (change.pressed != change.previousPressed) change.consume()
            }
        }
    }
}

/**
 * A foldable propped open like a laptop, on a narrated book (1.12.1): the
 * sentence being read, large, on the upright half, and the whole player on the
 * flat half below the fold, where a press is steady. Over the page rather than
 * instead of it, so the page keeps its place and comes back as it was when the
 * phone is opened flat. Swift's `tablePose` in `ReaderView.swift`.
 *
 * @param fold the fold across the window, in its coordinates, from
 *   `ReaderLayout.tableFold`.
 * @param top where the passage starts: below the top bar, which stays over it.
 * @param play what Play does for this book: the reader's own transport.
 */
@Composable
internal fun ReaderTablePose(
    model: ReaderModel,
    environment: ReaderEnvironment,
    fold: PageRect,
    top: Dp,
    play: suspend () -> Unit,
    modifier: Modifier = Modifier,
) {
    val nowPlaying = environment.nowPlaying ?: remember(environment) { NowPlayingController(environment.appScope) }
    // By the player sheet's rule: while the audiobook engine holds this book
    // it is what plays, so the player shows it and acts on it, with no place
    // from the page.
    val app = environment.app
    val readerOwnsPlayback = app == null || app.readerOwnsPlayback(model)
    Column(
        modifier
            .fillMaxSize()
            .background(model.style.theme.background.color)
            .blocksThePageBeneath()
            .testTag("reader.tablePose"),
    ) {
        NarratedPassageView(
            model,
            Modifier
                .fillMaxWidth()
                .height(maxOf(fold.minY, 0.0).dp)
                // The passage stands over the page, so it takes the tap that
                // brings the tools back; without it a reader who hid them had
                // no way back to Back.
                .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { model.toggleChrome() }
                .padding(top = top),
        )
        Spacer(Modifier.height((fold.maxY - fold.minY).dp))
        PlayerView(
            book = model.book,
            session = environment.app?.session,
            coordinator = if (readerOwnsPlayback) model.readalong else app?.playback,
            chapterTitle = if (readerOwnsPlayback) model.placeTitle else app?.playbackChapterTitle,
            settings = environment.settings,
            nowPlaying = nowPlaying,
            // Before narration has started the coordinator holds nothing, so
            // the player is told where Play would begin and given the
            // footer's own Play to begin there.
            fromPage = NarrationFromPage(
                pending = { if (readerOwnsPlayback) model.pendingNarrationStart else null },
                start = play,
                cue = { model.cueNarration(it) },
            ),
            arrangement = PlayerArrangement.LANDSCAPE,
        )
    }
}
