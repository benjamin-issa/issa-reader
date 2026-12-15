package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.OpenAiCompatibleThinking
import com.benjaminissa.issareader.ask.ProviderKind

/**
 * A sentence with links in it: the words in order, some of them a link.
 * [text] is what it says, read aloud and checked by the copy rules as one
 * sentence.
 */
data class LinkedSentence(val parts: List<Part>) {
    data class Part(val text: String, val url: String? = null)

    val text: String get() = parts.joinToString("") { it.text }
}

/**
 * Every word Ask AI's settings, its accounts and the Ask sheet's caption say,
 * from the design's copy deck (`COPY.md`, the Android column), in one place so
 * the screens cannot come to word one fact two ways — and so the copy rules
 * can be tested against all of it ([disclosures]).
 *
 * The rules, which every sentence here keeps: it says what Issa Reader sends
 * and to whom, or it points to a privacy policy. It never says what another
 * company does with what it is sent, and never promises that the book's
 * title, author or chapter names are left out.
 *
 * Curly apostrophes and the ellipsis character, as the deck writes them.
 */
object AskAICopy {
    // Shared pieces

    /** The green band: nothing is sent from this phone. */
    fun bandDevice(noun: String = AskDevice.noun): String = "Answered on this $noun. Issa Reader sends nothing."
    const val BAND_ACCOUNTS = "Sent to the account you ask with"
    fun bandProvider(kind: ProviderKind): String = "Sent to ${kind.nameInSentence} when you ask with it"
    const val BAND_CHATGPT = "Sent to OpenAI when you ask with ChatGPT"
    fun bandKey(kind: ProviderKind): String =
        if (kind == ProviderKind.OPENAI_COMPATIBLE) bandProvider(kind) else "Sent to ${kind.displayName} when you ask with this key"

    /** A reader's own server, by its address once one is typed. */
    fun bandServer(host: String): String = "Sent to $host when you ask with it"
    const val LABEL_QUESTION = "Your question"
    const val LABEL_BOOK = "The book so far"

    /**
     * The third thing a place can be sent (1.11.0), and the only one that
     * depends on how the question is asked: the label says so itself, since
     * the cards in Settings show it whatever book is open.
     */
    const val LABEL_EARLIER_BOOKS = "Earlier books, if you ask across the series"

    /**
     * "Governed by OpenAI’s privacy policy.", the policy linked. A reader's
     * own server has no policy the app can link: whoever runs it sets its
     * terms.
     */
    fun governedOne(kind: ProviderKind): LinkedSentence {
        val url = kind.privacyPolicyUrl ?: return LinkedSentence(listOf(LinkedSentence.Part(SERVER_GOVERNED_BY)))
        return LinkedSentence(
            listOf(
                LinkedSentence.Part("Governed by "),
                LinkedSentence.Part("${kind.displayName}’s privacy policy", url),
                LinkedSentence.Part("."),
            ),
        )
    }

    /**
     * The accounts card's: both policies, each linked by its company's name,
     * and the reader's own server, which the card lists too. Swift's card
     * names its server and leaves it out of this sentence (the review's
     * finding 13).
     */
    val governedAccounts: LinkedSentence = LinkedSentence(
        listOf(
            LinkedSentence.Part("Governed by "),
            LinkedSentence.Part("OpenAI’s", ProviderKind.OPENAI.privacyPolicyUrl),
            LinkedSentence.Part(" or "),
            LinkedSentence.Part("Anthropic’s", ProviderKind.ANTHROPIC.privacyPolicyUrl),
            LinkedSentence.Part(" privacy policy, or by whoever operates your own server."),
        ),
    )

    /** Google's privacy policy, which Gemini Nano is governed by as part of Android. */
    const val GOOGLE_PRIVACY_URL = "https://policies.google.com/privacy"

    /** The phone's card: Gemini Nano is Android's, and Google's policy governs it. */
    val governedGoogle: LinkedSentence = LinkedSentence(
        listOf(
            LinkedSentence.Part("Gemini Nano is part of Android, governed by "),
            LinkedSentence.Part("Google’s privacy policy", GOOGLE_PRIVACY_URL),
            LinkedSentence.Part("."),
        ),
    )

    const val BADGE_DEFAULT = "DEFAULT"
    const val SPOILERS = "Answers stay within what you’ve read, but they can include spoilers and mistakes."

    // 01 Settings row

