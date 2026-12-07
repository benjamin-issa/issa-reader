package com.benjaminissa.issareader.app.ui.catalogs

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.catalogs.CatalogCopy
import com.benjaminissa.issareader.app.catalogs.CatalogFeedModel
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.ui.BackButton
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.WrappingText
import kotlinx.coroutines.CoroutineScope
import java.net.URI
import java.util.UUID

/**
 * "Add your books": the two ways a reader without Storyteller gets a book
 * onto this device, as two cards.
 */
@Composable
internal fun AddBooksContent(onCatalog: () -> Unit, onFiles: () -> Unit, modifier: Modifier = Modifier) {
    Column(modifier.testTag("content.addBooks"), verticalArrangement = Arrangement.spacedBy(28.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            BoardLabel(CatalogCopy.ADD_BOOKS_EYEBROW, color = Palette.accentText)
            Text(CatalogCopy.ADD_BOOKS_TITLE, style = BoardType.title, color = Palette.ink, modifier = Modifier.semantics { heading() })
            WrappingText(CatalogCopy.addBooksLead, style = BoardType.body, color = Palette.inkSecondary)
        }
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
            OptionCard(Symbols.globe, CatalogCopy.CATALOG_CARD_TITLE, CatalogCopy.CATALOG_CARD_DETAIL, "addBooks.catalog", onCatalog)
            OptionCard(Symbols.folder, CatalogCopy.FILES_CARD_TITLE, CatalogCopy.filesCardDetail, "addBooks.files", onFiles)
        }
        BoardCaption(CatalogCopy.addBooksFooter, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
    }
}

@Composable
private fun OptionCard(symbol: Int, title: String, detail: String, tag: String, onClick: () -> Unit) {
    val shape = RoundedCornerShape(16.dp)
    Row(
        Modifier
            .fillMaxWidth()
            .boardCard()
            .clip(shape)
            .clickable(role = Role.Button, onClick = onClick)
            .testTag(tag)
            .padding(Metrics.spacing16)
            .semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        BoardIconTile(symbol)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = BoardType.emphasis, color = Palette.ink)
            Text(detail, style = BoardType.detail, color = Palette.inkSecondary)
        }
        BoardChevron()
    }
}

/**
 * "Add your books" as the phone shows it: this window's root for as long as
 * the reader has chosen to do without Storyteller and has nothing here yet.
 *
 * Back returns to the sign-in form. Either card ends on the list: a chosen
 * file is on it as a row from the moment the picker closes, and so is a
 * catalog once it has been added (`LocalBooksRoute.contentsChanged`).
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun AddBooksScreen(onBack: () -> Unit) {
    val environment = LocalAppEnvironment.current
    val library = environment.local ?: return
    // EPUBs, and anything a provider only knows as bytes, as the list's own
    // picker asks.
    val choose = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
        // Cancelling the picker leaves the reader here; choosing books puts
        // their rows on the list, which this window then shows.
        if (uris.isNotEmpty()) library.importBooks(uris)
    }
    val pages = rememberCatalogPages()
    CatalogPagesHost(pages, library, environment.app.scope) {
        // Back here is Back to the sign-in form, by the button or the system's.
        BackHandler(onBack = onBack)
        Box(
            Modifier
                .fillMaxSize()
                .background(Palette.paper)
                .semantics { testTagsAsResourceId = true }
                .testTag("screen.addBooks")
                .safeDrawingPadding(),
        ) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
                Box(Modifier.fillMaxWidth().padding(start = Metrics.spacing8, top = Metrics.spacing8)) {
                    BackButton(onBack, Modifier.testTag("button.addBooksBack"))
                }
                AddBooksContent(
                    onCatalog = { pages.push(CatalogPage.AddCatalog()) },
                    onFiles = { runCatching { choose.launch(LOCAL_BOOK_TYPES) } },
                    modifier = Modifier
                        .widthIn(max = 460.dp)
                        .fillMaxWidth()
                        // The design starts the column 127 down, under a bar
                        // that ends at 117.
                        .padding(start = Metrics.spacing32, end = Metrics.spacing32, top = 10.dp, bottom = Metrics.spacing32),
                )
            }
        }
    }
}

/**
 * What the picker is asked for: EPUBs, and anything a provider only knows as
 * bytes — a cloud drive often hands an .epub over as
 * `application/octet-stream`, and the importer reads the file itself to
 * decide what it is.
 */
internal val LOCAL_BOOK_TYPES = arrayOf("application/epub+zip", "application/octet-stream")

/** A page pushed over the list of the reader's own books, or over "Add your books". */
internal sealed interface CatalogPage {
    /**
     * What this page's scroll and fields are kept under while another is
     * over it, and what tells it from another page like it.
     */
    val key: String

    /** The same page as [other], whatever their keys: what a second tap would push again. */
    fun isSame(other: CatalogPage): Boolean = when (this) {
        is AddCatalog -> other is AddCatalog
        is Browser -> other is Browser && this.copy(key = other.key) == other
    }

    /**
     * "Add a catalog". A key of its own each time it is pushed: a sign-in
     * that finishes after the reader has left closes this page and no other.
     */
    data class AddCatalog(override val key: String = UUID.randomUUID().toString()) : CatalogPage

