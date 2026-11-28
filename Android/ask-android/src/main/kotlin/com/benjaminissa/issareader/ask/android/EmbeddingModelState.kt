package com.benjaminissa.issareader.ask.android

/** Where the optional on-device search model stands: IssaAsk's `EmbeddingModelState`. */
sealed interface EmbeddingModelState {
    data object NotInstalled : EmbeddingModelState

    /** @param progress 0 to 1, in steps of a whole percent. */
    data class Downloading(val progress: Double) : EmbeddingModelState

    data object Ready : EmbeddingModelState

    /** @param message what to tell the reader: an [EmbeddingModelError.userFacingMessage]. */
    data class Failed(val message: String) : EmbeddingModelState

    val isReady: Boolean get() = this is Ready
}

/**
 * Everything the search model can fail with: `CoreMLEmbeddingModel.ModelError`,
 * and its sentences.
 *
 * [userFacingMessage] is a plain sentence for the reader. It never carries a
 * file name, a path or the runtime's own error text, as `AskFailure.message`
 * never does.
 *
 * [LiteRtEmbeddingModel.download] throws these as they are.
 * [LiteRtEmbeddingModel.embed] throws one as it is only for a text the engine
 * ran and failed on ([InferenceFailed]); a model that cannot work at all is
 * `:ask`'s `EmbeddingFault.Systemic`, which the index has to tell apart, with
 * one of these as its cause where there is a sentence to show.
 */
sealed class EmbeddingModelError(val userFacingMessage: String, cause: Throwable? = null) : Exception(userFacingMessage, cause) {
    /** The model's file is not on this device, or not all of it is. */
    class ModelNotInstalled : EmbeddingModelError("The on-device search model isn't downloaded yet.")

    /** Less free storage than the file and its headroom need. */
    class InsufficientStorage : EmbeddingModelError("Not enough free storage to download the search model.")

    /** The installed file is no longer the file that was verified. */
    class CorruptAsset : EmbeddingModelError("The search model files look damaged. Try downloading them again.")

    /** What was downloaded is not the pinned file: the wrong size, or the wrong SHA-256. */
    class ChecksumMismatch : EmbeddingModelError("The download didn't verify cleanly. Try again.")

    /**
     * The download stopped short. What had arrived is kept, and the next
     * attempt goes on from there.
     *
     * @param statusCode the server's answer, or null when there was none: a
     *   connection that dropped, timed out, or was sent somewhere unencrypted.
     */
    class DownloadFailed(val statusCode: Int? = null, cause: Throwable? = null) :
        EmbeddingModelError("Couldn't download the search model right now. Check your connection and try again.", cause)

    /** No route to the server at all. What had arrived is kept. */
    class Offline(cause: Throwable? = null) :
        EmbeddingModelError("No internet connection. Try again when you're back online.", cause)

    /**
     * The engine ran and failed on a text, or answered it with something that
     * is not a vector. Also the cause of an `EmbeddingFault.Unavailable` when
     * the engine would not load from a file that is intact.
     */
    class InferenceFailed(cause: Throwable? = null) : EmbeddingModelError("Couldn't run the on-device search model.", cause)

    /**
     * The model was removed while this download was running. Not a
     * cancellation, and not a failure to show: the reader asked for it.
     */
    class Withdrawn : EmbeddingModelError("Couldn't download the search model right now. Check your connection and try again.")

    companion object {
        /**
         * The failure with the reader's sentence behind [error]: [error]
         * itself, or the one an `EmbeddingFault.Unavailable` was thrown for,
         * wherever it sits in the cause chain. Null when there is none, as
         * for a model that was only unloaded.
         */
        fun behind(error: Throwable): EmbeddingModelError? =
            generateSequence(error) { it.cause.takeIf { cause -> cause !== it } }.take(8).filterIsInstance<EmbeddingModelError>().firstOrNull()
    }
}