    const val SETTINGS_HEADER = "Ask AI"
    const val SETTINGS_ROW = "Ask AI"
    fun settingsSubNone(noun: String = AskDevice.noun): String = "Answers on this $noun · Add ChatGPT or Claude"
    fun settingsSubDefault(place: String): String = "Starts with $place"
    const val SETTINGS_SUB_OFF = "Off"

    // 02–05 Ask AI page

    const val PAGE_TITLE = "Ask AI"
    /** The switch's title: the one string the sheet's sentences quote ([AskCopy.SWITCH_TITLE]). */
    const val MASTER_TITLE = AskCopy.SWITCH_TITLE
    const val MASTER_OFF_NOTE = "Turn on to see the Ask button while you read. Nothing is set up or sent until you do."
    const val DEFAULT_HEADER = "Start questions with"
    const val DEFAULT_ROW = "Default"
    const val DEFAULT_NONE = "None yet"
    const val DEFAULT_NOTE = "You can pick a different place each time you ask."
    fun defaultNoteNone(noun: String = AskDevice.noun): String = "Add an AI account to ask on this $noun."
    const val PLACES_HEADER = "Where answers come from"
    fun deviceTitle(noun: String = AskDevice.noun): String = "On this $noun"
    const val DEVICE_SUB = "Gemini Nano"
    const val DEVICE_TRAILING = "Always on"
    const val FACT_FREE = "Free"
    const val FACT_OFFLINE = "Works offline"
    const val DEVICE_UNAVAILABLE_TRAILING = "Unavailable"
    fun deviceUnavailableBand(noun: String = AskDevice.noun): String = "Gemini Nano isn’t available on this $noun."
    const val DEVICE_UNAVAILABLE_FACT = "You can still ask with your own AI account."
    const val ACCOUNTS_TITLE = "Your AI accounts"
    const val ACCOUNTS_SUB = "ChatGPT, OpenAI, Anthropic or your own server"

    /** Swift's "…, your API key, or your own server" no longer says a key is billed; this one still does. */
    const val ACCOUNTS_FACT_COST = "Uses your ChatGPT plan or your own server, or is billed to your API key"
    const val ACCOUNTS_FACT_FALLBACK = "If it can’t answer, you’re told. It’s never sent elsewhere."
    fun accountsNote(noun: String = AskDevice.noun): String = "Keys and sign-ins stay on this $noun. The switch decides which ones Ask offers."
    fun accountSubChatGpt(model: String): String = "ChatGPT account · $model"
    fun accountSubKey(model: String): String = "API key · $model"
    fun accountSubServer(host: String, model: String): String = "$host · $model"
    /**
     * Which places take follow-up questions (1.10.0): the reader's own
     * accounts do; Gemini Nano answers one question at a time.
     */
    const val FACT_FOLLOW_UPS = "Follow-up questions"
    const val FACT_ONE_QUESTION = "One question at a time"

    fun followUpFact(place: AskAnswerer): String = if (place == AskAnswerer.DEVICE) FACT_ONE_QUESTION else FACT_FOLLOW_UPS
    const val ACCOUNT_SIGN_IN_AGAIN = "Sign in again"
    const val ACCOUNT_KEY_AGAIN = "Enter key again"
    const val ACCOUNT_ADD = "Add"
    fun accountSwitch(kind: ProviderKind): String = "Use ${kind.nameInSentence} in Ask AI"

    // What is sent when you ask
    //
    // One row each, under the cards (`AskSentFact`), in the iPhone's words
    // wherever the phone does what the iPhone does. Every row says what
    // `AskEngine` and the two wires put in a request, and no more: a row the
    // code stops backing comes out, it is not softened. There is no row for
    // Apple's servers, which Android has none of.

    const val SENT_HEADER = "What is sent when you ask"

    /**
     * Android's own. The iPhone's says "nothing", of a model that is Apple's
     * and part of the system. Gemini Nano answers here too, but through ML
     * Kit, which reports diagnostics about its own use to Google
     * (`PRIVACY-ANDROID.md`), so the row says what the band above it says:
     * what Issa Reader sends.
     */
    fun sentDevice(noun: String = AskDevice.noun): String = "On this $noun: Issa Reader sends nothing. The answer is made here."

    /**
     * "The book", not passages of it: a reader's own account is sent
     * everything read so far, as far as the model's window takes it
     * (`AskProfile.provider(model, kind)`).
     */
    const val SENT_ACCOUNTS = "To your AI account: your question, and the book up to your place."

