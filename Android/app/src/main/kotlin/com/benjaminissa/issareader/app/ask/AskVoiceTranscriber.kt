package com.benjaminissa.issareader.app.ask

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import com.benjaminissa.issareader.ask.AskVoiceAlternative
import com.benjaminissa.issareader.ask.AskVoiceHypotheses
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.Locale
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/** Why a voice turn cannot start, or could not finish. */
enum class AskVoiceFailure {
    MICROPHONE_PERMISSION_DENIED,
    SPEECH_UNSUPPORTED,
    MODEL_DOWNLOAD_FAILED,
    AUDIO_UNAVAILABLE,
    ;

    fun message(noun: String = AskDevice.noun): String = when (this) {
        MICROPHONE_PERMISSION_DENIED -> AskAICopy.voiceMicDenied(noun)
        SPEECH_UNSUPPORTED -> AskAICopy.VOICE_UNSUPPORTED
        MODEL_DOWNLOAD_FAILED -> AskAICopy.VOICE_DOWNLOAD_FAILED
        AUDIO_UNAVAILABLE -> AskAICopy.VOICE_AUDIO_UNAVAILABLE
    }
}

/**
 * What a capture says during one turn. The turn is over when the stream of
 * them ends; there is no event to say so.
 */
sealed interface AskVoiceEvent {
    data object Downloading : AskVoiceEvent

    data object Ready : AskVoiceEvent

    /**
     * @param finalized what the recogniser has settled on.
     * @param volatile what it is still making up its mind about, after that.
     * @param segmentAlternatives a settled stretch, with what else it might have been.
     */
    data class Transcript(
        val finalized: String,
        val volatile: String,
        val segmentAlternatives: AskVoiceAlternative.Segment? = null,
    ) : AskVoiceEvent

    /** The microphone's level, 0 to 1. */
    data class Level(val level: Float) : AskVoiceEvent

    data class Failed(val failure: AskVoiceFailure) : AskVoiceEvent
}

/** One capture turn in flight, and the ways to end it. */
class AskVoiceStream(
    val events: Flow<AskVoiceEvent>,
    /** No more is listened for; what was heard is finished and the stream then ends. */
    val stop: suspend () -> Unit,
    /** Ends at once, with nothing more to follow. */
    val cancel: suspend () -> Unit,
    /** Stops the microphone before the audio route is given back, without waiting for anything. */
    val stopEngineSync: () -> Unit,
)

/**
 * The speech recogniser as [AskVoiceSession] sees it, so the session's rules
 * can be held with no microphone: Swift's `AskVoiceCapturing`.
 */
interface AskVoiceCapturing {
    /**
     * Whether this phone can take a question by voice at all. Android's own:
     * only a recogniser that works on the device will do, and not every phone
     * has one.
     */
    val isAvailable: Boolean

    val hasRecordPermission: Boolean

    suspend fun requestPermission(): Boolean

    fun start(locale: Locale, hintsProvider: (suspend () -> List<String>)?): AskVoiceStream
}

/**
 * Joins pieces of a transcript without doubling a space or putting one before
 * punctuation that stands alone.
 */
object AskVoiceText {
    private const val LEADING_ATTACH_PUNCTUATION = ".,?!;:…)]}”’'"

    fun separator(left: String, right: String): String {
        if (left.isEmpty() || right.isEmpty()) return ""
        return if (right.first() in LEADING_ATTACH_PUNCTUATION) "" else " "
    }

    fun join(left: String, right: String): String {
        val a = left.trim()
        val b = right.trim()
        if (a.isEmpty()) return b
        if (b.isEmpty()) return a
        return a + separator(a, b) + b
    }
}

/**
 * Which language a turn is heard in: the reader's own where the recogniser
 * has it, or can fetch it. Swift asks `DictationTranscriber` for a supported
 * locale equivalent to each of the reader's in turn; the recogniser here
 * hands over its lists and this reads them the same way.
 */
object AskVoiceLanguage {
    /** A language to listen in, and whether its model has to be fetched first. */
    data class Choice(val tag: String, val needsDownload: Boolean)

