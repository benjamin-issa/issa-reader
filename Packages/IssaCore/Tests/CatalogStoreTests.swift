import Foundation
import Testing

@testable import IssaCore

@Suite("The reader's saved catalogs")
struct CatalogStoreTests {
    private final class Scratch {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "catalog-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        let secrets = MemorySecrets()

        func store() -> CatalogStore { CatalogStore(directory: directory, secrets: secrets) }
        var file: URL { directory.appending(path: "catalogs.json") }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private func catalog(
        _ name: String, _ address: String = "https://books.example.org/opds", signsIn: Bool = false,
    ) -> OPDSCatalog {
        OPDSCatalog(
            name: name, url: URL(string: address)!, addedAt: Date(timeIntervalSince1970: 1_800_000_000),
            needsSignIn: signsIn, username: signsIn ? "reader" : nil, signInScheme: signsIn ? .challenge : nil)
    }

    @Test("a catalog added is there on the next launch, in the order added")
    func persistence() {
        let scratch = Scratch()
        let maple = catalog("Maple Street Library")
        let home = catalog("Home", "http://192.168.1.10:8080/opds", signsIn: true)
        let store = scratch.store()
        #expect(store.catalogs.isEmpty)
        #expect(store.add(maple))
        #expect(store.add(home, password: "maple-street"))

        let relaunched = scratch.store()
        #expect(relaunched.catalogs == [maple, home])
        #expect(relaunched.catalog(home.id)?.username == "reader")
        #expect(relaunched.catalog(home.id)?.signInScheme == .challenge)
        #expect(relaunched.catalog("nobody") == nil)
    }

    @Test("the password is in the secret store, under the catalog's id, and never in the file")
    func passwordIsKeptApart() throws {
        let scratch = Scratch()
        let home = catalog("Home", "http://192.168.1.10:8080/opds", signsIn: true)
        #expect(scratch.store().add(home, password: "maple-street"))
        #expect(scratch.secrets.all == [home.id: "maple-street"])
        #expect(scratch.store().password(for: home.id) == "maple-street")
        let written = try String(contentsOf: scratch.file, encoding: .utf8)
        #expect(!written.contains("maple-street"))
        #expect(written.contains("reader"), "the username is not a secret, and is kept with the catalog")
    }

    /// By identity, on the middle catalog of three: the one removed is the
    /// one named, and only its password goes.
    @Test("removing a catalog removes its password, and no other's")
    func removal() {
        let scratch = Scratch()
        let store = scratch.store()
        let first = catalog("First", "https://one.example.org/opds", signsIn: true)
        let middle = catalog("Middle", "https://two.example.org/opds", signsIn: true)
        let last = catalog("Last", "https://three.example.org/opds", signsIn: true)
        for (entry, password) in [(first, "one"), (middle, "two"), (last, "three")] {
            #expect(store.add(entry, password: password))
        }

        #expect(store.remove(middle.id))
        #expect(store.catalogs.map(\.name) == ["First", "Last"])
        #expect(scratch.secrets.all == [first.id: "one", last.id: "three"])
        #expect(scratch.store().catalogs.map(\.id) == [first.id, last.id])

        #expect(store.remove(last.id))
        #expect(scratch.secrets.all == [first.id: "one"])
        #expect(scratch.store().catalogs.map(\.id) == [first.id])
    }

    @Test("a rename is kept, reaches the named catalog only, and keeps its password")
    func rename() {
        let scratch = Scratch()
        let store = scratch.store()
        let first = catalog("First", "https://one.example.org/opds")
        var last = catalog("Last", "https://two.example.org/opds", signsIn: true)
        #expect(store.add(first))
        #expect(store.add(last, password: "two"))

        last.name = "Evening Reading"
        #expect(store.update(last))
        #expect(scratch.store().catalogs.map(\.name) == ["First", "Evening Reading"])
        #expect(scratch.store().password(for: last.id) == "two")
        #expect(!store.update(catalog("Never added")))
    }

    @Test("a password the Keychain refuses fails the add, and nothing is listed")
    func refusedPassword() {
        let scratch = Scratch()
        scratch.secrets.refusesWrites.withLock { $0 = true }
        let store = scratch.store()
        #expect(!store.add(catalog("Home", signsIn: true), password: "maple-street"))
        #expect(store.catalogs.isEmpty)
        #expect(scratch.store().catalogs.isEmpty)
    }

    @Test("a new password replaces the old one")
    func newPassword() {
        let scratch = Scratch()
        let store = scratch.store()
        let home = catalog("Home", signsIn: true)
        #expect(store.add(home, password: "old"))
        #expect(store.setPassword("new", for: home.id))
        #expect(store.password(for: home.id) == "new")
    }

    @Test("a damaged or foreign file is an empty list, not a crash")
    func damagedFile() throws {
        for body in ["", "not json", "[]", #"{"catalogs": "none"}"#, #"{"catalogs": [1, "two", null]}"#] {
            let scratch = Scratch()
            try FileManager.default.createDirectory(at: scratch.directory, withIntermediateDirectories: true)
            try Data(body.utf8).write(to: scratch.file)
            #expect(scratch.store().catalogs.isEmpty, "\(body)")
        }
    }

    /// A row a later build wrote in a shape this one cannot read is neither
    /// shown nor lost: an older build saving the list must not drop it.
    @Test("a row this build cannot read is kept in the file and out of the list")
    func unreadableRow() throws {
        let scratch = Scratch()
        try FileManager.default.createDirectory(at: scratch.directory, withIntermediateDirectories: true)
        let json = """
            {"version": 2, "catalogs": [
              {"id": "future", "name": 7, "url": "https://later.example.org/opds", "shape": "new"},
              {"id": "a1", "name": "Readable", "url": "https://books.example.org/opds",
               "addedAt": "2026-12-01T09:00:00Z", "needsSignIn": false, "somethingNew": true},
              {"id": "js", "name": "Not a web address", "url": "javascript:alert(1)",
               "addedAt": "2026-12-01T09:00:00Z", "needsSignIn": false}
            ]}
            """
        try Data(json.utf8).write(to: scratch.file)

        let store = scratch.store()
        #expect(store.catalogs.map(\.name) == ["Readable"])
        #expect(store.add(catalog("Added by this build")))
        let written = try String(contentsOf: scratch.file, encoding: .utf8)
        #expect(written.contains("later.example.org"), "the unreadable row is written back")
        #expect(scratch.store().catalogs.map(\.name) == ["Readable", "Added by this build"])
    }

    @Test("what a row shows for a catalog: host and path, the port when it is unusual, and never the query")
    func displayAddress() {
        #expect(catalog("A", "https://books.example.org/opds/").displayAddress == "books.example.org/opds")
        #expect(catalog("B", "http://192.168.1.10:8080/opds?key=secret").displayAddress == "192.168.1.10:8080/opds")
        #expect(catalog("C", "https://books.example.org:443").displayAddress == "books.example.org")
        #expect(catalog("B", "http://192.168.1.10:8080/opds").isCleartext)
        #expect(!catalog("A").isCleartext)
        #expect(catalog("A").origin == OPDSOrigin(scheme: "https", host: "books.example.org", port: 443))
    }
}
