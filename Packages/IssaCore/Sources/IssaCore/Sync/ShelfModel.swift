import Foundation
import Observation

/// A reader's shelves, as the app shows them: the server's, kept for when there
/// is no connection, with what the reader has just changed already in them.
///
/// Changes are not queued for later, as a rating is. A shelf is a list, sent
/// whole, and one written from a list a week old would undo what was done to it
/// on another device since. Without a connection a change is refused, and the
/// reader told.
@MainActor
@Observable
public final class ShelfModel {
    /// What a smart shelf holds, as far as it has been asked.
    public struct Contents: Codable, Hashable, Sendable {
        public var count: Int
        /// All of them once its page has been opened, and until then the first few.
        public var bookUUIDs: [String]

        public init(count: Int, bookUUIDs: [String]) {
            self.count = count
            self.bookUUIDs = bookUUIDs
        }
    }

    /// Every shelf, in the server's order. Nil where the server has none to give,
    /// or has yet to say: nothing about shelves is shown.
    public private(set) var shelves: [Shelf]?
    private var smart: [String: Contents] = [:]
    /// Which smart shelves hold a book, for the books asked about.
    private var standing: [String: Set<String>] = [:]
    /// Moves when what `standing` says may no longer be so.
    public private(set) var revision = 0

    private var service: ShelfService?
    private var store: LibraryStore?
    /// Whose shelves these are. Moved by a sign-out, so that an answer on its way
    /// to one reader is not given to the next.
    private var epoch = 0
    /// Moved by every change, so that a list asked for before one is not put over it.
    private var changes = 0
    private var tail: Task<Void, Never>?

    /// What the reader has put on or taken off and the server has yet to confirm:
    /// shelf → book → whether it is on, and which change said so.
    @ObservationIgnored private var pending: [String: [String: (isOn: Bool, change: Int)]] = [:]
    /// What the server last said is on each shelf the reader fills: where a change
    /// it will not have goes back to. What is on the screen has in it every other
    /// change still on its way.
    @ObservationIgnored private var confirmed: [String: [String]] = [:]

    public init() {}

    /// The most covers a shelf's tile draws, with some to spare for books this
    /// device has not heard of.
    static let peek = 4

    // MARK: - Whose

    /// Shows what was kept for this account, and asks `client` from now on.
    public func open(client: APIClient, store: LibraryStore?) async {
        service = ShelfService(client: client)
        self.store = store
        let epoch = epoch
        guard shelves == nil, let kept = try? await store?.accountValue(.shelves, as: [Shelf].self),
              epoch == self.epoch, shelves == nil
        else { return }
        shelves = kept
        confirm(kept)
        let contents = (try? await store?.accountValue(.smartShelfBooks, as: [String: Contents].self)) ?? nil
        guard epoch == self.epoch, smart.isEmpty else { return }
        smart = contents ?? [:]
    }

    /// Forgets everything, for an account that has gone. Its own store has been
    /// cleared with the rest of what it kept.
    public func close() {
        epoch += 1
        service = nil
        store = nil
        shelves = nil
        smart = [:]
        standing = [:]
        pending = [:]
        confirmed = [:]
        tail = nil
        revision += 1
    }

    // MARK: - Reading

    public func shelf(_ uuid: String) -> Shelf? { shelves?.first { $0.uuid == uuid } }

    /// The books on a shelf, as far as they are known.
    public func bookUUIDs(on shelf: Shelf) -> [String] {
        shelf.isSmart ? smart[shelf.uuid]?.bookUUIDs ?? [] : shelf.bookUUIDs
    }

    /// How many books a shelf holds. Nil for a smart one not yet asked.
    public func count(of shelf: Shelf) -> Int? {
        shelf.isSmart ? smart[shelf.uuid]?.count : shelf.bookUUIDs.count
    }

    /// The shelves a book is on, in the server's order.
    public func shelves(holding bookUUID: String) -> [Shelf] {
        let standing = standing[bookUUID] ?? []
        return (shelves ?? []).filter {
            $0.isSmart ? standing.contains($0.uuid) : $0.bookUUIDs.contains(bookUUID)
        }
    }

    /// The name is taken by another shelf.
    public func isTaken(_ name: String, except uuid: String? = nil) -> Bool {
        (shelves ?? []).contains { $0.uuid != uuid && Shelf.isSameName($0.name, name) }
    }

    // MARK: - Asking