    /**
     * "Anywhere in": an earlier book is taken as read to its end
     * (`AskScope.Volume.earlier`), so the reader's place bounds the open book
     * and no other. "On this phone", not "downloaded": an earlier book added
     * from the reader's files counts as much as one downloaded from their
     * server.
     */
    fun sentSeries(noun: String = AskDevice.noun): String =
        "Across a series: passages from anywhere in the earlier books on this $noun, with their book numbers."

    /**
     * Nothing in Ask asks where a book came from: one the reader added from
     * their files is indexed, searched and sent as one from their server is.
     */
    const val SENT_OWN_FILES = "Books you added from your files are sent the same way when you ask about them."
    const val SENT_FOLLOW_UP = "In a follow-up: the earlier questions and answers of that conversation."

    /**
     * Android's own. The iPhone hears the microphone itself, and says the
     * audio isn't saved or sent. Here the system's recogniser on the phone
     * listens (`OnDeviceSpeech`) and hands back words: Issa Reader opens no
     * microphone and takes none of the audio, so the row says who turns it
     * into text and what Issa Reader does, and promises nothing for Android.
     * "Save", not "keep": that word is held back for what another company
     * does with what it is sent (`AskCopyRulesTest`).
     */
    fun sentVoice(noun: String = AskDevice.noun): String =
        "Spoken questions are turned into text on this $noun by Android’s speech recognition. Issa Reader doesn’t save or send the audio."

    /**
     * The identifier `AskCoordinator.bookCacheKey` makes and `OpenAiWire`
     * sends, with a key and with a ChatGPT plan alike. Anthropic is sent
     * none.
     */
    fun sentOpenAiCode(noun: String = AskDevice.noun): String =
        "OpenAI also gets a random caching code with each question, the same for one book while the app is open. " +
            "It’s made on this $noun and says nothing about you or the book."

    /**
     * Only what no request is ever built from: the reading boundary is a
     * clause of every read of the index, a series question opens the earlier
     * books of that series and no others, and neither wire is handed the
     * server or the session.
     */
    const val SENT_NEVER =
        "Never sent: anything past your place in the book you’re reading, any book outside its series, or your server’s address and sign-in."
    const val BETTER_HEADER = "Better answers"
    const val SKIP_PARATEXT_HEADER = "Book extras"
    const val SKIP_PARATEXT_TITLE = "Skip intros and previews"
    const val SKIP_PARATEXT_NOTE = "Leaves out introductions, character lists, glossaries and previews in the book you’re reading."

    // 06 Default picker

    const val PICKER_TITLE = "Start questions with"
    const val PICKER_INTRO = "You can pick a different place each time you ask."
    fun pickerChipDevice(noun: String = AskDevice.noun): String = "Answered on this $noun"
    fun pickerChipProvider(kind: ProviderKind): String = "Sent to ${kind.nameInSentence}"
    fun pickerChipServer(host: String): String = "Sent to $host"
    const val PICKER_OFF_SUB = "Turned off"
    const val CANCEL = "Cancel"
    const val OK = "OK"

    // 08 Add an AI account

    const val ADD_TITLE = "Add an AI account"
    const val ADD_INTRO = "Ask with a model from an account you already have."
    const val ADD_CHATGPT_TITLE = "ChatGPT account"
    const val ADD_CHATGPT_SUB = "Use your ChatGPT Plus or Pro plan. No key needed."
    fun addKeyTitle(kind: ProviderKind): String = if (kind == ProviderKind.OPENAI_COMPATIBLE) ADD_SERVER_TITLE else "${kind.displayName} API key"
    fun addKeySub(kind: ProviderKind): String =
        if (kind == ProviderKind.OPENAI_COMPATIBLE) ADD_SERVER_SUB else "Billed to your ${kind.displayName} account, per question."
    const val ANTHROPIC_WHY = "Claude needs an API key. Anthropic doesn’t let other apps sign in with a Claude plan."
    const val WHY = "Why?"
    const val WHY_URL = "https://code.claude.com/docs/en/legal-and-compliance"
    const val ADD_FOOTER = "Each one shows what it sends before you connect. ChatGPT and an OpenAI key can’t both be connected."
    const val REPLACES_CHATGPT = "Replaces your ChatGPT sign-in"
    const val REPLACES_KEY = "Replaces your OpenAI key"

    // 09–11 ChatGPT

