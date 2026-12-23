package com.benjaminissa.issareader.app.ui.lookup

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.lookup.DefinitionHandOff
import com.benjaminissa.issareader.app.lookup.DictionaryEntry
import com.benjaminissa.issareader.app.lookup.EnglishDictionary
import com.benjaminissa.issareader.app.ui.reader.ReaderSheet
import com.benjaminissa.issareader.app.ui.reader.SheetInlineTitle
import com.benjaminissa.issareader.render.LookUpTerm
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.WrappingText
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * What the sheet has to show for one look-up.
 *
 * @property candidate the word or phrase it is about.
 * @property entries what the dictionary says of it, or empty.
 * @property noDefinition whether to say there is none. Not of a word in a
 *   book the dictionary was never asked about, unless there is nothing else
 *   on the sheet to say.
 * @property offersAnotherApp whether an app on the phone would take the word.
 */
internal data class LookUpFindings(
    val candidate: LookUpTerm.Candidate,
    val entries: List<DictionaryEntry>,
    val noDefinition: Boolean,
    val offersAnotherApp: Boolean,
) {
    companion object {
        /**
         * Looks a term up, off the main thread.
         *
         * @param language the book's, as it states it; null where it does not.
         * @param drawn whether the reader drew the selection, rather than
         *   pressed and had the sentence selected for them. A phrase nothing
         *   is known of is then shown and handed on whole; a short sentence
         *   nobody chose is not.
         */
        suspend fun of(
            term: LookUpTerm,
            language: String?,
            dictionary: EnglishDictionary,
            handOff: DefinitionHandOff,
            drawn: Boolean = false,
        ): LookUpFindings {
            val offered = withContext(Dispatchers.IO) { handOff.isOffered() }
            if (!EnglishDictionary.covers(language)) {
                return LookUpFindings(if (drawn) term.selected else term.unanswered, emptyList(), noDefinition = !offered, offersAnotherApp = offered)
            }
            val answer = dictionary.lookUp(term, drawn)
            return LookUpFindings(answer.candidate, answer.entries, noDefinition = answer.entries.isEmpty(), offersAnotherApp = offered)
        }
    }
}

/**
 * Look Up: what a word on the page means.
 *
 * The iPhone and the Mac show the system's own dictionary. Android has none to
 * show, so this is the app's: the word, what it is, and its senses in the
 * dictionary's order, from Open English WordNet, on the phone. A word it has
 * not got, and a book that is not in English, can be sent on to another app.
 *
 * @param language the book's language as it states it, or null.
 * @param drawn whether the reader drew the selection the term came from.
 * @param onFound the characters of the chapter that were looked up, so the
 *   page can narrow its selection to them.
 */
@Composable
internal fun LookUpSheet(
    term: LookUpTerm,
    language: String?,
    dictionary: EnglishDictionary,
    handOff: DefinitionHandOff,
    drawn: Boolean = false,
    onFound: (LookUpTerm.Candidate) -> Unit = {},
    onDismiss: () -> Unit,
) {
    var findings by remember(term) { mutableStateOf<LookUpFindings?>(null) }
    val found by rememberUpdatedState(onFound)
    LaunchedEffect(term, language, drawn) {
        val result = LookUpFindings.of(term, language, dictionary, handOff, drawn)
        findings = result
        found(result.candidate)
    }
    ReaderSheet(onDismiss = onDismiss, halfHeight = true) { dismiss ->
        LookUpContent(
            findings,
            onDone = dismiss,
            onOpenInAnotherApp = {
                // Refused by every app that said it would: nothing is offered
                // that does nothing, so the button goes.
                findings?.let { if (!handOff.open(it.candidate.text)) findings = it.copy(noDefinition = it.entries.isEmpty(), offersAnotherApp = false) }
            },
        )
    }
}

