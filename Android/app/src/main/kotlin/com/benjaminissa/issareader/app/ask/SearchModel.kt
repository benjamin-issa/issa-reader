package com.benjaminissa.issareader.app.ask

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import com.benjaminissa.issareader.ask.EmbeddingModel
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.ask.android.LiteRtEmbeddingModel
import com.benjaminissa.issareader.core.model.ByteCountText
import kotlinx.coroutines.flow.StateFlow
import kotlin.time.Duration

/**
 * The optional on-device search model, as the app's own objects see it:
 * [LiteRtEmbeddingModel]'s installation, download and memory, behind an
 * interface so the coordinator, the scheduler and the download's worker can be
 * held to their rules by suites that have no runtime to load.
 *
 * One per process, as the model itself is.
 */
interface SearchModel {
    /** What questions and the index embed with. Only to be used while [state] is ready. */
    val embedder: EmbeddingModel

    /** Whether the runtime can run in this process at all. Where it cannot, the model is never offered. */
    val isSupported: Boolean

    /** The size of the download, for the screens that offer it. */
    val downloadBytes: Long

    /** Where the model stands: what is on disk, and a download while this process runs one. */
    val state: StateFlow<EmbeddingModelState>

    /** Whether the verified file is in place. Reads the disk. */
    fun isInstalledOnDisk(): Boolean

    /** Deletes a half-finished download too old, or of the wrong file, to continue. */
    suspend fun discardStaleDownload()

    /** Reads the disk again, which also clears a failure. Leaves a running download's progress alone. */
    fun refreshState(): EmbeddingModelState

    /**
     * Downloads, verifies and installs the file; returns once it is in place.
     * Cancelling it stops the download and keeps what had arrived, and the
     * next call goes on from there.
     */
    suspend fun download(onProgress: ((Double) -> Unit)? = null)

    /** Unloads the model and deletes its file and anything half-downloaded. */
    suspend fun remove()

    /** Whether the model is loaded. */
    val isResident: Boolean

    /** Loads the model ahead of the first question. False when it is not installed or would not load. */
    suspend fun prewarm(): Boolean

    /** Drops the loaded model at once. */
    fun unload()

    /** Drops the loaded model if nothing has used it for [idleFor] and nothing is using it now. */
    fun unloadIfIdle(idleFor: Duration): Boolean
}

/** The real one: EmbeddingGemma on LiteRT-LM. */
class LiteRtSearchModel(private val model: LiteRtEmbeddingModel) : SearchModel {
    override val embedder: EmbeddingModel get() = model
    override val isSupported: Boolean = LiteRtEmbeddingModel.isSupportedOnThisDevice()
    override val downloadBytes: Long get() = LiteRtEmbeddingModel.TOTAL_DOWNLOAD_BYTES
    override val state: StateFlow<EmbeddingModelState> get() = model.state
    override fun isInstalledOnDisk(): Boolean = model.isInstalledOnDisk()
    override suspend fun discardStaleDownload() = model.discardStaleDownload()
    override fun refreshState(): EmbeddingModelState = model.refreshState()
    override suspend fun download(onProgress: ((Double) -> Unit)?) = model.download(onProgress)
    override suspend fun remove() = model.remove()
    override val isResident: Boolean get() = model.isResident
    override suspend fun prewarm(): Boolean = model.prewarm()
    override fun unload() = model.unload()
    override fun unloadIfIdle(idleFor: Duration): Boolean = model.unloadIfIdle(idleFor)
}

/**
 * The search model's download, as work that outlives the screen and the
 * process: [SearchModelDownloadWork] on a phone, a script in a suite.
 */
interface SearchModelDownloads {
    /**
     * Whether a download is queued or running, in this process or carried on
     * from an earlier one. Stays true between an attempt that failed and the
     * one that will follow it.
     */
    val isActive: StateFlow<Boolean>

    /**
     * Whether the last download gave up on something waiting will not mend:
     * no room, a file that failed its checks, a refusal that is not about the
     * network. Set before [isActive] goes false, so whatever reads that the
     * download is over can find why; false again from the next [start]. A
     * connection that dropped, a worker Android stopped, the reader's Cancel
     * and a removal are none of these (1.12.1).
     */
    val failedForGood: StateFlow<Boolean>

    /**
     * Queues the download. One at a time: asked again while one is queued or
     * running, it is that one.
     *
     * @param overMeteredNetwork whether the reader agreed to spend metered
     *   data on it. A download begun on Wi-Fi was never asked about mobile
     *   data, and waits for an unmetered network if the Wi-Fi goes.
     */
    fun start(overMeteredNetwork: Boolean)

    /**
     * The reader's Cancel: stops the download, waits for the attempt that was
     * running to unwind, and frees what had arrived. A download that had
     * already finished is left installed.
     */
    suspend fun cancel()
}

/**
 * What the connection a download would go over costs the reader, read at the
 * moment they tap: Swift's `NetworkCost`.
 *
 * The three are told apart because they ask for different things. With no
 * network nothing is started and the row says so; on a metered one the reader
 * is asked first; and with Data Saver holding background data back on that
 * metered network the download is not started either, because the reader has
 * told the system not to spend their data and a download that stalls when
 * they leave the app is worse than one that says why it has not begun.
 */
