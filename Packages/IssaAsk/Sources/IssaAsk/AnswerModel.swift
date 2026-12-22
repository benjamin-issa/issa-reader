import Foundation
import Synchronization

/// The one thing `AskEngine` needs from a language model.
///
/// A protocol rather than a direct call into FoundationModels, for two reasons
/// that are both about being able to prove the feature is safe. FoundationModels
/// is unavailable on tvOS and on a Mac without Apple
/// Intelligence, so the pipeline would otherwise be untestable under
/// `swift test`; and the spoiler defence — the boundary, the trimming, the
/// short-circuit, the retry — is exactly the part that must be tested
/// deterministically, which a real model cannot be.
///
/// Deliberately narrow: a string in, a stream of strings out. Guided generation
/// is not offered because `.permissiveContentTransformations` only relaxes the
/// guardrails for plain-string generation, and fiction — which is full of
/// violence — trips the default guardrails constantly.
public protocol AnswerModel: Sendable {
    /// Streamed answer text. Each element is the answer *so far*, not a delta,
    /// matching `LanguageModelSession.streamResponse`.
    func answer(
        instructions: String,
        prompt: String,
        tools: [AskTool],
        options: AskGenerationOptions,
    ) -> AsyncThrowingStream<String, any Error>

    /// The model's own count, used to pack the prompt to the byte. Falls back
    /// to an estimate when the model cannot be asked.
    func tokenCount(for text: String) async throws -> Int

    /// Total window for instructions, prompt, tool schemas, tool output and the
    /// answer together.
    var contextSize: Int { get }

    /// Warms the model up while the reader is still typing.
    func prewarm() async

    /// Reads whatever the model can only report asynchronously — its window,
    /// its languages — so the synchronous properties above are accurate before
    /// a question is built. Only Apple's server model has anything to read;
    /// it is called before each question to it, and is cheap after the first.
    func prepare() async

    /// Whether the model can answer about a book written in this language.
    ///
    /// Pre-flighted from `package.metadata.language` before a question is sent,
    /// because `unsupportedLanguageOrLocale` otherwise arrives after the reader
    /// has watched a spinner for eight seconds — and it is the one failure that
    /// will never come right on a retry.
    func supportsLanguage(_ bcp47: String?) -> Bool

    /// Which model this is, for the log and the scorecard — never for a reader.
    ///
    /// Apple's answers with the variant name the framework reports on 27, so a
    /// scorecard run says which model it measured.
    var modelDescription: String { get }

    /// Whether this model runs its own tool loop, calling an `AskTool` by name
    /// through `call(query:)` — a reader's own provider over HTTP — rather
    /// than being handed a `FoundationModels.Tool`.
    var runsItsOwnToolLoop: Bool { get }

    /// The model's own tokens per `AskPromptBuilder.conservativeTokens`, so a
    /// budget in the model's tokens can be packed from the cheap estimate.
    /// Claude's tokeniser counts about half as many again as the estimate.
    var tokenScale: Double { get }

    /// The prompt's size as the model's own provider counts it, with the
    /// tools it would be offered — or nil where there is no such count. Asked
    /// only of a large prompt, where the estimate's error could matter.
    func exactTokenCount(instructions: String, prompt: String, tools: [any AskTool]) async -> Int?

    /// Whether `contextSize` is an authoritative limit reported by the model
    /// or provider (as opposed to an unknown window on a custom server that
    /// omits context size from `/v1/models`).
    var hasFixedContextLimit: Bool { get }

    /// Whether a Turn-1 `.tooMuchContext` overflow should silently retry with
    /// fewer passages. False for OpenAI-compatible servers so a server loaded
    /// with too little context fails safely and clearly instead of degrading.
    var retriesSmallerOnOverflow: Bool { get }
}

public extension AnswerModel {
    /// A model that has no opinion about languages answers about any book: the
    /// scripted model in the tests, and anything a later OS adds.
    func supportsLanguage(_: String?) -> Bool { true }

    /// Nothing to read for a model whose properties are already known.
    func prepare() async {}

    var modelDescription: String { "an answer model" }

    var runsItsOwnToolLoop: Bool { false }

    var tokenScale: Double { 1 }

    func exactTokenCount(instructions _: String, prompt _: String, tools _: [any AskTool]) async -> Int? { nil }

    var hasFixedContextLimit: Bool { true }

    var retriesSmallerOnOverflow: Bool { true }
}

// MARK: -

