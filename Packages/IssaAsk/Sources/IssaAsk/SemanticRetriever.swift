import Foundation
import IssaCore

/// Semantic retrieval over grouped ~175–250 word spans, blended with FTS5 BM25
/// via Reciprocal Rank Fusion (`k = 60`), bounded `±1` neighbour expansion, and
/// prioritised current-chapter recency spans.
///
/// Lives in its own pure value rather than inside `AskIndexStore` for the same
/// reason `AskRetriever` does: `AskIndexStore` is an actor that also deletes
/// index files when a download goes, so dense cosine scans and RRF fusion must
/// not sit on its executor.
public struct SemanticRetriever: Sendable {
    /// Every tuned constant for semantic span grouping, indexing, and ranking,
    /// kept together so tests assert against the shipped numbers rather than
    /// duplicating them.
    public enum Limits {
        /// Grouped span word bounds over the existing ~85-word `passage` rows.
        /// Keeps `passage` and FTS5 untouched while giving EmbeddingGemma-2 a
        /// coherent ~210-word scene unit (measured across 8 novels, 400 Qs).
        public static let spanMinWords = 175
        public static let spanMaxWords = 250
        /// Maximum unembedded read spans `AskEngine` will finish inline when a
        /// question is asked (~1–2 seconds on iPhone ANE). Beyond this (e.g., a
        /// book opened halfway through from another device), retrieval falls
        /// back immediately to upstream search rather than scoring half a book.
        public static let inlineEmbeddingCap = 16
        /// Spans committed per atomic SQLite transaction while indexing, so
        /// backgrounding or cancellation loses at most a fraction of a second.
        public static let indexingBatchSize = 8
        /// FTS5 candidate pool projected onto parent spans for RRF fusion.
        public static let ftsCandidatePool = 120
        /// Standard Reciprocal Rank Fusion smoothing constant (`1 / (k + rank)`).
        public static let rrfK: Double = 60.0
        /// Adjacent same-chapter spans pulled around top hits for narrative continuity.
        public static let neighbourRadius = 1
        /// How many top hits receive `±neighbourRadius` expansion.
        public static let neighbourTopK = 12
        /// How many trailing spans from the reader's current chapter are pinned
        /// ahead of secondary hits and neighbours so 4K budget trimming never
        /// drops the paragraph on screen.
        public static let immediateRecencySpans = 2
    }

    private let store: AskIndexStore
    private let bookUUID: String
    private let boundary: ReadingBoundary
    private let embedder: any EmbeddingModel

    public init(
        store: AskIndexStore,
        bookUUID: String,
        boundary: ReadingBoundary,
        embedder: any EmbeddingModel,
    ) {
        self.store = store
        self.bookUUID = bookUUID
        self.boundary = boundary
        self.embedder = embedder
    }

    /// Runs bounded semantic retrieval if read chapters up to `boundary.spineIndex`
    /// are embedded (or within `Limits.inlineEmbeddingCap` spans of complete,
    /// which finishes inline). Returns `nil` when more than `inlineEmbeddingCap`
    /// read spans remain unembedded so the caller falls back cleanly to upstream
    /// retrieval without ever searching a half-embedded book.
    public func retrieveIfReady(
        sanitisedQuestion: String,
        knownNames: [String],
        bookNames: Set<String>,
        options: AskProfile.SemanticOptions,
        fallbackLimit: Int,
        isBookText: Bool = false,
    ) async throws -> [PassageRanker.Ranked]? {
        guard let catchUp = try await catchUpForQuery() else { return nil }
        try Task.checkCancellation()

        let clock = ContinuousClock()
        let queryStart = clock.now
        guard let queryVector = try await embedder.embed([sanitisedQuestion], mode: .query).first,
              !queryVector.isEmpty
        else { return nil }
        let queryMs = EmbeddingMath.milliseconds(since: queryStart, on: clock)

        let scoreStart = clock.now
        // Read strictly bounded span vectors from SQLite, then run cosine + RRF
        // scoring here off the store actor's executor.
        let admittedSpans = try await store.embeddedSpans(
            in: bookUUID,
            modelID: embedder.modelID,
            before: boundary,
        )
        guard !admittedSpans.isEmpty else { return nil }

        let limit = options.excerptLimit ?? fallbackLimit
        var ftsHits: [RetrievedPassage] = []
        if !sanitisedQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let terms = QueryTerms.extract(
                from: sanitisedQuestion, knownNames: knownNames, bookNames: bookNames,
                isBookText: isBookText,
            )
            if let pattern = FTSQuery.any(terms.searchTokens) {
                ftsHits = try await store.passages(
                    matching: pattern,
                    in: bookUUID,
                    before: boundary,
                    order: .relevance,
                    limit: Limits.ftsCandidatePool,
                )
            }
        }

