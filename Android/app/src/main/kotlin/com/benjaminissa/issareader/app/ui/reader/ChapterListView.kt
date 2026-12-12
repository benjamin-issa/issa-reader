package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.epub.BookPages
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.Typography
import kotlinx.coroutines.launch

/**
 * The table of contents' rows: built from the EPUB's own navigation document,
 * falling back to the NCX for older books. Entries whose target is not in the
 * spine are dropped rather than shown as dead rows.
 */
object ChapterContents {
    data class Entry(
        val spineIndex: Int,
        val fragment: String?,
        val title: String,
        val depth: Int,
        val id: Int,
    )

    /** @param epubPackage the open book, or null before it opens. */
    fun build(epubPackage: EpubPackage?): List<Entry> {
        epubPackage ?: return emptyList()
        // href → first spine index, built once. A search per nav point made
        // this quadratic, and books that pack many chapters into a few files
        // have the most nav points of all.
        val spineIndexByHref = HashMap<String, Int>(epubPackage.spine.size)
        for ((index, item) in epubPackage.spine.withIndex()) spineIndexByHref.putIfAbsent(item.href, index)

        val result = ArrayList<Entry>()
        // One row per nav point, not per spine item. Books that pack many
        // chapters into a few large files distinguish them only by fragment,
        // so deduping by spine index collapses a seventeen-chapter book to
        // four rows that all open on page one.
        for (point in epubPackage.navigation) {
            val index = spineIndexByHref[point.href] ?: continue
            result.add(
                Entry(
                    spineIndex = index,
                    fragment = point.fragment,
                    title = point.title.ifEmpty { "Chapter ${result.size + 1}" },
                    depth = point.depth,
                    id = result.size,
                ),
            )
        }
        // A book with no usable navigation still needs a way to move around.
        if (result.isEmpty()) {
            return epubPackage.spine.indices.map { Entry(it, null, "Section ${it + 1}", 0, it) }
        }
        return result
    }

    /**
     * Which row to mark. With several rows per spine item, the marker belongs
     * on the one the reader is actually inside, not on every row for the file.
     * Resolved once per list, never once per row.
     */
    fun currentId(entries: List<Entry>, chapterIndex: Int, visibleFragments: () -> Set<String>): Int? {
        val siblings = entries.filter { it.spineIndex == chapterIndex }
        if (siblings.size <= 1) return siblings.firstOrNull()?.id
        val visible = visibleFragments()
        return siblings.lastOrNull { row -> row.fragment?.let { it in visible } ?: false }?.id ?: siblings.first().id
    }
}

/** The words of Contents' Go to page, Swift's where Swift has them. */
object GoToPageCopy {
    /**
     * The book's own range: a volume that continues another's numbering
     * offers 601–900, not 1–900, where every page below 601 would be "No
     * matching page" (the Android review's finding 17). Swift's always
     * starts at 1.
     */
    fun placeholder(firstPage: Int, totalPages: Int): String = "Go to page ($firstPage–$totalPages)"
    const val GO = "Go"
    const val NO_MATCH = "No matching page in this book."

    /** Android's own: Swift said [NO_MATCH] for a page whose chapter would not open (finding 7). */
    const val CHAPTER_UNREADABLE = "Couldn't open the chapter that page is in."
    const val ESTIMATED = "Estimated pages"

    fun failure(outcome: ReaderModel.PageJump): String? = when (outcome) {
        ReaderModel.PageJump.LANDED -> null
        ReaderModel.PageJump.NO_SUCH_PAGE -> NO_MATCH
        ReaderModel.PageJump.CHAPTER_UNREADABLE -> CHAPTER_UNREADABLE
    }
}

/**
 * The table of contents, with where you are in it: the Contents sheet. Above
 * the chapters, for a book with pages, a field that goes to one.
 *
 * @param onSelect a row's spine index and fragment; the sheet closes after.
 * @param announce what TalkBack is told when a Go to page fails; the view's
 *   own announcement unless a test listens instead.
 */
