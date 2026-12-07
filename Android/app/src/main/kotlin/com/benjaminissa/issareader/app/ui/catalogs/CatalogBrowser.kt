package com.benjaminissa.issareader.app.ui.catalogs

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.catalogs.CatalogCopy
import com.benjaminissa.issareader.app.catalogs.CatalogEntryControl
import com.benjaminissa.issareader.app.catalogs.CatalogFeedModel
import com.benjaminissa.issareader.app.catalogs.CatalogPaging
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.core.model.ByteCountText
import com.benjaminissa.issareader.core.opds.OpdsCatalog
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.ui.CoverArt
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.InlineTitleBar
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.PaperSheet
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.einkOutline
import kotlinx.coroutines.launch
import java.net.URI

/**
 * A catalog, browsed: folders that lead further in, books that download.
 *
 * Not drawn in 1.11.0's design, so built from what it does draw: the list's
 * own cards and covers, the ring from the reader's read-along download.
 *
 * @param fallbackTitle what to call the page until its feed has said: the
 *   catalog's name, the folder's, or the words searched for.
 * @param isSearch whether this page is a search's results.
 * @param onOpen somewhere a row leads: its address, and what to call it
 *   meanwhile.
 * @param onSearched where a search leads, and the words searched for.
 */
@OptIn(ExperimentalComposeUiApi::class, ExperimentalMaterial3Api::class)
@Composable
internal fun CatalogBrowserScreen(
    catalogId: String,
    fallbackTitle: String,
    isSearch: Boolean,
    model: CatalogFeedModel,
    library: LocalLibrary,
    onBack: () -> Unit,
    onOpen: (URI, String) -> Unit,
    onSearched: (URI, String) -> Unit,
) {
    val app = LocalAppEnvironment.current.app
    val catalog = library.catalogs.catalog(catalogId)
    var detail by remember { mutableStateOf<OpdsEntry?>(null) }
    var query by rememberSaveable { mutableStateOf("") }
    var searchFailed by remember { mutableStateOf(false) }
    LaunchedEffect(model) { model.load() }

    fun search() {
        val words = query.trim()
        val link = model.search
        if (words.isEmpty() || link == null || catalog == null) return
        app.scope.launch {
            try {
                onSearched(library.catalogs.searchUrl(link, words, catalog), words)
            } catch (_: OpdsError) {
                searchFailed = true
            }
        }
    }

    Scaffold(
        modifier = Modifier.fillMaxSize().semantics { testTagsAsResourceId = true }.testTag("screen.catalogBrowser"),
        containerColor = Palette.paper,
        topBar = {
            InlineTitleBar(
                model.title.ifEmpty { fallbackTitle },
                onBack = onBack,
                actions = {
                    // The first page again: the iPhone's pull to refresh.
                    if (catalog != null && model.phase == CatalogFeedModel.Phase.Loaded) {
                        // Round and on the surface, as the bar's Back is.
                        FilledTonalIconButton(
                            onClick = { app.scope.launch { model.reload() } },
                            modifier = Modifier
                                .padding(end = Metrics.spacing8)
                                .size(if (Palette.isEInk) EInk.target else 44.dp)
                                .einkOutline(CircleShape)
                                .testTag("catalog.refresh"),
                            colors = IconButtonDefaults.filledTonalIconButtonColors(containerColor = Palette.surface, contentColor = Palette.ink),
                        ) {
                            Icon(painterResource(Symbols.arrowClockwise), contentDescription = "Refresh", modifier = Modifier.size(22.dp))
                        }
                    }
                },
            )
        },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding)) {
            when {
                // The catalog was removed while this page was open.
                catalog == null -> BrowseFailure(OpdsError.NotACatalog(), onRetry = null)
                else -> when (val phase = model.phase) {
                    CatalogFeedModel.Phase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        WaitingIndicator(color = Palette.inkCaption, strokeWidth = 2.5.dp, size = 28.dp)
                    }
                    CatalogFeedModel.Phase.Loaded -> EntryList(
                        model = model,
                        catalog = catalog,
                        library = library,
                        empty = CatalogCopy.emptyPage(isSearch),
                        query = query,
                        onQueryChange = { query = it },
                        onSearch = ::search,
                        onOpen = onOpen,
                        onDetail = { detail = it },
                        onLoadMore = { app.scope.launch { model.loadMore() } },
                    )
                    is CatalogFeedModel.Phase.Failed -> BrowseFailure(phase.error, onRetry = { app.scope.launch { model.reload() } })
                    CatalogFeedModel.Phase.NeedsSignIn -> Column(
                        Modifier.fillMaxSize().imePadding().verticalScroll(rememberScrollState()),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        CatalogSignInAgain(
                            catalog = catalog,
                            library = library,
                            onSignedIn = { model.reload() },
                            modifier = Modifier.widthIn(max = 460.dp).fillMaxWidth().padding(Metrics.spacing32),
                        )
                    }
                }
            }
        }
    }

    detail?.let { entry ->
        if (catalog != null) CatalogEntrySheet(entry, catalog, library, onDismiss = { detail = null })
    }
    if (searchFailed) {
        PaperAlertDialog(
            onDismissRequest = { searchFailed = false },
            confirmButton = { DialogTextButton(onClick = { searchFailed = false }) { Text("OK", color = Palette.accentText) } },
            title = { Text(CatalogCopy.SEARCH_FAILED, style = SystemText.headline, color = Palette.ink) },
        )
    }
}