    /**
     * One page of a catalog: its first, a folder's, or a search's results.
     *
     * @param title what to call the page until its feed has said: the
     *   catalog's name, the folder's, or the words searched for.
     * @param isSearch reached by a search: empty, it says there were no
     *   results rather than that there is nothing here.
     */
    data class Browser(
        val catalogId: String,
        val url: String,
        val title: String,
        val isSearch: Boolean = false,
        override val key: String = UUID.randomUUID().toString(),
    ) : CatalogPage
}

/**
 * The pages over the list, newest last: a small stack of this flow's own, as
 * the local settings sheet keeps one, so the same screens stand over the list
 * wherever it is shown — the root while signed out, or pushed from Settings.
 *
 * It also keeps each catalog page's model for as long as the page is on the
 * stack, so coming back from a folder finds the list as it was.
 */
@Stable
internal class CatalogPages(initial: List<CatalogPage> = emptyList()) {
    var stack: List<CatalogPage> by mutableStateOf(initial)
        private set

    private val models = HashMap<String, CatalogFeedModel>()
    private val left = ArrayList<String>()

    /**
     * Not a page the same as the one on top: a second tap can land on the
     * page sliding away, and the page would be there twice, Back needed
     * twice to leave it.
     */
    fun push(page: CatalogPage) {
        if (stack.lastOrNull()?.isSame(page) == true) return
        stack = stack + page
    }

    /** Never past the list itself: a page sliding away keeps its Back live for a frame. */
    fun pop() {
        val top = stack.lastOrNull() ?: return
        models.remove(top.key)
        left.add(top.key)
        stack = stack.dropLast(1)
    }

    /**
     * Takes [page] away if it is still on top, and nothing otherwise: for
     * work that finishes after the reader may have left the page, such as a
     * sign-in, and must not close whatever they went on to.
     */
    fun pop(page: CatalogPage) {
        if (stack.lastOrNull()?.key == page.key) pop()
    }

    fun model(page: CatalogPage.Browser, library: LocalLibrary, scope: CoroutineScope): CatalogFeedModel =
        models.getOrPut(page.key) { CatalogFeedModel(library.catalogs, page.catalogId, URI(page.url), scope) }

    /** The pages that have gone since this was last asked, whose kept state can go too. */
    fun takeLeft(): List<String> = left.toList().also { left.clear() }

    companion object {
        /** Five strings a page, so a rotation or a restart comes back to the same place. */
        val Saver = listSaver<CatalogPages, String>(
            save = { pages ->
                pages.stack.flatMap { page ->
                    when (page) {
                        is CatalogPage.AddCatalog -> listOf("add", "", "", "", page.key)
                        is CatalogPage.Browser ->
                            listOf(if (page.isSearch) "search" else "browse", page.catalogId, page.url, page.title, page.key)
                    }
                }
            },
            restore = { saved ->
                CatalogPages(
                    saved.chunked(5).mapNotNull { fields ->
                        when {
                            fields.size < 5 -> null
                            fields[0] == "add" -> CatalogPage.AddCatalog(fields[4])
                            else -> CatalogPage.Browser(fields[1], fields[2], fields[3], isSearch = fields[0] == "search", key = fields[4])
                        }
                    },
                )
            },
        )
    }
}

@Composable
internal fun rememberCatalogPages(): CatalogPages = rememberSaveable(saver = CatalogPages.Saver) { CatalogPages() }

/**
 * Draws [root], or whichever page is over it, and takes Back for the pages.
 *
 * @param scope where a catalog page fetches its next page: the app's.
 */
@Composable
internal fun CatalogPagesHost(pages: CatalogPages, library: LocalLibrary, scope: CoroutineScope, root: @Composable () -> Unit) {
    BackHandler(enabled = pages.stack.isNotEmpty()) { pages.pop() }
    val kept = rememberSaveableStateHolder()
    LaunchedEffect(pages.stack) { pages.takeLeft().forEach(kept::removeState) }
    AnimatedContent(
        targetState = pages.stack,
        transitionSpec = {
            if (targetState.size >= initialState.size) {
                slideInHorizontally { it } togetherWith slideOutHorizontally { -it / 3 }
            } else {
                slideInHorizontally { -it / 3 } togetherWith slideOutHorizontally { it }
            }
        },
        label = "catalogPages",
    ) { stack ->
        val top = stack.lastOrNull()
        kept.SaveableStateProvider(top?.key ?: "root") {
            when (top) {
                null -> root()
                // Added once the sign-in answers, which may be after the
                // reader has gone back and on to another page.
                is CatalogPage.AddCatalog -> AddCatalogScreen(library.catalogs, onBack = pages::pop, onAdded = { pages.pop(top) })
                is CatalogPage.Browser -> CatalogBrowserScreen(
                    catalogId = top.catalogId,
                    fallbackTitle = top.title,
                    isSearch = top.isSearch,
                    model = pages.model(top, library, scope),
                    library = library,
                    onBack = pages::pop,
                    onOpen = { url, title -> pages.push(CatalogPage.Browser(top.catalogId, url.toString(), title)) },
                    onSearched = { url, words -> pages.push(CatalogPage.Browser(top.catalogId, url.toString(), words, isSearch = true)) },
                )
            }
        }
    }
}