    const val CHATGPT_TITLE = "ChatGPT"
    const val CHATGPT_INTRO = "Use your ChatGPT Plus or Pro plan for Ask AI."
    const val CHATGPT_FACT_COST = "Counts toward your ChatGPT plan’s usage limit"
    const val FACT_WHEN = "Only when you ask with it, or make it your default"
    fun chatGptFactSignIn(noun: String = AskDevice.noun): String = "Your sign-in stays on this $noun"
    const val CHATGPT_AGREE = "Agree and Sign In"
    const val USE_KEY_INSTEAD = "Use an API Key Instead"
    const val CHATGPT_FOOTER = "You’ll sign in on OpenAI’s website. Nothing about your books is sent until you ask."

    /** What Agree and Sign In agrees to: ChatGPT's sentence, as [keyConsent] is a key's. */
    fun chatGptConsent(noun: String = AskDevice.noun): String =
        "When you ask with ChatGPT, your question and the book up to your place are sent to OpenAI. ${consentSeries(noun)}"

    /** The second half of every consent: a question asked across a series. */
    private fun consentSeries(noun: String): String =
        "If you ask across a series, passages from the earlier books on this $noun are sent too."
    const val SIGNING_IN = "Signing in with ChatGPT…"
    const val SIGNING_IN_FOOTER = "Finish signing in on OpenAI’s website, then come back here."
    const val MODEL_TITLE = "Choose a model"
    const val MODEL_HEADER_PLAN = "Models your ChatGPT plan can use"
    const val MODEL_TESTED = "Tested with Issa Reader"

    /** The row the untested models are folded under. */
    const val MODEL_OTHERS = "Other models"
    const val MODEL_FOOTER_PLAN = "Larger models answer better and use more of your plan’s limit."
    const val MAKE_DEFAULT_TITLE = "Make it my default"

    /** @param name "ChatGPT", "OpenAI" or "Anthropic": what the reader is connecting. */
    fun makeDefaultSub(name: String): String = "Start new questions with $name."
    const val CHATGPT_CONNECT = "Connect ChatGPT"

    // 13–18 API keys

    fun keyTitle(kind: ProviderKind): String = if (kind == ProviderKind.OPENAI_COMPATIBLE) SERVER_TITLE else "${kind.displayName} API key"
    fun keyFactCost(kind: ProviderKind): String =
        if (kind == ProviderKind.OPENAI_COMPATIBLE) SERVER_FACT_COST else "Billed to your ${kind.displayName} account, per question"
    const val KEY_HEADER = "Your key"
    const val KEY_FIELD_LABEL = "API key"
    fun keyPlaceholder(kind: ProviderKind): String = when (kind) {
        ProviderKind.OPENAI -> "sk-proj-…"
        ProviderKind.ANTHROPIC -> "sk-ant-…"
        ProviderKind.OPENAI_COMPATIBLE -> "Leave blank if not required"
    }
    const val PASTE = "Paste"
    const val CHECK_KEY = "Check Key"

    /** Where to make a key, and that it stays here; "Get a key" linked to the provider's page. A server's has no link. */
    fun keyFooter(kind: ProviderKind, noun: String = AskDevice.noun): LinkedSentence {
        val url = getKeyUrl(kind) ?: return LinkedSentence(listOf(LinkedSentence.Part(serverFooter(noun))))
        return LinkedSentence(
            listOf(
                LinkedSentence.Part(
                    when (kind) {
                        ProviderKind.OPENAI -> "Create a key on the OpenAI platform, under API keys. It stays on this $noun. "
                        else -> "Create a key in the Claude Console, under API keys. It stays on this $noun. "
                    },
                ),
                LinkedSentence.Part(GET_KEY, url),
            ),
        )
    }
    const val GET_KEY = "Get a key"
    fun getKeyUrl(kind: ProviderKind): String? = when (kind) {
        ProviderKind.OPENAI -> "https://platform.openai.com/api-keys"
        ProviderKind.ANTHROPIC -> "https://platform.claude.com/docs/en/get-api-key"
        ProviderKind.OPENAI_COMPATIBLE -> null
    }
    const val HOW_TO_GET_KEY = "How to get a key"
    const val MODEL_HEADER_KEY = "Models your key can use"
    const val MODEL_FOOTER_KEY = "Larger models answer better and cost more per question."
    fun keyConsent(kind: ProviderKind, noun: String = AskDevice.noun): String = if (kind == ProviderKind.OPENAI_COMPATIBLE) {
        "When you ask with this server, your question and the book up to your place are sent to ${kind.nameInSentence}. ${consentSeries(noun)}"
    } else {
        "When you ask with this key, your question and the book up to your place are sent to ${kind.displayName}. ${consentSeries(noun)}"
    }
    const val KEY_AGREE = "Agree and Add Key"