/** @param empty what the page says when it has no entries. */
@Composable
private fun EntryList(
    model: CatalogFeedModel,
    catalog: OpdsCatalog,
    library: LocalLibrary,
    empty: String,
    query: String,
    onQueryChange: (String) -> Unit,
    onSearch: () -> Unit,
    onOpen: (URI, String) -> Unit,
    onDetail: (OpdsEntry) -> Unit,
    onLoadMore: () -> Unit,
) {
    val row = Modifier.widthIn(max = 640.dp).fillMaxWidth()
    LazyColumn(
        Modifier.fillMaxSize().testTag("catalog.list"),
        contentPadding = PaddingValues(horizontal = Metrics.screenMargin, vertical = Metrics.spacing16),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // A search field, for a catalog that says how it is searched and no
        // other: an empty field over a catalog that cannot answer it is
        // worse than none.
        if (model.search != null) {
            item(key = "search") {
                CatalogSearchField(query, onQueryChange, onSearch, row.padding(bottom = Metrics.spacing8))
            }
        }
        if (model.entries.isEmpty()) {
            item(key = "empty") {
                Text(
                    empty,
                    style = BoardType.detail,
                    color = Palette.inkSecondary,
                    textAlign = TextAlign.Center,
                    modifier = row.padding(vertical = Metrics.spacing48),
                )
            }
        }
        for (section in CatalogPaging.sections(model.entries)) {
            section.title?.let { title ->
                item(key = "heading-$title-${section.entries.first().id}") {
                    BoardLabel(title, row.padding(top = Metrics.spacing12).semantics { heading() })
                }
            }
            for (entry in section.entries) {
                item(key = "entry-${entry.id}") {
                    // A row has come on screen: near enough the end, the
                    // next page is fetched.
                    LaunchedEffect(entry.id) { model.appeared(entry) }
                    when (val content = entry.content) {
                        is OpdsEntry.Content.Navigation ->
                            CatalogFolderRow(entry, catalog, library, onClick = { onOpen(content.url, entry.title) }, modifier = row)
                        is OpdsEntry.Content.Publication ->
                            CatalogBookRow(entry, catalog, library, onOpen = { onDetail(entry) }, modifier = row)
                    }
                }
            }
        }
        // The end of the list: the next page arriving, or a way to ask for it
        // again when it did not.
        if (model.moreFailed) {
            item(key = "moreFailed") {
                Text(
                    "Couldn't load more. ${CatalogCopy.TRY_AGAIN}",
                    style = BoardType.link,
                    color = Palette.accentText,
                    textAlign = TextAlign.Center,
                    modifier = row.heightIn(min = 44.dp).clickable(role = Role.Button, onClick = onLoadMore).padding(vertical = 12.dp),
                )
            }
        } else if (model.hasMore) {
            item(key = "more") {
                // A page shorter than the screen brings no row on to ask, and
                // neither does the page after it when that is short too.
                LaunchedEffect(model.entries.size) { onLoadMore() }
                Box(row.heightIn(min = 44.dp), contentAlignment = Alignment.Center) {
                    WaitingIndicator(color = Palette.inkCaption, strokeWidth = 2.dp, size = 20.dp)
                }
            }
        }
    }
}

