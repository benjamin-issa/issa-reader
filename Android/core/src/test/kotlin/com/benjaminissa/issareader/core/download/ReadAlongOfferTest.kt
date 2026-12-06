package com.benjaminissa.issareader.core.download

import com.benjaminissa.issareader.core.bookJson
import com.benjaminissa.issareader.core.decodeBook
import com.benjaminissa.issareader.core.model.Book
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What the reader offers about the read-along of a book open as its ebook.
 * Ported from `ReadAlongOfferTests.swift`.
 *
 * Every case is drawn by views with no tests of their own, and the order the
 * cases are decided in is what goes wrong quietly: a row that offers to
 * download what is already arriving, or a ring left drawn over a failure.
 */
class ReadAlongOfferTest {
    private class Edition(
        val aligned: Boolean = true,
        val filepath: String? = "r.epub",
        val missing: Boolean? = null,
        val size: Long? = SIZE,
    )

    private fun book(readaloud: Edition? = Edition(), ebook: Boolean = true): Book {
        val json = bookJson(uuid = "u", title = "The Time Machine")
        if (ebook) json["ebook"] = mapOf("uuid" to "e", "identifiers" to emptyList<Any>())
        if (readaloud != null) {
            val edition = mutableMapOf<String, Any?>(
                "uuid" to "r", "identifiers" to emptyList<Any>(),
                "status" to if (readaloud.aligned) "ALIGNED" else "PROCESSING",
            )
            readaloud.filepath?.let { edition["filepath"] = it }
            readaloud.missing?.let { edition["missing"] = it }
            readaloud.size?.let { edition["fileSize"] = it }
            json["readaloud"] = edition
        }
        return decodeBook(json)
    }

    private fun offer(
        subject: Book = book(),
        isLocal: Boolean = false,
        opened: BookContentService.Format? = BookContentService.Format.EBOOK,
        onDevice: Boolean = false,
        state: DownloadManager.State? = null,
        refusal: String? = null,
    ): ReadAlongOffer = ReadAlongOffer.resolve(
        book = subject, isLocal = isLocal, opened = opened,
        readaloudOnDevice = onDevice, state = state, refusal = refusal,
    )

    // Whether there is anything to offer

    @Test
    fun `an ebook open over an aligned read-along on the server is offered the download, with its size`() {
        assertEquals(ReadAlongOffer.Available(SIZE), offer())
    }

    @Test
    fun `a size the server did not give, or gave as nothing, is unknown`() {
        assertEquals(ReadAlongOffer.Available(null), offer(book(readaloud = Edition(size = null))))
        assertEquals(ReadAlongOffer.Available(null), offer(book(readaloud = Edition(size = 0))))
    }

    @Test
    fun `a book opened as its read-along has nothing to offer`() {
        assertEquals(ReadAlongOffer.None, offer(opened = BookContentService.Format.READALOUD))
        assertEquals(ReadAlongOffer.None, offer(opened = BookContentService.Format.READALOUD, onDevice = true))
        assertEquals(
            ReadAlongOffer.None,
            offer(opened = BookContentService.Format.READALOUD, state = DownloadManager.State.Downloading(0.4, 4, 10)),
        )
    }

    @Test
    fun `a book not yet open has nothing to offer`() {
        assertEquals(ReadAlongOffer.None, offer(opened = null))
    }

    @Test
    fun `a book from the reader's own files has nothing to offer`() {
        assertEquals(ReadAlongOffer.None, offer(isLocal = true))
        assertEquals(ReadAlongOffer.None, offer(isLocal = true, onDevice = true))
    }

    @Test
    fun `a book with no read-along has nothing to offer`() {
        assertEquals(ReadAlongOffer.None, offer(book(readaloud = null)))
        // Not even with a stray file under its name.
        assertEquals(ReadAlongOffer.None, offer(book(readaloud = null), onDevice = true))
    }

    /** The read-along Read would not have fetched either: the same megabytes, and no voice at the end of them. */
    @Test
    fun `a read-along the server cannot usefully serve is not offered`() {
        assertEquals("still being aligned", ReadAlongOffer.None, offer(book(readaloud = Edition(aligned = false))))
        assertEquals("no file behind the row", ReadAlongOffer.None, offer(book(readaloud = Edition(filepath = null))))
        assertEquals("lost", ReadAlongOffer.None, offer(book(readaloud = Edition(missing = true))))
    }

    // Order

    @Test
    fun `on the device with the ebook open, it is ready to switch to`() {
        assertEquals(ReadAlongOffer.Ready, offer(onDevice = true))
        assertEquals(ReadAlongOffer.Ready, offer(onDevice = true, state = DownloadManager.State.Finished))
    }