/// A tool the model may call, in terms the engine can hold without importing
/// FoundationModels.
///
/// Only `SystemAnswerModel` ever turns one of these into a real
/// `FoundationModels.Tool`; everything else — the scripted model, the tests —
/// treats it as a description of what the model was allowed to do.
public protocol AskTool: Sendable {
    var name: String { get }
    var toolDescription: String { get }
    /// How many times this tool may be called for one question, after which it
    /// answers with a refusal rather than more of the book.
    var callLimit: Int { get }

    /// Called immediately before each generation, and nowhere else.
    ///
    /// Two things have to be reset per generation, and both are bugs if they are
    /// not. The call budget: a tool that counted across questions would spend
    /// its two searches on the reader's first question and be useless for the
    /// rest of the book. And the numbering: the tool's excerpts continue the
    /// prompt's, so a passage it finds is `[7]` rather than a second `[1]` that
    /// the citation line cannot distinguish from the first.
    ///
    /// Per generation rather than per question because each generation is a
    /// fresh `LanguageModelSession` with an empty transcript — a context-window
    /// retry has genuinely not searched anything yet, and the prompt it is
    /// rebuilding has a different number of excerpts in it.
    func beginGeneration(numberingFrom firstOrdinal: Int) async

    /// Per-generation reset that also tells the tool which passages are already
    /// in the conversation so follow-up searches return genuinely new text.
    func beginGeneration(numberingFrom firstOrdinal: Int, excluding shown: [Passage]) async

    /// The excerpts this tool handed the model during the last generation, by
    /// the ordinal it numbered them with. A tool that answers nothing here is a
    /// tool whose excerpts can be cited and never shown.
    func passagesShown() async -> [Int: Passage]

    /// The tool's argument as a JSON schema, for a model that calls tools by
    /// name over HTTP. Nil for a tool such a model cannot call.
    var parametersJSONSchema: String? { get }

    /// Runs the tool with its one argument, for a model that runs its own
    /// tool loop. Answers in words the model can act on, never by throwing.
    func call(query: String) async -> String
}

public extension AskTool {
    var parametersJSONSchema: String? { nil }

    func call(query _: String) async -> String { "This tool is not available." }

    /// A stateless tool needs nothing per generation.
    func beginGeneration(numberingFrom _: Int) async {}

    func beginGeneration(numberingFrom firstOrdinal: Int, excluding _: [Passage]) async {
        await beginGeneration(numberingFrom: firstOrdinal)
    }

    /// A tool that showed the model nothing has nothing to be cited for.
    ///
    /// Defaulted rather than required so a tool that only computes — and the
    /// stand-ins in the tests — are untouched, and so this file still builds
    /// where FoundationModels is unavailable and `SearchBookTool` is not
    /// compiled at all.
    func passagesShown() async -> [Int: Passage] { [:] }
}

/// What the engine asks the model to do with its sampler.
///
/// The same question about the same book must give the same answer twice, or a
/// reader who asks again after a wrong answer cannot tell whether anything
/// changed. Greedy gets that for free. Sampling gets it from a seed, and only
/// from a seed — which is why `nucleus` has no case without one.
public struct AskGenerationOptions: Sendable, Hashable {
    /// How the model picks its next token, in terms the engine can hold without
    /// importing FoundationModels.
    public enum Sampling: Sendable, Hashable {
        /// The likeliest token, every time.
        case greedy
        /// Nucleus sampling, with a fixed seed.
        ///
        /// The seed is not an optimisation, it is the product. Sampling without
        /// one turns "ask again" into a coin toss dressed up as a second
        /// opinion: the reader who doubts an answer gets a different one and
        /// learns nothing about which to believe.
        case nucleus(probabilityThreshold: Double, seed: UInt64)
    }

    /// How hard a model that can reason should think before answering.
    ///
    /// Only Apple's server model reasons; the on-device model has no such
    /// capability and ignores this. Nil — no reasoning — is the default, and the
    /// only value the device profile ever carries.
    public enum Reasoning: String, Sendable, Hashable, Codable {
        case light, moderate, deep
    }

    public var maximumResponseTokens: Int
    public var temperature: Double
    public var sampling: Sampling
    public var reasoning: Reasoning?
    /// Optional explicit `reasoning_effort` string for OpenAI-compatible
    /// servers (`"low"`, `"medium"`, `"high"`, `"xhigh"`). Nil omits the field
    /// so the server uses its own default.
    public var reasoningEffort: String?
    /// How much of the start of the prompt, in UTF-16 units, stays the same
    /// from one question to the next at this place in the book — the excerpts
    /// from every chapter the reader has finished. A provider that caches a
    /// prompt's prefix marks the cache there; every other model ignores it.
    public var cacheablePrefix: Int?
    /// The conversation this question continues, for a provider that keeps one
    /// while the Ask sheet stays open. Nil for Apple's models.
    public var thread: AskThread?

