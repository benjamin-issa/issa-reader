package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Matrix
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.reader.PageSnapshot
import com.benjaminissa.issareader.render.PageCurl
import com.benjaminissa.issareader.render.PageTurn
import com.benjaminissa.issareader.render.android.PageDrawing

/**
 * The page track when the reader turns by Curl: the top page folding over
 * where it lies, drawn by us, since Android has nothing like the iPhone's
 * `UIPageViewController` curl (`PageCurlView`).
 *
 * The turner is Cover's in every respect — which page is on top, when the
 * model commits, how far through the turn the page is — and [PageCurl] says
 * where the fold is. Each page is recorded once into a layer of its own and
 * every frame replays it, cut and mirrored, so a turn lays no text out again:
 *
 * 1. the page beneath, whole;
 * 2. the top page, cut to the part that has not turned;
 * 3. the shadow the lifted page casts on the page beneath, darkest along the
 *    crease;
 * 4. the faint shadow the flap's free edges cast on the page under them;
 * 5. the flap: the top page mirrored across the crease, cut to where it now
 *    lies, washed in the paper's colour so that its ink shows through faintly,
 *    as it does through paper, and lit along the crest and shaded towards its
 *    edge so that it reads as curved.
 *
 * At rest it draws the page exactly as the other styles' slots do, and the
 * caller's accessibility node stands over it as over them. Never in E-Ink mode,
 * whose turns are all None (`PageTurn.effectiveStyle`), so none of the
 * translucency below can reach a panel.
 */
@Composable
internal fun PageCurlLayer(
    turner: PageTurner,
    live: PageSnapshot?,
    paper: Color,
    pageWidth: Dp,
    pageHeight: Dp,
    insets: PageInsets,
    modifier: Modifier,
) {
    val width = pageWidth + insets.leading + insets.trailing
    val height = pageHeight + insets.top + insets.bottom
    val time by rememberTurnClock(turner)

    // Three, so that the two pages of a turn and the one the next turn will
    // want are all kept: a commit swaps which page is the model's, and a
    // quick second turn starts from the page the first arrived at.
    val first = rememberGraphicsLayer()
    val second = rememberGraphicsLayer()
    val third = rememberGraphicsLayer()
    val sheets = remember(first, second, third) { CurlSheets(listOf(first, second, third)) }

    val scene = turner.scene
    val style = turner.style
    val other: PageSnapshot? = when (val page = scene?.other) {
        is PageTurner.Other.Page -> page.snapshot
        PageTurner.Other.Blank, null -> null
    }
    val liveArrives = scene?.liveIsArriving ?: false
    // Forward, the page on screen curls away over the next; back, the page
    // arriving uncurls over it. Cover's top page.
    val arrivingOnTop = scene?.let { PageTurn.placement(style, it.direction, 0.0, 1.0).arrivingOnTop } ?: false

    Spacer(
        modifier
            .size(width, height)
            .clipToBounds()
            .drawBehind {
                val frame = SheetFrame(
                    paper = paper,
                    left = insets.leading.roundToPx(),
                    top = insets.top.roundToPx(),
                    pageWidth = pageWidth.roundToPx(),
                    pageHeight = pageHeight.roundToPx(),
                )
                val livePage = sheets.layer(this, Sheet(live, frame))
                if (scene == null) {
                    drawLayer(livePage)
                    return@drawBehind
                }
                val otherPage = sheets.layer(this, Sheet(other, frame))
                val arriving = if (liveArrives) livePage else otherPage
                val leaving = if (liveArrives) otherPage else livePage
                val hold = turner.curlHold
                val shape = PageCurl.shape(
                    size.width.toDouble(), size.height.toDouble(),
                    turner.progress(time), scene.direction,
                    hold.corner, hold.lift * density,
                )
                drawCurl(
                    shape,
                    top = if (arrivingOnTop) arriving else leaving,
                    beneath = if (arrivingOnTop) leaving else arriving,
                    paper = paper,
                )
            },
    )
}

/** Where a page is drawn on its sheet, in pixels, and on what paper. */
private data class SheetFrame(val paper: Color, val left: Int, val top: Int, val pageWidth: Int, val pageHeight: Int)

/** One page as it is recorded: its snapshot, or none for a page still being laid out, which is blank paper. */
private data class Sheet(val snapshot: PageSnapshot?, val frame: SheetFrame)

/**
 * The pages a curl is drawn from, each recorded into a layer once and kept
 * while it would draw the same thing: the least recently used layer is the one
 * recorded over.
 */
private class CurlSheets(private val layers: List<GraphicsLayer>) {
    private val sheets = arrayOfNulls<Sheet>(layers.size)
    private val used = LongArray(layers.size)
    private var clock = 0L

