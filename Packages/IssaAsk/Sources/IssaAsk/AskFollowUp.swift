import Foundation

extension Passage {
    /// Whether this passage's span is completely contained inside any passage
    /// already shown to the model in this conversation.
    func isCovered(by shown: some Sequence<Passage>) -> Bool {
        shown.contains {
            $0.bookUUID == bookUUID && $0.spineIndex == spineIndex
                && start >= $0.start && end <= $0.end
        }
    }
}

/// Follow-up retrieval, deduplication, and context-window helpers kept out of
/// `AskEngine` so single-turn asking stays compact and easy to read.
enum AskFollowUp {
    /// Minimum tokens left after a committed turn to keep offering another
    /// full-quality follow-up without silently shrinking excerpts.
    static let minimumHeadroom = 2_048

    static func retrievalLimit(isContinuation: Bool, shownCount: Int) -> Int {
        let base = isContinuation ? 12 : 16
        return shownCount > 24 ? min(48, base + shownCount / 2) : base
    }

    static func passageCeiling(isContinuation: Bool) -> Int {
        isContinuation ? 4_500 : 6_500
    }

    /// Whether enough room remains after a committed turn to offer another
    /// full-quality follow-up without silently shrinking excerpts.
    static func canContinue(
        committedTokens: Int, contextSize: Int, responseTokens: Int, tokenScale: Double = 1,
    ) -> Bool {
        let headroom = Int((Double(minimumHeadroom) * tokenScale).rounded(.up))
        return committedTokens + headroom + responseTokens + AskPromptBuilder.Budget.margin <= contextSize
    }

    /// Whether a built full-quality follow-up prompt fits inside the model's
    /// context window on top of the committed conversation tokens.
    static func fitsPreflight(
        priorTokens: Int, addedTokens: Int, contextSize: Int, responseTokens: Int,
    ) -> Bool {
        priorTokens + addedTokens + responseTokens + AskPromptBuilder.Budget.margin <= contextSize
    }

    // MARK: Restated follow-ups (Apple's servers)

    /// What a restated follow-up says before its earlier turns.
    ///
    /// The earlier answers are model text, checked only for names, so they are
    /// framed as context for what "he" or "that" means — never as evidence.
    /// The instructions still say to answer from the excerpts alone, and the
    /// excerpts those answers cited are carried beside them.
    static let restatedHistoryLead =
        "Earlier in this conversation (the reader's earlier questions and the answers they were given; use them only to tell what the new question refers to, and answer from the excerpts):"

