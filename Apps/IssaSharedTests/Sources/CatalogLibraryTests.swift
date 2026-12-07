import Foundation
import IssaCore
import os
import Testing

@testable import IssaReader_iOS

/// The reader's catalogs end to end, against a catalog that is not there
/// (`CatalogStub`): the list, what is sent to a catalog and when, and a book
/// downloaded from one landing on the same list as a book from Files.
@Suite("The reader's catalogs", .serialized)
@MainActor
struct CatalogLibraryTests {
    /// Nonisolated, as everything a stub's answer is made from has to be: the
    /// stub answers on the loading system's thread, not the main actor.
    private nonisolated static let maple =
        "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Maple Street Library</title></feed>"

    /// A page of folders, with a link to the next when there is one.
    private nonisolated static func page(_ ids: [String], next: String?) -> String {
        let entries = ids.map {
            "<entry><id>\($0)</id><title>\($0)</title><link href=\"/f/\($0)\" type=\"application/atom+xml\"/></entry>"
        }.joined()
        let link = next.map { "<link rel=\"next\" href=\"\($0)\"/>" } ?? ""
        return "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Shelf</title>\(link)\(entries)</feed>"
    }

    private func bundled(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: Marker.self).url(forResource: name, withExtension: "epub"))
        return try Data(contentsOf: url)
    }

    private final class Marker {}

    private func probe(_ stub: CatalogStub, signIn: OPDSCatalog.SignInScheme? = nil) -> OPDSProbe {
        OPDSProbe(url: stub.url(), title: "Maple Street Library", signIn: signIn)
    }

    private func entry(_ id: String, _ title: String, at url: URL) -> OPDSEntry {
        OPDSEntry(id: id, title: title, authors: ["Lewis Carroll"], content: .publication([
            OPDSAcquisitionLink(url: url, type: "application/epub+zip", rel: OPDSAcquisitionLink.openAccess),
        ]))
    }

    // MARK: - The list

    /// By identity, on the middle and the last of three: the catalog renamed
    /// or removed is the one named, and the others are as they were.
    @Test("rename and remove reach the catalog named, not the first")
    func perRowActions() throws {
        let stub = CatalogStub { _ in .feed(Self.maple) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let catalogs = library.catalogs
        let added = try ["First", "Middle", "Last"].enumerated().map { index, name in
            try #require(catalogs.add(
                name: name,
                found: OPDSProbe(url: stub.url("/opds/\(index)"), title: name, signIn: .challenge),
                credentials: ("reader", "secret-\(index)")))
        }

        catalogs.rename(added[1].id, to: "  Evening Reading ")
        #expect(catalogs.catalogs.map(\.name) == ["First", "Evening Reading", "Last"])
        catalogs.rename(added[2].id, to: "   ")
        #expect(catalogs.catalogs.map(\.name) == ["First", "Evening Reading", "Last"], "an empty name is not a rename")

        catalogs.remove(added[1].id)
        #expect(catalogs.catalogs.map(\.id) == [added[0].id, added[2].id])
        #expect(catalogs.store.password(for: added[1].id) == nil, "its password goes with it")
        #expect(catalogs.store.password(for: added[0].id) == "secret-0")
        #expect(catalogs.store.password(for: added[2].id) == "secret-2")

        catalogs.remove(added[2].id)
        #expect(catalogs.catalogs.map(\.name) == ["First"])
        #expect(catalogs.store.password(for: added[2].id) == nil)
        #expect(catalogs.signIn(for: added[0])?.password == "secret-0")
    }

    @Test("a catalog's sign-in is for its own origin, and a catalog without one has none")
    func signInScope() throws {
        let stub = CatalogStub { _ in .feed(Self.maple) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let open = try #require(library.catalogs.add(name: "Open", found: probe(stub)))
        #expect(library.catalogs.signIn(for: open) == nil)

        let guarded = try #require(library.catalogs.add(
            name: "Guarded", found: OPDSProbe(url: stub.url("/members"), title: nil, signIn: .challenge),
            credentials: ("reader", "maple-street")))
        let signIn = try #require(library.catalogs.signIn(for: guarded))
        #expect(signIn.origin == OPDSOrigin(stub.url()))
        #expect(signIn.username == "reader")
        #expect(library.catalogs.isListed(stub.url("/members")))
        #expect(!library.catalogs.isListed(stub.url("/elsewhere")))
    }

    // MARK: - Adding a catalog

    /// Board 3's promise, through the form's own model: looking an address up
    /// sends the question and nothing else, and the username and password go
    /// only when the button is pressed.
    @Test("nothing is sent with a credential until the button is pressed")
    func nothingBeforeTheButton() async throws {
        let stub = CatalogStub { _ in
            .guarded(username: "reader", password: "maple-street", granted: Data(Self.maple.utf8))
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let model = AddCatalogModel(catalogs: library.catalogs)
        model.pause = .zero

        model.address = "https://\(stub.host)/opds"
        await model.look()
        #expect(model.form.needsSignIn)
        #expect(model.form.action == .signIn)
        #expect(!model.form.canSubmit)
        // Typed, and still nothing sent.
        model.username = "reader"
        model.password = "maple-street"
        #expect(model.form.canSubmit)
        try await Task.sleep(for: .milliseconds(50))
        #expect(stub.credentials.allSatisfy { $0 == "-" }, "a credential was sent before the button: \(stub.credentials)")
        #expect(stub.authorizations.isEmpty)
        #expect(library.catalogs.catalogs.isEmpty)

        let catalog = try #require(await model.submit())
        #expect(stub.credentials.last == "reader:maple-street")
        #expect(catalog.needsSignIn)
        #expect(catalog.username == "reader")
        // The catalog could say its name once signed in, and the reader had
        // typed none of their own.
        #expect(catalog.name == "Maple Street Library")
        #expect(library.catalogs.catalogs.map(\.id) == [catalog.id])
        #expect(library.catalogs.store.password(for: catalog.id) == "maple-street")
    }

    @Test("a refused username or password adds nothing, and says so")
    func wrongPassword() async throws {
        let stub = CatalogStub { _ in
            .guarded(username: "reader", password: "maple-street", granted: Data(Self.maple.utf8))
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let model = AddCatalogModel(catalogs: library.catalogs)
        model.pause = .zero
        model.address = stub.url().absoluteString
        await model.look()
        model.username = "reader"
        model.password = "guess"

        #expect(await model.submit() == nil)
        #expect(model.form.problem == "That username or password wasn't accepted.")
        #expect(library.catalogs.catalogs.isEmpty)
        #expect(!model.form.isBusy)
        // Typing again clears the complaint.
        model.password = "maple-street"
        #expect(model.form.problem == nil)
    }

    @Test("an open catalog is named from its feed, unless the reader has typed a name of their own")
    func naming() async throws {
        let stub = CatalogStub { _ in .feed(Self.maple) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let model = AddCatalogModel(catalogs: library.catalogs)
        model.pause = .zero
        model.address = stub.url().absoluteString
        await model.look()
        #expect(model.form.chip?.title == "Found “Maple Street Library”")
        #expect(model.name == "Maple Street Library")

        model.name = "Evening Reading"
        await model.look()
        #expect(model.name == "Evening Reading", "a look-up overwrote the reader's own name")
        let catalog = try #require(await model.submit())
        #expect(catalog.name == "Evening Reading")
        #expect(!catalog.needsSignIn)

        // The same address again is already on the list.
        let again = AddCatalogModel(catalogs: library.catalogs)
        again.pause = .zero
        again.address = stub.url().absoluteString
        await again.look()
        #expect(again.form.isListed)
        #expect(!again.form.canSubmit)
    }

    /// The button always acts on what the address field says now: what was
    /// found for the address before it was edited no longer stands.
    @Test("editing the address withdraws what was found for the old one at once")
    func staleFinding() async throws {
        let stub = CatalogStub { request in
            request.url?.path == "/opds" ? .feed(Self.maple) : .respond(status: 404)
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let model = AddCatalogModel(catalogs: library.catalogs)
        model.pause = .zero
        model.address = stub.url().absoluteString
        await model.look()
        #expect(model.form.canSubmit)

        // The address is edited. The look-up for the new one is a long pause
        // away; what the form says must not wait for it.
        model.address = stub.url("/nothing-here").absoluteString
        model.pause = .seconds(30)
        let edited = Task { await model.look() }
        for _ in 0 ..< 50 where model.form.canSubmit { await Task.yield() }
        #expect(!model.form.canSubmit, "the button still stood for the address before the edit")
        #expect(model.form.probe == nil)
        edited.cancel()
        await edited.value
    }

    /// A sign-in typed for one catalog goes to that catalog or nowhere: not
    /// to another the address is edited to, which asks for one too. The
    /// same catalog looked up again, after a refused password, keeps it.
    @Test("a username and password stay with the catalog they were typed for")
    func credentialsStayWithTheirCatalog() async throws {
        let first = CatalogStub { _ in
            .guarded(username: "reader", password: "maple-street", granted: Data(Self.maple.utf8))
        }
        let second = CatalogStub { _ in
            .guarded(username: "reader", password: "elm-street", granted: Data(Self.maple.utf8))
        }
        let (library, base) = try first.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let model = AddCatalogModel(catalogs: library.catalogs)
        model.pause = .zero

        model.address = first.url().absoluteString
        await model.look()
        model.username = "reader"
        model.password = "guess"
        #expect(await model.submit() == nil)

        model.address = first.url("/opds/").absoluteString
        await model.look()
        #expect(model.form.needsSignIn)
        #expect(model.username == "reader", "the same catalog lost what was typed for it")
        #expect(model.password == "guess")

        model.address = second.url().absoluteString
        await model.look()
        #expect(model.form.needsSignIn)
        #expect(model.username.isEmpty, "a username typed for one catalog was offered to another")
        #expect(model.password.isEmpty, "a password typed for one catalog was offered to another")
        #expect(!model.form.canSubmit)
        #expect(second.credentials.allSatisfy { $0 == "-" }, "\(second.credentials)")
    }

    /// The second press lands while the screen is leaving, on a form that
    /// still says what the look-up found.
    @Test("pressing Add Catalog twice lists the catalog once")
    func addedOnce() async throws {
        let stub = CatalogStub { _ in .feed(Self.maple) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let model = AddCatalogModel(catalogs: library.catalogs)
        model.pause = .zero
        model.address = stub.url().absoluteString
        await model.look()

        let catalog = try #require(await model.submit())
        #expect(await model.submit() == nil)
        #expect(library.catalogs.catalogs.map(\.id) == [catalog.id])
    }

    @Test("an address that fails says how, on plain HTTP is flagged before it is looked up")
    func failuresAndCleartext() async throws {
        let stub = CatalogStub { _ in .unreachable }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let model = AddCatalogModel(catalogs: library.catalogs)
        model.pause = .zero
        model.address = "http://\(stub.host)/opds"
        #expect(model.isCleartext, "typed with http://, the line shows at once")
        await model.look()
        #expect(model.form.finding == .failed(.unreachable))
        #expect(model.form.problem?.hasPrefix("Couldn't reach this address.") == true)

        model.address = "   "
        await model.look()
        #expect(model.form.finding == .nothing)
        #expect(model.form.problem == nil)
        #expect(!model.isCleartext)
    }

    @Test("a sign-in that has stopped working is replaced in place, once the new one works")
    func signInAgain() async throws {
        let stub = CatalogStub { _ in
            .guarded(username: "reader", password: "new-password", granted: Data(Self.maple.utf8))
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let catalog = try #require(library.catalogs.add(
            name: "Maple", found: probe(stub, signIn: .challenge), credentials: ("reader", "old-password")))

        let page = CatalogFeedModel(catalogs: library.catalogs, catalogID: catalog.id, url: stub.url())
        await page.load()
        #expect(page.phase == .needsSignIn)

        await #expect(throws: OPDSError.signInRequired) {
            try await library.catalogs.signInAgain(to: catalog, username: "reader", password: "still-wrong")
        }
        #expect(library.catalogs.store.password(for: catalog.id) == "old-password", "a refused password was kept")

        try await library.catalogs.signInAgain(to: catalog, username: "reader", password: "new-password")
        #expect(library.catalogs.store.password(for: catalog.id) == "new-password")
        await page.reload()
        #expect(page.phase == .loaded)
        #expect(page.title == "Maple Street Library")
    }

    // MARK: - Browsing

    @Test("pages are strung together as the reader nears the end, and a page that repeats ends the list")
    func paging() async throws {
        let stub = CatalogStub { request in
            switch request.url?.query() {
            case nil: .feed(Self.page(["a", "b"], next: "?page=2"))
            case "page=2": .feed(Self.page(["b", "c"], next: "?page=3"))
            // The last page names the first as its next: read once, not round.
            default: .feed(Self.page(["d"], next: "/opds"))
            }
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let model = CatalogFeedModel(catalogs: library.catalogs, catalogID: catalog.id, url: stub.url())

        await model.load()
        #expect(model.phase == .loaded)
        #expect(model.title == "Shelf")
        #expect(model.entries.map(\.id) == ["a", "b"])
        #expect(model.hasMore)

        await model.loadMore()
        #expect(model.entries.map(\.id) == ["a", "b", "c"], "an entry on two pages is listed once")
        await model.loadMore()
        #expect(model.entries.map(\.id) == ["a", "b", "c", "d"])
        #expect(!model.hasMore)
        await model.loadMore()
        #expect(stub.requested.count == 3)

        // A refresh starts again from the first page.
        await model.reload()
        #expect(model.entries.map(\.id) == ["a", "b"])
    }

    @Test("a page that will not load says why, and a catalog taken off the list ends its pages")
    func failures() async throws {
        let stub = CatalogStub { _ in .respond(status: 503) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let model = CatalogFeedModel(catalogs: library.catalogs, catalogID: catalog.id, url: stub.url())
        await model.load()
        #expect(model.phase == .failed(.server(status: 503)))

        library.catalogs.remove(catalog.id)
        await model.reload()
        #expect(model.phase == .failed(.notACatalog))
    }

    /// SwiftUI cancels a page's first load when its screen goes before the
    /// page arrives, and a pull to refresh when the scroll view that owns it
    /// goes. Neither may leave the page on its spinner for good.
    @Test("a load cut short is asked for again, and a refresh keeps the page it was pulled on")
    func cancelledLoads() async throws {
        let answering = OSAllocatedUnfairLock(initialState: false)
        let stub = CatalogStub { _ in
            answering.withLock { $0 } ? .feed(Self.page([], next: nil)) : .hang
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let model = CatalogFeedModel(catalogs: library.catalogs, catalogID: catalog.id, url: stub.url())

        // The screen goes while its first page is on its way, and comes back.
        let first = Task { await model.load() }
        try #require(await LocalImportTests.eventually { stub.requested.count == 1 })
        first.cancel()
        await first.value
        #expect(model.phase == .loading)
        answering.withLock { $0 = true }
        await model.load()
        #expect(stub.requested.count == 2, "the page was not asked for again")
        #expect(model.phase == .loaded)
        #expect(model.entries.isEmpty)

        // Pulled to refresh: the empty page stays, its scroll view with it.
        answering.withLock { $0 = false }
        let refresh = Task { await model.reload() }
        try #require(await LocalImportTests.eventually { stub.requested.count == 3 })
        #expect(model.phase == .loaded, "the refresh put the spinner in place of the view that owns it")
        refresh.cancel()
        await refresh.value
        #expect(model.phase == .loaded)
    }

    /// A refresh while the next page is on its way: that page follows the
    /// list from before the refresh, and the refreshed list goes on from its
    /// own second page.
    @Test("a page that arrives after a refresh is not added to the refreshed list")
    func refreshWhileLoadingMore() async throws {
        let gate = CatalogStubGate()
        defer { gate.open() }
        let stub = CatalogStub { request in
            switch request.url?.query() {
            case nil: .feed(Self.page(["a", "b"], next: "?page=2"))
            case "page=2": .feed(Self.page(["c", "d"], next: "?page=3"))
            case "page=3": .held(gate, .feed(Self.page(["e", "f"], next: "?page=4")))
            default: .feed(Self.page(["g"], next: nil))
            }
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let model = CatalogFeedModel(catalogs: library.catalogs, catalogID: catalog.id, url: stub.url())
        await model.load()
        await model.loadMore()
        #expect(model.entries.map(\.id) == ["a", "b", "c", "d"])

        let late = Task { await model.loadMore() }
        try #require(await LocalImportTests.eventually { stub.requested.count == 3 })
        await model.reload()
        #expect(model.entries.map(\.id) == ["a", "b"])

        gate.open()
        await late.value
        #expect(model.entries.map(\.id) == ["a", "b"], "a page of the list before the refresh was added to the new one")
        #expect(model.hasMore)
        #expect(!model.moreFailed)

        await model.loadMore()
        #expect(model.entries.map(\.id) == ["a", "b", "c", "d"], "the refreshed list lost its second page")
    }

    // MARK: - Downloading

    @Test("a downloaded book goes through the importer and joins the list, remembering where it came from")
    func download() async throws {
        let alice = try bundled("alice")
        let stub = CatalogStub { _ in .respond(type: "application/epub+zip", body: alice) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        await library.load()
        let catalog = try #require(library.catalogs.add(name: "Maple Street Library", found: probe(stub)))
        let book = entry("urn:test:alice", "Alice's Adventures in Wonderland", at: stub.url("/books/alice.epub"))
        #expect(library.catalogs.control(for: book, in: catalog) == .download(size: nil))

        library.catalogs.download(book, from: catalog)
        #expect(library.catalogs.control(for: book, in: catalog) == .downloading(fraction: nil))
        await library.catalogs.downloadsSettled()

        let added = try #require(library.books.first)
        #expect(library.books.count == 1)
        #expect(added.title == "Alice's Adventures in Wonderland")
        #expect(added.localCopy?.fileName == "Alice's Adventures in Wonderland.epub")
        #expect(added.localCopy?.catalog == LocalCopy.CatalogOrigin(
            catalogID: catalog.id, entryID: "urn:test:alice", catalogName: "Maple Street Library"))
        #expect(FileManager.default.fileExists(atPath: library.files(for: added.uuid).epub.path))
        #expect(library.catalogs.control(for: book, in: catalog) == .onDevice(bookUUID: added.uuid))
        #expect(library.catalogs.downloads.isEmpty)
        #expect(stub.authorizations.isEmpty)

        // What the app fetched is gone once the importer has its copy.
        await library.importsSettled()
        try await Task.sleep(for: .milliseconds(100))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: library.catalogs.scratch.path)) ?? []
        #expect(leftovers.isEmpty, "\(leftovers)")

        // And the book is still from that catalog on the next launch.
        let relaunched = LocalLibrary(
            root: library.root, storeDirectory: base.appending(path: "Store"), catalogs: library.catalogs)
        await relaunched.load()
        #expect(relaunched.book(fromCatalog: catalog.id, entry: "urn:test:alice")?.uuid == added.uuid)
    }

    /// A restored device has a downloaded book's record and not its file:
    /// `Local/` is not backed up. Its entry offers the download again, and
    /// the book that arrives goes back under that record, place and
    /// highlights kept, rather than reading "On this iPhone" with no way back.
    @Test("a downloaded book whose file a restore left behind can be downloaded again, into its record")
    func downloadAgainAfterRestore() async throws {
        let alice = try bundled("alice")
        let stub = CatalogStub { _ in .respond(type: "application/epub+zip", body: alice) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        await library.load()
        let catalog = try #require(library.catalogs.add(name: "Maple Street Library", found: probe(stub)))
        let book = entry("urn:test:alice", "Alice's Adventures in Wonderland", at: stub.url("/books/alice.epub"))
        library.catalogs.download(book, from: catalog)
        await library.catalogs.downloadsSettled()
        let added = try #require(library.books.first)
        let locator = ReadiumLocator(
            href: "OEBPS/chapter1.xhtml", type: "application/xhtml+xml",
            locations: .init(progression: 0.5, totalProgression: 0.75))
        #expect(await library.writePosition(locator, timestamp: 42, origin: .chosen, for: added.uuid))
        try await library.store?.save(Annotation(
            bookUUID: added.uuid, kind: .highlight, locator: locator,
            excerpt: "Alice was beginning to get very tired of sitting by her sister on the bank"))

        // The backup brought back the store and not the folder.
        try FileManager.default.removeItem(at: library.files(for: added.uuid).folder)
        let restored = LocalLibrary(
            root: library.root, storeDirectory: base.appending(path: "Store"), catalogs: library.catalogs)
        restored.addedHold = .milliseconds(10)
        await restored.load()
        try #require(restored.missingFiles == [added.uuid])
        #expect(library.catalogs.control(for: book, in: catalog) == .download(size: nil),
                "a book with no file read as on this device")

        library.catalogs.download(book, from: catalog)
        await library.catalogs.downloadsSettled()
        #expect(restored.books.map(\.uuid) == [added.uuid], "the download was added as a new book")
        #expect(restored.missingFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: restored.files(for: added.uuid).epub.path))
        #expect(restored.books.first?.position?.locator.locations?.totalProgression == 0.75)
        #expect(await restored.annotations(for: added.uuid).count == 1)
        #expect(restored.books.first?.localCopy?.catalog?.entryID == "urn:test:alice")
        #expect(library.catalogs.control(for: book, in: catalog) == .onDevice(bookUUID: added.uuid))
    }

    /// By identity, on the second and third of three entries: the book that
    /// lands is the one whose control was pressed.
    @Test("downloading one entry of several downloads that entry")
    func downloadsTheEntryPressed() async throws {
        let alice = try bundled("alice")
        let readalong = try bundled("readalong")
        let stub = CatalogStub { request in
            switch request.url?.lastPathComponent {
            case "third.epub": .respond(type: "application/epub+zip", body: readalong)
            case "second.epub": .respond(type: "application/epub+zip", body: alice)
            default: .respond(status: 404)
            }
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        await library.load()
        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let entries = ["first", "second", "third"].map {
            entry("urn:test:\($0)", $0.capitalized, at: stub.url("/books/\($0).epub"))
        }

        library.catalogs.download(entries[2], from: catalog)
        await library.catalogs.downloadsSettled()
        #expect(library.books.map(\.title) == ["The Patient Record of the Days"])
        #expect(stub.requested == [stub.url("/books/third.epub").absoluteString])
        #expect(library.catalogs.control(for: entries[0], in: catalog) == .download(size: nil))
        #expect(library.catalogs.control(for: entries[1], in: catalog) == .download(size: nil))

        library.catalogs.download(entries[1], from: catalog)
        await library.catalogs.downloadsSettled()
        #expect(Set(library.books.map(\.title)) == ["The Patient Record of the Days", "Alice's Adventures in Wonderland"])
        #expect(library.book(fromCatalog: catalog.id, entry: "urn:test:second")?.title == "Alice's Adventures in Wonderland")
        #expect(library.book(fromCatalog: catalog.id, entry: "urn:test:first") == nil)
    }

    @Test("a book already here from Files is found, not added twice")
    func duplicate() async throws {
        let alice = try bundled("alice")
        let stub = CatalogStub { _ in .respond(type: "application/epub+zip", body: alice) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        await library.load()
        let picked = base.appending(path: "alice.epub")
        try alice.write(to: picked)
        library.importBooks([picked])
        await library.importsSettled()
        let fromFiles = try #require(library.books.first)

        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let book = entry("urn:test:alice", "Alice", at: stub.url("/books/alice.epub"))
        library.catalogs.download(book, from: catalog)
        await library.catalogs.downloadsSettled()

        #expect(library.books.map(\.uuid) == [fromFiles.uuid])
        #expect(library.duplicate?.uuid == fromFiles.uuid)
        #expect(library.catalogs.control(for: book, in: catalog) == .onDevice(bookUUID: fromFiles.uuid))
        // The book is still the reader's own file's: its original is in Files.
        #expect(library.books.first?.localCopy?.catalog == nil)
        #expect(FileManager.default.fileExists(atPath: picked.path), "the reader's original was touched")
    }

    @Test("what arrives and is not an EPUB is refused, with a reason, and can be tried again")
    func notABook() async throws {
        let stub = CatalogStub { _ in .respond(type: "text/html", body: Data("<html>Sign in</html>".utf8)) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        await library.load()
        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let book = entry("urn:test:alice", "Alice", at: stub.url("/books/alice.epub"))

        library.catalogs.download(book, from: catalog)
        await library.catalogs.downloadsSettled()
        #expect(library.catalogs.control(for: book, in: catalog) == .failed("Not an EPUB file"))
        #expect(library.books.isEmpty)
        #expect(library.imports.isEmpty)

        // Trying again is allowed for a failed one.
        library.catalogs.download(book, from: catalog)
        #expect(library.catalogs.control(for: book, in: catalog) == .downloading(fraction: nil))
        await library.catalogs.downloadsSettled()
        library.catalogs.cancelDownload(of: book, in: catalog)
        #expect(library.catalogs.control(for: book, in: catalog) == .download(size: nil))
    }

    @Test("a ZIP the importer refuses is reported in the importer's own words")
    func damagedBook() async throws {
        let zip = Data([0x50, 0x4B, 0x03, 0x04]) + Data(repeating: 0, count: 64)
        let stub = CatalogStub { _ in .respond(type: "application/epub+zip", body: zip) }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        await library.load()
        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let book = entry("urn:test:broken", "Broken", at: stub.url("/books/broken.epub"))

        library.catalogs.download(book, from: catalog)
        await library.catalogs.downloadsSettled()
        guard case let .failed(reason) = library.catalogs.control(for: book, in: catalog) else {
            Issue.record("a damaged book was not reported: \(library.catalogs.control(for: book, in: catalog))")
            return
        }
        #expect(!reason.isEmpty)
        #expect(library.books.isEmpty)
        // Its row is on the list, as any refused file's is, until dismissed.
        let row = try #require(library.imports.first)
        library.dismissImport(row.id)
        #expect(!FileManager.default.fileExists(atPath: row.source.path), "the download outlived its row")
    }

    @Test("a download can be stopped, and removing its catalog stops it too")
    func cancelling() async throws {
        let stub = CatalogStub { _ in .hang }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        await library.load()
        let catalog = try #require(library.catalogs.add(name: "Maple", found: probe(stub)))
        let first = entry("urn:test:one", "One", at: stub.url("/books/one.epub"))
        let second = entry("urn:test:two", "Two", at: stub.url("/books/two.epub"))

        library.catalogs.download(first, from: catalog)
        library.catalogs.download(second, from: catalog)
        #expect(library.catalogs.downloads.count == 2)
        library.catalogs.cancelDownload(of: second, in: catalog)
        #expect(library.catalogs.control(for: second, in: catalog) == .download(size: nil))
        #expect(library.catalogs.control(for: first, in: catalog) == .downloading(fraction: nil), "the other download was stopped")

        library.catalogs.remove(catalog.id)
        await library.catalogs.downloadsSettled()
        #expect(library.catalogs.downloads.isEmpty)
        #expect(library.books.isEmpty)
    }

    @Test("a download signs in to its own catalog, and a book on another host is sent nothing")
    func downloadCredentials() async throws {
        let alice = try bundled("alice")
        let stub = CatalogStub { request in
            request.url?.path.hasSuffix(".epub") == true
                ? .guarded(username: "reader", password: "maple-street", granted: alice, type: "application/epub+zip")
                : .feed(Self.maple)
        }
        let other = CatalogStub { _ in
            .guarded(username: "reader", password: "maple-street", granted: alice, type: "application/epub+zip")
        }
        let (library, base) = try stub.library()
        defer { try? FileManager.default.removeItem(at: base) }
        await library.load()
        let catalog = try #require(library.catalogs.add(
            name: "Maple", found: probe(stub, signIn: .challenge), credentials: ("reader", "maple-street")))

        // The catalog points one book at another host, which asks for a
        // password too. It gets none, and the download fails there.
        let away = entry("urn:test:away", "Away", at: other.url("/books/alice.epub"))
        library.catalogs.download(away, from: catalog)
        await library.catalogs.downloadsSettled()
        #expect(other.credentials == ["-"], "\(other.credentials)")
        #expect(library.catalogs.control(for: away, in: catalog) == .failed("Sign-in needed"))

        let home = entry("urn:test:home", "Home", at: stub.url("/books/alice.epub"))
        library.catalogs.download(home, from: catalog)
        await library.catalogs.downloadsSettled()
        #expect(stub.credentials == ["reader:maple-street"])
        #expect(library.books.count == 1)
    }
}
