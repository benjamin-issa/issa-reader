import Foundation
import IssaCore

/// What this account keeps about its books beyond its place in them: shelves,
/// rating categories, and the making of read-alongs.
extension AppModel {
    /// The account the server answered for. Nil until it has, and with no
    /// connection at launch.
    var account: User? {
        if case let .signedIn(user)? = session?.state { user } else { nil }
    }

    /// Whether there are shelves to show. Not on Storyteller 2, which has none,
    /// nor for an account that may not see the library.
    var hasShelves: Bool { shelves.shelves != nil && account?.canKeepShelves != false }
    /// Whether the account's own things may be changed: its stars, its shelves.
    /// Refused only where the server said so, so a launch without a connection
    /// still offers what the queue can keep.
    var canChangeThings: Bool { account?.canChangeThings != false }
    /// Whether it may make read-alongs. Only once the server has said so.
    var canMakeReadAlongs: Bool { account?.canMakeReadAlongs == true }

    /// What was kept from last time, for a launch with no connection.
    func openPersonal(session: Session, store: LibraryStore) async {
        let generation = catalogueGeneration
        await shelves.open(client: session.client, store: store)
        let kept = (try? await store.accountValue(.ratingDimensions, as: [RatingDimension].self)) ?? nil
        guard catalogueGeneration == generation, ratingDimensions == nil else { return }
        ratingDimensions = kept
    }

    /// Asks for the shelves and the rating categories, with the library.
    ///
    /// A server known to be Storyteller 2 is not asked, unless something is kept
    /// from when it was Storyteller 3: one put back to version 2 has no shelves,
    /// and its answer takes them off the screen. One not yet known is asked too:
    /// what it is, is found out beside the first refresh and not before it.
    func refreshPersonal(session: Session, generation: Int) async {
        guard catalogueGeneration == generation, self.session === session else { return }
        let isVersion2 = session.capabilities.generation == .v2
        if isVersion2, shelves.shelves == nil, ratingDimensions == nil { return }
        await shelves.open(client: session.client, store: store)
        guard catalogueGeneration == generation, self.session === session else { return }
        if isVersion2 {
            ratingDimensions = nil
            try? await store?.setAccountValue([RatingDimension]?.none, for: .ratingDimensions)
            await shelves.refresh()
            return
        }
        async let refreshing: Void = shelves.refresh()
        let answer = try? await LibraryService(client: session.client).ratingDimensions()
        await refreshing
        guard catalogueGeneration == generation, self.session === session, let answer else { return }
        ratingDimensions = answer
        try? await store?.setAccountValue(answer, for: .ratingDimensions)
    }

    /// The categories to score a book in, or to show its scores by. None on a
    /// server that has no such thing, unless the book has scores all the same.
    func scoreCategories(for rating: PersonalRating?) -> [RatingDimension] {
        guard ratingDimensions != nil || rating?.scores.isEmpty == false else { return [] }
        return RatingDimension.shown(ratingDimensions, scored: rating)
    }

    /// The names a smart shelf's rules are shown with.
    var libraryNames: LibraryNames {
        LibraryNames(books: books, statuses: statuses, dimensions: ratingDimensions)
    }

    /// Changes a shelf, and says why where the server would not.
    ///
    /// - Returns: nil once it is done.
    func changeShelf(_ change: @MainActor (ShelfModel) async throws -> Void) async -> String? {
        do {
            try await change(shelves)
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            IssaLog.failure("shelf change", error)
            return AppFacingError.text(for: error)
        }
    }

    // MARK: - Making a read-along

    /// Asks the server to make a book's read-along, and then how it stands.
    ///
    /// - Returns: why not, where the server would not.
    func makeReadAlong(_ request: ReadAlongRequest, for book: Book) async -> String? {
        await tellingServer(about: book) { try await $0.makeReadAlong(request, for: book.uuid) }
    }

    /// Takes it out of the queue, or stops it part-way.
    func stopReadAlong(for book: Book) async -> String? {
        await tellingServer(about: book) { try await $0.stopReadAlong(for: book.uuid) }
    }

    private func tellingServer(
        about book: Book, _ tell: @MainActor (LibraryMutationService) async throws -> Void,
    ) async -> String? {
        guard let session else { return nil }
        do {
            try await tell(LibraryMutationService(client: session.client))
        } catch is CancellationError {
            return nil
        } catch {
            IssaLog.failure("read-along", error, ["book": book.uuid])
            return AppFacingError.text(for: error)
        }
        await refresh(book: book)
        return nil
    }
}
