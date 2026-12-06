package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.epub.EpubPackage

/**
 * Conservative per-spine classifier for front-of-book and back-of-book
 * paratext that sits outside the story and should stay out of Ask retrieval.
 *
 * Swift's `FrontMatterClassifier` (1.10.0, PR #21), ported as it is: its
 * vocabulary, its thresholds and its misfires alike. Changing what it decides
 * is the owner's call, on both platforms at once.
 *
 * The rule deliberately errs on the side of keeping ambiguous pages in the
 * index rather than ever hiding real story, a prologue, an epigraph, an
 * epilogue, a coda, an in-story appendix, a fictional foreword, or a
 * non-fiction author's own introduction or afterword:
 *
 * **Front matter** (hidden once the reader has moved past the spine):
 * - Scans only leading spines strictly before the first body chapter (either
 *   a numbered or labelled story heading, or the first chapter-sized spine
 *   outside front-matter vocabulary).
 * - A spine with no navigation title — or with *any* navigation entry outside
 *   front-matter vocabulary (a combined file holding a preface and Chapter 1,
 *   or a prologue or epigraph) — is never hidden.
 * - Unmistakable extras (character lists, praise, author and publisher bios,
 *   also-by lists, maps, chronologies, timelines, family trees) and inherently
 *   editorial notes (translator's, editor's and publisher's notes) are hidden.
 * - `Introduction`, `Preface`, `Foreword` (`Forward`), `Author's Note`, `To
 *   the Reader` and `Note on ...` are hidden **only** when corroborated by a
 *   third-party author attribution (a byline, or repeated third-person
 *   mentions of the author in prose) or by retrospective or edition cues.
 *
 * **Back matter** (always hidden, even when the reader finishes at 100%):
 * - Only spines starting strictly past 50% of the book's byte weight
 *   ([EpubPackage.spineWeights]) are inspected, so small front-matter files or
 *   dozens of trailing footnote files never skew the boundary.
 * - Back extras that are not previews (`Glossary`, `Ars Arcanum`,
 *   `Acknowledgments`, `About the Author`, `Also By`, `Copyright`,
 *   `Newsletter`, `Reading Group Guide`, `Index`, `Bibliography`, a
 *   corroborated `Afterword` or `Author's Note`) hide **only their own spine**
 *   — never wiping out later appendices or later volumes of an omnibus.
 * - **Only next-book previews and excerpts** (`Preview`, `Sneak Peek`,
 *   `Teaser`, `Sample Chapter`, `Read On`, `Excerpt: ...`, a corroborated
 *   `Excerpt from ...`) sweep up the preview chapters straight after them
 *   (`Prologue`, `Chapter 1` to `3`, untitled preview files), giving up if a
 *   full volume or an appendix follows.
 * - Byte-weight caps refuse to hide more than 35% of the book's text in front
 *   or 35% in back, and always leave at least two spines visible.
 */
object FrontMatterClassifier {
    /**
     * The stored prefix in `meta['frontMatterSpines']`. Bumping it makes the
     * next [AskIndexStore.prepare] classify again, with no index rebuilt and
     * nothing embedded again.
     */
    const val VERSION = "v4"

    /** The most leading spines scanned for front matter. */
    const val MAX_FRONT_WINDOW = 15

    /** The most titled preview chapters swept after a next-book preview. */
    const val MAX_PREVIEW_CHAPTERS = 4

    /** Never hide more than 35% of the book's byte weight, in front or in back. */
    const val MAX_HIDDEN_WEIGHT_RATIO = 0.35

    /** Characters of opening text inspected per candidate spine. */
    const val OPENING_TEXT_LIMIT = 1_500

    /** The bytes past which an unrecognised titled spine is treated as a real chapter. */
    private const val BODY_CHAPTER_MIN_BYTES = 6_000.0

    /** The bytes below which a titled spine inside a preview run counts as a title card. */
    private const val PREVIEW_TITLE_CARD_MAX_BYTES = 1_500.0

    /** A navigation entry, for classifying without a package and for the tests. */
    data class NavEntry(val title: String, val href: String)

    /** One book's paratext spines. */
    data class Classification(val front: Set<Int> = emptySet(), val back: Set<Int> = emptySet()) {
        val isEmpty: Boolean get() = front.isEmpty() && back.isEmpty()

        /**
         * The spines hidden from a question asked at [spineIndex]: the
         * front-matter spines strictly behind the reader, and every
         * back-matter spine.
         */
        fun hidden(atSpine: Int): List<Int> = (back + front.filter { it < atSpine }).sorted()

        /** Every classified spine, for the whole book's embedding progress. */
        val all: List<Int> get() = (front + back).sorted()

        companion object {
            val EMPTY = Classification()
        }
    }

    /** Front- and back-matter spines of an opened package. */
    fun classify(epubPackage: EpubPackage, openingText: Map<Int, String> = emptyMap()): Classification = classify(
        title = epubPackage.metadata.title,
        authors = epubPackage.metadata.authors,
        spineHrefs = epubPackage.spine.map { it.href },
        navigation = epubPackage.navigation.map { NavEntry(it.title, it.href) },
        spineWeights = epubPackage.spineWeights,
        openingText = openingText,
    )

    /**
     * The spines whose classification may read their opening text, so
     * [AskIndexStore] reads early passages from SQLite only for the spines
     * that need a corroboration or a heading check.
     */
    fun candidateSpinesNeedingText(epubPackage: EpubPackage): List<Int> = candidateSpinesNeedingText(
        spineHrefs = epubPackage.spine.map { it.href },
        navigation = epubPackage.navigation.map { NavEntry(it.title, it.href) },
        spineWeights = epubPackage.spineWeights,
    )

