package com.benjaminissa.issareader.ask

/**
 * How the engine asks one model: what it is told, how much of the book it is
 * shown and in what shape, and how hard it should think.
 *
 * Swift's `AskProfile`. The search tool is a reader's own provider's alone:
 * ML Kit has no tool calling, so Gemini Nano's profile never offers it.
 *
 * Every field of [DEVICE] is what shipped before 1.8.0, so the device's engine
 * is unchanged.
 */
data class AskProfile(
    /** For the log — never shown to a reader. */
    val name: String,
    /** The model's instructions. The question never goes here (it is the prompt's). */
    val instructions: String = AskPromptBuilder.instructions,
    /**
     * Whether the model may call `searchBook` — only ever a model that runs
     * its own tool loop ([AnswerModel.runsItsOwnToolLoop]).
     */
    val usesSearchTool: Boolean = AskEngine.usesSearchTool,
    /**
     * How many excerpts retrieval may hand the builder. Null scales with the
     * model's window ([AskRetriever.Limits.excerpts]).
     */
    val excerptLimit: Int? = null,
    /** How many of the passages just read are added behind what the search found. */
    val recencyPassages: Int = AskRetriever.Limits.recencyPassages,
    /**
     * The most tokens of excerpts a prompt may carry. Null grows with the
     * window from the 4K tuning ([AskPromptBuilder.Budget.passageCeiling]).
     */
    val passageCeiling: Int? = null,
    /** The answer's own budget. */
    val responseTokens: Int = AskPromptBuilder.Budget.responseTokens,
    /** How hard a model that can reason should think. Ignored by one that cannot. */
    val reasoning: AskGenerationOptions.Reasoning? = null,
    /** What of the book the model is shown. */
    val shape: ContextShape = ContextShape.PASSAGES,
    /**
     * Whether the excerpts are scrubbed of the book's title page, its chapter
     * headings and its authors' names before they are sent
     * ([BookIdentityScrubber]). On for a reader's own provider; Gemini Nano's
     * prompts are unchanged.
     */
    val scrubsBookIdentity: Boolean = false,
    /** The most tokens of book [ContextShape.EVERYTHING_READ] may send. */
    val everythingReadCeiling: Int = 0,
    /** How the excerpts and the question are laid out ([AskPromptBuilder.PromptStyle]). */
    val promptStyle: AskPromptBuilder.PromptStyle = AskPromptBuilder.PromptStyle.PLAIN,
    /** The rules said again after the question, for a style that wants them. */
    val reminder: String? = null,
    /** Semantic-span retrieval laid over this profile; null is the keyword retrieval alone. */
    val semantic: SemanticOptions? = null,
    /** The `reasoning_effort` a reader chose for their own server, or null for its default. */
    val reasoningEffort: String? = null,
) {
    /**
     * On-device semantic retrieval, layered onto a profile rather than
     * replacing it.
     *
     * An overlay, so that whenever a book's embeddings are still catching up
     * (more than [SemanticRetriever.Limits.inlineEmbeddingCap] spans of what
     * has been read) or the embedder fails, the engine falls straight back to
     * the profile underneath, every field of it as it was: everything read
     * and the search for a provider, the fifteen excerpts and twelve recent
     * passages on the device.
     */
    data class SemanticOptions(
        /** How many spans a question is given. Null takes the profile's own excerpt limit. */
        val excerptLimit: Int? = null,
        /** The most tokens of spans a prompt may carry. Null takes the profile's own ceiling. */
        val passageCeiling: Int? = null,
        /** How many of the last spans in the reader's chapter are always sent. */
        val recencySpans: Int = 3,
        /** How many spans either side of a top hit come with it. */
        val neighbourRadius: Int = 1,
    ) {
        companion object {
            /**
             * For a 4K on-device window. No neighbours, so all ten slots go to
             * distinct scenes rather than five of them to the spans either
             * side of three, and the profile's own ceiling for what they may
             * cost. The profile's instructions are untouched.
             */
            val DEVICE_COMPACT = SemanticOptions(
                excerptLimit = 10,
                passageCeiling = null,
                recencySpans = 2,
                neighbourRadius = 0,
            )

            /**
             * For an on-device window of 8K or more: up to twenty scenes with
             * the span either side of the best of them and the last two spans
             * read, capped at 5,800 tokens. The profile's instructions are
             * untouched.
             */
            val DEVICE = SemanticOptions(
                excerptLimit = 20,
                passageCeiling = 5_800,
                recencySpans = 2,
                neighbourRadius = 1,
            )

            /**
             * The on-device preset for a model's window: [DEVICE_COMPACT] at
             * the 4,096 tokens the engine was tuned on or under, [DEVICE]
             * above it.
             */
            fun device(contextSize: Int): SemanticOptions =
                if (contextSize <= AskPromptBuilder.Budget.tunedContextSize) DEVICE_COMPACT else DEVICE

            /**
             * For a reader's own provider: up to 45 scenes and the last 8
             * spans read, some 15,000 to 20,000 tokens, when what has been
             * read is embedded. The provider's instructions, prompt style,
             * reminder and search are untouched, and the profile's own shape —
             * everything read — is what is sent whenever the embeddings are
             * absent or catching up.
             */
            val PROVIDER = SemanticOptions(
                excerptLimit = 45,
                passageCeiling = 20_000,
                recencySpans = 8,
                neighbourRadius = 1,
            )

            /**
             * What one search pass retrieves: distinct hits without recency
             * spans, which the earlier excerpts already carry.
             */
            fun search(passages: Int, neighbourRadius: Int = 0): SemanticOptions = SemanticOptions(
                excerptLimit = passages,
                passageCeiling = null,
                recencySpans = 0,
                neighbourRadius = neighbourRadius,
            )

            /**
             * What a follow-up pass retrieves: distinct scenes with the span
             * either side, so a passage is not cut mid-scene, capped at
             * [ceiling] tokens to keep the appended follow-up prompt compact.
             */
            fun followUp(passages: Int, ceiling: Int): SemanticOptions = SemanticOptions(
                excerptLimit = passages,
                passageCeiling = ceiling,
                recencySpans = 0,
                neighbourRadius = 1,
            )
        }
    }

    /**
     * This profile with semantic retrieval laid over it; every other field
     * stays as it is, for the fallback.
     */
    fun withSemantic(options: SemanticOptions): AskProfile = copy(semantic = options)

    /** What of the book goes with a question. */
    enum class ContextShape {
        /**
         * The passages retrieval found for the question, and the last few read
         * — what every answerer was asked with until 1.8.0.
         */
        PASSAGES,

        /**
         * Everything before the reader's place, oldest dropped first if it
         * does not fit the ceiling. Only a provider's window holds it.
         */
        EVERYTHING_READ,
    }

    companion object {
        /** What the app asks Gemini Nano with: the engine as it shipped. */
        val DEVICE = AskProfile(name = "device")

        /**
         * What the app asks a reader's own provider with, in the shape its
         * maker's guidance recommends: Claude's tagged documents, GPT's XML
         * with the rules repeated at the end. Passages sized as Swift's —
         * up to 60 excerpts, the last 40 passages read, a 20K-token ceiling
         * for them — the search, room for an answer and the thinking before
         * it, and a light effort.
         *
         * @param shape what of the book is sent.
         * @param ceiling the most of the model's own tokens of book
         *   [ContextShape.EVERYTHING_READ] sends.
         */
        fun provider(
            kind: ProviderKind,
            shape: ContextShape = ContextShape.PASSAGES,
            ceiling: Int = 150_000,
            usesSearchTool: Boolean = true,
            reasoning: AskGenerationOptions.Reasoning = AskGenerationOptions.Reasoning.LIGHT,
            reasoningEffort: String? = null,
        ): AskProfile {
            val (instructions, style, reminder) = when (kind) {
                ProviderKind.ANTHROPIC -> Triple(AskPromptBuilder.anthropicInstructions, AskPromptBuilder.PromptStyle.TAGGED, null)
                ProviderKind.OPENAI ->
                    Triple(AskPromptBuilder.openAiInstructions, AskPromptBuilder.PromptStyle.SANDWICH, AskPromptBuilder.openAiReminder)
                // GPT's rules and shape, with a reminder that restates the
                // spoiler rules: a server that cuts a long prompt from the
                // front keeps its end.
                ProviderKind.OPENAI_COMPATIBLE -> Triple(
                    AskPromptBuilder.openAiInstructions,
                    AskPromptBuilder.PromptStyle.SANDWICH,
                    AskPromptBuilder.openAiCompatibleReminder,
                )
            }
            return AskProfile(
                name = "provider-${kind.rawValue}-${shape.name.lowercase()}",
                instructions = instructions,
                usesSearchTool = usesSearchTool,
                excerptLimit = 60,
                recencyPassages = 40,
                passageCeiling = 20_000,
                responseTokens = 8_000,
                reasoning = reasoning,
                shape = shape,
                scrubsBookIdentity = true,
                everythingReadCeiling = ceiling,
                promptStyle = style,
                reminder = reminder,
                reasoningEffort = reasoningEffort,
            )
        }

        /**
         * The provider profile for one model: everything read so far, with
         * the provider's own prompt — the 1.8.0 provider study's choice. On
         * two of the reader's library books it scored 94% (Claude Sonnet 5.5)
         * and 96% (GPT-6.2 Sol) against 60% and 71% with passages, held every
         * not-yet trap, and gave no spoiler, no wrong answer and no outside
         * knowledge in 256 graded answers.
         *
         * Medium effort: on the same 32 questions it answered all but one
         * answerable question across both models, against 94% and 96% on low,
         * for about half a second more and much the same cost.
         *
         * The whole window: everything read so far is sent, up to the model's
         * limit, and nothing is cut below it. The search is offered too, and
         * when the book did not fit the prompt says its beginning was left out
         * and to search it (`AskEngine.generateEverythingRead`): a reader
         * halfway through a long book asked how something at its start came
         * about, and the model, shown only its later part, could only say the
         * story hadn't revealed it.
         *
         * A reader's own server is always sent passages instead, at the full
         * provider sizes: Chat Completions marks no cache, and a whole book
         * sent uncached to a local server stalls its reading of the prompt
         * and fills the window before a follow-up can start.
         *
         * @param reasoningEffort the Thinking level a reader chose for their
         *   own server; ignored by the other two.
         */
        fun provider(model: ProviderModel, kind: ProviderKind, reasoningEffort: String? = null): AskProfile = provider(
            kind = kind,
            shape = if (kind == ProviderKind.OPENAI_COMPATIBLE) ContextShape.PASSAGES else ContextShape.EVERYTHING_READ,
            ceiling = model.contextSize,
            usesSearchTool = true,
            reasoning = AskGenerationOptions.Reasoning.MODERATE,
            reasoningEffort = reasoningEffort,
        )
    }
}
