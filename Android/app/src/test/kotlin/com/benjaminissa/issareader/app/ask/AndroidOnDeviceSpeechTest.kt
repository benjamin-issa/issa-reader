package com.benjaminissa.issareader.app.ask

import android.content.Context
import android.os.Bundle
import android.os.Looper
import android.speech.RecognitionSupport
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadow.api.Shadow
import org.robolectric.shadows.ShadowSpeechRecognizer
import kotlin.time.Duration.Companion.milliseconds

/**
 * The one place Ask by voice touches `android.speech`: which calls are made
 * at which version of Android, what the recogniser is asked for, and what of
 * its answers reaches a turn.
 *
 * Each version's rules are run on the one Android runtime the suites have,
 * through the class's own `sdk` seam: what is held is that a call newer than
 * the phone is never made. That the phone's own recogniser hears, and what it
 * does with the names and the pause it is given, only a phone can show.
 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class AndroidOnDeviceSpeechTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    private fun speech(sdk: Int) = AndroidOnDeviceSpeech(context, sdk)

    /** The platform's recogniser behind the one last opened. */
    private val platform: SpeechRecognizer get() = checkNotNull(ShadowSpeechRecognizer.getLatestSpeechRecognizer()) { "no recogniser was made" }
    private val shadow: ShadowSpeechRecognizer get() = Shadow.extract(platform)

    /** Delivers what the system has queued for the main thread, and lets the test's coroutines see it. */
    private fun TestScope.deliver() {
        shadowOf(Looper.getMainLooper()).idle()
        runCurrent()
    }

    private fun request(vararg hints: String) = OnDeviceSpeech.Request("en-US", hints.toList(), 2_200.milliseconds)

    /** Whether the platform's recogniser is the one that works on the device, as the platform itself records it. */
    private fun isOnDevice(recognizer: Any): Boolean {
        var type: Class<*>? = recognizer.javaClass
        while (type != null) {
            type.declaredFields.firstOrNull { it.name == "mOnDevice" }?.let { field ->
                field.isAccessible = true
                return field.getBoolean(recognizer)
            }
            type.declaredFields.firstOrNull { it.name == "mDelegate" }?.let { field ->
                field.isAccessible = true
                return isOnDevice(checkNotNull(field.get(recognizer)))
            }
            type = type.superclass
        }
        throw AssertionError("the platform no longer says whether ${recognizer.javaClass.name} works on the device")
    }

    private class Heard : OnDeviceSpeech.Listener {
        val events = ArrayList<String>()

        override fun onReady() {
            events += "ready"
        }

        override fun onPartial(text: String) {
            events += "partial:$text"
        }

        override fun onResults(hypotheses: List<String>) {
            events += "results:$hypotheses"
        }

        override fun onLevel(rmsDb: Float) {
            events += "level:$rmsDb"
        }

        override fun onError(error: OnDeviceSpeech.Error) {
            events += "error:$error"
        }
    }

    private fun readings(vararg texts: String) = Bundle().apply { putStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION, ArrayList(texts.toList())) }

    // Which phones

    @Test
    fun `Android 11 has no on-device recogniser to ask for, whatever the system says`() {
        ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        val speech = speech(30)
        assertFalse(speech.isAvailable)
        assertNull(speech.open())
        assertNull("a recogniser was made on a phone that has no such call", ShadowSpeechRecognizer.getLatestSpeechRecognizer())
    }

    @Test
    fun `from Android 12 there is voice only where the system has a recogniser of its own`() {
        for (sdk in listOf(31, 32, 33, 34, 36)) {
            ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(false)
            val speech = speech(sdk)
            assertFalse("$sdk", speech.isAvailable)
            assertNull("$sdk", speech.open())
            assertNull("no recogniser of any kind is made when the phone has none of its own ($sdk)", ShadowSpeechRecognizer.getLatestSpeechRecognizer())

            ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
            assertTrue("$sdk", speech.isAvailable)
            assertNotNull("$sdk", speech.open())
            assertTrue("the recogniser made is not the one that works on the device ($sdk)", isOnDevice(platform))
            ShadowSpeechRecognizer.reset()
        }
    }

    // What it is asked

    @Test
    fun `Android 12 listens on the device, with nothing it has no call for`() = runTest {
        ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        for (sdk in listOf(31, 32)) {
            val recognizer = checkNotNull(speech(sdk).open())
            recognizer.listen(request("Kestrel", "Maren"), Heard())
            deliver()

            val intent = checkNotNull(shadow.lastRecognizerIntent)
            assertEquals(RecognizerIntent.ACTION_RECOGNIZE_SPEECH, intent.action)
            assertEquals("en-US", intent.getStringExtra(RecognizerIntent.EXTRA_LANGUAGE))
            assertTrue("the recogniser may not go to a server", intent.getBooleanExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, false))
            assertTrue(intent.getBooleanExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false))
            assertEquals(5, intent.getIntExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 0))
            assertEquals(2_200L, intent.getLongExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 0))
            assertEquals(context.packageName, intent.getStringExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE))
            // Android 13's: the names, and punctuation.
            assertFalse(intent.hasExtra(RecognizerIntent.EXTRA_BIASING_STRINGS))
            assertFalse(intent.hasExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING))
            // And nothing is asked about languages, or fetched.
            assertNull(recognizer.languages("en-US"))
            assertFalse(recognizer.download("de-DE"))
            assertNull(shadow.latestModelDownloadIntent)
            ShadowSpeechRecognizer.reset()
            ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        }
    }

    @Test
    fun `Android 13 is given the book's names, and asked for punctuation`() = runTest {
        ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        val recognizer = checkNotNull(speech(33).open())
        recognizer.listen(request("Kestrel", "Maren"), Heard())
        deliver()
        val intent = checkNotNull(shadow.lastRecognizerIntent)
        assertEquals(listOf("Kestrel", "Maren"), intent.getStringArrayListExtra(RecognizerIntent.EXTRA_BIASING_STRINGS))
        assertEquals(RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY, intent.getStringExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING))
        assertTrue(intent.getBooleanExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, false))
        // The phone's own contacts and apps are never added to what it leans towards.
        assertFalse(intent.getBooleanExtra(RecognizerIntent.EXTRA_ENABLE_BIASING_DEVICE_CONTEXT, false))

        // A book with no names yet gives it none.
        recognizer.listen(request(), Heard())
        deliver()
        assertFalse(checkNotNull(shadow.lastRecognizerIntent).hasExtra(RecognizerIntent.EXTRA_BIASING_STRINGS))
    }

    @Test
    fun `Android 13 says which languages are on the phone and which it could fetch`() = runTest {
        ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        val recognizer = checkNotNull(speech(33).open())

        val asked = async { recognizer.languages("en-GB") }
        runCurrent()
        shadow.triggerSupportResult(
            RecognitionSupport.Builder()
                .setInstalledOnDeviceLanguages(listOf("en-US", "fr-FR"))
                .setSupportedOnDeviceLanguages(listOf("de-DE"))
                .setPendingOnDeviceLanguages(listOf("es-ES"))
                .setOnlineLanguages(listOf("cy-GB"))
                .build(),
        )
        deliver()
        // A language only a server has is not one this recogniser may use.
        assertEquals(OnDeviceSpeech.Languages(installed = listOf("en-US", "fr-FR"), downloadable = listOf("de-DE", "es-ES")), asked.await())

        val refused = async { recognizer.languages("en-GB") }
        runCurrent()
        shadow.triggerSupportError(SpeechRecognizer.ERROR_CANNOT_CHECK_SUPPORT)
        deliver()
        assertNull("a question that fails is one the system could not answer", refused.await())
    }

    @Test
    fun `Android 13 fetches a language and asks until it has arrived`() = runTest {
        ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        val recognizer = checkNotNull(speech(33).open())
        fun answer(vararg installed: String) {
            shadow.triggerSupportResult(RecognitionSupport.Builder().setInstalledOnDeviceLanguages(installed.toList()).build())
            deliver()
        }

        val fetching = async { recognizer.download("de-DE") }
        runCurrent()
        val intent = checkNotNull(shadow.latestModelDownloadIntent) { "nothing was asked for" }
        assertEquals("de-DE", intent.getStringExtra(RecognizerIntent.EXTRA_LANGUAGE))
        assertTrue(intent.getBooleanExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, false))
        assertFalse(fetching.isCompleted)

        advanceTimeBy(AndroidOnDeviceSpeech.DOWNLOAD_POLL.inWholeMilliseconds + 1)
        answer("en-US")
        assertFalse("not there yet", fetching.isCompleted)
        advanceTimeBy(AndroidOnDeviceSpeech.DOWNLOAD_POLL.inWholeMilliseconds + 1)
        answer("en-US", "de-DE")
        assertTrue(fetching.await())

        // One that never arrives is given up on after a minute.
        val waiting = async { recognizer.download("cy-GB") }
        runCurrent()
        repeat(AndroidOnDeviceSpeech.DOWNLOAD_POLLS) {
            assertFalse(waiting.isCompleted)
            advanceTimeBy(AndroidOnDeviceSpeech.DOWNLOAD_POLL.inWholeMilliseconds + 1)
            answer("en-US")
        }
        assertFalse(waiting.await())
    }

    // What it answers

    @Test
    fun `what the recogniser hears reaches the turn as words, and nothing of the sound does`() = runTest {
        ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        val recognizer = checkNotNull(speech(33).open())
        val heard = Heard()
        recognizer.listen(request(), heard)
        deliver()

        shadow.triggerOnReadyForSpeech(Bundle())
        shadow.triggerOnRmsChanged(4f)
        shadow.triggerOnPartialResults(readings("Who is"))
        shadow.triggerOnPartialResults(Bundle())
        shadow.triggerOnResults(readings("Who is coastal?", "Who is Kestrel?"))
        deliver()
        assertEquals(
            listOf("ready", "level:4.0", "partial:Who is", "results:[Who is coastal?, Who is Kestrel?]"),
            heard.events,
        )

        heard.events.clear()
        shadow.triggerOnResults(Bundle())
        deliver()
        assertEquals(listOf("results:[]"), heard.events)
    }

    @Test
    fun `each of the recogniser's errors is one of four endings`() = runTest {
        ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        val recognizer = checkNotNull(speech(33).open())
        val heard = Heard()
        recognizer.listen(request(), heard)
        deliver()
        val expected = listOf(
            SpeechRecognizer.ERROR_NO_MATCH to OnDeviceSpeech.Error.NOTHING_HEARD,
            SpeechRecognizer.ERROR_SPEECH_TIMEOUT to OnDeviceSpeech.Error.NOTHING_HEARD,
            SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED to OnDeviceSpeech.Error.LANGUAGE,
            SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE to OnDeviceSpeech.Error.LANGUAGE,
            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS to OnDeviceSpeech.Error.PERMISSION,
            SpeechRecognizer.ERROR_AUDIO to OnDeviceSpeech.Error.OTHER,
            SpeechRecognizer.ERROR_CLIENT to OnDeviceSpeech.Error.OTHER,
            SpeechRecognizer.ERROR_RECOGNIZER_BUSY to OnDeviceSpeech.Error.OTHER,
            SpeechRecognizer.ERROR_SERVER to OnDeviceSpeech.Error.OTHER,
            SpeechRecognizer.ERROR_SERVER_DISCONNECTED to OnDeviceSpeech.Error.OTHER,
            SpeechRecognizer.ERROR_NETWORK to OnDeviceSpeech.Error.OTHER,
            SpeechRecognizer.ERROR_TOO_MANY_REQUESTS to OnDeviceSpeech.Error.OTHER,
        )
        for ((code, error) in expected) {
            heard.events.clear()
            shadow.triggerOnError(code)
            deliver()
            assertEquals("error $code", listOf("error:$error"), heard.events)
        }
    }

    @Test
    fun `letting go of the recogniser lets go of the platform's`() = runTest {
        ShadowSpeechRecognizer.setIsOnDeviceRecognitionAvailable(true)
        val recognizer = checkNotNull(speech(33).open())
        recognizer.listen(request(), Heard())
        deliver()
        recognizer.stopListening()
        recognizer.cancel()
        deliver()
        assertFalse(shadow.isDestroyed)
        recognizer.destroy()
        deliver()
        assertTrue(shadow.isDestroyed)
    }
}
