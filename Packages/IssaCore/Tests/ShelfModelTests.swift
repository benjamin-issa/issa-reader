import Foundation
import Testing

@testable import IssaCore

/// A server that keeps shelves, as 3.0.1 does: partial changes, whole lists.
private final class ShelfServer: URLProtocol {
    struct State {
        var shelves: [[String: JSONValue]] = []
        /// Smart shelf → every book it gathers.
        var gathers: [String: [String]] = [:]
        var requests: [String] = []
        var refuses: Set<String> = []
        var hasShelves = true
        var delay: TimeInterval = 0
        var made = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()
    static func set(_ change: (inout State) -> Void) { lock.withLock { change(&state) } }
    static func get<T>(_ read: (State) -> T) -> T { lock.withLock { read(state) } }

    static func books(on uuid: String) -> [String] {
        get { $0.shelves.first { $0["uuid"]?.string == uuid }?["books"]?.array?.compactMap { $0.object?["bookUuid"]?.string } ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { body.append(contentsOf: buffer[..<read]) }
            stream.close()
        }
        let delay = Self.get(\.delay)
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        let (status, answer) = Self.lock.withLock { Self.answer(request, body: body) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONEncoder().encode(answer)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func answer(_ request: URLRequest, body: Data) -> (Int, JSONValue) {
        let url = request.url!, method = request.httpMethod ?? "GET"
        let path = url.path.replacingOccurrences(of: "/api/v2/", with: "")
        state.requests.append("\(method) \(path)")
        guard state.hasShelves else { return (404, .null) }
        if state.refuses.contains("\(method) \(path)") { return (500, .null) }
        // A plus is a space to the server, and its title is small in A to Z alone.
        let query = URLComponents(string: url.absoluteString.replacingOccurrences(of: "+", with: "%20"))?.queryItems ?? []
        func small(_ title: String) -> String {
            String(title.map { $0.isASCII ? Character($0.lowercased()) : $0 })
        }
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        var sent = (try? JSONDecoder().decode([String: JSONValue].self, from: body)) ?? [:]
        if let books = sent["books"]?.array {
            sent["books"] = .array(books.enumerated().map {
                .object(["bookUuid": $0.element, "position": .number(Double($0.offset))])
            })
        }
        if path == "library/counts" {
            return (200, .object(["shelves": .object(state.gathers.mapValues { .number(Double($0.count)) })]))
        }
        if path == "shelves" {
            guard method == "POST" else { return (200, .array(state.shelves.map(JSONValue.object))) }
            state.made += 1
            let shelf = ["uuid": .string("made-\(state.made)"), "filter": .null, "books": .array([])].merging(sent) { $1 }
            state.shelves.append(shelf)
            return (201, .object(shelf))
        }
        let parts = path.split(separator: "/").map(String.init)
        guard let index = state.shelves.firstIndex(where: { $0["uuid"]?.string == parts[1] }) else { return (404, .null) }
        if parts.count == 3 {
            var books = state.gathers[parts[1]] ?? []
            if let filter = value("filter"), let rule = try? JSONDecoder().decode(ShelfRule.self, from: Data(filter.utf8)),
               case let .condition(title) = rule, case let .text(text) = title.value { books = books.filter { small($0) == text.lowercased() } }
            return (200, .array(books.prefix(value("limit").flatMap(Int.init) ?? .max).map { .object(["uuid": .string($0)]) }))
        }
        switch method {
        case "PUT": state.shelves[index].merge(sent) { $1 }
        case "DELETE":
            state.shelves.remove(at: index)
            return (204, .null)
        default: break
        }
        return (200, .object(state.shelves[index]))
    }

    override func stopLoading() {}
}

@Suite("The reader's shelves, as the app keeps them", .serialized)
@MainActor
struct ShelfModelTests {
    private struct Tokens: TokenProviding {
        func currentToken() async -> String? { "test-token" }
        func invalidate() async {}
    }

    private let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appending(path: "issa-shelves-\(UUID().uuidString)", directoryHint: .isDirectory)

    private var client: APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShelfServer.self]
        return APIClient(
            baseURL: URL(string: "https://storyteller.test")!, tokens: Tokens(),
            session: URLSession(configuration: configuration))
    }