    internal fun candidateSpinesNeedingText(
        spineHrefs: List<String>,
        navigation: List<NavEntry>,
        spineWeights: List<Double> = emptyList(),
    ): List<Int> {
        val spineCount = spineHrefs.size
        if (spineCount <= 2) return emptyList()
        val bySpine = groupNavigation(spineHrefs, navigation)
        val weights = resolvedWeights(spineWeights, spineCount)
        val candidates = HashSet<Int>()

        // Front candidates that need corroborating.
        val frontWindow = minOf(MAX_FRONT_WINDOW, spineCount)
        for (spineIndex in 0 until frontWindow) {
            val rawTitles = bySpine[spineIndex]?.takeIf { it.isNotEmpty() } ?: continue
            val norms = rawTitles.map(BookIdentityScrubber::normalised)
            if (norms.any(::isStoryStop)) break
            if (norms.any { matchesPrefix(it, corroboratedIntro) }) candidates.add(spineIndex)
        }

        // Back candidates strictly past 50% of the book's bytes: corroborated
        // back titles, excerpt titles, apparatus labels of a shifted table of
        // contents, and untitled spines (for the standalone heading, banner
        // and footnote checks).
        val backStart = backScanStart(weights)
        for (spineIndex in backStart until spineCount) {
            val rawTitles = bySpine[spineIndex]
            if (!rawTitles.isNullOrEmpty()) {
                val norms = rawTitles.map(BookIdentityScrubber::normalised)
                if (norms.any {
                        matchesPrefix(it, corroboratedBack) || matchesPrefix(it, listOf("excerpt")) ||
                            matchesPrefix(it, shiftedTocCheckPrefixes)
                    }
                ) {
                    candidates.add(spineIndex)
                }
            } else {
                candidates.add(spineIndex)
            }
        }
        return candidates.sorted()
    }

    /**
     * Classification from the book's metadata, spine hrefs, navigation
     * entries, spine byte weights, and the opening text of candidate spines.
     */
    fun classify(
        title: String?,
        authors: List<String>,
        spineHrefs: List<String>,
        navigation: List<NavEntry>,
        spineWeights: List<Double> = emptyList(),
        openingText: Map<Int, String> = emptyMap(),
    ): Classification {
        val spineCount = spineHrefs.size
        if (spineCount <= 2) return Classification.EMPTY

        val bySpine = groupNavigation(spineHrefs, navigation)
        val normalisedBookTitle = title?.let(BookIdentityScrubber::normalised)
        val hasRealWeights = spineWeights.size == spineCount && spineWeights.sum() > 0
        val weights = resolvedWeights(spineWeights, spineCount)

        val front = classifyFront(spineCount, bySpine, authors, normalisedBookTitle, weights, hasRealWeights, openingText)
        val back = classifyBack(spineCount, front, bySpine, authors, normalisedBookTitle, weights, hasRealWeights, openingText)
        return Classification(front, back)
    }

    private fun classifyFront(
        spineCount: Int,
        bySpine: Map<Int, List<String>>,
        authors: List<String>,
        normalisedBookTitle: String?,
        weights: List<Double>,
        hasRealWeights: Boolean,
        openingText: Map<Int, String>,
    ): Set<Int> {
        val window = minOf(MAX_FRONT_WINDOW, spineCount)
        val hidden = HashSet<Int>()

        for (spineIndex in 0 until window) {
            val rawTitles = bySpine[spineIndex]?.takeIf { it.isNotEmpty() } ?: continue
            val norms = rawTitles.map(BookIdentityScrubber::normalised)
            if (norms.any(::isStoryStop)) break

            // Stop at the first substantial unnumbered body chapter (a novel
            // whose chapters are named rather than numbered), never on an
            // epigraph or small front apparatus.
            val isFrontOrInert = norms.all { norm ->
                isEpigraph(norm) ||
                    norm in inertApparatus ||
                    (normalisedBookTitle != null && norm == normalisedBookTitle) ||
                    matchesPrefix(norm, unmistakableExtras) ||
                    matchesPrefix(norm, inherentlyEditorial) ||
                    matchesPrefix(norm, corroboratedIntro)
            }
            if (!isFrontOrInert) {
                val isSubstantial = if (hasRealWeights) weights[spineIndex] >= BODY_CHAPTER_MIN_BYTES else true
                if (isSubstantial) break
                continue
            }

            var allFrontMatter = true
            var hasHideTrigger = false
            for (norm in norms) {
                if (norm.isEmpty()) {
                    allFrontMatter = false
                    break
                }
                if (norm in inertApparatus || (normalisedBookTitle != null && norm == normalisedBookTitle)) {
                    // Inert apparatus, or the book's own title, never hides a
                    // spine alone; it only avoids vetoing a spine that also
                    // carries a trigger.
                } else if (matchesPrefix(norm, unmistakableExtras) || matchesPrefix(norm, inherentlyEditorial)) {
                    hasHideTrigger = true
                } else if (matchesPrefix(norm, corroboratedIntro)) {
                    if (hasEditorialCorroboration(rawTitles, openingText[spineIndex] ?: "", authors, editorialCues)) {
                        hasHideTrigger = true
                    } else {
                        allFrontMatter = false
                        break
                    }
                } else {
                    allFrontMatter = false
                    break
                }
            }
            if (allFrontMatter && hasHideTrigger) hidden.add(spineIndex)
        }

        val totalWeight = weights.sum()
        val hiddenWeight = hidden.sumOf { weights[it] }
        if (hiddenWeight > totalWeight * MAX_HIDDEN_WEIGHT_RATIO || (spineCount - hidden.size) < 2) return emptySet()
        return hidden
    }

