package com.benjaminissa.issareader.app.ask

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.ask.AskVoiceAlternative
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.MicrophoneSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.takeWhile
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.Locale
import java.util.UUID
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/**
 * The one voice turn of the app, owned by [AskCoordinator]: Swift's
 * `AskVoiceSession`.
 *
 * What the reader says goes straight into the Ask field — a new question or a
 * follow-up — and is never sent by itself. Owned by one book's sheet at a
 * time, named by `(ownerBookUuid, ownerSheetId)`, so a sheet that is not the
 * owner can neither see the turn nor end it.
 *
 * Observable (Compose snapshot state) and main-thread only, as the Swift
 * class is `@Observable @MainActor`: every member is called on [scope]'s
 * dispatcher.
 *
 * @param capture the recogniser, behind the seam a test scripts.
 * @param scope the main thread's, for the turn's own work and its watchdogs.
 * @param nanoTime a clock that only goes forward.
 */
class AskVoiceSession(
    private val capture: AskVoiceCapturing,
    private val microphone: MicrophoneSession,
    private val scope: CoroutineScope,
    private val timings: Timings = Timings(),
    private val nanoTime: () -> Long = System::nanoTime,
) {
    enum class Target { COMPOSE, FOLLOW_UP }

    sealed interface Phase {
        data object Idle : Phase
        data object Preparing : Phase
        data object Downloading : Phase
        data object Listening : Phase
        data object Finishing : Phase
        data class Notice(val text: String) : Phase
        data class Unavailable(val failure: AskVoiceFailure) : Phase

        val isActive: Boolean
            get() = when (this) {
                Preparing, Downloading, Listening, Finishing -> true
                Idle, is Notice, is Unavailable -> false
            }
    }

    data class Timings(
        val trailingSilence: Duration = 2_200.milliseconds,
        val initialSilence: Duration = 6.seconds,
        val maxDuration: Duration = 60.seconds,
        val finishingTimeout: Duration = 4.seconds,
    )

    /**
     * Whether Ask by voice is offered on this phone at all: only where the
     * system has a recogniser that works on the device. Android's own
     * question — where there is none, no microphone is drawn anywhere and
     * nothing is said about it.
     */
    val isAvailable: Boolean get() = capture.isAvailable

    var phase: Phase by mutableStateOf(Phase.Idle)
        private set
    var target: Target by mutableStateOf(Target.COMPOSE)
        private set
    var ownerBookUuid: String? by mutableStateOf(null)
        private set
    var ownerSheetId: UUID? by mutableStateOf(null)
        private set
    var finalizedText: String by mutableStateOf("")
        private set
    var volatileText: String by mutableStateOf("")
        private set
    var level: Float by mutableFloatStateOf(0f)
        private set

    /** Bumped each time the microphone opens, for the sheet to answer with a tap of the motor. */
    var micReadyPulse: Int by mutableIntStateOf(0)
        private set
    var pendingLaunchBookUuid: String? by mutableStateOf(null)
        private set

    /**
     * A dictation that finished with something heard: the transcript it left
     * in the field, the recogniser's alternatives for its segments, and what
     * the field held before it. Kept while that transcript is the last thing
     * dictated, so that a correction is offered, and dictating again replaces
     * it, only for as long as the reader has not touched it.
     */
    private class CompletedDictation(
        val transcript: String,
        val segments: List<AskVoiceAlternative.Segment>,
        val basePrefix: String,
    )

    private var basePrefix = ""
    private var cancelRestoreText = ""

    /** The recogniser's alternatives for the segments heard so far in this turn. */
    private val heardSegments = ArrayList<AskVoiceAlternative.Segment>()
    private var lastDictation: CompletedDictation? by mutableStateOf(null)

    /** What [stop] with a `sending` asked for, until the turn ends one way or another. */
    private var sendWhenHeard: (() -> Unit)? = null

    private var activeStream: AskVoiceStream? = null
    private var startupTask: Job? = null
    private var consumeTask: Job? = null
    private var silenceTask: Job? = null
    private var maxDurationTask: Job? = null
    private var finishingTask: Job? = null
    private var lastLevelRearm: Long? = null
    private var onTranscriptChange: ((String) -> Unit)? = null

    /** Names the turn in hand: anything that lands late for another turn finds a different one. */
    private var sessionToken = Any()

    val combinedText: String
        get() = AskVoiceText.join(basePrefix, AskVoiceText.join(finalizedText, volatileText))

    val stableText: String get() = AskVoiceText.join(basePrefix, finalizedText)

    fun isListening(target: Target, bookUuid: String? = null, sheetId: UUID? = null): Boolean {
        if (!phase.isActive || this.target != target) return false
        return matchesOwner(bookUuid, sheetId)
    }

    fun showsBanner(target: Target, bookUuid: String? = null, sheetId: UUID? = null): Boolean {
        if (this.target != target) return false
        return when (phase) {
            is Phase.Notice, is Phase.Unavailable -> matchesOwner(bookUuid, sheetId)
            else -> false
        }
    }

    /**
     * The recogniser's alternatives for the last dictation's segments, only
     * while [text] is still that dictation's transcript, untouched, for this
     * book and field.
     */
    fun alternativeSegments(text: String, bookUuid: String, target: Target): List<AskVoiceAlternative.Segment> {
        val last = lastDictation ?: return emptyList()
        if (ownerBookUuid != bookUuid || this.target != target || text.trim() != last.transcript) return emptyList()
        return last.segments
    }

    fun requestLaunch(bookUuid: String) {
        pendingLaunchBookUuid = bookUuid
    }

    fun consumePendingLaunch(bookUuid: String): Boolean {
        if (pendingLaunchBookUuid != bookUuid) return false
        pendingLaunchBookUuid = null
        return true
    }

    /**
     * @param hintsProvider the names to bias the recogniser towards, read as
     *   the turn starts.
     * @param pausing the book's narration, held paused while the reader speaks.
     * @param onTranscript the field's text, each time what was heard changes it.
     */
    fun start(
        bookUuid: String,
        sheetId: UUID,
        target: Target,
        existingText: String,
        locale: Locale = Locale.getDefault(),
        hintsProvider: (suspend () -> List<String>)? = null,
        pausing: AudioPlayer?,
        onTranscript: (String) -> Unit,
    ) {
        val switchingOwner = ownerBookUuid != null && !matchesOwner(bookUuid, sheetId)
        if (phase.isActive) cancel(restoreText = false)
        if (switchingOwner) microphone.releasePlaybackHold(resuming = false)

        val trimmedExisting = existingText.trim()
        // Dictating again over a transcript the reader has not touched
        // replaces it, back to what the field held before.
        val replaced = lastDictation?.takeIf {
            ownerBookUuid == bookUuid && this.target == target && trimmedExisting == it.transcript
        }

        val token = Any()
        sessionToken = token
        ownerBookUuid = bookUuid
        ownerSheetId = sheetId
        this.target = target
        cancelRestoreText = trimmedExisting
        basePrefix = replaced?.basePrefix ?: trimmedExisting
        finalizedText = ""
        volatileText = ""
        heardSegments.clear()
        lastDictation = null
        lastLevelRearm = null
        level = 0f
        onTranscriptChange = onTranscript
        phase = Phase.Preparing

        startupTask = scope.launch {
            if (!capture.hasRecordPermission) {
                val granted = capture.requestPermission()
                if (!isActive || sessionToken !== token) return@launch
                if (!granted) {
                    onTranscriptChange = null
                    phase = Phase.Unavailable(AskVoiceFailure.MICROPHONE_PERMISSION_DENIED)
                    return@launch
                }
            }
            try {
                microphone.beginCapture(pausing)
            } catch (error: Exception) {
                if (!isActive || sessionToken !== token) return@launch
                onTranscriptChange = null
                phase = Phase.Unavailable(AskVoiceFailure.AUDIO_UNAVAILABLE)
                return@launch
            }
            if (sessionToken !== token) return@launch

            val stream = capture.start(locale, hintsProvider)
            activeStream = stream
            consumeTask = scope.launch {
                stream.events.takeWhile { sessionToken === token }.collect { handle(it, token) }
                if (sessionToken !== token) return@launch
                finishCleanup(token)
            }
        }
    }

    fun stop() {
        when (phase) {
            Phase.Preparing, Phase.Downloading -> cancel(restoreText = true)
            Phase.Listening -> {
                cancelWatchdogs()
                val token = sessionToken
                phase = Phase.Finishing
                armFinishingWatchdog(token)
                val stream = activeStream
                scope.launch { stream?.stop?.invoke() }
            }
            Phase.Idle, Phase.Finishing, is Phase.Notice, is Phase.Unavailable -> Unit
        }
    }

    /**
     * Stops listening and, if the turn ends with something heard, calls
     * [sending] once the transcript is in the field.
     *
     * The one way a voice turn sends. A turn that is cancelled, fails, hears
     * nothing, or was still warming up never calls it, so nothing but a
     * finished dictation can leave the field by itself.
     */
    fun stop(sending: () -> Unit) {
        if (phase == Phase.Listening || phase == Phase.Finishing) sendWhenHeard = sending
        stop()
    }

    fun cancel(bookUuid: String? = null, sheetId: UUID? = null, restoreText: Boolean = true) {
        if (bookUuid != null || sheetId != null) {
            if (!matchesOwner(bookUuid, sheetId)) return
        }
        sessionToken = Any()
        startupTask?.cancel()
        startupTask = null
        consumeTask?.cancel()
        consumeTask = null
        tearDownCapture()?.let { stream -> scope.launch { stream.cancel() } }
        sendWhenHeard = null
        val restored = cancelRestoreText
        val callback = onTranscriptChange
        finalizedText = ""
        volatileText = ""
        if (restoreText) lastDictation = null
        onTranscriptChange = null
        phase = Phase.Idle
        if (restoreText) callback?.invoke(restored)
    }

    fun sheetClosed(bookUuid: String? = null, sheetId: UUID? = null, resumingPlayback: Boolean) {
        if (bookUuid != null) {
            if (pendingLaunchBookUuid == bookUuid) pendingLaunchBookUuid = null
            if (ownerBookUuid != null && !matchesOwner(bookUuid, sheetId)) return
        } else {
            pendingLaunchBookUuid = null
        }
        cancel(restoreText = false)
        lastDictation = null
        microphone.releasePlaybackHold(resumingPlayback)
        ownerBookUuid = null
        ownerSheetId = null
    }

    fun clearNotice(bookUuid: String? = null, sheetId: UUID? = null) {
        if (bookUuid != null || sheetId != null) {
            if (!matchesOwner(bookUuid, sheetId)) return
        }
        if (phase is Phase.Notice || phase is Phase.Unavailable) phase = Phase.Idle
    }

    // Event handling

    private fun handle(event: AskVoiceEvent, token: Any) {
        if (sessionToken !== token) return
        when (event) {
            AskVoiceEvent.Downloading -> phase = Phase.Downloading
            AskVoiceEvent.Ready -> {
                micReadyPulse += 1
                phase = Phase.Listening
                armSilenceWatchdog(token)
                maxDurationTask?.cancel()
                maxDurationTask = stopListening(timings.maxDuration, token)
            }
            is AskVoiceEvent.Transcript -> {
                finalizedText = event.finalized
                volatileText = event.volatile
                event.segmentAlternatives?.let { segment ->
                    val index = heardSegments.indexOfFirst { it.text == segment.text }
                    if (index >= 0) heardSegments[index] = segment else heardSegments.add(segment)
                }
                onTranscriptChange?.invoke(combinedText)
                if (phase == Phase.Listening) armSilenceWatchdog(token)
            }
            is AskVoiceEvent.Level -> {
                level = event.level
                if (phase == Phase.Listening && event.level >= 0.25f && hasHeardSpeech) {
                    val now = nanoTime()
                    val last = lastLevelRearm
                    if (last == null || now - last >= LEVEL_REARM_NANOS) {
                        lastLevelRearm = now
                        armSilenceWatchdog(token)
                    }
                }
            }
            is AskVoiceEvent.Failed -> {
                tearDownCapture()
                sendWhenHeard = null
                onTranscriptChange = null
                phase = Phase.Unavailable(event.failure)
            }
        }
    }

    private val hasHeardSpeech: Boolean get() = finalizedText.isNotBlank() || volatileText.isNotBlank()

    /**
     * Stops the microphone and everything timing it, and hands back the
     * stream that was feeding it, for a caller that has to cancel it.
     */
    private fun tearDownCapture(): AskVoiceStream? {
        cancelWatchdogs()
        val stream = activeStream
        activeStream = null
        stream?.stopEngineSync?.invoke()
        microphone.stopCapture()
        level = 0f
        return stream
    }

    /**
     * The turn's stream has ended: what was heard stays in the field, or the
     * reader is told nothing was.
     */
    private fun finishCleanup(token: Any) {
        if (sessionToken !== token || !phase.isActive) return
        tearDownCapture()
        val send = sendWhenHeard
        sendWhenHeard = null
        val callback = onTranscriptChange
        onTranscriptChange = null
        if (!hasHeardSpeech) {
            lastDictation = null
            phase = Phase.Notice(AskAICopy.VOICE_DIDNT_CATCH_THAT)
            return
        }
        val finalCombined = combinedText
        finalizedText = AskVoiceText.join(finalizedText, volatileText)
        volatileText = ""
        lastDictation = CompletedDictation(
            transcript = finalCombined.trim(),
            segments = heardSegments.toList(),
            basePrefix = basePrefix,
        )
        callback?.invoke(finalCombined)
        phase = Phase.Idle
        // Last, with everything settled: sending asks the coordinator, which
        // cancels whatever voice turn the book still has.
        send?.invoke()
    }

    private fun matchesOwner(bookUuid: String?, sheetId: UUID?): Boolean {
        val ownerSheet = ownerSheetId
        if (sheetId != null && ownerSheet != null) return sheetId == ownerSheet
        val ownerBook = ownerBookUuid
        if (!bookUuid.isNullOrEmpty() && !ownerBook.isNullOrEmpty()) return bookUuid == ownerBook
        return true
    }

    /**
     * Stops the turn after the reader goes quiet: sooner once something has
     * been heard, later while nothing has.
     */
    private fun armSilenceWatchdog(token: Any) {
        silenceTask?.cancel()
        silenceTask = stopListening(if (hasHeardSpeech) timings.trailingSilence else timings.initialSilence, token)
    }

    /** Stops the turn if it is still listening when [after] is up. */
    private fun stopListening(after: Duration, token: Any): Job = scope.launch {
        delay(after)
        if (!isActive || sessionToken !== token || phase != Phase.Listening) return@launch
        stop()
    }

    private fun armFinishingWatchdog(token: Any) {
        finishingTask?.cancel()
        val timeout = timings.finishingTimeout
        finishingTask = scope.launch {
            delay(timeout)
            if (!isActive || sessionToken !== token || phase != Phase.Finishing) return@launch
            val hung = activeStream
            consumeTask?.cancel()
            consumeTask = null
            // This watchdog is one of the timers the clean-up cancels: let go
            // of first, so the clean-up does not cut its own work short.
            finishingTask = null
            finishCleanup(token)
            sessionToken = Any()
            if (hung != null) scope.launch { hung.cancel() }
        }
    }

    private fun cancelWatchdogs() {
        silenceTask?.cancel()
        silenceTask = null
        maxDurationTask?.cancel()
        maxDurationTask = null
        finishingTask?.cancel()
        finishingTask = null
    }

    private companion object {
        /** How often a loud microphone may push the silence timer back: twice a second. */
        const val LEVEL_REARM_NANOS = 500_000_000L
    }
}