    /** The copy here opens whatever the server has since done with its own. */
    @Test
    fun `a read-along on the device is ready even while the server redoes its copy`() {
        assertEquals(ReadAlongOffer.Ready, offer(book(readaloud = Edition(aligned = false)), onDevice = true))
    }

    /**
     * The ordering that matters most: a finished state whose file is gone is
     * a download again, and a failure over a file that is here is not one.
     */
    @Test
    fun `a finished transfer whose file has gone is a download again, and a failure over a file is ready`() {
        assertEquals(ReadAlongOffer.Available(SIZE), offer(state = DownloadManager.State.Finished))
        assertEquals(ReadAlongOffer.Ready, offer(onDevice = true, state = DownloadManager.State.Failed("The server returned 500.")))
    }

    @Test
    fun `a transfer in flight is said first, whatever else is true`() {
        val running = DownloadManager.State.Downloading(0.42, 131_040_000, 312_000_000)
        val expected = ReadAlongOffer.Downloading(0.42, 131_040_000, 312_000_000)
        assertEquals(expected, offer(state = running))
        assertEquals("a re-download over an older copy", expected, offer(onDevice = true, state = running))
        assertEquals(expected, offer(state = running, refusal = "Waiting for Wi-Fi to download this."))
        assertEquals(expected, offer(book(readaloud = Edition(aligned = false)), state = running))
    }

    @Test
    fun `a download asked for and not yet started is arriving, with nothing written`() {
        assertEquals(ReadAlongOffer.Downloading(0.0, 0, 312_000_000), offer(state = DownloadManager.State.Queued))
        assertEquals(
            ReadAlongOffer.Downloading(0.0, 0, 0),
            offer(book(readaloud = Edition(size = null)), state = DownloadManager.State.Queued),
        )
    }

    /**
     * A response with no Content-Length still has the catalogue's size to be
     * measured against, so the ring has somewhere to go.
     */
    @Test
    fun `a transfer that does not say its length is measured against the server's size`() {
        val blind = DownloadManager.State.Downloading(0.0, 156_000_000, -1)
        assertEquals(ReadAlongOffer.Downloading(0.5, 156_000_000, 312_000_000), offer(state = blind))
        // Past the stated size, a full ring and not more.
        val over = DownloadManager.State.Downloading(0.0, 400_000_000, 0)
        assertEquals(1.0, offer(state = over).ringFraction)
        // And with no size anywhere, no fraction is invented.
        assertEquals(
            ReadAlongOffer.Downloading(0.0, 156_000_000, 0),
            offer(book(readaloud = Edition(size = null)), state = blind),
        )
    }

    @Test
    fun `a refusal by the Wi-Fi rule is waiting, and is newer than a paused or failed state`() {
        val sentence = "Waiting for Wi-Fi to download this."
        assertEquals(ReadAlongOffer.WaitingForWiFi(sentence, SIZE), offer(refusal = sentence))
        assertEquals(
            ReadAlongOffer.WaitingForWiFi(sentence, SIZE),
            offer(state = DownloadManager.State.Paused(0.3), refusal = sentence),
        )
        assertEquals(
            ReadAlongOffer.WaitingForWiFi(sentence, SIZE),
            offer(state = DownloadManager.State.Failed("x"), refusal = sentence),
        )
    }

    @Test
    fun `a paused transfer and a failed one are each their own case`() {
        assertEquals(ReadAlongOffer.Paused(0.42, SIZE), offer(state = DownloadManager.State.Paused(0.42)))
        assertEquals(
            ReadAlongOffer.Failed("The server returned 500.", SIZE),
            offer(state = DownloadManager.State.Failed("The server returned 500.")),
        )
    }

    // The menu row

    @Test
    fun `not yet downloaded - Download Read-Along, with the size under it`() {
        val subject = offer()
        assertEquals("Download Read-Along", subject.menuTitle)
        assertEquals("312 MB", subject.menuSubtitle)
        assertEquals(ReadAlongOffer.Intent.DOWNLOAD, subject.intent)
        assertNull(subject.ringFraction)
        assertNull(subject.spokenProgress)
        // No size, no second line.
        assertNull(ReadAlongOffer.Available(null).menuSubtitle)
    }

    @Test
    fun `downloading - Cancel Download, with how far it has got under it`() {
        val subject = ReadAlongOffer.Downloading(0.42, 131_040_000, 312_000_000)
        assertEquals("Cancel Download", subject.menuTitle)
        assertEquals("Read-along · 42% of 312 MB", subject.menuSubtitle)
        assertEquals(ReadAlongOffer.Intent.CANCEL, subject.intent)
        assertEquals(0.42, subject.ringFraction)
        assertEquals("Read-along downloading, 42 percent", subject.spokenProgress)
    }