    fun layer(scope: DrawScope, sheet: Sheet): GraphicsLayer {
        clock += 1
        val kept = sheets.indexOf(sheet)
        if (kept >= 0) {
            used[kept] = clock
            return layers[kept]
        }
        val slot = used.indices.minBy { used[it] }
        sheets[slot] = sheet
        used[slot] = clock
        val layer = layers[slot]
        with(scope) { layer.record { drawSheet(sheet) } }
        return layer
    }
}

/**
 * One page as its slot draws it at rest: the paper, and the page inside its
 * margins, cut to its own size — the same drawing [PageSurface] makes.
 */
private fun DrawScope.drawSheet(sheet: Sheet) {
    val frame = sheet.frame
    drawRect(frame.paper)
    val snapshot = sheet.snapshot ?: return
    val left = frame.left.toFloat()
    val top = frame.top.toFloat()
    clipRect(left, top, left + frame.pageWidth, top + frame.pageHeight) {
        translate(left, top) {
            drawIntoCanvas { canvas ->
                PageDrawing.draw(
                    canvas.nativeCanvas, snapshot.layout, snapshot.page, snapshot.marks(),
                    theme = null, style = snapshot.highlightStyle,
                )
            }
        }
    }
}

/** The curl itself, in the order the layer's own comment gives. */
private fun DrawScope.drawCurl(shape: PageCurl.Shape, top: GraphicsLayer, beneath: GraphicsLayer, paper: Color) {
    val fold = shape.fold
    if (fold == null) {
        // Nothing has turned: the top page lies as it does at rest.
        drawLayer(top)
        return
    }
    drawLayer(beneath)
    val stay = shape.stay.toPath()
    if (stay != null) clipPath(stay) { drawLayer(top) }

    val shading = shape.shading.toFloat()
    val middle = fold.middle.toOffset()
    val normal = Offset(fold.normal.x.toFloat(), fold.normal.y.toFloat())
    val turned = shape.turned.toPath()
    if (turned != null && shading > 0) {
        clipPath(turned) {
            drawRect(
                Brush.linearGradient(
                    0f to Color.Black.copy(alpha = (PageCurl.FOLD_SHADOW_OPACITY * shading).toFloat()),
                    1f to Color.Black.copy(alpha = 0f),
                    start = middle,
                    end = middle + normal * PageCurl.FOLD_SHADOW_WIDTH.dp.toPx(),
                ),
            )
        }
    }

    val flap = shape.flap.toPath() ?: return
    if (stay != null && shading > 0) {
        // Three steps out from under the flap, each a third as dark, for a
        // soft edge without a blur.
        val step = PageCurl.FLAP_SHADOW_WIDTH.dp.toPx() / 3
        val ink = Color.Black.copy(alpha = (PageCurl.FLAP_SHADOW_OPACITY * shading / 3).toFloat())
        clipPath(stay) {
            for (i in 1..3) {
                val away = normal * (-step * i)
                translate(away.x, away.y) { drawPath(flap, ink) }
            }
        }
    }
    clipPath(flap) {
        withTransform({ transform(shape.reflection.toMatrix()) }) { drawLayer(top) }
        drawRect(paper.copy(alpha = PageCurl.BACK_WASH.toFloat()))
        val tip = middle - normal * fold.depth.toFloat()
        drawRect(
            Brush.linearGradient(
                0f to Color.White.copy(alpha = (PageCurl.CREST_LIGHT * shading).toFloat()),
                PageCurl.CREST_REACH.toFloat() to Color.Transparent,
                1f to Color.Black.copy(alpha = (PageCurl.EDGE_SHADE * shading).toFloat()),
                start = middle,
                end = tip,
            ),
        )
    }
}

private fun PageCurl.Point.toOffset() = Offset(x.toFloat(), y.toFloat())

/** The polygon as a closed path, or `null` when it is empty. */
private fun List<PageCurl.Point>.toPath(): Path? {
    if (size < 3) return null
    return Path().apply {
        moveTo(this@toPath[0].x.toFloat(), this@toPath[0].y.toFloat())
        for (i in 1 until this@toPath.size) lineTo(this@toPath[i].x.toFloat(), this@toPath[i].y.toFloat())
        close()
    }
}

/** The same map as Compose's matrix: `x′ = a·x + c·y + tx` is ScaleX, SkewX and TranslateX. */
private fun PageCurl.Affine.toMatrix(): Matrix = Matrix().apply {
    values[Matrix.ScaleX] = a.toFloat()
    values[Matrix.SkewY] = b.toFloat()
    values[Matrix.SkewX] = c.toFloat()
    values[Matrix.ScaleY] = d.toFloat()
    values[Matrix.TranslateX] = tx.toFloat()
    values[Matrix.TranslateY] = ty.toFloat()
}
