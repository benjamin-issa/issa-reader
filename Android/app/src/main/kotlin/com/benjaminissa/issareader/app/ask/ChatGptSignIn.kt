package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.ask.AnswerModel
import com.benjaminissa.issareader.ask.OpenAiOAuth
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.ask.OpenAiTokenProvider
import com.benjaminissa.issareader.ask.ProviderAnswerModel
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ProviderToken

/**
 * The reader's browser, shown OpenAI's sign-in page and waited on until it
 * comes back: Swift's `OpenAIBrowserAuth`. The app's is
 * `platform.OpenAiBrowserAuth`; a test's answers from a script.
 */
fun interface OpenAiSignInBrowser {
    /**
     * @param hostId this device's name for OpenAI ([AIKeys.openAiHostId]).
     * @param existingClientId the client id an earlier sign-in here was issued, or null for a first.
     * @param onAnswered called once OpenAI has sent the browser back — with a
     *   code or with a refusal — before either is acted on. A sign-in that
     *   ends without it was never answered: the reader closed the page, or
     *   the wait ran out.
     * @return the session OpenAI issued. Nothing has been stored. Returned
     *   even to a caller cancelled while the code was being traded: the
     *   session exists by then, and what becomes of it is the caller's to
     *   decide.
     * @throws OpenAiOAuth.Failure
     */
    suspend fun signIn(hostId: String, existingClientId: String?, onAnswered: () -> Unit): OpenAiOAuthSession
}

/**
 * What Sign in with ChatGPT is made of, each part a test's to replace: the
 * app's are the real ones.
 *
 * @param browser null where there is no browser to show — a coordinator built
 *   for a test that is not about signing in.
 * @param makeTokenProvider the one provider of bearer tokens for a sign-in,
 *   given what forgets a client id OpenAI no longer knows and what saves a
 *   renewed session.
 * @param makeModel the model that asks through the reader's plan.
 * @param catalog the models the plan can use, read with the sign-in's token.
 */
class ChatGptSignIn(
    val browser: OpenAiSignInBrowser? = null,
    val makeTokenProvider: (
        session: OpenAiOAuthSession,
        onClientUnknown: suspend () -> Unit,
        onUpdate: suspend (OpenAiOAuthSession) -> Unit,
    ) -> OpenAiTokenProvider =
        { session, onClientUnknown, onUpdate -> OpenAiTokenProvider(session, onClientUnknown = onClientUnknown, onUpdate = onUpdate) },
    val makeModel: (ProviderModel, ProviderToken) -> AnswerModel =
        { model, token -> ProviderAnswerModel(ProviderKind.OPENAI, model, tokenProvider = token) },
    val catalog: suspend (ProviderToken) -> List<ProviderModel> = { token -> ProviderCatalog.models(tokenProvider = token) },
)

/**
 * A ChatGPT sign-in that has been started and not yet agreed to.
 *
 * Held by the coordinator, in memory only, and not by the screen: the browser
 * is in front while it runs, and a screen rebuilt on the way back — the phone
 * turned while the reader typed their password — must find the sign-in it
 * started, not start again. Nothing of it is stored until the reader agrees.
 */
sealed interface PendingSignIn {
    /** The browser is open, or the code is being traded for tokens. */
    data object SigningIn : PendingSignIn

    /** OpenAI issued a session: the reader chooses a model from [models] and is asked to agree. */
    class Ready(val session: OpenAiOAuthSession, val models: List<ProviderModel>) : PendingSignIn

    /** It did not finish, and [message] says why. */
    data class Failed(val message: String) : PendingSignIn
}
