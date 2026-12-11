package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.ask.FrontMatterClassifier.Classification
import com.benjaminissa.issareader.ask.FrontMatterClassifier.NavEntry
import com.benjaminissa.issareader.core.store.SqliteDatabase
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** An embedder that gives every text the same unit vector. */
private class ConstantEmbeddingModel : EmbeddingModel {
    override val modelId = "frontmatter-test-emb-v1"

    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        val unit = EmbeddingMath.l2Normalize(floatArrayOf(1.0f, 0.25f, 0.5f, 0.75f))
        return texts.map { unit }
    }
}

/**
 * Swift's `FrontMatterClassifierTests` (1.10.0, PR #21), every test and every
 * rule it holds, over books invented for the purpose.
 *
 * **Not a copy of the Swift fixtures.** Those name real books and quote or
 * paraphrase them, and put invented sentences in real people's mouths. Here
 * every title, author, heading and sentence is made up, and built to meet the
 * same rule the same way; only the classifier's own vocabulary (Glossary, Ars
 * Arcanum, Read On, Copyright, …) is the real thing.
 */
class FrontMatterClassifierTest {
    private fun spines(count: Int) = (0 until count).map { "s$it.xhtml" }

    private fun nav(vararg entries: Pair<String, Int>) = entries.map { (title, spine) -> NavEntry(title, "s$spine.xhtml") }

    // The classifier's rules

    @Test
    fun `a scholarly introduction by someone other than the author is hidden`() {
        val hidden = FrontMatterClassifier.classify(
            title = "The Long Voyage Home",
            authors = listOf("Odile Marchetti"),
            spineHrefs = spines(10),
            navigation = nav("Cover" to 0, "Introduction by Tobias Wren" to 1, "Book 1" to 2, "Book 2" to 3),
            openingText = mapOf(1 to "Marchetti's long poem follows a sailor home across the winter sea."),
        )
        assertEquals(setOf(1), hidden.front)
        assertTrue(hidden.back.isEmpty())
    }

    @Test
    fun `anniversary and retrospective introductions are hidden`() {
        val hidden = FrontMatterClassifier.classify(
            title = "The Glass Orchard",
            authors = listOf("Perrin Ashdown"),
            spineHrefs = spines(12),
            navigation = nav(
                "About the Author" to 0,
                "Introduction to the Fortieth Anniversary Edition" to 1,
                "Introduction" to 2,
                "Part One" to 3,
            ),
            openingText = mapOf(
                1 to "The book reached its first readers forty years ago and has never been out of reach since.",
                2 to "I wrote the novella in a cold attic, and its thirty short chapters are still argued over.",
            ),
        )
        assertEquals(setOf(0, 1, 2), hidden.front)
        assertTrue(hidden.back.isEmpty())
    }

    @Test
    fun `cast lists, dramatis personae and editorial notes are hidden`() {
        val hidden = FrontMatterClassifier.classify(
            title = "The Salt Engine",
            authors = listOf("Ilse Varga"),
            spineHrefs = spines(12),
            navigation = nav("Dramatis Personae" to 0, "List of Characters" to 1, "Translator's Note" to 2, "Part I" to 3),
        )
        assertEquals(setOf(0, 1, 2), hidden.front)
        assertTrue(hidden.back.isEmpty())
    }

    @Test
    fun `a plain Foreword or Introduction with no editorial cue is kept`() {
        // A novel's own foreword, written in character: no third party's
        // byline, no edition, nothing retrospective.
        val inCharacter = FrontMatterClassifier.classify(
            title = "The Keeper's Account",
            authors = listOf("Anselm Reiter"),
            spineHrefs = spines(10),
            navigation = nav("Foreword" to 1, "Part One" to 2),
            openingText = mapOf(1 to "These pages reached me in a sealed parcel from a cousin who had long since left the coast."),
        )
        assertTrue(inCharacter.isEmpty)

        // A work of non-fiction whose author's introduction opens on the subject.
        val nonFiction = FrontMatterClassifier.classify(
            title = "Children of the Ice Shelf",
            authors = listOf("Marguerite Olande"),
            spineHrefs = spines(10),
            navigation = nav("Introduction: Life Among the Glaciers" to 1, "Chapter 1" to 2),
            openingText = mapOf(1 to "Picture a family packing for a long voyage to a colony nobody has visited before."),
        )
        assertTrue(nonFiction.isEmpty)
    }