    /** Not "0%", which is also what a stalled transfer looks like. */
    @Test
    fun `a download with nothing written yet says it is waiting`() {
        val subject = ReadAlongOffer.Downloading(0.0, 0, 312_000_000)
        assertEquals("Cancel Download", subject.menuTitle)
        assertEquals("Read-along · Waiting…", subject.menuSubtitle)
        assertEquals(0.0, subject.ringFraction)
        assertEquals("Read-along downloading, 0 percent", subject.spokenProgress)
    }

    @Test
    fun `a download of unknown length says how much has arrived, and claims no percentage`() {
        val subject = ReadAlongOffer.Downloading(0.0, 12_000_000, 0)
        assertEquals("Read-along · 12 MB", subject.menuSubtitle)
        assertEquals("Read-along downloading", subject.spokenProgress)
    }

    @Test
    fun `the percentage is never rounded up to a hundred before the file is here`() {
        val subject = ReadAlongOffer.Downloading(0.999, 311_688_000, 312_000_000)
        assertEquals("Read-along · 99% of 312 MB", subject.menuSubtitle)
        assertEquals("Read-along downloading, 99 percent", subject.spokenProgress)
    }

    @Test
    fun `ready - Switch to Read-Along, with no second line and no ring`() {
        assertEquals("Switch to Read-Along", ReadAlongOffer.Ready.menuTitle)
        assertNull(ReadAlongOffer.Ready.menuSubtitle)
        assertEquals(ReadAlongOffer.Intent.SWITCH_TO_READ_ALONG, ReadAlongOffer.Ready.intent)
        assertNull(ReadAlongOffer.Ready.ringFraction)
    }

    @Test
    fun `held back by the Wi-Fi rule - still Download Read-Along, with the app's sentence under it`() {
        val subject = ReadAlongOffer.WaitingForWiFi("Waiting for Wi-Fi to download this.", SIZE)
        assertEquals("Download Read-Along", subject.menuTitle)
        assertEquals("Waiting for Wi-Fi to download this.", subject.menuSubtitle)
        assertEquals(ReadAlongOffer.Intent.DOWNLOAD, subject.intent)
        assertNull(subject.ringFraction)
    }

    @Test
    fun `after a failure the row is back to Download Read-Along and its size`() {
        val subject = ReadAlongOffer.Failed("The server returned 500.", SIZE)
        assertEquals("Download Read-Along", subject.menuTitle)
        assertEquals("312 MB", subject.menuSubtitle)
        assertEquals(ReadAlongOffer.Intent.DOWNLOAD, subject.intent)
        assertNull(subject.ringFraction)
    }

    @Test
    fun `a paused download is offered again, and says where it stopped`() {
        val subject = ReadAlongOffer.Paused(0.42, SIZE)
        assertEquals("Download Read-Along", subject.menuTitle)
        assertEquals("Paused · 42% of 312 MB", subject.menuSubtitle)
        assertEquals(ReadAlongOffer.Intent.DOWNLOAD, subject.intent)
        assertNull(subject.ringFraction)
        assertEquals("Paused · 42%", ReadAlongOffer.Paused(0.42, null).menuSubtitle)
    }

    @Test
    fun `nothing to offer is no row at all`() {
        assertNull(ReadAlongOffer.None.menuTitle)
        assertNull(ReadAlongOffer.None.menuSubtitle)
        assertNull(ReadAlongOffer.None.intent)
        assertNull(ReadAlongOffer.None.ringFraction)
    }

    // The tip's button and the notices

    @Test
    fun `the tip's button names the size, or just says Download`() {
        assertEquals("Download · 312 MB", offer().tipButtonTitle)
        assertEquals("Download", ReadAlongOffer.Available(null).tipButtonTitle)
        assertEquals("Download · 312 MB", ReadAlongOffer.Failed("x", SIZE).tipButtonTitle)
        assertEquals("Download · 312 MB", ReadAlongOffer.Paused(0.2, SIZE).tipButtonTitle)
    }

    @Test
    fun `a failure is said with its reason, without the Downloads screen's hint to tap`() {
        assertEquals(
            "Couldn't download the read-along. The server returned 500.",
            ReadAlongOffer.Failed("The server returned 500.", null).failureNotice,
        )
        assertEquals(
            "Couldn't download the read-along. The download was interrupted.",
            ReadAlongOffer.Failed("The download was interrupted. Tap to try again.", null).failureNotice,
        )
        assertEquals("Couldn't download the read-along.", ReadAlongOffer.Failed("Tap to try again.", null).failureNotice)
        assertEquals("Couldn't download the read-along.", ReadAlongOffer.Failed("", null).failureNotice)
        assertNull(offer().failureNotice)
        assertNull(ReadAlongOffer.Ready.failureNotice)
    }

