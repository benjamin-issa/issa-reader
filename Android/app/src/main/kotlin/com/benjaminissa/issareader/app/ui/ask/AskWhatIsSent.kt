package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.ui.Symbols

/**
 * One line of "What is sent when you ask", the section under the cards on
 * Settings › Ask AI: Swift's `AskSentFact`.
 *
 * The cards say where a question can go and name what each is sent in a
 * band. This is the same in one place and in sentences: what goes to each
 * place, what a question across a series, a follow-up and a spoken question
 * add to it, the one identifier that travels with a question, and what no
 * question takes with it. The section was added in 1.11.0 (79), when a
 * review found that nothing in Settings said a series question sends
 * passages from the earlier books as well.
 *
 * The order is the order the section is read in: the places first, as the
 * cards above list them, then what changes what they are sent, then what
 * never is. Swift's rows less the one for Apple's servers, which Android has
 * none of.
 *
 * @param tag the end of the row's test tag, `settings.ask.sent.<tag>`:
 *   Swift's raw value.
 */
enum class AskSentFact(val tag: String) {
    /** Answered here: Issa Reader sends nothing. */
    DEVICE("device"),
    ACCOUNTS("accounts"),
    SERIES("series"),

    /** A book added from the reader's files is asked about as any other is. */
    OWN_FILES("ownFiles"),
    FOLLOW_UP("followUp"),
    VOICE("voice"),

    /** The caching identifier OpenAI is sent with a question. */
    OPENAI_CODE("openAICode"),
    NEVER_SENT("neverSent"),
    ;

    fun text(noun: String = AskDevice.noun): String = when (this) {
        DEVICE -> AskAICopy.sentDevice(noun)
        ACCOUNTS -> AskAICopy.SENT_ACCOUNTS
        SERIES -> AskAICopy.sentSeries(noun)
        OWN_FILES -> AskAICopy.SENT_OWN_FILES
        FOLLOW_UP -> AskAICopy.SENT_FOLLOW_UP
        VOICE -> AskAICopy.sentVoice(noun)
        OPENAI_CODE -> AskAICopy.sentOpenAiCode(noun)
        NEVER_SENT -> AskAICopy.SENT_NEVER
    }

    /**
     * The places take their cards' icons, so a row is found from its card:
     * the lock of the phone's band, the key of the accounts' card. The rest
     * are the symbols the app already draws for the same things — the series
     * shelf's books, a file as On this phone draws one, the follow-ups' and
     * the microphone's own — and a tag for the code.
     */
    val symbol: Int
        get() = when (this) {
            DEVICE -> Symbols.lock
            ACCOUNTS -> Symbols.key
            SERIES -> Symbols.booksVertical
            OWN_FILES -> Symbols.doc
            FOLLOW_UP -> Symbols.bubbleLeft
            VOICE -> Symbols.micFill
            OPENAI_CODE -> Symbols.tag
            NEVER_SENT -> Symbols.minusCircle
        }

    companion object {
        /**
         * The rows the section shows on this phone, in order.
         *
         * Every row but two is true of any reader, connected to anything or
         * to nothing, so a reader sees what an account would be sent before
         * adding one. The two that depend on the phone follow what the app
         * shows of it, so the section never names something the reader
         * cannot meet.
         *
         * @param deviceAnswers whether the phone's card says it answers
         *   (`DeviceCardModel.available`): the card then says "Issa Reader
         *   sends nothing", and otherwise that Gemini Nano isn't available.
         * @param voiceOffered whether the phone has a speech recogniser of
         *   its own, which is the only one Ask by voice uses: without one no
         *   microphone is drawn anywhere, and no question can be spoken.
         */
        fun shown(deviceAnswers: Boolean, voiceOffered: Boolean): List<AskSentFact> = entries.filter { fact ->
            when (fact) {
                DEVICE -> deviceAnswers
                VOICE -> voiceOffered
                else -> true
            }
        }
    }
}

/**
 * The section's card: an icon and a sentence or two per row, as the cards
 * above it list what a place costs ([FactRow]), each sentence its own
 * TalkBack element. The icons are drawn in one box's width, so the sentences
 * share an edge.
 */
@Composable
internal fun AskWhatIsSentCard(facts: List<AskSentFact>, noun: String = AskDevice.noun, modifier: Modifier = Modifier) {
    // A card's own spacing between rows, wider than the 8 between a place
    // card's one-line facts: most of these wrap, and at 8 a row's second
    // line sat as close to the next row as to its own first.
    AskCard(modifier.testTag("settings.ask.sent")) {
        for (fact in facts) {
            FactRow(fact.symbol, fact.text(noun), textTag = "settings.ask.sent.${fact.tag}")
        }
    }
}
