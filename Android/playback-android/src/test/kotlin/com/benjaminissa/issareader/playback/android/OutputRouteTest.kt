package com.benjaminissa.issareader.playback.android

import android.content.Context
import android.content.Intent
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Looper
import androidx.media3.test.utils.FakeClock
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.playback.AudioLocation
import com.benjaminissa.issareader.playback.AudioPlayer
import com.google.common.collect.ImmutableList
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.AudioDeviceInfoBuilder
import java.io.File
import java.nio.file.Files

// The route half of `FileChangeTests.swift`: where the sound is going, as the
// log is told it, read off the audio manager the engine plays through.

/**
 * What the log says of where a book's sound is going.
 *
 * A book whose output moves to a device nobody is listening to goes on
 * playing, and nothing in the player is wrong. So the route is written at
 * every start and file change, and whenever an output comes or goes — by the
 * kind of device, never by its name, which is its owner's.
 */
@RunWith(RobolectricTestRunner::class)
class OutputRouteTest {
    private lateinit var context: Context
    private lateinit var directory: File
    private lateinit var audioManager: AudioManager
    private val clock = FakeClock(/* isAutoAdvancing = */ true)
    private val made = ArrayList<AudioPlayer>()
    private val legacy = 32

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        audioManager = context.getSystemService(AudioManager::class.java)
        directory = Files.createTempDirectory("issa-route").toFile()
    }

    @After
    fun tearDown() {
        made.forEach { it.release() }
        directory.deleteRecursively()
    }

    private fun output(type: Int): AudioDeviceInfo = AudioDeviceInfoBuilder.newBuilder().setType(type).build()

    private fun connected(vararg types: Int) {
        shadowOf(audioManager).setOutputDevices(types.map(::output))
    }

    private fun route(active: Int, vararg connectedToo: Int) {
        connected(active, *connectedToo)
        shadowOf(audioManager).setAudioDevicesForAttributes(HeadphoneRoute.mediaAttributes, ImmutableList.of(output(active)))
    }

    private fun written(): List<String> = IssaLog.export().split("\n").filter { it.isNotEmpty() }

    private fun field(key: String, line: String): String? =
        line.split(" ").firstOrNull { it.startsWith("$key=") }?.removePrefix("$key=")

    @Test
    fun anOutputIsNamedByItsKind() {
        assertEquals("speaker", OutputRoute.name(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER))
        assertEquals("bluetoothA2dp", OutputRoute.name(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP))
        assertEquals("wiredHeadphones", OutputRoute.name(AudioDeviceInfo.TYPE_WIRED_HEADPHONES))
        assertEquals("a kind this does not know is its number", "type9999", OutputRoute.name(9999))
        assertEquals("none", OutputRoute.describe(emptyList()))
        assertEquals(
            "speaker+bluetoothA2dp",
            OutputRoute.describe(
                listOf(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BUILTIN_SPEAKER),
            ),
        )
    }

    /** From Android 13 the route is where media is going, not everything that is connected. */
    @Test
    fun theRouteIsWhereMediaIsGoing() {
        route(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
        assertEquals("speaker", OutputRoute.describe(audioManager))

        route(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
        assertEquals("bluetoothA2dp", OutputRoute.describe(audioManager))
    }

    /** Before that nothing says which output is in use, so every one connected is listed, and marked as that. */
    @Test
    fun theLegacyRouteIsEveryConnectedOutput() {
        connected(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
        assertEquals("connected:speaker+bluetoothA2dp", OutputRoute.describe(audioManager, legacy))
    }

    @Test
    fun theDeviceVolumeIsAFractionOfItsMost() {
        val most = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, most, 0)
        assertEquals(1f, OutputRoute.deviceVolume(audioManager), 0.001f)
        audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, 0, 0)
        assertEquals(0f, OutputRoute.deviceVolume(audioManager), 0.001f)
        assertEquals("0.00", OutputRoute.fields(audioManager)["deviceVolume"])
    }

    /** The engine hands the player its route, and a start writes it. */
    @Test
    fun aStartWritesTheRoute() {
        route(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
        val backend = ExoMediaBackend(context, OkHttpClient(), clock = clock)
        val player = AudioPlayer(backend).also { made.add(it) }
        assertEquals("speaker", backend.outputFields["route"])
        val mark = written().size
        onMain(clock) {
            player.load(AudioLocation.LocalFile(wav(File(directory, "route-start.wav"), 30.0)), "Audio/route-start.wav")
            player.play()
        }

        val started = written().drop(mark).filter {
            it.contains("audio playing") && field("tag", it) == AudioPlayer.fileTag("route-start.wav")
        }
        assertEquals("$started", 1, started.size)
        assertEquals("speaker", field("route", started.single()))
        assertTrue(started.single(), field("deviceVolume", started.single()) != null)
    }

    /** Headphones out is written, with where the sound is left going, before the player is told. */
    @Test
    fun becomingNoisyIsWritten() {
        route(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
        val backend = ExoMediaBackend(context, OkHttpClient(), clock = clock)
        val player = AudioPlayer(backend).also { made.add(it) }
        var lost = 0
        player.onRouteLoss = { lost += 1 }
        onMain(clock) {
            player.load(AudioLocation.LocalFile(wav(File(directory, "noisy.wav"), 30.0)), "noisy.wav")
            player.play()
        }
        runUntil(clock) { backend.exoPlayer.isPlaying }
        val mark = written().size

        context.sendBroadcast(Intent(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        runUntil(clock) { lost > 0 }

        val noisy = written().drop(mark).filter { it.contains("audio becoming noisy") }
        assertEquals("$noisy", 1, noisy.size)
        assertEquals("speaker", field("route", noisy.single()))
        assertFalse(player.isPlaying)
    }

    /** An output that comes while a book is loaded is written, by kind; the devices already there are not. */
    @Test
    fun anOutputComingIsWritten() {
        route(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
        val before = written().size
        val backend = ExoMediaBackend(context, OkHttpClient(), clock = clock)
        val player = AudioPlayer(backend).also { made.add(it) }
        onMain(clock) {
            player.load(AudioLocation.LocalFile(wav(File(directory, "coming.wav"), 30.0)), "coming.wav")
            player.play()
        }
        shadowOf(Looper.getMainLooper()).idle()
        val mark = written().size
        assertTrue(
            "the outputs already there were written as a change",
            written().drop(before).none { it.contains("audio route changed") },
        )

        shadowOf(audioManager).addOutputDevice(output(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP), /* notifyAudioDeviceCallbacks = */ true)
        shadowOf(Looper.getMainLooper()).idle()

        val changed = written().drop(mark).filter { it.contains("audio route changed") }
        assertEquals("$changed", 1, changed.size)
        val line = changed.single()
        assertEquals("deviceAdded", field("reason", line))
        assertEquals("bluetoothA2dp", field("devices", line))
        assertEquals("playing", field("intent", line))
        assertEquals("the speaker is still where media goes", "speaker", field("route", line))
    }

    /** And one that goes, with the book paused: the line says both. */
    @Test
    fun anOutputGoingIsWritten() {
        route(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
        val headphones = output(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
        shadowOf(audioManager).addOutputDevice(headphones, /* notifyAudioDeviceCallbacks = */ false)
        val backend = ExoMediaBackend(context, OkHttpClient(), clock = clock)
        val player = AudioPlayer(backend).also { made.add(it) }
        onMain(clock) { player.load(AudioLocation.LocalFile(wav(File(directory, "going.wav"), 30.0)), "going.wav") }
        shadowOf(Looper.getMainLooper()).idle()
        val mark = written().size

        shadowOf(audioManager).removeOutputDevice(headphones, /* notifyAudioDeviceCallbacks = */ true)
        shadowOf(Looper.getMainLooper()).idle()

        val changed = written().drop(mark).filter { it.contains("audio route changed") }
        assertEquals("$changed", 1, changed.size)
        assertEquals("deviceRemoved", field("reason", changed.single()))
        assertEquals("bluetoothA2dp", field("devices", changed.single()))
        assertEquals("paused", field("intent", changed.single()))
    }

    /** An engine holding nothing writes nothing: the app keeps more than one, and the route changes once. */
    @Test
    fun anEngineWithNothingLoadedWritesNoRouteChange() {
        route(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
        val backend = ExoMediaBackend(context, OkHttpClient(), clock = clock)
        AudioPlayer(backend).also { made.add(it) }
        shadowOf(Looper.getMainLooper()).idle()
        val mark = written().size

        shadowOf(audioManager).addOutputDevice(output(AudioDeviceInfo.TYPE_WIRED_HEADPHONES), /* notifyAudioDeviceCallbacks = */ true)
        shadowOf(Looper.getMainLooper()).idle()

        assertTrue(written().drop(mark).none { it.contains("audio route changed") })
    }
}