data class NetworkCost(
    val isOnline: Boolean = true,
    /** Mobile data, a hotspot, or Wi-Fi the reader marked as metered. */
    val isMetered: Boolean = false,
    /** Data Saver is on, this app is not exempt, and the network is metered. */
    val restrictsBackgroundData: Boolean = false,
) {
    companion object {
        /** The network the system would use now. */
        fun current(context: Context): NetworkCost {
            val manager = context.getSystemService(ConnectivityManager::class.java) ?: return NetworkCost()
            val capabilities = manager.getNetworkCapabilities(manager.activeNetwork)
            val online = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
            val metered = online && manager.isActiveNetworkMetered
            return NetworkCost(
                isOnline = online,
                isMetered = metered,
                restrictsBackgroundData = metered &&
                    manager.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED,
            )
        }
    }
}

/**
 * Everything the app says about the search model, in one place so the row,
 * its dialogs, the notification and the suites share the shipped words.
 * Swift's sentences, with the Android download's size.
 */
object SearchModelCopy {
    const val TITLE = "On-device search model"

    /** The notification's title while the download runs. */
    const val DOWNLOADING = "Downloading search model…"

    // The card on the Ask AI page and its "How it works" page, in the
    // design's copy deck's words.

    /** "164.6 MB · one-time download", under the card's title before there is a model. */
    fun subtitle(size: String): String = "$size · one-time download"
    const val RECOMMENDED = "Recommended"
    const val FACT_PASSAGES = "Finds the passages a question needs, for better answers"
    fun factLeaves(noun: String = AskDevice.noun): String = "Runs on this $noun. Doesn’t change what can leave it."
    const val FACT_TOKENS = "Can use fewer of your AI account’s tokens"
    fun downloadPill(size: String): String = "Download · $size"
    const val HOW_IT_WORKS = "How it works"
    const val PAGE_TITLE = "Search model"
    const val PAGE_PASSAGES = "Prepares your books so Ask AI can find the passages a question needs."
    const val PAGE_BETTER = "Better passages, better answers. Issa Reader recommends it."
    fun pageLeaves(noun: String = AskDevice.noun): String = "Runs on this $noun. It doesn’t change what can leave it."
    const val PAGE_TOKENS = "With your own AI account, it can use fewer tokens on long books."
    const val SIZE = "Size"
    const val ONE_TIME = "One-time download"
    const val SOURCE = "From Google Play, or from Issa Reader’s GitHub releases."
    const val MOBILE_DATA_NOTE = "On mobile data, you’ll be asked first."

    /** The card while the download runs. */
    const val DOWNLOADING_ROW = "Downloading…"

    /** The card while a book is being indexed with the model. */
    const val PREPARING = "Indexing this book for search"
    const val FAILED = "Couldn’t download"
    const val READY = "Ready"
    const val REMOVE = "Remove"
    const val CANCEL = "Cancel"
    const val TRY_AGAIN = "Try again"

    const val REMOVE_TITLE = "Remove on-device search model?"

    const val MOBILE_DATA_TITLE = "Download over mobile data?"
    const val MOBILE_DATA_CONFIRM = "Download"

    /** The model's own sentence for no route at all, said before anything is started too. */
    const val OFFLINE = "No internet connection. Try again when you're back online."

    /** "Wi‑Fi" with a non-breaking hyphen, so the word is never split across two lines of a narrow row. */
    const val DATA_SAVER = "Data Saver is on. Turn it off or join Wi‑Fi to download the search model."

    /** What a screen reader calls the reader's mark while a book is being caught up. */
    const val INDEXING = "Indexing book for search"

    /** "164.6 MB", by the formatter every other size in the app is written with. */
    fun size(bytes: Long): String = ByteCountText.text(bytes)

    fun download(size: String): String = "Download ($size)"

    fun percent(progress: Double): String = "${Math.round(progress.coerceIn(0.0, 1.0) * 100)}%"

    /**
     * What removing the model means (1.12.1): what it did, where questions
     * go without it, the room it gives back, and that it stays away until
     * Download is tapped, since nothing else will fetch it again.
     */
    fun removeMessage(size: String, noun: String = AskDevice.noun): String =
        "Ask AI uses it to find the parts of a book a question needs. Without it, questions use keyword search. " +
            "Removing it frees $size on this $noun, and it won’t download again unless you tap Download."

    /**
     * The card's ready state, saying why the model is there (1.12.1): it may
     * have come on its own, with an account, and a reader who did not tap
     * Download should be able to tell what it is for.
     */
    fun readyWhy(noun: String = AskDevice.noun): String =
        "Helps Ask AI find the parts of a book a question needs. It runs on this $noun."

    /**
     * The line on each screen that connects an account (1.12.1): connecting
     * one downloads the model, on Wi-Fi, with no further question.
     */
    fun disclosure(size: String): String = "Also downloads the on-device search model ($size) on Wi-Fi. You can remove it in Ask AI."

    /** The card while an automatic download waits for Wi-Fi, or to go on after stopping short. */
    const val WAITING = "Waiting for Wi-Fi"

    /** The question when an account is turned on away from Wi-Fi (1.12.1). */
    const val AUTO_TITLE = "Download the search model now?"
    fun autoMessage(size: String): String = "The search model is $size. You’re not on Wi-Fi, so downloading it now will use your mobile data."
    const val DOWNLOAD_NOW = "Download now"
    const val WAIT_FOR_WIFI = "Wait for Wi-Fi"

    fun removeConfirm(size: String): String = "Remove ($size)"

    fun mobileDataMessage(size: String): String =
        "The search model is $size. Downloading it now will use your mobile data."

    /** What the row says in place of "Ready" for a model on a device that cannot run it: it is there to be removed. */
    fun notUsed(noun: String = AskDevice.noun): String = "Not used on this $noun"
}