@Composable
fun ChapterListView(
    model: ReaderModel,
    onSelect: (Int, String?) -> Unit,
    onDismiss: () -> Unit,
    announce: ((String) -> Unit)? = null,
) {
    // Built once per book and spine rather than per row: opening the contents
    // of a book with 400 nav points used to rebuild a 400-entry list 800 times.
    // Keyed on the spine as well, so contents opened while the book is still
    // being read off disk fill in when it arrives.
    val epubPackage = model.epubPackage
    val entries = remember(model.book.uuid, epubPackage?.spine?.size ?: 0) { ChapterContents.build(epubPackage) }
    val current = ChapterContents.currentId(entries, model.chapterIndex) { model.visibleFragments() }
    val pages = model.bookPages
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val query = rememberTextFieldState()
    // The query that failed and why: shown while the field still holds it,
    // so typing again clears it, as Swift's `onChange` does.
    var failure by remember { mutableStateOf<Pair<String, String>?>(null) }
    val submit: () -> Unit = submit@{
        val asked = query.text.toString().trim()
        if (asked.isEmpty()) return@submit
        scope.launch {
            val message = GoToPageCopy.failure(model.go(toPage = asked))
            if (message == null) {
                failure = null
                onDismiss()
                return@launch
            }
            failure = asked to message
            // Said, not only shown: focus stays on Go, and a footer that
            // changes under it is something TalkBack never reads unasked
            // (finding 6 of the review; Swift's failure was silent).
            if (announce != null) {
                announce(message)
            } else {
                @Suppress("DEPRECATION")
                view.announceForAccessibility(message)
            }
        }
    }
    Column(Modifier.fillMaxWidth()) {
        SheetLargeTitle("Contents")
        LazyColumn(contentPadding = PaddingValues(start = Metrics.screenMargin, end = Metrics.screenMargin, bottom = Metrics.spacing32)) {
            if (pages != null) {
                item(key = "goToPage") {
                    GoToPageRow(query, pages.firstPage, pages.totalPages, simulated = pages.source == BookPages.Source.SIMULATED, onSubmit = submit)
                }
                item(key = "goToPageFooter") {
                    val shown = failure?.takeIf { it.first == query.text.toString().trim() }?.second
                    val footer = shown ?: GoToPageCopy.ESTIMATED.takeIf { pages.source == BookPages.Source.SIMULATED }
                    // In the captions' ink, which is for sentences, where
                    // Swift's footer is in the tertiary one.
                    Text(
                        footer ?: "",
                        style = Typography.caption,
                        color = Palette.inkCaption,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = Metrics.spacing16)
                            .testTag("contents.goToPage.footer"),
                    )
                }
            }
            itemsIndexed(entries, key = { _, entry -> entry.id }) { index, entry ->
                val isCurrent = entry.id == current
                val indent = (entry.depth * 16).dp
                Column(
                    Modifier
                        .groupedRow(index, entries.size)
                        .clickable(role = Role.Button) {
                            onSelect(entry.spineIndex, entry.fragment)
                            onDismiss()
                        }
                        .semantics { selected = isCurrent },
                ) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = 50.dp)
                            .padding(start = 16.dp + indent, end = 16.dp, top = 10.dp, bottom = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
                    ) {
                        Text(
                            entry.title,
                            style = if (entry.depth == 0) Typography.callout else Typography.footnote,
                            color = if (isCurrent) Palette.tangerine else Palette.ink,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        if (isCurrent) {
                            Icon(painterResource(Symbols.bookFill), contentDescription = null, tint = Palette.tangerine, modifier = Modifier.size(15.dp))
                        } else {
                            Spacer(Modifier.size(15.dp))
                        }
                    }
                    if (index < entries.size - 1) {
                        // Inset to the row's own text, as a grouped list's
                        // separator is.
                        GroupedRowDivider(start = 16.dp + indent)
                    }
                }
            }
        }
    }
}

/**
 * The field and its Go, one grouped row. A field over a [TextFieldState]:
 * the sheet is its own window, where a value-and-callback field never lets
 * a Robolectric test come to rest (see `BoardField`).
 */
@Composable
private fun GoToPageRow(query: TextFieldState, firstPage: Int, totalPages: Int, simulated: Boolean, onSubmit: () -> Unit) {
    val placeholder = GoToPageCopy.placeholder(firstPage, totalPages)
    val empty = query.text.isBlank()
    Row(
        Modifier
            .groupedRow(0, 1)
            .heightIn(min = 50.dp)
            .padding(start = 16.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            if (query.text.isEmpty()) Text(placeholder, style = Typography.callout, color = Palette.inkQuaternary, maxLines = 1)
            BasicTextField(
                state = query,
                lineLimits = TextFieldLineLimits.SingleLine,
                textStyle = Typography.callout.copy(color = Palette.ink),
                cursorBrush = SolidColor(Palette.tangerine),
                // Digits for estimated pages; a real page list may name
                // Roman front matter, so the whole keyboard there.
                keyboardOptions = KeyboardOptions(
                    capitalization = KeyboardCapitalization.None,
                    autoCorrectEnabled = false,
                    keyboardType = if (simulated) KeyboardType.Number else KeyboardType.Text,
                    imeAction = ImeAction.Go,
                ),
                onKeyboardAction = { onSubmit() },
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("contents.goToPage.field")
                    .semantics { contentDescription = placeholder },
            )
        }
        Box(
            Modifier
                .heightIn(min = 48.dp)
                .widthIn(min = 48.dp)
                .clickable(enabled = !empty, role = Role.Button, onClick = onSubmit)
                .testTag("contents.goToPage.submit")
                .padding(horizontal = Metrics.spacing12),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                GoToPageCopy.GO,
                style = Typography.callout.copy(fontWeight = FontWeight.Medium),
                color = if (empty) Palette.inkTertiary else Palette.tangerine,
            )
        }
    }
}
