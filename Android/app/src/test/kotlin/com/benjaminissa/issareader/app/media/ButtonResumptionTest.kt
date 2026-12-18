package com.benjaminissa.issareader.app.media

import android.os.Bundle
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.session.MediaSession
import com.benjaminissa.issareader.playback.android.SessionMediaIds
import com.google.common.util.concurrent.ListenableFuture
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController

/**
 * Play on a headset or a car's Bluetooth with nothing loaded can wake the app
 * from nothing, and the media service then has a deadline to come forward.
 * That start asks the server where the book was left without waiting for the
 * answer (F007); every other start may wait its second.
 */
@RunWith(RobolectricTestRunner::class)
class ButtonResumptionTest {
    private lateinit var host: FakeHost
    private lateinit var controller: ServiceController<TestPlaybackService>
    private lateinit var service: IssaPlaybackService

    private val dracula = book("Dracula", author = "Bram Stoker", progress = 0.4, positionTimestamp = 900.0, audioDuration = 3600.0)
    private val dune = book("Dune", author = "Frank Herbert", narrated = true, progress = 0.1, positionTimestamp = 100.0)

    private val bluetooth: MediaSession.ControllerInfo =
        MediaSession.ControllerInfo.createTestOnlyControllerInfo("com.android.bluetooth", 0, 0, 0, 0, false, Bundle.EMPTY, true)
    private val car: MediaSession.ControllerInfo =
        MediaSession.ControllerInfo.createTestOnlyControllerInfo("com.google.android.projection.gearhead", 0, 0, 0, 0, false, Bundle.EMPTY, true)

    @Before
    fun setUp() {
        host = FakeHost(books = listOf(dracula, dune), downloadedAudio = setOf("dune"))
        TestPlaybackService.nextHost = host
        controller = Robolectric.buildService(TestPlaybackService::class.java).create()
        service = controller.get()
    }

    @After
    fun tearDown() {
        controller.destroy()
        TestPlaybackService.nextHost = null
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    private fun <T> ListenableFuture<T>.await(): T {
        repeat(50) {
            if (isDone) return get()
            idle()
        }
        return get()
    }

    /** What Media3 does with a resumption meant for playback: sets the items on the player, which starts the book. */
    private fun resume(from: MediaSession.ControllerInfo, isForPlayback: Boolean = true) {
        val resumed = service.callback.onPlaybackResumption(service.session, from, isForPlayback).await()
        if (!isForPlayback) return
        service.player.setMediaItems(resumed.mediaItems, resumed.startIndex, resumed.startPositionMs)
        idle()
    }

    /** Items set on the player with no request of a controller's before them: how a resumption's items arrive. */
    private fun setOnThePlayer(uuid: String) {
        service.player.setMediaItems(listOf(MediaItem.Builder().setMediaId(SessionMediaIds.book(uuid)).build()), 0, C.TIME_UNSET)
        idle()
    }

    /** A row picked in the car, as Media3 hands it on. */
    private fun pick(uuid: String) {
        val request = MediaItem.Builder().setMediaId(SessionMediaIds.book(uuid)).build()
        val resolved = service.callback.onSetMediaItems(service.session, car, mutableListOf(request), 0, C.TIME_UNSET).await()
        service.player.setMediaItems(resolved.mediaItems, resolved.startIndex, resolved.startPositionMs)
        idle()
    }

    @Test
    fun `a button's Play with nothing loaded starts without waiting for the server`() {
        resume(from = bluetooth)

        assertEquals(listOf("dracula"), host.started)
        assertEquals(listOf(false), host.startsWaitingForServer)
    }

    @Test
    fun `only the start that follows the resumption goes without waiting`() {
        resume(from = bluetooth)
        setOnThePlayer("dune")
        resume(from = bluetooth)
        pick("dune")

        assertEquals(listOf("dracula", "dune", "dracula", "dune"), host.started)
        assertEquals(listOf(false, true, false, true), host.startsWaitingForServer)
    }

    @Test
    fun `a resumption the system only shows leaves the next start its wait`() {
        resume(from = bluetooth, isForPlayback = false)
        setOnThePlayer("dune")

        assertEquals(listOf("dune"), host.started)
        assertEquals(listOf(true), host.startsWaitingForServer)
    }
}