    private static func shelf(_ uuid: String, _ name: String, books: [String] = [], smart: Bool = false) -> [String: JSONValue] {
        [
            "uuid": .string(uuid), "name": .string(name), "icon": .string("sun"), "color": .string("#BF9100"),
            "filter": smart ? .object(["type": .string("and"), "children": .array([])]) : .null,
            "books": .array(books.enumerated().map { .object(["bookUuid": .string($0.element), "position": .number(Double($0.offset))]) }),
        ]
    }

    private func opened(_ change: (inout ShelfServer.State) -> Void = { _ in }) async throws -> (ShelfModel, LibraryStore) {
        ShelfServer.set {
            $0 = .init()
            $0.shelves = [
                Self.shelf("one", "Holiday", books: ["a", "b"]), Self.shelf("two", "Aloud", books: ["b", "c", "d"]),
                Self.shelf("three", "Comfort", books: ["d"]), Self.shelf("short", "Short ones", smart: true),
            ]
            $0.gathers = ["short": ["b", "c", "e", "f", "g", "h"]]
            change(&$0)
        }
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        let model = ShelfModel()
        await model.open(client: client, store: store)
        await model.refresh()
        return (model, store)
    }

    private func book(_ uuid: String) -> Book {
        try! JSONDecoder().decode(Book.self, from: Data("""
            {"uuid":"\(uuid)","title":"\(uuid)","authors":[],"narrators":[],"creators":[],"series":[],"tags":[],"collections":[],"identifiers":[]}
            """.utf8))
    }

    @Test("every shelf comes, with how many it holds and its first covers")
    func refreshes() async throws {
        let (model, store) = try await opened()
        #expect(model.shelves?.map(\.name) == ["Holiday", "Aloud", "Comfort", "Short ones"])
        #expect(model.shelves?.map { model.count(of: $0) } == [2, 3, 1, 6])
        let short = try #require(model.shelf("short"))
        #expect(model.bookUUIDs(on: short) == ["b", "c", "e", "f"])
        try await model.load(short)
        #expect(model.bookUUIDs(on: short).count == 6)
        // Another refresh does not shorten what its page asked for.
        await model.refresh()
        #expect(model.bookUUIDs(on: short).count == 6)
        // And without a connection, they are there from before.
        ShelfServer.set { $0.refuses = ["GET shelves"] }
        let later = ShelfModel()
        await later.open(client: client, store: store)
        await later.refresh()
        #expect(later.shelves == model.shelves)
        #expect(later.bookUUIDs(on: short).count == 6)
    }

    @Test("a server with no shelves has none, which is not an empty list")
    func olderServer() async throws {
        let (model, _) = try await opened { $0.hasShelves = false }
        #expect(model.shelves == nil)
    }

    @Test("a book's page names the shelves it is on, filled and smart, the middle one and the last")
    func holding() async throws {
        let (model, _) = try await opened()
        #expect(model.shelves(holding: "b").map(\.name) == ["Holiday", "Aloud"])
        await model.findSmartShelves(holding: book("b"))
        #expect(model.shelves(holding: "b").map(\.name) == ["Holiday", "Aloud", "Short ones"])
        await model.findSmartShelves(holding: book("d"))
        #expect(model.shelves(holding: "d").map(\.name) == ["Aloud", "Comfort"])
        // Not asked again until something a rule can be about has changed.
        let asked = ShelfServer.get(\.requests).count
        await model.findSmartShelves(holding: book("b"))
        #expect(ShelfServer.get(\.requests).count == asked)
        model.forgetSmartShelves(holding: "b")
        ShelfServer.set { $0.gathers = [:] }
        await model.findSmartShelves(holding: book("b"))
        #expect(model.shelves(holding: "b").map(\.name) == ["Holiday", "Aloud"])
    }

    /// The server's count is of the books that match, and the shelf keeps to fewer.
    @Test("a shelf that keeps to so many says so many")
    func limitedCount() async throws {
        let (model, _) = try await opened { $0.shelves[3]["limitCount"] = .number(4) }
        #expect(model.shelf("short").map(model.count) == 4)
        ShelfServer.set { $0.gathers["short"] = ["b", "c"] }
        await model.refresh()
        #expect(model.shelf("short").map(model.count) == 2)
    }

    @Test("a title the server would not find again by itself is still found", arguments: ["Élan", "1+1", "Ø & Å", "Plain"])
    func titles(title: String) async throws {
        let (model, _) = try await opened { $0.gathers["short"] = ["b", title, "z"] }
        await model.findSmartShelves(holding: book(title))
        #expect(model.shelves(holding: title).map(\.name) == ["Short ones"])
        await model.findSmartShelves(holding: book("Another"))
        #expect(model.shelves(holding: "Another").isEmpty)
    }

