import Foundation
import Testing

@testable import IssaCore

private func temporaryDirectory() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
        .appending(path: "issa-store-\(UUID().uuidString)", directoryHint: .isDirectory)
}

private func sampleBooks() throws -> [Book] {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/books", withExtension: "json"))
    return try JSONDecoder().decode([Book].self, from: Data(contentsOf: url))
}

struct LibraryStoreTests {
    @Test("round-trips the catalogue captured from a real server")
    func roundTrips() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)

        let books = try sampleBooks()
        #expect(try await store.isEmpty)
        try await store.replaceCatalogue(books)
        #expect(try await !store.isEmpty)

        let restored = try await store.allBooks()
        #expect(restored.count == books.count)
        // The whole payload survives, not just the columns lifted out for
        // querying — a book must come back with its creators and formats.
        let alice = try #require(restored.first { $0.title.hasPrefix("Alice") })
        #expect(alice.authors.first?.name == "Lewis Carroll")
        #expect(alice.ebook?.pageCount == 83)
        #expect(alice.status?.name != nil)
    }

    @Test("survives being reopened, which is the entire point")
    func persistsAcrossOpens() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let books = try sampleBooks()

        let first = try LibraryStore(serverKey: "http://example.test", directory: directory)
        try await first.replaceCatalogue(books)

        let second = try LibraryStore(serverKey: "http://example.test", directory: directory)
        #expect(try await second.allBooks().count == books.count)
    }

    @Test("two servers keep separate shelves")
    func separatePerServer() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let home = try LibraryStore(serverKey: "http://home.test", directory: directory)
        let other = try LibraryStore(serverKey: "http://other.test", directory: directory)

        try await home.replaceCatalogue(try sampleBooks())
        #expect(try await !home.isEmpty)
        #expect(try await other.isEmpty)
    }

    @Test("a refetch removes books the server has dropped")
    func removesDeleted() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        let books = try sampleBooks()

        try await store.replaceCatalogue(books)
        try await store.replaceCatalogue(Array(books.prefix(2)))
        #expect(try await store.allBooks().count == 2)
    }

    /// An empty catalogue is still the truth — every book was deleted
    /// server-side, or this account lost access to all of them. Guarding on
    /// the empty list used to keep the whole stale library on the shelf, and
    /// in search, until sign-out.
    @Test("a refetch that returns nothing empties the shelf")
    func removesEverythingWhenServerListsNothing() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)

        try await store.replaceCatalogue(try sampleBooks())
        try await store.replaceCatalogue([])
        #expect(try await store.isEmpty)
        // The FTS index must empty with the table, or search resurrects
        // books the shelf no longer shows.
        #expect(try await store.search("alice").isEmpty)
    }

    @Test("full-text search finds by title and by author")
    func searches() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        try await store.replaceCatalogue(try sampleBooks())

        #expect(try await store.search("alice").contains { $0.title.hasPrefix("Alice") })
        #expect(try await store.search("carroll").contains { $0.title.hasPrefix("Alice") })
        // Prefix matching: a search box filters as you type.
        #expect(try await store.search("wonder").contains { $0.title.contains("Wonderland") })
        #expect(try await store.search("zzzznope").isEmpty)
        // An empty query is not a filter.
        #expect(try await store.search("   ").count == (try await store.allBooks().count))
    }

    /// The bug this fixes: the index carried `title` and `byline` only, and
    /// `byline` is authors — so a narrator on a book that *has* an author, and
    /// every series and tag, returned nothing at all.
    @Test("search reaches narrator, series, tag and subtitle, not just title and author")
    func searchesEveryPromisedField() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        try await store.replaceCatalogue(try sampleBooks())

        func hitsAlice(_ query: String) async throws -> Bool {
            try await store.search(query).contains { $0.title.hasPrefix("Alice") }
        }

        #expect(try await hitsAlice("hoban"))            // narrator
        #expect(try await hitsAlice("piranesi"))         // series
        #expect(try await hitsAlice("fantasy"))          // tag
        #expect(try await hitsAlice("afternoon"))        // subtitle
        // And the two that already worked must keep working.
        #expect(try await hitsAlice("carroll"))
        #expect(try await hitsAlice("alice"))
    }

    /// The whole basis for not requiring a catalogue refresh: `json` already
    /// holds the entire encoded `Book`, so a row written before the new columns
    /// existed can be repaired locally, offline.
    @Test("the migration backfills rows that were written before the new columns")
    func migrationBackfillsExistingRows() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let books = try sampleBooks()

        // Write with the current schema, then blank the derived columns to
        // stand in for a row that predates them, and confirm a rebuild from
        // `json` alone restores searchability.
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        try await store.replaceCatalogue(books)
        try await store.eraseSearchFieldsForTesting()
        #expect(try await store.search("hoban").isEmpty)

        try await store.backfillSearchFieldsForTesting()
        #expect(try await store.search("hoban").contains { $0.title.hasPrefix("Alice") })
    }

    /// The LIKE fallback takes what was typed as text. `%` and `_` used to be
    /// wildcards, so a search for either returned the whole library.
    ///
    /// Each literal title has a rival spelled without the punctuation. FTS
    /// reads `%`, `_` and `\` as separators, so before these queries skipped
    /// it, `100%` found "100 Ways" too and never reached the literal match.
    @Test("a search for % or _ finds those characters, not everything")
    func likeWildcardsAreLiteral() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        // Six rows from however many the capture holds, each its own book.
        let captured = try sampleBooks()
        try #require(!captured.isEmpty)
        var books = (0..<6).map { index in
            var book = captured[index % captured.count]
            book.uuid = UUID().uuidString.lowercased()
            return book
        }
        books[0].title = "100% Pure"
        books[1].title = "a_b"
        books[2].title = "back\\slash"
        books[3].title = "100 Ways"
        books[4].title = "a b"
        books[5].title = "back slash"
        try await store.replaceCatalogue(books)

        #expect(try await store.search("%").map(\.title) == ["100% Pure"])
        #expect(try await store.search("_").map(\.title) == ["a_b"])
        #expect(try await store.search("100%").map(\.title) == ["100% Pure"])
        #expect(try await store.search("a_b").map(\.title) == ["a_b"])
        #expect(try await store.search("back\\slash").map(\.title) == ["back\\slash"])
        #expect(try await store.search("\\").map(\.title) == ["back\\slash"])
        // The rivals are still found the ordinary way.
        #expect(try await store.search("100").map(\.title).sorted() == ["100 Ways", "100% Pure"])
    }

    /// Keeping a literal query off FTS cost the words around the punctuation:
    /// one contiguous substring cannot match a reordered title, or a title
    /// beside its author. Such a query runs through FTS and keeps the rows
    /// that hold each marked term as typed.
    @Test("a query with % or _ still matches words in any order and any field")
    func literalTermsKeepFullTextSearch() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        let captured = try sampleBooks()
        try #require(!captured.isEmpty)
        var books = (0..<5).map { index in
            var book = captured[index % captured.count]
            book.uuid = UUID().uuidString.lowercased()
            return book
        }
        books[0].title = "100% Pure"
        books[0].authors = [Creator(uuid: "tolkien", name: "J. R. R. Tolkien")]
        books[1].title = "100 Ways"
        books[1].authors = [Creator(uuid: "tolkien", name: "J. R. R. Tolkien")]
        books[2].title = "Café_Noir"
        books[3].title = "Cafe Noir"
        books[4].title = "Pure Gold"
        try await store.replaceCatalogue(books)

        // Reordered, and in the other direction.
        #expect(try await store.search("Pure 100%").map(\.title) == ["100% Pure"])
        #expect(try await store.search("100% pure").map(\.title) == ["100% Pure"])
        // Across fields: the title carries the percent sign, the byline the name.
        #expect(try await store.search("100% tolkien").map(\.title) == ["100% Pure"])
        #expect(try await store.search("tolkien 100%").map(\.title) == ["100% Pure"])
        // FTS's Unicode folding survives; LIKE would not fold the accent.
        #expect(try await store.search("cafe_noir").map(\.title) == ["Café_Noir"])
        #expect(try await store.search("CAFÉ_NOIR").map(\.title) == ["Café_Noir"])
    }

    @Test("a single character still searches rather than returning nothing")
    func shortQueryFallsBack() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        try await store.replaceCatalogue(try sampleBooks())
        // An FTS pattern from one letter matches nothing useful; the LIKE
        // fallback is what stops a search box looking broken mid-word.
        #expect(try await !store.search("a").isEmpty)
    }
}

