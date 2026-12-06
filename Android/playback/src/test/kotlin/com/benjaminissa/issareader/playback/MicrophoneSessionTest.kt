package com.benjaminissa.issareader.playback

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.IOException
import java.util.Collections
import java.util.concurrent.Executors

/**
 * The microphone's turn at the audio route, and the narration it holds:
 * Swift's `MicrophoneSessionTests`.
 *
 * On a thread of the test's own standing for the main one, with the driver's
 * switches on real background threads, as the app runs them: what is under
 * test is the order they land in.
 */
class MicrophoneSessionTest {
    private class MockDriver : MicrophoneSession.SessionDriver {
        val events: MutableList<String> = Collections.synchronizedList(ArrayList())

        @Volatile var failActivate = false

        @Volatile var activateDelayMs = 0L

        override fun activateRecord() {
            if (activateDelayMs > 0) Thread.sleep(activateDelayMs)
            events += "activate"
            if (failActivate) throw IOException("test")
        }

        override fun restorePlayback(deactivate: Boolean) {
            events += if (deactivate) "restore:deactivate" else "restore:keepActive"
        }
    }

    /** Runs [body] on one thread, the session's main, with a scope on it for the session. */
    private fun mainTest(body: suspend (CoroutineScope) -> Unit) {
        val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
        val scope = CoroutineScope(SupervisorJob() + main)
        try {
            runBlocking(main) { withTimeout(30_000) { body(scope) } }
        } finally {
            scope.cancel()
            main.close()
        }
    }

    /** Waits, for a bounded time, for the driver's switches to have landed as [expected]. */
    private suspend fun MockDriver.settlesAs(vararg expected: String) {
        val deadline = System.nanoTime() + 5_000_000_000
        while (events.toList() != expected.toList() && System.nanoTime() < deadline) delay(5)
        // And nothing more follows.
        delay(50)
        assertEquals(expected.toList(), events.toList())
    }

    @Test
    fun `beginCapture and stopCapture serialize activate before restore`() = mainTest { scope ->
        val driver = MockDriver()
        val session = MicrophoneSession(driver, scope)
        session.beginCapture(pausing = null)
        session.stopCapture()
        driver.settlesAs("activate", "restore:deactivate")
    }

    @Test
    fun `failed activation leaves session idle without spuriously restoring`() = mainTest { scope ->
        val driver = MockDriver()
        driver.failActivate = true
        val session = MicrophoneSession(driver, scope)
        try {
            session.beginCapture(pausing = null)
            fail("expected error")
        } catch (_: IOException) {
        }
        session.stopCapture()
        driver.settlesAs("activate")
    }

    @Test
    fun `cancelling an in-flight capture and immediately starting another never runs a stale restore`() = mainTest { scope ->
        val driver = MockDriver()
        driver.activateDelayMs = 20
        val session = MicrophoneSession(driver, scope)
        val first = scope.launch { runCatching { session.beginCapture(pausing = null) } }
        yield()
        first.cancel()
        session.stopCapture()
        session.beginCapture(pausing = null)
        first.join()
        driver.settlesAs("activate", "restore:deactivate", "activate")
        session.stopCapture()
        driver.settlesAs("activate", "restore:deactivate", "activate", "restore:deactivate")
    }

    @Test
    fun `a voice hold pauses narration as the voice's own stop, and resumes it only when released to`() = mainTest { scope ->
        val backend = ScriptedBackend()
        val player = scriptedPlayer(backend)
        assertEquals(AudioPlayer.LoadOutcome.LOADED, player.load(AudioLocation.LocalFile(Silence.file), "silence.wav"))
        player.play()
        assertNull(player.lastStopReason)
        val session = MicrophoneSession(MockDriver(), scope)

        session.beginCapture(pausing = player)
        assertFalse(player.isPlaying)
        assertEquals(AudioPlayer.StopReason.VOICE_INPUT, player.lastStopReason)

        // A stop that finds the book already paused is not why it stopped.
        backend.interruptionBegan()
        assertEquals(AudioPlayer.StopReason.VOICE_INPUT, player.lastStopReason)
        backend.interruptionEnded(shouldResume = true)
        assertFalse("the microphone's own turn ending resumed a book it had only held", player.isPlaying)

        // Released without a resume, as when the reader leaves for a cited
        // page: still paused, and still by the voice.
        session.releasePlaybackHold(resuming = false)
        delay(50)
        assertFalse(player.isPlaying)
        assertEquals(AudioPlayer.StopReason.VOICE_INPUT, player.lastStopReason)

        // Nothing is held any more, so a second release resumes nothing.
        session.releasePlaybackHold(resuming = true)
        delay(50)
        assertFalse(player.isPlaying)

        // Held again and released to resume: playing, with no stop to remember.
        player.play()
        assertNull(player.lastStopReason)
        session.beginCapture(pausing = player)
        assertEquals(AudioPlayer.StopReason.VOICE_INPUT, player.lastStopReason)
        session.releasePlaybackHold(resuming = true)
        val deadline = System.nanoTime() + 5_000_000_000
        while (!player.isPlaying && System.nanoTime() < deadline) delay(5)
        assertTrue(player.isPlaying)
        assertNull(player.lastStopReason)

        // And an unloaded player has no stop to speak of.
        player.pause()
        assertEquals(AudioPlayer.StopReason.REQUESTED, player.lastStopReason)
        player.unload()
        assertNull(player.lastStopReason)
    }

    // Android's own: the stops the player can tell apart each say which they were.

    @Test
    fun `each stop of a playing book says why, and a start forgets it`() = mainTest { _ ->
        val backend = ScriptedBackend()
        val player = scriptedPlayer(backend)
        player.load(AudioLocation.LocalFile(Silence.file), "silence.wav")

        player.play()
        backend.interruptionBegan()
        assertEquals(AudioPlayer.StopReason.INTERRUPTION, player.lastStopReason)
        backend.interruptionEnded(shouldResume = true)
        assertTrue(player.isPlaying)
        assertNull("a book playing again has no stop to remember", player.lastStopReason)

        backend.routeLost()
        assertEquals(AudioPlayer.StopReason.ROUTE_LOSS, player.lastStopReason)

        player.play()
        player.endSession()
        assertEquals(AudioPlayer.StopReason.SESSION_ENDED, player.lastStopReason)

        // The reader's pause of a book already stopped changes nothing.
        player.pause()
        assertEquals(AudioPlayer.StopReason.SESSION_ENDED, player.lastStopReason)
    }
}
