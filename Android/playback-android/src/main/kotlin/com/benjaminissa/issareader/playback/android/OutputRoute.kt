package com.benjaminissa.issareader.playback.android

import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import java.util.Locale

/**
 * Where media is going, as the log says it: the outputs by kind, and the
 * device's media volume.
 *
 * By kind and never by name. A pair of headphones is named after its owner,
 * and the log is made to be sent to somebody else.
 *
 * Why the log says it at all: a book that is playing when its output moves to
 * a device nobody is listening to goes on playing, with its clock running and
 * nothing wrong as far as the player can tell. On an iPhone a read-along went
 * silent that way, or in a way that could not be told from it, with nothing in
 * the log to say which (17 Dec 2026); the lines are the same on both clients.
 */
internal object OutputRoute {
    /** One kind of output, as a word. A kind this does not know is its number. */
    fun name(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "speaker"
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "earpiece"
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES -> "wiredHeadphones"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wiredHeadset"
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> "bluetoothA2dp"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "bluetoothSco"
        AudioDeviceInfo.TYPE_BLE_HEADSET -> "bleHeadset"
        AudioDeviceInfo.TYPE_BLE_SPEAKER -> "bleSpeaker"
        AudioDeviceInfo.TYPE_USB_HEADSET -> "usbHeadset"
        AudioDeviceInfo.TYPE_USB_DEVICE -> "usbDevice"
        AudioDeviceInfo.TYPE_HEARING_AID -> "hearingAid"
        AudioDeviceInfo.TYPE_HDMI -> "hdmi"
        AudioDeviceInfo.TYPE_BUS -> "bus"
        AudioDeviceInfo.TYPE_REMOTE_SUBMIX -> "remoteSubmix"
        AudioDeviceInfo.TYPE_TELEPHONY -> "telephony"
        else -> "type$type"
    }

    /** Several outputs as one word: their kinds, in order, without repeats. */
    fun describe(types: List<Int>): String =
        if (types.isEmpty()) "none" else types.map(::name).distinct().joinToString("+")

    /**
     * The outputs media is going to.
     *
     * From Android 13 that is the devices media is actually routed to. Before
     * that no call says where media goes, so it is every output connected:
     * more than the route, and marked so.
     *
     * @param sdk the Android version, a parameter so the older path can be
     *   tested on the one runtime the tests have.
     */
    fun describe(audioManager: AudioManager, sdk: Int = Build.VERSION.SDK_INT): String {
        if (sdk >= Build.VERSION_CODES.TIRAMISU) {
            val active = try {
                audioManager.getAudioDevicesForAttributes(HeadphoneRoute.mediaAttributes)
            } catch (_: RuntimeException) {
                null
            }
            if (active != null) return describe(active.map { it.type })
        }
        return "connected:" + describe(audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type })
    }

    /** The media volume the device is set to, 0…1. */
    fun deviceVolume(audioManager: AudioManager): Float {
        val most = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        return if (most > 0) audioManager.getStreamVolume(AudioManager.STREAM_MUSIC).toFloat() / most else 0f
    }

    /** The fields a line about a start, a file change or a route carries. */
    fun fields(audioManager: AudioManager, sdk: Int = Build.VERSION.SDK_INT): Map<String, String> = mapOf(
        "route" to describe(audioManager, sdk),
        "deviceVolume" to "%.2f".format(Locale.ROOT, deviceVolume(audioManager)),
    )
}
