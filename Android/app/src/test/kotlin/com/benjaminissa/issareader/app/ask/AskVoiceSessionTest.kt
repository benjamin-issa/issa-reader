package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.Answer
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.StubServer
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.reader.PageSize
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.ReadingBoundary
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.testServices
import com.benjaminissa.issareader.app.ui.ask.AskVoiceView
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskVoiceAlternative
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.epub.SmilParser
import com.benjaminissa.issareader.playback.AudioExtraction
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.MicrophoneSession
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds

/**
 * The voice turn: Swift's `AskVoiceSessionTests`, against a capture the test
 * scripts, and Android's own on its timers, its hand-off from the reader's
 * sparkle, and what the coordinator ends it for.
 *
 * Swift's first test is of `ExactRangeTranscript`, which merges the timed
 * segments Apple's recogniser reports. Android's reports one utterance whole,
 * so there is nothing to merge: what its recogniser's words become is
 * `AndroidSpeechVoiceCaptureTest`'s.
 */
class AskVoiceSessionTest : AppSuite() {
    private class Rig(val scope: CoroutineScope, timings: AskVoiceSession.Timings = AskVoiceSession.Timings()) {
        val capture = ScriptedVoiceCapture(scope)
        val driver = RecordingMicrophone()
        val microphone = MicrophoneSession(driver, scope, sessionContext = EmptyCoroutineContext)
        val session = AskVoiceSession(capture, microphone, scope, timings)
    }

    private fun rigTest(timings: AskVoiceSession.Timings = AskVoiceSession.Timings(), body: suspend (Rig) -> Unit) = mainTest {
        val scope = testScope()
        try {
            body(Rig(scope, timings))
        } finally {
            scope.close()
        }
    }

    private fun transcript(finalized: String, volatile: String, alternatives: AskVoiceAlternative.Segment? = null) =
        AskVoiceEvent.Transcript(finalized, volatile, alternatives)

    // Swift's suite