struct MutationQueueTests {
    private func makeQueue() async throws -> (MutationQueue, URL) {
        let directory = temporaryDirectory()
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        return (try MutationQueue(store: store), directory)
    }

    @Test("holds a write and gives it back")
    func holdsWrites() async throws {
        let (queue, directory) = try await makeQueue()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.status, bookUUID: "book-1", payload: Data("{}".utf8))
        let pending = try await queue.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.bookUUID == "book-1")
        #expect(pending.first?.kind == .status)
    }

    @Test("repeated positions for one book collapse to the newest")
    func collapsesPositions() async throws {
        let (queue, directory) = try await makeQueue()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Forty page turns on a train should send one position, not forty.
        for page in 1 ... 40 {
            try await queue.enqueue(.position, bookUUID: "book-1", payload: Data("\(page)".utf8))
        }
        let pending = try await queue.pending()
        #expect(pending.count == 1)
        #expect(String(decoding: pending[0].payload, as: UTF8.self) == "40")
    }

    /// A later position supersedes an earlier one, as before.
    @Test("a later position replaces the one waiting to be sent")
    func newerPositionReplacesOlder() async throws {
        let (queue, directory) = try await makeQueue()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.position, bookUUID: "b", payload: Data("100".utf8), supersedes: 100)
        try await queue.enqueue(.position, bookUUID: "b", payload: Data("200".utf8), supersedes: 200)
        let pending = try await queue.pending()
        #expect(pending.count == 1)
        #expect(String(decoding: pending[0].payload, as: UTF8.self) == "200")
    }

    /// The failure this exists for. A position generated out of order used to
    /// delete the queued one unconditionally — and while offline the queue is
    /// the only copy of where the reader is, so the good write was simply gone.
    @Test("an earlier position does not erase a later one waiting to be sent")
    func olderPositionDoesNotEraseNewer() async throws {
        let (queue, directory) = try await makeQueue()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.position, bookUUID: "b", payload: Data("200".utf8), supersedes: 200)
        let recorded = try await queue.enqueue(
            .position, bookUUID: "b", payload: Data("100".utf8), supersedes: 100)

        #expect(recorded == false, "the older write should be dropped, not queued")
        let pending = try await queue.pending()
        #expect(pending.count == 1)
        #expect(String(decoding: pending[0].payload, as: UTF8.self) == "200",
                "the newer write must survive")
    }

    @Test("different books and kinds are kept apart")
    func keepsDistinctWrites() async throws {
        let (queue, directory) = try await makeQueue()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.position, bookUUID: "a", payload: Data("1".utf8))
        try await queue.enqueue(.status, bookUUID: "a", payload: Data("2".utf8))
        try await queue.enqueue(.position, bookUUID: "b", payload: Data("3".utf8))
        #expect(try await queue.count == 3)
    }

    @Test("a write the server keeps refusing is eventually abandoned")
    func abandonsHopelessWrites() async throws {
        let (queue, directory) = try await makeQueue()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.rating, bookUUID: "gone", payload: Data("{}".utf8))
        let id = try await #require(queue.pending().first?.id)

        var abandoned = false
        for _ in 1 ... 8 where !abandoned {
            abandoned = try await queue.recordFailure(id, abandonAfter: 8)
        }
        // Otherwise one dead write blocks every later one behind it.
        #expect(abandoned)
        #expect(try await queue.count == 0)
    }

    @Test("survives a relaunch")
    func persists() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        let queue = try MutationQueue(store: store)
        try await queue.enqueue(.position, bookUUID: "book-1", payload: Data("x".utf8))

        let reopened = try await MutationQueue(
            store: try LibraryStore(serverKey: "http://example.test", directory: directory))
        #expect(try await reopened.count == 1)
    }
}

