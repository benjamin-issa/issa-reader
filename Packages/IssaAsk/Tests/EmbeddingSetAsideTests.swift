import Foundation
import Synchronization
import Testing

@testable import IssaAsk

/// An embedder that cannot embed some texts, and can be told to stop working
/// altogether, with a record of what it was asked.
final class PickyEmbedder: EmbeddingModel, Sendable {
    struct Refused: Error {}

    enum Refusal: Sendable {
        /// Throws for the whole call, as the Core ML model does.
        case throwing
        /// Answers the call, with a vector nothing can use for that text.
        case badVector
    }

    let modelID = "picky-emb-v1"
    private let refuses: @Sendable (String) -> Bool
    private let refusal: Refusal
    private let state = Mutex<(broken: Bool, controlAsked: Int, failFirstBatch: Bool, calls: Int)>((false, 0, false, 0))

    init(refusal: Refusal = .throwing, refuses: @escaping @Sendable (String) -> Bool) {
        self.refusal = refusal
        self.refuses = refuses
    }

    /// From now on nothing embeds, the control text included.
    func breakDown() { state.withLock { $0.broken = true } }
    /// The next call with more than one text fails once, whatever is in it.
    func failNextBatchOnce() { state.withLock { $0.failFirstBatch = true } }
    var controlAsked: Int { state.withLock { $0.controlAsked } }
    var calls: Int { state.withLock { $0.calls } }

    func embed(_ texts: [String], mode _: EmbeddingMode) async throws -> [[Float]] {
        let (broken, failBatch) = state.withLock { state -> (Bool, Bool) in
            state.calls += 1
            if texts == [AskIndexStore.embeddingControlText] { state.controlAsked += 1 }
            let failBatch = state.failFirstBatch && texts.count > 1
            if failBatch { state.failFirstBatch = false }
            return (state.broken, failBatch)
        }
        if broken || failBatch { throw Refused() }
        switch refusal {
        case .throwing:
            if texts.contains(where: refuses) { throw Refused() }
            return texts.map { _ in Self.good }
        case .badVector:
            return texts.map { refuses($0) ? [0, .nan, 0, 0] : Self.good }
        }
    }

    static let good: [Float] = EmbeddingMath.l2Normalize([0.5, 0.25, 0.75, 0.1])
}

@Suite("EmbeddingSetAsideTests")
struct EmbeddingSetAsideTests {
    /// Embeds the whole book in small batches, as the scheduler does, with a
    /// ceiling so a loop that never ends fails the test instead of hanging it.
    private static func indexWholeBook(
        _ store: AskIndexStore, _ bookUUID: String, with embedder: any EmbeddingModel, batch: Int = 4,
    ) async throws -> Int {
        var settled = 0
        for _ in 0..<2_000 {
            let n = try await store.embedNextBatch(in: bookUUID, embedder: embedder, scope: .all, maxSpans: batch)
            if n == 0 { return settled }
            settled += n
        }
        Issue.record("indexing did not finish")
        return settled
    }

    private static func endOfBook() -> ReadingBoundary {
        ReadingBoundary(spineIndex: 10_000, charOffset: 0)
    }

    @Test(
        "a span the model cannot embed is set aside, and the rest of the book is indexed",
        arguments: [PickyEmbedder.Refusal.throwing, .badVector],
    )
    func unembeddableSpanDoesNotHoldUpTheBook(refusal: PickyEmbedder.Refusal) async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        // Dinah, Alice's cat, comes up in a few spans scattered through the book.
        let embedder = PickyEmbedder(refusal: refusal) { $0.contains("Dinah") }

        let settled = try await Self.indexWholeBook(store, source.bookUUID, with: embedder)

        let progress = try await store.embeddingProgress(in: source.bookUUID, modelID: embedder.modelID)
        #expect(progress.total > 20)
        // Every span is done with: nothing is left pending behind the bad ones.
        #expect(progress.embedded == progress.total)
        #expect(settled == progress.total)

        // The ones set aside are not searched, and nothing else is missing.
        let searchable = try await store.embeddedSpans(
            in: source.bookUUID, modelID: embedder.modelID, before: Self.endOfBook(),
        )
        #expect(searchable.count < progress.total)
        #expect(searchable.count > progress.total / 2)
        #expect(searchable.allSatisfy { $0.vector == PickyEmbedder.good })

        // And a later pass has nothing to do: they do not come back.
        let callsBefore = embedder.calls
        #expect(try await store.embedNextBatch(in: source.bookUUID, embedder: embedder, scope: .all) == 0)
        #expect(embedder.calls == callsBefore)
    }

    @Test("a span that fails with its batch and embeds on its own is kept, not set aside")
    func passingFailureIsNotHeldAgainstASpan() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let embedder = PickyEmbedder { _ in false }
        embedder.failNextBatchOnce()

        _ = try await Self.indexWholeBook(store, source.bookUUID, with: embedder)

        let progress = try await store.embeddingProgress(in: source.bookUUID, modelID: embedder.modelID)
        let searchable = try await store.embeddedSpans(
            in: source.bookUUID, modelID: embedder.modelID, before: Self.endOfBook(),
        )
        #expect(progress.embedded == progress.total)
        #expect(searchable.count == progress.total)
    }

    @Test("a model that has stopped working sets nothing aside: every span waits for a later pass")
    func brokenModelMarksNothing() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        let embedder = PickyEmbedder { _ in false }
        embedder.breakDown()

        await #expect(throws: PickyEmbedder.Refused.self) {
            try await store.embedNextBatch(in: source.bookUUID, embedder: embedder, scope: .all, maxSpans: 4)
        }
        // It was asked the control text, which is how the fault was laid at its door.
        #expect(embedder.controlAsked == 1)
        let progress = try await store.embeddingProgress(in: source.bookUUID, modelID: embedder.modelID)
        #expect(progress.total > 0)
        #expect(progress.embedded == 0)
    }

    @Test("a lone span is set aside only once the control text shows the model works")
    func loneSpanNeedsTheControlText() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        // Refuses every span of the book, and nothing else.
        let embedder = PickyEmbedder { $0 != AskIndexStore.embeddingControlText }

        // One span in the batch, so no neighbour can vouch for the model.
        let settled = try await store.embedNextBatch(
            in: source.bookUUID, embedder: embedder, scope: .all, maxSpans: 1,
        )
        #expect(settled == 1)
        #expect(embedder.controlAsked == 1)
        let progress = try await store.embeddingProgress(in: source.bookUUID, modelID: embedder.modelID)
        #expect(progress.embedded == 1)
        let searchable = try await store.embeddedSpans(
            in: source.bookUUID, modelID: embedder.modelID, before: Self.endOfBook(),
        )
        #expect(searchable.isEmpty)
    }
}