    /// Asks the server for every shelf, and how many books each smart one holds.
    public func refresh() async {
        guard let service else { return }
        let (epoch, changes) = (epoch, changes)
        let answer: [Shelf]?
        do { answer = try await service.all() } catch { return }
        guard epoch == self.epoch, changes == self.changes else { return }
        shelves = answer
        confirmed = [:]
        confirm(answer ?? [])
        standing = [:]
        revision += 1
        let gathering = (answer ?? []).filter(\.isSmart)
        smart = smart.filter { kept in gathering.contains { $0.uuid == kept.key } }
        // With what is on its way to the server still on it.
        for uuid in pending.keys { show(uuid) }
        await keep()
        guard !gathering.isEmpty else { return }

        let counts = try? await service.counts()
        let asked = await Self.each(gathering, atOnce: 3) { shelf -> Contents? in
            if let matches = counts?[shelf.uuid] {
                // How many match. The shelf keeps to fewer where it has a limit.
                let count = min(matches, shelf.limitCount ?? matches)
                return (try? await service.books(on: shelf.uuid, first: Self.peek)).map { .init(count: count, bookUUIDs: $0) }
            }
            return (try? await service.books(on: shelf.uuid)).map { .init(count: $0.count, bookUUIDs: $0) }
        }
        guard epoch == self.epoch, changes == self.changes else { return }
        for (shelf, contents) in asked {
            guard let contents else { continue }
            // All of them, if they have been asked for and still begin the same.
            if let known = smart[shelf.uuid], known.count == contents.count, known.bookUUIDs.count == known.count,
               Array(known.bookUUIDs.prefix(Self.peek)) == contents.bookUUIDs { continue }
            smart[shelf.uuid] = contents
        }
        await keep()
    }

    /// Asks for all of a shelf's books, for its page.
    public func load(_ shelf: Shelf) async throws {
        guard let service else { return }
        let (epoch, changes) = (epoch, changes)
        if shelf.isSmart {
            let books = try await service.books(on: shelf.uuid)
            guard epoch == self.epoch, self.shelf(shelf.uuid)?.isSmart == true else { return }
            smart[shelf.uuid] = Contents(count: books.count, bookUUIDs: books)
        } else {
            let fresh = try await service.shelf(shelf.uuid)
            guard epoch == self.epoch, changes == self.changes else { return }
            adopt(fresh)
        }
        await keep()
    }

    /// Finds which smart shelves hold a book, for its page.
    public func findSmartShelves(holding book: Book) async {
        guard let service, standing[book.uuid] == nil else { return }
        let gathering = (shelves ?? []).filter(\.isSmart)
        guard !gathering.isEmpty else { return }
        let (epoch, revision) = (epoch, revision)
        let asked = await Self.each(gathering, atOnce: 4) { try? await service.holds(book, on: $0) }
        guard epoch == self.epoch, revision == self.revision else { return }
        standing[book.uuid] = Set(asked.filter { $0.1 == true }.map(\.0.uuid))
    }

    /// Something a rule can be about has changed on this device: a status, a
    /// rating, a place.
    public func forgetSmartShelves(holding bookUUID: String) {
        guard standing.removeValue(forKey: bookUUID) != nil else { return }
        revision += 1
    }

    /// What a smart shelf would hold with these rules.
    public func preview(of shelf: Shelf) async throws -> ShelfService.Preview {
        guard let service else { throw CancellationError() }
        return try await service.preview(of: shelf)
    }

    private nonisolated static func each<Answer: Sendable>(
        _ shelves: [Shelf], atOnce most: Int, _ ask: @escaping @Sendable (Shelf) async -> Answer,
    ) async -> [(Shelf, Answer)] {
        await withTaskGroup(of: (Shelf, Answer).self) { group in
            var waiting = shelves[...]
            var answers: [(Shelf, Answer)] = []
            for shelf in waiting.prefix(most) { group.addTask { (shelf, await ask(shelf)) } }
            waiting = waiting.dropFirst(most)
            while let answer = await group.next() {
                answers.append(answer)
                if let shelf = waiting.popFirst() { group.addTask { (shelf, await ask(shelf)) } }
            }
            return answers
        }
    }

    // MARK: - Changing

    /// Puts books on a shelf the reader fills, or takes them off. Shown at once,
    /// and put back if the server will not have it.
    public func put(_ bookUUIDs: [String], on isOn: Bool, shelf uuid: String) async throws {
        changes += 1
        let change = changes
        for book in bookUUIDs { pending[uuid, default: [:]][book] = (isOn, change) }
        show(uuid)
        let epoch = epoch
        do {
            try await inTurn { service in
                try await service.put(bookUUIDs, on: isOn, shelf: uuid)
            } then: { self.settle(bookUUIDs, shelf: uuid, change: change); self.adopt($0) }
        } catch {
            guard epoch == self.epoch else { throw error }
            settle(bookUUIDs, shelf: uuid, change: change)
            if var all = shelves, let index = all.firstIndex(where: { $0.uuid == uuid }), let books = confirmed[uuid] {
                all[index].bookUUIDs = books
                shelves = all
                show(uuid)
            }
            await keep()
            throw error
        }
    }