    private fun classifyBack(
        spineCount: Int,
        front: Set<Int>,
        bySpine: Map<Int, List<String>>,
        authors: List<String>,
        normalisedBookTitle: String?,
        weights: List<Double>,
        hasRealWeights: Boolean,
        openingText: Map<Int, String>,
    ): Set<Int> {
        val totalWeight = weights.sum()
        val backStart = backScanStart(weights)
        val hidden = HashSet<Int>()

        var spineIndex = backStart
        while (spineIndex < spineCount) {
            val rawTitles = bySpine[spineIndex] ?: emptyList()
            val text = openingText[spineIndex] ?: ""

            // 1) A next-book preview or excerpt: sweeps up its preview chapters
            //    and the back matter after them, giving up if a full volume or
            //    an appendix follows.
            val isPreview = if (rawTitles.isNotEmpty()) {
                isTitledPreviewSpine(rawTitles, text, authors, normalisedBookTitle)
            } else {
                isUntitledPreviewBanner(text)
            }
            if (isPreview) {
                val swept = sweepPreviewRun(
                    spineIndex, spineCount, bySpine, authors, normalisedBookTitle, weights, hasRealWeights, openingText, totalWeight,
                )
                hidden.addAll(swept)
                spineIndex = (swept.maxOrNull() ?: spineIndex) + 1
                continue
            }

            // 2) Back paratext of one spine: hides ONLY this spine, so later
            //    appendices or omnibus volumes are never wiped out.
            if (rawTitles.isNotEmpty()) {
                if (isTitledSingleBackSpine(rawTitles, text, authors, normalisedBookTitle)) hidden.add(spineIndex)
            } else if (isUntitledSingleBackSpine(text)) {
                hidden.add(spineIndex)
            }
            spineIndex += 1
        }

        // No overlap with the front (defensive), and the byte-weight cap.
        hidden.removeAll(front)
        val hiddenWeight = hidden.sumOf { weights[it] }
        if (hiddenWeight > totalWeight * MAX_HIDDEN_WEIGHT_RATIO || (spineCount - front.size - hidden.size) < 2) return emptySet()
        return hidden
    }

    /**
     * Sweeps a next-book preview starting at [start] through the preview
     * chapters straight after it and the back matter that trails them.
     * Returns `[start]` alone if the sweep runs into a full later book (more
     * than [MAX_PREVIEW_CHAPTERS] chapters, a further story heading, or more
     * than 35% of the book's bytes).
     */
    private fun sweepPreviewRun(
        start: Int,
        spineCount: Int,
        bySpine: Map<Int, List<String>>,
        authors: List<String>,
        normalisedBookTitle: String?,
        weights: List<Double>,
        hasRealWeights: Boolean,
        openingText: Map<Int, String>,
        totalWeight: Double,
    ): Set<Int> {
        val swept = linkedSetOf(start)
        var sweptWeight = weights[start]
        var previewChapters = 0

        for (index in (start + 1) until spineCount) {
            val rawTitles = bySpine[index] ?: emptyList()
            val text = openingText[index] ?: ""

            if (rawTitles.isEmpty()) {
                // Never sweep the small untitled footnote or endnote files at the end of an EPUB.
                if (hasRealWeights && weights[index] < PREVIEW_TITLE_CARD_MAX_BYTES && isUntitledFootnoteOpening(text)) break
                // An untitled preview chapter, a blank spacer, or trailing promotion.
                if (hasRealWeights && weights[index] >= BODY_CHAPTER_MIN_BYTES) {
                    previewChapters += 1
                    if (previewChapters > MAX_PREVIEW_CHAPTERS) return setOf(start)
                }
                swept.add(index)
                sweptWeight += weights[index]
            } else {
                val norms = rawTitles.map(BookIdentityScrubber::normalised)
                if (norms.any(::isNotesHeading) || norms.any(::isAppendixHeading)) {
                    // Never sweep across the book's own notes or an appendix.
                    break
                } else if (isTitledPreviewSpine(rawTitles, text, authors, normalisedBookTitle) ||
                    isTitledSingleBackSpine(rawTitles, text, authors, normalisedBookTitle) ||
                    norms.all { it in inertApparatus }
                ) {
                    swept.add(index)
                    sweptWeight += weights[index]
                    // Stop after terminal legal or publisher pages, so the
                    // footnote files placed after a copyright page are never swept.
                    if (norms.any { matchesPrefix(it, terminalBackPrefixes) }) break
                } else if (norms.all(::isPreviewChapterHeading)) {
                    previewChapters += 1
                    if (previewChapters > MAX_PREVIEW_CHAPTERS) return setOf(start)
                    swept.add(index)
                    sweptWeight += weights[index]
                } else if (norms.any(::isBackStoryStop)) {
                    // A further story heading (Chapter 4, or Book Three of an
                    // omnibus) means a full volume follows: give up the sweep.
                    return setOf(start)
                } else if (hasRealWeights && weights[index] < PREVIEW_TITLE_CARD_MAX_BYTES) {
                    // A tiny title card for a preview chapter (a next book's title page).
                    swept.add(index)
                    sweptWeight += weights[index]
                } else {
                    // A real titled section of this book or another volume: stop.
                    break
                }
            }

            if (sweptWeight > totalWeight * MAX_HIDDEN_WEIGHT_RATIO) return setOf(start)
        }
        return swept
    }

    // Where the story ends

    /**
     * The first spine of a finished book's closing apparatus: everything from
     * here on is back matter, an appendix or notes. The spine count when the
     * story runs to the last spine.
     */
    internal fun storyEnd(epubPackage: EpubPackage, back: Set<Int>, openingText: Map<Int, String>): Int = storyEnd(
        spineHrefs = epubPackage.spine.map { it.href },
        navigation = epubPackage.navigation.map { NavEntry(it.title, it.href) },
        spineWeights = epubPackage.spineWeights,
        back = back,
        openingText = openingText,
    )

    /**
     * The earliest of the classified back matter and, past the middle of the
     * book ([backScanStart]), the first spine that the contents — or, for a
     * spine the contents does not list, its own first line — heads as back
     * matter, an appendix or notes.
     *
     * Wider than [classifyBack], and it hides nothing. An in-story appendix,
     * the book's own notes and an afterword nobody corroborated all stay
     * searchable; none of them is where the story ended, which is the only
     * thing this is asked ("How did the previous book end?").
     *
     * @param openingText the opening text of the spines from [backScanStart] on.
     */
    internal fun storyEnd(
        spineHrefs: List<String>,
        navigation: List<NavEntry>,
        spineWeights: List<Double>,
        back: Set<Int>,
        openingText: Map<Int, String>,
    ): Int {
        val classifiedEnd = minOf(back.minOrNull() ?: spineHrefs.size, spineHrefs.size)
        val bySpine = groupNavigation(spineHrefs, navigation)
        val weights = resolvedWeights(spineWeights, spineHrefs.size)
        val scanStart = minOf(backScanStart(weights), classifiedEnd)
        return (scanStart until classifiedEnd).firstOrNull { spineIndex ->
            val titles = bySpine[spineIndex]
            if (!titles.isNullOrEmpty()) {
                titles.map(BookIdentityScrubber::normalised).any(::isClosingHeading)
            } else {
                // A section the contents does not list is known by its own
                // first line, when that is short enough to be a heading and
                // not a paragraph of prose that opens on the same word.
                val firstLine = foldQuotes(firstNonEmptyLine(openingText[spineIndex] ?: ""))
                firstLine.graphemeCount() <= 80 && isClosingHeading(firstLine)
            }
        } ?: classifiedEnd
    }

