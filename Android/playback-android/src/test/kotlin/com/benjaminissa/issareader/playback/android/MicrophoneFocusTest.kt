package com.benjaminissa.issareader.playback.android

import android.content.Context
import android.media.AudioManager
import androidx.media3.test.utils.FakeClock
import com.benjaminissa.issareader.playback.AudioLocation
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.MicrophoneSession
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import java.io.File
import java.io.IOException
import java.nio.file.Files

// Android's own: Swift's driver switches an `AVAudioSession` category, which
// nothing off a device can stage. Audio focus can be, so the microphone's
// turn is held here against the system's own bookkeeping, and against the
// narration's request in the real engine.

/** The microphone's turn at the audio route, as the system sees it. */
@RunWith(RobolectricTestRunner::class)
class MicrophoneFocusTest {
    private lateinit var context: Context
    private lateinit var directory: File
    private val clock = FakeClock(/* isAutoAdvancing = */ true)
    private val made = ArrayList<AudioPlayer>()

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        directory = Files.createTempDirectory("issa-mic-focus").toFile()
    }

    @After
    fun tearDown() {
        made.forEach { it.release() }
        directory.deleteRecursively()
    }

    private val shadow get() = shadowOf(context.getSystemService(AudioManager::class.java))

    @Test
    fun `the turn is a transient, exclusive request, given up when it ends`() {
        val focus = MicrophoneFocus(context)
        assertNull("nothing is asked for until the reader speaks", shadow.lastAudioFocusRequest)

        focus.activateRecord()
        val request = checkNotNull(shadow.lastAudioFocusRequest) { "the microphone took no focus" }
        assertEquals(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE, request.durationHint)
        assertNull(shadow.lastAbandonedAudioFocusRequest)

        focus.restorePlayback(deactivate = true)
        assertNotNull("the request leaked", shadow.lastAbandonedAudioFocusRequest)
    }

    @Test
    fun `a refused request is a capture that cannot start, and leaves nothing to give up`() {
        val focus = MicrophoneFocus(context)
        shadow.setNextFocusRequestResponse(AudioManager.AUDIOFOCUS_REQUEST_FAILED)
        try {
            focus.activateRecord()
            fail("a refused request was taken for a granted one")
        } catch (_: IOException) {
        }
        focus.restorePlayback(deactivate = true)
        assertNull("a request never granted was abandoned", shadow.lastAbandonedAudioFocusRequest)
    }

    /**
     * The narration's own request hears the microphone's as an interruption
     * that begins and ends. The book was paused for the voice first, so the
     * interruption's end resumes nothing, and the book is still the one the
     * voice stopped; it plays again only when the hold is released to.
     */
    @Test
    fun `the microphone's turn interrupts the narration it paused without resuming it`() {
        val backend = ExoMediaBackend(context, OkHttpClient(), clock = clock)
        val player = AudioPlayer(backend).also { made.add(it) }
        val session = MicrophoneSession(MicrophoneFocus(context), mainScope(), sessionContext = MainLooper)
        onMain(clock) { player.load(AudioLocation.LocalFile(wav(File(directory, "silence.wav"), 30.0)), "silence.wav") }
        onMain(clock) { player.play() }
        val narration = checkNotNull(shadow.lastAudioFocusRequest) { "playing took no focus" }
        assertEquals(AudioManager.AUDIOFOCUS_GAIN, narration.durationHint)

        onMain(clock) { session.beginCapture(pausing = player) }
        assertFalse(player.isPlaying)
        assertEquals(AudioPlayer.StopReason.VOICE_INPUT, player.lastStopReason)
        assertEquals(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE, shadow.lastAudioFocusRequest?.durationHint)

        // What the system tells the narration's request while the microphone has the route, and after.
        var interruptions = 0
        player.onInterruption = { interruptions += 1 }
        narration.listener.onAudioFocusChange(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT)
        runUntil(clock) { interruptions == 1 }
        assertEquals(AudioPlayer.StopReason.VOICE_INPUT, player.lastStopReason)
        narration.listener.onAudioFocusChange(AudioManager.AUDIOFOCUS_GAIN)
        runUntil(clock) { interruptions == 2 }
        assertFalse("the end of the microphone's turn started the book by itself", player.isPlaying)
        assertEquals(AudioPlayer.StopReason.VOICE_INPUT, player.lastStopReason)

        onMain(clock) { session.releasePlaybackHold(resuming = true) }
        runUntil(clock) { player.isPlaying }
        assertNull(player.lastStopReason)
        assertNotNull("the microphone's request was never given up", shadow.lastAbandonedAudioFocusRequest)
        assertTrue(backend.exoPlayer.playWhenReady)
    }
}
