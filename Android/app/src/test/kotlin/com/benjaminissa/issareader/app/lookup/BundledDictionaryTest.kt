package com.benjaminissa.issareader.app.lookup

import android.content.Context
import com.benjaminissa.issareader.app.ui.settings.Licences
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File

/** The dictionary as the app carries it: an asset it can open in place, and a licence a reader can read. */
@RunWith(RobolectricTestRunner::class)
class BundledDictionaryTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    @Test
    fun `the dictionary opens from the app's assets`() {
        val answer = runBlocking { EnglishDictionary.bundled(context).lookUp(termFor("rabbit")) }
        assertEquals(listOf("rabbit"), answer.entries.map { it.word })
    }

    @Test
    @Config(sdk = [30])
    fun `and on the oldest Android the app runs on`() {
        val answer = runBlocking { EnglishDictionary.bundled(context).lookUp(termFor("rabbit")) }
        assertEquals(listOf("rabbit"), answer.entries.map { it.word })
    }

    /** `openFd` refuses a compressed asset, and an asset is compressed unless its extension is named. */
    @Test
    fun `the build leaves the dictionary uncompressed`() {
        val build = listOf("build.gradle.kts", "app/build.gradle.kts").map(::File).first { "noCompress" in it.takeIf(File::isFile)?.readText().orEmpty() }
        val extension = DictionaryBytes.ASSET.substringAfterLast('.')
        assertTrue("noCompress += \"$extension\"" in build.readText())
    }

    @Test
    fun `the licences screen credits both who made it, with the source's terms word for word`() {
        val licence = Licences.dictionary.single()
        assertEquals("Open English WordNet", licence.title)
        assertEquals("Princeton University and the Open English WordNet team · CC BY 4.0", licence.subtitle(context))
        assertEquals(licence, Licences.all.single { it.id == "english-wordnet" })
        val text = checkNotNull(licence.text(context))
        for (
        said in listOf(
            "Open English Wordnet 2026 Copyright 2026 by the Open English Wordnet team.",
            "WordNet 3.1 Copyright 2011 by Princeton University.  All rights reserved.",
            "that the same appear on ALL copies of the software, database and",
            "THIS SOFTWARE AND DATABASE IS PROVIDED \"AS IS\" AND PRINCETON",
            "Princeton University and LICENSEE agrees to preserve same.",
            // What Creative Commons asks for besides: the licence's address, and what was changed.
            "https://creativecommons.org/licenses/by/4.0/",
            "Changed for this app:",
            "english-wordnet-2026.zip",
        )
        ) {
            assertTrue(said, said in text)
        }
    }
}