    @Test
    fun `a Prologue, an Epigraph before a Foreword, a numbered Introduction and a mixed file are kept`() {
        // An epigraph before a corroborated foreword: the epigraph kept, the
        // foreword hidden, the prologue kept.
        val epigraph = FrontMatterClassifier.classify(
            title = "The Lamplighters",
            authors = listOf("Wendell Ruske"),
            spineHrefs = spines(12),
            navigation = nav("Epigraph" to 1, "Foreword" to 2, "Prologue" to 3, "Chapter 1" to 4),
            openingText = mapOf(
                1 to "Seven lamps for the river-folk beneath the hill.",
                2 to "This new edition corrects errors from when this novel was first published.",
                3 to "This chronicle is mostly about the lamplighters of the lower town.",
            ),
        )
        assertEquals(setOf(2), epigraph.front)
        assertTrue(epigraph.back.isEmpty())

        // A numbered "I. Introduction" is the first chapter, never hidden.
        val numbered = FrontMatterClassifier.classify(
            title = "The Clockmaker's Guests",
            authors = listOf("Hector Valby"),
            spineHrefs = spines(12),
            navigation = nav("I. Introduction" to 1, "II. The Engine" to 2),
            openingText = mapOf(1 to "The clockmaker was explaining a puzzling theory to his guests."),
        )
        assertTrue(numbered.isEmpty)

        // One file holding the Preface and Chapter 1 is never hidden.
        val mixed = FrontMatterClassifier.classify(
            title = "Mixed Edition",
            authors = listOf("Jane Doe"),
            spineHrefs = spines(12),
            navigation = listOf(NavEntry("Preface", "s1.xhtml"), NavEntry("Chapter 1", "s1.xhtml"), NavEntry("Chapter 2", "s2.xhtml")),
            openingText = mapOf(1 to "This edition was first published in 1900. Chapter 1 begins here."),
        )
        assertTrue(mixed.isEmpty)
    }

    @Test
    fun `back matter hides next-book previews, glossaries, Ars Arcanum and editorial afterwords, and keeps an Epilogue, an Endnote and an in-story appendix`() {
        // An in-story appendix kept; a sample, an excerpt and its first chapter hidden.
        val sampleWeights = MutableList(14) { 25_000.0 }.apply {
            this[0] = 500.0
            this[9] = 500.0; this[10] = 500.0; this[11] = 12_000.0
            this[12] = 600.0; this[13] = 800.0
        }
        val sample = FrontMatterClassifier.classify(
            title = "Grey Meridian",
            authors = listOf("Ansel Thorne"),
            spineHrefs = spines(14),
            navigation = nav(
                "Chapter 1" to 1, "Chapter 6" to 7, "The Grammar of Silence" to 8,
                "Sample Chapter from The Lighthouse Papers" to 9, "Read An Excerpt of The Second Tide" to 10,
                "Chapter 1" to 11, "About the Author" to 12, "Copyright" to 13,
            ),
            spineWeights = sampleWeights,
        )
        assertTrue(sample.front.isEmpty())
        assertEquals((9 until 14).toSet(), sample.back)

        // An Epilogue, a Postlude and an Endnote kept; Ars Arcanum (with a
        // subheading) and a preview hidden.
        val series = FrontMatterClassifier.classify(
            title = "Emberfall",
            authors = listOf("Corin Vale"),
            spineHrefs = spines(16),
            navigation = nav(
                "Chapter 1" to 1, "Epilogue" to 9, "Postlude" to 10, "Endnote" to 11,
                "Ars Arcanum" to 12, "Table of Lantern Alloys" to 12, "Excerpt: The Ninth Harbor" to 13,
                "Newsletter Sign-up" to 14, "Copyright" to 15,
            ),
        )
        assertEquals((12 until 16).toSet(), series.back)

        // A long untitled in-world document opening "Excerpt from ..." is kept.
        val inWorld = FrontMatterClassifier.classify(
            title = "The Salt Throne",
            authors = listOf("Dorian Kessel"),
            spineHrefs = spines(10),
            navigation = nav("Chapter 1" to 1, "Chapter 60" to 7, "About the Author" to 9),
            openingText = mapOf(
                8 to "Excerpt from the Varn archivist's sealed summation on the finds beneath the salt flats: " +
                    "Herewith the dissenting account. We will surely be called heretics for laying these records before the assembly.",
            ),
        )
        assertEquals(setOf(9), inWorld.back)

        // A preview sweep hides Excerpt to Copyright and stops at Copyright,
        // so the book's own trailing footnote files (s11 to s29) stay.
        val sweepWeights = MutableList(30) { 400.0 }.apply {
            for (i in 1..6) this[i] = 40_000.0
            this[7] = 1_000.0
            this[8] = 8_000.0
        }
        val sweep = FrontMatterClassifier.classify(
            title = "The Quiet Orbit",
            authors = listOf("Wen Halvard"),
            spineHrefs = spines(30),
            navigation = nav(
                "Chapter 1" to 1, "Chapter 2" to 2, "Chapter 3" to 3, "Chapter 4" to 4, "Chapter 5" to 5, "Chapter 6" to 6,
                "Excerpt: The Glass Comet" to 7, "About the Author" to 9, "Copyright" to 10,
            ),
            spineWeights = sweepWeights,
        )
        assertEquals((7..10).toSet(), sweep.back)

        // An in-world chapter titled "Excerpt from ..." before the last chapter is kept.
        val lastWeights = MutableList(14) { 20_000.0 }.apply {
            this[0] = 500.0
            this[11] = 2_000.0
            this[12] = 5_000.0
            this[13] = 800.0
        }
        val last = FrontMatterClassifier.classify(
            title = "The Last Lantern",
            authors = listOf("Wen Halvard"),
            spineHrefs = spines(14),
            navigation = nav(
                "Chapter 1" to 1,
                "Beyond the Hours / Our Shore" to 8,
                "Excerpt from A Past Beyond the Hours / The Ladder of Duty" to 9,
                "Beyond the Hours / Our Shore" to 10,
                "Translator's Postscript" to 11,
                "Excerpt: The Glass Comet" to 12,
                "Copyright" to 13,
            ),
            spineWeights = lastWeights,
            openingText = mapOf(
                9 to "All my life I have climbed a ladder made of duty, " +
                    "carrying the memory of harbours that went dark long before the lamps were ever lit.",
            ),
        )
        assertEquals((11 until 14).toSet(), last.back)
    }