    // A reader's own OpenAI-compatible server (1.12.0)

    const val ADD_SERVER_TITLE = "OpenAI-compatible server"
    const val ADD_SERVER_SUB = "Ollama, LM Studio, llama.cpp, OpenRouter or your own server."
    const val SERVER_TITLE = "OpenAI-compatible server"
    const val SERVER_ADDRESS_HEADER = "Server"
    const val SERVER_ADDRESS_FIELD = "Server address"

    /**
     * An address on the reader's network, not Swift's `localhost`: on a phone
     * that is the phone itself, and a server on the reader's computer is
     * reached by the computer's address.
     */
    const val SERVER_ADDRESS_PLACEHOLDER = "http://192.168.1.20:11434/v1"

    /** Android's own: what to type, since `localhost` means the phone here. */
    fun serverAddressHelp(noun: String = AskDevice.noun): String =
        "Use your computer’s address on your network, such as http://192.168.1.20:11434/v1. On this $noun, localhost is the $noun itself."
    const val SERVER_KEY_FIELD = "API key (optional)"
    const val SERVER_CHECK = "Connect"
    const val SERVER_MANUAL_PROCEED = "Enter Model ID Manually"
    fun serverFooter(noun: String = AskDevice.noun): String =
        "Works with Ollama, LM Studio, llama.cpp, OpenRouter and other Chat Completions servers. Any key you add stays on this $noun."
    const val SERVER_INVALID_URL = "Enter a valid http:// or https:// server address without embedded credentials."
    const val SERVER_HTTP_WARNING = "Plain http:// sends your question and book excerpts unencrypted across the network."
    const val SERVER_FACT_COST = "Runs on the server you choose, under its operator’s terms"
    const val SERVER_GOVERNED_BY = "Governed by whoever operates this server."
    fun serverConsent(host: String, noun: String = AskDevice.noun): String =
        "When you ask with this server, your question and the book up to your place are sent to $host. ${consentSeries(noun)}"
    const val SERVER_AGREE = "Agree and Add Server"
    const val SERVER_MANUAL_MODEL_HEADER = "Model ID"
    const val SERVER_MANUAL_MODEL_PLACEHOLDER = "e.g. qwen3:32b"
    const val SERVER_KEY_KEEP_PLACEHOLDER = "Leave blank to keep saved key"
    const val SERVER_CLEAR_SAVED_KEY = "Remove saved key"
    const val MODEL_HEADER_SERVER = "Models on this server"
    const val MODEL_FOOTER_SERVER = "Larger models answer better and may take longer on local hardware."
    const val MANAGE_SERVER_ADDRESS = "Server"
    const val MANAGE_SERVER_KEY_NONE = "None"
    const val MANAGE_THINKING = "Thinking"
    fun thinkingLabel(level: OpenAiCompatibleThinking): String = when (level) {
        OpenAiCompatibleThinking.SERVER_DEFAULT -> "Server default"
        OpenAiCompatibleThinking.LOW -> "Low"
        OpenAiCompatibleThinking.MEDIUM -> "Medium"
        OpenAiCompatibleThinking.HIGH -> "High"
        OpenAiCompatibleThinking.XHIGH -> "Extra high"
    }
    const val MANAGE_EDIT_SERVER = "Edit Server"
    const val MANAGE_REMOVE_SERVER = "Remove Server"

    /**
     * Swift's says the server's settings stay on the device. Android's
     * preferences go into the reader's backup, address and model with them;
     * only a key is sealed on this phone alone.
     */
    fun manageFooterServer(noun: String = AskDevice.noun): String =
        "Any key you add stays on this $noun only. The server’s address and model are included in this $noun’s backups."
    fun removeServerTitle(noun: String = AskDevice.noun): String = "Remove your AI server from this $noun?"
    const val REMOVE_SERVER_BODY = "Questions can't be sent there until you add it again."
    fun serverNotSaved(noun: String = AskDevice.noun): String = "Your AI server settings couldn't be saved on this $noun. Try again."

    /** What a question to a server that is not there any more says. */
    const val SERVER_MISSING = "Add your AI server in Settings › Ask AI."

    /**
     * What a question to a server whose key this phone can no longer read
     * says: the server is still added, so the reader is sent to enter its key
     * again, as Settings asks (`keyUnreadable`). Android's own; Swift says
     * [SERVER_MISSING] here.
     */
    fun serverKeyGone(noun: String = AskDevice.noun): String =
        "The key for your AI server can't be read on this $noun any more. Enter it again in Settings › Ask AI."

