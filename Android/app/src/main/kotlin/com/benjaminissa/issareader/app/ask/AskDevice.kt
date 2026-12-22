package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.ask.AskFailure

/**
 * "phone" or "tablet" — the machine the reader is holding.
 *
 * Every sentence this feature shows names it, because "this device" reads as a
 * support article and the promise being made is about *their* machine. The
 * same noun the local books' copy uses ([LocalDevice]), set at launch from the
 * screen's smallest width: Swift's `AskDevice.noun`, which says "iPad" on an
 * iPad.
 */
object AskDevice {
    val noun: String get() = LocalDevice.noun
}

/**
 * The feature's sentences about whether this machine can answer, in one place
 * so the sheet and the settings section cannot come to word the same fact
 * differently. Swift's, with Apple Intelligence as Gemini Nano.
 */
object AskCopy {
    /** What the model is called to a reader. */
    const val ASSISTANT = AskFailure.ASSISTANT

    /**
     * The promise about this phone: where the answer is worked out, whose
     * policy governs the model, and how far it can be trusted. The phone's
     * card says the first two (`AskAISettingsPage`), and the switch the last.
     *
     * It once described what Google's diagnostics hold. That is Google's to
     * say, not this app's: the design's rule is to say what Issa Reader sends
     * and point at the policy that governs the rest.
     */
    fun promise(noun: String = AskDevice.noun): String =
        "${AskAICopy.bandDevice(noun)} ${AskAICopy.governedGoogle.text} ${AskAICopy.SPOILERS}"

    /** The system is downloading the model on its own. The iPhone's `modelDownloading` sentence. */
    fun stillDownloading(noun: String = AskDevice.noun): String =
        "$ASSISTANT is still downloading its model to this $noun. Asking will work once it finishes."

    /** The app's own download of the model, with how far it has got when ML Kit has said. */
    fun downloading(fraction: Double?, noun: String = AskDevice.noun): String {
        val sentence = "$ASSISTANT is downloading to this $noun…"
        val percent = fraction?.takeIf { !it.isNaN() }?.coerceIn(0.0, 1.0)?.let { (it * 100).toInt() } ?: return sentence
        return "$sentence $percent%"
    }

    /**
     * The model is not here and nothing is fetching it, because the reader's
     * questions go to an account of theirs (1.13.0). What would bring it is
     * said with it, since choosing this phone starts a download.
     */
    fun notDownloaded(noun: String = AskDevice.noun): String =
        "$ASSISTANT isn't on this $noun yet. It downloads when you choose this $noun to answer."

    /** ML Kit's `NEEDS_SYSTEM_UPDATE`: the system's AI service is too old. The reader's to fix. */
    fun needsSystemUpdate(noun: String = AskDevice.noun): String =
        "$ASSISTANT needs a system update on this $noun before it can answer. Check for updates in Settings, then come back."

    /**
     * The Settings switch's own label, which the sentence below names. One
     * string, so a rename in Settings cannot leave the sheet pointing at a
     * switch that no longer exists.
     */
    const val SWITCH_TITLE = "Ask AI about your books"

    /**
     * How to take the button away again, said wherever the sheet explains why
     * it cannot answer yet. Swift's `AskDevice.hideButtonSentence`. Ask is off
     * until the reader turns it on here, so only a reader who did sees it, and
     * one whose phone is not ready yet needs the way out as much as the way on.
     */
    const val HIDE_BUTTON = "To hide the button, turn off $SWITCH_TITLE in Settings."

    /** What the sheet says while the model is downloading: [stillDownloading] and the way out. */
    fun sheetStillDownloading(noun: String = AskDevice.noun): String = "${stillDownloading(noun)} $HIDE_BUTTON"

    /** What the sheet says while the model is not here and not on its way: [notDownloaded] and the way out. */
    fun sheetNotDownloaded(noun: String = AskDevice.noun): String = "${notDownloaded(noun)} $HIDE_BUTTON"

    /** What the sheet says when the system needs an update: [needsSystemUpdate] and the way out. */
    fun sheetNeedsSystemUpdate(noun: String = AskDevice.noun): String = "${needsSystemUpdate(noun)} $HIDE_BUTTON"

    /** This hardware will never run it. */
    fun unsupported(noun: String = AskDevice.noun): String =
        "This $noun can't run $ASSISTANT, so asking isn't available here."

    /**
     * A question for a reader who signed in with ChatGPT here, and whose
     * session this phone can no longer read. Not "add a key": they never had
     * one.
     */
    fun signInGone(noun: String = AskDevice.noun): String =
        "Your ChatGPT sign-in isn't on this $noun any more. Sign in again in Settings › Ask AI."

    /**
     * The sheet, opened with the switch off. The iPhone's "Apple Intelligence
     * is turned off" sentence, about the app's own switch: on Android that is
     * the one thing between the reader and an answer.
     */
    const val TURNED_OFF = "$SWITCH_TITLE is turned off. Turn it on in Settings, then come back."
}