    @Test
    fun `regression guards - appendices after a glossary, omnibuses, short novellas, sparse and shifted contents, and prose openings`() {
        // 1. A Glossary or Acknowledgments hides only itself, keeping what follows.
        val glossaryWeights = MutableList(14) { 25_000.0 }.apply {
            this[8] = 10_000.0; this[9] = 6_000.0; this[10] = 6_000.0
            this[11] = 1_000.0; this[12] = 500.0; this[13] = 8_000.0
        }
        val glossary = FrontMatterClassifier.classify(
            title = "The Cloister Clock",
            authors = listOf("Rowan Ashby"),
            spineHrefs = spines(14),
            navigation = nav(
                "Part 1" to 1, "Glossary" to 8, "Reckoning 1" to 9, "Appendix A" to 10, "Acknowledgments" to 11,
                "An Excerpt from The Copper Steppe" to 12, "Chapter 1" to 13,
            ),
            spineWeights = glossaryWeights,
        )
        assertEquals(setOf(8, 11, 12, 13), glossary.back)

        // 2. An omnibus: Book Two's About the Author and Acknowledgments do not hide Book Three.
        val omnibusWeights = MutableList(24) { 20_000.0 }.apply {
            this[15] = 800.0; this[16] = 600.0; this[23] = 800.0
        }
        val omnibus = FrontMatterClassifier.classify(
            title = "Trilogy Omnibus",
            authors = listOf("Jane Author"),
            spineHrefs = spines(24),
            navigation = nav(
                "Book One" to 1, "Book Two" to 8, "Acknowledgments" to 15, "About the Author" to 16, "Book Three" to 17,
                "Chapter 1" to 18, "Chapter 5" to 22, "Copyright" to 23,
            ),
            spineWeights = omnibusWeights,
        )
        assertEquals(setOf(15, 16, 23), omnibus.back)

        // 3. A short novella with many front pages: its chapters are never touched.
        val novella = FrontMatterClassifier.classify(
            title = "Short Novella",
            authors = listOf("Hollis Grange"),
            spineHrefs = spines(14),
            navigation = nav("Cover" to 0, "Suggestions for Further Reading" to 7, "Chapter 1" to 8),
            spineWeights = listOf(200.0, 300.0, 500.0, 400.0, 300.0, 400.0, 3_000.0, 800.0, 25_000.0, 28_000.0, 30_000.0, 26_000.0, 24_000.0, 22_000.0),
        )
        assertTrue(novella.back.isEmpty())

        // 4. Contents that end on Copyright, then twenty untitled chapters: nothing hidden.
        val sparse = FrontMatterClassifier.classify(
            title = "Sparse TOC Novel",
            authors = listOf("Jane Doe"),
            spineHrefs = spines(23),
            navigation = nav("Cover" to 0, "Title Page" to 1, "Copyright" to 2),
            spineWeights = MutableList(23) { 20_000.0 }.apply { this[0] = 200.0; this[1] = 400.0; this[2] = 600.0 },
        )
        assertTrue(sparse.back.isEmpty())

        // 5. Contents shifted by one: "Acknowledgements" pointing at the file
        //    that opens "Afterword: ..." is kept.
        val shifted = FrontMatterClassifier.classify(
            title = "History Book",
            authors = listOf("Linus Corbett"),
            spineHrefs = spines(12),
            navigation = nav("Chapter 1" to 1, "Acknowledgements" to 10),
            openingText = mapOf(10 to "Afterword: The Creature That Learned to Count\nLong ago, our ancestors were a minor species of the plains."),
        )
        assertTrue(shifted.back.isEmpty())

        // 6. Untitled prose chapters that open on an apparatus word are never hidden.
        val prose = FrontMatterClassifier.classify(
            title = "Prose Traps",
            authors = listOf("Jane Doe"),
            spineHrefs = spines(12),
            navigation = nav("Chapter 1" to 1),
            openingText = mapOf(
                9 to "Acknowledgments were never his strong suit, and he hated writing thank-you letters.",
                10 to "About the author of the anonymous letter, nobody in the precinct had a single clue.",
                11 to "Books by the hundreds lined the dusty corridor of the old manor.",
            ),
        )
        assertTrue(prose.back.isEmpty())

        // 7. The author's own byline, and named chapters before "Maps", are kept.
        val named = FrontMatterClassifier.classify(
            title = "Named Chapters",
            authors = listOf("Tess Marlow"),
            spineHrefs = spines(12),
            navigation = nav("Cover" to 0, "Introduction" to 1, "The Arrival" to 2, "Maps" to 3),
            spineWeights = MutableList(12) { 15_000.0 }.apply { this[0] = 300.0; this[1] = 2_500.0 },
            openingText = mapOf(1 to "Introduction by Tess Marlow\nWhen I started thinking about lighthouses, the cliffs came first."),
        )
        assertTrue(named.front.isEmpty())

        // 8. A preview sweep stops before Footnotes, and gives up when a full volume follows.
        val notes = FrontMatterClassifier.classify(
            title = "Grey Meridian",
            authors = listOf("Ansel Thorne"),
            spineHrefs = spines(14),
            navigation = nav(
                "Chapter 1" to 1, "Read An Excerpt of The Second Tide" to 10, "Chapter 1" to 11, "About the Author" to 12,
                "Footnotes" to 13,
            ),
            spineWeights = MutableList(14) { 25_000.0 }.apply {
                this[0] = 500.0; this[10] = 400.0; this[11] = 8_000.0; this[12] = 600.0; this[13] = 900.0
            },
        )
        assertEquals(setOf(10, 11, 12), notes.back)

        val boxSet = FrontMatterClassifier.classify(
            title = "Two Book Box Set",
            authors = listOf("Jane Author"),
            spineHrefs = spines(22),
            navigation = nav(
                "Book One" to 1, "Read On" to 13, "Book Two" to 14, "Chapter 1" to 15, "Chapter 2" to 16, "Chapter 3" to 17,
                "Chapter 4" to 18, "Chapter 5" to 19,
            ),
            spineWeights = MutableList(22) { 20_000.0 }.apply { this[13] = 400.0; this[14] = 400.0 },
        )
        assertEquals(setOf(13), boxSet.back)
    }