    /**
     * Headings that close a book without being paratext [classifyBack] hides
     * on sight: reference sections printed after the last chapter.
     */
    private val closingReferencePrefixes: List<String> = listOf("terminology", "discussion guide", "a guide for")

    private fun isClosingHeading(norm: String): Boolean =
        isAppendixHeading(norm) || isNotesHeading(norm) ||
            matchesPrefix(norm, singleBackPrefixes) ||
            matchesPrefix(norm, corroboratedBack) ||
            matchesPrefix(norm, closingReferencePrefixes)

    // Persistence

    /** A classification as `meta['frontMatterSpines']` holds it, such as `"v4:3,6|66,67,68"`. */
    fun encode(classification: Classification): String {
        val frontList = classification.front.sorted().joinToString(",")
        val backList = classification.back.sorted().joinToString(",")
        return "$VERSION:$frontList|$backList"
    }

    /** A stored value, or null when it is malformed or stamped by another version of the rules. */
    fun decode(raw: String): Classification? {
        val prefix = "$VERSION:"
        if (!raw.startsWith(prefix)) return null
        val parts = raw.substring(prefix.length).split("|")
        if (parts.size != 2) return null
        val front = decodeIndexList(parts[0]) ?: return null
        val back = decodeIndexList(parts[1]) ?: return null
        return Classification(front, back)
    }

    private fun decodeIndexList(slice: String): Set<Int>? {
        if (slice.isEmpty()) return emptySet()
        val result = HashSet<Int>()
        for (token in slice.split(",")) {
            val index = token.toIntOrNull()?.takeIf { it >= 0 } ?: return null
            result.add(index)
        }
        return result
    }

    // Vocabulary

    /** Inert apparatus, allowed beside a paratext trigger on the same spine but never hiding one alone. */
    private val inertApparatus: Set<String> = setOf(
        "cover", "cover page", "front cover", "front cover image",
        "title", "title page", "titlepage", "half title", "half-title", "half title page",
        "copyright", "copyright page", "copyright notice",
        "dedication", "contents", "table of contents",
        "acknowledgments", "acknowledgements",
        "front matter", "imprint", "colophon",
    )

    /** Unmistakable front-matter extras: always hidden once the reader moves past. */
    private val unmistakableExtras: List<String> = listOf(
        "cast of characters", "list of characters", "dramatis personae",
        "principal characters", "character list", "characters", "the characters",
        "praise", "acclaim",
        "about the author", "about the authors", "about the translator", "about the publisher",
        "also by", "books by", "other books", "other works", "other titles", "by the same author",
        "map", "maps", "chronology", "a chronology", "timeline", "family tree", "genealogy",
    )

    /** Notes written by a translator, an editor or a publisher, by their nature. */
    private val inherentlyEditorial: List<String> = listOf(
        "translator's note", "translators' note",
        "note from the translator", "a note from the translator", "a brief note from the translator",
        "translator's postscript", "translators' postscript", "translator's afterword",
        "editor's note", "editors' note", "editors' introduction", "editor's introduction",
        "editorial note", "editor's afterword",
        "publisher's note", "note from the publisher", "a note from the publisher",
        "note on the translation", "a note on the translation", "notes on the translation",
        "note on this translation", "a note on this translation",
    )

    /** Ambiguous front-matter headings that need editorial corroboration. */
    private val corroboratedIntro: List<String> = listOf(
        "introduction", "preface", "foreword", "forward",
        "author's note", "authors' note",
        "to the reader", "note to the reader", "a note to the reader",
        "note on", "a note on",
    )

    /** Headings that mark the start of the story and stop the scan of the front. */
    private val storyStopPrefixes: List<String> = listOf(
        "chapter", "prologue", "prelude", "part", "book", "act", "canto", "interlude", "overture",
    )

    /** Story headings never vetoed on a back spine with several entries. */
    private val backStoryStopPrefixes: List<String> =
        storyStopPrefixes + listOf("epilogue", "coda", "postlude", "appendix", "appendices")

    /** Unmistakable next-book previews and excerpts, which may sweep the preview chapters after them. */
    private val previewPrefixes: List<String> = listOf(
        "an excerpt", "read an excerpt",
        "preview", "a preview", "sneak peek", "sneak preview", "teaser",
        "sample chapter", "sample from",
        "read on", "turn the page", "keep reading", "coming soon",
    )

    /** Terminal legal and publisher pages, after which a preview sweep stops so trailing footnote files are never swept. */
    private val terminalBackPrefixes: List<String> = listOf(
        "copyright", "copyright page", "copyright notice",
        "about the publisher", "colophon", "imprint",
    )

    private val previewSuffixes: List<String> = listOf(" preview", " teaser", " excerpt")

    /** Back-matter apparatus of one spine: hides ONLY its own spine. */
    private val singleBackPrefixes: List<String> = listOf(
        // Glossaries and reference apparatus.
        "glossary", "pronouncing glossary", "ars arcanum",
        "pronunciation", "pronunciation guide",
        "cast of characters", "list of characters", "dramatis personae",
        "principal characters", "character list", "key to characters",
        "bibliography", "further reading", "suggestions for further reading",
        "index", "subject index", "index of", "textual variants", "references",
        // Acknowledgments, bios, promotion, reading guides, legal.
        "acknowledgments", "acknowledgements", "my thanks",
        "about the author", "about the authors", "about the translator",
        "about the publisher", "meet the author",
        "also by", "books by", "works by", "other books", "other works", "other titles",
        "by the same author", "more from", "more by", "also available", "also from",
        "discover more", "tor books by", "fiction by", "novels by", "have you read",
        "praise", "acclaim",
        "newsletter", "yen newsletter", "mailing list",
        "connect on social", "connect with", "buy the book",
        "reading group", "discussion questions", "book club", "study guide",
        "educator's guide", "teacher's guide", "reader's guide", "a guide for discussion",
        "p.s. insights", "about the book", "interview with",
        "credits", "permissions", "colophon",
        "copyright", "copyright page", "copyright notice",
        "backcover", "back cover",
    )

