package com.benjaminissa.issareader.playback.android

import android.content.Context
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.audio.AudioFocusRequestCompat
import androidx.media3.common.audio.AudioManagerCompat
import androidx.media3.common.util.UnstableApi
import com.benjaminissa.issareader.playback.MicrophoneSession
import java.io.IOException

/**
 * The microphone's turn at the audio route, for Ask by voice: Swift's
 * `MicrophoneSession.SystemDriver`, which puts `AVAudioSession` into `.record`.
 *
 * Android's counterpart is a request for audio focus that is transient and
 * exclusive — the kind the platform names for speech recognition — so nothing
 * else on the phone plays while the reader is speaking, this app's narration
 * included, and whatever was playing is told it may carry on the moment the
 * request is given up. [ExoMediaBackend] holds the narration's own request and
 * hears this one as an interruption that begins and ends; the narration was
 * paused by [MicrophoneSession] first, so the interruption finds nothing to
 * resume, and it is the session that starts the book again.
 *
 * What the focus changes to while it is held is not listened to. The system's
 * recogniser may ask for focus of its own as it starts to listen, which
 * arrives here as a loss: stopping the capture for it would stop every
 * capture. A call that really does take the microphone ends the turn through
 * the recogniser, which reports that it could not hear.
 *
 * Giving the request up is one thing on Android, whichever way the turn ends:
 * there is no session to leave active for the narration, which asks for its
 * own focus again when it plays.
 */
@OptIn(UnstableApi::class)
class MicrophoneFocus(context: Context) : MicrophoneSession.SessionDriver {
    private val audioManager: AudioManager = AudioManagerCompat.getAudioManager(context.applicationContext)

    private val request: AudioFocusRequestCompat =
        AudioFocusRequestCompat.Builder(AudioManagerCompat.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_ASSISTANT)
                    .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
                    .build(),
            )
            .setOnAudioFocusChangeListener({ }, Handler(Looper.getMainLooper()))
            .build()

    /** Whether the request is registered with the system. Written on whichever thread the session switches on. */
    @Volatile private var requested = false

    override fun activateRecord() {
        val result = AudioManagerCompat.requestAudioFocus(audioManager, request)
        if (result != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            // A call in progress, or another app that will not yield.
            throw IOException("audio focus for the microphone was refused ($result)")
        }
        requested = true
    }

    override fun restorePlayback(deactivate: Boolean) {
        if (!requested) return
        requested = false
        AudioManagerCompat.abandonAudioFocusRequest(audioManager, request)
    }
}