/// The store's filename has to be the same next launch, or the catalogue is
/// written once and never read again.
struct StoreFilenameTests {
    @Test("the same server always maps to the same file")
    func stableAcrossCalls() {
        let a = LibraryStore.filename(for: "http://storyteller.home.arpa:8001")
        let b = LibraryStore.filename(for: "http://storyteller.home.arpa:8001")
        #expect(a == b)
        // Swift's String.hashValue is seeded per process, so this must not be
        // derived from it — a fresh launch would look for a different file.
        // Pinned to the value SHA-256 actually gives this key (verify with
        // `printf 'http://storyteller.home.arpa:8001' | shasum -a 256 | cut -c1-16`);
        // any per-process derivation cannot reproduce it across launches.
        #expect(a == "960d97ea20ca5a43")
    }

    @Test("different servers map to different files")
    func distinctPerServer() {
        #expect(LibraryStore.filename(for: "http://a.test") != LibraryStore.filename(for: "http://b.test"))
    }

    @Test("the name is filesystem-safe whatever the URL contains")
    func safeCharacters() {
        let name = LibraryStore.filename(for: "https://user:pw@host:8001/path?q=1#frag")
        #expect(name.allSatisfy { $0.isHexDigit })
    }
}

/// Signing out has to take the account's books with it.
///
/// The bug: the token was cleared and the rows were not, and `connect()` showed
/// the cached shelf before authenticating — so a signed-out device walked past
/// the sign-in screen into a full library, across a cold launch.
@Suite("Signing out")
struct SignOutCleanupTests {
    @Test("the catalogue goes, and the reader's own annotations stay")
    func clearsBooksButKeepsAnnotations() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-signout-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)

        let url = try #require(Bundle.module.url(forResource: "Fixtures/books", withExtension: "json"))
        let books = try JSONDecoder().decode([Book].self, from: Data(contentsOf: url))
        try await store.replaceCatalogue(books)
        let annotation = Annotation(
            bookUUID: books[0].uuid, kind: .bookmark,
            locator: ReadiumLocator(
                href: "chapter1.xhtml", type: "application/xhtml+xml",
                locations: .init(progression: 0.1, totalProgression: 0.1, charOffset: 10)),
            excerpt: "kept")
        try await store.save(annotation)

        try await store.clearAccountData()

        #expect(try await store.isEmpty)
        #expect(try await store.annotations(for: books[0].uuid).count == 1)
    }

    /// An anchor is keyed by book alone, and the file it lives in outlives the
    /// account: the next reader on the same server is handed the same book
    /// uuids. Kept, the departed reader's place in an audiobook became the
    /// arriving reader's starting point — trusted as exact, so the first tick
    /// of playback wrote it to the arriving account — and, being newer, it
    /// refused every anchor the arriving reader wrote until theirs passed it.
    @Test("the audio anchors go with the account")
    func clearsAudioAnchors() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-signout-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        try await store.setAudioAnchor(
            AudioAnchor(audioHref: "chapter09.mp3", offset: 1_200, writtenAt: 2_000), forBook: "b1")

        try await store.clearAccountData()

        #expect(try await store.audioAnchor(forBook: "b1") == nil,
                "the departed reader's place would be the next reader's start")
        let arriving = AudioAnchor(audioHref: "chapter01.mp3", offset: 30, writtenAt: 1_000)
        try await store.setAudioAnchor(arriving, forBook: "b1")
        #expect(try await store.audioAnchor(forBook: "b1") == arriving,
                "the departed reader's newer anchor refused the arriving reader's")
    }

    /// The store is per server and the server serves more than one reader:
    /// a second account on a shared device was handed the first one's
    /// highlights and quoted excerpts.
    @Test("a second account on the same server sees none of the first one's marks")
    func annotationsArePerAccount() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-accounts-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        func mark(_ excerpt: String) -> Annotation {
            Annotation(
                bookUUID: "shared-book", kind: .highlight,
                locator: ReadiumLocator(
                    href: "chapter1.xhtml", type: "application/xhtml+xml",
                    locations: .init(progression: 0.1, totalProgression: 0.1, charOffset: 10)),
                excerpt: excerpt)
        }

        // Written while the store had no account named. This used to be
        // spelled the same way as "made before the upgrade that records
        // accounts" — both NULL — and `setAccount` claimed both for whoever
        // signed in next. On a shared device that handed one reader's
        // highlights to another, by a one-way UPDATE, in the one datum that
        // exists nowhere else. Genuinely pre-upgrade rows are marked by the
        // v6 migration instead, so only they are ever adopted.
        try await store.save(mark("unowned"))

        try await store.setAccount("alice")
        try await store.save(mark("alice's"))
        try await store.clearAccountData()

        try await store.setAccount("bob")
        try await store.save(mark("bob's"))
        #expect(try await store.annotations(for: "shared-book").map(\.excerpt) == ["bob's"])
        #expect(try await store.allAnnotations().map(\.excerpt) == ["bob's"])
        try await store.deleteAnnotations(forBook: "shared-book")

        // Alice keeps her own, and nothing another account did since touched
        // them.
        try await store.setAccount("alice")
        #expect(Set(try await store.allAnnotations().map(\.excerpt)) == ["alice's"])
    }

    /// The other half of the same rule, which nothing asserted: rows the v6
    /// migration marked as pre-account *are* adopted by the next sign-in. They
    /// are the device's own highlights from before accounts existed, and the
    /// first reader to sign in afterwards is who made them. Without this case,
    /// a `setAccount` that adopted nothing at all passed every test here — the
    /// second review demonstrated it by no-op'ing the UPDATE.
    ///
    /// The v6 migration cannot be re-run on a database that already has it, so
    /// the row is marked the way the migration marks it — the same stand-in
    /// `migrationBackfillsExistingRows` uses for its own columns.
    @Test("marks from before accounts existed go to the first account that signs in")
    func preAccountMarksAreAdoptedOnce() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-preaccount-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        func mark(_ excerpt: String) -> Annotation {
            Annotation(
                bookUUID: "shared-book", kind: .highlight,
                locator: ReadiumLocator(
                    href: "chapter1.xhtml", type: "application/xhtml+xml",
                    locations: .init(progression: 0.1, totalProgression: 0.1, charOffset: 10)),
                excerpt: excerpt)
        }

        // Written with nobody named, then marked as the v6 migration marks a
        // pre-upgrade row.
        try await store.save(mark("from before"))
        try await store.dbQueue.write { db in
            try db.execute(
                sql: "UPDATE annotation SET account = ? WHERE account IS NULL",
                arguments: [LibraryStore.preAccountOwner])
        }

        try await store.setAccount("carol")
        #expect(try await store.allAnnotations().map(\.excerpt) == ["from before"],
                "the pre-account mark was not adopted by the first sign-in")

        // Once. It is carol's now, and a second reader does not inherit it.
        try await store.setAccount("dave")
        #expect(try await store.allAnnotations().isEmpty)
    }

    /// The leak, stated as a rule.
    @Test("a mark made while nobody was signed in is not handed to the next account")
    func unownedMarksAreNotAdopted() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-unowned-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://shared.test", directory: directory)

        func mark(_ excerpt: String) -> Annotation {
            Annotation(
                bookUUID: "shared-book", kind: .highlight,
                locator: ReadiumLocator(
                    href: "chapter1.xhtml", type: "application/xhtml+xml",
                    locations: .init(progression: 0.1, totalProgression: 0.1, charOffset: 10)),
                excerpt: excerpt)
        }

        try await store.save(mark("made with nobody named"))
        try await store.setAccount("bob")
        #expect(
            try await store.allAnnotations().isEmpty,
            "bob did not make it, so bob must not inherit it")
    }
}