    /** Apparatus labels checked against a shifted, off-by-one table of contents. */
    private val shiftedTocCheckPrefixes: List<String> = listOf(
        "acknowledgments", "acknowledgements",
        "about the author", "about the authors", "about the publisher",
        "copyright", "copyright page", "copyright notice",
        "newsletter", "credits", "permissions", "also by", "books by", "works by",
        "index", "subject index", "index of", "bibliography", "glossary", "references",
    )

    /** Ambiguous back-matter headings that need corroboration. */
    private val corroboratedBack: List<String> = listOf(
        "afterword", "postscript", "author's postscript",
        "author's note", "authors' note",
        "a note from the author", "note from the author", "a brief note from the author",
        "from the author",
    )

    /** Small, general retrospective, edition and scholarly cues, about no book in particular. */
    private val editorialCues: List<String> = listOf(
        "anniversary edition", "this edition", "new edition", "revised edition", "special edition",
        "centennial edition", "bicentennial edition", "american edition",
        "first published", "originally published", "when i wrote",
        "this novel", "the novel", "the novella", "this novella",
        "translator", "this translation", "the translation",
        "epic poem", "first draft", "in print",
    )

    /** Unmistakable back-of-book sign-offs and next-book promotion. */
    private val promoCues: List<String> = listOf(
        "thank you for reading",
        "thank you so much for reading",
        "thanks for reading",
        "thank you so much for taking the time to read",
        "thanks for getting this far",
        "enjoyed reading",
        "will return in",
        "next book",
        "my planning for the book",
        "never meant this book",
        "amazon author page",
        "leave a review",
        "newsletter",
        "mailing list",
        "complementary copy",
        "complimentary copy",
        "bonus content",
        "read an excerpt",
        "read on for",
        "keep reading for",
        "available from",
        "available now",
        "don't miss",
        "look out for",
        "if you enjoyed",
        "delighted to present",
        "sequel",
    )

    /** The editorial cues, and the sign-offs and promotion. */
    private val backCorroborationCues: List<String> = editorialCues + promoCues

    /** Publishers' preview banners of several words, on untitled trailing spines. */
    private val untitledPreviewBanners: List<String> = listOf(
        "read on for a preview", "read on for an excerpt",
        "keep reading for a preview", "keep reading for an excerpt",
        "turn the page to read", "turn the page to begin",
    )

    /** Exact standalone first-line headings on untitled trailing spines, never matched against prose. */
    private val untitledStandaloneHeadings: List<String> = listOf(
        "acknowledgments", "acknowledgements",
        "about the author", "about the authors", "about the publisher",
        "also by", "books by", "works by", "other books by", "other works by",
        "more from the author",
        "copyright",
    )

    /** Publishers' promotional banners of several words, on untitled trailing spines. */
    private val untitledSingleBackBanners: List<String> = listOf(
        "thank you for buying this ",
        "what's next on your reading list",
    )

    private val untitledCorroboratedBackHeadings: List<String> = listOf(
        "author's note", "authors' note", "a note from the author", "postscript",
    )

    private val romanNumerals: Set<String> = setOf(
        "i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x",
        "xi", "xii", "xiii", "xiv", "xv", "xvi", "xvii", "xviii", "xix", "xx",
    )

    private val spelledNumbers: Set<String> = setOf(
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty",
    )

    private val previewChapterNumbers: Set<String> = setOf("1", "2", "3", "i", "ii", "iii", "one", "two", "three")

    private val nonNameWords: Set<String> = setOf(
        "the", "author", "authors", "way", "far", "now", "then", "all", "no", "means",
        "itself", "himself", "herself", "themselves", "this", "that", "which", "whom",
        "their", "our", "my", "his", "her", "an", "a", "its", "one",
    )

    private val openingBylineHeadings: Set<String> = setOf(
        "introduction", "preface", "foreword", "forward", "afterword", "postscript",
    )

    private val contradictedOpeningPrefixes: List<String> = listOf(
        "chapter", "prologue", "epilogue", "afterword", "conclusion",
        "part ", "book ", "notes", "endnotes", "footnotes", "appendix", "appendices",
    )

    // Helpers

    private fun resolvedWeights(weights: List<Double>, count: Int): List<Double> =
        if (weights.size == count && weights.sum() > 0) weights else List(count) { 1.0 }

    /** The first spine whose preceding cumulative weight reaches half the book's. */
    internal fun backScanStart(weights: List<Double>): Int {
        val total = weights.sum()
        if (total <= 0 || weights.size <= 2) return weights.size
        val half = total * 0.50
        var cumulative = 0.0
        for (index in weights.indices) {
            if (index > 0 && cumulative >= half) return index
            cumulative += weights[index]
        }
        return maxOf(1, weights.size - 1)
    }

    private fun groupNavigation(spineHrefs: List<String>, navigation: List<NavEntry>): Map<Int, List<String>> {
        val hrefToSpine = HashMap<String, Int>(spineHrefs.size)
        for ((index, href) in spineHrefs.withIndex()) hrefToSpine.putIfAbsent(href, index)
        val bySpine = HashMap<Int, MutableList<String>>()
        for (entry in navigation) {
            val index = hrefToSpine[entry.href] ?: continue
            bySpine.getOrPut(index) { ArrayList() }.add(entry.title)
        }
        return bySpine
    }

    private fun matchesPrefix(name: String, prefixes: List<String>): Boolean {
        for (prefix in prefixes) {
            if (name == prefix) return true
            if (!name.startsWith(prefix) || name.length == prefix.length) continue
            if (name[prefix.length] in PREFIX_ENDINGS) return true
        }
        return false
    }

