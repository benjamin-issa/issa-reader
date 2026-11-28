package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.ask.PlayModelPack.Outcome
import com.benjaminissa.issareader.ask.android.EmbeddingModelError
import com.benjaminissa.issareader.ask.android.PackUnavailable
import com.google.android.play.core.assetpacks.model.AssetPackErrorCode
import com.google.android.play.core.assetpacks.model.AssetPackStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What Google Play's answers about the search model's pack mean for the
 * download: which are waited through, which end in the app's own download from
 * GitHub, and the two that are told to the reader as they are. Play itself
 * cannot be run in a suite; the rules it is read by can.
 */
class PlayModelPackTest {
    private val everyError = listOf(
        AssetPackErrorCode.NO_ERROR, AssetPackErrorCode.APP_UNAVAILABLE, AssetPackErrorCode.PACK_UNAVAILABLE,
        AssetPackErrorCode.INVALID_REQUEST, AssetPackErrorCode.DOWNLOAD_NOT_FOUND, AssetPackErrorCode.API_NOT_AVAILABLE,
        AssetPackErrorCode.NETWORK_ERROR, AssetPackErrorCode.ACCESS_DENIED, AssetPackErrorCode.INSUFFICIENT_STORAGE,
        AssetPackErrorCode.APP_NOT_OWNED, AssetPackErrorCode.CONFIRMATION_NOT_REQUIRED,
        AssetPackErrorCode.UNRECOGNIZED_INSTALLATION, AssetPackErrorCode.INTERNAL_ERROR,
    )

    @Test
    fun `a pack on its way is waited for, and one that has arrived is done`() {
        for (status in listOf(AssetPackStatus.PENDING, AssetPackStatus.DOWNLOADING, AssetPackStatus.TRANSFERRING)) {
            assertEquals("$status", Outcome.Waiting, PlayModelPack.classify(status, AssetPackErrorCode.NO_ERROR))
        }
        assertEquals(Outcome.Completed, PlayModelPack.classify(AssetPackStatus.COMPLETED, AssetPackErrorCode.NO_ERROR))
        // Asked for and not yet queued, with nothing wrong said.
        assertEquals(Outcome.Waiting, PlayModelPack.classify(AssetPackStatus.NOT_INSTALLED, AssetPackErrorCode.NO_ERROR))
    }

    /** The reader was asked about mobile data by the app's own dialog, and its own download honours the answer. */
    @Test
    fun `a pack waiting for Wi-Fi or for the reader's confirmation is not waited for`() {
        for (status in listOf(AssetPackStatus.WAITING_FOR_WIFI, AssetPackStatus.REQUIRES_USER_CONFIRMATION)) {
            for (error in everyError) {
                assertTrue("$status/$error", PlayModelPack.classify(status, error) is Outcome.Unavailable)
            }
        }
    }

    @Test
    fun `everything Play cannot do for this install ends in the app's own download`() {
        val cannot = listOf(
            // An install Play did not make, or does not recognise: an APK put on by hand, a debug build.
            AssetPackErrorCode.APP_UNAVAILABLE, AssetPackErrorCode.APP_NOT_OWNED, AssetPackErrorCode.UNRECOGNIZED_INSTALLATION,
            // A pack Play does not have for this version.
            AssetPackErrorCode.PACK_UNAVAILABLE, AssetPackErrorCode.DOWNLOAD_NOT_FOUND, AssetPackErrorCode.INVALID_REQUEST,
            // No Play Store to ask, or one that refuses.
            AssetPackErrorCode.API_NOT_AVAILABLE, AssetPackErrorCode.ACCESS_DENIED,
            // Play's own trouble.
            AssetPackErrorCode.INTERNAL_ERROR, AssetPackErrorCode.CONFIRMATION_NOT_REQUIRED,
            // And a code this build has never heard of.
            -9_999,
        )
        for (error in cannot) {
            for (status in listOf(AssetPackStatus.FAILED, AssetPackStatus.NOT_INSTALLED, AssetPackStatus.UNKNOWN)) {
                assertEquals("$status/$error", Outcome.Unavailable("error $error"), PlayModelPack.classify(status, error))
            }
        }
        // A failure that names no error, a cancellation nobody here asked for, and a status from a later Play.
        assertEquals(Outcome.Unavailable("status 5"), PlayModelPack.classify(AssetPackStatus.FAILED, AssetPackErrorCode.NO_ERROR))
        assertEquals(Outcome.Unavailable("status 0"), PlayModelPack.classify(AssetPackStatus.UNKNOWN, AssetPackErrorCode.NO_ERROR))
        assertEquals(Outcome.Unavailable("canceled"), PlayModelPack.classify(AssetPackStatus.CANCELED, AssetPackErrorCode.NO_ERROR))
        assertEquals(Outcome.Unavailable("status 42"), PlayModelPack.classify(42, AssetPackErrorCode.NO_ERROR))
        assertEquals(Outcome.Unavailable("status -1"), PlayModelPack.classify(-1, AssetPackErrorCode.INSUFFICIENT_STORAGE))
    }