    /** The reader's languages as tags, the one asked for first, then the phone's own in the reader's order. */
    fun candidates(preferred: Locale, system: List<Locale>): List<String> {
        val tags = ArrayList<String>()
        for (locale in listOf(preferred) + system) {
            val tag = locale.toLanguageTag()
            if (tag != "und" && tag !in tags) tags.add(tag)
        }
        return tags
    }

    /**
     * The first of [candidates] the recogniser can hear: as it is spelled on
     * the phone when it is installed, else as it would be fetched. The same
     * tag before the same language under another region's.
     */
    fun choose(candidates: List<String>, installed: List<String>, downloadable: List<String>): Choice? {
        for (candidate in candidates) {
            match(candidate, installed)?.let { return Choice(it, needsDownload = false) }
            match(candidate, downloadable)?.let { return Choice(it, needsDownload = true) }
        }
        return null
    }

    private fun match(candidate: String, offered: List<String>): String? {
        offered.firstOrNull { it.equals(candidate, ignoreCase = true) }?.let { return it }
        val language = Locale.forLanguageTag(candidate).language
        if (language.isEmpty()) return null
        return offered.firstOrNull { Locale.forLanguageTag(it).language == language }
    }
}

/**
 * The system's question about the microphone, put by whichever screen is
 * showing: a permission can only be asked for from one.
 *
 * The turn asks ([request]) and waits; the Ask sheet sees [isAsking], puts the
 * system's dialog, and hands back the answer ([answered]). A reader who has
 * refused twice is not shown the dialog again by Android, and the answer is
 * then an immediate no — which the sheet says, with the way to Settings.
 *
 * Observable (Compose snapshot state) and main-thread only.
 */
class MicrophonePermission(private val isGranted: () -> Boolean) {
    private var pending: CompletableDeferred<Boolean>? by mutableStateOf(null)

    val granted: Boolean get() = isGranted()

    /** Whether a screen should put the system's question now. */
    val isAsking: Boolean get() = pending != null

    suspend fun request(): Boolean {
        if (isGranted()) return true
        val asked = pending ?: CompletableDeferred<Boolean>().also { pending = it }
        try {
            return asked.await()
        } finally {
            if (pending === asked) pending = null
        }
    }

    /** The system's answer, from the screen that asked. */
    fun answered(granted: Boolean) {
        pending?.complete(granted)
    }