    /** A transcript streams into the field, its unsettled tail is kept when the turn ends, and its alternatives are offered only while it is untouched. */
    @Test
    fun streamsAndFinalizesCleanly() = rigTest { rig ->
        val session = rig.session
        val capture = rig.capture
        val sheetId = UUID.randomUUID()
        var latest = ""
        session.start(
            bookUuid = "b1", sheetId = sheetId, target = AskVoiceSession.Target.COMPOSE, existingText = "",
            hintsProvider = { listOf("Kestrel", "Maren") },
            pausing = null,
        ) { latest = it }

        settle()
        capture.emit(AskVoiceEvent.Ready)
        val altSegment = AskVoiceAlternative.Segment("coastal?", listOf("Kestrel?"))
        capture.emit(transcript("Who is", "coastal?", altSegment))
        capture.finish()
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Idle })

        assertEquals("Who is coastal?", latest)
        assertEquals(listOf("Kestrel", "Maren"), capture.lastHints)
        assertEquals(listOf(altSegment), session.alternativeSegments("Who is coastal?", "b1", AskVoiceSession.Target.COMPOSE))
        assertTrue(session.alternativeSegments("Edited manually", "b1", AskVoiceSession.Target.COMPOSE).isEmpty())
        assertTrue(session.alternativeSegments("Who is coastal?", "b2", AskVoiceSession.Target.COMPOSE).isEmpty())
        assertTrue("another field's transcript is not this one's", session.alternativeSegments("Who is coastal?", "b1", AskVoiceSession.Target.FOLLOW_UP).isEmpty())

        // Dictating again over the untouched transcript replaces it, where
        // dictating after an edit would add to what is there.
        session.start(
            bookUuid = "b1", sheetId = sheetId, target = AskVoiceSession.Target.COMPOSE, existingText = latest,
            pausing = null,
        ) { latest = it }
        settle()
        capture.emit(AskVoiceEvent.Ready)
        capture.emit(transcript("Who is Kestrel?", ""))
        capture.finish()
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Idle })
        assertEquals("Who is Kestrel?", latest)
        assertTrue(session.alternativeSegments("Who is Kestrel?", "b1", AskVoiceSession.Target.COMPOSE).isEmpty())
    }

    /** `stop(sending)` sends a dictation that finished with something heard, and nothing else. */
    @Test
    fun onlyAFinishedDictationSends() = rigTest { rig ->
        val session = rig.session
        val capture = rig.capture
        val sheetId = UUID.randomUUID()
        var text = ""
        val sent = ArrayList<String>()
        fun start(existing: String = "") {
            text = existing
            session.start(
                bookUuid = "b1", sheetId = sheetId, target = AskVoiceSession.Target.COMPOSE, existingText = existing,
                pausing = null,
            ) { text = it }
        }

        // Heard, then stopped to send: sent once, with the transcript already in the field.
        start()
        settle()
        capture.emit(AskVoiceEvent.Ready)
        capture.emit(transcript("Who is", "Maren?"))
        settle()
        session.stop(sending = { sent.add(text) })
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Idle })
        assertEquals(listOf("Who is Maren?"), sent)

        // Stopped to send, then cancelled before the capture finished: the
        // cancel wins, whatever the stream does afterwards.
        capture.finishesOnStop = false
        start()
        settle()
        capture.emit(AskVoiceEvent.Ready)
        capture.emit(transcript("Does she", ""))
        settle()
        session.stop(sending = { sent.add(text) })
        assertEquals(AskVoiceSession.Phase.Finishing, session.phase)
        session.cancel(bookUuid = "b1", sheetId = sheetId, restoreText = false)
        capture.finish()
        settle()
        assertEquals(AskVoiceSession.Phase.Idle, session.phase)
        assertEquals(listOf("Who is Maren?"), sent)

        // Still warming up: there is nothing heard to send, so the typed draft
        // goes back in the field and stays there.
        capture.finishesOnStop = true
        start(existing = "A typed draft")
        session.stop(sending = { sent.add(text) })
        settle()
        assertEquals(AskVoiceSession.Phase.Idle, session.phase)
        assertEquals("A typed draft", text)
        assertEquals(listOf("Who is Maren?"), sent)

        // Nothing heard: the reader is told so, and nothing is sent.
        start()
        settle()
        capture.emit(AskVoiceEvent.Ready)
        settle()
        session.stop(sending = { sent.add(text) })
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Notice(AskAICopy.VOICE_DIDNT_CATCH_THAT) })
        assertEquals(listOf("Who is Maren?"), sent)

        // A capture that fails after being asked to stop sends nothing either.
        capture.finishesOnStop = false
        start()
        settle()
        capture.emit(AskVoiceEvent.Ready)
        capture.emit(transcript("And then", ""))
        settle()
        session.stop(sending = { sent.add(text) })
        capture.emit(AskVoiceEvent.Failed(AskVoiceFailure.AUDIO_UNAVAILABLE))
        capture.finish()
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Unavailable(AskVoiceFailure.AUDIO_UNAVAILABLE) })
        settle()
        assertEquals(listOf("Who is Maren?"), sent)
    }

    /** Cancel puts the typed draft back, and another book's sheet closing does not end a turn that is not its own. */
    @Test
    fun cancelAndMultiWindowOwnership() = rigTest { rig ->
        val session = rig.session
        val capture = rig.capture
        val sheetA = UUID.randomUUID()
        val sheetB = UUID.randomUUID()
        var text = "Original draft"
        session.start(
            bookUuid = "b1", sheetId = sheetA, target = AskVoiceSession.Target.COMPOSE, existingText = text,
            pausing = null,
        ) { text = it }
        settle()
        capture.emit(AskVoiceEvent.Ready)
        capture.emit(transcript("extra words", ""))
        assertTrue(waitUntil { text == "Original draft extra words" })

        // Another book's sheet closing must not end this one's turn.
        session.sheetClosed(bookUuid = "b2", sheetId = sheetB, resumingPlayback = true)
        assertEquals(AskVoiceSession.Phase.Listening, session.phase)
        // Nor may its cancel.
        session.cancel(bookUuid = "b2", sheetId = sheetB, restoreText = true)
        assertEquals(AskVoiceSession.Phase.Listening, session.phase)

        // The owner's cancel puts back what the field held.
        session.cancel(bookUuid = "b1", sheetId = sheetA, restoreText = true)
        assertEquals(AskVoiceSession.Phase.Idle, session.phase)
        assertEquals("Original draft", text)
    }

    private val chapterOne = "OEBPS/ch01.xhtml"

    /** A question asked while Ask by voice has the narration paused is still bounded by the sentence it stopped on. */
    @Test
    fun voicePauseKeepsTheNarratedBoundary() = mainTest {
        val scope = testScope()
        val server = StubServer { Answer(404) }
        val directory = temporaryDirectory("issa-voice-boundary")
        val model = ReaderModel(SharedFixtures.book("Fixture", uuid = "voice-boundary-uuid"), server.session(), testServices(scope))
        try {
            model.enqueuePosition = { _, _, _ -> true }
            model.epubPackage = EpubPackage.open(Fixtures.epub("readalong.epub"))
            val epubPackage = checkNotNull(model.epubPackage)
            val timeline = SmilParser.timeline(epubPackage)
            model.resize(PageSize(340.0, 560.0))
            model.go(toChapter = 0)
            model.attachNarration(timeline, AudioExtraction.extractAudio(epubPackage, timeline, "voice-boundary", directory))
            val readalong = checkNotNull(model.readalong)
            val first = checkNotNull(timeline.firstEntryInDocument(chapterOne))
            assertTrue(model.resumeNarration(first, playing = true))
            assertTrue(readalong.player.isPlaying)
            val heard = checkNotNull(model.readingBoundary())
            assertEquals(ReadingBoundary.Kind.NARRATED_SENTENCE, heard.kind)

            // The reader's own pause hands the bound back to the page, which
            // runs on past the sentence the voice had reached.
            readalong.player.pause()
            val page = checkNotNull(model.readingBoundary())
            assertEquals(ReadingBoundary.Kind.PAGE_END, page.kind)
            assertTrue(page.charOffset > heard.charOffset)

            // The voice's pause does not: the reader has heard no more than before.
            readalong.player.play()
            val microphone = MicrophoneSession(RecordingMicrophone(), scope, sessionContext = EmptyCoroutineContext)
            microphone.beginCapture(pausing = readalong.player)
            assertFalse(readalong.player.isPlaying)
            assertEquals(AudioPlayer.StopReason.VOICE_INPUT, readalong.player.lastStopReason)
            assertEquals(heard, model.readingBoundary())

            // And it ends with the hold: narration resumed is narration again.
            microphone.releasePlaybackHold(resuming = true)
            assertTrue(waitUntil { readalong.player.isPlaying })
            assertEquals(ReadingBoundary.Kind.NARRATED_SENTENCE, model.readingBoundary()?.kind)
        } finally {
            model.readalong?.player?.pause()
            directory.deleteRecursively()
            server.close()
            scope.close()
        }
    }

    /** A reader who refuses the microphone is told so, in a state of its own. */
    @Test
    fun deniedPermission() = rigTest { rig ->
        rig.capture.hasRecordPermission = false
        rig.capture.grantPermission = false
        rig.session.start(bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { }
        assertTrue(waitUntil { rig.session.phase == AskVoiceSession.Phase.Unavailable(AskVoiceFailure.MICROPHONE_PERMISSION_DENIED) })
        assertEquals("nothing was listened to", 0, rig.capture.starts)
        assertTrue("and the microphone was never taken", rig.driver.events.isEmpty())
    }

    // Android's own

    /**
     * The refusal as the reader meets it: the system's question put by the
     * sheet, its answer no, and the line over the field that says so with the
     * way to Settings — which only a refused microphone is given.
     */
    @Test
    fun `a refused microphone says so and offers the system's settings, and nothing else does`() = mainTest {
        val scope = testScope()
        try {
            var granted = false
            val permission = MicrophonePermission { granted }
            val speech = ScriptedSpeech()
            val capture = AndroidSpeechVoiceCapture(speech, permission, scope)
            val session = AskVoiceSession(capture, MicrophoneSession(RecordingMicrophone(), scope, sessionContext = EmptyCoroutineContext), scope)
            val sheetId = UUID.randomUUID()

            session.start(bookUuid = "b1", sheetId = sheetId, target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { }
            assertTrue("the sheet is asked to put the system's question", waitUntil { permission.isAsking })
            assertEquals(AskVoiceSession.Phase.Preparing, session.phase)
            permission.answered(false)
            assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Unavailable(AskVoiceFailure.MICROPHONE_PERMISSION_DENIED) })
            assertFalse(permission.isAsking)
            assertEquals("no recogniser was opened for a reader who said no", 0, speech.opened)
            assertTrue(session.showsBanner(AskVoiceSession.Target.COMPOSE, "b1", sheetId))

            val banner = checkNotNull(AskVoiceView.Banner.of(session.phase, noun = "phone"))
            assertEquals(
                "Microphone access is turned off for Issa Reader. Turn it on in Settings on this phone to ask by voice.",
                banner.message,
            )
            assertTrue(banner.offersSettings)

            // Every other ending says what happened, and offers no settings to change.
            for (failure in AskVoiceFailure.entries - AskVoiceFailure.MICROPHONE_PERMISSION_DENIED) {
                val other = checkNotNull(AskVoiceView.Banner.of(AskVoiceSession.Phase.Unavailable(failure), noun = "phone"))
                assertEquals(failure.message("phone"), other.message)
                assertFalse("$failure", other.offersSettings)
            }
            assertEquals(
                AskVoiceView.Banner(AskAICopy.VOICE_DIDNT_CATCH_THAT, offersSettings = false),
                AskVoiceView.Banner.of(AskVoiceSession.Phase.Notice(AskAICopy.VOICE_DIDNT_CATCH_THAT)),
            )
            for (quiet in listOf(AskVoiceSession.Phase.Idle, AskVoiceSession.Phase.Preparing, AskVoiceSession.Phase.Listening, AskVoiceSession.Phase.Finishing)) {
                assertNull(AskVoiceView.Banner.of(quiet))
            }

            // Typing over it is moving on from it.
            session.clearNotice("b1", sheetId)
            assertEquals(AskVoiceSession.Phase.Idle, session.phase)

            // Allowed the second time: the turn goes on to listen.
            session.start(bookUuid = "b1", sheetId = sheetId, target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { }
            assertTrue(waitUntil { permission.isAsking })
            granted = true
            permission.answered(true)
            assertTrue(waitUntil { speech.opened == 1 && speech.last?.listening != null })
            session.cancel()
        } finally {
            scope.close()
        }
    }

    @Test
    fun `a microphone the system will not give is a turn that could not start`() = rigTest { rig ->
        rig.driver.failActivate = true
        rig.session.start(bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = "kept", pausing = null) { }
        assertTrue(waitUntil { rig.session.phase == AskVoiceSession.Phase.Unavailable(AskVoiceFailure.AUDIO_UNAVAILABLE) })
        assertEquals(0, rig.capture.starts)
        assertEquals("Couldn’t start the microphone right now.", AskVoiceFailure.AUDIO_UNAVAILABLE.message())
    }

    @Test
    fun `the timings are the iPhone's`() {
        val timings = AskVoiceSession.Timings()
        assertEquals(2_200.milliseconds, timings.trailingSilence)
        assertEquals(6.seconds, timings.initialSilence)
        assertEquals(60.seconds, timings.maxDuration)
        assertEquals(4.seconds, timings.finishingTimeout)
    }

    private val quick = AskVoiceSession.Timings(
        trailingSilence = 150.milliseconds,
        initialSilence = 400.milliseconds,
        maxDuration = 5.seconds,
        finishingTimeout = 200.milliseconds,
    )

    @Test
    fun `silence ends the turn, sooner once something has been heard`() = rigTest(quick) { rig ->
        val session = rig.session
        var text = ""
        session.start(bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { text = it }
        settle()
        rig.capture.emit(AskVoiceEvent.Ready)
        assertTrue(waitUntil { session.phase == AskVoiceSession.Phase.Listening })
        rig.capture.emit(transcript("", "Who is Maren"))
        val heardAt = System.nanoTime()
        assertTrue(waitUntil(2.seconds) { session.phase == AskVoiceSession.Phase.Idle })
        val waited = (System.nanoTime() - heardAt) / 1_000_000
        assertTrue("stopped after ${waited} ms, before the reader had stopped speaking", waited >= 140)
        assertEquals("Who is Maren", text)

        // Nothing said at all: the longer wait, and the reader told.
        session.start(bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { text = it }
        settle()
        rig.capture.emit(AskVoiceEvent.Ready)
        val openedAt = System.nanoTime()
        assertTrue(waitUntil(3.seconds) { session.phase == AskVoiceSession.Phase.Notice(AskAICopy.VOICE_DIDNT_CATCH_THAT) })
        assertTrue((System.nanoTime() - openedAt) / 1_000_000 >= 390)
    }

    /**
     * A reader still speaking, with no new words settled yet, is not cut off:
     * a loud microphone pushes the pause back, twice a second at most.
     */
    @Test
    fun `a loud microphone holds the turn open once something has been heard, and quiet ends it`() =
        rigTest(quick.copy(trailingSilence = 700.milliseconds)) { rig ->
            val session = rig.session
            session.start(bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { }
            settle()
            rig.capture.emit(AskVoiceEvent.Ready)
            rig.capture.emit(transcript("", "Who"))
            assertTrue(waitUntil { session.volatileText == "Who" })
            // Speech goes on for twice as long as the pause allows.
            val until = System.nanoTime() + 1_500_000_000
            while (System.nanoTime() < until) {
                rig.capture.emit(AskVoiceEvent.Level(0.8f))
                kotlinx.coroutines.delay(20)
            }
            settle()
            assertEquals("a reader still speaking was cut off", AskVoiceSession.Phase.Listening, session.phase)
            assertEquals(0.8f, session.level)
            // And quiet ends it.
            rig.capture.emit(AskVoiceEvent.Level(0.05f))
            assertTrue(waitUntil(3.seconds) { session.phase == AskVoiceSession.Phase.Idle })
            assertEquals(0f, session.level)
        }

    @Test
    fun `a quiet room holds nothing open`() = rigTest(quick) { rig ->
        val session = rig.session
        session.start(bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { }
        settle()
        rig.capture.emit(AskVoiceEvent.Ready)
        val openedAt = System.nanoTime()
        // Loud, but nothing made out: the longer wait runs out all the same.
        while (session.phase == AskVoiceSession.Phase.Listening && System.nanoTime() - openedAt < 3_000_000_000) {
            rig.capture.emit(AskVoiceEvent.Level(0.9f))
            kotlinx.coroutines.delay(20)
        }
        assertTrue(waitUntil(3.seconds) { session.phase == AskVoiceSession.Phase.Notice(AskAICopy.VOICE_DIDNT_CATCH_THAT) })
        assertTrue("noise alone kept the microphone open", (System.nanoTime() - openedAt) / 1_000_000 < 2_500)
    }

    @Test
    fun `a capture that never finishes is given up on, and what was heard is kept`() = rigTest(quick) { rig ->
        val session = rig.session
        var text = ""
        val sent = ArrayList<String>()
        rig.capture.finishesOnStop = false
        session.start(bookUuid = "b1", sheetId = UUID.randomUUID(), target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null) { text = it }
        settle()
        rig.capture.emit(AskVoiceEvent.Ready)
        rig.capture.emit(transcript("", "Who is Maren"))
        settle()
        session.stop(sending = { sent.add(text) })
        assertEquals(AskVoiceSession.Phase.Finishing, session.phase)
        assertTrue(waitUntil(3.seconds) { session.phase == AskVoiceSession.Phase.Idle })
        assertEquals("Who is Maren", text)
        assertEquals(listOf("Who is Maren"), sent)
        assertTrue("the hung capture was never told to let go", waitUntil { rig.capture.cancels == 1 })
        assertEquals(listOf("activate", "restore:deactivate"), rig.driver.events)
    }

    @Test
    fun `holding the sparkle asks one sheet to listen, once`() = rigTest { rig ->
        val session = rig.session
        assertNull(session.pendingLaunchBookUuid)
        session.requestLaunch("b2")
        assertEquals("b2", session.pendingLaunchBookUuid)
        assertFalse("another book's sheet does not take it", session.consumePendingLaunch("b1"))
        assertTrue(session.consumePendingLaunch("b2"))
        assertFalse("and it is taken once", session.consumePendingLaunch("b2"))

        // A sheet that closes before it listened takes its own request with it, and no other book's.
        session.requestLaunch("b2")
        session.sheetClosed(bookUuid = "b1", sheetId = UUID.randomUUID(), resumingPlayback = true)
        assertEquals("b2", session.pendingLaunchBookUuid)
        session.sheetClosed(bookUuid = "b2", sheetId = UUID.randomUUID(), resumingPlayback = true)
        assertNull(session.pendingLaunchBookUuid)
    }

    @Test
    fun `a phone with no recogniser of its own offers no voice`() = mainTest {
        val scope = testScope()
        try {
            val speech = ScriptedSpeech(available = false)
            val capture = AndroidSpeechVoiceCapture(speech, MicrophonePermission { true }, scope)
            val session = AskVoiceSession(capture, MicrophoneSession(RecordingMicrophone(), scope, sessionContext = EmptyCoroutineContext), scope)
            assertFalse(session.isAvailable)
            // And a coordinator built with no voice at all offers none either.
            AskHarness().use { assertFalse(it.coordinator.voice.isAvailable) }
            assertTrue(AskVoiceSession(AndroidSpeechVoiceCapture(ScriptedSpeech(), MicrophonePermission { true }, scope), MicrophoneSession(RecordingMicrophone(), scope), scope).isAvailable)
        } finally {
            scope.close()
        }
    }

    // What the coordinator ends a turn for

    private val gpt = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000, supportsEffort = true)

    /** A harness whose coordinator has a voice turn over a capture the test scripts, on the coordinator's own thread. */
    private class VoiceHarness {
        lateinit var capture: ScriptedVoiceCapture
        lateinit var driver: RecordingMicrophone
        val harness: AskHarness

        init {
            val provider = ScriptedAnswerModel(
                List(4) { ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1") },
                contextSize = 200_000,
                runsItsOwnToolLoop = true,
            )
            val device = ScriptedAnswerModel()
            harness = AskHarness(
                model = device,
                platform = CountingPlatform(model = device),
                keyStore = TestTokens(),
                providers = mapOf(ProviderKind.OPENAI to provider, ProviderKind.ANTHROPIC to ScriptedAnswerModel()),
                voice = { scope ->
                    capture = ScriptedVoiceCapture(scope)
                    driver = RecordingMicrophone()
                    // The turn's own timers are not these tests': a question
                    // answered slowly must not find its turn ended by silence.
                    val patient = AskVoiceSession.Timings(trailingSilence = 10.minutes, initialSilence = 10.minutes, maxDuration = 10.minutes)
                    AskVoiceSession(capture, MicrophoneSession(driver, scope, sessionContext = EmptyCoroutineContext), scope, patient)
                },
            )
        }
    }

    /** Starts a turn for [what] and speaks into it, once the capture is really open: words said before then are said to nobody. */
    private suspend fun AskHarness.listen(
        what: String,
        capture: ScriptedVoiceCapture,
        sheetId: UUID,
        bookUuid: String = "alice-uuid",
        onText: (String) -> Unit = {},
    ) {
        val turnsBefore = capture.starts
        coordinator.voice.start(bookUuid = bookUuid, sheetId = sheetId, target = AskVoiceSession.Target.COMPOSE, existingText = "", pausing = null, onTranscript = onText)
        eventually("$what: the capture to open (${coordinator.voice.phase})") { capture.starts == turnsBefore + 1 }
        capture.emit(AskVoiceEvent.Ready)
        capture.emit(AskVoiceEvent.Transcript("What did Alice", "follow"))
        eventually("$what: the turn to be listening") {
            coordinator.voice.phase == AskVoiceSession.Phase.Listening && coordinator.voice.volatileText == "follow"
        }
    }

    private suspend fun eventually(what: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + 5_000_000_000
        while (!condition() && System.nanoTime() < deadline) kotlinx.coroutines.delay(5)
        assertTrue("timed out waiting for $what", condition())
    }

    @Test
    fun `asking, following up, discarding, closing the sheet and low memory each end the voice turn`() {
        val voice = VoiceHarness()
        voice.harness.use { harness ->
            harness.run {
                val session = coordinator.voice
                val sheetId = UUID.randomUUID()
                assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt))

                // A question asked: the turn for that book is over, and the field is not written back to.
                var text = "untouched"
                listen("a question", voice.capture, sheetId) { text = it }
                assertEquals("What did Alice follow", text)
                text = "sent"
                // Another book's question leaves this book's turn alone.
                coordinator.ask("What did Alice follow?", source("another-book"), boundary(), AskAnswerer.OPENAI)!!.task?.join()
                assertEquals(AskVoiceSession.Phase.Listening, session.phase)
                val first = coordinator.ask("What did Alice follow?", source(), boundary(), AskAnswerer.OPENAI)!!
                assertEquals(AskVoiceSession.Phase.Idle, session.phase)
                assertEquals("sent", text)
                first.task?.join()

                // A follow-up.
                listen("a follow-up", voice.capture, sheetId)
                val second = coordinator.followUp("What happened next?", "alice-uuid")!!
                assertEquals(AskVoiceSession.Phase.Idle, session.phase)
                second.task?.join()

                // Ask another, which discards the conversation.
                listen("a discard", voice.capture, sheetId)
                coordinator.discard("alice-uuid")
                assertEquals(AskVoiceSession.Phase.Idle, session.phase)

                // Low memory stops listening, keeping what was heard.
                var kept = ""
                listen("low memory", voice.capture, sheetId) { kept = it }
                coordinator.handleMemoryPressure()
                assertEquals(AskVoiceSession.Phase.Finishing, session.phase)
                eventually("the stopped turn to end") { session.phase == AskVoiceSession.Phase.Idle }
                assertEquals("What did Alice follow", kept)

                // The app going to the background.
                listen("the background", voice.capture, sheetId)
                coordinator.appDidEnterBackground()
                assertEquals(AskVoiceSession.Phase.Idle, session.phase)
                coordinator.appDidBecomeActive()

                // The sheet closing — its own, not another's.
                listen("the sheet closing", voice.capture, sheetId)
                coordinator.sheetDismissed("alice-uuid", UUID.randomUUID())
                assertEquals("another sheet closing ended this one's turn", AskVoiceSession.Phase.Listening, session.phase)
                coordinator.sheetDismissed("alice-uuid", sheetId)
                assertEquals(AskVoiceSession.Phase.Idle, session.phase)
                assertNull(session.ownerBookUuid)
            }
        }
    }

    @Test
    fun `the names a turn is given are the reader's so far, and the series' when one is asked`() = AskHarness().use { harness ->
        harness.run {
            val source = source()
            coordinator.prepare(source)
            coordinator.warmUp(source.bookUuid)?.join()
            val early = coordinator.voiceVocabulary(source, boundary(spine = 2))
            assertTrue("${early.hints}", "Alice" in early.hints)
            assertTrue(early.allReadNames.containsAll(early.hints))
            // Nobody the reader has not met yet is a hint, or a chip.
            val whole = coordinator.voiceVocabulary(source, boundary(spine = 12))
            val later = whole.allReadNames - early.allReadNames.toSet()
            assertTrue("the fixture names nobody after Chapter I", later.isNotEmpty())
            assertTrue(later.none { it in early.hints })
        }
    }
}
