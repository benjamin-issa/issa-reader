package com.benjaminissa.issareader.store

import androidx.test.ext.junit.runners.AndroidJUnit4
import com.benjaminissa.issareader.ask.SeriesRetriever
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Series Ask's "book 4" pattern, compiled and run by the regex engine a phone
 * runs. It began with `(?U)`, which the JVM's engine accepts and Android's
 * rejects: on a phone every series question that named nobody threw, and
 * the reader was told "Something went wrong answering that", while the unit
 * tests, on the JVM, passed. Needs a device or emulator.
 */
@RunWith(AndroidJUnit4::class)
class SeriesPatternTest {
    @Test
    fun theBookNumberPatternCompilesAndMatchesOnADevice() {
        for (question in listOf("How did book 4 end?", "How did Book 4 wrap up?", "How did book 4 end?", "Recap book  4")) {
            assertTrue(question, SeriesRetriever.asksAboutPreviousBook(question, previousNumber = 4))
        }
        for (question in listOf("How did book 45 end?", "How did book 3 end?", "What has happened so far?")) {
            assertFalse(question, SeriesRetriever.asksAboutPreviousBook(question, previousNumber = 4))
        }
    }
}