    /** A server's key as Manage shows it: its last three characters, and no guess at a prefix. */
    fun maskedServerKey(key: String): String {
        val trimmed = key.trim()
        return if (trimmed.length <= 6) "••••••" else "…${trimmed.takeLast(3)}"
    }

    // 20–22 Manage

    const val MANAGE_SUB_CHATGPT = "Signed in with ChatGPT"
    const val MANAGE_SUB_KEY = "API key"
    const val MANAGE_USE = "Use in Ask AI"
    const val MANAGE_DEFAULT = "Default"
    const val MANAGE_DEFAULT_YES = "Yes"
    const val MANAGE_MAKE_DEFAULT = "Make Default"
    const val MANAGE_MAKE_DEFAULT_OFF = "Turn it on first."
    const val MANAGE_ACCOUNT = "Account"
    const val MANAGE_KEY = "Key"
    const val MANAGE_MODEL = "Model"
    const val MANAGE_HEADER = "When you ask with it"
    const val SIGN_OUT_CHATGPT = "Sign out of ChatGPT"
    const val REPLACE_KEY = "Replace Key"
    const val REMOVE_KEY = "Remove Key"
    fun manageFooterSignIn(noun: String = AskDevice.noun): String = "Your sign-in stays on this $noun only."
    fun manageFooterKey(noun: String = AskDevice.noun): String = "Your key stays on this $noun only."
    const val SIGN_OUT_TITLE = "Sign out of ChatGPT?"
    const val SIGN_OUT_BODY = "Questions can’t be sent to OpenAI until you connect again."
    const val SIGN_OUT_CONFIRM = "Sign out"

    /** The removal's question, today's sentence: its first half the dialog's title. */
    fun removeKeyTitle(kind: ProviderKind, noun: String = AskDevice.noun): String =
        if (kind == ProviderKind.OPENAI_COMPATIBLE) removeServerTitle(noun) else "Remove the ${kind.displayName} key from this $noun?"

    /** And its second half, the dialog's body. */
    fun removeKeyBody(kind: ProviderKind): String =
        if (kind == ProviderKind.OPENAI_COMPATIBLE) REMOVE_SERVER_BODY else "Questions can't be sent to ${kind.displayName} until you add one again."

    /** A key as Manage shows it: its first characters and last three, never the whole. */
    fun maskedKey(key: String): String {
        val trimmed = key.trim()
        if (trimmed.length < 12) return "…"
        val head = when {
            trimmed.startsWith("sk-ant-") -> "sk-ant-"
            trimmed.startsWith("sk-proj-") -> "sk-proj-"
            else -> trimmed.take(3)
        }
        return "$head…${trimmed.takeLast(3)}"
    }

    // 26–27 Ask sheet

    const val ANSWER_WITH = "Answer with"
    const val MENU_DEFAULT_SUB = "Default"
    const val MENU_SETTINGS = "Ask AI Settings…"

    // The messages-style sheet (1.10.0): one field pinned at the foot, whose
    // placeholder says what Send will do.
    const val SHEET_FIELD_NEW = "Ask about the story so far…"
    /** Highlight-to-Ask (PR #27): the field with a passage from the page attached. */
    const val SHEET_FIELD_HIGHLIGHTED = "Ask about this selection…"
    const val SHEET_FIELD_FOLLOW_UP = "Ask a follow-up…"
    const val SHEET_FIELD_ANOTHER = "Ask a new question…"
    /** The strip's button that takes the attached passage off the question. */
    const val SHEET_CLEAR_HIGHLIGHT = "Remove selected text"
    const val SHEET_SEND = "Send"
    const val SHEET_SEND_FOLLOW_UP = "Send follow-up"
    const val SHEET_ASK_ANOTHER = "Ask another"
    const val SHEET_COPY = "Copy"
    const val SHEET_CANCEL = "Cancel"
    const val SHEET_WORKING_NOTE = "You can close this; you'll be told when the answer is ready."
    const val SHEET_CONVERSATION_FULL = "This conversation has reached the model's memory limit. Ask a new question to keep going."
    val SHEET_FOLLOW_UP_LIMIT: String
        get() = "This conversation has reached the ${AskJob.FOLLOW_UP_LIMIT} follow-up limit. Ask a new question to keep going."
    fun sheetAskOnDeviceInstead(noun: String = AskDevice.noun): String = "Ask on this $noun instead"
    fun sheetAnswerOnDevice(noun: String = AskDevice.noun): String = "Answer on this $noun"

