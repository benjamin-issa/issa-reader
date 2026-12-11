package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.StorageRoot
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.safePathComponent
import com.benjaminissa.issareader.core.store.Migrator
import com.benjaminissa.issareader.core.store.SqliteDatabase
import com.benjaminissa.issareader.epub.EpubArchive
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.render.ArchiveImageSource
import com.benjaminissa.issareader.render.ChapterParser
import com.benjaminissa.issareader.render.ReaderStyle
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.BasicFileAttributes
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * One book's searchable text, on disk, bounded by where the reader has got to.
 *
 * A per-book SQLite file rather than rows in `LibraryStore`: the index is
 * derived, disposable and large (a novel is a few megabytes of passages and
 * their FTS index), it is deleted with the download, and keeping it out of the
 * catalogue means a rebuild can never corrupt the shelf. `<uuid>.sqlite` under
 * `StorageRoot/Ask`, which the app's backup rules leave out for the same
 * reason the books are: it is rebuildable from a file the device already has.
 *
 * The Swift store is an actor because the build is long and the reader may
 * ask, cancel, ask again and delete the book while it runs; serialising every
 * touch of the file is the cheapest way to make that safe. Here the actor is a
 * [Mutex] around every touch of the state and the files, released while a
 * chapter is parsed — which is where the actor is reentrant too — so a
 * `remove` arriving mid-build runs between chapters, exactly as it does there.
 * The per-chapter parsing runs on [io] outside the lock, so a 250,000-word book
 * does not hold the store while it inflates and parses.
 *
 * @param io where the files are read and written, and the chapters parsed.
 */