    @Test
    fun `the safety cap refuses to hide more than 35 percent in front, and the encoding round-trips`() {
        // 2 of 4 spines is 50%, over the cap: everything kept.
        assertTrue(
            FrontMatterClassifier.classify(
                title = "Short Book",
                authors = listOf("Author"),
                spineHrefs = spines(4),
                navigation = nav("Praise" to 0, "List of Characters" to 1, "Chapter 1" to 2),
            ).isEmpty,
        )

        assertEquals("v4:|", FrontMatterClassifier.encode(Classification.EMPTY))
        assertEquals(Classification.EMPTY, FrontMatterClassifier.decode("v4:|"))
        val sample = Classification(front = setOf(6, 3), back = setOf(68, 66, 67))
        assertEquals("v4:3,6|66,67,68", FrontMatterClassifier.encode(sample))
        assertEquals(sample, FrontMatterClassifier.decode("v4:3,6|66,67,68"))
        assertNull(FrontMatterClassifier.decode("v3:3,6|66,67,68"))
        assertNull(FrontMatterClassifier.decode("v2:3,6|66,67,68"))
        assertNull(FrontMatterClassifier.decode("v1:3,6"))
        assertNull(FrontMatterClassifier.decode("3,6"))
        assertEquals(listOf(1, 66, 67, 68), Classification(front = setOf(1, 5), back = setOf(66, 67, 68)).hidden(atSpine = 3))
        assertEquals(listOf(1, 5, 66, 67, 68), Classification(front = setOf(1, 5), back = setOf(66, 67, 68)).all)
    }