    public init(
        maximumResponseTokens: Int = 250,
        temperature: Double = 0,
        sampling: Sampling = .greedy,
        reasoning: Reasoning? = nil,
        reasoningEffort: String? = nil,
        cacheablePrefix: Int? = nil,
        thread: AskThread? = nil,
    ) {
        self.maximumResponseTokens = maximumResponseTokens
        self.temperature = temperature
        self.sampling = sampling
        self.reasoning = reasoning
        self.reasoningEffort = reasoningEffort
        self.cacheablePrefix = cacheablePrefix
        self.thread = thread
    }
}

/// The questions a provider has already answered in one open sheet, in the
/// wire's own shape, kept strictly in memory.
///
/// Opaque to the engine. A provider keeps its own request items here (the
/// first prompt, any searches and their results, every answer including
/// thinking) byte for byte, so the next question appends to a conversation the
/// provider has already cached. Nothing in it is ever rewritten: an unchanged
/// prefix is what a provider reads from its cache, and Anthropic refuses a
/// conversation whose earlier thinking blocks were edited.
///
/// A box because `AnswerModel.answer` yields streamed text snapshots rather
/// than returning wire items. The wire proposes a turn once generation
/// finishes; the engine calls `keep()` only after vetting passes, or `drop()`
/// if the answer was withheld or never completed.
public final class AskThread: Sendable, Hashable {
    /// Names this conversation to the provider's cache. Random, stored nowhere,
    /// and carries nothing about the reader or the book.
    public let id: String
    private let state = Mutex<(
        kept: Data?, proposed: Data?, keptTokens: Int?, proposedTokens: Int?, isFull: Bool,
        hasSeeded: Bool
    )>((nil, nil, nil, nil, false, false))

    public init(id: String = UUID().uuidString) {
        self.id = id
    }

    /// The provider's serialized items for every vetted question shown so far.
    public var items: Data? { state.withLock { $0.kept } }
    /// Whether at least one vetted answer has been committed in this conversation
    /// (either from the provider wire or from a deterministic book fast-path).
    public var hasHistory: Bool { state.withLock { $0.kept != nil || $0.hasSeeded } }
    /// Whether this conversation has reached the model's context limit and
    /// should stop offering follow-ups rather than degrading quality.
    public var isFull: Bool { state.withLock { $0.isFull } }
    /// Exact total wire tokens committed at the end of the last kept turn, when
    /// reported by the provider.
    public var committedTokens: Int? { state.withLock { $0.keptTokens } }

    /// Marks the conversation as started by a deterministic local answer before
    /// the first provider wire turn has been sent.
    public func markSeeded() {
        state.withLock { $0.hasSeeded = true }
    }

    /// Records a completed turn's items (and reported wire token total, if any)
    /// until the engine decides whether to keep them.
    public func propose(_ items: Data, totalTokens: Int? = nil) {
        state.withLock {
            $0.proposed = items
            $0.proposedTokens = totalTokens
        }
    }

    /// Commits the proposed turn after vetting passes.
    public func keep() {
        state.withLock {
            if let proposed = $0.proposed { $0.kept = proposed }
            if let proposedTokens = $0.proposedTokens { $0.keptTokens = proposedTokens }
            $0.proposed = nil
            $0.proposedTokens = nil
        }
    }

    /// Discards any unvetted or failed turn, leaving earlier turns and
    /// committed token counts untouched.
    public func drop() {
        state.withLock {
            $0.proposed = nil
            $0.proposedTokens = nil
        }
    }

    /// Latches the thread as full and clears any uncommitted proposal. Earlier
    /// kept turns stay intact for display.
    public func markFull() {
        state.withLock {
            $0.proposed = nil
            $0.proposedTokens = nil
            $0.isFull = true
        }
    }

    /// Takes `markFull` back, for a turn that was asked twice and whose second
    /// try alone did not fit: its first try did, so there is still room for the
    /// next question. Earlier turns were never touched.
    func reopen() {
        state.withLock { $0.isFull = false }
    }

    /// `items`, decoded for a wire to append to. Empty before the first kept
    /// answer.
    var decoded: [[String: Any]] {
        items.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
    }