    private const val PREFIX_ENDINGS = " :,-("

    private fun isEpigraph(norm: String): Boolean = norm == "epigraph" || norm == "epigraphs"

    private fun isAppendixHeading(norm: String): Boolean = matchesPrefix(norm, listOf("appendix", "appendices"))

    private fun isNotesHeading(norm: String): Boolean = matchesPrefix(norm, listOf("footnotes", "endnotes", "notes"))

    private fun isStoryStop(norm: String): Boolean {
        if (norm.isEmpty() || isEpigraph(norm)) return false
        if (matchesPrefix(norm, storyStopPrefixes)) return true
        return isNumberedHeading(norm)
    }

    private fun isBackStoryStop(norm: String): Boolean {
        if (norm.isEmpty() || isEpigraph(norm)) return false
        if (matchesPrefix(norm, backStoryStopPrefixes)) return true
        if (isNumberedHeading(norm)) return true
        return leadWord(norm) in spelledNumbers
    }

    /** What comes before the first space, full stop, colon or hyphen. */
    private fun leadWord(norm: String): String {
        val delimiter = norm.indexOfFirst { it in HEADING_DELIMITERS }
        return if (delimiter < 0) norm else norm.substring(0, delimiter)
    }

    private const val HEADING_DELIMITERS = " .:-"

    /** The first piece between delimiters, empty pieces skipped, as Swift's `split(...).first`. */
    private fun firstPiece(text: String): String = text.split(' ', '.', ':', '-').firstOrNull { it.isNotEmpty() } ?: ""

    private fun isPreviewChapterHeading(norm: String): Boolean {
        if (matchesPrefix(norm, listOf("prologue", "prelude"))) return true
        if (norm.startsWith("chapter ")) {
            val rest = norm.substring(8).trimmingWhitespaces()
            return firstPiece(rest) in previewChapterNumbers
        }
        return firstPiece(norm) in previewChapterNumbers
    }

    private fun isNumberedHeading(norm: String): Boolean {
        val lead = leadWord(norm)
        if (lead.isEmpty()) return false
        if (lead.all { it in '0'..'9' }) return true
        return lead in romanNumerals
    }

    private fun isAboutBookAuthor(norm: String, authors: List<String>): Boolean {
        if (!norm.startsWith("about ")) return false
        val restTokens = alphabeticTokens(norm.substring(6)).filter { it.graphemeCount() >= 2 }
        if (restTokens.isEmpty()) return false
        for (author in authors) {
            val authorTokens = alphabeticTokens(author).toSet()
            if (authorTokens.isNotEmpty() && restTokens.all { it in authorTokens }) return true
        }
        return false
    }

    private fun isUnmistakablePreviewEntry(norm: String): Boolean {
        if (norm.startsWith("excerpt:") || matchesPrefix(norm, previewPrefixes)) return true
        val trimmed = norm.trimmingCharacters("!?.\"'")
        return !isBackStoryStop(trimmed) && previewSuffixes.any { trimmed.endsWith(it) }
    }

    private fun isSingleBackEntry(norm: String, authors: List<String>): Boolean {
        if (matchesPrefix(norm, singleBackPrefixes) || matchesPrefix(norm, inherentlyEditorial)) return true
        return isAboutBookAuthor(norm, authors)
    }

    private fun isTitledPreviewSpine(
        rawTitles: List<String>,
        openingText: String,
        authors: List<String>,
        normalisedBookTitle: String?,
    ): Boolean {
        val norms = rawTitles.map(BookIdentityScrubber::normalised)
        if (norms.isEmpty() || norms.any { it.isEmpty() }) return false
        if (isUnmistakablePreviewEntry(norms[0]) && norms.drop(1).none(::isBackStoryStop)) return true
        var allOk = true
        var hasPreview = false
        for (norm in norms) {
            if (isUnmistakablePreviewEntry(norm)) {
                hasPreview = true
            } else if (matchesPrefix(norm, listOf("excerpt"))) {
                if (hasEditorialCorroboration(rawTitles, openingText, authors, promoCues)) {
                    hasPreview = true
                } else {
                    allOk = false
                    break
                }
            } else if (isSingleBackEntry(norm, authors) || norm in inertApparatus ||
                (normalisedBookTitle != null && norm == normalisedBookTitle)
            ) {
                // Allowed beside a preview heading.
            } else {
                allOk = false
                break
            }
        }
        return allOk && hasPreview
    }

    private fun isTitledSingleBackSpine(
        rawTitles: List<String>,
        openingText: String,
        authors: List<String>,
        normalisedBookTitle: String?,
    ): Boolean {
        val norms = rawTitles.map(BookIdentityScrubber::normalised)
        if (norms.isEmpty() || norms.any { it.isEmpty() }) return false

        // A shifted, off-by-one table of contents ("Acknowledgements" pointing
        // at the file that opens "Afterword: ..."): an apparatus label whose
        // opening line starts with a story heading that contradicts it is not
        // hidden.
        if (norms.any { matchesPrefix(it, shiftedTocCheckPrefixes) } && openingContradictsApparatus(openingText)) return false

        // A back-matter section with its own subheadings on the same spine
        // (`Ars Arcanum` and a table under it) is hidden when its primary
        // heading is unmistakable back matter and no other entry is a story
        // heading.
        if (normalisedBookTitle != null && normalisedBookTitle in norms) {
            // The book's own title (a novel called "Index") never takes the
            // primary-heading shortcut.
        } else if (isSingleBackEntry(norms[0], authors) && norms.drop(1).none { isBackStoryStop(it) || isNotesHeading(it) }) {
            return true
        }

        var allBackMatter = true
        var hasTrigger = false
        for (norm in norms) {
            if (normalisedBookTitle != null && norm == normalisedBookTitle) {
                // The book's own title never hides a spine alone.
            } else if (isSingleBackEntry(norm, authors)) {
                hasTrigger = true
            } else if (matchesPrefix(norm, corroboratedBack)) {
                if (hasEditorialCorroboration(rawTitles, openingText, authors, backCorroborationCues)) {
                    hasTrigger = true
                } else {
                    allBackMatter = false
                    break
                }
            } else if (norm in inertApparatus) {
                // Allowed beside a back-matter trigger on the same spine.
            } else {
                allBackMatter = false
                break
            }
        }
        return allBackMatter && hasTrigger
    }