    @Test
    fun `round-3 guards - repeated third-person mentions, shifted Index to Notes, a bonus excerpt, a spelled-out omnibus and footnotes after the front copyright`() {
        val spines = spines(14)
        val weights = listOf(500.0, 12_000.0) + List(10) { 30_000.0 } + listOf(12_000.0, 12_000.0)

        // 1) A third-person mention of the author counts only when repeated
        //    (a name word three times in prose): an essay about the author is
        //    hidden, a single mention in a brand, a quotation or a dateline is not.
        val thirdParty = FrontMatterClassifier.classify(
            title = "The Orchard Men",
            authors = listOf("Edwin Calloway"),
            spineHrefs = spines,
            navigation = nav("Cover" to 0, "Introduction" to 1, "Chapter 1" to 2, "Afterword" to 13),
            spineWeights = weights,
            openingText = mapOf(
                1 to "INTRODUCTION\nEdwin Calloway celebrated loyalty, both in his life and in his fiction. " +
                    "Calloway wrote letters daily, and Calloway's vision endured.",
                13 to "Afterword\nEdwin Calloway wrote this story in 1937. Calloway lived on the coast, and Calloway revised it twice.",
            ),
        )
        assertEquals(setOf(1), thirdParty.front)
        assertEquals(setOf(13), thirdParty.back)

        val singleMentions = listOf(
            "Preface\nEvery day on The Harlan Brooke Hour I talk with families trying to fix their budgets.",
            "Afterword\n\"Yes or no, did you tell Harlan Brooke that the ledger rules were broken?\" the lawyer asked.",
            "Preface\nThis work grew out of years of research across six towns.\n— Harlan Brooke, Riverton, Ohio, October 2024",
        )
        for (text in singleMentions) {
            val result = FrontMatterClassifier.classify(
                title = "Money Guide",
                authors = listOf("Harlan Brooke"),
                spineHrefs = spines,
                navigation = nav("Cover" to 0, "Preface" to 1, "Chapter 1" to 2),
                spineWeights = weights,
                openingText = mapOf(1 to text),
            )
            assertTrue(text, result.front.isEmpty())
        }

        // A non-fiction preface that calls itself a sequel, and a subtitle with
        // "by" in it, stay; a corroborated "Note on ... Edition" is hidden and
        // "A Note on Chronology" stays.
        val nonFiction = FrontMatterClassifier.classify(
            title = "Ledgers of the Republic",
            authors = listOf("Agnes Morel"),
            spineHrefs = spines,
            navigation = nav(
                "Cover" to 0, "A Note on Chronology" to 1, "Note on the 50th Anniversary Edition" to 2,
                "Introduction: Guided by Invisible Hands" to 3, "Preface" to 4, "Chapter 1" to 5,
            ),
            spineWeights = listOf(500.0, 1_500.0, 10_000.0, 10_000.0, 10_000.0) + List(9) { 30_000.0 },
            openingText = mapOf(
                1 to "A Note on Chronology\nEvents unfold concurrently across distant regions.",
                2 to "Note on the 50th Anniversary Edition\nIn this edition, hundreds of emendations have been made.",
                3 to "Introduction\nMarkets coordinate dispersed knowledge across millions of people.",
                4 to "Preface\nThis book is in large part a sequel to my earlier study of inequality.",
            ),
        )
        assertEquals("only the corroborated anniversary note", setOf(2), nonFiction.front)

        // 2) Contents shifted from Index to Notes, a special edition's bonus
        //    scenes, one spine holding Acknowledgments and Notes, and "About the
        //    Book" exactly against "About the Book of ...".
        val backGuards = FrontMatterClassifier.classify(
            title = "A Short History of Fire",
            authors = listOf("Corwin Lund"),
            spineHrefs = spines,
            navigation = nav(
                "Cover" to 0, "Chapter 1" to 1, "Index" to 9, "Excerpt from Saltmarsh in Winter" to 10,
                "Acknowledgments" to 11, "Notes" to 11,
            ),
            spineWeights = weights,
            openingText = mapOf(
                9 to "Notes\nDue to limitations of space, this notes section includes selected references.",
                10 to "Excerpt from Saltmarsh in Winter\nIncluded in this special edition are two bonus scenes.",
                12 to "About the Book of Wanderers\nThe wanderers crossed the salt plain and endured great trials.",
                13 to "About the Book\nPell lives in a tidy valley town where nobody ever sings.",
            ),
        )
        assertEquals("s9 Notes, s10's bonus scenes, s11 and s12 all kept", setOf(13), backGuards.back)

        // 3) A box set whose next book numbers its chapters in words gives up
        //    the sweep after "Read On"; and a sweep stops at tiny untitled
        //    footnote files that open "* ...".
        val boxSet = FrontMatterClassifier.classify(
            title = "Box Set",
            authors = listOf("Author"),
            spineHrefs = spines(16),
            navigation = nav(
                "Cover" to 0, "Chapter 1" to 1, "Read On" to 9, "Ash" to 10, "One" to 11, "Two" to 12, "Three" to 13, "Four" to 14,
            ),
            spineWeights = listOf(500.0) + List(8) { 25_000.0 } + listOf(600.0, 500.0, 15_000.0, 15_000.0, 15_000.0, 15_000.0, 15_000.0),
        )
        assertEquals("only the Read On card; the next book's One to Four stay", setOf(9), boxSet.back)

        val footnotes = FrontMatterClassifier.classify(
            title = "Annotated Novel",
            authors = listOf("Author"),
            spineHrefs = spines,
            navigation = nav("Cover" to 0, "Chapter 1" to 1, "Excerpt: Next Book" to 9, "Chapter 1" to 10, "About the Author" to 11),
            spineWeights = listOf(500.0) + List(8) { 30_000.0 } + listOf(600.0, 12_000.0, 1_000.0, 700.0, 650.0),
            openingText = mapOf(
                12 to "* Lanternspeak was the official tongue of the river guilds.",
                13 to "* Compound words such as glassquill were common.",
            ),
        )
        assertEquals("the trailing footnotes s12 and s13 kept, with no back Copyright", setOf(9, 10, 11), footnotes.back)
    }

