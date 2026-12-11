import Foundation
import IssaCore

/// Multi-book retrieval over an `AskScope` (earlier finished volumes plus the
/// current book up to the reader's boundary).
///
/// Composes the existing per-book `AskIndexStore`, `AskRetriever`, and
/// `SemanticRetriever` primitives with no merged database and no schema changes:
/// - One series-wide spoiler guard (`unmetWords`) so earlier-book characters
///   are answered while unread current-book characters are still refused.
/// - Earlier volumes structurally force paratext & preview filtering ON.
/// - Pooled ranking via `SemanticRetriever.selectPooledSpans` with a 40% floor
///   for the current book when it mentions the asked names.
/// - Graceful mixed mode: embedded volumes use pooled semantic + rank-interleaved
///   FTS RRF while unembedded earlier volumes contribute disjoint FTS slots.
public struct SeriesRetriever: Sendable {
    public enum Limits {
        /// Share of the excerpt limit reserved for the book currently being read
        /// when that book has matching evidence, keeping present-tense state
        /// questions ("who is king now?") anchored while letting earlier books
        /// take the full budget for earlier-only characters.
        public static let currentBookFloorShare = 0.40
    }

    private let store: AskIndexStore
    private let scope: AskScope
    private let recencyPassages: Int
    private let reservesCurrentFloor: Bool

    public init(
        store: AskIndexStore,
        scope: AskScope,
        recencyPassages: Int = AskRetriever.Limits.recencyPassages,
        reservesCurrentFloor: Bool = true,
    ) {
        self.store = store
        self.scope = scope
        self.recencyPassages = recencyPassages
        self.reservesCurrentFloor = reservesCurrentFloor
    }