/** The search capsule, as the library's own is drawn; Search on the keyboard sends it. */
@Composable
private fun CatalogSearchField(query: String, onQueryChange: (String) -> Unit, onSearch: () -> Unit, modifier: Modifier = Modifier) {
    Row(
        modifier
            .background(Palette.surface, CircleShape)
            .border(if (Palette.isEInk) EInk.outline else 1.dp, Palette.borderStrong, CircleShape)
            .heightIn(min = 44.dp)
            .padding(horizontal = Metrics.spacing12),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        Icon(painterResource(Symbols.magnifyingglass), contentDescription = null, tint = Palette.ink, modifier = Modifier.size(20.dp))
        Box(Modifier.weight(1f)) {
            if (query.isEmpty()) Text(CatalogCopy.SEARCH_PROMPT, style = BoardType.body, color = Palette.inkCaption, maxLines = 1)
            BasicTextField(
                value = query,
                onValueChange = onQueryChange,
                singleLine = true,
                textStyle = BoardType.body.copy(color = Palette.ink),
                cursorBrush = SolidColor(Palette.tangerine),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { onSearch() }),
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = CatalogCopy.SEARCH_PROMPT }.testTag("field.catalogSearch"),
            )
        }
    }
}

@Composable
private fun BrowseFailure(error: OpdsError, onRetry: (() -> Unit)?) {
    val (title, detail) = CatalogCopy.browseFailure(error)
    Column(
        Modifier.fillMaxSize().padding(Metrics.spacing32).testTag("catalog.failure"),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12, Alignment.CenterVertically),
    ) {
        Icon(
            painterResource(Symbols.exclamationmarkCircle), contentDescription = null,
            tint = if (Palette.isEInk) Palette.ink else Palette.inkCaption, modifier = Modifier.size(38.dp),
        )
        Text(title, style = BoardType.emphasis, color = Palette.ink, textAlign = TextAlign.Center)
        BoardCaption(detail, color = Palette.inkSecondary, textAlign = TextAlign.Center)
        if (onRetry != null) {
            Text(
                CatalogCopy.TRY_AGAIN,
                style = BoardType.link,
                color = Palette.accentText,
                modifier = Modifier
                    .heightIn(min = 44.dp)
                    .clickable(role = Role.Button, onClick = onRetry)
                    .testTag("catalog.tryAgain")
                    .padding(horizontal = Metrics.spacing16, vertical = 12.dp),
            )
        }
    }
}

/**
 * A folder: a tile, its name, a line about it when the catalog gave one.
 *
 * The tile is the folder's own picture where it has one. Some catalogs list
 * their books as places to go, each leading to a page of its own, and the
 * picture is then the book's cover.
 */