    @Test
    fun `no room and no network are told as what they are`() {
        for (status in listOf(AssetPackStatus.FAILED, AssetPackStatus.NOT_INSTALLED, AssetPackStatus.UNKNOWN)) {
            assertEquals(Outcome.InsufficientStorage, PlayModelPack.classify(status, AssetPackErrorCode.INSUFFICIENT_STORAGE))
            assertEquals(Outcome.NetworkError, PlayModelPack.classify(status, AssetPackErrorCode.NETWORK_ERROR))
        }
        // Only of a pack that has stopped: one still moving is waited for whatever it last said.
        assertEquals(Outcome.Waiting, PlayModelPack.classify(AssetPackStatus.DOWNLOADING, AssetPackErrorCode.NETWORK_ERROR))
        assertEquals(Outcome.Completed, PlayModelPack.classify(AssetPackStatus.COMPLETED, AssetPackErrorCode.INSUFFICIENT_STORAGE))
    }

    @Test
    fun `every status Play has, with every error, is one of the five outcomes and never thrown on`() {
        for (status in -1..12) {
            for (error in everyError + listOf(-8, -9, -11, -12, 1)) {
                val outcome = PlayModelPack.classify(status, error)
                // Only the three moving statuses, and "not begun, nothing wrong", are waited through.
                val moving = status in listOf(AssetPackStatus.PENDING, AssetPackStatus.DOWNLOADING, AssetPackStatus.TRANSFERRING) ||
                    (status == AssetPackStatus.NOT_INSTALLED && error == AssetPackErrorCode.NO_ERROR)
                assertEquals("$status/$error", moving, outcome == Outcome.Waiting)
                assertEquals("$status/$error", status == AssetPackStatus.COMPLETED, outcome == Outcome.Completed)
            }
        }
    }

    /** The numbers Play's library gives its statuses and errors, which a log line quotes. */
    @Test
    fun `the statuses and errors are the ones this was written against`() {
        assertEquals(
            listOf(0, 1, 2, 3, 4, 5, 6, 7, 8, 9),
            listOf(
                AssetPackStatus.UNKNOWN, AssetPackStatus.PENDING, AssetPackStatus.DOWNLOADING, AssetPackStatus.TRANSFERRING,
                AssetPackStatus.COMPLETED, AssetPackStatus.FAILED, AssetPackStatus.CANCELED, AssetPackStatus.WAITING_FOR_WIFI,
                AssetPackStatus.NOT_INSTALLED, AssetPackStatus.REQUIRES_USER_CONFIRMATION,
            ),
        )
        assertEquals(listOf(0, -1, -2, -3, -4, -5, -6, -7, -10, -13, -14, -15, -100), everyError)
    }

    @Test
    fun `what a fetch throws for each outcome is what the delivery reads`() {
        assertTrue(PlayModelPack.failure(Outcome.InsufficientStorage) is EmbeddingModelError.InsufficientStorage)
        assertTrue(PlayModelPack.failure(Outcome.NetworkError) is EmbeddingModelError.Offline)
        val unavailable = PlayModelPack.failure(Outcome.Unavailable("error -13"))
        assertEquals("error -13", (unavailable as PackUnavailable).reason)
        // Never asked for, and still not something to wait on.
        assertTrue(PlayModelPack.failure(Outcome.Waiting) is PackUnavailable)
        assertTrue(PlayModelPack.failure(Outcome.Completed) is PackUnavailable)
    }

    @Test
    fun `progress is nine tenths download and one tenth unpacking`() {
        val total = 164_626_432L
        assertEquals(0.0, PlayModelPack.fraction(AssetPackStatus.PENDING, 0, total, 0), 0.0)
        assertEquals(0.0, PlayModelPack.fraction(AssetPackStatus.DOWNLOADING, 0, total, 0), 0.0)
        assertEquals(0.45, PlayModelPack.fraction(AssetPackStatus.DOWNLOADING, total / 2, total, 0), 1e-9)
        assertEquals(0.9, PlayModelPack.fraction(AssetPackStatus.DOWNLOADING, total, total, 0), 1e-9)
        assertEquals(0.9, PlayModelPack.fraction(AssetPackStatus.TRANSFERRING, total, total, 0), 1e-9)
        assertEquals(0.95, PlayModelPack.fraction(AssetPackStatus.TRANSFERRING, total, total, 50), 1e-9)
        assertEquals(1.0, PlayModelPack.fraction(AssetPackStatus.TRANSFERRING, total, total, 100), 1e-9)
        // A total Play has not worked out yet, and figures past their ends.
        assertEquals(0.0, PlayModelPack.fraction(AssetPackStatus.DOWNLOADING, 5, 0, 0), 0.0)
        assertEquals(0.9, PlayModelPack.fraction(AssetPackStatus.DOWNLOADING, total * 2, total, 0), 1e-9)
        assertEquals(1.0, PlayModelPack.fraction(AssetPackStatus.TRANSFERRING, total, total, 250), 1e-9)
    }
}