    @Test
    fun `the words over the page when it arrives, and on the button beside them`() {
        assertEquals("Read-along ready", ReadAlongOffer.READY_NOTICE)
        assertEquals("Listen", ReadAlongOffer.LISTEN_TITLE)
    }

    private companion object {
        /** 312 MB as the size formatter counts it, the size the design is drawn with. */
        const val SIZE = 312_000_000L
    }
}

/** When the reader's tip about the read-along may show. Ported from `ReadAlongTipPolicyTests` in `ReadAlongOfferTests.swift`. */
class ReadAlongTipPolicyTest {
    private fun mayShow(
        offer: ReadAlongOffer = ReadAlongOffer.Available(312_000_000),
        tapToPlay: Boolean = true,
        dismissedAt: Double = 0.0,
        now: Double = NOW,
    ): Boolean = ReadAlongTipPolicy.mayShow(offer, tapToPlay, dismissedAt, now)

    @Test
    fun `an ebook with a read-along to fetch, the setting on and no quiet period - the tip may show`() {
        assertTrue(mayShow())
        assertTrue(mayShow(ReadAlongOffer.Available(null)))
    }

    @Test
    fun `no tip when there is nothing to offer`() {
        assertFalse(mayShow(ReadAlongOffer.None))
    }

    /** A state, not a timer: however long ago the tip was last dismissed. */
    @Test
    fun `a running or finished download never shows the tip`() {
        assertFalse(mayShow(ReadAlongOffer.Downloading(0.4, 4, 10)))
        assertFalse(mayShow(ReadAlongOffer.Downloading(0.0, 0, 0)))
        assertFalse(mayShow(ReadAlongOffer.Ready))
    }

    @Test
    fun `a download already asked for and waiting on Wi-Fi does not show the tip`() {
        assertFalse(mayShow(ReadAlongOffer.WaitingForWiFi("Waiting for Wi-Fi to download this.", null)))
    }

    @Test
    fun `a download that failed or was paused can be offered by the tip again`() {
        assertTrue(mayShow(ReadAlongOffer.Failed("The server returned 500.", null)))
        assertTrue(mayShow(ReadAlongOffer.Paused(0.4, null)))
    }

    @Test
    fun `no tip with double-tap to play switched off`() {
        assertFalse(mayShow(tapToPlay = false))
    }

    @Test
    fun `the quiet period is an hour from the dismissal, and ends on the hour`() {
        assertEquals(3_600.0, ReadAlongTipPolicy.QUIET_PERIOD, 0.0)
        assertFalse("dismissed this instant", mayShow(dismissedAt = NOW))
        assertFalse(mayShow(dismissedAt = NOW - 1))
        assertFalse(mayShow(dismissedAt = NOW - 3_599.9))
        assertTrue("the hour has ended", mayShow(dismissedAt = NOW - 3_600))
        assertTrue(mayShow(dismissedAt = NOW - 86_400))
    }

    @Test
    fun `there is no limit on dismissals - every hour's end offers the tip again`() {
        var dismissedAt = 0.0
        var now = NOW
        repeat(10) {
            assertTrue(mayShow(dismissedAt = dismissedAt, now = now))
            dismissedAt = now
            assertFalse(mayShow(dismissedAt = dismissedAt, now = now + 60))
            now += ReadAlongTipPolicy.QUIET_PERIOD
        }
    }

    @Test
    fun `a tip never dismissed has no quiet period`() {
        assertFalse(ReadAlongTipPolicy.isQuiet(dismissedAt = 0.0, now = NOW))
        assertFalse(ReadAlongTipPolicy.isQuiet(dismissedAt = -5.0, now = NOW))
    }

    /** Taken at its word, a dismissal from "tomorrow" would silence the tip for a day and an hour. */
    @Test
    fun `a dismissal stamped in the future, by a clock since set back, is not counted`() {
        assertFalse(ReadAlongTipPolicy.isQuiet(dismissedAt = NOW + 86_400, now = NOW))
        assertTrue(mayShow(dismissedAt = NOW + 86_400))
    }

    @Test
    fun `the quiet period does not make an offer out of nothing`() {
        assertFalse(mayShow(ReadAlongOffer.Ready, dismissedAt = NOW - 7_200))
        assertFalse(mayShow(ReadAlongOffer.None, dismissedAt = NOW - 7_200))
    }

    @Test
    fun `the dismissal is kept under the iPhone's key`() {
        assertEquals("issa.readAlongTip.dismissedAt", ReadAlongTipPolicy.DISMISSED_AT_KEY)
    }

    private companion object {
        const val NOW = 1_800_000_000.0
    }
}
