import Foundation
import Synchronization

/// The questions a model that cannot keep a conversation has answered in one
/// open sheet — Apple's servers — so the next one can be *restated* with
/// them.
///
/// The provider's counterpart is `AskThread`, which holds the provider's own
/// wire items and is replayed byte for byte. Nothing here goes back to the
/// model as it was sent: a restated follow-up is a fresh single prompt built
/// from what this holds (`AskProfile.FollowUpOptions`). So it keeps only
/// what the reader was shown — the vetted question, the vetted answer and the
/// excerpts that answer cited — and never a withheld or failed turn, which
/// the engine does not record.
///
/// A lock-protected box rather than actor state, because `AskJob` reads
/// `canFollowUp` synchronously on the main actor. In memory only, and gone
/// with the engine when the sheet's job is discarded.
public final class AskConversation: Sendable {
    /// One answered turn, as the reader saw it.
    public struct Exchange: Sendable, Hashable {
        /// The question, sanitised as the model was asked it.
        public var question: String
        /// The answer's prose, `Sources:` line already removed.
        public var answer: String
        /// The excerpts the answer cited, in the order it cited them.
        public var cited: [Passage]
        /// Highlighted text the reader asked this turn about, if any.
        public var highlight: String?

        public init(question: String, answer: String, cited: [Passage], highlight: String? = nil) {
            self.question = question
            self.answer = answer
            self.cited = cited
            self.highlight = highlight
        }
    }

    private let state = Mutex<(exchanges: [Exchange], isFull: Bool)>(([], false))

    public init() {}

    /// Every vetted exchange so far, oldest first.
    public var exchanges: [Exchange] { state.withLock { $0.exchanges } }
    /// Whether at least one answer has been shown in this conversation.
    public var hasHistory: Bool { state.withLock { !$0.exchanges.isEmpty } }
    /// Whether a follow-up no longer fits the model's window.
    public var isFull: Bool { state.withLock { $0.isFull } }

    /// Records an answer the reader has been shown.
    public func append(_ exchange: Exchange) {
        state.withLock { $0.exchanges.append(exchange) }
    }

    /// Stops offering follow-ups. Earlier exchanges stay for display.
    public func markFull() {
        state.withLock { $0.isFull = true }
    }

    /// The excerpts earlier answers cited, newest answer's first, without
    /// repeats: what a restated follow-up carries ahead of its own retrieval.
    ///
    /// Ranked by that order, so `PassageRanker.best` keeps the newest
    /// answer's evidence first when the window is short.
    public func carried(limit: Int) -> [PassageRanker.Ranked] {
        var seen: Set<Passage> = []
        var carried: [PassageRanker.Ranked] = []
        for exchange in exchanges.reversed() {
            for passage in exchange.cited where carried.count < limit && seen.insert(passage).inserted {
                carried.append(PassageRanker.Ranked(
                    retrieved: RetrievedPassage(passage: passage, bm25: 0, isTruncated: false),
                    priority: carried.count,
                ))
            }
        }
        return carried
    }
}