        let selected = Self.selectSpans(
            queryVector: queryVector,
            admittedSpans: admittedSpans,
            ftsHits: ftsHits,
            boundary: boundary,
            limit: limit,
            neighbourRadius: options.neighbourRadius,
            neighbourTopK: min(Limits.neighbourTopK, limit),
            recencySpans: options.recencySpans,
            rrfK: Limits.rrfK,
        )
        guard !selected.isEmpty else { return nil }

        let reconstructed = try await store.reconstructSpans(selected, in: bookUUID, before: boundary)
        IssaLog.info("ask semantic retrieval", [
            "book": bookUUID,
            "candidates": String(admittedSpans.count),
            "returned": String(reconstructed.count),
            "catchUpSpans": String(catchUp.spans),
            "catchUpMs": String(catchUp.milliseconds),
            "queryMs": String(queryMs),
            "scoreMs": String(EmbeddingMath.milliseconds(since: scoreStart, on: clock)),
        ])
        return reconstructed
    }

    /// Whether a live question can search this book's read chapters by meaning
    /// right now, finishing a short tail of unembedded spans on the way.
    ///
    /// The one gate for the open book, whether it is asked about alone or as
    /// the last volume of a series: the model has to be resident, and the
    /// spans up to the boundary embedded or few enough to finish here
    /// (`Limits.inlineEmbeddingCap`).
    ///
    /// - Returns: how many spans were finished inline and how long that took,
    ///   or nil when the caller should fall back to keyword search.
    func catchUpForQuery() async throws -> (spans: Int, milliseconds: Int)? {
        // Never stall a live question behind a 20–63s cold CoreML compile/load;
        // fall back immediately to fast keyword/full-read retrieval while
        // background prewarm finishes for the next question.
        guard await embedder.isReadyForImmediateQuery() else { return nil }
        let progress = try await store.embeddingProgress(
            in: bookUUID,
            modelID: embedder.modelID,
            upToSpine: boundary.spineIndex,
            ensureSpans: true,
        )
        let missing = max(0, progress.total - progress.embedded)
        guard progress.total > 0 else { return nil }
        guard missing <= Limits.inlineEmbeddingCap else {
            IssaLog.info("ask semantic skipped", [
                "book": bookUUID,
                "embedded": String(progress.embedded),
                "total": String(progress.total),
                "missing": String(missing),
            ])
            return nil
        }
        guard missing > 0 else { return (0, 0) }
        let clock = ContinuousClock()
        let catchUpStart = clock.now
        _ = try await store.ensureEmbeddings(
            in: bookUUID,
            embedder: embedder,
            upToSpine: boundary.spineIndex,
            batchSize: Limits.indexingBatchSize,
        )
        return (missing, EmbeddingMath.milliseconds(since: catchUpStart, on: clock))
    }

    /// Pure ranking & selection stage (tested directly without CoreML or SQLite).
    static func selectSpans(
        queryVector: [Float],
        admittedSpans: [EmbeddedSpan],
        ftsHits: [RetrievedPassage],
        boundary: ReadingBoundary,
        limit: Int,
        neighbourRadius: Int = Limits.neighbourRadius,
        neighbourTopK: Int = Limits.neighbourTopK,
        recencySpans: Int = 3,
        rrfK: Double = Limits.rrfK,
    ) -> [(span: EmbeddedSpan, priority: Int)] {
        selectPooledSpans(
            queryVector: queryVector,
            admittedSpans: admittedSpans.map { (volumeIndex: 0, span: $0) },
            ftsHitsByVolume: ftsHits.isEmpty ? [] : [(volumeIndex: 0, hits: ftsHits)],
            currentVolumeIndex: 0,
            currentBoundary: boundary,
            limit: limit,
            currentFloor: 0,
            neighbourRadius: neighbourRadius,
            neighbourTopK: neighbourTopK,
            recencySpans: recencySpans,
            rrfK: rrfK,
        ).map { (span: $0.span, priority: $0.priority) }
    }

    /// Shared pure span selection across one or more volumes (single-book is
    /// `volumeIndex = 0, currentFloor = 0`). Per-volume FTS hit lists are
    /// rank-interleaved rather than compared by raw cross-database `bm25()`.
    ///
    /// - Parameter currentFloor: how many of the `limit` slots the open book's
    ///   best hits are guaranteed. The ones the pooled ranking would not have
    ///   reached are promoted into it.
    static func selectPooledSpans(
        queryVector: [Float],
        admittedSpans: [(volumeIndex: Int, span: EmbeddedSpan)],
        ftsHitsByVolume: [(volumeIndex: Int, hits: [RetrievedPassage])],
        currentVolumeIndex: Int,
        currentBoundary: ReadingBoundary,
        limit: Int,
        currentFloor: Int,
        neighbourRadius: Int = Limits.neighbourRadius,
        neighbourTopK: Int = Limits.neighbourTopK,
        recencySpans: Int = 3,
        rrfK: Double = Limits.rrfK,
    ) -> [(volumeIndex: Int, span: EmbeddedSpan, priority: Int)] {
        guard !admittedSpans.isEmpty, limit > 0 else { return [] }

        typealias Candidate = (volumeIndex: Int, span: EmbeddedSpan)

        struct SpanKey: Hashable {
            let volumeIndex: Int
            let spineIndex: Int
            let spanOrdinal: Int
        }

        struct SpineKey: Hashable {
            let volumeIndex: Int
            let spineIndex: Int
        }

        func key(_ item: Candidate, offsetBy delta: Int = 0) -> SpanKey {
            SpanKey(
                volumeIndex: item.volumeIndex,
                spineIndex: item.span.spineIndex,
                spanOrdinal: item.span.spanOrdinal + delta,
            )
        }

        var scoredDense = admittedSpans.map { item in
            (item: item, score: EmbeddingMath.cosine(queryVector, item.span.vector))
        }
        scoredDense.sort { $0.score > $1.score }

        var ordinalRanges: [SpineKey: [(startOrdinal: Int, endOrdinal: Int, key: SpanKey)]] = [:]
        var spanByKey: [SpanKey: Candidate] = [:]
        spanByKey.reserveCapacity(admittedSpans.count)
        for item in admittedSpans {
            spanByKey[key(item)] = item
            ordinalRanges[SpineKey(volumeIndex: item.volumeIndex, spineIndex: item.span.spineIndex), default: []]
                .append((item.span.startOrdinal, item.span.endOrdinal, key(item)))
        }

        // Rank-interleave FTS hits across volumes (preserving exact single-book
        // order when `ftsHitsByVolume.count == 1`) so cross-DB IDF skew never
        // distorts RRF ranks.
        var ftsRanks: [SpanKey: Int] = [:]
        let ftsHits = interleave(ftsHitsByVolume.map { group in
            group.hits.map { (volumeIndex: group.volumeIndex, passage: $0.passage) }
        })
        for hit in ftsHits {
            let ordinal = hit.passage.ordinal
            let ranges = ordinalRanges[SpineKey(volumeIndex: hit.volumeIndex, spineIndex: hit.passage.spineIndex)]
            if let match = ranges?.first(where: { ordinal >= $0.startOrdinal && ordinal <= $0.endOrdinal }),
               ftsRanks[match.key] == nil {
                ftsRanks[match.key] = ftsRanks.count + 1
            }
        }
        let ordered: [Candidate]
        if ftsRanks.isEmpty {
            ordered = scoredDense.map(\.item)
        } else {
            var fused = scoredDense.enumerated().map { index, scored in
                let denseScore = 1.0 / (rrfK + Double(index + 1))
                let ftsScore = ftsRanks[key(scored.item)].map { 1.0 / (rrfK + Double($0)) } ?? 0.0
                return (item: scored.item, score: denseScore + ftsScore)
            }
            fused.sort { $0.score > $1.score }
            ordered = fused.map(\.item)
        }

        // The primaries, best first. With a floor, the open book's best hits
        // that the pooled ranking would have left out of its share are
        // promoted and taken turn about with the pooled ones, so neither band
        // outranks the other wholesale; everything else follows in pooled order.
        var primaries = ordered
        var promoted: Set<SpanKey> = []
        let floor = min(max(0, currentFloor), limit)
        if floor > 0 {
            let pooled = ordered.prefix(limit - floor)
            let rest = ordered.dropFirst(limit - floor)
            let owed = floor - pooled.count(where: { $0.volumeIndex == currentVolumeIndex })
            let promotedHits = rest.filter { $0.volumeIndex == currentVolumeIndex }.prefix(max(0, owed))
            promoted = Set(promotedHits.map { key($0) })
            primaries = interleave([Array(pooled), Array(promotedHits)])
                + rest.filter { !promoted.contains(key($0)) }
        }

        // Priority layout designed for `PassageRanker.best` (which breaks ties by
        // book order, where current-chapter spans sit last):
        //   0             → top semantic hit
        //   1             → immediate current-chapter recency spans (last 2)
        //   2, 4, 6, ...  → remaining primary semantic hits
        //   3, 5, 7, ...  → ±1 neighbour spans (never crossing `boundary`, since
        //                    `spanByKey` holds only `admittedSpans`)
        //   10_000+       → earlier current-chapter recency spans
        //
        // One pass, so a priority is given once and only ever grows.
        var selectedPriorities: [SpanKey: Int] = [:]
        var rank = 0
        for item in primaries {
            // A promoted hit keeps its place until it is taken: the hits ahead
            // of it, and their neighbours, fill only the room left over.
            promoted.remove(key(item))
            let cap = limit - promoted.count(where: { selectedPriorities[$0] == nil })
            if selectedPriorities.count >= limit { break }
            guard selectedPriorities.count < cap else { continue }
            let primaryPriority = rank == 0 ? 0 : (rank * 2)
            let neighbourPriority = primaryPriority + 1 + (rank == 0 ? 2 : 0)
            let currentRank = rank
            rank += 1

            if selectedPriorities[key(item)] == nil {
                selectedPriorities[key(item)] = primaryPriority
            }
            if currentRank < neighbourTopK, neighbourRadius > 0 {
                for delta in -neighbourRadius ... neighbourRadius where delta != 0 {
                    guard selectedPriorities.count < cap else { break }
                    let neighbourKey = key(item, offsetBy: delta)
                    if spanByKey[neighbourKey] != nil, selectedPriorities[neighbourKey] == nil {
                        selectedPriorities[neighbourKey] = neighbourPriority
                    }
                }
            }
        }

        if recencySpans > 0 {
            let chapterSpans = Array(
                admittedSpans
                    .filter { $0.volumeIndex == currentVolumeIndex && $0.span.spineIndex == currentBoundary.spineIndex }
                    .suffix(recencySpans),
            )
            let immediateCount = min(Limits.immediateRecencySpans, chapterSpans.count)
            let immediateStart = chapterSpans.count - immediateCount
            for (index, item) in chapterSpans.enumerated() {
                if index >= immediateStart {
                    selectedPriorities[key(item)] = min(selectedPriorities[key(item)] ?? 1, 1)
                } else if selectedPriorities[key(item)] == nil {
                    // Lower priority value is kept longer; drop oldest recency
                    // spans first when a full prompt trims its tail.
                    selectedPriorities[key(item)] = 10_000 + (immediateStart - 1 - index)
                }
            }
        }

        return selectedPriorities
            .sorted {
                ($0.key.volumeIndex, $0.key.spineIndex, $0.key.spanOrdinal)
                    < ($1.key.volumeIndex, $1.key.spineIndex, $1.key.spanOrdinal)
            }
            .compactMap { key, priority in
                guard let item = spanByKey[key] else { return nil }
                return (volumeIndex: item.volumeIndex, span: item.span, priority: priority)
            }
    }
}

/// One embedded span's metadata and L2-normalised vector read out of `embed_span`.
public struct EmbeddedSpan: Sendable {
    public let spineIndex: Int
    public let spanOrdinal: Int
    public let startOrdinal: Int
    public let endOrdinal: Int
    public let startOffset: Int
    public let endOffset: Int
    public let vector: [Float]

    public init(
        spineIndex: Int,
        spanOrdinal: Int,
        startOrdinal: Int,
        endOrdinal: Int,
        startOffset: Int,
        endOffset: Int,
        vector: [Float],
    ) {
        self.spineIndex = spineIndex
        self.spanOrdinal = spanOrdinal
        self.startOrdinal = startOrdinal
        self.endOrdinal = endOrdinal
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.vector = vector
    }
}