    private fun openingContradictsApparatus(openingText: String): Boolean {
        if (openingText.isEmpty()) return false
        val folded = foldQuotes(firstNonEmptyLine(openingText))
        if (contradictedOpeningPrefixes.any { matchesPrefix(folded, listOf(it.trimmingWhitespaces())) }) return true
        return isNumberedHeading(folded)
    }

    private fun isUntitledFootnoteOpening(openingText: String): Boolean {
        val firstLine = firstNonEmptyLine(openingText)
        val first = firstLine.firstOrNull() ?: return false
        if (first == '*' || first == '†' || first == '‡' || first == '§') return true
        val trimmed = if (first == '[') firstLine.substring(1) else firstLine
        val digits = trimmed.takeWhile { it in '0'..'9' }
        if (digits.isEmpty() || digits.length > 3) return false
        val rest = trimmed.substring(digits.length)
        return rest.startsWith(" ") || rest.startsWith(". ") || rest.startsWith("] ")
    }

    /** The first line with anything on it, trimmed, from the first 400 characters. */
    private fun firstNonEmptyLine(text: String): String {
        for (rawLine in lines(text.graphemePrefix(400))) {
            val trimmed = rawLine.trimmingWhitespaceAndNewlines().replace(OBJECT_REPLACEMENT, "").trimmingWhitespaceAndNewlines()
            if (trimmed.isNotEmpty()) return trimmed
        }
        return ""
    }

    private fun isUntitledPreviewBanner(openingText: String): Boolean {
        if (openingText.isEmpty()) return false
        val head = foldQuotes(openingText.graphemePrefix(240))
        if (untitledPreviewBanners.any { head.startsWith(it) }) return true
        // Untitled preview chapters of the form "PROLOGUE A preview of ..." or
        // "CHAPTER 1 A preview of ...".
        if ((head.startsWith("prologue ") || head.startsWith("chapter 1 ") || head.startsWith("chapter one ")) &&
            head.contains("a preview of ")
        ) {
            return true
        }
        // A short standalone title card ("Excerpt from SOME TITLE").
        val firstLine = foldQuotes(firstNonEmptyLine(openingText))
        return foldQuotes(openingText).graphemeCount() < 80 &&
            (firstLine.startsWith("excerpt from ") || firstLine.startsWith("an excerpt from "))
    }

    private fun isUntitledSingleBackSpine(openingText: String): Boolean {
        if (openingText.isEmpty()) return false
        val foldedHead = foldQuotes(openingText.graphemePrefix(OPENING_TEXT_LIMIT))
        if (untitledSingleBackBanners.any { foldedHead.startsWith(it) }) return true
        val firstLine = foldQuotes(firstNonEmptyLine(openingText))
        if (firstLine.isEmpty() || firstLine.graphemeCount() > 80) return false

        if (firstLine == "about the book") return true
        if (matchesPrefix(firstLine, untitledStandaloneHeadings)) {
            // Not a prose sentence that happens to be one line
            // ("Acknowledgments were never..."): a standalone heading is the
            // keyword, or seven words or fewer with no sentence punctuation.
            val words = firstLine.split(' ').filter { it.isNotEmpty() }
            if (firstLine == "copyright" || firstLine.startsWith("copyright ")) {
                return "all rights reserved" in foldedHead || "work of fiction" in foldedHead
            }
            if (words.size <= 7 && firstLine.none { it == '.' || it == '!' || it == '?' }) return true
        }

        return matchesPrefix(firstLine, untitledCorroboratedBackHeadings) &&
            firstLine.split(' ').count { it.isNotEmpty() } <= 6 &&
            backCorroborationCues.any { containsWordPhrase(it, foldedHead) }
    }

    private val selfIntroPrefixes: List<String> = listOf("i am ", "i'm ", "my name is ", "call me ", "signed ")

    private fun hasEditorialCorroboration(
        rawTitles: List<String>,
        openingText: String,
        authors: List<String>,
        cues: List<String>,
    ): Boolean {
        val norms = rawTitles.map(BookIdentityScrubber::normalised)
        for (norm in norms) {
            val byline = extractTitleByline(norm)
            if (byline != null && isThirdPartyAuthor(byline, authors)) return true
            if (cues.any { containsWordPhrase(it, norm) }) return true
        }
        if (openingText.isEmpty()) return false
        val head = openingText.graphemePrefix(OPENING_TEXT_LIMIT)
        val byline = extractOpeningByline(head)
        if (byline != null && isThirdPartyAuthor(byline, authors)) return true
        val isEssayHeading = norms.any { norm -> openingBylineHeadings.any { matchesPrefix(norm, listOf(it)) } }
        if (isEssayHeading && mentionsBookAuthorInProse(head, authors)) return true
        val folded = foldQuotes(head)
        return cues.any { containsWordPhrase(it, folded) }
    }

    /**
     * Whether the opening prose of an introduction, foreword, preface or
     * afterword in a single-author book names the book's own author in full
     * and goes on naming them (one of the name's words at least three
     * times), leaving out short signature lines and self-introductions. This
     * tells an essay written *about* the author from the author's own preface,
     * which may mention a brand, a quotation or a dateline once.
     */
    private fun mentionsBookAuthorInProse(openingText: String, authors: List<String>): Boolean {
        val soleAuthor = authors.singleOrNull() ?: return false
        val tokens = alphabeticTokens(soleAuthor)
        if (tokens.size < 2 || tokens.count { it.graphemeCount() >= 2 } < 2) return false
        val authorPhrase = tokens.joinToString(" ")

        val proseLines = lines(openingText.replace(OBJECT_REPLACEMENT, ""))
            .map { it.trimmingWhitespaceAndNewlines() }
            .filter { it.splitOnWhitespace().size > 6 }
        if (proseLines.isEmpty()) return false

        val prose = foldQuotes(proseLines.joinToString(" "))
        if (!containsWordPhrase(authorPhrase, prose)) return false
        if (selfIntroPrefixes.any { containsWordPhrase(it + authorPhrase, prose) }) return false
        val proseWords = splitOnNonLetters(prose)
        return tokens.filter { it.graphemeCount() >= 3 }.any { token -> proseWords.count { it == token } >= 3 }
    }

