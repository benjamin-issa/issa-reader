package com.benjaminissa.issareader.app.ui.personal

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.scoreCategories
import com.benjaminissa.issareader.app.ui.book.BookDetail
import com.benjaminissa.issareader.app.ui.book.FitsOrStacks
import com.benjaminissa.issareader.app.ui.book.stars
import com.benjaminissa.issareader.app.ui.settings.keyFieldColors
import com.benjaminissa.issareader.app.ui.settings.keyFieldShape
import com.benjaminissa.issareader.app.ui.shell.appModel
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.PersonalRating
import com.benjaminissa.issareader.core.model.RatingDimension
import com.benjaminissa.issareader.core.model.RatingDraft
import com.benjaminissa.issareader.ui.ButtonRow
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Overline
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.PaperRowFrame
import com.benjaminissa.issareader.ui.PaperSection
import com.benjaminissa.issareader.ui.SettingsFooter
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.Typography
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlinx.coroutines.launch

// What a reader thinks of a book: their stars, a score for each of their
// categories, and a review. `RatingViews.swift`.

/**
 * Five stars, to tap or only to look at.
 *
 * @param pitch the width each star is given. The gap between two is part of
 *   the target.
 * @param label what a star does, for TalkBack: "Rate 4 stars", "Plot, 4 stars".
 * @param clearing what a tap on the star already chosen does.
 * @param tap null where they are only to look at.
 */
@Composable
internal fun StarRow(
    rating: Double?,
    modifier: Modifier = Modifier,
    size: Dp = 17.dp,
    pitch: Dp = 44.dp,
    label: (Int) -> String = { "Rate ${stars(it)}" },
    clearing: String? = null,
    tap: ((Int) -> Unit)? = null,
) {
    Row(modifier) {
        for (star in 1..5) {
            val isCurrent = rating == star.toDouble()
            Box(
                if (tap == null) {
                    Modifier.width(pitch).clearAndSetSemantics {}
                } else {
                    Modifier
                        .width(pitch)
                        .height(if (Palette.isEInk) EInk.target else 44.dp)
                        .clickable(role = Role.Button, onClickLabel = clearing.takeIf { isCurrent }) { tap(star) }
                        .semantics {
                            contentDescription = label(star)
                            selected = isCurrent
                        }
                },
                contentAlignment = Alignment.Center,
            ) { Star(rating, star, size) }
        }
    }
}

/**
 * As much of it filled as the rating comes to: an average of 4.2 is four stars
 * and a little of the fifth.
 */
@Composable
private fun Star(rating: Double?, star: Int, size: Dp) {
    val part = ((rating ?: 0.0) - (star - 1)).coerceIn(0.0, 1.0).toFloat()
    Icon(
        painterResource(Symbols.star), contentDescription = null,
        tint = if (rating == null) Palette.symbolQuaternary else Palette.tangerine, modifier = Modifier.size(size),
    )
    if (part > 0f) {
        Icon(
            painterResource(Symbols.starFill), contentDescription = null, tint = Palette.tangerine,
            modifier = Modifier.size(size).drawWithContent { clipRect(right = this.size.width * part) { this@drawWithContent.drawContent() } },
        )
    }
}

/** Which of the rating's own screens is open over the book's page. */
internal enum class RatingSheet { EDITOR, DETAILS }

@Composable
internal fun RatingSheets(book: Book, sheet: RatingSheet, open: (RatingSheet?) -> Unit) {
    when (sheet) {
        RatingSheet.EDITOR -> {
            var isChanged by remember { mutableStateOf(false) }
            val rating = appModel.ratings[book.uuid]
            PersonalSheet({ open(null) }, holds = isChanged) { RatingEditor(book, rating, { isChanged = it }) { open(null) } }
        }
        RatingSheet.DETAILS -> PersonalSheet({ open(null) }) { RatingDetails(book, { open(RatingSheet.EDITOR) }) { open(null) } }
    }
}

/**
 * This reader's own rating, tappable, with the number it comes to and the way
 * to the rest of it. Unrated, a faint "Rate" chip marks the stars as an input.
 * The row is tried first, and the figure drops above the stars where it does
 * not fit; the stars never shrink.
 */