    /// Runs series-wide guard, recap/ending routing, and pooled retrieval
    /// (semantic + FTS when ready, FTS otherwise).
    public func retrieveWithSemantic(
        question: String,
        limit: Int = AskRetriever.Limits.excerpts,
        embedder: (any EmbeddingModel)? = nil,
        semanticOptions: AskProfile.SemanticOptions? = nil,
        isBookText: Bool = false,
    ) async throws -> (retrieval: AskRetriever.Retrieval, usedSemantic: Bool) {
        let known = await store.topNames(in: scope, limit: AskRetriever.Limits.knownNames)
        let bookNames = try await store.nameWords(in: scope)
        let terms = QueryTerms.extract(
            from: question, knownNames: known, bookNames: bookNames, isBookText: isBookText,
        )

        // The store's one series-wide spoiler guard, over every name the
        // question may be asking about.
        let unmet = try await store.unmetWords(terms.nameCandidates, in: scope)
        guard unmet.isEmpty else { return (.notYet(unmet: unmet), false) }

        // "How did the previous book end?" / "How did book 4 wrap up?" — route
        // to Book N-1's trailing story chapter ONLY when the question asks for
        // the ending/recap with no specific topic (so "What happened to the ring
        // in the last book?" still runs full search across Book N-1).
        let previousNumber = scope.current.bookNumber.map { $0 - 1 }
        if !isBookText,
           !terms.names.contains(where: { !QueryTerms.stopWords.contains($0.lowercased()) }),
           Self.asksAboutPreviousBook(question, terms: terms, previousNumber: previousNumber) {
            if let previousNumber,
               let previous = scope.earlier.last,
               previous.bookNumber == previousNumber {
                let tail = try await store.lastStoryRecapPassages(
                    in: previous.bookUUID, package: previous.source.package,
                    limit: max(limit, 60), paratext: previous.paratext,
                )
                if !tail.isEmpty {
                    return (.evidence(AskRetriever.recapRanked(tail), kind: .recap), false)
                }
            }
            return (.notYet(unmet: []), false)
        }

        // Generic recap ("What has happened so far?") stays strictly on the
        // current book so earlier volumes never bury the reader's chapter.
        if terms.isRecap, !AskRetriever.namesATopic(terms) {
            let recap = try await store.recapPassages(
                in: scope.current.bookUUID, before: scope.current.boundary, limit: limit,
            )
            guard !recap.isEmpty else { return (.notYet(unmet: []), false) }
            return (.evidence(AskRetriever.recapRanked(recap), kind: .recap), false)
        }

        // Where to look: the volumes that use an asked proper name (a common
        // word that is only a name in some other volume's name table does not
        // route), or every volume when the question names nobody.
        let matchingVolumes: Set<String>
        if terms.nameCandidates.isEmpty {
            matchingVolumes = Set(scope.volumes.map(\.bookUUID))
        } else {
            let properTokens = Set(terms.names.flatMap { QueryTerms.tokens(in: $0).map(QueryTerms.strippingPossessive) })
            let routingNames = terms.nameCandidates.filter { properTokens.contains($0) }
            matchingVolumes = try await store.volumesMentioning(
                routingNames.isEmpty ? terms.nameCandidates : routingNames, in: scope,
            )
        }
        let currentHasAskedNames = matchingVolumes.contains(scope.current.bookUUID)

        if let embedder, let semanticOptions {
            let targetLimit = semanticOptions.excerptLimit ?? limit
            let semanticFloor = currentFloor(for: targetLimit, currentHasAskedNames: currentHasAskedNames)
            do {
                if let semantic = try await retrieveSemanticMixed(
                    sanitisedQuestion: isBookText ? QueryTerms.collapsed(question) : QueryTerms.sanitise(question),
                    terms: terms,
                    matchingVolumes: matchingVolumes,
                    embedder: embedder,
                    options: semanticOptions,
                    targetLimit: targetLimit,
                    currentFloor: semanticFloor,
                ), !semantic.isEmpty {
                    let pinned = try await pinningSubjectBoundaryPassages(for: terms, into: semantic)
                    return (.evidence(pinned, kind: terms.kind), true)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                IssaLog.info("ask series semantic fell back", [
                    "kind": String(describing: type(of: error)),
                ])
            }
        }

        let fts = try await retrieveFTS(
            terms: terms,
            matchingVolumes: matchingVolumes,
            limit: limit,
            currentFloor: currentFloor(for: limit, currentHasAskedNames: currentHasAskedNames),
        )
        guard !fts.isEmpty else { return (.notYet(unmet: []), false) }
        let pinned = try await pinningSubjectBoundaryPassages(for: terms, into: fts)
        return (.evidence(pinned, kind: terms.kind), false)
    }

    private func currentFloor(for limit: Int, currentHasAskedNames: Bool) -> Int {
        guard reservesCurrentFloor, currentHasAskedNames, limit > 0 else { return 0 }
        return min(limit, max(1, Int((Double(limit) * Limits.currentBookFloorShare).rounded())))
    }

    // MARK: - Mixed Semantic + FTS

    private func retrieveSemanticMixed(
        sanitisedQuestion: String,
        terms: QueryTerms,
        matchingVolumes: Set<String>,
        embedder: any EmbeddingModel,
        options: AskProfile.SemanticOptions,
        targetLimit: Int,
        currentFloor: Int,
    ) async throws -> [PassageRanker.Ranked]? {
        // The open book has to pass the gate a question about it alone would:
        // never stall behind a cold CoreML compile/load, never search a book
        // whose read chapters are mostly unembedded.
        let current = scope.current
        guard try await SemanticRetriever(
            store: store, bookUUID: current.bookUUID, boundary: current.boundary, embedder: embedder,
        ).catchUpForQuery() != nil else { return nil }

        // An earlier volume is searched by meaning once all of it is embedded,
        // and by keyword until then.
        var readyVolumes: [(index: Int, volume: AskScope.Volume, paratext: ParatextPolicy)] = []
        var unembeddedEarlier: [AskScope.Volume] = []
        for (index, volume) in scope.volumes.enumerated() {
            if volume.isEarlier {
                let progress = try await store.embeddingProgress(
                    in: volume.bookUUID, modelID: embedder.modelID, paratext: volume.paratext,
                )
                guard progress.total > 0, progress.embedded >= progress.total else {
                    unembeddedEarlier.append(volume)
                    continue
                }
            }
            readyVolumes.append((index, volume, volume.paratext))
        }
        try Task.checkCancellation()

        // Reserve disjoint FTS slots for any earlier volumes not yet embedded.
        // When an embedded volume matches (e.g. current book during `searchBook`
        // with `currentFloor == 0`), cap unembedded earlier FTS at half of the
        // non-floor budget so the embedded current book is never starved.
        let anyReadyMatches = readyVolumes.contains { matchingVolumes.contains($0.volume.bookUUID) }
        var unembeddedFTS: [PassageRanker.Ranked] = []
        if !unembeddedEarlier.isEmpty {
            let maxUnembedded = anyReadyMatches
                ? max(1, (targetLimit - currentFloor) / 2)
                : targetLimit
            if maxUnembedded > 0 {
                let lists = try await keywordRanked(
                    in: unembeddedEarlier.filter { matchingVolumes.contains($0.bookUUID) },
                    for: terms, limit: maxUnembedded,
                )
                unembeddedFTS = interleave(lists, limit: maxUnembedded)
            }
        }

        // If asked names only appear in unembedded earlier volumes (e.g. day-one
        // current-only embeddings asking about an earlier-only character), return
        // the unembedded FTS evidence directly without padding unrelated dense hits.
        if !anyReadyMatches, !unembeddedFTS.isEmpty {
            return chronological(renumbered(unembeddedFTS))
        }

        let semanticBudget = max(0, targetLimit - unembeddedFTS.count)
        if semanticBudget == 0 {
            return unembeddedFTS.isEmpty ? nil : chronological(renumbered(unembeddedFTS))
        }

        guard let queryVector = try await embedder.embed([sanitisedQuestion], mode: .query).first,
              !queryVector.isEmpty
        else { return nil }

        let ftsPattern = FTSQuery.any(terms.searchTokens)
        var pooledSpans: [(volumeIndex: Int, span: EmbeddedSpan)] = []
        var ftsHitsByVolume: [(volumeIndex: Int, hits: [RetrievedPassage])] = []

        // Newest volume first for FTS tie-breaking in rank-interleaving.
        for (index, volume, paratext) in readyVolumes.reversed() {
            let spans = try await store.embeddedSpans(
                in: volume.bookUUID, modelID: embedder.modelID, before: volume.boundary,
                paratext: paratext,
            )
            for span in spans { pooledSpans.append((index, span)) }

            if let ftsPattern, matchingVolumes.contains(volume.bookUUID) {
                let hits = try await store.passages(
                    matching: ftsPattern, in: volume.bookUUID, before: volume.boundary,
                    order: .relevance, limit: SemanticRetriever.Limits.ftsCandidatePool,
                    paratext: paratext,
                )
                if !hits.isEmpty {
                    ftsHitsByVolume.append((index, hits))
                }
            }
        }
        guard !pooledSpans.isEmpty else { return nil }

        let selected = SemanticRetriever.selectPooledSpans(
            queryVector: queryVector,
            admittedSpans: pooledSpans,
            ftsHitsByVolume: ftsHitsByVolume,
            currentVolumeIndex: scope.earlier.count,
            currentBoundary: current.boundary,
            limit: semanticBudget,
            currentFloor: min(currentFloor, semanticBudget),
            neighbourRadius: options.neighbourRadius,
            neighbourTopK: min(SemanticRetriever.Limits.neighbourTopK, semanticBudget),
            recencySpans: recencyPassages > 0 ? options.recencySpans : 0,
            rrfK: SemanticRetriever.Limits.rrfK,
        )

        var reconstructed: [PassageRanker.Ranked] = []
        for (index, volume, paratext) in readyVolumes {
            let spans = selected.filter { $0.volumeIndex == index }.map { (span: $0.span, priority: $0.priority) }
            reconstructed += try await store.reconstructSpans(
                spans, in: volume.bookUUID, before: volume.boundary, paratext: paratext,
            )
        }

        guard !unembeddedFTS.isEmpty else { return chronological(reconstructed) }
        return chronological(Self.blendSemantic(reconstructed, withUnembeddedFTS: unembeddedFTS))
    }

    /// Merges reconstructed semantic spans with disjoint unembedded-FTS hits
    /// without priority collisions: top semantic hit (0), immediate recency (1),
    /// and older recency (10_000+) keep their slots; remaining semantic hits and
    /// unembedded FTS hits interleave cleanly from priority 2 upward.
    static func blendSemantic(
        _ semantic: [PassageRanker.Ranked],
        withUnembeddedFTS fts: [PassageRanker.Ranked],
    ) -> [PassageRanker.Ranked] {
        var pinned: [PassageRanker.Ranked] = []
        var middleSemantic: [PassageRanker.Ranked] = []
        var trailingRecency: [PassageRanker.Ranked] = []
        for item in semantic {
            if item.priority <= 1 {
                pinned.append(item)
            } else if item.priority >= 10_000 {
                trailingRecency.append(item)
            } else {
                middleSemantic.append(item)
            }
        }
        middleSemantic.sort { $0.priority < $1.priority }
        let interleaved = interleave([middleSemantic, fts])
            .enumerated()
            .map { idx, item in PassageRanker.Ranked(retrieved: item.retrieved, priority: 2 + idx) }
        return pinned + interleaved + trailingRecency
    }

    // MARK: - FTS Fallback

    private func retrieveFTS(
        terms: QueryTerms,
        matchingVolumes: Set<String>,
        limit: Int,
        currentFloor: Int,
    ) async throws -> [PassageRanker.Ranked] {
        // The open book is searched when it uses an asked name, and whenever
        // the question has no subject to require of it.
        let searchesCurrent = matchingVolumes.contains(scope.current.bookUUID) || terms.kind.subject == nil
        let currentRanked = searchesCurrent
            ? try await keywordRanked(in: scope.current, for: terms, limit: limit)
            : []
        let earlierLists = try await keywordRanked(
            in: scope.earlier.filter { matchingVolumes.contains($0.bookUUID) }, for: terms, limit: limit,
        )

        let picked: [PassageRanker.Ranked]
        if currentFloor == 0 {
            // Without a reserved floor (e.g. `searchBook` tool), rank-interleave
            // the current book alongside earlier volumes so earlier hits never
            // starve current-book results.
            picked = interleave([currentRanked] + earlierLists, limit: limit)
        } else {
            let earlierMerged = interleave(earlierLists, limit: limit)
            let currentCap = min(currentRanked.count, max(min(currentFloor, limit), limit - earlierMerged.count))
            let earlierCap = max(0, min(earlierMerged.count, limit - currentCap))
            picked = interleave([
                Array(currentRanked.prefix(currentCap)), Array(earlierMerged.prefix(earlierCap)),
            ])
        }

        var result = renumbered(picked)
        if recencyPassages > 0 {
            let recent = try await store.recapPassages(
                in: scope.current.bookUUID, before: scope.current.boundary, limit: recencyPassages,
            )
            result = AskRetriever.withRecency(
                result, recent: AskRetriever.inReadersChapter(recent, boundary: scope.current.boundary),
            )
        }
        return chronological(result)
    }

    /// Each volume's keyword evidence that has any, newest volume first so
    /// ties in rank-interleaving favour the most recent state.
    private func keywordRanked(
        in volumes: [AskScope.Volume], for terms: QueryTerms, limit: Int,
    ) async throws -> [[PassageRanker.Ranked]] {
        var lists: [[PassageRanker.Ranked]] = []
        for volume in volumes.reversed() {
            let ranked = try await keywordRanked(in: volume, for: terms, limit: limit)
            if !ranked.isEmpty { lists.append(ranked) }
        }
        return lists
    }

    /// One volume's keyword evidence, best first: the same search a question
    /// about that book alone runs (`AskRetriever.keywordEvidence`).
    private func keywordRanked(
        in volume: AskScope.Volume, for terms: QueryTerms, limit: Int,
    ) async throws -> [PassageRanker.Ranked] {
        let retriever = AskRetriever(
            store: store, bookUUID: volume.bookUUID, boundary: volume.boundary,
            allowsFastPath: false, recencyPassages: 0, paratext: volume.paratext,
        )
        let found = try await retriever.keywordEvidence(for: terms, limit: limit)
        return EvidenceFinder.ranked(found).sorted { $0.priority < $1.priority }
    }

    private func renumbered(_ items: [PassageRanker.Ranked]) -> [PassageRanker.Ranked] {
        items.enumerated().map { idx, item in
            PassageRanker.Ranked(retrieved: item.retrieved, priority: idx)
        }
    }

    /// Pins at most two bounded subject-boundary mentions at top priority:
    /// - `.identity` ("Who is X?"): earliest two already-read mentions across the series,
    ///   matching single-book `AskRetriever.mergingIdentityIntros`.
    /// - Named recaps ("What happened to X so far?"): newest two already-read mentions
    ///   across the series so brief late-book status updates are never crowded out by
    ///   denser earlier scenes.
    private func pinningSubjectBoundaryPassages(
        for terms: QueryTerms,
        into base: [PassageRanker.Ranked],
    ) async throws -> [PassageRanker.Ranked] {
        guard reservesCurrentFloor, !base.isEmpty else { return base }

        let tokens: [String]
        let order: PassageOrder
        let volumes: [AskScope.Volume]
        if case let .identity(subject) = terms.kind {
            tokens = subject.tokens
            order = .bookOrder
            volumes = scope.volumes
        } else if terms.isRecap, AskRetriever.namesATopic(terms) {
            var seen = Set<String>()
            tokens = terms.names
                .flatMap { QueryTerms.tokens(in: $0).map(QueryTerms.strippingPossessive) }
                .filter {
                    $0.count > 1
                        && !QueryTerms.stopWords.contains($0)
                        && !AskRetriever.genericRecapWords.contains($0)
                        && seen.insert($0).inserted
                }
            guard !tokens.isEmpty, tokens.count <= 3 else { return base }
            order = .newestFirst
            volumes = Array(scope.volumes.reversed())
        } else {
            return base
        }

        var pinned = try await boundaryHits(matching: tokens, in: volumes, order: order, limit: 2)
        // For a multi-word named recap, late-book updates often use only the
        // surname ("Mr. Whitcombe" for "Daniel Whitcombe"). Keep 1 newest surname
        // hit alongside the newest full-name hit so neither crowds out the other.
        if order == .newestFirst, tokens.count > 1, let head = tokens.last,
           let headHit = try await boundaryHits(matching: [head], in: volumes, order: .newestFirst, limit: 1).first,
           !pinned.contains(where: { $0.passage.isCovered(by: [headHit.passage]) || headHit.passage.isCovered(by: [$0.passage]) }) {
            pinned = [headHit] + Array(pinned.prefix(1))
        }
        guard !pinned.isEmpty else { return base }
        return chronological(AskRetriever.mergingIdentityIntros(
            pinned.map { PassageRanker.Ranked(retrieved: $0, priority: 0) }, into: base,
        ))
    }

    private func boundaryHits(
        matching tokens: [String],
        in volumes: [AskScope.Volume],
        order: PassageOrder,
        limit: Int,
    ) async throws -> [RetrievedPassage] {
        guard let pattern = FTSQuery.all(tokens), limit > 0 else { return [] }
        var hits: [RetrievedPassage] = []
        for volume in volumes {
            let remaining = limit - hits.count
            guard remaining > 0 else { break }
            hits += try await store.passages(
                matching: pattern, in: volume.bookUUID, before: volume.boundary,
                order: order, limit: remaining, paratext: volume.paratext,
            )
        }
        return hits
    }

    private func chronological(_ items: [PassageRanker.Ranked]) -> [PassageRanker.Ranked] {
        items.sorted { left, right in
            let a = left.passage
            let b = right.passage
            return (scope.volumeOrder(for: a.bookUUID), a.spineIndex, a.start, a.ordinal)
                < (scope.volumeOrder(for: b.bookUUID), b.spineIndex, b.start, b.ordinal)
        }
    }

    private static let previousBookCues: Set<String> = [
        "end", "ended", "ending", "happened", "recap", "summary", "summarize", "summarise", "wrap", "wrapped",
    ]

    /// Small book-ending vocabulary beyond `AskRetriever.genericRecapWords` so
    /// generic previous-book recap/ending phrasings ("How did the prior volume
    /// finish?") aren't mistaken for specific topics while concrete topics
    /// ("ring", "sword") still run full search.
    private static let previousBookEndingWords: Set<String> = [
        "prior", "earlier", "novel", "volume", "installment",
        "finish", "finished", "conclude", "concluded", "leave", "left", "off",
    ]

    /// Detects un-named, non-topic questions specifically asking for the previous
    /// book's ending or recap ("How did the previous book end?", "How did book 4 wrap up?").
    /// Matches whole tokens so words like "friend" or "defend" never trigger false positives,
    /// and reuses `AskRetriever.genericRecapWords` so concrete topics ("ring", "battle")
    /// still run full search instead of routing to the last-chapter recap.
    static func asksAboutPreviousBook(
        _ question: String,
        terms: QueryTerms? = nil,
        previousNumber: Int? = nil,
    ) -> Bool {
        let lower = question.lowercased()
        var referencesPrevious = lower.contains("previous book")
            || lower.contains("last book")
            || lower.contains("prior book")
            || lower.contains("book before")
        if !referencesPrevious, let previousNumber, previousNumber >= 1 {
            referencesPrevious = lower.range(
                of: #"\bbook\s+\#(previousNumber)\b"#, options: .regularExpression,
            ) != nil
        }
        guard referencesPrevious else { return false }
        let rawTokens = terms?.terms ?? QueryTerms.tokens(in: question)
        let hasSpecificTopic = rawTokens.contains { raw in
            let token = raw.lowercased()
            return token.count > 1
                && !QueryTerms.stopWords.contains(token)
                && !QueryTerms.personWords.contains(token)
                && !QueryTerms.questionImperatives.contains(token)
                && !AskRetriever.genericRecapWords.contains(token)
                && !previousBookCues.contains(token)
                && !previousBookEndingWords.contains(token)
                && Int(token) == nil
        }
        if hasSpecificTopic { return false }
        let tokens = Set(QueryTerms.tokens(in: question))
        return !tokens.isDisjoint(with: previousBookCues)
    }
}

// MARK: -

/// Round-robin over ranked lists: every list's best, then every list's second,
/// and so on, until `limit` are taken or the lists run out.
///
/// How results that cannot be compared by score are merged — hits from
/// different books' indexes, whose bm25 is relative to each book's own
/// vocabulary, or two retrievals of one question — so no list crowds out
/// another however long it is.
func interleave<Element>(_ lists: [[Element]], limit: Int = .max) -> [Element] {
    var merged: [Element] = []
    var depth = 0
    while merged.count < limit {
        let row = lists.compactMap { depth < $0.count ? $0[depth] : nil }
        guard !row.isEmpty else { break }
        merged += row.prefix(limit - merged.count)
        depth += 1
    }
    return merged
}

extension AskRetriever {
    /// One question's retrieval, over the open book alone or over a series.
    ///
    /// The dispatch `AskEngine` and the `searchBook` tool share, so a search
    /// the model asks for can never look somewhere the question itself did
    /// not: a scope with earlier volumes admitted to it goes to
    /// `SeriesRetriever`, anything else is the single-book path it always was.
    static func retrieve(
        question: String,
        store: AskIndexStore,
        bookUUID: String,
        boundary: ReadingBoundary,
        scope: AskScope?,
        limit: Int,
        allowsFastPath: Bool,
        recencyPassages: Int,
        reservesCurrentFloor: Bool = true,
        embedder: (any EmbeddingModel)?,
        semanticOptions: AskProfile.SemanticOptions?,
        isBookText: Bool = false,
    ) async throws -> (retrieval: Retrieval, usedSemantic: Bool) {
        if let scope, scope.isSeries {
            return try await SeriesRetriever(
                store: store, scope: scope, recencyPassages: recencyPassages,
                reservesCurrentFloor: reservesCurrentFloor,
            ).retrieveWithSemantic(
                question: question, limit: limit, embedder: embedder,
                semanticOptions: semanticOptions, isBookText: isBookText,
            )
        }
        return try await AskRetriever(
            store: store, bookUUID: bookUUID, boundary: boundary,
            allowsFastPath: allowsFastPath, recencyPassages: recencyPassages,
        ).retrieveWithSemantic(
            question: question,
            limit: limit,
            semanticRetriever: embedder.map {
                SemanticRetriever(store: store, bookUUID: bookUUID, boundary: boundary, embedder: $0)
            },
            semanticOptions: semanticOptions,
            isBookText: isBookText,
        )
    }

    /// Blends supplemental evidence (such as a highlighted excerpt search) into
    /// a question's retrieval. A highlight can only add excerpts — never drop
    /// them, never override an unmet-name refusal, and never alter question kind.
    static func adding(
        _ supplemental: Retrieval,
        to primary: Retrieval,
        volumeOrder: (String) -> Int = { _ in 0 },
    ) -> Retrieval {
        guard case let .evidence(extra, _) = supplemental, !extra.isEmpty else { return primary }
        switch primary {
        case .answered:
            return primary
        case let .notYet(unmet):
            return unmet.isEmpty ? .evidence(extra, kind: .general(nil)) : primary
        case let .evidence(found, kind):
            return .evidence(
                AskFollowUp.mergingRanked(
                    primary: found, secondary: extra, interleaving: true, volumeOrder: volumeOrder,
                ),
                kind: kind,
            )
        }
    }
}
