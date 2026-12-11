package com.benjaminissa.issareader.core.download

import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.ByteCountText

/**
 * What the reader can offer about the read-along of a book it has open as
 * its ebook.
 *
 * Resume opens an ebook that is on the device rather than fetching the
 * read-along ([BookContentService.preferredReadingFormat]), so a reader can
 * be in a book whose narration is one download away and have no sign of it:
 * a double tap on a sentence does nothing, and nothing says why. This is the
 * reader's answer, as one row of its menu, a ring while the download runs,
 * and a tip.
 *
 * Here rather than in the view for the reason [BookPrimaryAction] is: every
 * case below is drawn by a view with no tests of its own, and the order the
 * cases are decided in is the part that goes wrong quietly.
 */
sealed interface ReadAlongOffer {
    /**
     * Nothing to offer: the read-along is what is open, the book came from
     * the reader's own files, or the server has no read-along to fetch.
     */
    data object None : ReadAlongOffer

    /** On the server and not here. [bytes] is null when the server did not say. */
    data class Available(val bytes: Long?) : ReadAlongOffer

    /**
     * Asked for and held back by the Wi-Fi-only preference, with the app's
     * own sentence saying so. It starts by itself when the connection allows.
     */
    data class WaitingForWiFi(val sentence: String, val bytes: Long?) : ReadAlongOffer

    /**
     * Arriving. One asked for and not yet started is this with nothing
     * written. [totalBytes] is zero when neither the transfer nor the server
     * says how much there is.
     */
    data class Downloading(val fraction: Double, val bytesWritten: Long, val totalBytes: Long) : ReadAlongOffer

    /**
     * Paused, which only the Downloads screen can do. Offered as a download
     * again, and asking picks it up where it stopped.
     */
    data class Paused(val fraction: Double, val bytes: Long?) : ReadAlongOffer

    /** On the device, with the ebook still open. */
    data object Ready : ReadAlongOffer

    /** The download stopped short. */
    data class Failed(val reason: String, val bytes: Long?) : ReadAlongOffer

    /** What the row does when it is chosen, so no view decides it. */
    enum class Intent { DOWNLOAD, CANCEL, SWITCH_TO_READ_ALONG }

    // Presentation

    /** The row's title in the reader's menu; null when there is no row. */
    val menuTitle: String?
        get() = when (this) {
            None -> null
            is Available, is WaitingForWiFi, is Paused, is Failed -> "Download Read-Along"
            is Downloading -> "Cancel Download"
            Ready -> "Switch to Read-Along"
        }

    /**
     * The line under the title: the size, how far the download has got, or
     * why it is waiting.
     *
     * A failure's is the size again. The reason was said over the page when
     * it happened, and the row is back to what it offered before.
     */
    val menuSubtitle: String?
        get() = when (this) {
            None, Ready -> null
            is Available -> bytes?.let(ByteCountText::text)
            is Failed -> bytes?.let(ByteCountText::text)
            is WaitingForWiFi -> sentence
            is Downloading -> when {
                // Not "0%": a fraction of zero is also what a stalled
                // transfer looks like, as the book screen's button has it.
                bytesWritten <= 0 -> "Read-along · Waiting…"
                totalBytes <= 0 -> "Read-along · ${ByteCountText.text(bytesWritten)}"
                else -> "Read-along · ${percent(fraction)}% of ${ByteCountText.text(totalBytes)}"
            }
            is Paused -> {
                val bytes = bytes
                if (bytes == null) "Paused · ${percent(fraction)}%" else "Paused · ${percent(fraction)}% of ${ByteCountText.text(bytes)}"
            }
        }

    /**
     * The tip's button: "Download · 312 MB", or "Download" when the server
     * did not say how large the read-along is.
     */
    val tipButtonTitle: String
        get() {
            val bytes = statedBytes ?: return "Download"
            return "Download · ${ByteCountText.text(bytes)}"
        }

    /** What choosing the row does; null when there is no row. */
    val intent: Intent?
        get() = when (this) {
            None -> null
            is Available, is WaitingForWiFi, is Paused, is Failed -> Intent.DOWNLOAD
            is Downloading -> Intent.CANCEL
            Ready -> Intent.SWITCH_TO_READ_ALONG
        }

    /**
     * How much of the ring around the menu button is drawn: null unless the
     * download is running.
     */
    val ringFraction: Double? get() = (this as? Downloading)?.fraction

    /**
     * What a screen reader adds to the menu button while the ring is drawn,
     * since the ring is a picture: "Read-along downloading, 42 percent".
     */
    val spokenProgress: String?
        get() {
            if (this !is Downloading) return null
            if (totalBytes <= 0) return "Read-along downloading"
            return "Read-along downloading, ${percent(fraction)} percent"
        }

    /**
     * What is said over the page when the download stops short.
     *
     * The transfer's own reason, without the "Tap to try again." some of
     * them end with: that is the Downloads screen's row speaking, and here a
     * tap only takes the notice down.
     */
    val failureNotice: String?
        get() {
            if (this !is Failed) return null
            val hint = "Tap to try again."
            var given = reason.trim()
            if (given.endsWith(hint)) given = given.dropLast(hint.length).trim()
            return if (given.isEmpty()) "Couldn't download the read-along." else "Couldn't download the read-along. $given"
        }