@Composable
internal fun RatingRow(book: Book, open: (RatingSheet) -> Unit) {
    val app = appModel
    val rating = app.ratings[book.uuid]
    val mine = rating?.rating
    val canChange = allowed().changes
    val stars = @Composable {
        StarRow(
            mine,
            clearing = if (rating?.scores.isNullOrEmpty()) "Remove your rating" else null,
            // With category scores a second tap takes the rating back to their
            // average, as Storyteller's own page does. On the app's scope: the
            // first rating changes the row's layout, which disposes this one's.
            tap = if (canChange) { star ->
                val value = RatingDraft(rating).tappingStar(star).value
                app.scope.launch { app.setPersonalRating(value, book) }
            } else null,
        )
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        FitsOrStacks(
            modifier = Modifier.weight(1f).semantics {
                contentDescription = BookDetail.ratingLabel(mine)
                isTraversalGroup = true
            },
            row = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                    RateCue(mine, canChange)
                    stars()
                    Average(book, mine)
                }
            },
            stacked = {
                Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                        RateCue(mine, canChange)
                        Average(book, mine)
                    }
                    stars()
                }
            },
        )
        if (canChange) {
            val words = if (rating?.words == null) "Write a review" else "Edit your review"
            Box(
                Modifier
                    .size(if (Palette.isEInk) EInk.target else 44.dp)
                    .clickable(role = Role.Button) { open(RatingSheet.EDITOR) }
                    .testTag("bookDetail.editRating")
                    .semantics { contentDescription = words },
                contentAlignment = Alignment.Center,
            ) {
                Icon(painterResource(Symbols.pencil), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(20.dp))
            }
        }
    }
}

/**
 * Rated, the number: an average of scores is 4.2, which the stars can only hint
 * at. Hidden from TalkBack, which has it on the row.
 */
@Composable
private fun RateCue(mine: Double?, canChange: Boolean) {
    if (mine != null) {
        Text(
            PersonalRating.text(mine),
            style = Typography.headline.copy(fontFeatureSettings = "tnum"),
            color = Palette.accentText,
            maxLines = 1,
            modifier = Modifier.clearAndSetSemantics {},
        )
    } else if (canChange) {
        Text(
            "Rate",
            style = Typography.caption.copy(fontWeight = FontWeight.SemiBold),
            color = Palette.inkTertiary,
            maxLines = 1,
            modifier = Modifier
                .border(1.dp, Palette.borderStrong, CircleShape)
                .padding(horizontal = Metrics.spacing8, vertical = 3.dp),
        )
    }
}

/** The community's number, muted and named, so it never reads as the reader's own tangerine stars. */
@Composable
private fun Average(book: Book, mine: Double?) {
    val average = book.rating ?: return
    if (mine != null) return
    Text(String.format(java.util.Locale.getDefault(), "%.1f average", average), style = Typography.caption, color = Palette.inkTertiary, maxLines = 1)
}

/** What the reader wrote, and the scores they gave: nothing when they did neither, whose stars are in the row above. */
@Composable
internal fun ReviewSection(book: Book, modifier: Modifier, open: (RatingSheet) -> Unit) {
    val app = appModel
    val rating = app.ratings[book.uuid] ?: return
    if (rating.words == null && rating.scores.isEmpty()) return
    Column(modifier, verticalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
        SectionHeading(
            if (rating.words == null) "Your scores" else "Your review",
            action = if (allowed().changes) "Edit" else null,
            actionLabel = if (rating.words == null) "Edit your scores" else "Edit your review",
            actionTag = "bookDetail.editReview",
        ) { open(RatingSheet.EDITOR) }
        ReviewCard(rating, app.scoreCategories(rating)) { open(RatingSheet.DETAILS) }
    }
}

