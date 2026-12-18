package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.ui.color

/**
 * Two pages of the chapter side by side, either side of the hinge: a
 * foldable's inner display held like a book (`ReaderLayout.Spread`, 1.12.1).
 * Ported from `ReaderSpreadView.swift`.
 *
 * The same [PageSurface]s the page track draws, from the same chapter layout,
 * so a spread is two pages of the pagination every other device has, not a
 * second one. It has no turn of its own: a spread turns at once
 * (`PageTurn.effectiveStyle(chosen, reduceMotion, spread)`).
 *
 * @param leftX where the left page's text box begins, in this view's coordinates; [rightX] the right one's.
 * @param width the whole spread, the window's width.
 * @param bottom the margin below the pages, as the page track keeps it.
 */
@Composable
fun ReaderSpreadView(
    model: ReaderModel,
    pageWidth: Dp,
    pageHeight: Dp,
    leftX: Dp,
    rightX: Dp,
    width: Dp,
    bottom: Dp,
    modifier: Modifier = Modifier,
) {
    // Read here, as the page track reads it, so a page re-flowed in place —
    // the same chapter and page number, different lines — redraws both.
    model.pageKey
    val left = model.currentSnapshot()
    val right = model.facingSnapshot()
    // Pages are physical, as the track's are: the left one is the first.
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        Box(
            modifier
                .size(width, pageHeight + bottom)
                .background(model.style.theme.background.color)
                .clipToBounds(),
        ) {
            if (left != null) PageSurface(left, pageWidth, pageHeight, Modifier.offset(x = leftX, y = 0.dp))
            if (right != null) PageSurface(right, pageWidth, pageHeight, Modifier.offset(x = rightX, y = 0.dp))
        }
    }
}