@Suite("This user's ratings survive a relaunch")
struct RatingPersistenceTests {
    private func temporary() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-ratings-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// They lived only in memory and were repopulated solely from
    /// `myRatings()`, so a rating set offline vanished on the next cold launch.
    @Test("a rating written offline is still there after the store is reopened")
    func ratingsRoundTrip() async throws {
        let directory = temporary()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        try await store.setRating(.init(rating: 4.5, review: "Kept me up.", dimensions: ["plot": 4]), forBook: "book-a")
        try await store.setRating(.init(rating: 2), forBook: "book-b")

        let reopened = try LibraryStore(serverKey: "http://example.test", directory: directory)
        let ratings = try await reopened.ratings()
        #expect(ratings["book-a"] == .init(rating: 4.5, review: "Kept me up.", dimensions: ["plot": 4]))
        #expect(ratings["book-b"] == .init(rating: 2))
    }

    @Test("clearing a rating removes it rather than storing a zero")
    func clearingRemoves() async throws {
        let directory = temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)

        try await store.setRating(.init(rating: 3), forBook: "book-a")
        try await store.setRating(nil, forBook: "book-a")
        #expect(try await store.ratings()["book-a"] == nil, "zero stars is not the same as none")
    }

    /// They belong to the account, like the catalogue and the queue.
    @Test("signing out takes them")
    func signOutClearsRatings() async throws {
        let directory = temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)

        try await store.setRating(.init(rating: 5), forBook: "book-a")
        try await store.clearAccountData()
        #expect(try await store.ratings().isEmpty)
    }

    @Test("replacing the set is atomic — the old ones do not linger")
    func replaceIsWholesale() async throws {
        let directory = temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)

        try await store.setRating(.init(rating: 1), forBook: "gone")
        try await store.replaceRatings(["kept": .init(rating: 4)])
        let ratings = try await store.ratings()
        #expect(ratings["gone"] == nil)
        #expect(ratings["kept"] == .init(rating: 4))
    }

    /// The stars were all there was, and in a table of their own.
    @Test("stars given on an older version are still there after the update")
    func starsAreBroughtOver() async throws {
        let directory = temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let older = try LibraryStore(serverKey: "http://example.test", directory: directory, upTo: "v10-history")
            try await older.setStarsAsOlderBuildForTesting(["book-a": 4.5, "book-b": 3])
        }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        #expect(try await store.ratings() == ["book-a": .init(rating: 4.5), "book-b": .init(rating: 3)])
    }

    @Test("what belongs to the account is kept, replaced, and goes with it")
    func accountValues() async throws {
        let directory = temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        #expect(try await store.accountValue(.shelves, as: [Shelf].self) == nil)
        try await store.setAccountValue([Shelf(uuid: "s1", name: "One", bookUUIDs: ["a", "b"])], for: .shelves)
        try await store.setAccountValue([Shelf(uuid: "s2", name: "Two", bookUUIDs: ["b"])], for: .shelves)
        try await store.setAccountValue(RatingDimension.standard, for: .ratingDimensions)
        let kept = try await store.accountValue(.shelves, as: [Shelf].self)
        #expect(kept == [Shelf(uuid: "s2", name: "Two", bookUUIDs: ["b"])])
        #expect(try await store.accountValue(.ratingDimensions) == RatingDimension.standard)
        try await store.setAccountValue(nil as [Shelf]?, for: .shelves)
        #expect(try await store.accountValue(.shelves, as: [Shelf].self) == nil)
        try await store.clearAccountData()
        #expect(try await store.accountValue(.ratingDimensions, as: [RatingDimension].self) == nil)
    }
}