class AskIndexStore(
    directory: File? = null,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    paratextFilteringEnabled: Boolean = true,
) {
    private val directory: File = directory ?: defaultDirectory()

    /**
     * Whether a book's front- and back-matter paratext is left out of what a
     * question reads ([FrontMatterClassifier]). On by default; set from
     * Settings › Ask AI ("Book extras") the moment it changes, with no index
     * rebuilt. Read under the store's lock, written from any thread. An
     * earlier volume of a series is filtered whatever this says
     * ([ParatextPolicy.FORCED]).
     */
    @Volatile
    private var paratextFilteringEnabled: Boolean = paratextFilteringEnabled

    /** Turns the paratext filter on or off at once, without rebuilding any index. */
    fun setParatextFilteringEnabled(enabled: Boolean) {
        paratextFilteringEnabled = enabled
    }

    /** Whether the paratext filter is on. */
    val isParatextFilteringEnabled: Boolean get() = paratextFilteringEnabled

    /** The actor's executor: held for every touch of [open], [building] and the files. */
    private val mutex = Mutex()

    /**
     * Open handles, keyed by book, each remembering the file it was opened
     * for. A reader asks several questions in a row about one book; re-opening
     * the file each time is pure cost.
     */
    private val open = HashMap<String, OpenIndex>()

    /**
     * One cached handle, and which file on disk it is a handle *to*.
     *
     * The pair is the whole point. A connection holds a descriptor, and a
     * descriptor outlives the name it was opened under: [build] publishes by
     * renaming `<uuid>.building.sqlite` over `<uuid>.sqlite`, which unlinks
     * the inode any handle opened beforehand is still pointing at. Keeping the
     * identity beside the handle is what lets [database] notice, and noticing
     * is the difference between one stale read and every read for that book
     * failing with a disk I/O error until the next [prepare].
     */
    private class OpenIndex(
        val database: SqliteDatabase,
        val identity: FileIdentity,
        /**
         * The book's paratext spines, as `meta['frontMatterSpines']` holds
         * them. Null while the book has not been classified, or its stored
         * classification is another version's: "not yet classified" is not
         * "classified, with nothing to hide".
         */
        var frontMatterSpines: FrontMatterClassifier.Classification?,
    )

    /**
     * Which file, as the file system means it — not which path: the platform's
     * file key, which on Linux and Android is the device and the inode.
     */
    internal data class FileIdentity(val key: Any) {
        companion object {
            /** The file at [file], or null where there is none. One `stat`. */
            fun of(file: File): FileIdentity? = try {
                val attributes = Files.readAttributes(file.toPath(), BasicFileAttributes::class.java)
                FileIdentity(
                    attributes.fileKey()
                        ?: listOf(attributes.creationTime(), attributes.lastModifiedTime(), attributes.size()),
                )
            } catch (_: Exception) {
                null
            }
        }
    }

    /**
     * Books with a build in flight, and the signal its waiters wait on.
     *
     * The build belongs to the caller that started it, so its cancellation is
     * still that caller's to make; a waiter only learns that it ended.
     */
    private val building = HashMap<String, CompletableDeferred<Unit>>()

    /**
     * Decoded span vectors, for the last [spanCacheBookLimit] books asked
     * about, least recently used first. A reader asks several questions in a
     * row about one book, and decoding every BLOB of it each time is pure
     * cost; more than two books' worth is memory a phone would rather have
     * back.
     */
    private val spanVectorCache = LinkedHashMap<SpanCacheKey, List<EmbeddedSpan>>(4, 0.75f, true)

    /**
     * How many books' vectors are kept. Two, which is what one book's
     * questions have always had; raised by [reserveSpanCache] while a series
     * is being asked about, and put back by [trimSpanCache] when the sheet
     * closes or the app goes to the background.
     */
    private var spanCacheBookLimit = DEFAULT_CACHED_SPAN_BOOKS

    private data class SpanCacheKey(val bookUuid: String, val modelId: String)

    /**
     * Books with an embedding batch in flight, and the signal its waiters wait
     * on — [building]'s twin, so a background indexing pass and a question's
     * inline catch-up never embed the same pending spans twice.
     */
    private val embedding = HashMap<String, CompletableDeferred<Unit>>()

    private suspend fun <T> isolated(block: () -> T): T = withContext(io) { mutex.withLock { block() } }

    // Locations

    /** The index file for one book in this store's directory. */
    fun indexUrl(bookUuid: String): File = indexUrl(directory, bookUuid)

    // Preparing

    /**
     * Makes sure the index for this book exists and describes the file on
     * disk, building it if it does not.
     *
     * @param progress called for each chapter, so the sheet can say "Reading
     *   what you've read… 6 of 14" instead of spinning for fifteen seconds on
     *   a long illustrated book.
     * @return whether a build actually ran, which is what the caller shows a
     *   progress bar for.
     */
    suspend fun prepare(source: BookSource, progress: (suspend (AskPhase) -> Unit)? = null): Boolean {
        val uuid = source.bookUuid
        val url = indexUrl(uuid)
        val key = source.indexKey

        while (true) {
            // Not cancellable: a claim made on the io thread must reach the
            // try below, whose finally releases it. Cancelled between the two,
            // the result is thrown away and nothing would ever complete the
            // claim, so every later question about this book waits on it.
            val decision = withContext(NonCancellable) { isolated {
                // Tolerant, matching `isPrepared`. A failure here must fall
                // through to the repair — a zero-length `.sqlite` opens happily
                // as an empty database and then has no `meta` table — rather
                // than fail the same way for ever.
                val database = runCatching { database(uuid) }.getOrNull()
                if (database != null && runCatching { storedKey(database) }.getOrNull() == key) {
                    // An index built before the classifier, or by another
                    // version of its rules, is classified now: no rebuild, and
                    // nothing embedded again.
                    runCatching { ensureFrontMatterSpines(source, database) }
                    return@isolated Decision.Current
                }
                // One build per book at a time. Two name the same
                // `<uuid>.building.sqlite`, and the store is reentrant at every
                // chapter: the second unlinked the first's open file, and
                // whichever finished first renamed the *other's* half-written
                // file over the index. So a second caller waits for the build
                // in flight and then looks again: the index it finds is the
                // one it wanted, or that build failed or was cancelled and
                // this one runs.
                building[uuid]?.let { return@isolated Decision.Wait(it) }
                // Stale, corrupt or absent — all three are the same repair.
                // Claimed before the lock is released, so nothing can slip in
                // between the check above and the build.
                open.remove(uuid)?.database?.close()
                clearSpanCache(uuid)
                building[uuid] = CompletableDeferred()
                Decision.Build
            } }
            when (decision) {
                Decision.Current -> return false
                is Decision.Wait -> decision.done.await()
                Decision.Build -> break
            }
        }

        try {
            build(source, key, url, progress)
            // Opened here so a question asked immediately afterwards finds a
            // handle rather than silently retrieving nothing.
            isolated { database(uuid) }
            return true
        } finally {
            withContext(NonCancellable) { isolated { building.remove(uuid)?.complete(Unit) } }
        }
    }

    private sealed interface Decision {
        data object Current : Decision
        data object Build : Decision
        class Wait(val done: CompletableDeferred<Unit>) : Decision
    }

    /**
     * Whether a usable, current index already exists — the question the sheet
     * asks before deciding to show a progress bar at all.
     *
     * Read-only: drawing a second book's suggestion chips must never redirect
     * the first book's question. See [database].
     */
    suspend fun isPrepared(source: BookSource): Boolean = isolated {
        val database = runCatching { database(source.bookUuid) }.getOrNull() ?: return@isolated false
        runCatching { storedKey(database) }.getOrNull() == source.indexKey
    }

    /**
     * Builds into `<uuid>.building.sqlite` and renames.
     *
     * Never into the live file: a build that is cancelled — the reader closes
     * the sheet, the system stops the app, the book is deleted mid-parse —
     * would otherwise leave a half-written index that looks current, and every
     * later question would be answered from a fraction of the book with no
     * sign that anything was wrong. The rename is atomic; either the whole
     * index arrives or none of it does.
     */
    private suspend fun build(
        source: BookSource,
        key: IndexKey,
        destination: File,
        progress: (suspend (AskPhase) -> Unit)?,
    ) {
        val epub = source.epubPackage
        val buildingFile = buildingUrl(destination)
        isolated {
            directory.mkdirs()
            // With what SQLite kept beside it: a journal left by a build that
            // died describes that build's file, and would be replayed over
            // this one.
            for (file in withCompanions(buildingFile)) file.delete()
        }

        val total = epub.spine.size
        // Read once, off the package the caller already opened.
        val navigation = Navigation(epub)
        var totalPassages = 0
        var totalNames = 0
        try {
            val database = isolated { openDatabase(buildingFile) }
            try {
                isolated { migrator.migrate(database) }
                for ((index, item) in epub.spine.withIndex()) {
                    // Between chapters, not inside one: a chapter is a few
                    // milliseconds and a half-parsed one has nothing to keep.
                    currentCoroutineContext().ensureActive()
                    progress?.invoke(AskPhase.PreparingIndex(done = index, total = total))
                    // Off the lock: a `remove` arriving here deletes the
                    // `.building.sqlite` file, the rename that publishes the
                    // index then fails, and `prepare` reports a failed build —
                    // the same outcome as a cancellation, and not a
                    // half-written index, because nothing is published until
                    // the rename.
                    val parsed = withContext(io) {
                        parseChapter(epub.archive, item.href, index, navigation, epub.metadata.authors)
                    }
                    if (parsed == null) {
                        // A document the book itself calls navigation or
                        // apparatus has nothing to index anyway. Any other
                        // chapter that will not parse is a hole in the story,
                        // and an index with a hole in it answers as if those
                        // pages had never been read.
                        if (navigation.excludes(item.href)) continue
                        throw AskFailure.IndexFailed
                    }
                    totalPassages += parsed.passages.size
                    totalNames += parsed.names.size
                    isolated { database.write { db -> insert(parsed, db) } }
                }
                currentCoroutineContext().ensureActive()
                isolated { classifyAndStoreFrontMatter(epub, database) }
                // The fingerprint is the last thing a build writes: until this
                // row exists the file is not a current index.
                isolated { stamp(key, database) }
            } finally {
                // Closed before renaming: SQLite keeps its journal beside the
                // file, and a rename with the handle open strands it.
                database.close()
            }
            progress?.invoke(AskPhase.PreparingIndex(done = total, total = total))
        } catch (failure: Throwable) {
            withContext(NonCancellable) {
                isolated { for (file in withCompanions(buildingFile)) file.delete() }
            }
            throw failure
        }

        isolated {
            // What SQLite kept beside the index being replaced describes that
            // file, not the one taking its name.
            for (file in withCompanions(destination).drop(1)) file.delete()
            Files.move(
                buildingFile.toPath(), destination.toPath(),
                StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE,
            )
        }
        // The excluded count, because a landmarks parse that silently finds
        // nothing fails no test while still charging every reader a reindex —
        // this line is the only way to tell "shipped and working" from
        // "shipped and inert" on a device. And its share of the book, because
        // the count alone cannot tell six apparatus pages from six chapters.
        IssaLog.info(
            "ask index built",
            mapOf(
                "chapters" to total.toString(),
                "passages" to totalPassages.toString(),
                "names" to totalNames.toString(),
                "frontMatter" to navigation.frontMatter.size.toString(),
                "frontMatterShare" to frontMatterShare(epub).toString(),
            ),
        )
    }

    // Retrieval

    /**
     * Passages matching these terms, from before the boundary and nowhere else.
     *
     * The boundary lives in the WHERE clause rather than in a filter after the
     * fact, because a filter is a thing that can be forgotten at one call
     * site. Two parts: every passage that ends at or before the position, and
     * the one passage the position falls inside, truncated to the characters
     * actually read. Nothing later in the book can match, whatever the query
     * says.
     *
     * @param bookUuid which book to answer for. Named at every call rather than
     *   remembered, for the reason [database] gives.
     */
    suspend fun retrieve(
        terms: QueryTerms,
        bookUuid: String,
        before: ReadingBoundary,
        limit: Int = 40,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): List<RetrievedPassage> = isolated {
        val index = readable(bookUuid, before.spineIndex, paratext) ?: return@isolated emptyList()
        retrieve(terms, before, limit, index.database, index.hidden, bookUuid)
    }

    /**
     * Every passage matching this pattern from before the boundary, in the
     * order the caller needs them.
     *
     * The public face of [bounded], which every read of a passage in this file
     * goes through — the search, the recap and the unmet-word probe — so the
     * boundary clause and the truncation of the straddling passage exist in
     * exactly one place. A second copy of them is a second thing that can be
     * got wrong, and getting it wrong shows the reader a page they have not
     * read.
     */
    suspend fun passages(
        matching: FtsPattern,
        bookUuid: String,
        before: ReadingBoundary,
        order: PassageOrder = PassageOrder.RELEVANCE,
        limit: Int,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): List<RetrievedPassage> = isolated {
        val index = readable(bookUuid, before.spineIndex, paratext) ?: return@isolated emptyList()
        passages(matching, before, order, limit, index.database, index.hidden, bookUuid)
    }

    /**
     * The last passages before the boundary, for a "what has happened so far"
     * question, which has no search terms to match on.
     *
     * [limit] has no default on purpose: a caller that forgets the excerpt
     * count fails to compile rather than silently answering with a stale one.
     */
    suspend fun recapPassages(
        bookUuid: String,
        before: ReadingBoundary,
        limit: Int,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): List<RetrievedPassage> = isolated {
        val index = readable(bookUuid, before.spineIndex, paratext) ?: return@isolated emptyList()
        recapPassages(before, limit, index.database, index.hidden, bookUuid)
    }

    /**
     * The closing passages of a finished book's story, for "How did the
     * previous book end?".
     *
     * Not simply the last passages in the file: those are an appendix, the
     * acknowledgments or the next book's preview. [FrontMatterClassifier]
     * says where the closing apparatus begins, and the story's last chapter
     * is the last one before it with enough prose to be a chapter — a
     * two-line envoi or a closing illustration is not where the story ended.
     */
    suspend fun lastStoryRecapPassages(
        bookUuid: String,
        epubPackage: EpubPackage,
        limit: Int,
        paratext: ParatextPolicy,
    ): List<RetrievedPassage> = isolated {
        val index = readable(bookUuid, ReadingBoundary.END_OF_BOOK.spineIndex, paratext) ?: return@isolated emptyList()
        val spineCount = epubPackage.spine.size
        val scanStart = minOf(FrontMatterClassifier.backScanStart(epubPackage.spineWeights), spineCount)
        val storyEnd = FrontMatterClassifier.storyEnd(
            epubPackage,
            back = open[bookUuid]?.frontMatterSpines?.back ?: emptySet(),
            openingText = openingTextBySpine((scanStart until spineCount).toList(), index.database),
        )
        val chapters = index.database.read { db ->
            db.query(
                "SELECT spineIndex, SUM(words) AS words FROM passage " +
                    "WHERE ${readClause("spineIndex", "start", index.hidden)} GROUP BY spineIndex ORDER BY spineIndex",
                *readArguments(ReadingBoundary(spineIndex = storyEnd - 1, charOffset = Int.MAX_VALUE)).toTypedArray(),
            ) { row -> row.int("spineIndex") to row.int("words") }
        }
        val lastChapter = (chapters.lastOrNull { it.second >= STORY_CHAPTER_WORDS } ?: chapters.lastOrNull())?.first
            ?: return@isolated emptyList()
        recapPassages(
            ReadingBoundary(spineIndex = lastChapter, charOffset = Int.MAX_VALUE), limit, index.database, index.hidden, bookUuid,
        )
    }

    /**
     * Which of these words the book has not used yet.
     *
     * The short-circuit's evidence. A reader at the end of Chapter I asking
     * about the Cheshire Cat has met no Cheshire and no Cat by that name, and
     * the honest answer is that the story has not revealed it — but the model,
     * handed six excerpts that mention neither, will describe the Cat from
     * memory anyway. So the question is answered here, in SQL, before the
     * model is given the chance.
     *
     * **The passage the reader is standing in counts only up to where they
     * stand.** [AskEngine] vets the model's prose through this same probe, and
     * there "met" releases the answer — so a character introduced in the next
     * sentence of the paragraph on screen, which retrieval had cut away from
     * the model, would be waved through when the model named them from memory.
     *
     * @param bookUuid which book to probe. No index for it means every word is
     *   unmet — the conservative direction, and the opposite of the one the
     *   other retrieval methods take: unknown means unmet means refuse.
     */
    suspend fun unmetWords(
        words: List<String>,
        bookUuid: String,
        before: ReadingBoundary,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): List<String> = isolated { unmetWordsOf(words, bookUuid, before, paratext) }

    /**
     * The spoiler guard for a series: a word is unmet only if it has appeared
     * in *neither* the open book before the reader's place *nor* any earlier
     * volume of [scope], whose front and back matter — a next book's preview
     * included — never counts.
     *
     * The one place a series question's names are ruled on: the question's,
     * the answer's and the search tool's alike.
     */
    suspend fun unmetWords(words: List<String>, scope: AskScope): List<String> = isolated {
        // The open book first, so the common case costs one index read; then
        // the earlier books, newest first, asked only about what is still
        // unmet.
        var remaining = words
        for (volume in listOf(scope.current) + scope.earlier.reversed()) {
            if (remaining.isEmpty()) break
            remaining = unmetWordsOf(remaining, volume)
        }
        remaining
    }

    /**
     * The volumes of [scope] that have used at least one of [words]: where a
     * question about them has something to find. Asked through the same probe
     * as the guard above, so a book the guard cannot read is not searched.
     */
    suspend fun volumesMentioning(words: List<String>, scope: AskScope): Set<String> = isolated {
        scope.volumes.filter { unmetWordsOf(words, it).size < words.size }.map { it.bookUuid }.toSet()
    }

    /** One volume's answer to the probe. Called under the lock. */
    private fun unmetWordsOf(words: List<String>, volume: AskScope.Volume): List<String> =
        unmetWordsOf(words, volume.bookUuid, volume.boundary, volume.paratext)

    private fun unmetWordsOf(words: List<String>, bookUuid: String, before: ReadingBoundary, paratext: ParatextPolicy): List<String> {
        val index = readable(bookUuid, before.spineIndex, paratext) ?: return words
        return unmetWords(words, before, index.database, index.hidden)
    }

    /**
     * The people this book has introduced before the boundary, most mentioned
     * first — the suggestion chip's whole input.
     */
    suspend fun topNames(
        bookUuid: String,
        before: ReadingBoundary,
        limit: Int = 5,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): List<String> = isolated { topNamesOf(bookUuid, before, limit, paratext) }

    /**
     * The names every volume of [scope] has introduced within its own bound:
     * the open book's first, then each earlier book's, newest first, a name
     * two books share kept once.
     */
    suspend fun topNames(scope: AskScope, limit: Int = AskRetriever.Limits.knownNames): List<String> = isolated {
        val seen = HashSet<String>()
        (listOf(scope.current) + scope.earlier.reversed())
            .flatMap { topNamesOf(it, limit) }
            .filter { seen.add(NameFinder.Name.key(it)) }
    }

    /** One volume's bounded names; none from a volume that cannot be read. Called under the lock. */
    private fun topNamesOf(volume: AskScope.Volume, limit: Int): List<String> =
        runCatching { topNamesOf(volume.bookUuid, volume.boundary, limit, volume.paratext) }.getOrDefault(emptyList())

    private fun topNamesOf(bookUuid: String, before: ReadingBoundary, limit: Int, paratext: ParatextPolicy): List<String> {
        val index = readable(bookUuid, before.spineIndex, paratext) ?: return emptyList()
        return topNames(before, limit, index.database, index.hidden)
    }

    /** What [speechHintNames] found. */
    data class SpeechHints(
        /** The names to bias a speech recogniser towards: a short list. */
        val hints: List<String>,
        /** Every name read, for matching the recogniser's alternatives against. */
        val allReadNames: List<String>,
    )

    /**
     * The names a reader has met, for a speech recogniser to be biased
     * towards and for its alternatives to be matched against. A couple of
     * milliseconds: only the `name` table is read.
     *
     * Bounded as every other read is: the open book's names before the
     * reader's place, an earlier book's with its paratext always left out,
     * and none from an earlier book that has no classification.
     *
     * @param hintLimit the most names the recogniser is given.
     * @param vocabularyLimit the most names read from any one book.
     */
    suspend fun speechHintNames(scope: AskScope, hintLimit: Int = 80, vocabularyLimit: Int = 400): SpeechHints = isolated {
        val seen = HashSet<String>()
        fun unseen(names: List<String>): List<String> = names.filter {
            val key = NameFinder.Name.key(it)
            key.graphemeCount() >= 3 && seen.add(key)
        }
        val current = unseen(topNamesOf(scope.current, vocabularyLimit))
        // The earlier books newest first, a name from each in turn, so Book
        // 1's characters are not crowded out by the later volumes'.
        val earlier = unseen(interleave(scope.earlier.reversed().map { topNamesOf(it, vocabularyLimit) })).take(vocabularyLimit)
        // The open book takes up to half the hints, the earlier books what is
        // left, and the open book again whatever they do not use.
        val lead = current.take(maxOf(1, hintLimit / 2))
        val hints = lead + earlier.take(maxOf(0, hintLimit - lead.size)) + current.drop(lead.size)
        SpeechHints(hints.take(hintLimit), current + earlier)
    }

    /**
     * Every word of every name in this book's name table — **the whole book,
     * not bounded by the reader's position.**
     *
     * One of the two reads in this file that do not go through [readClause]
     * (the other hands an embedder its spans, [nextPendingSpans]), and on
     * purpose: it never chooses what the model or the reader sees. It answers
     * "could this lower-case word in the question be somebody?", so the
     * spoiler probe — which is bounded — can be asked about it. "who is the
     * cheshire cat?" at the end of Chapter I has no capital to go on, and the
     * name it asks about is by definition one the bounded table does not hold
     * yet (R-04). What a reader can learn from it is that the question is
     * refused, which is exactly what the capitalised spelling of the same
     * question gets whether or not the book ever names the Cat.
     *
     * Folded and possessive-stripped the way [QueryTerms] folds a question, so
     * the two compare directly. No index means no words — and [unmetWords]
     * then calls every candidate unmet, which is the conservative direction.
     *
     * Read from the display `name`, not the folded `nameKey`, so a lower-case
     * verb a name finder glued onto a name ("Alice soon began", "Percy chase
     * Fred") is left out here, with no index rebuilt, while a mixed-case
     * particle ("Lisan al-Gaib", "Duc d'Enghien") stays whole: only the words
     * with an upper-case letter in them are kept.
     */
    suspend fun nameWords(bookUuid: String): Set<String> = isolated { nameWordsOf(bookUuid) }

    /**
     * The name words of every volume of [scope], whole books all, so a
     * lower-case name from an earlier book — or from the unread part of the
     * open one — is probed by the spoiler guard like any other.
     */
    suspend fun nameWords(scope: AskScope): Set<String> = isolated {
        val combined = nameWordsOf(scope.current.bookUuid).toMutableSet()
        for (volume in scope.earlier) combined.addAll(nameWordsOf(volume.bookUuid))
        combined
    }

    private fun nameWordsOf(bookUuid: String): Set<String> {
        val database = database(bookUuid) ?: return emptySet()
        val names = database.read { db -> db.query("SELECT DISTINCT name FROM name") { it.string(0) } }
        return names.flatMap { display ->
            display.splitOnWhitespace()
                .filter { word -> word.codePoints().anyMatch(::isSwiftUppercase) }
                .flatMap { word -> QueryTerms.tokens(word).map(QueryTerms::strippingPossessive) }
        }.toSet()
    }

    // Semantic spans

    /** Which of a book's pending spans one embedding batch takes. */
    sealed interface EmbeddingScope {
        /** Catching up: the spans in chapters up to and including [spineIndex]. */
        data class UpToSpine(val spineIndex: Int) : EmbeddingScope

        /** Looking ahead, quietly: the unread chapters strictly after [spineIndex]. */
        data class AfterSpine(val spineIndex: Int) : EmbeddingScope

        /** Every pending span, in book order. */
        data object All : EmbeddingScope
    }

    /**
     * How far a book's spans have got.
     *
     * @property embedded the spans that are finished: embedded, or set aside
     *   because the model could not embed them (see [embedNextBatch]).
     * @property total every span, finished or pending.
     */
    data class EmbeddingProgress(val embedded: Int, val total: Int)

    /**
     * The finished and total span counts for a book, optionally only up to a
     * chapter.
     *
     * @param ensureSpans writes the span rows first if the book has none for
     *   this model — SQL over the passages, and no inference.
     */
    suspend fun embeddingProgress(
        bookUuid: String,
        modelId: String,
        upToSpine: Int? = null,
        ensureSpans: Boolean = false,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): EmbeddingProgress = isolated {
        val index = readable(bookUuid, upToSpine, paratext) ?: return@isolated EmbeddingProgress(0, 0)
        if (ensureSpans) populateEmbedSpans(modelId, index.database)
        embeddingProgress(modelId, upToSpine, index.database, index.hidden)
    }

    /**
     * Embeds at most one small batch for [scope] and gives the book's
     * in-flight claim straight back, so a scheduler resting between batches
     * never holds up a question's own catch-up.
     *
     * The file is checked to be the same one either side of the model call,
     * which runs off the lock: an index rebuilt meanwhile has new row ids, and
     * vectors computed for the old ones must never be written over them.
     *
     * **A span the model fails on does not hold up the rest of the book**, and
     * a span is not written off for the model's bad moment. A span fails when
     * the model throws on it, or answers it with something that is not a
     * vector ([usable]). It is set aside — a zero-length `vec` with `dim = 0`,
     * which leaves the pending set and which no read of the vectors ever
     * returns — only when it has failed twice in one call: once with its
     * batch, and once more on its own after the model has been shown to work,
     * by another span of the batch getting a vector or, when none did, by the
     * model embedding [SemanticRetriever.Limits.controlText]. When the model
     * cannot do that either, or says it cannot work at all
     * ([EmbeddingFault.Systemic]), the fault is the model's and no span's:
     * nothing is set aside and the failure is thrown. The steps are in [embed].
     *
     * @param paratext how the book's front and back matter is treated: an
     *   earlier volume of a series is embedded without it whatever the
     *   reader's switch says, and not at all while it has no classification.
     * @return how many spans this batch finished: vectors stored, plus spans
     *   set aside. Zero means nothing in [scope] was pending, or the index
     *   went or was replaced meanwhile — never that the model failed, which is
     *   thrown.
     */
    suspend fun embedNextBatch(
        bookUuid: String,
        embedder: EmbeddingModel,
        scope: EmbeddingScope = EmbeddingScope.All,
        maxSpans: Int = SemanticRetriever.Limits.indexingBatchSize,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): Int {
        while (true) {
            // Not cancellable, for the reason `prepare` gives: a claim made
            // must reach the try below, whose finally releases it.
            val inFlight = withContext(NonCancellable) { isolated {
                embedding[bookUuid] ?: run {
                    embedding[bookUuid] = CompletableDeferred()
                    null
                }
            } }
            if (inFlight == null) break
            inFlight.await()
        }
        try {
            currentCoroutineContext().ensureActive()
            val claimed = isolated {
                // Up to a chapter, the paratext behind it and at the back is
                // left out; over the whole book, all of it.
                val readSpine = (scope as? EmbeddingScope.UpToSpine)?.spineIndex
                val index = readable(bookUuid, readSpine, paratext) ?: return@isolated null
                val identity = open[bookUuid]?.identity ?: return@isolated null
                populateEmbedSpans(embedder.modelId, index.database)
                identity to nextPendingSpans(embedder.modelId, scope, maxOf(1, maxSpans), index.database, index.hidden)
            } ?: return 0
            val (identity, batch) = claimed
            if (batch.isEmpty()) return 0

            val embedded = embed(batch, embedder)
            // Saved before a cancellation is passed on, so inference that
            // finished is never thrown away.
            val finished = if (embedded.isEmpty) 0 else withContext(NonCancellable) { isolated {
                val database = database(bookUuid)
                if (database == null || open[bookUuid]?.identity != identity) return@isolated 0
                saveSpanVectors(embedded.vectors, embedded.setAside, database)
                spanVectorCache.remove(SpanCacheKey(bookUuid, embedder.modelId))
                embedded.vectors.size + embedded.setAside.size
            } }
            currentCoroutineContext().ensureActive()
            embedded.stoppedBy?.let { throw it }
            return finished
        } finally {
            withContext(NonCancellable) { isolated { embedding.remove(bookUuid)?.complete(Unit) } }
        }
    }

    /**
     * What came of one batch: the vectors to store, the spans to set aside,
     * and what stopped it short, to be thrown once the vectors are stored.
     */
    private class EmbeddedBatch(
        val vectors: List<Pair<Long, FloatArray>>,
        val setAside: List<Long>,
        val stoppedBy: Exception? = null,
    ) {
        val isEmpty: Boolean get() = vectors.isEmpty() && setAside.isEmpty()
    }

    /**
     * One batch through the model, and the verdict on each of its spans.
     *
     * 1. The batch is embedded in one call. A reply with the wrong number of
     *    vectors is a failure of the call, like a throw
     *    ([EmbeddingFault.WrongVectorCount]).
     * 2. If the call failed, each span is embedded on its own — except in a
     *    batch of one, whose span has just been tried on its own. A span whose
     *    own call throws, or does not answer with exactly one vector, has
     *    failed once.
     * 3. Whichever way the vectors came, one that is not usable ([usable])
     *    is a span that has failed once, too.
     * 4. No span failed: the vectors are stored.
     * 5. Otherwise the model must be shown to work before any span is blamed.
     *    A usable vector from another span of this batch shows it. With none,
     *    the model is asked for the control text: a vector back shows it, and
     *    anything else means the model is at fault — the first failure is
     *    thrown (the call's own in step 1, or [EmbeddingFault.InvalidVectors]
     *    when the call answered and nothing in the answer was a vector) and
     *    nothing is set aside.
     * 6. Each span that failed is then tried once more, on its own. A vector
     *    of the batch's dimension — or of the control vector's, when the batch
     *    produced none — is stored. A second failure sets the span aside.
     *
     * **A systemic failure is never any of these.** The model saying it cannot
     * work ([EmbeddingFault.Systemic]) and the caller being cancelled stop the
     * batch where it is, at any step, the control text included: the usable
     * vectors already in hand are stored, nothing is set aside — not even a
     * span that had already failed twice — nothing more is asked of the model,
     * and the failure is thrown. A model unloaded half-way through a batch and
     * loaded again by the control text was otherwise a batch of good spans
     * written off for good.
     *
     * A cancellation the caller did not ask for — the model's own timeout —
     * is the model throwing on what it was given.
     */
    private suspend fun embed(batch: List<PendingSpan>, embedder: EmbeddingModel): EmbeddedBatch {
        suspend fun alone(span: PendingSpan): FloatArray? =
            embedder.embed(listOf(span.text), EmbeddingMode.DOCUMENT).singleOrNull()

        var fault: Exception? = null
        val whole = try {
            val vectors = embedder.embed(batch.map { it.text }, EmbeddingMode.DOCUMENT)
            if (vectors.size != batch.size) throw EmbeddingFault.WrongVectorCount(batch.size, vectors.size)
            vectors
        } catch (failure: Exception) {
            // Nothing is in hand yet, so there is nothing to store first.
            if (stopsTheBatch(failure)) {
                currentCoroutineContext().ensureActive()
                throw failure
            }
            fault = failure
            null
        }

        val replies: List<FloatArray?> = when {
            whole != null -> whole
            batch.size == 1 -> listOf(null)
            else -> {
                val single = ArrayList<FloatArray?>()
                for (span in batch) {
                    val vector = try {
                        alone(span)
                    } catch (failure: Exception) {
                        if (stopsTheBatch(failure)) return EmbeddedBatch(judged(batch, single).first, emptyList(), failure)
                        null
                    }
                    single.add(vector)
                }
                single
            }
        }

        val (usable, failed) = judged(batch, replies)
        if (failed.isEmpty()) return EmbeddedBatch(usable, emptyList())

        // A batch with a usable vector in it has a dimension, so the control
        // text is asked for exactly when no span has shown the model to work.
        val dimension = expectedDimension(replies)
            ?: (controlVector(embedder) ?: throw fault ?: EmbeddingFault.InvalidVectors()).size

        val vectors = usable.toMutableList()
        val setAside = ArrayList<Long>()
        for (span in failed) {
            val vector = try {
                alone(span)
            } catch (failure: Exception) {
                if (stopsTheBatch(failure)) return EmbeddedBatch(vectors, emptyList(), failure)
                null
            }
            if (vector != null && EmbeddingMath.isValidVector(vector) && vector.size == dimension) {
                vectors.add(span.id to vector)
            } else {
                setAside.add(span.id)
            }
        }
        return EmbeddedBatch(vectors, setAside)
    }

    /** Whether a failure is the model's as a whole, or the caller's cancellation, rather than one text's. */
    private suspend fun stopsTheBatch(failure: Exception): Boolean =
        failure is EmbeddingFault.Systemic || !currentCoroutineContext().isActive

    /**
     * The model's vector for something no book contains, or null when it has
     * none to give: it threw on it, or answered with what is not a vector.
     */
    private suspend fun controlVector(embedder: EmbeddingModel): FloatArray? = try {
        embedder.embed(listOf(SemanticRetriever.Limits.controlText), EmbeddingMode.DOCUMENT).singleOrNull()
            ?.takeIf { EmbeddingMath.isValidVector(it) }
    } catch (failure: Exception) {
        if (stopsTheBatch(failure)) {
            currentCoroutineContext().ensureActive()
            throw failure
        }
        null
    }

    /**
     * Embeds batch after batch until the spans up to [upToSpine] (or all of
     * them) are finished, [shouldContinue] says to stop, or the caller is
     * cancelled. Each batch is its own transaction, so a pass that is stopped
     * anywhere resumes where it left off. A model that is failing throws, as
     * [embedNextBatch] does: a pass that returns has left nothing pending
     * that it was allowed to reach.
     *
     * @return how many spans this pass finished: stored, or set aside.
     */
    suspend fun ensureEmbeddings(
        bookUuid: String,
        embedder: EmbeddingModel,
        upToSpine: Int? = null,
        batchSize: Int = SemanticRetriever.Limits.indexingBatchSize,
        shouldContinue: (() -> Boolean)? = null,
    ): Int {
        val scope = upToSpine?.let { EmbeddingScope.UpToSpine(it) } ?: EmbeddingScope.All
        var totalFinished = 0
        while (true) {
            currentCoroutineContext().ensureActive()
            if (shouldContinue != null && !shouldContinue()) break
            val finished = embedNextBatch(bookUuid, embedder, scope, batchSize)
            if (finished == 0) break
            totalFinished += finished
            currentCoroutineContext().ensureActive()
        }
        return totalFinished
    }

    /**
     * The embedded spans that begin before the boundary, in book order, for
     * [SemanticRetriever] to score off this store's lock.
     *
     * A span the reader is part-way through is admitted whole here — its
     * vector is one number per dimension, not text — and what is shown of it
     * is cut at the boundary by [reconstructSpans].
     */
    suspend fun embeddedSpans(
        bookUuid: String,
        modelId: String,
        before: ReadingBoundary,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): List<EmbeddedSpan> = isolated {
        // First, because opening a handle is what notices a replaced file and
        // drops the vectors cached for the old one.
        val index = readable(bookUuid, before.spineIndex, paratext) ?: return@isolated emptyList()
        val key = SpanCacheKey(bookUuid, modelId)
        val all = spanVectorCache[key] ?: embeddedSpans(modelId, index.database).also { storeSpanCache(it, key) }
        val hidden = index.hidden.toSet()
        all.filter {
            it.spineIndex !in hidden &&
                (it.spineIndex < before.spineIndex || (it.spineIndex == before.spineIndex && it.startOffset < before.charOffset))
        }
    }

    /**
     * The text of the chosen spans, through the same bounded read as every
     * other retrieval: the passages of each span that begin before the
     * boundary, the one the reader is standing in cut to what they have read.
     * A span with nothing left is dropped.
     */
    suspend fun reconstructSpans(
        selected: List<SemanticRetriever.Selected>,
        bookUuid: String,
        before: ReadingBoundary,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): List<PassageRanker.Ranked> {
        if (selected.isEmpty()) return emptyList()
        return isolated {
            val index = readable(bookUuid, before.spineIndex, paratext) ?: return@isolated emptyList()
            index.database.read { db -> selected.mapNotNull { reconstructed(it, before, db, index.hidden, bookUuid) } }
        }
    }

    /**
     * Drops every decoded vector from memory, and goes back to keeping two
     * books' worth. For when the system asks for memory back, and for going
     * to the background with no question in flight.
     */
    suspend fun clearAllSpanCaches(): Unit = isolated {
        spanVectorCache.clear()
        spanCacheBookLimit = DEFAULT_CACHED_SPAN_BOOKS
    }

    /**
     * Keeps the vectors of up to [books] books while a series is being asked
     * about, so each question does not decode every volume's BLOBs again.
     * Never fewer than two nor more than sixteen, and never past
     * [MAX_CACHED_SPAN_BYTES] of them.
     */
    suspend fun reserveSpanCache(books: Int): Unit = isolated {
        spanCacheBookLimit = minOf(maxOf(books, DEFAULT_CACHED_SPAN_BOOKS), MAX_RESERVED_SPAN_BOOKS)
    }

    /**
     * Back to two books' worth of vectors, the least recently used let go:
     * for when an Ask sheet closes, or its answer finishes in the background.
     */
    suspend fun trimSpanCache(): Unit = isolated {
        spanCacheBookLimit = DEFAULT_CACHED_SPAN_BOOKS
        while (spanVectorCache.size > spanCacheBookLimit) spanVectorCache.remove(spanVectorCache.keys.first())
    }

    /** How many books' vectors are in memory. For the tests of the cache's bounds. */
    internal suspend fun cachedSpanBooks(): Int = isolated { spanVectorCache.size }

    private fun storeSpanCache(spans: List<EmbeddedSpan>, key: SpanCacheKey) {
        spanVectorCache[key] = spans
        var totalBytes = spanVectorCache.values.sumOf { vectorBytes(it) }
        // The least recently used go first, down to the book limit, and past
        // that while the vectors together are over the byte cap — though
        // never below the two books one book's questions have always had,
        // and never the book just read.
        while (spanVectorCache.size > spanCacheBookLimit ||
            (totalBytes > MAX_CACHED_SPAN_BYTES && spanVectorCache.size > DEFAULT_CACHED_SPAN_BOOKS)
        ) {
            val oldest = spanVectorCache.keys.first()
            if (oldest == key) break
            spanVectorCache.remove(oldest)?.let { totalBytes -= vectorBytes(it) }
        }
    }

    private fun vectorBytes(spans: List<EmbeddedSpan>): Long = spans.sumOf { it.vector.size.toLong() * Float.SIZE_BYTES }

    private fun clearSpanCache(bookUuid: String) {
        spanVectorCache.keys.removeAll { it.bookUuid == bookUuid }
    }

    // Deletion

    /**
     * Drops one book's index. Called when its download is removed: the index
     * is derived from a file that is no longer there, and keeping it would
     * leave the text of a deleted book on disk.
     */
    suspend fun remove(bookUuid: String): Unit = isolated {
        open.remove(bookUuid)?.database?.close()
        clearSpanCache(bookUuid)
        val url = indexUrl(bookUuid)
        for (candidate in listOf(url, buildingUrl(url))) {
            for (file in withCompanions(candidate)) file.delete()
        }
    }

    /** Everything. Called on sign-out when the reader asks for downloads to go. */
    suspend fun removeAll() {
        isolated {
            closeAll()
            spanVectorCache.clear()
            directory.deleteRecursively()
        }
    }

    /**
     * Everything except the indexes of [keeping].
     *
     * For sign-out on a device that also holds books the reader added from
     * their own files: those belong to the device, not to the account leaving,
     * and their indexes are kept with them. Every other file in the directory
     * goes — finished indexes, half-built ones and their journals alike.
     */
    suspend fun removeAll(keeping: Set<String>) {
        if (keeping.isEmpty()) return removeAll()
        isolated {
            for (uuid in open.keys.toList()) {
                if (uuid !in keeping) open.remove(uuid)?.database?.close()
            }
            spanVectorCache.keys.removeAll { it.bookUuid !in keeping }
            val keptNames = HashSet<String>()
            for (uuid in keeping) {
                val url = indexUrl(uuid)
                for (candidate in listOf(url, buildingUrl(url))) {
                    // The companions' real names, and the `.wal` and `.shm`
                    // spellings earlier Swift builds mistook for them.
                    for (suffix in listOf("") + companionSuffixes + listOf(".wal", ".shm")) {
                        keptNames.add(candidate.name + suffix)
                    }
                }
            }
            for (entry in directory.listFiles().orEmpty()) {
                if (entry.name !in keptNames) entry.deleteRecursively()
            }
        }
    }

    private fun closeAll() {
        for (index in open.values) index.database.close()
        open.clear()
    }

    // Opening

    /**
     * This book's handle, opening the file if it exists and is not open yet.
     * Called only under the lock.
     *
     * Caching a handle is all this does. The Swift store once *also* recorded
     * the book as the one it was answering about, and five retrieval methods
     * took no uuid at all — so asking about *Alice*, dismissing the sheet,
     * and opening another book's sheet sent *Alice*'s next hop to the other
     * book's index, carrying *Alice*'s spine index and character offset. The
     * uuid is a parameter of every query.
     *
     * **The cached handle is checked against the file it was opened for,
     * every time.** [prepare] clears the entry and then builds, releasing the
     * lock at every chapter; a read landing in one of those windows found the
     * *old* `<uuid>.sqlite` still on disk, opened it, and cached it. The build
     * then renamed over it, unlinking the inode that handle holds, and every
     * later read for that book failed until the next [prepare]. Comparing
     * paths would not catch it — the path is identical either side of the
     * rename — so the identity is the file's own key.
     */
    private fun database(bookUuid: String): SqliteDatabase? {
        val url = indexUrl(bookUuid)
        val identity = FileIdentity.of(url)
        if (identity == null) {
            // No file, so nothing a handle could still be valid for. Dropping
            // it here is what makes `remove` safe to race with, too.
            open.remove(bookUuid)?.database?.close()
            clearSpanCache(bookUuid)
            return null
        }
        val cached = open[bookUuid]
        if (cached != null) {
            if (cached.identity == identity) return cached.database
            cached.database.close()
            open.remove(bookUuid)
        }
        // A handle opened afresh is a file this store has not read vectors
        // from: whatever is cached for the book came from the one before it.
        clearSpanCache(bookUuid)
        val database = openDatabase(url)
        val frontMatter = runCatching { storedFrontMatterSpines(database) }.getOrNull()
        open[bookUuid] = OpenIndex(database, identity, frontMatter)
        return database
    }

    /** A book's index open for one read, and the spines that read must skip. */
    private class Readable(val database: SqliteDatabase, val hidden: List<Int>)

    /**
     * Opens [bookUuid] for a read, and says which spines the read must skip.
     * Called under the lock.
     *
     * The prologue every bounded read shares, so the paratext rule is written
     * once: the classified front matter behind [beforeSpine] and all of the
     * classified back matter — all of both when [beforeSpine] is null, for a
     * count over the whole book — under the reader's switch for the open
     * book, and always for an earlier volume of a series.
     *
     * Null when there is no index, and when filtering is forced over an index
     * with no current classification to filter by. That is the fail-closed
     * half of Series Ask: an earlier book whose paratext is unknown may hold
     * the next book's preview, so it is not read at all.
     */
    private fun readable(bookUuid: String, beforeSpine: Int?, paratext: ParatextPolicy): Readable? {
        val database = database(bookUuid) ?: return null
        val classification = open[bookUuid]?.frontMatterSpines
        when (paratext) {
            ParatextPolicy.READER_SETTING -> if (!paratextFilteringEnabled) return Readable(database, emptyList())
            ParatextPolicy.FORCED -> if (classification == null) return null
        }
        if (classification == null || classification.isEmpty) return Readable(database, emptyList())
        val hidden = if (beforeSpine != null) classification.hidden(atSpine = beforeSpine) else classification.all
        return Readable(database, hidden.sorted())
    }

    // The paratext skip list

    /**
     * Whether [bookUuid] has a classification by this version of the rules in
     * hand, read from the file that is on disk now.
     */
    suspend fun isParatextClassified(bookUuid: String): Boolean = isolated {
        if (runCatching { database(bookUuid) }.getOrNull() == null) return@isolated false
        open[bookUuid]?.frontMatterSpines != null
    }

    /**
     * Makes `meta['frontMatterSpines']` this version of the classifier's,
     * without rebuilding the index or touching `embed_span`. Called under the
     * lock.
     */
    private fun ensureFrontMatterSpines(source: BookSource, database: SqliteDatabase) {
        val stored = rawFrontMatterSpines(database)?.let(FrontMatterClassifier::decode)
        open[source.bookUuid]?.frontMatterSpines = stored ?: classifyAndStoreFrontMatter(source.epubPackage, database)
    }

    // Parsing a chapter

    /**
     * What the book says about which of its documents are not story, so the
     * index can leave them out.
     *
     * Every signal comes out of the OPF and the navigation document
     * [EpubPackage] has already parsed, so nothing here reads the archive.
     * They are needed together because none alone covers a real book:
     * Gutenberg declares a nav document and an NCX and puts *neither* in the
     * spine, printing its contents table inside the header page instead — so
     * the exact signal fires on nothing at all in either fixture, while the
     * header page it misses is the one that was caught citing "CHAPTER XII.
     * Alice's Evidence" as evidence.
     */
    internal data class Navigation(
        /**
         * Archive paths the manifest declares as navigation. Exact, and skipped
         * whole: a document that *is* the table of contents has no evidence
         * anywhere in it.
         */
        val documents: Set<String> = emptySet(),
        /**
         * The contents' own entry titles, which is what tells a list of chapter
         * headings from a poem of equally short lines.
         */
        val titles: List<String> = emptyList(),
        /**
         * Archive paths the book's own landmarks or guide call apparatus: the
         * dedication, the copyright notice and the acknowledgments, which
         * otherwise reach the model as story.
         */
        val frontMatter: Set<String> = emptySet(),
    ) {
        constructor(epubPackage: EpubPackage) : this(
            documents = epubPackage.navigationDocuments,
            titles = epubPackage.navigation.map { it.title },
            frontMatter = epubPackage.frontMatter,
        )

        /**
         * Whether this document contributes nothing to the index — because it
         * *is* the navigation, or because the book calls it apparatus.
         */
        fun excludes(href: String): Boolean = href in documents || href in frontMatter
    }

    /** One chapter's passages and names. */
    internal data class ParsedChapter(
        val spineIndex: Int,
        val href: String,
        val length: Int,
        val passages: List<Passage>,
        val names: List<NameFinder.Name>,
    )

    companion object {
        /** Where the index files live. */
        fun defaultDirectory(): File = StorageRoot.directory("Ask")

        /**
         * The one place an index file is named.
         *
         * The uuid is validated before it names anything: a catalogue entry
         * whose uuid is `../../Library/Preferences/x` would otherwise choose
         * the path this writes to. A malformed one is hashed rather than
         * stripped, so it still names the same file every time without being
         * able to escape the directory. [safePathComponent] is that rule,
         * shared with every other place a book id names something on disk.
         */
        fun indexUrl(directory: File, bookUuid: String): File = File(directory, "${bookUuid.safePathComponent}.sqlite")

        internal fun buildingUrl(url: File): File = File(url.parentFile, url.name.removeSuffix(".sqlite") + ".building.sqlite")

        /**
         * SQLite's own names for what it keeps beside a database: `-wal` and
         * `-shm` in WAL mode, `-journal` in the default one. They are the
         * file's name with the suffix on the end — not a path extension, which
         * would name `x.sqlite.wal` and delete a file that is never there.
         */
        internal val companionSuffixes = listOf("-wal", "-shm", "-journal")

        /** [url] and every file SQLite may be keeping beside it. */
        internal fun withCompanions(url: File): List<File> = listOf(url) + companionSuffixes.map { File(url.path + it) }

        internal fun openDatabase(url: File): SqliteDatabase = SqliteDatabase(url.path, busyTimeoutMillis = SqliteDatabase.DEFAULT_BUSY_TIMEOUT)

        /**
         * How much of the book, by uncompressed bytes, the index left out as
         * apparatus — a whole percent of the spine.
         *
         * A ratio and never the hrefs: publisher filenames carry the title, and
         * this log is exported by the reader and pasted into an email.
         */
        internal fun frontMatterShare(epubPackage: EpubPackage): Int {
            val weights = epubPackage.spineWeights
            val total = weights.sum()
            if (total <= 0) return 0
            var excluded = 0.0
            for ((item, weight) in epubPackage.spine.zip(weights)) {
                if (item.href in epubPackage.frontMatter) excluded += weight
            }
            return Math.round(excluded / total * 100).toInt()
        }

        /**
         * Parses one chapter, exactly as the reader parses it.
         *
         * With `ArchiveImageSource` and a plain `ReaderStyle()`. The images are
         * not decorative here: each plate contributes an object-replacement
         * character and a newline to the rendered string, so a parse without
         * them computes offsets that drift ahead of the reader's — and the
         * reading boundary is a comparison of exactly those offsets. The
         * style, by contrast, changes nothing in the string: typeface, size and
         * spacing are attributes, so any `ReaderStyle` yields the same
         * characters.
         */
        internal fun parseChapter(
            archive: EpubArchive,
            href: String,
            spineIndex: Int,
            navigation: Navigation = Navigation(),
            authors: List<String> = emptyList(),
        ): ParsedChapter? {
            val images = ArchiveImageSource(archive)
            val parsed = try {
                ChapterParser(ReaderStyle(), loadImage = { images.image(it) }).parse(archive.read(href), href)
            } catch (_: Exception) {
                return null
            }
            val text = parsed.text
            // The row is still written, with its real length and no passages:
            // the chapter exists, the reader can be standing in it — a
            // dedication is a page they turn past — and it simply has nothing
            // to retrieve.
            val passages = if (navigation.excludes(href)) {
                emptyList()
            } else {
                PassageChunker.indexable(text, spineIndex, navigation.titles)
            }
            return ParsedChapter(
                spineIndex = spineIndex,
                href = href,
                length = text.length,
                passages = passages,
                // Only the people in the text that survived. A table of
                // contents introduces nobody — its names are chapter titles —
                // and Gutenberg's credits block introduces its transcribers,
                // which is how "Who is David Widger?" came to sit beside "Who is
                // Alice?" under the question field. Filtered by where the
                // *first* mention falls, which for the author's name on a
                // Gutenberg header page is the outcome wanted anyway. A
                // chapter with no passages has no names to find.
                names = if (passages.isEmpty()) {
                    emptyList()
                } else {
                    NameFinder.names(text, spineIndex).filter { name ->
                        passages.any { it.start <= name.firstOffset && name.firstOffset < it.end } &&
                            !isAuthor(name, authors)
                    }
                },
            )
        }

        /**
         * Whether a name is the book's own author — every word of it a word of
         * a `dc:creator`.
         *
         * Android only, and here because of the name finder rather than the
         * book: `NLTagger` evidently leaves the author out of a memoir's table
         * (the Swift suite's chips on *Franklin* begin "Who is Keimer?"), and the
         * capitals the heuristic reads do not, so an editor's introduction
         * that says "Franklin" sixty times put him at the top. A chip asking
         * "Who is Franklin?" would also carry the author's name into the
         * prompt, which [AskPromptBuilder] promises never happens. Only the
         * name table loses it: the passages, and so the spoiler probe and every
         * search, keep every word.
         */
        internal fun isAuthor(name: NameFinder.Name, authors: List<String>): Boolean {
            if (authors.isEmpty()) return false
            val words = authors.flatMap { QueryTerms.tokens(it) }.toSet()
            val tokens = QueryTerms.tokens(name.name).map(QueryTerms::strippingPossessive)
            return tokens.isNotEmpty() && tokens.all { it in words }
        }

        /** Writes one chapter's rows. */
        internal fun insert(chapter: ParsedChapter, db: SqliteDatabase.Access) {
            db.execute(
                "INSERT OR REPLACE INTO chapter(spineIndex, href, length) VALUES (?, ?, ?)",
                chapter.spineIndex, chapter.href, chapter.length,
            )
            for (passage in chapter.passages) {
                db.execute(
                    "INSERT INTO passage(spineIndex, ordinal, start, \"end\", words, text) VALUES (?, ?, ?, ?, ?, ?)",
                    passage.spineIndex, passage.ordinal, passage.start, passage.end, passage.words, passage.text,
                )
            }
            for (name in chapter.names) {
                // Summed rather than replaced at read time: a character appears
                // in many chapters and the suggestion chip wants the total,
                // while `firstOffset` must stay the earliest so the boundary
                // can hide someone not yet met.
                //
                // `nameKey` is what "RYN" and "Ryn" have in common. Stored
                // rather than folded at query time so the grouping is indexed.
                db.execute(
                    "INSERT INTO name(name, nameKey, spineIndex, firstOffset, mentions) VALUES (?, ?, ?, ?, ?)",
                    name.name, name.key, name.spineIndex, name.firstOffset, name.mentions,
                )
            }
        }

        /** Stamps the fingerprint. */
        internal fun stamp(key: IndexKey, database: SqliteDatabase) {
            database.write { db ->
                db.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('indexKey', ?)", key.storedValue)
            }
        }

        internal fun storedKey(database: SqliteDatabase): IndexKey? = database.read { db ->
            db.queryOne("SELECT value FROM meta WHERE key = 'indexKey'") { it.string(0) }
        }?.let(IndexKey::fromStoredValue)

        internal fun retrieve(
            terms: QueryTerms,
            before: ReadingBoundary,
            limit: Int,
            database: SqliteDatabase,
            excluding: List<Int> = emptyList(),
            bookUuid: String = "",
        ): List<RetrievedPassage> {
            // `FtsQuery.any`, not GRDB's `FTS5Pattern(matchingAnyTokenIn:)`,
            // which runs the ASCII tokeniser over what it is handed:
            // "jean'luc" went in as one token and came out as `jean OR luc`,
            // matching every paragraph with either half in it. `FtsQuery`
            // quotes each token, so a token carrying an apostrophe or a hyphen
            // is a phrase rather than an accident.
            val pattern = FtsQuery.any(terms.searchTokens) ?: return emptyList()
            return passages(pattern, before, PassageOrder.RELEVANCE, limit, database, excluding, bookUuid)
        }

        internal fun passages(
            pattern: FtsPattern,
            before: ReadingBoundary,
            order: PassageOrder,
            limit: Int,
            database: SqliteDatabase,
            excluding: List<Int> = emptyList(),
            bookUuid: String = "",
        ): List<RetrievedPassage> = database.read { db ->
            bounded(pattern, before, Scan.of(order), limit, db, excluding = excluding, bookUuid = bookUuid)
        }

        /**
         * The reading boundary, as SQL: everything in an earlier spine item,
         * and in the reader's own spine item whatever starts before their
         * offset.
         *
         * The top spoiler invariant, written once. The passage queries and the
         * name table both read it — the name table with its first mention in
         * place of a passage's start, which is the same question asked of a
         * person rather than a paragraph. Binds the spine twice and then the
         * offset: see [readArguments]. Less, when the paratext filter is on, the
         * spines in [excluding]: front matter the reader has moved past, and
         * back matter.
         */
        internal fun readClause(spine: String, offset: String, excluding: List<Int> = emptyList()): String {
            val upper = "($spine < ? OR ($spine = ? AND $offset < ?))"
            if (excluding.isEmpty()) return upper
            // Integers only, so nothing to quote, and [readArguments] keeps its
            // three values. [excluding] holds the front-matter spines strictly
            // behind the reader (so a reader standing in a front introduction
            // can still ask about it) and the back-matter spines.
            return "($upper AND $spine NOT IN (${excluding.joinToString(",")}))"
        }

        /** The three values [readClause] binds, in its order. */
        internal fun readArguments(boundary: ReadingBoundary): List<Any> =
            listOf(boundary.spineIndex, boundary.spineIndex, boundary.charOffset)

        /**
         * The orders a bounded read can come back in: the ones a caller can
         * ask for. Newest first is how the recap takes the *last* passages
         * before the boundary under a `LIMIT`.
         */
        internal enum class Scan(val clause: String, val score: String) {
            RELEVANCE(PassageOrder.RELEVANCE.clause, PassageOrder.RELEVANCE.score),
            BOOK_ORDER(PassageOrder.BOOK_ORDER.clause, PassageOrder.BOOK_ORDER.score),
            NEWEST_FIRST(PassageOrder.NEWEST_FIRST.clause, PassageOrder.NEWEST_FIRST.score),
            ;

            companion object {
                fun of(order: PassageOrder): Scan = when (order) {
                    PassageOrder.RELEVANCE -> RELEVANCE
                    PassageOrder.BOOK_ORDER -> BOOK_ORDER
                    PassageOrder.NEWEST_FIRST -> NEWEST_FIRST
                }
            }
        }

        /**
         * The one bounded read of the passage table.
         *
         * [readClause] decides which rows come back and [truncated] cuts the
         * one the reader is standing in, and nothing in this file hands a
         * passage's text to the model or the reader any other way: the search,
         * the recap (no pattern), the unmet-word probe (book order, limit 1)
         * and a semantic span's text ([within], book order) are all this.
         *
         * @param pattern null for every passage, which is a recap.
         * @param within only the passages of this run of one chapter — a
         *   semantic span's — and still only those of them before the boundary.
         * @param bookUuid stamped on every passage read, so the passages of
         *   two books of a series are never taken for one another.
         */
        internal fun bounded(
            pattern: FtsPattern?,
            before: ReadingBoundary,
            order: Scan,
            limit: Int,
            db: SqliteDatabase.Access,
            within: PassageRun? = null,
            excluding: List<Int> = emptyList(),
            bookUuid: String = "",
        ): List<RetrievedPassage> {
            require(pattern != null || order != Scan.RELEVANCE) { "bm25 needs a pattern" }
            var matching = if (pattern == null) {
                "WHERE"
            } else {
                "JOIN passage_fts ON passage_fts.rowid = passage.rowid WHERE passage_fts MATCH ? AND"
            }
            if (within != null) matching += " passage.spineIndex = ? AND passage.ordinal >= ? AND passage.ordinal <= ? AND"
            val sql = """
                SELECT passage.spineIndex AS spineIndex, passage.ordinal AS ordinal,
                       passage.start AS start, passage."end" AS "end",
                       passage.words AS words, passage.text AS text,
                       ${order.score} AS score
                FROM passage
                $matching ${readClause("passage.spineIndex", "passage.start", excluding)}
                ORDER BY ${order.clause}
                LIMIT ?
            """.trimIndent()
            val arguments = ArrayList<Any>()
            if (pattern != null) arguments.add(pattern.rawPattern)
            if (within != null) arguments.addAll(listOf(within.spineIndex, within.startOrdinal, within.endOrdinal))
            arguments.addAll(readArguments(before))
            arguments.add(limit)
            return db.query(sql, *arguments.toTypedArray()) { row ->
                Row(
                    spineIndex = row.int("spineIndex"), ordinal = row.int("ordinal"), start = row.int("start"),
                    end = row.int("end"), words = row.int("words"), text = row.string("text"),
                    score = if (row.isNull("score")) 0.0 else row.double("score"),
                )
            }.mapNotNull { truncated(it, before, bookUuid) }
        }

        /** Consecutive passages of one chapter, by their ordinals, both ends included. */
        internal data class PassageRun(val spineIndex: Int, val startOrdinal: Int, val endOrdinal: Int)

        /** A passage row as SQLite returned it. */
        internal data class Row(
            val spineIndex: Int,
            val ordinal: Int,
            val start: Int,
            val end: Int,
            val words: Int,
            val text: String,
            val score: Double,
        )

        /**
         * Turns a row into a passage, cutting the straddling one to what has
         * actually been read.
         *
         * `start < offset` in [readClause] is the whole boundary: `start` is
         * always below `end`, so it admits exactly the passages that end at or
         * before the position plus the single one the position falls inside,
         * and nothing later in the book whatever the query says. That one is
         * then cut here to `offset - start` UTF-16 units — measured against the
         * same rendered string the reader's page was laid out from, which is
         * why the index parses with `ArchiveImageSource`. A passage cut to
         * nothing is dropped rather than sent empty.
         */
        internal fun truncated(row: Row, boundary: ReadingBoundary, bookUuid: String = ""): RetrievedPassage? {
            val passage = Passage(
                spineIndex = row.spineIndex, ordinal = row.ordinal,
                start = row.start, end = row.end, words = row.words, text = row.text,
                bookUuid = bookUuid,
            )
            if (row.spineIndex != boundary.spineIndex || row.end <= boundary.charOffset) {
                return RetrievedPassage(passage, bm25 = row.score, isTruncated = false)
            }
            val visible = boundary.charOffset - row.start
            if (visible <= 0) return null
            val cut = row.text.substring(0, minOf(visible, row.text.length))
            if (cut.trimmingWhitespaceAndNewlines().isEmpty()) return null
            return RetrievedPassage(
                passage.copy(text = cut, end = boundary.charOffset, words = PassageChunker.wordCount(cut)),
                bm25 = row.score,
                isTruncated = true,
            )
        }

        internal fun recapPassages(
            before: ReadingBoundary,
            limit: Int,
            database: SqliteDatabase,
            excluding: List<Int> = emptyList(),
            bookUuid: String = "",
        ): List<RetrievedPassage> =
            database.read { db ->
                // Back into reading order: a recap read backwards is a worse recap.
                bounded(null, before, Scan.NEWEST_FIRST, limit, db, excluding = excluding, bookUuid = bookUuid)
                    .sortedWith(compareBy({ it.passage.spineIndex }, { it.passage.ordinal }))
            }

        internal fun unmetWords(
            words: List<String>,
            before: ReadingBoundary,
            database: SqliteDatabase,
            excluding: List<Int> = emptyList(),
        ): List<String> =
            database.read { db ->
                words.filter { word ->
                    // `FtsQuery.all`, not an ASCII-tokenised pattern, which
                    // probed "jean'luc" as `jean OR luc` and called the name met
                    // when only one half of it had appeared. Quoted, it is a
                    // phrase, and only the whole name counts as met.
                    val pattern = FtsQuery.all(listOf(word)) ?: return@filter false
                    // The earliest match before the boundary, through the same
                    // bounded read the search uses. In book order the passage
                    // the reader is standing in comes after every whole one, so
                    // the first match is a whole passage — met — whenever there
                    // is one, and is the straddling passage only when nothing
                    // earlier matches. No match at all, or one the cut emptied,
                    // is unmet.
                    val first = bounded(pattern, before, Scan.BOOK_ORDER, 1, db, excluding = excluding).firstOrNull()
                        ?: return@filter true
                    if (!first.isTruncated) return@filter false
                    // The match may sit in the unread tail the cut removed.
                    !contains(word, first.passage.text)
                }
            }

        /**
         * Whether [phrase] occurs in [text] the way the FTS index would find it.
         *
         * The index's tokeniser, restated: `unicode61` with diacritics removed
         * splits on everything that is not a letter or a digit and folds case,
         * and a quoted pattern is a phrase — its tokens, adjacent and in order.
         * So "jean'luc" is met by "Jean-Luc" and not by "Jean" alone, exactly
         * as the SQL probe decides it for a passage read to its end.
         */
        internal fun contains(phrase: String, text: String): Boolean {
            val needle = ftsTokens(phrase)
            if (needle.isEmpty()) return false
            val haystack = ftsTokens(text)
            if (haystack.size < needle.size) return false
            return (0..haystack.size - needle.size).any { start -> haystack.subList(start, start + needle.size) == needle }
        }

        internal fun ftsTokens(text: String): List<String> {
            val folded = text.folded()
            val tokens = ArrayList<String>()
            val current = StringBuilder()
            var index = 0
            while (index < folded.length) {
                val codePoint = folded.codePointAt(index)
                index += Character.charCount(codePoint)
                if (isSwiftLetter(codePoint) || isSwiftNumber(codePoint)) {
                    current.appendCodePoint(codePoint)
                } else if (current.isNotEmpty()) {
                    tokens.add(current.toString().lowercasedSwift())
                    current.setLength(0)
                }
            }
            if (current.isNotEmpty()) tokens.add(current.toString().lowercasedSwift())
            return tokens
        }

        internal fun topNames(
            before: ReadingBoundary,
            limit: Int,
            database: SqliteDatabase,
            excluding: List<Int> = emptyList(),
        ): List<String> {
            // Grouped by the folded key in SQL, then folded to one spelling
            // here. The SQL alone cannot do the second half: choosing between
            // "RYN" and "Ryn" is a judgement about which the book prints more
            // often, and — on a tie — about which of them is a heading shouting.
            val rows = database.read { db ->
                db.query(
                    "SELECT name, nameKey, SUM(mentions) AS mentions FROM name " +
                        "WHERE ${readClause("spineIndex", "firstOffset", excluding)} GROUP BY nameKey, name",
                    *readArguments(before).toTypedArray(),
                ) { row ->
                    NameFinder.Name(
                        name = row.string("name"), spineIndex = 0, firstOffset = 0,
                        mentions = if (row.isNull("mentions")) 0 else row.int("mentions"),
                    )
                }
            }
            return NameFinder.merge(rows).take(limit).map { it.name }
        }

        // Semantic spans

        /**
         * How many books' decoded vectors are kept in memory at once, outside
         * a series: what one book's questions have always had.
         */
        internal const val DEFAULT_CACHED_SPAN_BOOKS = 2

        /** The most books a series' questions may keep vectors for. */
        internal const val MAX_RESERVED_SPAN_BOOKS = 16

        /**
         * The most bytes of vectors kept beyond those two books' worth,
         * however many books a series reserves room for.
         */
        internal const val MAX_CACHED_SPAN_BYTES = 80_000_000L

        /** The fewest words that make a chapter the story could have ended in ([lastStoryRecapPassages]). */
        internal const val STORY_CHAPTER_WORDS = 300

        private fun hasEmbedSpans(db: SqliteDatabase.Access): Boolean =
            db.queryOne("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'embed_span'") { 1 } != null

        /**
         * Creates the `embed_span` table when it is first wanted, rather than
         * in [migrator].
         *
         * A migration would mean a new `IndexKey.currentSchemaVersion`, and
         * with it every reader's every index parsed again from its EPUB on the
         * next launch — to add a table most of them will never fill, because
         * they have not downloaded an embedding model.
         *
         * `vec` is NULL while a span is pending, the vector once it is
         * embedded, and zero bytes long with `dim = 0` for a span set aside as
         * one the model cannot embed.
         */
        internal fun ensureEmbedSpanTable(db: SqliteDatabase.Access) {
            db.execute(
                "CREATE TABLE IF NOT EXISTS embed_span (" +
                    "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
                    "spineIndex INTEGER NOT NULL, " +
                    "spanOrdinal INTEGER NOT NULL, " +
                    "startOrdinal INTEGER NOT NULL, " +
                    "endOrdinal INTEGER NOT NULL, " +
                    "startOffset INTEGER NOT NULL, " +
                    "endOffset INTEGER NOT NULL, " +
                    "words INTEGER NOT NULL, " +
                    "model TEXT NOT NULL, " +
                    "dim INTEGER NOT NULL DEFAULT 0, " +
                    "vec BLOB, " +
                    "UNIQUE(spineIndex, spanOrdinal, model))",
            )
            db.execute("CREATE INDEX IF NOT EXISTS embed_span_pos ON embed_span(model, spineIndex, startOffset)")
            db.execute(
                "CREATE INDEX IF NOT EXISTS embed_span_pending ON embed_span(model, spineIndex, spanOrdinal) " +
                    "WHERE vec IS NULL",
            )
        }

        /** Where one passage lies, and how long it is: what grouping reads of it. */
        internal data class PassagePosition(
            val spineIndex: Int,
            val ordinal: Int,
            val start: Int,
            val end: Int,
            val words: Int,
        )

        /** A run of passages that will be embedded as one span. */
        internal data class SpanGroup(
            val spineIndex: Int,
            val spanOrdinal: Int,
            val startOrdinal: Int,
            val endOrdinal: Int,
            val startOffset: Int,
            val endOffset: Int,
            val words: Int,
        )

        /**
         * Groups a book's passages, in book order, into spans of 175 to 250
         * words that do not overlap and never cross a chapter.
         *
         * A passage joins the span being built while the two together stay
         * within the maximum, or while the span is still short of the minimum
         * — so one long passage after a short run makes a span over the
         * maximum rather than leave a fragment behind. The last span of a
         * chapter is whatever is left.
         */
        internal fun spanGroups(passages: List<PassagePosition>): List<SpanGroup> {
            fun starting(passage: PassagePosition, spanOrdinal: Int) = SpanGroup(
                spineIndex = passage.spineIndex, spanOrdinal = spanOrdinal,
                startOrdinal = passage.ordinal, endOrdinal = passage.ordinal,
                startOffset = passage.start, endOffset = passage.end, words = passage.words,
            )
            val groups = ArrayList<SpanGroup>()
            var group: SpanGroup? = null
            for (passage in passages) {
                val current = group
                group = when {
                    current == null -> starting(passage, spanOrdinal = 0)
                    passage.spineIndex != current.spineIndex -> {
                        groups.add(current)
                        starting(passage, spanOrdinal = 0)
                    }
                    current.words + passage.words <= SemanticRetriever.Limits.spanMaxWords ||
                        current.words < SemanticRetriever.Limits.spanMinWords ->
                        current.copy(endOrdinal = passage.ordinal, endOffset = passage.end, words = current.words + passage.words)
                    else -> {
                        groups.add(current)
                        starting(passage, spanOrdinal = current.spanOrdinal + 1)
                    }
                }
            }
            group?.let(groups::add)
            return groups
        }

        /**
         * Writes this model's span rows for a book that has none: pointers
         * into the passages, with no vector yet. Asking again changes nothing.
         *
         * Looked for with a read first, so a book whose spans are there — the
         * case on every batch but the first — never opens a write transaction.
         */
        internal fun populateEmbedSpans(modelId: String, database: SqliteDatabase) {
            val alreadyReady = database.read { db ->
                hasEmbedSpans(db) &&
                    db.queryOne("SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'embed_span_pending'") { 1 } != null &&
                    db.queryOne("SELECT 1 FROM embed_span WHERE model = ? LIMIT 1", modelId) { 1 } != null
            }
            if (alreadyReady) return

            database.write { db ->
                ensureEmbedSpanTable(db)
                val existing = db.queryOne("SELECT COUNT(*) FROM embed_span WHERE model = ?", modelId) { it.long(0) } ?: 0
                if (existing > 0) return@write
                val passages = db.query(
                    "SELECT spineIndex, ordinal, start, \"end\", words FROM passage ORDER BY spineIndex, ordinal",
                ) { row ->
                    PassagePosition(
                        spineIndex = row.int("spineIndex"), ordinal = row.int("ordinal"),
                        start = row.int("start"), end = row.int("end"), words = row.int("words"),
                    )
                }
                for (group in spanGroups(passages)) {
                    db.execute(
                        "INSERT OR IGNORE INTO embed_span(spineIndex, spanOrdinal, startOrdinal, endOrdinal, " +
                            "startOffset, endOffset, words, model, dim, vec) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, NULL)",
                        group.spineIndex, group.spanOrdinal, group.startOrdinal, group.endOrdinal,
                        group.startOffset, group.endOffset, group.words, modelId,
                    )
                }
            }
        }

        /** A span waiting for its vector: its row, and the text the model is to embed. */
        internal class PendingSpan(val id: Long, val text: String)

        /**
         * The next spans without a vector, in book order, with their text.
         *
         * **Not bounded by the reader's position**, and on purpose: looking
         * ahead is what lets a reader ask the moment they reach a chapter.
         * This text goes to the embedder on the device and nowhere else. What
         * the answering model or the reader is shown of a span is read again,
         * bounded, by [reconstructed].
         */
        internal fun nextPendingSpans(
            modelId: String,
            scope: EmbeddingScope,
            limit: Int,
            database: SqliteDatabase,
            excluding: List<Int> = emptyList(),
        ): List<PendingSpan> = database.read { db ->
            if (!hasEmbedSpans(db)) return@read emptyList()
            val (inScope, spine) = when (scope) {
                is EmbeddingScope.UpToSpine -> " AND spineIndex <= ?" to scope.spineIndex
                is EmbeddingScope.AfterSpine -> " AND spineIndex > ?" to scope.spineIndex
                EmbeddingScope.All -> "" to null
            }
            val arguments = listOfNotNull<Any>(modelId, spine, limit)
            val pending = db.query(
                "SELECT id, spineIndex, startOrdinal, endOrdinal FROM embed_span " +
                    "WHERE model = ? AND vec IS NULL$inScope${notIn(excluding)} ORDER BY spineIndex, spanOrdinal LIMIT ?",
                *arguments.toTypedArray(),
            ) { row -> row.long("id") to PassageRun(row.int("spineIndex"), row.int("startOrdinal"), row.int("endOrdinal")) }
            pending.map { (id, run) ->
                val texts = db.query(
                    "SELECT text FROM passage WHERE spineIndex = ? AND ordinal >= ? AND ordinal <= ? ORDER BY ordinal",
                    run.spineIndex, run.startOrdinal, run.endOrdinal,
                ) { it.string(0) }
                PendingSpan(id, joined(texts))
            }
        }

        /** `AND spineIndex NOT IN (…)` for [excluding], integers inlined, or nothing. */
        private fun notIn(excluding: List<Int>): String =
            if (excluding.isEmpty()) "" else " AND spineIndex NOT IN (${excluding.joinToString(",")})"

        // The paratext skip list

        /**
         * Classifies the book's paratext and stores it as
         * `meta['frontMatterSpines']`, reading the opening text of the
         * candidate spines from the index itself (no archive inflated).
         */
        internal fun classifyAndStoreFrontMatter(epubPackage: EpubPackage, database: SqliteDatabase): FrontMatterClassifier.Classification {
            val candidates = FrontMatterClassifier.candidateSpinesNeedingText(epubPackage)
            val openingText = openingTextBySpine(candidates, database)
            val classification = FrontMatterClassifier.classify(epubPackage, openingText)
            val encoded = FrontMatterClassifier.encode(classification)
            database.write { db -> db.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('frontMatterSpines', ?)", encoded) }
            return classification
        }

        internal fun rawFrontMatterSpines(database: SqliteDatabase): String? = database.read { db ->
            db.queryOne("SELECT value FROM meta WHERE key = 'frontMatterSpines'") { it.string(0) }
        }

        /** The stored classification, or null when there is none this version of the rules wrote. */
        internal fun storedFrontMatterSpines(database: SqliteDatabase): FrontMatterClassifier.Classification? =
            rawFrontMatterSpines(database)?.let(FrontMatterClassifier::decode)

        /**
         * Up to [FrontMatterClassifier.OPENING_TEXT_LIMIT] characters of each
         * candidate spine's first passages, straight from SQLite.
         */
        internal fun openingTextBySpine(spines: List<Int>, database: SqliteDatabase): Map<Int, String> {
            if (spines.isEmpty()) return emptyMap()
            val list = spines.sorted().joinToString(",")
            val rows = database.read { db ->
                db.query(
                    "SELECT spineIndex, text FROM passage WHERE spineIndex IN ($list) AND ordinal < 4 ORDER BY spineIndex, ordinal",
                ) { row -> row.int("spineIndex") to row.string("text") }
            }
            val grouped = LinkedHashMap<Int, MutableList<String>>()
            for ((spineIndex, text) in rows) grouped.getOrPut(spineIndex) { ArrayList() }.add(text)
            return grouped.mapValues { (_, parts) -> parts.joinToString("\n").graphemePrefix(FrontMatterClassifier.OPENING_TEXT_LIMIT) }
        }

        /** A span's passages as one text: each trimmed, the empty ones dropped, a blank line between. */
        internal fun joined(texts: List<String>): String =
            texts.map { it.trimmingWhitespaceAndNewlines() }.filter { it.isNotEmpty() }.joinToString("\n\n")

        /**
         * The dimension a set of vectors agrees on: the commonest length among
         * those that are vectors at all ([EmbeddingMath.isValidVector]), the earliest of
         * them winning a tie. Null when none is.
         */
        internal fun expectedDimension(vectors: List<FloatArray?>): Int? {
            val counts = LinkedHashMap<Int, Int>()
            for (vector in vectors) {
                if (vector != null && EmbeddingMath.isValidVector(vector)) counts.merge(vector.size, 1, Int::plus)
            }
            return counts.entries.maxByOrNull { it.value }?.key
        }

        /**
         * Which of one batch's replies can be stored: a vector at all, and of
         * the dimension the batch agrees on. A model that answers one span in
         * 768 numbers and the next in 256 has not embedded them into one
         * space, and a cosine between the two means nothing.
         */
        internal fun usable(replies: List<FloatArray?>): List<Boolean> {
            val dimension = expectedDimension(replies)
            return replies.map { it != null && EmbeddingMath.isValidVector(it) && it.size == dimension }
        }

        /**
         * One pass's replies, sorted: the usable vectors against their rows,
         * and the spans that have none. [replies] may be shorter than [batch],
         * for a pass that was stopped part-way.
         */
        internal fun judged(
            batch: List<PendingSpan>,
            replies: List<FloatArray?>,
        ): Pair<List<Pair<Long, FloatArray>>, List<PendingSpan>> {
            val usable = usable(replies)
            val vectors = ArrayList<Pair<Long, FloatArray>>()
            val failed = ArrayList<PendingSpan>()
            for ((index, reply) in replies.withIndex()) {
                if (reply != null && usable[index]) vectors.add(batch[index].id to reply) else failed.add(batch[index])
            }
            return vectors to failed
        }

        /**
         * Stores one batch's vectors, and marks the spans set aside, in one
         * transaction.
         *
         * A span set aside is written as `zeroblob(0)` rather than bound as an
         * empty array: it has to be a BLOB of no bytes and not NULL, because
         * NULL is what pending means. And only over a pending row, so a mark
         * can never replace a vector.
         */
        internal fun saveSpanVectors(vectors: List<Pair<Long, FloatArray>>, setAside: List<Long>, database: SqliteDatabase) {
            database.write { db ->
                for ((id, vector) in vectors) {
                    db.execute(
                        "UPDATE embed_span SET dim = ?, vec = ? WHERE id = ?",
                        vector.size, EmbeddingMath.encodeFloat32(vector), id,
                    )
                }
                for (id in setAside) {
                    db.execute("UPDATE embed_span SET dim = 0, vec = zeroblob(0) WHERE id = ? AND vec IS NULL", id)
                }
            }
        }

        internal fun embeddingProgress(
            modelId: String,
            upToSpine: Int?,
            database: SqliteDatabase,
            excluding: List<Int> = emptyList(),
        ): EmbeddingProgress =
            database.read { db ->
                if (!hasEmbedSpans(db)) return@read EmbeddingProgress(0, 0)
                val (scope, arguments) = if (upToSpine != null) {
                    " AND spineIndex <= ?" to arrayOf<Any?>(modelId, upToSpine)
                } else {
                    "" to arrayOf<Any?>(modelId)
                }
                val inScope = scope + notIn(excluding)
                val total = db.queryOne("SELECT COUNT(*) FROM embed_span WHERE model = ?$inScope", *arguments) { it.long(0) } ?: 0
                // A span set aside has a `vec` too, of no bytes: it is finished,
                // and counting it pending would leave the book for ever short.
                val done = db.queryOne(
                    "SELECT COUNT(*) FROM embed_span WHERE model = ?$inScope AND vec IS NOT NULL", *arguments,
                ) { it.long(0) } ?: 0
                EmbeddingProgress(embedded = done.toInt(), total = total.toInt())
            }

        /**
         * Every embedded span of a book, in book order — the whole book's, for
         * the cache; the boundary is applied by the caller on every read.
         * `dim > 0` leaves out the spans set aside, which have no vector.
         */
        internal fun embeddedSpans(modelId: String, database: SqliteDatabase): List<EmbeddedSpan> = database.read { db ->
            if (!hasEmbedSpans(db)) return@read emptyList()
            db.query(
                "SELECT spineIndex, spanOrdinal, startOrdinal, endOrdinal, startOffset, endOffset, vec FROM embed_span " +
                    "WHERE model = ? AND vec IS NOT NULL AND dim > 0 ORDER BY spineIndex, spanOrdinal",
                modelId,
            ) { row ->
                val vector = EmbeddingMath.decodeFloat32(row.blob("vec"))
                if (vector.isEmpty()) {
                    null
                } else {
                    EmbeddedSpan(
                        spineIndex = row.int("spineIndex"), spanOrdinal = row.int("spanOrdinal"),
                        startOrdinal = row.int("startOrdinal"), endOrdinal = row.int("endOrdinal"),
                        startOffset = row.int("startOffset"), endOffset = row.int("endOffset"),
                        vector = vector,
                    )
                }
            }.filterNotNull()
        }

        /**
         * One chosen span as an excerpt: its passages before the boundary as
         * one text, placed where the first of them starts and the last ends.
         */
        internal fun reconstructed(
            item: SemanticRetriever.Selected,
            boundary: ReadingBoundary,
            db: SqliteDatabase.Access,
            excluding: List<Int> = emptyList(),
            bookUuid: String = "",
        ): PassageRanker.Ranked? {
            val span = item.span
            val run = PassageRun(span.spineIndex, span.startOrdinal, span.endOrdinal)
            val parts = bounded(
                pattern = null, before = boundary, order = Scan.BOOK_ORDER,
                limit = span.endOrdinal - span.startOrdinal + 1, db = db, within = run, excluding = excluding,
                bookUuid = bookUuid,
            )
            if (parts.isEmpty()) return null
            val text = joined(parts.map { it.passage.text })
            if (text.isEmpty()) return null
            val passage = Passage(
                spineIndex = span.spineIndex,
                ordinal = parts.first().passage.ordinal,
                start = parts.first().passage.start,
                end = parts.last().passage.end,
                words = PassageChunker.wordCount(text),
                text = text,
                bookUuid = bookUuid,
            )
            val retrieved = RetrievedPassage(passage, bm25 = 0.0, isTruncated = parts.any { it.isTruncated })
            return PassageRanker.Ranked(retrieved, item.priority)
        }

        // Schema

        internal val migrator: Migrator
            get() = Migrator().apply {
                registerMigration("v1") { db ->
                    db.execute("CREATE TABLE \"meta\" (\"key\" TEXT PRIMARY KEY, \"value\" TEXT NOT NULL)")
                    // `length` is the UTF-16 length of the rendered chapter, so a
                    // boundary can be clamped without re-parsing.
                    db.execute(
                        "CREATE TABLE \"chapter\" (\"spineIndex\" INTEGER PRIMARY KEY, " +
                            "\"href\" TEXT NOT NULL, \"length\" INTEGER NOT NULL)",
                    )
                    db.execute(
                        "CREATE TABLE \"passage\" (\"id\" INTEGER PRIMARY KEY AUTOINCREMENT, " +
                            "\"spineIndex\" INTEGER NOT NULL, \"ordinal\" INTEGER NOT NULL, " +
                            "\"start\" INTEGER NOT NULL, \"end\" INTEGER NOT NULL, " +
                            "\"words\" INTEGER NOT NULL, \"text\" TEXT NOT NULL)",
                    )
                    // Book order is every query's ORDER BY and the boundary's WHERE.
                    db.execute("CREATE INDEX \"passage_on_position\" ON \"passage\"(\"spineIndex\", \"start\")")
                    // External-content FTS, synchronised with `passage`: one
                    // copy of the text, and the triggers keep the index honest.
                    // Diacritics removed to match `QueryTerms.tokens`, which
                    // folds them — a question about "Bronte" has to reach a book
                    // that writes "Brontë". GRDB's `t.synchronize(withTable:)`.
                    db.execute(
                        "CREATE VIRTUAL TABLE \"passage_fts\" USING fts5(\"text\", " +
                            "tokenize='unicode61 remove_diacritics 2', content='passage', content_rowid='id')",
                    )
                    db.execute(
                        "CREATE TRIGGER \"__passage_fts_ai\" AFTER INSERT ON \"passage\" BEGIN " +
                            "INSERT INTO \"passage_fts\"(\"rowid\", \"text\") VALUES (new.\"id\", new.\"text\"); END",
                    )
                    db.execute(
                        "CREATE TRIGGER \"__passage_fts_ad\" AFTER DELETE ON \"passage\" BEGIN " +
                            "INSERT INTO \"passage_fts\"(\"passage_fts\", \"rowid\", \"text\") " +
                            "VALUES ('delete', old.\"id\", old.\"text\"); END",
                    )
                    db.execute(
                        "CREATE TRIGGER \"__passage_fts_au\" AFTER UPDATE ON \"passage\" BEGIN " +
                            "INSERT INTO \"passage_fts\"(\"passage_fts\", \"rowid\", \"text\") " +
                            "VALUES ('delete', old.\"id\", old.\"text\"); " +
                            "INSERT INTO \"passage_fts\"(\"rowid\", \"text\") VALUES (new.\"id\", new.\"text\"); END",
                    )
                    db.execute(
                        "CREATE TABLE \"name\" (\"id\" INTEGER PRIMARY KEY AUTOINCREMENT, " +
                            "\"name\" TEXT NOT NULL, \"spineIndex\" INTEGER NOT NULL, " +
                            "\"firstOffset\" INTEGER NOT NULL, \"mentions\" INTEGER NOT NULL)",
                    )
                    db.execute("CREATE INDEX \"name_on_position\" ON \"name\"(\"spineIndex\", \"firstOffset\")")
                }
                // One spelling per person. Without this a book that shouts "RYN"
                // in a chapter heading and prints "Ryn" in the prose keeps two
                // rows, splits the mention count between them, and drops its
                // own protagonist out of the top of the name table.
                // `IndexKey.currentSchemaVersion` is bumped with it.
                registerMigration("v2") { db ->
                    db.execute("ALTER TABLE \"name\" ADD COLUMN \"nameKey\" TEXT NOT NULL DEFAULT ''")
                    db.execute("CREATE INDEX \"name_on_key\" ON \"name\"(\"nameKey\")")
                }
            }
    }
}

/** How a bounded search hands back what it found. */
enum class PassageOrder(internal val clause: String, internal val score: String) {
    /** SQLite's bm25, best first. What a general question wants. */
    RELEVANCE("bm25(passage_fts)", "bm25(passage_fts)"),

    /**
     * Reading order, earliest first.
     *
     * The order the evidence scan uses, and the reason its `LIMIT 300` is not
     * a lottery: a novel introduces a character in the first paragraphs that
     * mention them, so keeping the *earliest* hits keeps the sentences that
     * say who somebody is.
     *
     * Its score is zero, because `bm25()` is not free: it is computed per
     * returned row, and three hundred of them was two thirds of the whole
     * evidence scan's time on a 300,000-word book. Nothing downstream of the
     * evidence path reads the score — the sentences decide.
     */
    BOOK_ORDER("passage.spineIndex, passage.start", "0.0"),

    /** Reverse reading order: the hit read most recently first. */
    NEWEST_FIRST("passage.spineIndex DESC, passage.ordinal DESC", "0.0"),
}

/** A passage that came back from a search, with what the search thought of it. */
data class RetrievedPassage(
    val passage: Passage,
    /**
     * SQLite's bm25, which is *negative* and better the lower it is. The ranker
     * negates it; nothing else should.
     */
    val bm25: Double,
    /** Whether this is the passage the reader is standing in, cut short. */
    val isTruncated: Boolean,
)