    private fun foldQuotes(text: String): String {
        var folded = text.lowercasedSwift().replace(OBJECT_REPLACEMENT, " ")
        for ((curly, straight) in QUOTE_FOLDS) folded = folded.replace(curly, straight)
        return folded.splitOnWhitespace().joinToString(" ")
    }

    private val QUOTE_FOLDS = listOf("’" to "'", "‘" to "'", "“" to "\"", "”" to "\"", "—" to "-", "–" to "-")

    private const val OBJECT_REPLACEMENT = "￼"

    /** Whether [phrase] occurs in [text] with no letter either side of it. */
    private fun containsWordPhrase(phrase: String, text: String): Boolean {
        var searchStart = 0
        while (true) {
            val found = text.indexOf(phrase, searchStart)
            if (found < 0) return false
            val end = found + phrase.length
            val beforeOk = found == 0 || !isSwiftLetter(text.codePointBefore(found))
            val afterOk = end == text.length || !isSwiftLetter(text.codePointAt(end))
            if (beforeOk && afterOk) return true
            searchStart = found + 1
        }
    }

    /**
     * The `<name>` of a normalised title ending in `" by <name>"`, ignoring a
     * subtitle after a colon ("Introduction: Guided by Invisible Hands").
     */
    private fun extractTitleByline(norm: String): String? {
        val at = norm.lastIndexOf(" by ")
        if (at < 0) return null
        if (':' in norm.substring(0, at)) return null
        val candidate = norm.substring(at + 4).trimmingWhitespaceAndNewlines()
        val words = candidate.splitOnWhitespace()
        if (words.size !in 2..4) return null
        val valid = words.all { word ->
            val first = word.codePointAt(0)
            isSwiftLetter(first) && word.codePoints().allMatch { isSwiftLetter(it) || it == '.'.code || it == '\''.code || it == '-'.code }
        }
        return if (valid) words.joinToString(" ") else null
    }

    /**
     * A capitalised third-party byline in the opening lines, such as
     * "By Jane Doe" or "Afterword by Jane Doe".
     */
    private fun extractOpeningByline(openingText: String): String? {
        // The first two short lines only, so an opening sentence ("By most
        // standards...") is not taken for a byline.
        val firstLines = lines(openingText.graphemePrefix(250).replace(OBJECT_REPLACEMENT, "")).take(2)
        for (rawLine in firstLines) {
            val line = rawLine.trimmingWhitespaceAndNewlines()
            if (line.isEmpty() || line.graphemeCount() > 80) continue
            val words = line.splitOnWhitespace()
            if (words.size < 3) continue
            for (index in words.indices) {
                if (words[index].lowercasedSwift() != "by") continue
                val validAnchor = if (index == 0) {
                    true
                } else {
                    words[index - 1].lowercasedSwift().trimmingCharacters(":,-") in openingBylineHeadings
                }
                if (!validAnchor) continue
                val collected = ArrayList<String>()
                for (next in words.drop(index + 1).take(3)) {
                    val cleaned = next.replace("’", "'").replace("‘", "'").trimmingCharacters(",;:()\"'")
                    if (cleaned.isEmpty()) break
                    if (!isSwiftUppercase(cleaned.codePointAt(0))) break
                    if (!cleaned.codePoints().allMatch { isSwiftLetter(it) || it == '.'.code || it == '\''.code || it == '-'.code }) break
                    collected.add(cleaned)
                }
                if (collected.size >= 2) return collected.joinToString(" ")
            }
        }
        return null
    }

    private fun isThirdPartyAuthor(candidate: String, bookAuthors: List<String>): Boolean {
        val knownAuthors = bookAuthors.filter { author ->
            val norm = BookIdentityScrubber.normalised(author)
            norm.isNotEmpty() && norm != "unknown" && norm != "anonymous"
        }
        if (knownAuthors.isEmpty()) return false
        val rawTokens = alphabeticTokens(candidate)
        val rawFirst = rawTokens.firstOrNull() ?: return false
        if (rawFirst in nonNameWords) return false
        val candidateTokens = rawTokens.filter { it.graphemeCount() >= 2 }
        val first = candidateTokens.firstOrNull() ?: return false
        if (first in nonNameWords) return false
        for (author in knownAuthors) {
            val authorTokens = alphabeticTokens(author).toSet()
            if (authorTokens.isEmpty()) continue
            // The whole candidate, or its first two name words, so a byline
            // with a stray word after the name still matches the author.
            if (candidateTokens.all { it in authorTokens }) return false
            if (candidateTokens.size >= 2 && candidateTokens.take(2).all { it in authorTokens }) return false
        }
        return true
    }

    private fun alphabeticTokens(text: String): List<String> = splitOnNonLetters(text.lowercasedSwift())

    /** `split { !$0.isLetter }`: runs of letters, empty pieces omitted. */
    private fun splitOnNonLetters(text: String): List<String> {
        val pieces = ArrayList<String>()
        val current = StringBuilder()
        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            index += Character.charCount(codePoint)
            if (isSwiftLetter(codePoint)) {
                current.appendCodePoint(codePoint)
            } else if (current.isNotEmpty()) {
                pieces.add(current.toString())
                current.setLength(0)
            }
        }
        if (current.isNotEmpty()) pieces.add(current.toString())
        return pieces
    }

    /** `split(whereSeparator: \.isNewline)`: the lines, empty ones omitted, a CR LF one break. */
    private fun lines(text: String): List<String> {
        val pieces = ArrayList<String>()
        var start = 0
        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            val width = Character.charCount(codePoint)
            if (isSwiftNewline(codePoint)) {
                if (index > start) pieces.add(text.substring(start, index))
                start = index + width
            }
            index += width
        }
        if (start < text.length) pieces.add(text.substring(start))
        return pieces
    }
}