/** The review and the scores under it. Opens the whole of it. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReviewCard(rating: PersonalRating, categories: List<RatingDimension>, open: () -> Unit) {
    Row(
        Modifier
            .card()
            .clickable(role = Role.Button, onClickLabel = "Shows all of it", onClick = open)
            .testTag("bookDetail.review")
            .padding(Metrics.spacing12),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            rating.words?.let { Text(it, style = Typography.callout, color = Palette.ink, maxLines = 5, overflow = TextOverflow.Ellipsis) }
            if (rating.scores.isNotEmpty()) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12), verticalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
                    for (category in categories) {
                        val score = rating.scores[category.id] ?: continue
                        Text(
                            buildAnnotatedString {
                                append(category.label + " ")
                                withStyle(SpanStyle(color = Palette.ink, fontWeight = FontWeight.SemiBold)) { append(PersonalRating.text(score)) }
                            },
                            style = Typography.footnote, color = Palette.inkSecondary,
                        )
                    }
                }
            }
        }
        Icon(painterResource(Symbols.chevronForward), contentDescription = null, tint = Palette.symbolQuaternary, modifier = Modifier.size(16.dp))
    }
}

/** "4.2, the average of your scores". */
internal fun ratingCaption(rating: PersonalRating): String? {
    val mine = rating.rating ?: return null
    return when (val note = RatingDraft(rating).note) {
        is RatingDraft.Note.Average -> "${note.text}, the average of your scores"
        is RatingDraft.Note.Own -> "${note.stars}. Your scores average ${note.average}."
        null -> if (mine == 1.0) "1 star" else "${PersonalRating.text(mine)} stars"
    }
}

/** All a reader has said about a book: the stars, the scores drawn, the review. */
@Composable
internal fun RatingDetails(book: Book, onEdit: () -> Unit, onDone: () -> Unit) {
    val app = appModel
    val rating = app.ratings[book.uuid] ?: PersonalRating()
    // Taken away while it was open, there is nothing left to show.
    LaunchedEffect(rating.isEmpty) { if (rating.isEmpty) onDone() }
    val canChange = allowed().changes
    SheetPage(
        if (rating.words == null) "Your rating" else "Your review", "screen.review",
        leading = { if (canChange) BarButton("Edit", onEdit) },
        trailing = { BarButton("Done", onDone, strong = true) },
    ) { room ->
        Column(
            room.verticalScroll(rememberScrollState()).padding(Metrics.screenMargin),
            verticalArrangement = Arrangement.spacedBy(Metrics.spacing24),
        ) {
            val caption = ratingCaption(rating)
            Column(
                Modifier.fillMaxWidth().clearAndSetSemantics {
                    contentDescription = listOfNotNull(BookDetail.ratingLabel(rating.rating), caption).joinToString(". ")
                },
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
            ) {
                StarRow(rating.rating, size = 30.dp, pitch = 44.dp)
                if (caption != null) Text(caption, style = Typography.footnote, color = Palette.inkSecondary)
            }
            if (rating.scores.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                    SectionHeading("Scores")
                    Box(Modifier.card().padding(Metrics.spacing12), contentAlignment = Alignment.Center) {
                        ScoreChart(
                            app.scoreCategories(rating).mapNotNull { category ->
                                rating.scores[category.id]?.let { Score(category.label, it) }
                            },
                        )
                    }
                }
            }
            rating.words?.let { words ->
                Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                    SectionHeading("Review")
                    SelectionContainer(Modifier.card().padding(Metrics.spacing12)) {
                        Text(words, style = Typography.body, color = Palette.ink)
                    }
                }
            }
        }
    }
}

internal data class Score(val name: String, val score: Double) {
    val text: String get() = "$name ${PersonalRating.text(score)}"
}

/** Whether a book's scores make a shape: not where there are too few for one, or too many to read, or the text is at its largest. */
internal fun scoresMakeAShape(count: Int, fontScale: Float): Boolean = count in 3..8 && fontScale < 1.5f

