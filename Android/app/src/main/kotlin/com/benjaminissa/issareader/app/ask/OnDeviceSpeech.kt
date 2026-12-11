package com.benjaminissa.issareader.app.ask

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.speech.ModelDownloadListener
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.annotation.ChecksSdkIntAtLeast
import androidx.annotation.RequiresApi
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import java.util.concurrent.Executor
import kotlin.coroutines.resume
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/**
 * The system's on-device speech recogniser, as much of it as one voice turn
 * asks: the seam [AndroidSpeechVoiceCapture]'s rules are tested through, and
 * the one place Ask by voice touches `android.speech`.
 *
 * Only ever the recogniser that works on the phone. The system's default
 * recogniser, which may send what it hears to a server, is never created, and
 * nothing here falls back to it.
 *
 * Main-thread only, as `SpeechRecognizer` is.
 */
interface OnDeviceSpeech {
    /**
     * Whether this phone has a recogniser that works on the device. False
     * before Android 12, which has none to ask for.
     */
    val isAvailable: Boolean

    /** A recogniser for one turn, or null where there is none. */
    fun open(): Recognizer?

    interface Recognizer {
        /**
         * The languages the recogniser has on the phone, and those it could
         * fetch — or null when the system cannot say: before Android 13, or
         * when the question itself fails.
         */
        suspend fun languages(language: String): Languages?

        /** Fetches [language]'s model, and says whether it is on the phone now. */
        suspend fun download(language: String): Boolean

        /** Starts listening. Everything heard, and how it ends, goes to [listener]. */
        fun listen(request: Request, listener: Listener)

        /** No more is listened for, and what was heard so far is recognised. */
        fun stopListening()

        /** Stops at once, with nothing more to follow. */
        fun cancel()

        fun destroy()
    }

    /** BCP-47 tags, as the recogniser names its languages. */
    data class Languages(val installed: List<String>, val downloadable: List<String>)

    /**
     * @param hints names to lean towards, where the system takes any (Android 13).
     * @param trailingSilence how long a pause ends the turn, where the recogniser listens to that.
     */
    data class Request(val language: String, val hints: List<String>, val trailingSilence: Duration)

    interface Listener {
        fun onReady()

        /** The whole of what has been heard so far, as it stands. */
        fun onPartial(text: String)

        /** The turn is over: its readings, best first. None when nothing was made out. */
        fun onResults(hypotheses: List<String>)

        /** The microphone's level, in the recogniser's own decibels. */
        fun onLevel(rmsDb: Float)

        fun onError(error: Error)
    }

    enum class Error {
        /** Nothing was said, or nothing was made out. */
        NOTHING_HEARD,

        /** The language is not one the recogniser has, or can use on the device. */
        LANGUAGE,

        /** The app may not use the microphone. */
        PERMISSION,

        /** Anything else: the microphone, the service, another app using it. */
        OTHER,
    }
}

/**
 * [OnDeviceSpeech] over `SpeechRecognizer.createOnDeviceSpeechRecognizer`.
 *
 * Each call newer than Android 11, the oldest this app runs on, is made only
 * where the phone has it:
 *
 * - **Android 12** (31): whether there is an on-device recogniser, and making one.
 * - **Android 13** (33): which languages are on the phone, fetching one, the
 *   names to lean towards, and punctuation.
 * - **Android 14** (34): hearing how a fetch went. On 13 the system says
 *   nothing more after it is asked, so it is asked again until the language
 *   is there or a minute has gone.
 *
 * @param sdk the phone's API level. A seam: a test runs each level's rules on
 *   one Android runtime.
 */