    /** A follow-up the window could not hold at full quality. */
    const val SHEET_MEMORY_FULL_FAILURE =
        "This conversation has reached the model's memory limit, so this follow-up couldn't be answered at full quality."
    const val SHEET_NEW_CHAT = "Ask in a new chat"
    const val SHEET_TRY_AGAIN = "Try again"
    fun sheetYouAsked(question: String): String = "You asked: $question"

    /**
     * A question asked about a passage, as TalkBack hears its bubble: the
     * passage, then the question. Swift's bubble said "About highlighted
     * text, you asked: …" and never the passage itself (the 11 Dec review of
     * PR #27, finding 6). "Selected", as the strip's button says: "highlight"
     * is the selection menu's other button, which keeps a mark on the page.
     */
    fun sheetYouAsked(question: String, about: String?): String =
        if (about == null) sheetYouAsked(question) else "Selected text: $about\nYou asked: $question"

    /** What TalkBack calls the passage attached to the question being written. */
    fun sheetSelectedText(text: String): String = "Selected text: $text"
    const val CAPTION_CHATGPT = "Sent to OpenAI, using your ChatGPT plan"
    fun captionKey(kind: ProviderKind): String =
        if (kind == ProviderKind.OPENAI_COMPATIBLE) "Sent to ${kind.nameInSentence}" else "Sent to ${kind.displayName}, using your key"
    fun captionServer(host: String): String = "Sent to $host"
    const val NUDGE_TITLE = "Want stronger answers?"
    const val NUDGE_BODY = "Use your ChatGPT or Claude account."
    const val NUDGE_SET_UP = "Set Up"
    const val NUDGE_CLOSE = "Not now"

    // Series Ask (1.11.0): the earlier books of a series, and the card that
    // offers to download the ones that are not on the phone.
    const val SERIES_DOWNLOAD_ACTION = "Download"
    const val SERIES_DOWNLOAD_ALL_TITLE = "Ask across the series"
    fun seriesDownloadPartialTitle(books: String): String = "Include $books"
    const val SERIES_DOWNLOAD_NOT_DOWNLOADED = "Not downloaded"
    const val SERIES_DOWNLOADING_DETAIL = "You can still ask about this book."
    fun seriesDownloadAll(books: String): String = "Download $books to ask across the series"
    fun seriesDownloadPartial(books: String, count: Int): String = "Download $books to include ${if (count == 1) "it" else "them"}"
    fun seriesDownloading(books: String): String = "Downloading $books…"
    fun seriesDownloadFailed(books: String): String = "$books didn’t download."

    // Ask by voice (1.11.0)

    const val VOICE_PREPARING = "Starting microphone…"
    const val VOICE_LISTENING = "Listening…"
    const val VOICE_DOWNLOADING = "Preparing on-device speech…"
    const val VOICE_DIDNT_CATCH_THAT = "Didn’t catch that. Tap the mic to try again."
    fun voiceMicDenied(noun: String = AskDevice.noun): String =
        "Microphone access is turned off for Issa Reader. Turn it on in Settings on this $noun to ask by voice."
    const val VOICE_UNSUPPORTED = "On-device voice isn’t available for this language."

    /** Swift's names Apple's model; the one a phone downloads is Android's own. */
    const val VOICE_DOWNLOAD_FAILED = "Couldn’t download Android’s on-device speech model. Check your connection and try again."
    const val VOICE_AUDIO_UNAVAILABLE = "Couldn’t start the microphone right now."
    /**
     * The name of the sparkle's long press, and of the microphone. Swift
     * also words a hint for the press ("Hold to ask by voice"); TalkBack
     * makes its own from this label ("double-tap and hold to…").
     */
    const val VOICE_ACTION_LABEL = "Ask by voice"
    const val VOICE_STOP_LABEL = "Stop listening"
    const val VOICE_CANCEL_LABEL = "Cancel voice input"
    fun voiceOnDeviceNote(noun: String = AskDevice.noun): String = "Transcribed on this $noun"
    const val VOICE_OPEN_SETTINGS = "Open Settings"
    fun voiceDidYouMean(name: String): String = "Did you mean $name?"