@Composable
internal fun CatalogFolderRow(entry: OpdsEntry, catalog: OpdsCatalog, library: LocalLibrary, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(14.dp)
    Row(
        modifier
            .boardCard(radius = 14.dp)
            .clip(shape)
            .clickable(role = Role.Button, onClick = onClick)
            .testTag("catalog.folder")
            .heightIn(min = 60.dp)
            .padding(horizontal = Metrics.spacing12, vertical = Metrics.spacing8),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        if (entry.listImage != null) {
            Box(Modifier.size(36.dp).clip(RoundedCornerShape(10.dp)).clearAndSetSemantics {}) {
                CatalogCover(entry, catalog, library, pixels = 120, aspect = 1f)
            }
        } else {
            BoardIconTile(Symbols.folder, size = 36.dp, radius = 10.dp)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(entry.title, style = BoardType.row, color = Palette.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
            entry.summary?.let {
                Text(it, style = BoardType.caption, color = Palette.inkSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
        BoardChevron()
    }
}

/**
 * A book: its cover, title and author, and at the trailing edge whatever can
 * be done about it.
 */
@Composable
internal fun CatalogBookRow(entry: OpdsEntry, catalog: OpdsCatalog, library: LocalLibrary, onOpen: () -> Unit, modifier: Modifier = Modifier) {
    val control = library.catalogs.control(entry, catalog)
    Row(
        modifier
            .boardCard(radius = 14.dp)
            .heightIn(min = 78.dp)
            .padding(horizontal = Metrics.spacing12, vertical = Metrics.spacing8),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        // The row but for its control is one thing to tap, for the book's own
        // page; the control is another, for the download.
        Row(
            Modifier
                .weight(1f)
                // A panel draws no half-tones: "Not supported" says it there.
                .alpha(if (control == CatalogEntryControl.NotSupported && !Palette.isEInk) 0.55f else 1f)
                .clip(RoundedCornerShape(Metrics.radiusSmall))
                .clickable(role = Role.Button, onClick = onOpen)
                .testTag("catalog.book"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        ) {
            SpineCover { CatalogCover(entry, catalog, library, aspect = 44f / 62f) }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(entry.title, style = BoardType.row, color = Palette.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (entry.authors.isNotEmpty()) {
                    Text(entry.byline, style = BoardType.caption, color = Palette.inkSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        CatalogEntryControlView(control, entry, catalog, library, ControlStyle.ROW)
    }
}

/**
 * A catalog entry's cover: fetched through the catalog's own client, so its
 * sign-in goes with the request only when the picture is on the catalog's
 * own origin; a tinted block with the title's initial until it arrives, and
 * for good when there is none.
 *
 * @param pixels the longest side decoded.
 * @param prefersFull the full cover rather than the thumbnail, for the
 *   book's own page.
 */
@Composable
internal fun CatalogCover(
    entry: OpdsEntry,
    catalog: OpdsCatalog,
    library: LocalLibrary,
    aspect: Float,
    pixels: Int = 200,
    prefersFull: Boolean = false,
) {
    val url = if (prefersFull) entry.cover ?: entry.thumbnail else entry.listImage
    val image: ImageBitmap? by produceState<ImageBitmap?>(null, url, pixels) {
        value = url?.let { library.catalogs.cover(it, catalog, pixels) }
    }
    CoverArt(image = image, uuid = entry.id, initialSource = entry.title, aspect = aspect, cornerRadius = 0.dp)
}

internal enum class ControlStyle {
    /** At the trailing edge of a row: a glyph, a ring, a few words. */
    ROW,

    /** On the book's own page: a full-width button. */
    PAGE,
}

/**
 * What can be done about a catalog's book, as a control: download it, watch
 * it arrive and stop it, or read that it is here, or cannot be.
 */
@Composable
internal fun CatalogEntryControlView(
    control: CatalogEntryControl,
    entry: OpdsEntry,
    catalog: OpdsCatalog,
    library: LocalLibrary,
    style: ControlStyle,
) {
    val download = { library.catalogs.download(entry, catalog) }
    val cancel = { library.catalogs.cancelDownload(entry, catalog) }
    val retry = {
        cancel()
        download()
    }
    when (style) {
        ControlStyle.ROW -> RowControl(control, entry.title, download, cancel, retry)
        ControlStyle.PAGE -> PageControl(control, download, cancel, retry)
    }
}

@Composable
private fun RowControl(control: CatalogEntryControl, title: String, onDownload: () -> Unit, onCancel: () -> Unit, onRetry: () -> Unit) {
    val target = if (Palette.isEInk) EInk.target else 44.dp
    when (control) {
        CatalogEntryControl.NotSupported -> Status(CatalogCopy.NOT_SUPPORTED, Modifier.testTag("catalog.notSupported"))
        is CatalogEntryControl.Download -> Box(
            Modifier
                .size(target)
                .clip(CircleShape)
                .clickable(role = Role.Button, onClick = onDownload)
                .semantics { contentDescription = "Download $title" }
                .testTag("catalog.download"),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(Symbols.arrowDownCircle), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(28.dp))
        }
        is CatalogEntryControl.Downloading -> Box(
            Modifier
                .size(target)
                .clip(CircleShape)
                .clickable(role = Role.Button, onClick = onCancel)
                .semantics {
                    contentDescription = "Cancel download of $title"
                    stateDescription = control.fraction?.let { "${(it * 100).toInt()} percent" } ?: "Starting"
                }
                .testTag("catalog.cancelDownload"),
            contentAlignment = Alignment.Center,
        ) {
            DownloadRing(control.fraction, Modifier.size(31.dp))
        }
        CatalogEntryControl.Adding -> Box(Modifier.heightIn(min = target).semantics { contentDescription = CatalogCopy.ADDING }, contentAlignment = Alignment.Center) {
            WaitingIndicator(color = Palette.inkCaption, strokeWidth = 2.dp, size = 18.dp)
        }
        is CatalogEntryControl.OnDevice -> Status(CatalogCopy.onThisDevice, Modifier.testTag("catalog.onDevice"))
        is CatalogEntryControl.Failed -> Column(
            Modifier
                .heightIn(min = target)
                .clip(RoundedCornerShape(Metrics.radiusSmall))
                .clickable(role = Role.Button, onClick = onRetry)
                .semantics(mergeDescendants = true) { contentDescription = "${control.reason}. Try downloading $title again" }
                .testTag("catalog.retryDownload"),
            horizontalAlignment = Alignment.End,
            verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
        ) {
            Icon(painterResource(Symbols.arrowClockwise), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(22.dp))
            Text(control.reason, style = BoardType.caption, color = Palette.alert)
        }
    }
}

@Composable
private fun Status(text: String, modifier: Modifier = Modifier) {
    Text(text, style = BoardType.caption, color = Palette.inkSecondary, textAlign = TextAlign.End, modifier = modifier.widthIn(max = 96.dp))
}

@Composable
private fun PageControl(control: CatalogEntryControl, onDownload: () -> Unit, onCancel: () -> Unit, onRetry: () -> Unit) {
    when (control) {
        CatalogEntryControl.NotSupported -> Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            Box(Modifier.fillMaxWidth().boardCard(radius = BoardRadius).heightIn(min = 50.dp), contentAlignment = Alignment.Center) {
                Text(CatalogCopy.NOT_SUPPORTED, style = BoardType.emphasis, color = Palette.inkSecondary)
            }
            BoardCaption(CatalogCopy.NOT_SUPPORTED_DETAIL, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
        }
        is CatalogEntryControl.Download -> BoardFilledButton(
            control.size?.let { "Download · ${ByteCountText.text(it)}" } ?: "Download",
            onClick = onDownload,
            modifier = Modifier.testTag("catalogEntry.download"),
        )
        is CatalogEntryControl.Downloading -> BoardOutlinedButton(
            control.fraction?.let { "Cancel Download · ${(it * 100).toInt()}%" } ?: "Cancel Download",
            onClick = onCancel,
            modifier = Modifier.testTag("catalogEntry.cancel"),
        )
        CatalogEntryControl.Adding -> Row(
            Modifier.fillMaxWidth().heightIn(min = 50.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8, Alignment.CenterHorizontally),
        ) {
            if (!Palette.isEInk) CircularProgressIndicator(color = Palette.inkCaption, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))
            Text(CatalogCopy.ADDING, style = BoardType.emphasis, color = Palette.inkSecondary)
        }
        is CatalogEntryControl.OnDevice -> {
            val shape = RoundedCornerShape(BoardRadius)
            Row(
                Modifier
                    .fillMaxWidth()
                    .background(Palette.foundBadge, shape)
                    .then(if (Palette.isEInk) Modifier.border(EInk.outline, Palette.ink, shape) else Modifier)
                    .heightIn(min = 50.dp)
                    .testTag("catalogEntry.onDevice"),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8, Alignment.CenterHorizontally),
            ) {
                Icon(painterResource(Symbols.checkmarkCircleFill), contentDescription = null, tint = Palette.foundMark, modifier = Modifier.size(22.dp))
                Text(CatalogCopy.onThisDevice, style = BoardType.emphasis, color = Palette.foundMark)
            }
        }
        is CatalogEntryControl.Failed -> Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            BoardFilledButton(CatalogCopy.TRY_AGAIN, onClick = onRetry)
            BoardCaption(control.reason, color = Palette.alert)
        }
    }
}

/**
 * A download's ring: the reader's read-along one, at a row's size.
 *
 * A 2.5 line: the track in ink at 14%, the progress in tangerine with round
 * caps, from twelve o'clock clockwise, round a square that says the ring
 * stops it. Before the catalog has said how much is coming, a spinner stands
 * in; E-Ink mode, where nothing turns and nothing is half-toned, draws an
 * open ring in ink.
 */
@Composable
internal fun DownloadRing(fraction: Double?, modifier: Modifier = Modifier) {
    val eink = Palette.isEInk
    val ink = Palette.ink
    val accent = Palette.tangerine
    Box(modifier.clearAndSetSemantics {}, contentAlignment = Alignment.Center) {
        if (fraction == null && !eink) {
            CircularProgressIndicator(color = accent, strokeWidth = 2.5.dp, modifier = Modifier.fillMaxSize())
        } else Canvas(Modifier.fillMaxSize()) {
            val stroke = 2.5.dp.toPx()
            val inset = stroke / 2
            val arc = Size(size.width - stroke, size.height - stroke)
            val origin = Offset(inset, inset)
            val sweep = if (fraction == null) 270f else 360f * fraction.coerceIn(0.02, 1.0).toFloat()
            if (eink) {
                drawArc(ink, 0f, 360f, false, origin, arc, style = Stroke(1.dp.toPx()))
                drawArc(ink, -90f, sweep, false, origin, arc, style = Stroke(stroke + 1.dp.toPx()))
            } else {
                drawArc(ink.copy(alpha = 0.14f), 0f, 360f, false, origin, arc, style = Stroke(stroke))
                drawArc(accent, -90f, sweep, false, origin, arc, style = Stroke(stroke, cap = StrokeCap.Round))
            }
            val square = 9.dp.toPx()
            drawRoundRect(
                ink.copy(alpha = if (eink) 1f else 0.7f),
                topLeft = Offset((size.width - square) / 2, (size.height - square) / 2),
                size = Size(square, square),
                cornerRadius = CornerRadius(2.dp.toPx()),
            )
        }
    }
}

/**
 * A catalog's book on its own: the cover, what it is, the one thing to do
 * about it, and the catalog's description. A bottom sheet, as Book info is.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CatalogEntrySheet(entry: OpdsEntry, catalog: OpdsCatalog, library: LocalLibrary, onDismiss: () -> Unit) {
    PaperSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        dragHandle = { BottomSheetDefaults.DragHandle(color = Palette.borderStrong) },
    ) {
        CatalogEntryContent(
            entry, catalog, library, onDone = onDismiss,
            modifier = Modifier.fillMaxHeight().consumeWindowInsets(WindowInsets.systemBars.only(WindowInsetsSides.Top)),
        )
    }
}

/** The sheet's inside: Done, then the book. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
internal fun CatalogEntryContent(entry: OpdsEntry, catalog: OpdsCatalog, library: LocalLibrary, onDone: () -> Unit, modifier: Modifier = Modifier) {
    Column(
        modifier.fillMaxWidth().background(Palette.paper).semantics { testTagsAsResourceId = true }.testTag("screen.catalogEntry"),
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = Metrics.spacing8), horizontalArrangement = Arrangement.End) {
            TextButton(onClick = onDone) {
                Text("Done", style = SystemText.body.copy(fontWeight = FontWeight.SemiBold), color = Palette.tangerine)
            }
        }
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(Metrics.spacing24).navigationBarsPadding(),
            verticalArrangement = Arrangement.spacedBy(Metrics.spacing24),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing16)) {
                SpineCover(width = 96.dp, height = 136.dp) {
                    CatalogCover(entry, catalog, library, aspect = 96f / 136f, pixels = 420, prefersFull = true)
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
                    Text(entry.title, style = BoardType.emphasis, color = Palette.ink)
                    if (entry.authors.isNotEmpty()) Text(entry.byline, style = BoardType.detail, color = Palette.inkSecondary)
                    BoardCaption(catalog.name)
                }
            }
            CatalogEntryControlView(library.catalogs.control(entry, catalog), entry, catalog, library, ControlStyle.PAGE)
            entry.summary?.let { summary ->
                SelectionContainer { Text(summary, style = BoardType.detail, color = Palette.inkSecondary) }
            }
        }
    }
}

/**
 * The sign-in a catalog's page asks for in place, when its saved one is
 * missing or has stopped working.
 *
 * The same promise as when the catalog was added: nothing is sent until the
 * button is pressed, and over plain HTTP the button is the red-edged one
 * that names the address.
 *
 * @param onSignedIn called once the new sign-in has been accepted and kept.
 */
@Composable
internal fun CatalogSignInAgain(catalog: OpdsCatalog, library: LocalLibrary, onSignedIn: suspend () -> Unit, modifier: Modifier = Modifier) {
    val app = LocalAppEnvironment.current.app
    var username by rememberSaveable(catalog.id) { mutableStateOf(catalog.username ?: "") }
    // Never kept: a password is typed again after a rotation.
    var password by remember { mutableStateOf("") }
    var isBusy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    // A username is enough: some catalogs take one with no password.
    val canSubmit = username.isNotEmpty() && !isBusy

    fun submit() {
        if (!canSubmit) return
        isBusy = true
        problem = null
        app.scope.launch {
            try {
                library.catalogs.signInAgain(catalog, username, password)
            } catch (error: OpdsError) {
                problem = CatalogCopy.failure(error)
                return@launch
            } finally {
                isBusy = false
            }
            onSignedIn()
        }
    }

    Column(modifier.testTag("catalog.signInAgain"), verticalArrangement = Arrangement.spacedBy(Metrics.spacing24)) {
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            Text(CatalogCopy.SIGN_IN_AGAIN_TITLE, style = BoardType.emphasis, color = Palette.ink)
            Text(CatalogCopy.SIGN_IN_AGAIN_DETAIL, style = BoardType.detail, color = Palette.inkSecondary)
            BoardCaption(catalog.displayAddress)
            if (catalog.isCleartext) BoardCaption(CatalogCopy.NOT_ENCRYPTED, color = Palette.alert)
        }
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            BoardLabel(CatalogCopy.USERNAME_LABEL)
            BoardField(
                username, { username = it }, label = CatalogCopy.USERNAME_LABEL, modifier = Modifier.testTag("field.catalogUsername"),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Next),
            )
        }
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            BoardLabel(CatalogCopy.PASSWORD_LABEL)
            BoardField(
                password, { password = it }, label = CatalogCopy.PASSWORD_LABEL, modifier = Modifier.testTag("field.catalogPassword"),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                visualTransformation = PasswordVisualTransformation(),
            )
        }
        problem?.let { BoardCaption(it, color = Palette.alert) }
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8 + 2.dp)) {
            val origin = catalog.origin
            if (catalog.isCleartext && origin != null) {
                BoardOutlinedButton(
                    CatalogCopy.signInOver(origin.address), onClick = ::submit, enabled = canSubmit, working = isBusy,
                    tone = BoardTone.WARNING, modifier = Modifier.testTag("button.catalogSignIn"),
                )
                BoardCaption(CatalogCopy.PLAIN_TEXT_WARNING, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
            } else {
                BoardFilledButton(
                    CatalogCopy.SIGN_IN, onClick = ::submit, enabled = canSubmit, working = isBusy,
                    modifier = Modifier.testTag("button.catalogSignIn"),
                )
            }
        }
    }
}