class AndroidOnDeviceSpeech(
    context: Context,
    private val sdk: Int = Build.VERSION.SDK_INT,
) : OnDeviceSpeech {
    private val context = context.applicationContext

    @ChecksSdkIntAtLeast(parameter = 0)
    private fun atLeast(level: Int): Boolean = sdk >= level

    override val isAvailable: Boolean
        get() = atLeast(Build.VERSION_CODES.S) && runCatching { Api31.isAvailable(context) }.getOrDefault(false)

    override fun open(): OnDeviceSpeech.Recognizer? {
        if (!atLeast(Build.VERSION_CODES.S)) return null
        if (!runCatching { Api31.isAvailable(context) }.getOrDefault(false)) return null
        val recognizer = try {
            Api31.create(context)
        } catch (error: Exception) {
            IssaLog.info("ask voice recogniser could not be made", mapOf("kind" to error.javaClass.simpleName))
            return null
        }
        return Platform(recognizer)
    }

    /**
     * What the recogniser is asked for: this language, on the device, with
     * what it has heard so far as it goes and its other readings at the end.
     */
    internal fun intent(request: OnDeviceSpeech.Request): Intent = languageIntent(request.language).apply {
        putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
        putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, MAX_HYPOTHESES)
        val silence = request.trailingSilence.inWholeMilliseconds
        putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, silence)
        putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, silence)
        if (atLeast(Build.VERSION_CODES.TIRAMISU)) {
            putExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING, RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY)
            if (request.hints.isNotEmpty()) {
                putStringArrayListExtra(RecognizerIntent.EXTRA_BIASING_STRINGS, ArrayList(request.hints))
            }
        }
    }

    /** The part every question to the recogniser carries: the language, and that it stays on the phone. */
    private fun languageIntent(language: String): Intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
        putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
        putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
        putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
        putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, context.packageName)
    }

    private inner class Platform(private val recognizer: SpeechRecognizer) : OnDeviceSpeech.Recognizer {
        private val executor: Executor = context.mainExecutor

        override suspend fun languages(language: String): OnDeviceSpeech.Languages? {
            if (!atLeast(Build.VERSION_CODES.TIRAMISU)) return null
            return suspendCancellableCoroutine { continuation ->
                try {
                    Api33.checkSupport(recognizer, languageIntent(language), executor) { languages ->
                        if (continuation.isActive) continuation.resume(languages)
                    }
                } catch (error: Exception) {
                    IssaLog.info("ask voice language check failed", mapOf("kind" to error.javaClass.simpleName))
                    if (continuation.isActive) continuation.resume(null)
                }
            }
        }

        override suspend fun download(language: String): Boolean {
            if (!atLeast(Build.VERSION_CODES.TIRAMISU)) return false
            if (atLeast(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)) {
                return suspendCancellableCoroutine { continuation ->
                    try {
                        Api34.download(recognizer, languageIntent(language), executor) { installed ->
                            if (continuation.isActive) continuation.resume(installed)
                        }
                    } catch (error: Exception) {
                        IssaLog.info("ask voice language download failed", mapOf("kind" to error.javaClass.simpleName))
                        if (continuation.isActive) continuation.resume(false)
                    }
                }
            }
            try {
                Api33.download(recognizer, languageIntent(language))
            } catch (error: Exception) {
                IssaLog.info("ask voice language download failed", mapOf("kind" to error.javaClass.simpleName))
                return false
            }
            repeat(DOWNLOAD_POLLS) {
                delay(DOWNLOAD_POLL)
                val now = languages(language) ?: return false
                if (AskVoiceLanguage.choose(listOf(language), now.installed, emptyList()) != null) return true
            }
            return false
        }

        override fun listen(request: OnDeviceSpeech.Request, listener: OnDeviceSpeech.Listener) {
            recognizer.setRecognitionListener(Relay(listener))
            recognizer.startListening(intent(request))
        }

        override fun stopListening() = recognizer.stopListening()

        override fun cancel() = recognizer.cancel()

        override fun destroy() = recognizer.destroy()
    }

    /** The system's callbacks, as the turn hears them. Nothing of the audio itself is taken. */
    private class Relay(private val listener: OnDeviceSpeech.Listener) : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) = listener.onReady()

        override fun onBeginningOfSpeech() = listener.onReady()

        override fun onRmsChanged(rmsdB: Float) = listener.onLevel(rmsdB)

        override fun onBufferReceived(buffer: ByteArray?) = Unit

        override fun onEndOfSpeech() = Unit

        override fun onError(error: Int) = listener.onError(
            when (error) {
                SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> OnDeviceSpeech.Error.NOTHING_HEARD
                SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED, SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> OnDeviceSpeech.Error.LANGUAGE
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> OnDeviceSpeech.Error.PERMISSION
                else -> OnDeviceSpeech.Error.OTHER
            },
        )

        override fun onResults(results: Bundle?) = listener.onResults(readings(results))

        override fun onPartialResults(partialResults: Bundle?) {
            readings(partialResults).firstOrNull()?.let(listener::onPartial)
        }

        override fun onEvent(eventType: Int, params: Bundle?) = Unit

        private fun readings(bundle: Bundle?): List<String> =
            bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION).orEmpty().filterNotNull()
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private object Api31 {
        fun isAvailable(context: Context): Boolean = SpeechRecognizer.isOnDeviceRecognitionAvailable(context)

        fun create(context: Context): SpeechRecognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
    }

    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private object Api33 {
        fun checkSupport(recognizer: SpeechRecognizer, intent: Intent, executor: Executor, result: (OnDeviceSpeech.Languages?) -> Unit) {
            recognizer.checkRecognitionSupport(
                intent, executor,
                object : RecognitionSupportCallback {
                    override fun onSupportResult(recognitionSupport: RecognitionSupport) = result(
                        OnDeviceSpeech.Languages(
                            installed = recognitionSupport.installedOnDeviceLanguages,
                            // One the system has already queued is fetched the same way.
                            downloadable = recognitionSupport.supportedOnDeviceLanguages + recognitionSupport.pendingOnDeviceLanguages,
                        ),
                    )

                    override fun onError(error: Int) = result(null)
                },
            )
        }

        fun download(recognizer: SpeechRecognizer, intent: Intent) = recognizer.triggerModelDownload(intent)
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private object Api34 {
        fun download(recognizer: SpeechRecognizer, intent: Intent, executor: Executor, result: (Boolean) -> Unit) {
            recognizer.triggerModelDownload(
                intent, executor,
                object : ModelDownloadListener {
                    override fun onProgress(completedPercent: Int) = Unit

                    override fun onSuccess() = result(true)

                    // Put off for later, with nothing more to be heard about it: not on the phone now.
                    override fun onScheduled() = result(false)

                    override fun onError(error: Int) = result(false)
                },
            )
        }
    }

    internal companion object {
        /** The best reading, and enough runners-up to find a name among. */
        const val MAX_HYPOTHESES = 5

        /** Android 13's fetch is asked after this often… */
        val DOWNLOAD_POLL: Duration = 2.seconds

        /** …and this many times: a minute. */
        const val DOWNLOAD_POLLS = 30
    }
}
