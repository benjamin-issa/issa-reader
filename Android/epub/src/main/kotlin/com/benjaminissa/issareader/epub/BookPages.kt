package com.benjaminissa.issareader.epub

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * Single-page book numbering: embedded print pages when the EPUB carries a
 * valid page list, or text-calibrated simulated pages otherwise.
 *
 * Built once per book open from the EPUB's page list and per-spine visible
 * character counts (never from raw file sizes, which read-along timing spans
 * nearly double). Never lays out any chapter other than the one on screen.
 *
 * Ported from `BookPages.swift` (PR #28), with the confirmed findings of its
 * review fixed here rather than copied; `Android/PORTING.md` lists each one.
 */
class BookPages private constructor(
    /** How the book's page numbers were derived. */
    val source: Source,
    /**
     * The last page of the book's numbered run (real), or the number of
     * simulated pages. Not simply the largest label: one stray label far past
     * the run would otherwise set every total.
     */
    val totalPages: Int,
    private val backing: Backing,
    /**
     * The first page of the book's numbered run: 601 for a volume that
     * continues another's numbering, and 1 for simulated pages. With
     * [totalPages], the range Go to page offers.
     */
    val firstPage: Int = 1,
) {
    /** How the book's page numbers were derived. */
    enum class Source { REAL, SIMULATED }

    /**
     * Where a page begins in the book: an element anchor for real print pages,
     * or a 0...1 progression into a spine item for simulated pages.
     */
    sealed interface Target {
        data class Fragment(val spineIndex: Int, val fragment: String?) : Target
        data class Progression(val spineIndex: Int, val progression: Double) : Target
    }

    /**
     * One resolved page readout for the screen currently on display.
     *
     * Always a single page — never a range. Non-numbered pages (Roman front
     * matter, titled pages) omit [total] so the footer never prints `iv / 641`
     * or `50 / iv`.
     */
    data class Display(val label: String, val total: Int?) {
        val footerText: String get() = if (total != null) "$label / $total" else label

        /** Whether the label is a page number, Arabic or Roman, rather than a titled page ("Cover Page"). */
        val isNumber: Boolean get() = total != null || isNumberLike(label)

        /**
         * The page said aloud. "Page" goes before a number, Arabic or Roman,
         * and nowhere else: a titled label is its own name, and Swift's
         * "Page Cover Page" is what prefixing it said.
         */
        val spokenText: String
            get() = when {
                total != null -> "Page $label of $total"
                isNumber -> "Page $label"
                else -> label
            }
    }

    /** A page the reader asked for, and the readout that page shows once there. */
    data class Jump(val target: Target, val display: Display)

    private sealed interface Backing {
        data class Real(
            val markersBySpine: Map<Int, List<Marker>>,
            val carriedIn: Map<Int, Marker>,
            val carriedInGapChars: Map<Int, Int>,
            val firstMarkedSpine: Int,
            val lastNumberedSpine: Int,
            val maxCarryChars: Int,
            val jumpByLabel: Map<String, Pair<Target, Marker>>,
            val arabicTargets: List<ArabicTarget>,
        ) : Backing

        data class Simulated(val spineChars: List<Int>, val cumulativeChars: List<Int>) : Backing
    }

    private data class Marker(val label: String, val arabicNumber: Int?, val fragment: String?)

    private data class ArabicTarget(val number: Int, val target: Target, val marker: Marker)

    // Resolving the screen's single page

    /**
     * Resolves the single page to display for the visible range on screen.
     *
     * Uses the unified **first page starting on screen** rule (falling back to
     * the running page carried into the screen). Returns null on unnumbered
     * sections of a real-page book (e.g. cover or unpaginated back matter),
     * telling the footer to show book percentage instead.
     */
    fun display(
        spineIndex: Int,
        screenStart: Int,
        screenEnd: Int,
        chapterLength: Int,
        fragmentOffset: (String) -> Int?,
    ): Display? = when (backing) {
        is Backing.Real -> realDisplay(
            backing,
            spineIndex = spineIndex,
            screenStart = maxOf(0, screenStart),
            screenEnd = maxOf(screenStart, screenEnd),
            fragmentOffset = fragmentOffset,
        )
        is Backing.Simulated -> simulatedDisplay(
            backing,
            spineIndex = spineIndex,
            screenStart = maxOf(0, screenStart),
            screenEnd = maxOf(screenStart, screenEnd),
            chapterLength = chapterLength,
        )
    }

    private fun realDisplay(
        real: Backing.Real,
        spineIndex: Int,
        screenStart: Int,
        screenEnd: Int,
        fragmentOffset: (String) -> Int?,
    ): Display? {
        val markers = real.markersBySpine[spineIndex].orEmpty()
        val positioned = markers.mapIndexedNotNull { order, marker ->
            val offset = if (marker.fragment != null) fragmentOffset(marker.fragment) else 0
            offset?.let { Triple(it, order, marker) }
        }.sortedWith(compareBy({ it.first }, { it.second }))

        // Collapse stacked markers at the exact same offset (blank print pages)
        // to the last one at that position so chapter openings don't show a
        // skipped blank page.
        val collapsed = ArrayList<Pair<Int, Marker>>(positioned.size)
        for ((offset, _, marker) in positioned) {
            if (collapsed.isNotEmpty() && collapsed.last().first == offset) {
                collapsed[collapsed.size - 1] = offset to marker
            } else {
                collapsed.add(offset to marker)
            }
        }

        // 1. First marker that begins inside the visible range.
        val startsOnScreen = collapsed.firstOrNull { (offset, _) ->
            if (screenEnd > screenStart) offset in screenStart until screenEnd else offset == screenStart
        }
        if (startsOnScreen != null) return makeDisplay(startsOnScreen.second)

        // 2. Last marker earlier in this same document (within the carry cap).
        val earlier = collapsed.lastOrNull { it.first <= screenStart }
        if (earlier != null) {
            if (screenStart - earlier.first > real.maxCarryChars) return null
            return makeDisplay(earlier.second)
        }

        // 3. Carried in from an earlier spine item — only inside the book's
        // numbered stretch and within the carry cap, never into unnumbered
        // front matter or trailing previews. The gap counts the text after the
        // carried marker in its own document too (see `buildReal`).
        if (spineIndex < real.firstMarkedSpine || spineIndex > real.lastNumberedSpine) return null
        val carried = real.carriedIn[spineIndex] ?: return null
        val gap = (real.carriedInGapChars[spineIndex] ?: 0) + screenStart
        if (gap > real.maxCarryChars) return null
        return makeDisplay(carried)
    }

    /**
     * A marker's readout. The total goes only with a number inside the book's
     * run: a Roman or titled page has none, and nor does a stray label on
     * either side of it — past the run's end, which would otherwise read as
     * "550 / 300", or before its start, as prelims numbered 1–4 in a volume
     * numbered 601–900 would read "1 / 900" (the Android review's finding 16).
     */
    private fun makeDisplay(marker: Marker): Display {
        val number = marker.arabicNumber
        return Display(label = marker.label, total = if (number != null && number in firstPage..totalPages) totalPages else null)
    }

    private fun simulatedDisplay(
        sim: Backing.Simulated,
        spineIndex: Int,
        screenStart: Int,
        screenEnd: Int,
        chapterLength: Int,
    ): Display? {
        if (spineIndex !in sim.spineChars.indices) return null
        val chapterChars = sim.spineChars[spineIndex].toDouble()
        val startFraction = if (chapterLength > 0) (screenStart.toDouble() / chapterLength).coerceIn(0.0, 1.0) else 0.0
        val endFraction = if (chapterLength > 0) {
            (screenEnd.toDouble() / chapterLength).coerceIn(startFraction, 1.0)
        } else {
            1.0
        }

        val base = sim.cumulativeChars[spineIndex].toDouble()
        val startGlobal = base + startFraction * chapterChars
        val endGlobal = base + endFraction * chapterChars
        val step = simulatedCharactersPerPage.toDouble()

        // Same first-boundary-on-screen rule as real pages: page `k + 1` starts
        // at global character `k * step`.
        val nextBoundary = maxOf(0, ceil(startGlobal / step).toInt())
        val page = if (nextBoundary * step < endGlobal && nextBoundary + 1 <= totalPages) {
            nextBoundary + 1
        } else {
            minOf(totalPages, maxOf(1, floor(startGlobal / step).toInt() + 1))
        }
        return Display(label = "$page", total = totalPages)
    }

    // Go to Page

    /**
     * Resolves a user-entered page string (`"50"`, `"iv"`, `"p. 12"`) to a
     * navigation target, or null if the input doesn't name a page in this book.
     */
    fun target(query: String): Target? = jump(query)?.target

    /**
     * [target], with the readout the page it lands on shows: the label the
     * book gives that page, which for a skipped blank page (14, between 13 and
     * 15) is the page it lands on, 13.
     */
    fun jump(query: String): Jump? {
        val cleaned = cleanLabel(query)
        if (cleaned.isEmpty()) return null
        return when (backing) {
            is Backing.Real -> {
                backing.jumpByLabel[cleaned.lowercase()]?.let { (target, marker) ->
                    return Jump(target, makeDisplay(marker))
                }
                // If the reader typed a skipped blank Arabic page (e.g. 14 when
                // the print book only tagged 13 and 15), land on the nearest
                // lower page.
                val number = plainArabicNumber(cleaned) ?: return null
                if (number > totalPages || number < firstPage) return null
                backing.arabicTargets.lastOrNull { it.number <= number }?.let { Jump(it.target, makeDisplay(it.marker)) }
            }
            is Backing.Simulated -> {
                val number = plainArabicNumber(cleaned) ?: return null
                if (number < 1 || number > totalPages) return null
                val globalOffset = (number - 1) * simulatedCharactersPerPage
                val display = Display("$number", totalPages)
                var fallbackIndex: Int? = null
                for (index in backing.spineChars.indices) {
                    val length = backing.spineChars[index]
                    if (length <= 0) continue
                    fallbackIndex = index
                    val start = backing.cumulativeChars[index]
                    if (start + length > globalOffset) {
                        val fraction = maxOf(0, globalOffset - start).toDouble() / length
                        return Jump(Target.Progression(index, fraction.coerceIn(0.0, 0.9999)), display)
                    }
                }
                fallbackIndex?.let { Jump(Target.Progression(it, 0.9999), display) }
            }
        }
    }

    /**
     * Where in its laid-out chapter a real page target lands, as a character
     * offset: the page's own anchor when the chapter has it, and otherwise a
     * place inside that page rather than the top of the chapter.
     *
     * The parser keeps no place for an anchor past the end of the trimmed
     * text — the page break that ends a chapter file, the usual mark for a
     * blank verso — nor for an id on a `<br>`. Swift then fell back to the
     * chapter's first page and called the jump a success (finding 2 of the
     * PR #28 review). Here, an anchor that does not resolve lands just before
     * the next marker in the same document that does, which is the end of the
     * page asked for; and with none after it, on the chapter's last character,
     * since a later page's anchor would otherwise have resolved.
     *
     * @return null for a target that is not a real page.
     */
    fun landingOffset(target: Target, chapterLength: Int, fragmentOffset: (String) -> Int?): Int? {
        if (target !is Target.Fragment || backing !is Backing.Real) return null
        val last = maxOf(0, chapterLength - 1)
        val fragment = target.fragment ?: return 0
        fragmentOffset(fragment)?.let { return it.coerceIn(0, last) }
        val markers = backing.markersBySpine[target.spineIndex].orEmpty()
        val at = markers.indexOfFirst { it.fragment == fragment }
        if (at >= 0) {
            for (later in markers.subList(at + 1, markers.size)) {
                val offset = later.fragment?.let(fragmentOffset) ?: continue
                return (offset - 1).coerceIn(0, last)
            }
        }
        return last
    }

    companion object {
        /**
         * Visible characters per simulated page (~320 English words),
         * calibrated against real print-edition page lists across trade books.
         */
        const val simulatedCharactersPerPage = 1800

        /**
         * Books with fewer visible characters than this (e.g. image-only
         * comics) skip simulated pagination and stay on book percentage.
         */
        private const val minimumSimulatedCharacters = 200

        /**
         * A real print page carries forward at most this many of the book's
         * own average print pages past its marker before yielding to `%` on
         * long unnumbered stretches (e.g. unpaginated back-matter or endnotes).
         */
        private const val maxCarryPages = 3.0

        // Building

        /**
         * Counts visible text characters in every spine item and builds real
         * or simulated pagination. Blocking: run it off the main thread.
         *
         * @param isCancelled asked between spine items; a build it stops
         *   returns null, for a caller that has stopped wanting it.
         */
        fun build(epubPackage: EpubPackage, isCancelled: () -> Boolean = { false }): BookPages? {
            val wanted = markerFragmentsBySpine(epubPackage)
            val lengths = ArrayList<Int>(epubPackage.spine.size)
            val offsets = HashMap<Int, Map<String, Int>>()
            for ((index, item) in epubPackage.spine.withIndex()) {
                if (isCancelled()) return null
                val data = try {
                    epubPackage.archive.read(item.href)
                } catch (_: Exception) {
                    null
                }
                if (data == null) {
                    lengths.add(0)
                    continue
                }
                val scan = scan(data, wanted[index].orEmpty())
                lengths.add(scan.length)
                if (scan.idOffsets.isNotEmpty()) offsets[index] = scan.idOffsets
            }
            if (isCancelled()) return null
            return build(epubPackage, lengths, offsets)
        }

        /**
         * The testable entry point, with precomputed per-spine visible
         * character counts and, where known, where in its document each
         * marker's anchor falls (in the same characters).
         */
        fun build(
            epubPackage: EpubPackage,
            textLengths: List<Int>,
            markerOffsets: Map<Int, Map<String, Int>> = emptyMap(),
        ): BookPages? {
            val counts = if (textLengths.size == epubPackage.spine.size) {
                textLengths
            } else {
                epubPackage.spine.indices.map { textLengths.getOrElse(it) { 0 } }
            }
            return buildReal(epubPackage, counts, markerOffsets) ?: buildSimulated(counts)
        }

        private data class Resolved(val spineIndex: Int, val order: Int, val marker: Marker)

        /** The page list resolved to spine items and put in reading order. */
        private fun resolvedMarkers(epubPackage: EpubPackage): List<Resolved> {
            if (epubPackage.pageList.isEmpty() || epubPackage.spine.isEmpty()) return emptyList()
            val spineIndexByHref = HashMap<String, Int>(epubPackage.spine.size)
            for ((index, item) in epubPackage.spine.withIndex()) spineIndexByHref.putIfAbsent(item.href, index)
            // Resolve to spine indices and stable-sort into reading order so
            // out-of-order NCX page lists follow the spine.
            val resolved = ArrayList<Resolved>(epubPackage.pageList.size)
            for ((order, point) in epubPackage.pageList.withIndex()) {
                val spineIndex = spineIndexByHref[point.href] ?: continue
                val cleaned = cleanLabel(point.title)
                if (cleaned.isEmpty()) continue
                resolved.add(Resolved(spineIndex, order, Marker(cleaned, plainArabicNumber(cleaned), point.fragment)))
            }
            return resolved.sortedWith(compareBy({ it.spineIndex }, { it.order }))
        }

        private fun markerFragmentsBySpine(epubPackage: EpubPackage): Map<Int, Set<String>> {
            val wanted = HashMap<Int, MutableSet<String>>()
            for (entry in resolvedMarkers(epubPackage)) {
                val fragment = entry.marker.fragment ?: continue
                wanted.getOrPut(entry.spineIndex) { HashSet() }.add(fragment)
            }
            return wanted
        }

        private fun buildReal(
            epubPackage: EpubPackage,
            textLengths: List<Int>,
            markerOffsets: Map<Int, Map<String, Int>>,
        ): BookPages? {
            val resolved = resolvedMarkers(epubPackage)
            if (resolved.isEmpty()) return null

            val markersBySpine = LinkedHashMap<Int, MutableList<Marker>>()
            val jumpByLabel = HashMap<String, Pair<Target, Marker>>()
            val arabicByNumber = HashMap<Int, Pair<Target, Marker>>()
            for (entry in resolved) {
                markersBySpine.getOrPut(entry.spineIndex) { ArrayList() }.add(entry.marker)
                val target = Target.Fragment(entry.spineIndex, entry.marker.fragment)
                jumpByLabel.putIfAbsent(entry.marker.label.lowercase(), target to entry.marker)
                entry.marker.arabicNumber?.let { arabicByNumber.putIfAbsent(it, target to entry.marker) }
            }

            // Reject broken/stub page lists (e.g. a single "iv", a 6-page
            // closing bonus excerpt, or a sparse list of chapter starts) so
            // they fall back cleanly to simulated pages.
            val numbered = numberedRun(arabicByNumber.keys) ?: return null
            val firstPage = numbered.first()
            val lastPage = numbered.last()
            val numberedSet = numbered.toHashSet()

            val totalTextChars = textLengths.sum()
            val markedTextChars = markersBySpine.keys.sumOf { textLengths[it] }
            if (totalTextChars > 0) {
                if (markedTextChars * 2 < totalTextChars) return null
            } else {
                val totalWeight = epubPackage.spineWeights.sum()
                val markedWeight = markersBySpine.keys.sumOf { epubPackage.spineWeights.getOrElse(it) { 0.0 } }
                if (totalWeight != 0.0 && markedWeight * 2 < totalWeight) return null
            }

            val firstMarked = markersBySpine.keys.min()
            // The numbered stretch ends at the last spine item whose pages
            // carry their run forward: numbered pages higher than the
            // numbered item before it. Not simply the last item with a
            // marker: a copyright page ("iv"), or a single page an ebook
            // moves to the very end, would otherwise make every unnumbered
            // preview before it count as numbered, and carry the last body
            // page into them (finding 9 of the review). Nor the item that
            // last set a new highest page: an omnibus whose numbering starts
            // again at 1 never passes the first volume's last page, and its
            // second volume lost its carried page (the Android review's
            // finding 15).
            var lastNumbered = firstMarked
            var previousBest: Int? = null
            for ((spineIndex, markers) in markersBySpine.entries.sortedBy { it.key }) {
                val best = markers.mapNotNull { marker -> marker.arabicNumber?.takeIf { it in numberedSet } }.maxOrNull() ?: continue
                if (previousBest == null || best > previousBest) lastNumbered = spineIndex
                previousBest = best
            }

            // What carries into each later document, and how much text lies
            // between it and that document's start. Swift counted only the
            // unmarked documents in between, never the text after the marker
            // in its own, so a page number came back thousands of characters
            // after rule 2 had already let it go (finding 8). The marker is the
            // one furthest into its document, where the scan found it.
            val carriedIn = HashMap<Int, Marker>()
            val carriedInGapChars = HashMap<Int, Int>()
            var lastMarker: Marker? = null
            var gapChars = 0
            for (index in epubPackage.spine.indices) {
                lastMarker?.let {
                    carriedIn[index] = it
                    carriedInGapChars[index] = gapChars
                }
                val markers = markersBySpine[index]
                if (!markers.isNullOrEmpty()) {
                    val (tail, tailOffset) = tailMarker(markers, markerOffsets[index].orEmpty())
                    lastMarker = tail
                    gapChars = if (tailOffset == null) 0 else maxOf(0, textLengths[index] - tailOffset)
                } else if (lastMarker != null) {
                    gapChars += textLengths[index]
                }
            }

            val pagesInRun = lastPage - firstPage + 1
            val avgCharsPerPage = if (markedTextChars > 0) {
                maxOf(1.0, markedTextChars.toDouble() / pagesInRun)
            } else {
                simulatedCharactersPerPage.toDouble()
            }
            val maxCarryChars = maxOf(simulatedCharactersPerPage, (avgCharsPerPage * maxCarryPages).roundToInt())

            val arabicTargets = arabicByNumber.entries
                .sortedBy { it.key }
                .map { ArabicTarget(it.key, it.value.first, it.value.second) }

            return BookPages(
                source = Source.REAL,
                totalPages = lastPage,
                firstPage = firstPage,
                backing = Backing.Real(
                    markersBySpine = markersBySpine,
                    carriedIn = carriedIn,
                    carriedInGapChars = carriedInGapChars,
                    firstMarkedSpine = firstMarked,
                    lastNumberedSpine = lastNumbered,
                    maxCarryChars = maxCarryChars,
                    jumpByLabel = jumpByLabel,
                    arabicTargets = arabicTargets,
                ),
            )
        }

        /**
         * The page numbers that make up the book's numbered run, ascending, or
         * null when the list is too sparse to be one.
         *
         * Swift took the single largest label as both the density test's
         * denominator and the total (finding 11 of the review), so a volume
         * numbered 601–900 was refused, and labels 1–300 with one stray 550
         * read "N / 550" everywhere. Here the labels are split into clusters
         * wherever the gap between neighbours is wide (20 pages, or a tenth of
         * the page number for long books); a cluster of fewer than three — or
         * than a twentieth of all the labels — is a stray, set aside. What is
         * left must hold most of the labels, and fill at least half of the
         * span it covers: a sparse list of chapter starts does neither.
         */
        private fun numberedRun(numbers: Collection<Int>): List<Int>? {
            val distinct = numbers.toSortedSet().toList()
            if (distinct.isEmpty()) return null
            val clusters = ArrayList<MutableList<Int>>()
            for (number in distinct) {
                val current = clusters.lastOrNull()
                val previous = current?.last()
                if (current != null && previous != null && number - previous <= maxOf(20, previous / 10)) {
                    current.add(number)
                } else {
                    clusters.add(mutableListOf(number))
                }
            }
            val smallest = maxOf(3, distinct.size / 20)
            val run = clusters.filter { it.size >= smallest }.flatten()
            if (run.isEmpty() || run.size * 2 < distinct.size) return null
            if (run.size * 2 < run.last() - run.first() + 1) return null
            return run
        }

        /** The marker furthest into its document, and how far that is, when the scan found it. */
        private fun tailMarker(markers: List<Marker>, offsets: Map<String, Int>): Pair<Marker, Int?> {
            var best: Pair<Marker, Int>? = null
            for (marker in markers) {
                val offset = if (marker.fragment == null) 0 else offsets[marker.fragment] ?: continue
                if (best == null || offset >= best.second) best = marker to offset
            }
            return best ?: (markers.last() to null)
        }

        private fun buildSimulated(textLengths: List<Int>): BookPages? {
            val totalChars = textLengths.sum()
            if (totalChars < minimumSimulatedCharacters) return null
            val cumulative = ArrayList<Int>(textLengths.size)
            var running = 0
            for (length in textLengths) {
                cumulative.add(running)
                running += length
            }
            val total = maxOf(1, (totalChars + simulatedCharactersPerPage - 1) / simulatedCharactersPerPage)
            return BookPages(Source.SIMULATED, total, Backing.Simulated(textLengths, cumulative))
        }

        // Label cleaning

        /**
         * Tidies common publisher wrapper chrome (`[Pg 12]`, `{xiv}`, `p. 5`,
         * `Page i`) while leaving the underlying page label intact.
         */
        fun cleanLabel(raw: String): String {
            var value = raw.trimmingWhitespaceAndNewlines()
            if (value.isEmpty()) return ""

            // Strip one matching enclosing bracket pair if non-empty inside.
            for ((open, close) in listOf('[' to ']', '{' to '}', '(' to ')')) {
                if (value.first() == open && value.last() == close && value.length > 2) {
                    val inner = value.substring(1, value.length - 1).trimmingWhitespaceAndNewlines()
                    if (inner.isNotEmpty()) value = inner
                    break
                }
            }

            // Strip a leading "page", "pg.", "pg", "pp.", or "p." prefix if a
            // label remains after it.
            val lower = value.lowercase()
            for (prefix in listOf("page ", "page.", "pg. ", "pg.", "pg ", "pp. ", "pp.", "p. ", "p.")) {
                if (lower.startsWith(prefix)) {
                    val rest = value.substring(prefix.length).trimmingWhitespaceAndNewlines()
                    if (rest.isNotEmpty()) value = rest
                    break
                }
            }
            return value
        }

        /**
         * Plain positive Arabic page number (`"1"`…`"9999"`), rejecting leading
         * zeros (`"02"`), signs (`"-1"`), Roman numerals, and alphanumeric labels.
         */
        internal fun plainArabicNumber(label: String): Int? {
            if (label.isEmpty() || label.first() == '0') return null
            if (!label.all { it in '0'..'9' }) return null
            return label.toIntOrNull()?.takeIf { it > 0 }
        }

        /** Whether a label is a page number in either numeral system: what "Page" may go before. */
        internal fun isNumberLike(label: String): Boolean =
            plainArabicNumber(label) != null || (label.isNotEmpty() && romanNumeral.matches(label))

        /** A Roman numeral, either case: "iv", "XIV", "mcm". Not "Civil", which only shares its letters. */
        private val romanNumeral = Regex("(?i)m{0,4}(cm|cd|d?c{0,3})(xc|xl|l?x{0,3})(ix|iv|v?i{0,3})")

        // Visible-text length scanner

        /** What a scan of one document found: its visible length and where the asked-for ids fall in it. */
        internal data class TextScan(val length: Int, val idOffsets: Map<String, Int>)

        /** Counts visible text characters in every spine document. */
        fun textLengths(epubPackage: EpubPackage): List<Int> = epubPackage.spine.map { item ->
            val data = try {
                epubPackage.archive.read(item.href)
            } catch (_: Exception) {
                return@map 0
            }
            visibleTextLength(data)
        }

        internal fun visibleTextLength(data: ByteArray): Int = scan(data, emptySet()).length

        /**
         * Counts the visible text in one document, ignoring tags, comments,
         * `<head>`, `<script>` and `<style>`, and notes where each of [ids]
         * first appears, in the same count.
         *
         * Decoded first, by the encoding the document declares or begins
         * with — the XML reader's own rule — and only then counted, one per
         * Unicode scalar as Swift's byte scanner counts. Swift read the raw
         * bytes as UTF-8, so a UTF-16 chapter counted every NUL byte as a
         * character, never recognised `<head>` or `<style>` through the NULs
         * between their letters, and came out more than twice its length
         * (finding 15 of the review). A document that will not decode is
         * read as UTF-8 with replacements, which is what Swift's count was.
         */
        internal fun scan(data: ByteArray, ids: Set<String>): TextScan {
            val text = try {
                XmlReader.decode(data)
            } catch (_: XmlSyntaxError) {
                String(data, Charsets.UTF_8)
            }
            val count = text.length
            val offsets = HashMap<String, Int>()
            var i = 0
            var total = 0
            var lastWasSpace = true
            var skipTag: String? = null

            while (i < count) {
                val c = text[i]

                if (c == '<') {
                    // XML comment <!-- ... -->
                    if (text.startsWith("<!--", i)) {
                        val end = text.indexOf("-->", i + 4)
                        i = if (end < 0) count else end + 3
                        continue
                    }

                    // Tag name scan
                    var j = i + 1
                    val isClosing = j < count && text[j] == '/'
                    if (isClosing) j += 1
                    val nameStart = j
                    while (j < count) {
                        val n = text[j]
                        if (n == '>' || n == '/' || n == ' ' || n == '\t' || n == '\n' || n == '\r') break
                        j += 1
                    }
                    val name = text.substring(nameStart, j).lowercase()

                    // Advance past '>' (respecting quoted attributes)
                    val attributesStart = j
                    var quote = '\u0000'
                    var selfClosing = false
                    var attributesEnd = count
                    while (j < count) {
                        val n = text[j]
                        if (quote != '\u0000') {
                            if (n == quote) quote = '\u0000'
                        } else if (n == '"' || n == '\'') {
                            quote = n
                        } else if (n == '>') {
                            selfClosing = j > i + 1 && text[j - 1] == '/'
                            attributesEnd = j
                            j += 1
                            break
                        }
                        j += 1
                    }

                    if (name == "head" || name == "script" || name == "style") {
                        if (isClosing) {
                            if (skipTag == name) skipTag = null
                        } else if (!selfClosing && skipTag == null) {
                            skipTag = name
                        }
                    }

                    // Block boundaries separate adjacent words just like
                    // rendered paragraphs do.
                    if (skipTag == null && !lastWasSpace && name in blockTags) {
                        total += 1
                        lastWasSpace = true
                    }

                    if (!isClosing && ids.isNotEmpty() && skipTag == null) {
                        idAttribute(text, attributesStart, minOf(attributesEnd, count))?.let { id ->
                            if (id in ids) offsets.putIfAbsent(id, total)
                        }
                    }

                    i = j
                    continue
                }

                if (skipTag != null) {
                    i += 1
                    continue
                }

                // HTML entity (&nbsp;, &mdash;, &#8212;) -> 1 character
                if (c == '&') {
                    var j = i + 1
                    val limit = minOf(count, i + 14)
                    var closed = false
                    while (j < limit) {
                        val n = text[j]
                        if (n == ';') {
                            closed = true
                            j += 1
                            break
                        }
                        if (n == '<' || n == ' ' || n == '\n' || n == '\r' || n == '\t') break
                        j += 1
                    }
                    if (closed) {
                        total += 1
                        lastWasSpace = false
                        i = j
                        continue
                    }
                }

                // ASCII whitespace collapses to a single space
                if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
                    if (!lastWasSpace) {
                        total += 1
                        lastWasSpace = true
                    }
                    i += 1
                    continue
                }

                // Count each scalar once: the second half of a surrogate pair
                // is the same character as the first.
                if (!c.isLowSurrogate()) {
                    total += 1
                    lastWasSpace = false
                }
                i += 1
            }

            // Trim trailing collapsed space
            if (total > 0 && lastWasSpace) total -= 1
            return TextScan(total, offsets.mapValues { minOf(it.value, total) })
        }

        private val blockTags = setOf("p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "br", "tr", "td", "th", "div")

        /** The value of an `id` attribute between a tag's name and its end, if it has one. */
        private fun idAttribute(text: String, start: Int, end: Int): String? {
            var i = start
            while (i < end) {
                while (i < end && (text[i].isWhitespace() || text[i] == '/')) i += 1
                val nameStart = i
                while (i < end && !text[i].isWhitespace() && text[i] != '=' && text[i] != '/') i += 1
                val name = text.substring(nameStart, i)
                while (i < end && text[i].isWhitespace()) i += 1
                if (i >= end || text[i] != '=') {
                    if (name.isEmpty()) i += 1
                    continue
                }
                i += 1
                while (i < end && text[i].isWhitespace()) i += 1
                val value: String
                if (i < end && (text[i] == '"' || text[i] == '\'')) {
                    val quote = text[i]
                    val close = text.indexOf(quote, i + 1).let { if (it < 0 || it > end) end else it }
                    value = text.substring(i + 1, close)
                    i = close + 1
                } else {
                    val valueStart = i
                    while (i < end && !text[i].isWhitespace()) i += 1
                    value = text.substring(valueStart, i)
                }
                if (name == "id" || name == "xml:id") return value
            }
            return null
        }
    }
}