/** A book's scores as a shape, one corner for each category. A plain list where that would not read. */
@Composable
internal fun ScoreChart(scores: List<Score>) {
    if (!scoresMakeAShape(scores.size, LocalDensity.current.fontScale)) {
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            for (score in scores) {
                Row(
                    Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = score.text },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                ) {
                    Text(score.name, style = Typography.callout, color = Palette.ink, modifier = Modifier.weight(1f))
                    StarRow(score.score, pitch = 24.dp)
                }
            }
        }
        return
    }
    val measurer = rememberTextMeasurer()
    val style = Typography.subhead.copy(color = Palette.ink)
    val (web, shape) = Palette.borderStrong to Palette.tangerine
    val eink = Palette.isEInk
    Canvas(
        Modifier
            .widthIn(max = 420.dp)
            .fillMaxWidth()
            .height(230.dp)
            .testTag("review.scores")
            .semantics { contentDescription = scores.joinToString(", ") { it.text } },
    ) {
        val radius = min(size.height / 2 - 30.dp.toPx(), size.width * 0.27f)
        val centre = Offset(size.width / 2, size.height / 2 + 4.dp.toPx())
        fun direction(index: Int): Offset {
            val angle = 2 * PI * index / scores.size - PI / 2
            return Offset(cos(angle).toFloat(), sin(angle).toFloat())
        }
        fun point(index: Int, part: Double) = centre + direction(index) * (radius * part.toFloat())
        fun ring(part: (Int) -> Double) = Path().apply {
            for (index in scores.indices) point(index, part(index)).let { if (index == 0) moveTo(it.x, it.y) else lineTo(it.x, it.y) }
            close()
        }
        val thin = Stroke(1.dp.toPx())
        for (index in scores.indices) drawLine(web, centre, point(index, 1.0), thin.width)
        drawPath(ring { 1.0 }, web, style = thin)
        drawPath(ring { 0.5 }, web, style = thin)
        val scored = ring { scores[it].score / 5 }
        // A panel can't draw a tint: the line alone, and heavier.
        if (!eink) drawPath(scored, shape, alpha = 0.3f)
        drawPath(scored, shape, style = Stroke((if (eink) 3.dp else 2.dp).toPx(), join = StrokeJoin.Round))
        for (index in scores.indices) {
            drawCircle(shape, 5.5.dp.toPx(), point(index, scores[index].score / 5))
            // A corner's name: above or below it at the top and the bottom,
            // and beside it at the sides, in the room there is.
            val (way, corner) = direction(index) to point(index, 1.0)
            val isBeside = abs(way.x) > 0.75f
            val gap = 9.dp.toPx()
            val room = if (isBeside) {
                (if (way.x > 0) size.width - corner.x else corner.x) - gap
            } else {
                max(2 * min(corner.x, min(size.width - corner.x, size.width * 0.19f)), 60.dp.toPx())
            }
            val layout = measurer.measure(
                scores[index].text, style.copy(textAlign = if (isBeside) TextAlign.Start else TextAlign.Center),
                overflow = TextOverflow.Ellipsis, maxLines = 2, constraints = Constraints(maxWidth = max(room, 40.dp.toPx()).toInt()),
            )
            val (width, height) = layout.size.width to layout.size.height
            val at = when {
                isBeside -> Offset(if (way.x > 0) corner.x + gap else corner.x - gap - width, corner.y - height / 2f)
                else -> Offset(corner.x - width / 2f, if (way.y > 0) corner.y + gap / 2 else corner.y - gap / 2 - height)
            }
            drawText(layout, topLeft = Offset(at.x.coerceIn(0f, max(size.width - width, 0f)), at.y))
        }
    }
}

/**
 * Says what a reader thinks of a book: stars, a score for each of their
 * categories, and a review.
 */