    /// A book can match and still come after the last one there is room for.
    @Test("a shelf that keeps to so many is asked for them, and not whether the book matches")
    func limited() async throws {
        let (model, _) = try await opened { $0.shelves[3]["limitCount"] = .number(3); $0.gathers["short"] = ["b", "c", "e"] }
        await model.findSmartShelves(holding: book("h"))
        #expect(model.shelves(holding: "h").isEmpty)
        #expect(ShelfServer.get(\.requests).last == "GET shelves/short/books")
    }

    @Test("a tick goes on the shelf it is on, and leaves the rest of it alone", arguments: ["two", "three"])
    func ticks(uuid: String) async throws {
        let (model, _) = try await opened()
        let before = ShelfServer.books(on: uuid)
        let others = ["one", "two", "three"].filter { $0 != uuid }.map(ShelfServer.books)
        try await model.put(["x"], on: true, shelf: uuid)
        #expect(ShelfServer.books(on: uuid) == before + ["x"])
        #expect(model.shelf(uuid)?.bookUUIDs == before + ["x"])
        #expect(ShelfServer.get { $0.shelves.first { $0["uuid"]?.string == uuid }?["icon"] } == .string("sun"))
        try await model.put(["d"], on: false, shelf: uuid)
        #expect(ShelfServer.books(on: uuid) == before.filter { $0 != "d" } + ["x"])
        #expect(["one", "two", "three"].filter { $0 != uuid }.map(ShelfServer.books) == others)
    }

    /// Each change sends the whole list. Two at once, each from the list as it was
    /// before either, left only the second.
    @Test("two ticks one after the other are both kept")
    func quickTicks() async throws {
        let (model, _) = try await opened { $0.delay = 0.03 }
        async let first: Void = model.put(["x"], on: true, shelf: "one")
        async let second: Void = model.put(["y"], on: true, shelf: "one")
        async let third: Void = model.put(["a"], on: false, shelf: "one")
        _ = try await (first, second, third)
        #expect(Set(ShelfServer.books(on: "one")) == ["b", "x", "y"])
        #expect(Set(model.shelf("one")?.bookUUIDs ?? []) == ["b", "x", "y"])
    }

    @Test("what another device put on the shelf since is kept")
    func elsewhere() async throws {
        let (model, _) = try await opened()
        ShelfServer.set { $0.shelves[0] = Self.shelf("one", "Holiday", books: ["a", "b", "website"]) }
        try await model.put(["x"], on: true, shelf: "one")
        #expect(ShelfServer.books(on: "one") == ["a", "b", "website", "x"])
        #expect(model.shelf("one")?.bookUUIDs == ["a", "b", "website", "x"])
    }

    @Test("a change the server will not have is put back, and said to have failed")
    func refused() async throws {
        let (model, _) = try await opened { $0.refuses = ["PUT shelves/two"] }
        await #expect(throws: (any Error).self) { try await model.put(["x"], on: true, shelf: "two") }
        #expect(model.shelf("two")?.bookUUIDs == ["b", "c", "d"])
        await #expect(throws: (any Error).self) { try await model.put(["c"], on: false, shelf: "two") }
        #expect(model.shelf("two")?.bookUUIDs == ["b", "c", "d"], "back where it was, and not at the end")
        #expect(model.shelf("one")?.bookUUIDs == ["a", "b"])
    }