    private val statedBytes: Long?
        get() = when (this) {
            is Available -> bytes
            is WaitingForWiFi -> bytes
            is Paused -> bytes
            is Failed -> bytes
            is Downloading -> totalBytes.takeIf { it > 0 }
            None, Ready -> null
        }

    companion object {
        /**
         * What is said over the page when the download finishes while the
         * ebook is still open, and the button beside it.
         */
        const val READY_NOTICE = "Read-along ready"
        const val LISTEN_TITLE = "Listen"

        /**
         * Resolves the offer for an open book.
         *
         * @param isLocal the book came from the reader's own files, which
         *   have no server to fetch anything from.
         * @param opened the edition the reader has open; null before it has
         *   opened.
         * @param readaloudOnDevice by the app's own account of the disk,
         *   which counts an edition inside its undo window as gone.
         * @param state the read-along's transfer, if the download manager has
         *   one.
         * @param refusal the sentence the Wi-Fi-only preference refused it
         *   with.
         */
        fun resolve(
            book: Book,
            isLocal: Boolean,
            opened: BookContentService.Format?,
            readaloudOnDevice: Boolean,
            state: DownloadManager.State?,
            refusal: String?,
        ): ReadAlongOffer {
            if (isLocal || opened != BookContentService.Format.EBOOK || book.readaloud == null) return None
            val bytes = book.readaloud.fileSize?.takeIf { it > 0 }

            // A transfer in flight is said first, as on the book screen: it
            // is what is happening, whatever the server or the disk says
            // besides.
            when (state) {
                DownloadManager.State.Queued -> return Downloading(0.0, 0, bytes ?: 0)
                is DownloadManager.State.Downloading -> {
                    if (state.totalBytes > 0) {
                        return Downloading(clamped(state.fractionCompleted), state.bytesWritten, state.totalBytes)
                    }
                    // A response with no length: measured against the size
                    // the server gave for the edition, so the ring still has
                    // somewhere to go.
                    if (bytes == null) return Downloading(0.0, state.bytesWritten, 0)
                    return Downloading(clamped(state.bytesWritten.toDouble() / bytes.toDouble()), state.bytesWritten, bytes)
                }
                else -> Unit
            }

            // Before the server is asked anything. The copy here opens
            // whatever the server has since done with its own, as
            // `preferredReadingFormat` has it.
            if (readaloudOnDevice) return Ready
            if (!BookContentService.servesAlignedReadaloud(book)) return None

            // Newer than any state the manager still holds for the job: a
            // paused transfer resumed on a metered network is refused and
            // stays paused.
            if (refusal != null) return WaitingForWiFi(refusal, bytes)
            return when (state) {
                is DownloadManager.State.Paused -> Paused(clamped(state.fractionCompleted), bytes)
                is DownloadManager.State.Failed -> Failed(state.reason, bytes)
                // `Finished` with the file since removed lands here, and is a
                // download again.
                else -> Available(bytes)
            }
        }

        private fun clamped(fraction: Double): Double = if (fraction.isFinite()) fraction.coerceIn(0.0, 1.0) else 0.0

        private fun percent(fraction: Double): Int = (fraction * 100).toInt()
    }
}

/**
 * Whether the reader may show its tip about the read-along.
 *
 * The tip answers a burst of taps on a page that has nothing to play
 * (`FrustratedTapDetector`), and all of this has to hold first. A download
 * that is running or finished never shows it, however long ago it was last
 * dismissed: that is a state, not a timer.
 */
object ReadAlongTipPolicy {
    /**
     * How long the tip stays away after it is dismissed, by its close button,
     * a tap outside it, or its Download button, in seconds. There is no limit
     * on how often it can come back after that.
     */
    const val QUIET_PERIOD: Double = 3_600.0

    /**
     * Where the last dismissal is kept, in seconds since 1970; absent or zero
     * for a tip never dismissed.
     */
    const val DISMISSED_AT_KEY = "issa.readAlongTip.dismissedAt"

    /**
     * Whether the quiet period after a dismissal is still running.
     *
     * A dismissal stamped later than now is a clock that has been set back,
     * and is not counted: taken at its word it would silence the tip for as
     * long as the clock had moved.
     */
    fun isQuiet(dismissedAt: Double, now: Double): Boolean {
        if (!(dismissedAt > 0)) return false
        val elapsed = now - dismissedAt
        return elapsed >= 0 && elapsed < QUIET_PERIOD
    }

    /**
     * @param offer which carries the first three conditions: the ebook is
     *   open with the read-along not on the device, the server has one worth
     *   fetching, and no download of it is running.
     * @param tapToPlay "Double-tap a sentence to play it". With it off the
     *   taps were not asking for narration.
     */
    fun mayShow(offer: ReadAlongOffer, tapToPlay: Boolean, dismissedAt: Double, now: Double): Boolean {
        if (!tapToPlay || isQuiet(dismissedAt, now)) return false
        return when (offer) {
            is ReadAlongOffer.Available, is ReadAlongOffer.Paused, is ReadAlongOffer.Failed -> true
            // Waiting for Wi-Fi is a download already asked for: the tip's
            // button would be refused again, and the row says why it waits.
            ReadAlongOffer.None, is ReadAlongOffer.WaitingForWiFi, is ReadAlongOffer.Downloading, ReadAlongOffer.Ready -> false
        }
    }
}
