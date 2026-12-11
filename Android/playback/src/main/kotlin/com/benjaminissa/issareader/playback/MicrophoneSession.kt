package com.benjaminissa.issareader.playback

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.lang.ref.WeakReference
import kotlin.coroutines.CoroutineContext

/**
 * Takes the microphone's turn at the audio route for Ask by voice, and holds
 * the narration it paused to do so until it is told what to do with it.
 *
 * Swift's `MicrophoneSession`, which switches `AVAudioSession` between
 * `.record` and `.playback`. Android has no category to switch: the turn is a
 * transient audio focus request ([SessionDriver]), which silences whatever
 * else is playing for as long as it is held and hands the route back when it
 * is given up. Every switch runs off the main thread, strictly in the order it
 * was asked for, so a restore never overtakes the activation before it.
 *
 * Main-thread only, as the Swift class is `@MainActor`: every member is
 * called on [scope]'s dispatcher.
 *
 * @param scope the main thread's, for the work that outlives a caller.
 * @param sessionContext where the driver's switches run.
 */
class MicrophoneSession(
    private val driver: SessionDriver,
    private val scope: CoroutineScope,
    private val sessionContext: CoroutineContext = Dispatchers.Default,
) {
    /** The system's side of a capture: Swift's `activateRecord` and `restorePlayback`. */
    interface SessionDriver {
        /** Takes the route for the microphone. Throws when the system will not give it. */
        fun activateRecord()

        /**
         * Gives the route back.
         *
         * @param deactivate whether nothing of this app's is about to play:
         *   false when the narration this session paused is resumed next.
         */
        fun restorePlayback(deactivate: Boolean)
    }

    /**
     * The capture that holds the route, or is on its way to: set before the
     * switch is asked for and cleared by whatever ends it, so a stale switch
     * that lands late can tell it has been superseded.
     */
    private var activeToken: Any? = null

    /** The narration this session paused, and so owes a resume. */
    private var heldPlayer: WeakReference<AudioPlayer>? = null

    /** The chain that keeps a restore from overtaking the activation before it. */
    private var lastSessionWork: Job? = null

    /**
     * Pauses narration that is playing (holding it until
     * [releasePlaybackHold]) and takes the route for the microphone, off the
     * main thread.
     */
    suspend fun beginCapture(pausing: AudioPlayer?) {
        if (pausing != null && pausing.isPlaying) {
            heldPlayer = WeakReference(pausing)
            pausing.pause(AudioPlayer.StopReason.VOICE_INPUT)
        }

        val token = Any()
        activeToken = token
        val previous = lastSessionWork
        // On the session's own scope, so a caller that is cancelled does not
        // take the switch with it: the restore queued behind it still has to
        // find the route in the state the activation left it.
        val work: Deferred<Throwable?> = scope.async(sessionContext) {
            previous?.join()
            try {
                driver.activateRecord()
                null
            } catch (error: Exception) {
                error
            }
        }
        lastSessionWork = work

        val failure = withContext(NonCancellable) { work.await() }
        if (!currentCoroutineContext().isActive || activeToken !== token) {
            // Only restored here if [stopCapture] has not already superseded
            // the token: a stale capture must never queue a restore after a
            // newer [beginCapture].
            if (activeToken === token) {
                activeToken = null
                if (failure == null) enqueueRestore(deactivate = true)
            }
            throw CancellationException("the capture was superseded")
        }

        if (failure != null) {
            activeToken = null
            IssaLog.info("mic session record activation failed", mapOf("error" to failure.javaClass.simpleName))
            throw failure
        }
    }

    /**
     * Gives the route back without resuming the held narration: the reader is
     * still reading over, or editing, what was heard.
     */
    fun stopCapture(deactivate: Boolean = true) {
        if (activeToken == null) return
        activeToken = null
        enqueueRestore(deactivate)
    }

    /**
     * Lets go of the narration held for Ask by voice, starting it again when
     * [resuming] — strictly after the route has been given back, so playback
     * never races the microphone's turn.
     */
    fun releasePlaybackHold(resuming: Boolean) {
        val player = if (resuming) heldPlayer?.get() else null
        heldPlayer = null
        stopCapture(deactivate = player == null)

        if (player == null) return
        val pending = lastSessionWork
        scope.launch {
            pending?.join()
            if (activeToken != null || player.isPlaying) return@launch
            player.play(AudioPlayer.StartReason.ASK_ENDED)
        }
    }

    private fun enqueueRestore(deactivate: Boolean) {
        val previous = lastSessionWork
        lastSessionWork = scope.launch(sessionContext) {
            previous?.join()
            try {
                driver.restorePlayback(deactivate)
            } catch (error: Exception) {
                IssaLog.info("mic session playback restore failed", mapOf("error" to error.javaClass.simpleName))
            }
        }
    }
}