    public static func == (lhs: AskThread, rhs: AskThread) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// Where a question is answered.
///
/// The reader chooses per question; the answer remembers where it came from so
/// the sheet can say so, and so "Try again" asks the same place.
public enum AskAnswerer: String, Sendable, Hashable, Codable, CaseIterable {
    /// Apple's on-device model. Nothing leaves the device.
    case device
    /// Apple's Private Cloud Compute model: the question and the passages it
    /// needs are sent to Apple's servers to be answered.
    case cloud
    /// Anthropic, with a key the reader registered themselves in Settings ›
    /// Advanced. The question and the passages are sent to Anthropic under
    /// the reader's own account.
    case anthropic
    /// OpenAI, with the reader's own key, on the same terms.
    case openAI
    /// Any OpenAI-compatible server the reader configures by URL (Ollama,
    /// LM Studio, llama-server, OpenRouter, etc.).
    case openAICompatible

    /// The name a reader knows each place by, for the sentences that say who
    /// could not answer. "Private Cloud Compute" is Apple's term and appears
    /// only where it is explained.
    public var placeName: String {
        switch self {
        case .device: "Apple Intelligence"
        case .cloud: "Apple's servers"
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        case .openAICompatible: "Your AI server"
        }
    }

    /// The reader's own provider this answerer is, if it is one.
    public var provider: ProviderKind? {
        switch self {
        case .device, .cloud: nil
        case .anthropic: .anthropic
        case .openAI: .openAI
        case .openAICompatible: .openAICompatible
        }
    }


    public init(_ provider: ProviderKind) {
        switch provider {
        case .anthropic: self = .anthropic
        case .openAI: self = .openAI
        case .openAICompatible: self = .openAICompatible
        }
    }
}

// MARK: -

/// What the engine is doing, for the sheet's status line.
public enum AskPhase: Sendable, Hashable {
    /// Building the per-book index, with a chapter count so a long illustrated
    /// book can show progress rather than an indefinite spinner.
    case preparingIndex(done: Int, total: Int)
    /// Searching what has been read.
    case retrieving
    /// Waiting on the model, before any text has arrived.
    case thinking
    /// Text is arriving.
    case answering
}

/// One thing that happened while answering.
///
/// `Hashable` so a SwiftUI view can key on it, and so a test can say what it
/// expected to see rather than pattern-matching every case by hand.
public enum AskEvent: Sendable, Hashable {
    case phase(AskPhase)
    /// The answer so far, already passed through `AskAnswerParser.visible` so a
    /// half-typed `Sources:` line never reaches the screen.
    case partial(String)
    case answered(AskAnswer)
}

// MARK: -

/// Why an answer did not arrive, and what to tell the reader.
///
/// The messages are the product here, so they live beside the cases rather than
/// in the view: every one of them has to say what happened, whether it is worth
/// trying again, and — where the answer is "turn something on" — where.
public enum AskFailure: Error, Sendable, Hashable {
    /// The sentence for a generation that produced nothing usable, wherever it
    /// was noticed. Here rather than on `SystemAnswerModel` because the engine
    /// reaches the same conclusion on its own, and that file is not compiled on
    /// every platform.
    /// Neutral about who was asked, because the engine reaches this conclusion
    /// itself — an answer with nothing but a footer — for either model.
    public static let couldNotAnswer = "Couldn't answer that one. Try again."

    /// The model refused, or the guardrails did.
    case declined
    /// Busy, or asked twice at once.
    case busy
    /// Apple Intelligence is still downloading its model.
    case modelDownloading
    /// The book is in a language the model does not support.
    case unsupportedLanguage
    /// The prompt would not fit even after both retries.
    case tooMuchContext
    /// The model gave up before it finished — a 27 failure with its own case,
    /// because the advice is "try again", not "wait".
    case timedOut
    /// The device or the OS cannot run the model at all.
    case unavailable
    /// The index could not be built or read.
    case indexFailed
    /// iOS suspended the app before the answer finished.
    case backgroundExpired
    /// Apple's servers have answered as many questions today as this Apple
    /// Account is allowed. The date is when that resets, when Apple says.
    case cloudLimitReached(resetDate: Date?)
    /// Apple's servers could not be reached, or said they were unavailable.
    case cloudUnreachable
    /// The reader's provider refused their key: revoked, mistyped, or not
    /// allowed to use this model.
    case keyRefused
    /// The reader's provider account has no credit left, or has reached a
    /// spending limit the reader set.
    case outOfCredit
    /// The reader's provider is limiting how fast their key may ask.
    case rateLimited
    /// The model chosen for the reader's key is gone or not available to it.
    case modelUnavailable
    /// The reader's provider could not be reached, or failed mid-answer.
    case providerUnreachable
    /// Anything else, with the sentence already composed.
    case other(String)