    /// The second took its "before" from a screen the first had already changed.
    @Test("two changes the server will not have are both put back")
    func bothRefused() async throws {
        let (model, _) = try await opened { $0.refuses = ["PUT shelves/two"]; $0.delay = 0.02 }
        async let first: Void = model.put(["x"], on: true, shelf: "two")
        async let second: Void = model.put(["c"], on: false, shelf: "two")
        for change in [try? await first, try? await second] { #expect(change == nil) }
        #expect(model.shelf("two")?.bookUUIDs == ["b", "c", "d"])
        #expect(ShelfServer.books(on: "two") == ["b", "c", "d"])
    }

    @Test("shelves are made, renamed and deleted, the right one each time")
    func manages() async throws {
        let (model, _) = try await opened()
        let made = try await model.create(named: "New", books: ["c"])
        #expect(model.shelves?.last == made)
        #expect(made.bookUUIDs == ["c"])
        #expect(model.isTaken(" new "))
        #expect(!model.isTaken("new", except: made.uuid))
        try await model.rename("two", to: "Out loud")
        #expect(model.shelves?.map(\.name) == ["Holiday", "Out loud", "Comfort", "Short ones", "New"])
        #expect(ShelfServer.books(on: "two") == ["b", "c", "d"])
        try await model.delete("three")
        #expect(model.shelves?.map(\.name) == ["Holiday", "Out loud", "Short ones", "New"])
        #expect(ShelfServer.get { $0.shelves.compactMap { $0["uuid"]?.string } } == ["one", "two", "short", "made-1"])
    }

    @Test("new rules are saved with their order and limit, and what they gather is asked again")
    func rules() async throws {
        let (model, _) = try await opened()
        let before = try #require(model.shelf("short"))
        var short = before
        await model.findSmartShelves(holding: book("b"))
        short.rules = .init(match: .any, rules: [.condition(ShelfQuickRule.all[1].condition)])
        short.orderBy = "title"
        short.orderDirection = "asc"
        short.limitCount = 25
        ShelfServer.set { $0.gathers["short"] = ["z"] }
        try await model.saveRules(of: short, from: before)
        let saved = try #require(ShelfServer.get { $0.shelves[3] })
        #expect(saved["filter"] == ShelfRule.group(short.rules).json)
        #expect(saved["orderBy"] == .string("title"))
        #expect(saved["limitCount"] == .number(25))
        #expect(saved["name"] == .string("Short ones"))
        #expect(model.count(of: short) == 1)
        #expect(model.shelves(holding: "b").map(\.name) == ["Holiday", "Aloud"])
        // The rules changed on the website since, and here only how many.
        let website = ShelfRule.group(.init(match: .all, rules: [.condition(ShelfQuickRule.all[0].condition)])).json
        ShelfServer.set { $0.shelves[3]["filter"] = website }
        let now = try #require(model.shelf("short"))
        var fewer = now
        fewer.limitCount = 5
        try await model.saveRules(of: fewer, from: now)
        #expect(ShelfServer.get { $0.shelves[3]["filter"] } == website)
        #expect(ShelfServer.get { $0.shelves[3]["limitCount"] } == .number(5))
    }

    @Test("a reader who signs out takes their shelves, even ones on their way")
    func signsOut() async throws {
        let (model, store) = try await opened { $0.delay = 0.05 }
        async let late: Void = model.refresh()
        try await Task.sleep(for: .milliseconds(10))
        model.close()
        try await store.clearAccountData()
        await late
        #expect(model.shelves == nil)
        #expect(try await store.accountValue(.shelves, as: [Shelf].self) == nil)
    }

    @Test("a rule's choices are this library's, by name")
    func names() throws {
        let names = LibraryNames(
            books: try Captured301.decode(from: "books"), statuses: try Captured301.decode(from: "statuses"),
            dimensions: [.init(id: "prose", label: "Prose")])
        func options(_ field: String) -> [String] { ShelfField.named(field).map { names.options(for: $0).map(\.name) } ?? [] }
        #expect(options("status") == ["To read", "Reading", "Read", "Did not finish", "Lent to a friend", "Someday"])
        #expect(options("authors").contains("Lewis Carroll"))
        #expect(!options("narrators").contains("Lewis Carroll"))
        #expect(options("creators").contains("Lewis Carroll"))
        #expect(options("alignmentGrade") == ["S", "A", "B", "C", "D", "F"])
        #expect(names.ratingDimensions.map(\.name) == ["Prose"])
        let every = try #require(try Captured301.decode([Shelf].self, from: "shelves").first { $0.name == "Every kind of rule" })
        for rule in every.rules.rules {
            let sentence = names.words.sentence(for: rule)
            #expect(!sentence.contains("gone"), "\(sentence)")
        }
        // Without the server's own list, the books say what theirs are called.
        let offline = LibraryNames(books: try Captured301.decode(from: "books"), statuses: [], dimensions: [])
        let status = try #require(ShelfField.named("status"))
        let known = try #require(offline.options(for: status).first)
        let rule = ShelfRule.condition(.init(field: "status", comparison: .is, value: .text(known.id)))
        #expect(offline.words.sentence(for: rule) == "Status is \(known.name)")
    }
}