    /**
     * Every sentence the screens can show that says where a question goes, or
     * what it is sent with, or whose policy governs it: the cards, the bands,
     * the consent screens, the sheet's captions, and the notes beside them.
     * What the copy rules are held to (`AskCopyRulesTest`).
     */
    fun disclosures(noun: String = AskDevice.noun): List<String> {
        val providers = ProviderKind.entries
        return listOf(
            bandDevice(noun), BAND_ACCOUNTS, BAND_CHATGPT, LABEL_QUESTION, LABEL_BOOK, LABEL_EARLIER_BOOKS,
            governedAccounts.text, governedGoogle.text, SPOILERS,
            settingsSubNone(noun), MASTER_OFF_NOTE, DEFAULT_NOTE, defaultNoteNone(noun),
            FACT_FREE, FACT_OFFLINE, deviceUnavailableBand(noun), DEVICE_UNAVAILABLE_FACT,
            ACCOUNTS_FACT_COST, ACCOUNTS_FACT_FALLBACK, accountsNote(noun),
            pickerChipDevice(noun), PICKER_INTRO, PICKER_OFF_SUB,
            ADD_INTRO, ADD_CHATGPT_SUB, ANTHROPIC_WHY, ADD_FOOTER, REPLACES_CHATGPT, REPLACES_KEY,
            CHATGPT_INTRO, CHATGPT_FACT_COST, FACT_WHEN, chatGptFactSignIn(noun), chatGptConsent(noun), CHATGPT_FOOTER, SIGNING_IN_FOOTER,
            MODEL_FOOTER_PLAN, MODEL_FOOTER_KEY,
            MANAGE_MAKE_DEFAULT_OFF, manageFooterSignIn(noun), manageFooterKey(noun), SIGN_OUT_BODY,
            CAPTION_CHATGPT, NUDGE_BODY,
            AskCopy.promise(noun),
            SearchModelCopy.factLeaves(noun), SearchModelCopy.FACT_TOKENS, SearchModelCopy.pageLeaves(noun),
            SearchModelCopy.PAGE_TOKENS, SearchModelCopy.SOURCE, SearchModelCopy.MOBILE_DATA_NOTE,
            SKIP_PARATEXT_NOTE,
            ADD_SERVER_SUB, bandServer("192.168.1.20:11434"), SERVER_GOVERNED_BY, serverFooter(noun), serverAddressHelp(noun),
            SERVER_INVALID_URL, SERVER_HTTP_WARNING, SERVER_FACT_COST, serverConsent("192.168.1.20:11434", noun),
            MODEL_FOOTER_SERVER, manageFooterServer(noun), removeServerTitle(noun), REMOVE_SERVER_BODY,
            captionServer("192.168.1.20:11434"), pickerChipServer("192.168.1.20:11434"), SERVER_MISSING, serverKeyGone(noun),
            SERIES_DOWNLOAD_ACTION, SERIES_DOWNLOAD_ALL_TITLE, seriesDownloadPartialTitle("Book 2"),
            SERIES_DOWNLOAD_NOT_DOWNLOADED, SERIES_DOWNLOADING_DETAIL, seriesDownloadAll("Books 1–3"),
            seriesDownloadPartial("Book 2", count = 1), seriesDownloadPartial("Books 1–2", count = 2),
            seriesDownloading("Books 1–3"), seriesDownloadFailed("Book 2"),
            VOICE_PREPARING, VOICE_LISTENING, VOICE_DOWNLOADING, VOICE_DIDNT_CATCH_THAT, voiceMicDenied(noun),
            VOICE_UNSUPPORTED, VOICE_DOWNLOAD_FAILED, VOICE_AUDIO_UNAVAILABLE, VOICE_ACTION_LABEL,
            VOICE_STOP_LABEL, VOICE_CANCEL_LABEL, VOICE_OPEN_SETTINGS, voiceOnDeviceNote(noun), voiceDidYouMean("Alice"),
            // Every row of "What is sent when you ask", whatever the phone shows.
            SENT_HEADER, sentDevice(noun), SENT_ACCOUNTS, sentSeries(noun), SENT_OWN_FILES, SENT_FOLLOW_UP, sentVoice(noun),
            sentOpenAiCode(noun), SENT_NEVER,
        ) + providers.flatMap { kind ->
            listOf(
                bandProvider(kind), bandKey(kind), governedOne(kind).text,
                pickerChipProvider(kind), addKeySub(kind), keyFactCost(kind), keyFooter(kind, noun).text,
                keyConsent(kind, noun), captionKey(kind), removeKeyTitle(kind, noun), removeKeyBody(kind),
            )
        }
    }
}
