package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.render.LookUpTerm
import com.benjaminissa.issareader.render.PageTurn
import com.benjaminissa.issareader.render.ReaderLayout
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.color
import kotlinx.coroutines.flow.drop

/** The page, its gestures, the selection's capsule and the footer: everything that exists once the book is open. */
@Composable
internal fun PageContent(
    model: ReaderModel,
    environment: ReaderEnvironment,
    turner: PageTurner,
    pageWidth: Dp,
    pageHeight: Dp,
    spread: ReaderLayout.Spread?,
    windowWidth: Dp,
    footerLift: Dp,
    topLift: Dp,
    verticalMargin: Dp,
    reduceMotion: Boolean,
    marginPreview: MarginPreview,
    onSheet: (ReaderSheetKind) -> Unit,
    onOpenPlayer: () -> Unit,
    onAskAbout: (() -> Unit)? = null,
    onLookUp: ((LookUpTerm) -> Unit)? = null,
) {
    val settings = environment.settings
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val margin = model.style.pageMargin.dp
    val fillsScreen = model.style.fillsScreen
    // Each page carries its margins with it, so a turning page takes the whole
    // width of the reader across rather than being cut by a margin that stays
    // put. No top margin: the top bar's reserve stands in for it.
    val pageInsets = PageInsets(top = 0.dp, leading = margin, bottom = if (fillsScreen) verticalMargin else margin, trailing = margin)
    val placement = PagePlacement(density, pageWidth, margin, spread, windowWidth)

    // A spread changes at once, whatever was chosen: a turn moves one page
    // across the width of one, and a spread is two.
    TurnerEffects(
        model, turner,
        style = PageTurn.effectiveStyle(settings.pageTurn, reduceMotion, spread = spread != null),
        width = if (spread != null) windowWidth else pageWidth + margin * 2,
        height = pageHeight + pageInsets.top + pageInsets.bottom,
    )
    // Turning the page dismisses a selection left behind on the old one, the
    // way scrolling does anywhere else — but only one left behind: a search
    // landing sets the page and its found text's selection together. Also on
    // a chapter change, which can land on the same page number.
    LaunchedEffect(model) {
        snapshotFlow { model.pageIndex to model.chapterIndex }.drop(1).collect { model.clearSelectionIfStale() }
    }
    // Land on the page being spoken, if the book carried on while the reader
    // was elsewhere in the app.
    LaunchedEffect(model) { model.syncToNarration() }
    // From whichever store this book's marks are kept in.
    LaunchedEffect(model) { model.loadAnnotations(model.loadStoredAnnotations?.invoke() ?: emptyList()) }

    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize()) {
            // The top bar's reserve, held whether or not the chrome is showing,
            // exactly as the footer holds its own — so toggling can never
            // re-paginate. It stands in for the page's top margin; with the
            // page filling the screen nothing stands in, so the margin is spent.
            Spacer(Modifier.height(if (fillsScreen) verticalMargin else readerBarHeight))
            ReaderPageContainer(
                model, turner, placement, pageWidth, pageHeight, pageInsets,
                spread = spread, windowWidth = windowWidth, scope = scope,
            ) {
                // The margins, drawn while the Aa sheet's control is moving them.
                MarginBandsOverlay(marginPreview, margin, reduceMotion, Modifier.matchParentSize(), spread = spread)
                // With the page filling the screen the footer is drawn over its bottom: lift what
                // hangs there clear of it, or the footer takes its taps.
                val clearOfFooter = if (fillsScreen && model.chromeVisible) readerBarHeight + footerLift else 0.dp
                WayBackPill(model, Modifier.align(Alignment.BottomCenter).padding(bottom = Metrics.spacing12 + clearOfFooter))
                if (model.selection != null) {
                    SelectionMenu(
                        model,
                        Modifier.align(Alignment.BottomCenter).padding(bottom = Metrics.spacing24 + clearOfFooter).testTag("reader.selectionMenu"),
                        onAsk = onAskAbout,
                        onLookUp = onLookUp,
                    )
                }
            }
            if (!fillsScreen) Footer(model, environment, onSheet = onSheet, onOpenPlayer = onOpenPlayer)
        }
        // Over the last lines, and only while the controls show: a footer
        // that stayed composed while hidden would swallow every tap, swipe
        // and selection that began on them.
        if (fillsScreen && model.chromeVisible) {
            Footer(
                model, environment, onSheet = onSheet, onOpenPlayer = onOpenPlayer,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = footerLift)
                    .background(model.style.theme.ground(0.94).color)
                    .testTag("reader.footer"),
            )
        }
        ReaderNotices(
            model, environment,
            Modifier.align(Alignment.TopCenter).padding(top = topLift + readerBarHeight + Metrics.spacing12),
        )
    }
}
