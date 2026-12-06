package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.ask.AskVoiceAlternative
import com.benjaminissa.issareader.playback.MicrophoneSession
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Collections
import java.util.Locale
import java.util.UUID
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.time.Duration.Companion.milliseconds

/**
 * A voice turn on Android's recogniser, against one the test speaks for:
 * what its words become in the field, which language it listens in, and how
 * each of its endings is told. Android's own — Swift's capture is Apple's
 * `SpeechAnalyzer`, and the one test of its own it has, of the timed segments
 * `ExactRangeTranscript` merges, has nothing to hold here: this recogniser
 * reports one utterance whole. What stands in its place is the first test
 * below: a transcript is never doubled, and never loses a word, as what is
 * heard so far gives way to the final reading.
 */
class AndroidSpeechVoiceCaptureTest {
    private class Rig(val scope: CoroutineScope, val speech: ScriptedSpeech = ScriptedSpeech(), systemLocales: List<Locale> = listOf(Locale.US)) {
        val permission = MicrophonePermission { true }
        val capture = AndroidSpeechVoiceCapture(speech, permission, scope, systemLocales = { systemLocales })
        var events: MutableList<AskVoiceEvent> = Collections.synchronizedList(ArrayList())
        var ended = false

        /**
         * The recognisers already spoken for — every one there was when the
         * last turn began, or that [listening] has handed out since — so the
         * turn in hand's own is told from the turn before's, which is still
         * the last one made until this turn has opened its own.
         */
        private var spokenFor = 0

        /** Starts a turn and gathers what it says until it ends. */
        fun start(locale: Locale = Locale.US, hints: (suspend () -> List<String>)? = null): AskVoiceStream {
            // A list of this turn's own: one that ended keeps what it said.
            val heard: MutableList<AskVoiceEvent> = Collections.synchronizedList(ArrayList())
            events = heard
            ended = false
            spokenFor = speech.recognizers.size
            val stream = capture.start(locale, hints)
            scope.launch {
                stream.events.collect { heard += it }
                if (events === heard) ended = true
            }
            return stream
        }

        /**
         * The recogniser of the turn in hand — not the turn before's — once it
         * has been told to listen. Once to a turn, however the turn was
         * started: through [start], or by a session over [capture].
         */
        suspend fun listening(): ScriptedSpeech.Recognizer {
            assertTrue(
                "the turn never listened: $events",
                waitUntil { speech.recognizers.size > spokenFor && speech.last?.listening != null },
            )
            spokenFor = speech.recognizers.size
            return speech.last!!
        }
    }

    private fun rigTest(speech: ScriptedSpeech = ScriptedSpeech(), systemLocales: List<Locale> = listOf(Locale.US), body: suspend (Rig) -> Unit) = mainTest {
        val scope = testScope()
        try {
            body(Rig(scope, speech, systemLocales))
        } finally {
            scope.close()
        }
    }

    // What is heard

    @Test
    fun `what is heard so far is the unsettled tail, and the final reading settles it once`() = rigTest { rig ->
        rig.start()
        val recognizer = rig.listening()
        recognizer.hears.onReady()
        recognizer.hears.onPartial("Who")
        recognizer.hears.onPartial(" Who is ")
        recognizer.hears.onPartial("Who is coastal")
        recognizer.hears.onResults(listOf("Who is coastal?", "Who is Kestrel?"))
        assertTrue(waitUntil { rig.ended })

        assertEquals(
            listOf(
                AskVoiceEvent.Ready,
                AskVoiceEvent.Transcript("", "Who"),
                AskVoiceEvent.Transcript("", "Who is"),
                AskVoiceEvent.Transcript("", "Who is coastal"),
                AskVoiceEvent.Transcript("Who is coastal?", "", AskVoiceAlternative.Segment("Who is coastal?", listOf("Who is Kestrel?"))),
            ),
            rig.events.toList(),
        )
        assertTrue("the recogniser is let go of when the turn ends", recognizer.destroyed)
        assertEquals("a recogniser that finished is not cancelled as well", 0, recognizer.cancels)
        // Anything it says afterwards belongs to no turn.
        recognizer.hears.onPartial("late")
        recognizer.hears.onError(OnDeviceSpeech.Error.OTHER)
        settle()
        assertEquals(5, rig.events.size)
    }