    companion object {
        /** The app's own, read from the system each time it is asked. */
        fun of(context: Context): MicrophonePermission {
            val application = context.applicationContext
            return MicrophonePermission {
                ContextCompat.checkSelfPermission(application, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
            }
        }
    }
}

/**
 * Ask by voice on Android's on-device recogniser: Swift's
 * `AppleSpeechVoiceCapture`, which runs `SpeechAnalyzer` over its own
 * `AVAudioEngine`.
 *
 * What differs, and why:
 *
 * - **The app never holds the audio.** The system's recogniser opens the
 *   microphone itself and hands back words; no buffer of sound reaches this
 *   process, so there is none to keep, write or send.
 * - **Only the recogniser that works on the device** ([OnDeviceSpeech]).
 *   Where a phone has none, [isAvailable] is false and no microphone is
 *   drawn.
 * - **One utterance to a turn.** The recogniser reports the whole of what it
 *   has heard so far as it goes (the field's unsettled tail), and at the end
 *   its readings of all of it, best first. There are no timed segments to
 *   merge, so Swift's `ExactRangeTranscript` has no counterpart, and the
 *   alternatives a chip is offered from are made by lining the readings up
 *   ([AskVoiceHypotheses]).
 * - **The names are waited for, briefly.** Swift starts the microphone and
 *   buffers what it hears while the names are read; here the recogniser has
 *   to be given them as it starts, so it starts when they are in or after
 *   [HINTS_WAIT], whichever is first.
 * - **The recogniser ends a turn itself** when the reader stops speaking;
 *   the session's own timers still hold it to its limits.
 *
 * Main-thread only: [scope] is the main thread's, as the recogniser requires.
 *
 * @param systemLocales the phone's languages in the reader's order, tried
 *   after the one a turn asks for.
 */
class AndroidSpeechVoiceCapture(
    private val speech: OnDeviceSpeech,
    private val permission: MicrophonePermission,
    private val scope: CoroutineScope,
    private val trailingSilence: Duration = AskVoiceSession.Timings().trailingSilence,
    private val systemLocales: () -> List<Locale> = { listOf(Locale.getDefault()) },
) : AskVoiceCapturing {
    override val isAvailable: Boolean get() = speech.isAvailable

    override val hasRecordPermission: Boolean get() = permission.granted

    override suspend fun requestPermission(): Boolean = permission.request()

    override fun start(locale: Locale, hintsProvider: (suspend () -> List<String>)?): AskVoiceStream {
        val turn = Turn(locale, hintsProvider)
        turn.begin()
        return AskVoiceStream(
            events = turn.events.receiveAsFlow(),
            stop = { turn.stop() },
            cancel = { turn.cancel() },
            stopEngineSync = { turn.silence() },
        )
    }

    /** One turn: the language, the names, the listening, and however it ends. */
    private inner class Turn(
        private val locale: Locale,
        private val hintsProvider: (suspend () -> List<String>)?,
    ) : OnDeviceSpeech.Listener {
        val events = Channel<AskVoiceEvent>(Channel.UNLIMITED)

        private var recognizer: OnDeviceSpeech.Recognizer? = null
        private var job: Job? = null
        private var isCancelled = false
        private var isStopped = false
        private var isReady = false

        /** Whether the recogniser has the microphone: from the moment it is told to listen until it says it is done. */
        private var isListening = false

        /** Completed when the recogniser has said its last word about this turn. */
        private val ended = CompletableDeferred<Unit>()

        fun begin() {
            job = scope.launch { run() }
        }

        private suspend fun run() {
            // Asked for at once, beside everything else: the same read gives
            // the sheet the names its chips are matched against.
            val hints: Deferred<List<String>>? = hintsProvider?.let { provider -> scope.async { provider() } }
            try {
                val opened = speech.open()
                if (opened == null) {
                    emit(AskVoiceEvent.Failed(AskVoiceFailure.SPEECH_UNSUPPORTED))
                    return
                }
                recognizer = opened
                val language = language(opened) ?: return
                if (isCancelled || isStopped) return
                val names = try {
                    hints?.let { withTimeoutOrNull(HINTS_WAIT) { it.await() } }
                } catch (error: Exception) {
                    // Names that could not be read are names done without.
                    currentCoroutineContext().ensureActive()
                    null
                } ?: emptyList()
                if (isCancelled || isStopped) return
                isListening = true
                opened.listen(OnDeviceSpeech.Request(language, names, trailingSilence), this)
                ended.await()
            } catch (error: Exception) {
                if (error is CancellationException) throw error
                IssaLog.info("ask voice turn failed", mapOf("kind" to error.javaClass.simpleName))
                emit(
                    AskVoiceEvent.Failed(
                        if (error is SecurityException) AskVoiceFailure.MICROPHONE_PERMISSION_DENIED else AskVoiceFailure.AUDIO_UNAVAILABLE,
                    ),
                )
            } finally {
                if (isCancelled) hints?.cancel()
                silence()
                recognizer?.destroy()
                recognizer = null
                events.close()
            }
        }

        /**
         * The language to listen in, its model fetched first where it has to
         * be — or null, the reader having been told why not.
         */
        private suspend fun language(recognizer: OnDeviceSpeech.Recognizer): String? {
            val candidates = AskVoiceLanguage.candidates(locale, systemLocales())
            val preferred = candidates.firstOrNull() ?: locale.toLanguageTag()
            // What the system cannot say, or says nothing at all about, is
            // left to the recogniser, which refuses a language it has not got.
            val languages = withTimeoutOrNull(LANGUAGES_WAIT) { recognizer.languages(preferred) }
                ?.takeIf { it.installed.isNotEmpty() || it.downloadable.isNotEmpty() }
                ?: return preferred
            val choice = AskVoiceLanguage.choose(candidates, languages.installed, languages.downloadable)
            if (choice == null) {
                emit(AskVoiceEvent.Failed(AskVoiceFailure.SPEECH_UNSUPPORTED))
                return null
            }
            if (!choice.needsDownload) return choice.tag
            emit(AskVoiceEvent.Downloading)
            if (!recognizer.download(choice.tag)) {
                if (!isCancelled) {
                    IssaLog.info("ask voice language model was not installed")
                    emit(AskVoiceEvent.Failed(AskVoiceFailure.MODEL_DOWNLOAD_FAILED))
                }
                return null
            }
            return choice.tag
        }

        fun stop() {
            if (isCancelled || isStopped) return
            isStopped = true
            recognizer?.stopListening()
        }

        fun cancel() {
            if (isCancelled) return
            isCancelled = true
            silence()
            ended.complete(Unit)
            job?.cancel()
            // A turn cancelled before it had begun never reaches the ending
            // of its own, and whoever is reading its events would wait on.
            events.close()
        }

        /** The microphone is let go of now, if the recogniser still has it, whatever it was in the middle of. */
        fun silence() {
            if (!isListening) return
            isListening = false
            recognizer?.cancel()
        }

        private fun emit(event: AskVoiceEvent) {
            if (!isCancelled) events.trySend(event)
        }

        // What the recogniser says

        override fun onReady() {
            if (isReady) return
            isReady = true
            emit(AskVoiceEvent.Ready)
        }

        override fun onPartial(text: String) {
            if (ended.isCompleted) return
            onReady()
            emit(AskVoiceEvent.Transcript(finalized = "", volatile = text.trim()))
        }

        override fun onResults(hypotheses: List<String>) {
            if (ended.isCompleted) return
            val readings = hypotheses.map { it.trim() }.filter { it.isNotEmpty() }
            val best = readings.firstOrNull()
            if (best != null) {
                onReady()
                emit(AskVoiceEvent.Transcript(finalized = best, volatile = "", segmentAlternatives = AskVoiceHypotheses.segments(readings).firstOrNull()))
            }
            isListening = false
            ended.complete(Unit)
        }

        override fun onLevel(rmsDb: Float) {
            if (ended.isCompleted) return
            emit(AskVoiceEvent.Level(normalizedLevel(rmsDb)))
        }

        override fun onError(error: OnDeviceSpeech.Error) {
            if (ended.isCompleted) return
            when (error) {
                // Nothing made out is an ending, not a failure: the session
                // keeps what was heard on the way, or says nothing was.
                OnDeviceSpeech.Error.NOTHING_HEARD -> Unit
                OnDeviceSpeech.Error.LANGUAGE -> emit(AskVoiceEvent.Failed(AskVoiceFailure.SPEECH_UNSUPPORTED))
                OnDeviceSpeech.Error.PERMISSION -> emit(AskVoiceEvent.Failed(AskVoiceFailure.MICROPHONE_PERMISSION_DENIED))
                // A recogniser told to stop before it made anything out may
                // say so as an error of its own; that is an ending too.
                OnDeviceSpeech.Error.OTHER -> if (!isStopped) {
                    IssaLog.info("ask voice recogniser failed")
                    emit(AskVoiceEvent.Failed(AskVoiceFailure.AUDIO_UNAVAILABLE))
                }
            }
            isListening = false
            ended.complete(Unit)
        }
    }

    companion object {
        /** How long a turn waits for the book's names before it listens without them. */
        val HINTS_WAIT: Duration = 400.milliseconds

        /** How long a turn waits to be told which languages are on the phone before it simply listens. */
        val LANGUAGES_WAIT: Duration = 3.seconds

        /**
         * The recogniser's level as the bars draw it, 0 to 1. Android does not
         * say what scale `onRmsChanged` is on; the system's recognisers report
         * about -2 dB in a quiet room to 10 dB for speech close by.
         */
        fun normalizedLevel(rmsDb: Float): Float {
            if (rmsDb.isNaN()) return 0f
            return ((rmsDb + 2f) / 12f).coerceIn(0f, 1f)
        }
    }
}