@Composable
internal fun RatingEditor(book: Book, rating: PersonalRating?, onChanged: (Boolean) -> Unit, onDone: () -> Unit) {
    val app = appModel
    var draft by rememberSaveable(stateSaver = jsonSaver<RatingDraft>()) { mutableStateOf(RatingDraft(rating)) }
    var isRemoving by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(draft.isChanged) { onChanged(draft.isChanged) }
    fun save(value: PersonalRating) {
        app.scope.launch { app.setPersonalRating(value, book) }
        onDone()
    }
    SheetPage(
        "Rating and review", "screen.rate",
        leading = { BarButton("Cancel", onDone) },
        trailing = { BarButton("Save", { save(draft.applied(app.ratings[book.uuid])) }, Modifier.testTag("rating.save"), enabled = draft.isChanged, strong = true) },
    ) { room ->
        Column(room.verticalScroll(rememberScrollState()).padding(bottom = Metrics.spacing32)) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(top = Metrics.spacing8)
                    .semantics {
                        contentDescription = BookDetail.ratingLabel(draft.stars)
                        isTraversalGroup = true
                    },
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                StarRow(
                    draft.stars, size = 30.dp, pitch = 48.dp,
                    clearing = if (draft.value.scores.isEmpty()) "Remove your rating" else null,
                ) { draft = draft.tappingStar(it) }
                DraftNote(draft) { draft = draft.usingAverage() }
            }
            val categories = app.scoreCategories(draft.original)
            if (categories.isNotEmpty()) {
                PaperSection(
                    headerContent = { Overline("Scores") },
                    footer = "Change your categories on Storyteller’s website.",
                ) {
                    for (category in categories) row { ScoreRow(category, draft) { draft = draft.tappingScore(it, category.id) } }
                }
            }
            Column(Modifier.padding(horizontal = Metrics.screenMargin)) {
                Overline("Review", Modifier.padding(start = Metrics.spacing16, top = Metrics.spacing24, bottom = Metrics.spacing8))
                OutlinedTextField(
                    value = draft.value.review.orEmpty(),
                    onValueChange = { draft = draft.withReview(it) },
                    modifier = Modifier.fillMaxWidth().testTag("rating.review").semantics { contentDescription = "Review" },
                    placeholder = { Text("What did you think of this book?", style = Typography.body, color = Palette.inkCaption) },
                    textStyle = Typography.body.copy(color = Palette.ink),
                    minLines = 5,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                    shape = keyFieldShape(),
                    colors = keyFieldColors(),
                )
                SettingsFooter(
                    "Sent to your Storyteller server, under your account.",
                    Modifier.padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing8),
                )
            }
            if (!draft.original.isEmpty) {
                PaperSection {
                    row { ButtonRow("Remove rating and review…", { isRemoving = true }, Modifier.testTag("rating.remove"), destructive = true) }
                }
            }
        }
    }
    if (isRemoving) {
        Confirm(
            "Remove your rating and review?", "This removes your stars, scores and review of “${book.title}”.", "Remove",
            onDismiss = { isRemoving = false },
        ) { save(PersonalRating()) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DraftNote(draft: RatingDraft, useAverage: () -> Unit) {
    when (val note = draft.note) {
        is RatingDraft.Note.Average ->
            Text("${note.text}, the average of your scores", style = Typography.footnote, color = Palette.inkSecondary)
        is RatingDraft.Note.Own -> FlowRow(
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing4, Alignment.CenterHorizontally),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            Text("${note.stars}. Your scores average ${note.average}.", style = Typography.footnote, color = Palette.inkSecondary)
            Box(
                Modifier.heightIn(min = 44.dp).clickable(role = Role.Button, onClick = useAverage).padding(horizontal = Metrics.spacing4),
                contentAlignment = Alignment.Center,
            ) { LinkText("Use that") }
        }
        null -> Unit
    }
}

@Composable
private fun ScoreRow(category: RatingDimension, draft: RatingDraft, tap: (Int) -> Unit) {
    val stars = @Composable {
        StarRow(
            draft.score(category.id), size = 22.dp, pitch = 36.dp, label = { "${category.label}, ${stars(it)}" },
            clearing = "Remove this score", tap = tap,
        )
    }
    PaperRowFrame {
        FitsOrStacks(
            Modifier.fillMaxWidth(),
            row = {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                    Text(category.label, style = Typography.body, color = Palette.ink, maxLines = 1, modifier = Modifier.weight(1f))
                    stars()
                }
            },
            stacked = {
                Column {
                    Text(category.label, style = Typography.body, color = Palette.ink)
                    stars()
                }
            },
        )
    }
}

/** Asks before something is taken away for good. */
@Composable
internal fun Confirm(title: String, message: String, action: String, onDismiss: () -> Unit, onConfirm: () -> Unit) {
    PaperAlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            DialogTextButton({
                onDismiss()
                onConfirm()
            }, Modifier.testTag("dialog.confirm")) {
                Text(action, style = SystemText.body.copy(fontWeight = FontWeight.SemiBold), color = Palette.alert)
            }
        },
        dismissButton = { DialogTextButton(onDismiss) { Text("Cancel", style = SystemText.body, color = Palette.accentText) } },
        title = { Text(title, style = SystemText.headline, color = Palette.ink) },
        text = { Text(message, style = SystemText.subheadline, color = Palette.inkSecondary) },
    )
}