    // The store: every path, and the classification kept beside an index

    private fun book(directory: File, name: String, title: String, chapters: List<TestEpub.Chapter>): File =
        File(directory, name).also { TestEpub.write(it, title, listOf("Elena Vance"), chapters) }

    @Test
    fun `a scholarly intro and a cast list are hidden from chapter 1, readable from inside the intro, and a cast-only name is unmet`() = runBlocking {
        val directory = AskFixture.temporaryDirectory()
        try {
            val epub = book(
                directory, "frontmatter-test.epub", "Starfall",
                listOf(
                    TestEpub.Chapter("s0.xhtml", "Cover", "Starfall"),
                    TestEpub.Chapter("s1.xhtml", "List of Characters", "Zephryx is the secret traitor revealed in the final chapter. Mira is the pilot."),
                    TestEpub.Chapter(
                        "s2.xhtml", "Introduction by Marcus Hale",
                        "When this novel was first published, readers were shocked that Zephryx destroys the station.",
                    ),
                    TestEpub.Chapter("s3.xhtml", "Chapter 1", "Mira checked the docking clamps at dawn while the harbor slept peacefully."),
                    TestEpub.Chapter("s4.xhtml", "Chapter 2", "The freighter cleared orbit."),
                    TestEpub.Chapter("s5.xhtml", "Chapter 3", "Quiet patrol along the outer ring."),
                    TestEpub.Chapter("s6.xhtml", "Chapter 4", "Signals arrived from the relay."),
                    TestEpub.Chapter("s7.xhtml", "Chapter 5", "Supplies ran low on deck three."),
                ),
            )
            val uuid = "frontmatter-e2e-book"
            val source = BookSource(uuid, epub)
            val store = AskIndexStore(directory, paratextFilteringEnabled = true)
            assertTrue(store.prepare(source))

            // Standing inside the introduction (s2), the introduction is readable.
            val insideIntro = ReadingBoundary(spineIndex = 2, charOffset = 500)
            val introHits = store.retrieve(QueryTerms.extract("Zephryx station"), uuid, insideIntro)
            assertTrue(introHits.any { it.passage.spineIndex == 2 })
            // The cast list (s1) is behind s2, so hidden even from there.
            assertFalse(introHits.any { it.passage.spineIndex == 1 })

            // In chapter 1 (s3), both are hidden from every path.
            val inChapter1 = ReadingBoundary(spineIndex = 3, charOffset = 500)
            assertTrue(store.retrieve(QueryTerms.extract("Zephryx traitor station"), uuid, inChapter1).isEmpty())

            val recap = store.recapPassages(uuid, inChapter1, limit = 10)
            assertFalse(recap.any { it.passage.spineIndex == 1 || it.passage.spineIndex == 2 })
            assertTrue(recap.any { it.passage.spineIndex == 3 })

            // A name only the cast list and the introduction use is unmet; one the story uses is met.
            assertEquals(listOf("Zephryx"), store.unmetWords(listOf("Zephryx", "Mira"), uuid, inChapter1))

            assertFalse(store.topNames(uuid, inChapter1, limit = 10).any { it.lowercase() == "zephryx" })

            // The semantic paths leave them out too.
            val embedder = ConstantEmbeddingModel()
            store.ensureEmbeddings(uuid, embedder, upToSpine = 3, batchSize = 16)
            val progress = store.embeddingProgress(uuid, embedder.modelId, upToSpine = 3)
            assertTrue(progress.total > 0)
            assertEquals(progress.total, progress.embedded)

            // The whole book finishes embedding without stalling on the hidden spines.
            store.embedNextBatch(uuid, embedder, AskIndexStore.EmbeddingScope.AfterSpine(3), maxSpans = 64)
            val whole = store.embeddingProgress(uuid, embedder.modelId)
            assertTrue(whole.total > 0)
            assertEquals(whole.total, whole.embedded)

            val spans = store.embeddedSpans(uuid, embedder.modelId, inChapter1)
            assertFalse(spans.any { it.spineIndex == 1 || it.spineIndex == 2 })
            assertTrue(spans.any { it.spineIndex == 3 })

            // A front-matter span handed to reconstructSpans is refused by the read clause itself.
            val frontSpan = EmbeddedSpan(
                spineIndex = 2, spanOrdinal = 0, startOrdinal = 0, endOrdinal = 0, startOffset = 0, endOffset = 100,
                vector = floatArrayOf(1f, 0f, 0f, 0f),
            )
            assertTrue(store.reconstructSpans(listOf(SemanticRetriever.Selected(frontSpan, 0)), uuid, inChapter1).isEmpty())
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `an index built before the classifier is classified lazily, with nothing rebuilt and no vector lost`() = runBlocking {
        val directory = AskFixture.temporaryDirectory()
        try {
            // No parser or schema version bump came with the classifier.
            assertEquals(6, IndexKey.currentParserVersion)
            assertEquals(2, IndexKey.currentSchemaVersion)

            val epub = book(
                directory, "upgrade-test.epub", "Starfall",
                listOf(
                    TestEpub.Chapter("s0.xhtml", "Cover", "Starfall"),
                    TestEpub.Chapter("s1.xhtml", "List of Characters", "Zephryx is the secret villain."),
                    TestEpub.Chapter("s2.xhtml", "Chapter 1", "Mira opened the airlock at dawn."),
                    TestEpub.Chapter("s3.xhtml", "Chapter 2", "The engines hummed softly."),
                    TestEpub.Chapter("s4.xhtml", "Chapter 3", "Distant beacons blinked."),
                ),
            )
            val uuid = "frontmatter-upgrade-book"
            val source = BookSource(uuid, epub)
            val store = AskIndexStore(directory)
            store.prepare(source)

            // Vectors in `embed_span`, then the row an older build never wrote taken away.
            val embedder = ConstantEmbeddingModel()
            val embeddedCount = store.ensureEmbeddings(uuid, embedder, batchSize = 16)
            assertTrue(embeddedCount > 0)
            val indexUrl = store.indexUrl(uuid)
            AskIndexStore.openDatabase(indexUrl).let { database ->
                database.write { db -> db.execute("DELETE FROM meta WHERE key = 'frontMatterSpines'") }
                database.close()
            }

            // A fresh store, as after an update: prepare classifies, and rebuilds nothing.
            val upgraded = AskIndexStore(directory)
            assertFalse("an index already current is not rebuilt", upgraded.prepare(source))

            val verify: SqliteDatabase = AskIndexStore.openDatabase(indexUrl)
            try {
                assertEquals("v4:1|", AskIndexStore.rawFrontMatterSpines(verify))
                val remaining = verify.read { db ->
                    db.queryOne("SELECT COUNT(*) FROM embed_span WHERE model = ? AND vec IS NOT NULL", embedder.modelId) { it.long(0) }
                }
                assertEquals(embeddedCount.toLong(), remaining)
            } finally {
                verify.close()
            }

            // On by default: the cast list is hidden at once, with nothing rebuilt.
            val chapter1 = ReadingBoundary(spineIndex = 2, charOffset = 500)
            assertEquals(listOf("Zephryx"), upgraded.unmetWords(listOf("Zephryx", "Mira"), uuid, chapter1))

            // Off, it is read at once, with nothing rebuilt; on again, it is hidden again.
            upgraded.setParatextFilteringEnabled(false)
            assertTrue(upgraded.unmetWords(listOf("Zephryx", "Mira"), uuid, chapter1).isEmpty())
            upgraded.setParatextFilteringEnabled(true)
            assertEquals(listOf("Zephryx"), upgraded.unmetWords(listOf("Zephryx", "Mira"), uuid, chapter1))
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a back-matter glossary and a next-book preview stay hidden when the reader finishes at the last spine`() = runBlocking {
        val directory = AskFixture.temporaryDirectory()
        try {
            val padding = "The long voyage across the quiet outer rim continued through the cold dark stars. ".repeat(35)
            val epub = book(
                directory, "backmatter-test.epub", "Starfall Book One",
                listOf(
                    TestEpub.Chapter("s0.xhtml", "Cover", "Starfall Book One"),
                    TestEpub.Chapter("s1.xhtml", "Chapter 1", "Mira boarded the starship at dawn. $padding"),
                    TestEpub.Chapter("s2.xhtml", "Chapter 2", "The engines hummed across the nebula. $padding"),
                    TestEpub.Chapter("s3.xhtml", "Chapter 3", "Mira rescued the stranded crew. $padding"),
                    TestEpub.Chapter("s4.xhtml", "Epilogue", "Mira returned safely to Harbor Nine. $padding"),
                    TestEpub.Chapter("s5.xhtml", "Glossary", "Kaelgorath is the hidden empire revealed in Book Two."),
                    TestEpub.Chapter("s6.xhtml", "Read On", "Turn the page for Book Two of Starfall."),
                    TestEpub.Chapter("s7.xhtml", "Chapter 1", "Kaelgorath warships surrounded the capital in Book Two."),
                    TestEpub.Chapter("s8.xhtml", "Copyright", "Copyright 2026 Elena Vance. All rights reserved."),
                ),
            )
            val uuid = "backmatter-e2e-book"
            val source = BookSource(uuid, epub)
            val store = AskIndexStore(directory, paratextFilteringEnabled = true)
            store.prepare(source)

            // Finished, resting on the last spine (s8, Copyright).
            val bookEnd = ReadingBoundary(spineIndex = 8, charOffset = 500)

            // The Epilogue (s4) is there; the Glossary (s5) and the next book's chapter (s7) are not.
            assertTrue(store.retrieve(QueryTerms.extract("Harbor Nine Mira"), uuid, bookEnd).any { it.passage.spineIndex == 4 })
            assertTrue(store.retrieve(QueryTerms.extract("Kaelgorath warships empire"), uuid, bookEnd).isEmpty())
            assertEquals(listOf("Kaelgorath"), store.unmetWords(listOf("Kaelgorath", "Harbor"), uuid, bookEnd))

            val recap = store.recapPassages(uuid, bookEnd, limit = 10)
            assertTrue(recap.any { it.passage.spineIndex == 4 })
            assertFalse(recap.any { it.passage.spineIndex >= 5 })

            // Nor are they embedded.
            val embedder = ConstantEmbeddingModel()
            store.ensureEmbeddings(uuid, embedder, batchSize = 16)
            val spans = store.embeddedSpans(uuid, embedder.modelId, bookEnd)
            assertTrue(spans.any { it.spineIndex == 4 })
            assertFalse(spans.any { it.spineIndex >= 5 })
        } finally {
            AskFixture.remove(directory)
        }
    }
}