    /// Makes a shelf the reader fills.
    @discardableResult
    public func create(named name: String, books: [String]) async throws -> Shelf {
        try await inTurn { try await $0.create(named: name, books: books) } then: { self.adopt($0) }
    }

    /// Makes a smart shelf.
    @discardableResult
    public func create(smart shelf: Shelf) async throws -> Shelf {
        let made = try await inTurn { try await $0.create(smart: shelf) } then: { self.adopt($0) }
        await gatherAgain(made)
        return made
    }

    public func rename(_ uuid: String, to name: String) async throws {
        try await inTurn { try await $0.rename(uuid, to: name) } then: { self.adopt($0) }
    }

    /// Saves what was changed of a smart shelf's rules, order and limit.
    public func saveRules(of shelf: Shelf, from original: Shelf) async throws {
        await gatherAgain(try await inTurn { try await $0.saveRules(of: shelf, from: original) } then: { self.adopt($0) })
    }

    public func delete(_ uuid: String) async throws {
        try await inTurn { try await $0.delete(uuid) } then: {
            self.shelves?.removeAll { $0.uuid == uuid }
            self.smart[uuid] = nil
            self.pending[uuid] = nil
            self.confirmed[uuid] = nil
        }
    }

    /// One change at a time. The server is sent a shelf's whole list, so two books
    /// ticked one after the other, each from the list as it was before either,
    /// would leave only the second.
    @discardableResult
    private func inTurn<Answer: Sendable>(
        _ change: @escaping @Sendable (ShelfService) async throws -> Answer,
        then apply: @escaping @MainActor (Answer) -> Void,
    ) async throws -> Answer {
        guard let service else { throw CancellationError() }
        let (epoch, previous) = (epoch, tail)
        changes += 1
        let work = Task { @MainActor in
            await previous?.value
            guard epoch == self.epoch else { throw CancellationError() }
            let answer = try await change(service)
            guard epoch == self.epoch else { throw CancellationError() }
            self.changes += 1
            apply(answer)
            await self.keep()
            return answer
        }
        tail = Task { _ = try? await work.value }
        return try await work.value
    }

    /// Takes a shelf as the server has it, with what is still on its way there.
    private func adopt(_ shelf: Shelf) {
        var all = shelves ?? []
        if let index = all.firstIndex(where: { $0.uuid == shelf.uuid }) { all[index] = shelf } else { all.append(shelf) }
        shelves = all
        confirm([shelf])
        show(shelf.uuid)
    }

    private func confirm(_ shelves: [Shelf]) {
        for shelf in shelves { confirmed[shelf.uuid] = shelf.bookUUIDs }
    }

    private func show(_ uuid: String) {
        guard let waiting = pending[uuid] else { return }
        let inOrder = waiting.sorted { ($0.value.change, $0.key) < ($1.value.change, $1.key) }
        apply(inOrder.map { ($0.key, $0.value.isOn) }, to: uuid)
    }

    /// Written in one go. Reading `shelves` inside an assignment to it is an
    /// overlapping access, which ends the app.
    private func apply(_ changes: [(String, Bool)], to uuid: String) {
        guard var all = shelves, let index = all.firstIndex(where: { $0.uuid == uuid }) else { return }
        all[index].bookUUIDs = Self.applying(changes, to: all[index].bookUUIDs)
        shelves = all
    }

    private func settle(_ bookUUIDs: [String], shelf uuid: String, change: Int) {
        for book in bookUUIDs where pending[uuid]?[book]?.change == change { pending[uuid]?[book] = nil }
        if pending[uuid]?.isEmpty == true { pending[uuid] = nil }
    }

    nonisolated static func applying(_ changes: [(String, Bool)], to books: [String]) -> [String] {
        var books = books
        for (book, isOn) in changes {
            if !isOn { books.removeAll { $0 == book } } else if !books.contains(book) { books.append(book) }
        }
        return books
    }

    /// What it holds now that its rules are others. The rules are saved whether or
    /// not this answers: its page asks again.
    private func gatherAgain(_ shelf: Shelf) async {
        smart[shelf.uuid] = nil
        standing = [:]
        revision += 1
        try? await load(shelf)
    }

    private func keep() async {
        let (store, shelves, smart) = (store, shelves, smart)
        try? await store?.setAccountValue(shelves, for: .shelves)
        try? await store?.setAccountValue(smart, for: .smartShelfBooks)
    }
}
