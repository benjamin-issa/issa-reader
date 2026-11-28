package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.ProviderKind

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
     * The promise under the switch: where the answer is worked out, and how
     * far it can be trusted. The iPhone's available-state footer, and — on
     * Android — the footer while the switch is off as well: nothing can be
     * asked of ML Kit until the reader turns Ask on, so there is nothing yet
     * to say about this phone in particular.
     */
    fun promise(noun: String = AskDevice.noun): String =
        "Questions answered on this $noun are not sent anywhere. While Ask is on, the on-device " +
            "model sends Google diagnostics about its own use, never your questions, the answers or your books. " +
            "Answers try to stay within what you've read, but they can contain spoilers and mistakes."

    /** The system is downloading the model on its own. The iPhone's `modelDownloading` sentence. */
    fun stillDownloading(noun: String = AskDevice.noun): String =
        "$ASSISTANT is still downloading its model to this $noun. Asking will work once it finishes."

    /** The app's own download of the model, with how far it has got when ML Kit has said. */
    fun downloading(fraction: Double?, noun: String = AskDevice.noun): String {
        val sentence = "$ASSISTANT is downloading to this $noun…"
        val percent = fraction?.takeIf { !it.isNaN() }?.coerceIn(0.0, 1.0)?.let { (it * 100).toInt() } ?: return sentence
        return "$sentence $percent%"
    }

    /** ML Kit's `NEEDS_SYSTEM_UPDATE`: the system's AI service is too old. The reader's to fix. */
    fun needsSystemUpdate(noun: String = AskDevice.noun): String =
        "$ASSISTANT needs a system update on this $noun before it can answer. Check for updates in Settings, then come back."

    /**
     * The Settings switch's own label, which the sentence below names. One
     * string, so a rename in Settings cannot leave the sheet pointing at a
     * switch that no longer exists.
     */
    const val SWITCH_TITLE = "Ask about your book"

    /**
     * How to take the button away again, said wherever the sheet explains why
     * it cannot answer yet. Swift's `AskDevice.hideButtonSentence`. Ask is off
     * until the reader turns it on here, so only a reader who did sees it, and
     * one whose phone is not ready yet needs the way out as much as the way on.
     */
    const val HIDE_BUTTON = "To hide the button, turn off $SWITCH_TITLE in Settings."

    /** What the sheet says while the model is downloading or downloadable: [stillDownloading] and the way out. */
    fun sheetStillDownloading(noun: String = AskDevice.noun): String = "${stillDownloading(noun)} $HIDE_BUTTON"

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
        "Your ChatGPT sign-in isn't on this $noun any more. Sign in again in Settings › Advanced."

    /**
     * The footer on a phone that cannot run Gemini Nano, where a reader's own
     * key is the only thing that answers. Swift's, about Apple Intelligence.
     *
     * @param chatGptPlans the providers among [providers] the reader asks
     *   through a ChatGPT sign-in, which is not a key and is not billed as one.
     */
    fun keysOnly(providers: List<ProviderKind>, noun: String = AskDevice.noun, chatGptPlans: Set<ProviderKind> = emptySet()): String =
        "This $noun can't run $ASSISTANT, so your questions and the text of the book up to where you've read are " +
            "sent to ${names(providers)}, using ${means(providers, chatGptPlans)}. ${whereKept(providers, chatGptPlans)} " +
            "Answers can contain spoilers and mistakes."

    /**
     * Said after the footer whenever a key is registered, or a ChatGPT
     * sign-in: where its questions go.
     */
    fun providerSentence(providers: List<ProviderKind>, chatGptPlans: Set<ProviderKind> = emptySet()): String {
        if (providers.isEmpty()) return ""
        val planned = providers.filter { it in chatGptPlans }
        // Nothing but a sign-in: no key to speak of.
        if (planned.size == providers.size) {
            return " Questions you send to ${names(providers)} go there with the text of the book up to where you've read, " +
                "using your ChatGPT plan. ${whereKept(providers, chatGptPlans)}"
        }
        return " Questions you send with ${means(providers, chatGptPlans)} go to ${names(providers)}, with the text of the book up to " +
            "where you've read. ${whereKept(providers, chatGptPlans)}"
    }

    /** What the reader asks with: a key, a ChatGPT plan, or one of each. */
    private fun means(providers: List<ProviderKind>, chatGptPlans: Set<ProviderKind>): String {
        val planned = providers.count { it in chatGptPlans }
        return when (planned) {
            0 -> "your own key"
            providers.size -> "your ChatGPT plan"
            else -> "your own key or ChatGPT plan"
        }
    }

    /** Where to change it: "Keys" while there are only keys, as it has always said. */
    private fun whereKept(providers: List<ProviderKind>, chatGptPlans: Set<ProviderKind>): String =
        if (providers.none { it in chatGptPlans }) "Keys are in Settings › Advanced." else "Accounts are in Settings › Advanced."

    /** "Anthropic", "Anthropic and OpenAI": `ListFormatter`'s English. */
    private fun names(providers: List<ProviderKind>): String {
        val names = providers.map { it.displayName }
        return if (names.size <= 2) names.joinToString(" and ") else names.dropLast(1).joinToString(", ") + " and " + names.last()
    }

    /**
     * The sheet, opened with the switch off. The iPhone's "Apple Intelligence
     * is turned off" sentence, about the app's own switch: on Android that is
     * the one thing between the reader and an answer.
     */
    const val TURNED_OFF = "Ask about your book is turned off. Turn it on in Settings, then come back."
}