    /// The note a restated follow-up carries above its question: the earlier
    /// turns, oldest first, within `tokenBudget` by the conservative estimate.
    ///
    /// The newest three exchanges always go whole — they are what "why did she
    /// do that?" is about. Older ones go whole while they fit, then as their
    /// question alone, then not at all, so a long conversation keeps its
    /// thread without crowding out the excerpts.
    ///
    /// - Parameter scrub: the profile's identity scrubber, if it has one, so
    ///   the history is sent the way the excerpts are.
    static func restatedHistory(
        _ exchanges: [AskConversation.Exchange], tokenBudget: Int,
        scrub: (String) -> String = { $0 },
    ) -> String? {
        guard !exchanges.isEmpty else { return nil }
        var newestFirst: [String] = []
        var spent = 0
        for (age, exchange) in exchanges.reversed().enumerated() {
            let question = scrub(exchange.question)
            let highlightPrefix: String = exchange.highlight.flatMap { raw in
                let scrubbed = scrub(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                return scrubbed.isEmpty ? nil : "Highlighted text: \(scrubbed)\n"
            } ?? ""
            let whole = "\(highlightPrefix)Question: \(question)\nAnswer: \(scrub(withoutCitationMarks(exchange.answer)))"
            let wholeCost = AskPromptBuilder.conservativeTokens(whole)
            if age < 3 || spent + wholeCost <= tokenBudget {
                newestFirst.append(whole)
                spent += wholeCost
                continue
            }
            let short = "Question: \(question)"
            let shortCost = AskPromptBuilder.conservativeTokens(short)
            guard spent + shortCost <= tokenBudget else { break }
            newestFirst.append(short)
            spent += shortCost
        }
        return restatedHistoryLead + "\n" + newestFirst.reversed().joined(separator: "\n\n")
    }

    /// The answer without inline citations such as "[2]" or "[1, 3]".
    ///
    /// Their numbers belonged to the prompt that answer was given from; the
    /// restated prompt numbers its own excerpts from 1 again, so a stale "[2]"
    /// would point the model at the wrong one.
    static func withoutCitationMarks(_ answer: String) -> String {
        let range = NSRange(answer.startIndex..., in: answer)
        return citationMark.stringByReplacingMatches(in: answer, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let citationMark = try! NSRegularExpression(
        pattern: #"\s*\[\d+(?:\s*[,–-]\s*\d+)*\]"#,
    )

    /// Filters out candidates already covered by an excerpt shown in an earlier
    /// turn so follow-ups carry only unseen text.
    static func unseen(
        _ ranked: [PassageRanker.Ranked], excluding shown: [Int: Passage],
    ) -> [PassageRanker.Ranked] {
        guard !shown.isEmpty else { return ranked }
        return ranked.filter { !$0.passage.isCovered(by: shown.values) }
    }

    /// Ordinals of excerpts already in `shown` that cover the top-ranked
    /// matches for a follow-up, so the model is pointed back to them instead
    /// of seeing only unrelated new hits.
    static func matchingPriorOrdinals(
        for ranked: [PassageRanker.Ranked], in shown: [Int: Passage], limit: Int = 4,
    ) -> [Int] {
        guard !shown.isEmpty, !ranked.isEmpty else { return [] }
        let ordered = shown.sorted { $0.key < $1.key }
        var seen: Set<Int> = []
        var picked: [Int] = []
        for candidate in ranked.sorted(by: { $0.priority < $1.priority }) {
            if let match = ordered.first(where: { candidate.passage.isCovered(by: [$0.value]) }),
               seen.insert(match.key).inserted {
                picked.append(match.key)
                if picked.count >= limit { break }
            }
        }
        return picked.sorted()
    }

    /// Merges two ranked lists, deduplicated by passage span and returned in
    /// chronological order with sequential priorities. Pass `interleaving: true`
    /// when combining contextual and raw follow-up hits so neither list crowds
    /// out the other under a tight cap.
    static func mergingRanked(
        primary: [PassageRanker.Ranked], secondary: [PassageRanker.Ranked],
        interleaving: Bool = false,
        volumeOrder: (String) -> Int = { _ in 0 },
    ) -> [PassageRanker.Ranked] {
        var seen: Set<Passage> = []
        var merged: [PassageRanker.Ranked] = []
        let first = primary.sorted { $0.priority < $1.priority }
        let second = secondary.sorted { $0.priority < $1.priority }
        let byRelevance = interleaving ? interleave([first, second]) : first + second
        for item in byRelevance where seen.insert(item.passage).inserted {
            merged.append(PassageRanker.Ranked(retrieved: item.retrieved, priority: merged.count))
        }
        return merged.sorted {
            (volumeOrder($0.passage.bookUUID), $0.passage.spineIndex, $0.passage.start)
                < (volumeOrder($1.passage.bookUUID), $1.passage.spineIndex, $1.passage.start)
        }
    }

    private static let topicJumpStarters: Set<String> = [
        "switching", "unrelated", "unrelatedly", "changing", "completely",
        "totally", "separate", "separately", "different", "tangentially",
        "pivoting", "elsewhere",
    ]

    /// Multi-word subject-change openings whose first word isn't already in
    /// `topicJumpStarters`. Deliberately excludes "earlier," / "back to" /
    /// "speaking of" that frequently precede pronoun continuations.
    private static let topicJumpPhrases: [[String]] = [
        ["change", "of", "subject"],
        ["new", "topic"],
        ["another", "topic"],
        ["another", "scene"],
        ["on", "another", "note"],
        ["quick", "change"],
    ]

    private static let continuationCues: Set<String> = [
        "he", "him", "his", "himself", "she", "her", "hers", "herself",
        "they", "them", "their", "theirs", "themselves", "it", "its", "itself",
        "this", "that", "these", "those", "there", "one", "ones", "both",
        "either", "other", "guy", "man", "woman", "boy", "girl", "else",
    ]

    /// Whether a follow-up leans on the prior turn's topic (pronouns,
    /// demonstratives, or a brief elliptical continuation) rather than opening
    /// an unrelated topic jump.
    static func isContinuation(_ question: String) -> Bool {
        let tokens = QueryTerms.tokens(in: question)
        guard let firstIndex = tokens.firstIndex(where: { !QueryTerms.isFiller($0) }) else {
            return false
        }
        let head = Array(tokens[firstIndex...])
        if topicJumpStarters.contains(head[0]) { return false }
        for phrase in topicJumpPhrases {
            if head.starts(with: phrase) { return false }
            if head.count > phrase.count, head.dropFirst().starts(with: phrase) { return false }
        }
        return tokens.count <= 7 || tokens.contains { continuationCues.contains($0) }
    }

    /// Builds a retrieval-only query that keeps `question` intact at the front
    /// and appends salient anchor words from the last vetted exchange so
    /// pronoun follow-ups retrieve the active scene instead of look-alikes.
    static func contextualQuery(
        question: String, after prior: (question: String, answer: String),
    ) -> String {
        let existing = Set(QueryTerms.tokens(in: question))
        let answerNames = AskEngine.unvettedNames(in: prior.answer)
        let questionTerms = QueryTerms.extract(from: prior.question).terms
        var anchors: [String] = []
        var seen = existing
        for term in questionTerms + answerNames where term.count >= 3 && seen.insert(term).inserted {
            anchors.append(term)
            if anchors.count >= 10 { break }
        }
        guard !anchors.isEmpty else { return question }
        var combined = question
        let maxLength = QueryTerms.maximumQuestionLength - 10
        for anchor in anchors {
            if combined.count + 1 + anchor.count > maxLength { break }
            combined += " " + anchor
        }
        return combined
    }
}