/**
 * The sheet's inside. As tall as the sheet will go, so that it opens at half
 * height for every word, and does not move when the definition arrives.
 *
 * @param findings null for the moment it takes to look the word up, which is
 *   too short to say anything about.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
internal fun LookUpContent(findings: LookUpFindings?, onDone: () -> Unit, onOpenInAnotherApp: () -> Unit, modifier: Modifier = Modifier) {
    Column(
        modifier
            .fillMaxWidth()
            .fillMaxHeight()
            .background(Palette.paper)
            .semantics { testTagsAsResourceId = true }
            .testTag("screen.lookUp"),
    ) {
        SheetInlineTitle("Look Up", onDone = onDone)
        if (findings == null) return@Column
        LazyColumn(
            Modifier.fillMaxWidth().testTag("lookUp.senses"),
            contentPadding = PaddingValues(start = Metrics.screenMargin, end = Metrics.screenMargin, top = Metrics.spacing4, bottom = Metrics.spacing24),
        ) {
            if (findings.entries.isEmpty()) item { Word(findings.candidate.text) }
            for (entry in findings.entries) senses(entry, isFirst = entry === findings.entries.first())
            if (findings.noDefinition) {
                item {
                    Text(
                        "No definition found",
                        style = Typography.body,
                        color = Palette.inkSecondary,
                        modifier = Modifier.padding(top = Metrics.spacing8).testTag("lookUp.none"),
                    )
                }
            }
            if (findings.offersAnotherApp) item { AnotherApp(onOpenInAnotherApp) }
        }
    }
}

/** A word and its senses, numbered afresh for each part of speech, as a printed dictionary has them. */
private fun LazyListScope.senses(entry: DictionaryEntry, isFirst: Boolean) {
    item { Word(entry.word, if (isFirst) Modifier else Modifier.padding(top = Metrics.spacing24)) }
    for (meaning in entry.meanings) {
        item {
            Text(
                meaning.part.title,
                style = Typography.callout.copy(fontWeight = FontWeight.SemiBold),
                color = Palette.inkSecondary,
                modifier = Modifier.padding(top = Metrics.spacing12, bottom = Metrics.spacing4).semantics { heading() },
            )
        }
        itemsIndexed(meaning.definitions) { index, definition ->
            Row(
                // One stop for TalkBack: the number and its meaning together.
                Modifier.fillMaxWidth().padding(vertical = Metrics.spacing4).semantics(mergeDescendants = true) {}.testTag("lookUp.sense"),
                horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
            ) {
                Text(
                    "${index + 1}",
                    style = Typography.body,
                    color = Palette.inkSecondary,
                    textAlign = TextAlign.End,
                    modifier = Modifier.widthIn(min = Metrics.spacing16).alignByBaseline(),
                )
                Text(definition, style = Typography.body, color = Palette.ink, modifier = Modifier.weight(1f).alignByBaseline())
            }
        }
    }
}

@Composable
private fun Word(word: String, modifier: Modifier = Modifier) {
    WrappingText(word, style = Typography.title, color = Palette.ink, modifier = modifier.semantics { heading() })
}

/** The way on to a dictionary or a translator of the reader's own. */
@Composable
private fun AnotherApp(onClick: () -> Unit) {
    val eink = Palette.isEInk
    TextButton(
        onClick = onClick,
        shape = if (eink) RoundedCornerShape(EInk.radius) else ButtonDefaults.textShape,
        border = if (eink) BorderStroke(EInk.outline, Palette.ink) else null,
        // Level with the text above it, but for the outline E-Ink mode draws round it.
        contentPadding = if (eink) ButtonDefaults.TextButtonContentPadding else PaddingValues(vertical = Metrics.spacing8),
        modifier = Modifier.padding(top = Metrics.spacing16).heightIn(min = EInk.target).testTag("lookUp.anotherApp"),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            Text("Open in another app", style = Typography.body.copy(fontWeight = FontWeight.SemiBold), color = Palette.accentText)
            Icon(painterResource(Symbols.arrowUpRight), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(18.dp))
        }
    }
}
