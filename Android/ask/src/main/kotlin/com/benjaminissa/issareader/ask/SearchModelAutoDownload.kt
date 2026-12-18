package com.benjaminissa.issareader.ask

/**
 * When the on-device search model downloads without being asked (1.12.1):
 * Swift's `SearchModelAutoDownload`.
 *
 * The search model makes a question to one of the reader's own accounts
 * better, and is a large download, so it is fetched when the reader turns
 * such a place on, and not before. The rule is about one set: the places
 * that send a question somewhere, on while Ask is on (the *effective set*).
 * It fires when that set gains a member — an account connected or switched
 * on, or Ask itself switched on with one already on — and at no other time:
 *
 * - not at launch or after an update, where the first reading only sets the
 *   baseline ([before] is null);
 * - not for an edit to an account already in the set: a new key or model
 *   for it is the same member;
 * - not where the model cannot run, is installed, or is on its way;
 * - not after the reader removed it, or cancelled its download, until they
 *   tap Download again ([declined]).
 *
 * Pure: the coordinator observes the set and does what this says.
 */
object SearchModelAutoDownload {
    /** What the connection would cost, read at the moment the set gained a member. */
    enum class Network {
        /** Wi-Fi, or anything not metered. */
        UNMETERED,

        /** Mobile data, a hotspot, or a metered Wi-Fi. */
        METERED,

        /**
         * A metered network with Data Saver holding this app's background
         * data back (1.12.1): a download could not go on there once the reader
         * left the app, so there is no yes for them to give.
         */
        RESTRICTED,

        /** No connection at all. */
        OFFLINE,
    }

    enum class Decision {
        /** Nothing to do. */
        NOTHING,

        /** Start the download now, with no question: the connection costs the reader nothing. */
        START,

        /** Ask the reader first: Download now, or Wait for Wi-Fi. */
        ASK,

        /**
         * Queue it to start on Wi-Fi, with no question: there is no connection
         * to spend now, or none Data Saver lets a download use, and a download
         * that waits for Wi-Fi spends none of the reader's data.
         */
        WAIT_FOR_WIFI,
    }

    /**
     * What to do as the effective set moves from [before] to [after].
     *
     * @param before the set at the last reading, or null for the first one
     *   (a launch), which sets the baseline and decides nothing.
     * @param supported whether the model can run on this device.
     * @param installedOrDownloading whether it is installed, or a download is
     *   queued or running.
     * @param declined whether the reader removed it or cancelled its
     *   download since last tapping Download.
     */
    fun <T> decide(
        before: Set<T>?,
        after: Set<T>,
        supported: Boolean,
        installedOrDownloading: Boolean,
        declined: Boolean,
        network: Network,
    ): Decision {
        if (before == null) return Decision.NOTHING
        if ((after - before).isEmpty()) return Decision.NOTHING
        if (!supported || installedOrDownloading || declined) return Decision.NOTHING
        return when (network) {
            Network.UNMETERED -> Decision.START
            Network.METERED -> Decision.ASK
            Network.RESTRICTED, Network.OFFLINE -> Decision.WAIT_FOR_WIFI
        }
    }
}
