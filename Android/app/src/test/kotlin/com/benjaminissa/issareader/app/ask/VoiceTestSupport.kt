package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.playback.MicrophoneSession
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.launch
import java.io.IOException
import java.util.Locale

/**
 * The system's on-device recogniser, scripted: whether there is one, what it
 * says of its languages, how a fetch of one goes, and — through the listener
 * a turn hands it — everything it hears.
 */
class ScriptedSpeech(
    var available: Boolean = true,
    /** What the system says is on the phone and what it could fetch; null where it cannot say, as before Android 13. */
    var languages: OnDeviceSpeech.Languages? = null,
    /** Whether a fetch leaves the language on the phone. */
    var downloads: Boolean = true,
) : OnDeviceSpeech {
    /** Recognisers made, one to a turn. */
    var opened = 0
    val recognizers = ArrayList<Recognizer>()
    val last: Recognizer? get() = recognizers.lastOrNull()

    /** When set, the question about languages waits here, as a system slow to answer does. */
    var languagesGate: CompletableDeferred<OnDeviceSpeech.Languages?>? = null

    /** When set, a fetch waits here, as one in progress does. */
    var downloadGate: CompletableDeferred<Boolean>? = null

    override val isAvailable: Boolean get() = available

    override fun open(): OnDeviceSpeech.Recognizer? {
        if (!available) return null
        opened += 1
        return Recognizer().also(recognizers::add)
    }

    inner class Recognizer : OnDeviceSpeech.Recognizer {
        /** What it was told to listen for, once it was. */
        var listening: OnDeviceSpeech.Request? = null
        var listener: OnDeviceSpeech.Listener? = null
        val languageChecks = ArrayList<String>()
        val downloadsAsked = ArrayList<String>()
        var stops = 0
        var cancels = 0
        var destroyed = false

        override suspend fun languages(language: String): OnDeviceSpeech.Languages? {
            languageChecks += language
            val gate = languagesGate ?: return languages
            return gate.await()
        }

        override suspend fun download(language: String): Boolean {
            downloadsAsked += language
            val gate = downloadGate ?: return downloads
            return gate.await()
        }

        override fun listen(request: OnDeviceSpeech.Request, listener: OnDeviceSpeech.Listener) {
            listening = request
            this.listener = listener
        }

        override fun stopListening() {
            stops += 1
        }

        override fun cancel() {
            cancels += 1
        }

        override fun destroy() {
            destroyed = true
        }

        /** The recogniser's words, as the turn hears them. */
        val hears: OnDeviceSpeech.Listener get() = checkNotNull(listener) { "nothing is listening" }
    }
}

/** The microphone's turn at the audio route, recorded in the order it was taken and given back. */
class RecordingMicrophone : MicrophoneSession.SessionDriver {
    val events = ArrayList<String>()

    /** Makes the system refuse the route, as it does during a call. */
    var failActivate = false

    override fun activateRecord() {
        events += "activate"
        if (failActivate) throw IOException("refused")
    }

    override fun restorePlayback(deactivate: Boolean) {
        events += if (deactivate) "restore:deactivate" else "restore:keepActive"
    }
}

/**
 * A capture the test speaks for: it says what was heard, and when the turn is
 * over. Swift's `ScriptedCapture`.
 */
class ScriptedVoiceCapture(private val scope: CoroutineScope) : AskVoiceCapturing {
    override var isAvailable = true
    override var hasRecordPermission = true
    var grantPermission = true

    /** Whether asking the stream to stop ends it, as a recogniser does once it has finished. Off for one that hangs. */
    var finishesOnStop = true
    private var channel: Channel<AskVoiceEvent>? = null
    var lastHints: List<String> = emptyList()
    var starts = 0
    var cancels = 0

    override suspend fun requestPermission(): Boolean = grantPermission

    override fun start(locale: Locale, hintsProvider: (suspend () -> List<String>)?): AskVoiceStream {
        starts += 1
        val events = Channel<AskVoiceEvent>(Channel.UNLIMITED)
        channel = events
        scope.launch { lastHints = hintsProvider?.invoke() ?: emptyList() }
        return AskVoiceStream(
            events = events.receiveAsFlow(),
            stop = { if (finishesOnStop) finish(events) },
            cancel = {
                cancels += 1
                finish(events)
            },
            stopEngineSync = {},
        )
    }

    /** Says [event] into the turn in hand. Said to nobody when no turn is open. */
    fun emit(event: AskVoiceEvent) {
        channel?.trySend(event)
    }

    /** Ends the turn in hand's stream, which is how a capture says it is over. */
    fun finish() {
        channel?.let(::finish)
    }

    /** Ends one turn's stream — its own, so a turn cancelled late cannot end the one that came after it. */
    private fun finish(events: Channel<AskVoiceEvent>) {
        events.close()
        if (channel === events) channel = null
    }
}