@Suite("A lapsed session is not the same as never having signed in")
@MainActor
struct SessionRestoreStateTests {
    private struct RejectingProtocolStub {
        static func session() -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [Rejecting.self]
            return URLSession(configuration: configuration)
        }
    }

    /// Answers 401 to everything, which is what an expired token gets.
    final class Rejecting: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// `loadIdentity` hard-coded `.signedOut` for both callers, so a returning
    /// reader with a lapsed token was dropped to a blank server form — their
    /// address forgotten — instead of the screen that keeps it and explains.
    @Test("restoring with a token the server refuses reports expiry")
    func restoreReportsExpiry() async {
        let keychain = HoldingTokens(token: "stale")
        let session = Session(
            serverURL: URL(string: "http://example.test")!,
            keychain: keychain,
            session: RejectingProtocolStub.session())
        await session.restore()
        #expect(session.state == .expired)
    }

    @Test("with no token at all it is simply signed out")
    func noTokenIsSignedOut() async {
        let session = Session(
            serverURL: URL(string: "http://example.test")!,
            keychain: HoldingTokens(token: nil),
            session: RejectingProtocolStub.session())
        await session.restore()
        #expect(session.state == .signedOut)
    }
}

private final class HoldingTokens: TokenPersisting, @unchecked Sendable {
    private let token: String?
    init(token: String?) { self.token = token }
    func read(account: String) -> String? { token }
    @discardableResult func write(_ token: String, account: String) -> Bool { true }
    @discardableResult func delete(account: String) -> Bool { true }
}