    /** The whole of it, through the session, into the field and on to the chip. */
    @Test
    fun `a dictation lands in the field after what was typed, and its runner-up becomes the chip`() = rigTest { rig ->
        val session = AskVoiceSession(rig.capture, MicrophoneSession(NoDriver, rig.scope, sessionContext = EmptyCoroutineContext), rig.scope)
        var field = "About the harbour:"
        var readNames = emptyList<String>()
        session.start(
            bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = field,
            hintsProvider = {
                readNames = listOf("Kestrel", "Maren")
                listOf("Kestrel")
            },
            pausing = null,
        ) { field = it }
        val recognizer = rig.listening()
        assertEquals(listOf("Kestrel"), recognizer.listening?.hints)
        recognizer.hears.onReady()
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Listening })
        recognizer.hears.onPartial("who is")
        assertTrue(waitUntil { field == "About the harbour: who is" })
        assertEquals("About the harbour:", session.stableText)
        assertEquals("who is", session.volatileText)
        recognizer.hears.onResults(listOf("who is coastal", "who is Kestrel", "who is castle"))
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Idle })
        assertEquals("About the harbour: who is coastal", field)

        val segments = session.alternativeSegments(field, "b1", AskVoiceSession.Target.COMPOSE)
        val chip = AskVoiceAlternative.suggestions(field.trim(), segments, readNames, limit = 1).single()
        assertEquals("coastal" to "Kestrel", chip.original to chip.replacement)
        assertEquals("About the harbour: who is Kestrel", chip.applied(field))
        // Once the reader has changed the field, the chip has nothing to stand on.
        assertTrue(session.alternativeSegments("About the harbour: who is that", "b1", AskVoiceSession.Target.COMPOSE).isEmpty())
    }

    @Test
    fun `nothing made out ends the turn without a failure, keeping what was heard on the way`() = rigTest { rig ->
        rig.start()
        var recognizer = rig.listening()
        recognizer.hears.onReady()
        recognizer.hears.onError(OnDeviceSpeech.Error.NOTHING_HEARD)
        assertTrue(waitUntil { rig.ended })
        assertEquals(listOf<AskVoiceEvent>(AskVoiceEvent.Ready), rig.events.toList())

        // Results with nothing in them are the same ending.
        rig.start()
        recognizer = rig.listening()
        recognizer.hears.onResults(listOf("  ", ""))
        assertTrue(waitUntil { rig.ended })
        assertTrue(rig.events.isEmpty())

        // Words heard on the way stay heard: the session keeps the tail when the stream ends.
        val session = AskVoiceSession(rig.capture, MicrophoneSession(NoDriver, rig.scope, sessionContext = EmptyCoroutineContext), rig.scope)
        var field = ""
        session.start(bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { field = it }
        recognizer = rig.listening()
        recognizer.hears.onPartial("Who is Maren")
        recognizer.hears.onError(OnDeviceSpeech.Error.NOTHING_HEARD)
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Idle })
        assertEquals("Who is Maren", field)
    }

    @Test
    fun `each way the recogniser fails is told as what it is`() = rigTest { rig ->
        for ((error, failure) in listOf(
            OnDeviceSpeech.Error.LANGUAGE to AskVoiceFailure.SPEECH_UNSUPPORTED,
            OnDeviceSpeech.Error.PERMISSION to AskVoiceFailure.MICROPHONE_PERMISSION_DENIED,
            OnDeviceSpeech.Error.OTHER to AskVoiceFailure.AUDIO_UNAVAILABLE,
        )) {
            rig.start()
            val recognizer = rig.listening()
            recognizer.hears.onReady()
            recognizer.hears.onError(error)
            assertTrue(waitUntil { rig.ended })
            assertEquals("$error", listOf(AskVoiceEvent.Ready, AskVoiceEvent.Failed(failure)), rig.events.toList())
            assertTrue(recognizer.destroyed)
        }
    }

    @Test
    fun `a recogniser told to stop that answers with an error has only stopped`() = rigTest { rig ->
        val stream = rig.start()
        val recognizer = rig.listening()
        recognizer.hears.onReady()
        stream.stop()
        stream.stop()
        assertEquals("told to stop once", 1, recognizer.stops)
        recognizer.hears.onError(OnDeviceSpeech.Error.OTHER)
        assertTrue(waitUntil { rig.ended })
        assertEquals(listOf<AskVoiceEvent>(AskVoiceEvent.Ready), rig.events.toList())
    }

    @Test
    fun `cancelling lets go of the microphone at once and says nothing more`() = rigTest { rig ->
        val stream = rig.start()
        val recognizer = rig.listening()
        recognizer.hears.onReady()
        recognizer.hears.onPartial("Who")
        settle()
        stream.cancel()
        assertTrue(waitUntil { rig.ended })
        assertEquals(1, recognizer.cancels)
        assertTrue(recognizer.destroyed)
        recognizer.hears.onResults(listOf("Who is Maren"))
        settle()
        assertEquals(listOf(AskVoiceEvent.Ready, AskVoiceEvent.Transcript("", "Who")), rig.events.toList())

        // The session's own quick stop, before the route is given back: the same, and only once.
        val second = rig.start()
        val listening = rig.listening()
        second.stopEngineSync()
        second.stopEngineSync()
        assertEquals(1, listening.cancels)
        second.cancel()
        assertTrue(waitUntil { rig.ended })
        assertEquals(1, listening.cancels)
    }

    /** The microphone tapped and the sheet closed in one breath: the turn's own work has not run a line yet. */
    @Test
    fun `a turn cancelled before it has begun still ends, with no recogniser made for it`() = rigTest { rig ->
        val stream = rig.start()
        stream.cancel()
        assertTrue("its events never ended", waitUntil { rig.ended })
        assertTrue(rig.events.isEmpty())
        assertEquals(0, rig.speech.opened)
        // And cancelling again is nothing.
        stream.cancel()
        stream.stop()
        stream.stopEngineSync()
    }

    @Test
    fun `a phone with no recogniser of its own fails the turn and listens to nothing`() = rigTest(ScriptedSpeech(available = false)) { rig ->
        assertFalse(rig.capture.isAvailable)
        rig.start()
        assertTrue(waitUntil { rig.ended })
        assertEquals(listOf<AskVoiceEvent>(AskVoiceEvent.Failed(AskVoiceFailure.SPEECH_UNSUPPORTED)), rig.events.toList())
        assertEquals(0, rig.speech.opened)
    }

    // The names

    @Test
    fun `the book's names go to the recogniser as it starts, with the pause that ends a turn`() = rigTest { rig ->
        rig.start(hints = { listOf("Kestrel", "Maren") })
        val recognizer = rig.listening()
        assertEquals(OnDeviceSpeech.Request("en-US", listOf("Kestrel", "Maren"), 2_200.milliseconds), recognizer.listening)
    }

    @Test
    fun `names that are slow to come are not waited for, and still arrive for the chips`() = rigTest { rig ->
        val gate = CompletableDeferred<Unit>()
        var delivered = false
        rig.start(hints = {
            gate.await()
            delivered = true
            listOf("Kestrel")
        })
        val recognizer = rig.listening()
        assertEquals("the microphone opened without the names", emptyList<String>(), recognizer.listening?.hints)
        assertFalse(delivered)
        gate.complete(Unit)
        assertTrue("the sheet's own read of the names was cut short", waitUntil { delivered })

        // And names that could not be read at all are done without.
        rig.start(hints = { throw java.io.IOException("no index") })
        assertEquals(emptyList<String>(), rig.listening().listening?.hints)
    }

    // The language

    @Test
    fun `a language on the phone is listened in as the phone spells it`() =
        rigTest(ScriptedSpeech(languages = OnDeviceSpeech.Languages(installed = listOf("fr-FR", "en-US"), downloadable = listOf("de-DE")))) { rig ->
            rig.start(locale = Locale.forLanguageTag("en-GB"))
            val recognizer = rig.listening()
            assertEquals(listOf("en-GB"), recognizer.languageChecks)
            assertEquals("en-US", recognizer.listening?.language)
            assertTrue(recognizer.downloadsAsked.isEmpty())
            assertFalse(AskVoiceEvent.Downloading in rig.events)
        }

    @Test
    fun `a language the phone can fetch is fetched first, and said to be`() =
        rigTest(ScriptedSpeech(languages = OnDeviceSpeech.Languages(installed = listOf("en-US"), downloadable = listOf("de-DE")))) { rig ->
            val gate = CompletableDeferred<Boolean>()
            rig.speech.downloadGate = gate
            rig.start(locale = Locale.GERMANY)
            assertTrue(waitUntil { rig.speech.last?.downloadsAsked == listOf("de-DE") })
            assertEquals(listOf<AskVoiceEvent>(AskVoiceEvent.Downloading), rig.events.toList())
            assertNull("listening before the language had arrived", rig.speech.last?.listening)
            gate.complete(true)
            assertEquals("de-DE", rig.listening().listening?.language)
        }

    @Test
    fun `a fetch that fails says so and listens to nothing, and one cancelled says nothing`() =
        rigTest(ScriptedSpeech(languages = OnDeviceSpeech.Languages(installed = emptyList(), downloadable = listOf("de-DE")), downloads = false)) { rig ->
            rig.start(locale = Locale.GERMANY)
            assertTrue(waitUntil { rig.ended })
            assertEquals(listOf(AskVoiceEvent.Downloading, AskVoiceEvent.Failed(AskVoiceFailure.MODEL_DOWNLOAD_FAILED)), rig.events.toList())
            assertNull(rig.speech.last?.listening)
            assertTrue(rig.speech.last!!.destroyed)
            assertEquals("a recogniser that never listened has nothing to cancel", 0, rig.speech.last!!.cancels)

            rig.speech.downloadGate = CompletableDeferred()
            val stream = rig.start(locale = Locale.GERMANY)
            assertTrue(waitUntil { rig.events.toList() == listOf<AskVoiceEvent>(AskVoiceEvent.Downloading) })
            stream.cancel()
            assertTrue(waitUntil { rig.ended })
            assertEquals(listOf<AskVoiceEvent>(AskVoiceEvent.Downloading), rig.events.toList())
            assertNull(rig.speech.last?.listening)
        }

    @Test
    fun `a language the recogniser has not got and cannot fetch is not listened in`() =
        rigTest(
            ScriptedSpeech(languages = OnDeviceSpeech.Languages(installed = listOf("en-US"), downloadable = listOf("de-DE"))),
            systemLocales = listOf(Locale.forLanguageTag("cy-GB")),
        ) { rig ->
            rig.start(locale = Locale.forLanguageTag("cy-GB"))
            assertTrue(waitUntil { rig.ended })
            assertEquals(listOf<AskVoiceEvent>(AskVoiceEvent.Failed(AskVoiceFailure.SPEECH_UNSUPPORTED)), rig.events.toList())
            assertNull(rig.speech.last?.listening)
            assertTrue(rig.speech.last!!.destroyed)
        }

    /** As the iPhone goes on to the reader's own languages when it cannot hear the one asked for. */
    @Test
    fun `a language it cannot hear gives way to the phone's own, in the reader's order`() =
        rigTest(
            ScriptedSpeech(languages = OnDeviceSpeech.Languages(installed = listOf("en-US", "fr-FR"), downloadable = listOf("de-DE"))),
            systemLocales = listOf(Locale.forLanguageTag("cy-GB"), Locale.FRANCE, Locale.US),
        ) { rig ->
            rig.start(locale = Locale.forLanguageTag("cy-GB"))
            assertEquals("fr-FR", rig.listening().listening?.language)
            assertTrue("nothing is fetched for a language already on the phone", rig.speech.last!!.downloadsAsked.isEmpty())
        }

    @Test
    fun `the phone's next language is taken when the first is not there`() = rigTest(
        ScriptedSpeech(languages = OnDeviceSpeech.Languages(installed = listOf("fr-FR"), downloadable = emptyList())),
        systemLocales = listOf(Locale.forLanguageTag("cy-GB"), Locale.FRANCE),
    ) { rig ->
        rig.start(locale = Locale.forLanguageTag("cy-GB"))
        assertEquals("fr-FR", rig.listening().listening?.language)
    }

    @Test
    fun `where the system cannot say, or says nothing, the recogniser is simply asked`() = rigTest { rig ->
        // Before Android 13 there is nothing to ask.
        rig.speech.languages = null
        rig.start(locale = Locale.forLanguageTag("cy-GB"))
        assertEquals("cy-GB", rig.listening().listening?.language)
        // A system that answers with nothing has not said no.
        rig.speech.languages = OnDeviceSpeech.Languages(emptyList(), emptyList())
        rig.start(locale = Locale.forLanguageTag("cy-GB"))
        assertEquals("cy-GB", rig.listening().listening?.language)
        // And the recogniser's own refusal of the language is what the reader is told.
        rig.speech.last!!.hears.onError(OnDeviceSpeech.Error.LANGUAGE)
        assertTrue(waitUntil { rig.ended })
        assertEquals(listOf<AskVoiceEvent>(AskVoiceEvent.Failed(AskVoiceFailure.SPEECH_UNSUPPORTED)), rig.events.toList())
    }

    @Test
    fun `languages are matched by tag, then by language, the reader's first`() {
        val installed = listOf("en-US", "fr-FR", "zh-CN")
        val downloadable = listOf("en-GB", "de-DE")
        fun choose(vararg candidates: String) = AskVoiceLanguage.choose(candidates.toList(), installed, downloadable)

        assertEquals(AskVoiceLanguage.Choice("fr-FR", needsDownload = false), choose("fr-FR"))
        assertEquals("the tag is the phone's, whatever its case", AskVoiceLanguage.Choice("fr-FR", needsDownload = false), choose("FR-fr"))
        assertEquals("another region's French will do", AskVoiceLanguage.Choice("fr-FR", needsDownload = false), choose("fr-CA"))
        assertEquals("installed English before the reader's own region's download", AskVoiceLanguage.Choice("en-US", needsDownload = false), choose("en-GB"))
        assertEquals(AskVoiceLanguage.Choice("de-DE", needsDownload = true), choose("de-AT"))
        assertEquals("the first language wins, though it must be fetched", AskVoiceLanguage.Choice("de-DE", needsDownload = true), choose("de-DE", "fr-FR"))
        assertEquals(AskVoiceLanguage.Choice("fr-FR", needsDownload = false), choose("cy-GB", "fr-FR"))
        assertNull(choose("cy-GB"))
        assertNull(choose())

        assertEquals(
            listOf("en-GB", "fr-FR", "de-DE"),
            AskVoiceLanguage.candidates(Locale.UK, listOf(Locale.UK, Locale.FRANCE, Locale.GERMANY, Locale.FRANCE)),
        )
    }

    // The pieces

    @Test
    fun `pieces of a transcript are joined with one space, and none before punctuation`() {
        assertEquals("Who is Maren?", AskVoiceText.join("Who is", "Maren?"))
        assertEquals("Who is Maren?", AskVoiceText.join("  Who is  ", "  Maren?  "))
        assertEquals("Who is Maren?", AskVoiceText.join("Who is Maren", "?"))
        assertEquals("Really… yes", AskVoiceText.join("Really", "… yes"))
        assertEquals("Maren", AskVoiceText.join("", "Maren"))
        assertEquals("Maren", AskVoiceText.join("Maren", " "))
        assertEquals("", AskVoiceText.separator("", "Maren"))
        assertEquals(" ", AskVoiceText.separator("Who", "is"))
        assertEquals("", AskVoiceText.separator("Who", ", is"))
    }

    @Test
    fun `the recogniser's level is drawn from quiet to speech`() {
        assertEquals(0f, AndroidSpeechVoiceCapture.normalizedLevel(-2f))
        assertEquals(0f, AndroidSpeechVoiceCapture.normalizedLevel(-40f))
        assertEquals(0.5f, AndroidSpeechVoiceCapture.normalizedLevel(4f))
        assertEquals(1f, AndroidSpeechVoiceCapture.normalizedLevel(10f))
        assertEquals(1f, AndroidSpeechVoiceCapture.normalizedLevel(30f))
        assertEquals(0f, AndroidSpeechVoiceCapture.normalizedLevel(Float.NaN))
        // What holds a turn open is speech, not a quiet room.
        assertTrue(AndroidSpeechVoiceCapture.normalizedLevel(1f) >= 0.25f)
        assertTrue(AndroidSpeechVoiceCapture.normalizedLevel(0f) < 0.25f)
    }

    @Test
    fun `the microphone's question is put only when it has to be, and answered once`() = mainTest {
        val scope = testScope()
        try {
            var granted = true
            val permission = MicrophonePermission { granted }
            assertTrue(permission.request())
            assertFalse("a reader who has allowed it is not asked again", permission.isAsking)

            granted = false
            var answer: Boolean? = null
            val asking = scope.launch { answer = permission.request() }
            assertTrue(waitUntil { permission.isAsking })
            permission.answered(true)
            asking.join()
            assertEquals(true, answer)
            assertFalse(permission.isAsking)

            // A turn that is cancelled while the question is up takes its question with it.
            val abandoned = scope.launch { permission.request() }
            assertTrue(waitUntil { permission.isAsking })
            abandoned.cancel()
            abandoned.join()
            assertFalse(permission.isAsking)
            // And an answer with nobody asking is nobody's.
            permission.answered(true)
            delay(10)
            assertFalse(permission.isAsking)
        } finally {
            scope.close()
        }
    }

    private object NoDriver : MicrophoneSession.SessionDriver {
        override fun activateRecord() = Unit

        override fun restorePlayback(deactivate: Boolean) = Unit
    }
}