    /// Whether answering on the device instead is worth offering: the server
    /// refused, ran out, or could not be reached, and the device model — with
    /// its own, more permissive guardrails — might still answer. The sheet
    /// offers it only where the device model is ready.
    public var offersDeviceInstead: Bool {
        switch self {
        case .cloudLimitReached, .cloudUnreachable, .declined, .busy, .timedOut, .unavailable,
             .keyRefused, .outOfCredit, .rateLimited, .modelUnavailable, .providerUnreachable: true
        default: false
        }
    }


    /// - Parameters:
    ///   - deviceNoun: "iPhone", "iPad" or "Mac". The sentence names the device
    ///     the reader is holding, because "this device" reads as a support
    ///     article and the answer is about *their* machine.
    ///   - answerer: where the question was sent, so the sentence blames the
    ///     right place.
    ///   - chatGPTPlan: whether the reader asks OpenAI through a ChatGPT
    ///     sign-in, not a key. Such a reader has no key to check and no
    ///     account credit: what failed them is their sign-in or their plan,
    ///     and the four sentences about a key say so instead.
    public func message(
        deviceNoun: String, answerer: AskAnswerer = .device, chatGPTPlan: Bool = false,
    ) -> String {
        let place = answerer.placeName
        switch self {
        case .declined:
            return "\(place) declined to answer that one."
        case .busy:
            // "Apple's servers are", "Anthropic is": a plural place takes a
            // plural verb.
            return answerer == .cloud
                ? "Apple's servers are busy. Try again in a moment."
                : "\(place) is busy. Try again in a moment."
        case .modelDownloading:
            return "Apple Intelligence is still downloading its model on this \(deviceNoun). Try again once it has finished."
        case .unsupportedLanguage:
            return answerer == .cloud
                ? "Apple's servers don't support this book's language yet."
                : "\(place) doesn't support this book's language yet."
        case .tooMuchContext:
            if answerer == .openAICompatible {
                return "Your AI server ran out of context for that question. Start a new question, or raise its context length (at least 32K)."
            }
            return "That question needed more of the book than fits. Try asking something narrower."
        case .timedOut:
            return "\(place) took too long to answer. Try again."
        case .unavailable:
            switch answerer {
            case .cloud:
                return "Apple's servers aren't available on this \(deviceNoun) right now."
            case .device:
                return "This \(deviceNoun) doesn't support Apple Intelligence, so asking isn't available here."
            case .anthropic, .openAI, .openAICompatible:
                return "\(place) isn't available right now. Try again later."
            }
        case .indexFailed:
            return "Couldn't read this book to answer. Try again."
        case .backgroundExpired:
            return "iOS paused the app before the answer finished. Ask again."
        case .cloudLimitReached:
            // No time is promised: in the 1.8.0 study the reset Apple reported
            // moved fifteen minutes on with every request for an hour.
            return "You've used your answers from Apple's servers for now. Try again later, or answer on this \(deviceNoun)."
        case .cloudUnreachable:
            return "Couldn't reach Apple's servers. Check your connection and try again."
        case .keyRefused:
            if answerer == .openAICompatible {
                return "Your AI server refused the API key. Check it in Settings › Ask AI."
            }
            return chatGPTPlan
                ? "Your ChatGPT sign-in has expired or been removed. Sign in again in Settings › Ask AI."
                : "\(place) refused your key. Check it in Settings › Ask AI."
        case .outOfCredit:
            if answerer == .openAICompatible {
                return "Your AI server reported an account or quota limit."
            }
            return chatGPTPlan
                ? "Your ChatGPT plan has reached its usage limit. Try again later."
                : "Your \(place) account is out of credit or has reached its spending limit."
        case .rateLimited:
            if answerer == .openAICompatible {
                return "Your AI server is limiting how often you can ask. Try again in a minute."
            }
            return chatGPTPlan
                ? "ChatGPT is limiting how often you can ask on your plan. Try again in a minute."
                : "\(place) is limiting how often your key can ask. Try again in a minute."
        case .modelUnavailable:
            if answerer == .openAICompatible {
                return "The model you chose isn't available on your AI server. Choose another in Settings › Ask AI."
            }
            return chatGPTPlan
                ? "The \(place) model you chose isn't available on your ChatGPT plan. Choose another in Settings › Ask AI."
                : "The \(place) model you chose isn't available to your key. Choose another in Settings › Ask AI."
        case .providerUnreachable:
            if answerer == .openAICompatible {
                return "Couldn't reach your AI server. Check the address and your connection, then try again."
            }
            return "Couldn't reach \(place). Check your connection and try again."
        case let .other(message):
            return message
        }
    }
}
