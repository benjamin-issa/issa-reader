import Foundation
import Testing

@testable import IssaCore

/// One set of captured responses per Storyteller the client is tested
/// against: the two release pins and the older tags it must still work
/// with. Each was captured from a running server, with the LAN address
/// rewritten to `storyteller.test`.
///
/// New captures go beside the old ones, never in their place (CLAUDE.md,
/// "Older servers"): every unit run keeps decoding what 2.14.21 and beta.40
/// send next to what the pins send.
enum CapturedServer: String, CaseIterable, CustomTestStringConvertible, Sendable {
    /// `Fixtures/` — trimmed to five books by hand.
    case v2_14_21 = "web-v2.14.21"
    /// `Fixtures/v2-14-23/` — the whole library.
    case v2_14_23 = "web-v2.14.23"
    /// `Fixtures/v2-14-27/` — the same library on the current 2.x pin.
    case v2_14_27 = "web-v2.14.27"
    /// `Fixtures/v3/` — the whole library, migrated from the 2.14.21 data.
    case v3_beta40 = "web-v3.0.0-beta.40"
    /// `Fixtures/v3/beta46/` — the same library after the server moved on.
    case v3_beta46 = "web-v3.0.0-beta.46"
    /// `Fixtures/v3/beta49/` — the library once more, a pin later.
    case v3_beta49 = "web-v3.0.0-beta.49"
    /// `Fixtures/v3/beta56/` — a pin later, which added `progress-sync/v3`
    /// to the capabilities and nothing the client reads.
    case v3_beta56 = "web-v3.0.0-beta.56"
    /// `Fixtures/v3/beta59/` — a pin later, whose migrations (OPDS formats,
    /// a progression history, a book-access table) changed no response the
    /// client reads.
    case v3_beta59 = "web-v3.0.0-beta.59"
    /// `Fixtures/v3/beta61/` — a pin later, which added API tokens and an
    /// event log and changed no response the client reads.
    case v3_beta61 = "web-v3.0.0-beta.61"
    /// `Fixtures/v3/beta68/` — a pin later, which added no migration and
    /// changed no response the client reads.
    case v3_beta68 = "web-v3.0.0-beta.68"
    /// `Fixtures/v3/3-0-1/` — the current pin and the first 3.x that is not a
    /// beta, on a small library of its own. Its shelves, scores and statuses
    /// are read in `PersonalTests`.
    case v3_0_1 = "web-v3.0.1"

    var testDescription: String { rawValue }

    /// The capture's name under `Fixtures/`, without `.json`.
    func fixture(_ name: String) -> String {
        switch self {
        case .v2_14_21: name
        case .v2_14_23: "v2-14-23/\(name)"
        case .v2_14_27: "v2-14-27/\(name)"
        case .v3_beta40: "v3/\(name)"
        case .v3_beta46: "v3/beta46/\(name)"
        case .v3_beta49: "v3/beta49/\(name)"
        case .v3_beta56: "v3/beta56/\(name)"
        case .v3_beta59: "v3/beta59/\(name)"
        case .v3_beta61: "v3/beta61/\(name)"
        case .v3_beta68: "v3/beta68/\(name)"
        case .v3_0_1: "v3/3-0-1/\(name)"
        }
    }

    var isV3: Bool { self == .v3_beta40 || self == .v3_beta46 || self == .v3_beta49 || self == .v3_beta56
        || self == .v3_beta59 || self == .v3_beta61 || self == .v3_beta68
        || self == .v3_0_1 }

    func books() throws -> [Book] {
        try JSONDecoder().decode([Book].self, from: BookDecodingTests.fixture(fixture("books")))
    }

    /// The library with The Gap Book's read-along being redone: captured
    /// while `POST /books/{id}/process?restart=full` was running.
    func booksMidRestart() throws -> Data {
        try BookDecodingTests.fixture(fixture("books-restarting"))
    }

    func statuses() throws -> [Status] {
        try JSONDecoder().decode([Status].self, from: BookDecodingTests.fixture(fixture("statuses")))
    }
}

@Suite("Every tested server's captures decode")
struct CapturedGenerationsTests {
    /// On the whole array: one book that fails to decode throws the entire
    /// catalogue away.
    @Test("the whole books capture decodes, and no book is refused", arguments: CapturedServer.allCases)
    func booksDecode(_ server: CapturedServer) throws {
        let books = try server.books()
        #expect(!books.isEmpty)
        #expect(LibraryService.refusingUnsafeIdentifiers(books).count == books.count)
        #expect(books.allSatisfy { !$0.uuid.isEmpty && !$0.title.isEmpty })
        #expect(books.allSatisfy { !$0.availableFormats.isEmpty }, "every captured book has a file")
    }

    /// Every other capture was taken with the server idle, which is how a
    /// `restartPending` declared as a `Bool` lasted until a reader's server
    /// was re-aligning a book: the column holds the job's restart mode, a
    /// string, for as long as the job runs, and only then does it go back to
    /// the `null` an idle server sends. On every generation, 2.14.21 included.
    @Test("a library with a read-along being redone decodes", arguments: CapturedServer.allCases)
    func booksDecodeMidRestart(_ server: CapturedServer) throws {
        let data = try server.booksMidRestart()

        // That this capture is what it says, so an idle one put in its place
        // cannot pass here.
        let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let gap = try #require(raw.first { $0["title"] as? String == "The Gap Book" })
        let readaloud = try #require(gap["readaloud"] as? [String: Any])
        #expect(readaloud["restartPending"] as? String == "full")
        // 3.0.1 says "queued" until the job begins, and drops the restart then.
        let status = server == .v3_0_1 ? "QUEUED" : "PROCESSING"
        #expect(readaloud["status"] as? String == status)

        let books = try JSONDecoder().decode([Book].self, from: data)
        #expect(books.count == raw.count)
        let book = try #require(books.first { $0.title == "The Gap Book" })
        #expect(book.readaloud?.status == status)
        #expect(book.readaloud?.isAligned == false)
    }

    @Test("the statuses capture decodes, with the three built-in names", arguments: CapturedServer.allCases)
    func statusesDecode(_ server: CapturedServer) throws {
        let names = Set(try server.statuses().map(\.name))
        #expect(names.isSuperset(of: ["To read", "Reading", Status.readName]))
    }

    /// Only 3.x lets a book have no status, or an admin relabel one.
    @Test("3.x shapes decode on every beta: no status, a relabelled status, a custom one",
          arguments: [CapturedServer.v3_beta40, .v3_beta46, .v3_beta49, .v3_beta56, .v3_beta59, .v3_beta61,
                      .v3_beta68])
    func v3Shapes(_ server: CapturedServer) throws {
        let books = try server.books()
        func book(_ title: String) throws -> Book {
            try #require(books.first { $0.title == title }, "no \(title) in the \(server) capture")
        }
        #expect(try book("Emma").status == nil)
        #expect(try book("The Time Machine").status == nil)
        let peter = try #require(try book("Peter and Wendy").status)
        #expect(peter.name == Status.readName)
        #expect(peter.displayName == "Finished")
        #expect(try book("Moby Dick; Or, The Whale").status?.displayName == "Abandoned")
        // Every ebook has art except the two Gap Books, made for the
        // read-along checks with none: a coverless ebook decodes with no
        // cover reference rather than failing the catalogue.
        for book in books {
            if book.title.hasPrefix("The Gap Book") {
                #expect(book.ebook != nil && book.ebook?.cover == nil, "\(book.title) has no art")
            } else {
                #expect(book.ebook?.cover?.isUsable == true, "\(book.title)'s ebook cover on \(server)")
            }
        }
    }

    /// The upgrade from beta.40 to beta.46 migrated the library in place, so
    /// every book the two captures share must read the same in the app: the
    /// same title, the same status label, the same cover references.
    @Test("beta.46 shows every book it shares with beta.40 the same way")
    func beta46MatchesBeta40() throws {
        let older = try CapturedServer.v3_beta40.books()
        let newer = Dictionary(uniqueKeysWithValues: try CapturedServer.v3_beta46.books().map { ($0.uuid, $0) })
        #expect(older.count == 25)
        for book in older {
            let moved = try #require(newer[book.uuid], "\(book.title) is missing from the beta.46 capture")
            #expect(moved.title == book.title)
            #expect(moved.status?.displayName == book.status?.displayName, "\(book.title)'s status")
            #expect(moved.ebook?.cover == book.ebook?.cover, "\(book.title)'s ebook cover")
            #expect(moved.audiobook?.cover == book.audiobook?.cover, "\(book.title)'s audiobook cover")
            #expect(moved.readaloud?.cover == book.readaloud?.cover, "\(book.title)'s read-along cover")
        }
    }

    /// And again from beta.46 to beta.49, on the data beta.46 had migrated.
    @Test("beta.49 shows every book it shares with beta.46 the same way")
    func beta49MatchesBeta46() throws {
        let older = try CapturedServer.v3_beta46.books()
        let newer = Dictionary(uniqueKeysWithValues: try CapturedServer.v3_beta49.books().map { ($0.uuid, $0) })
        #expect(older.count == 27)
        for book in older {
            let moved = try #require(newer[book.uuid], "\(book.title) is missing from the beta.49 capture")
            #expect(moved.title == book.title)
            #expect(moved.status?.displayName == book.status?.displayName, "\(book.title)'s status")
            #expect(moved.ebook?.cover == book.ebook?.cover, "\(book.title)'s ebook cover")
            #expect(moved.audiobook?.cover == book.audiobook?.cover, "\(book.title)'s audiobook cover")
            #expect(moved.readaloud?.cover == book.readaloud?.cover, "\(book.title)'s read-along cover")
        }
    }

    /// And from beta.49 to beta.56, whose migration only added tables.
    @Test("beta.56 shows every book it shares with beta.49 the same way")
    func beta56MatchesBeta49() throws {
        let older = try CapturedServer.v3_beta49.books()
        let newer = Dictionary(uniqueKeysWithValues: try CapturedServer.v3_beta56.books().map { ($0.uuid, $0) })
        #expect(older.count == 27)
        for book in older {
            let moved = try #require(newer[book.uuid], "\(book.title) is missing from the beta.56 capture")
            #expect(moved.title == book.title)
            #expect(moved.status?.displayName == book.status?.displayName, "\(book.title)'s status")
            #expect(moved.ebook?.cover == book.ebook?.cover, "\(book.title)'s ebook cover")
            #expect(moved.audiobook?.cover == book.audiobook?.cover, "\(book.title)'s audiobook cover")
            #expect(moved.readaloud?.cover == book.readaloud?.cover, "\(book.title)'s read-along cover")
        }
    }

    /// And from beta.56 to beta.59, whose migrations only added tables and
    /// dropped an OPDS setting.
    @Test("beta.59 shows every book it shares with beta.56 the same way")
    func beta59MatchesBeta56() throws {
        let older = try CapturedServer.v3_beta56.books()
        let newer = Dictionary(uniqueKeysWithValues: try CapturedServer.v3_beta59.books().map { ($0.uuid, $0) })
        #expect(older.count == 27)
        for book in older {
            let moved = try #require(newer[book.uuid], "\(book.title) is missing from the beta.59 capture")
            #expect(moved.title == book.title)
            #expect(moved.status?.displayName == book.status?.displayName, "\(book.title)'s status")
            #expect(moved.ebook?.cover == book.ebook?.cover, "\(book.title)'s ebook cover")
            #expect(moved.audiobook?.cover == book.audiobook?.cover, "\(book.title)'s audiobook cover")
            #expect(moved.readaloud?.cover == book.readaloud?.cover, "\(book.title)'s read-along cover")
        }
    }

    /// And from beta.59 to beta.61, whose migrations added an event log, its
    /// triggers, a permission epoch and an API-token table.
    @Test("beta.61 shows every book it shares with beta.59 the same way")
    func beta61MatchesBeta59() throws {
        let older = try CapturedServer.v3_beta59.books()
        let newer = Dictionary(uniqueKeysWithValues: try CapturedServer.v3_beta61.books().map { ($0.uuid, $0) })
        #expect(older.count == 27)
        for book in older {
            let moved = try #require(newer[book.uuid], "\(book.title) is missing from the beta.61 capture")
            #expect(moved.title == book.title)
            #expect(moved.status?.displayName == book.status?.displayName, "\(book.title)'s status")
            #expect(moved.ebook?.cover == book.ebook?.cover, "\(book.title)'s ebook cover")
            #expect(moved.audiobook?.cover == book.audiobook?.cover, "\(book.title)'s audiobook cover")
            #expect(moved.readaloud?.cover == book.readaloud?.cover, "\(book.title)'s read-along cover")
        }
    }

    /// And from beta.61 to beta.68, which added no migration.
    @Test("beta.68 shows every book it shares with beta.61 the same way")
    func beta68MatchesBeta61() throws {
        let older = try CapturedServer.v3_beta61.books()
        let newer = Dictionary(uniqueKeysWithValues: try CapturedServer.v3_beta68.books().map { ($0.uuid, $0) })
        #expect(older.count == 27)
        for book in older {
            let moved = try #require(newer[book.uuid], "\(book.title) is missing from the beta.68 capture")
            #expect(moved.title == book.title)
            #expect(moved.status?.displayName == book.status?.displayName, "\(book.title)'s status")
            #expect(moved.ebook?.cover == book.ebook?.cover, "\(book.title)'s ebook cover")
            #expect(moved.audiobook?.cover == book.audiobook?.cover, "\(book.title)'s audiobook cover")
            #expect(moved.readaloud?.cover == book.readaloud?.cover, "\(book.title)'s read-along cover")
        }
    }

    /// The 2.x pin's move, from 2.14.23 to 2.14.27, on the data 2.14.23 had:
    /// every book must read the same in the app.
    @Test("2.14.27 shows every book it shares with 2.14.23 the same way")
    func v2_14_27MatchesV2_14_23() throws {
        let older = try CapturedServer.v2_14_23.books()
        let newer = Dictionary(uniqueKeysWithValues: try CapturedServer.v2_14_27.books().map { ($0.uuid, $0) })
        #expect(older.count == 26)
        for book in older {
            let moved = try #require(newer[book.uuid], "\(book.title) is missing from the 2.14.27 capture")
            #expect(moved.title == book.title)
            #expect(moved.status?.displayName == book.status?.displayName, "\(book.title)'s status")
            #expect(moved.ebook?.cover == book.ebook?.cover, "\(book.title)'s ebook cover")
            #expect(moved.audiobook?.cover == book.audiobook?.cover, "\(book.title)'s audiobook cover")
            #expect(moved.readaloud?.cover == book.readaloud?.cover, "\(book.title)'s read-along cover")
        }
    }

    /// 2.x has no relabelling and no empty status: every captured book has
    /// one of the three built-in names.
    @Test("2.x books always carry a built-in status", arguments: [CapturedServer.v2_14_21, .v2_14_23, .v2_14_27])
    func v2Statuses(_ server: CapturedServer) throws {
        let builtIn: Set<String> = ["To read", "Reading", Status.readName]
        for book in try server.books() {
            let status = try #require(book.status, "\(book.title) has no status on \(server)")
            #expect(builtIn.contains(status.name))
        }
    }

    /// What the stub below answers for, by the host the client is pointed at.
    static let hosts: [CapturedServer: String] = [
        .v3_beta46: "beta46.storyteller.test", .v3_beta49: "beta49.storyteller.test",
        .v3_beta56: "beta56.storyteller.test", .v3_beta59: "beta59.storyteller.test",
        .v3_beta61: "beta61.storyteller.test", .v3_beta68: "beta68.storyteller.test",
        .v3_0_1: "v301.storyteller.test",
    ]

    @Test("a 3.x server's identity says 3.x, and its details report that version",
          arguments: [CapturedServer.v3_beta46, .v3_beta49, .v3_beta56, .v3_beta59, .v3_beta61, .v3_beta68,
                      .v3_0_1])
    func betaIdentity(_ server: CapturedServer) async throws {
        let identity = try BookDecodingTests.fixture(server.fixture("server-public"))
        #expect(Session.generation(fromPublicProbe: (200, identity)) == .v3)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CapturedBetaStub.self]
        let client = APIClient(
            baseURL: URL(string: "http://\(try #require(Self.hosts[server]))")!,
            tokens: BetaTokens(),
            session: URLSession(configuration: configuration))
        let caps = await Session.probeCapabilities(using: client)
        let version = String(server.rawValue.dropFirst("web-v".count))
        #expect(caps.generation == .v3)
        #expect(caps.reportedVersion == version)
        #expect(caps.displayVersion == version)
    }
}

/// A beta as `Session.probeCapabilities` sees it: the captured identity and
/// details of whichever one the host names, every other route a 404.
private final class CapturedBetaStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let name: String? = switch url.path {
        case Endpoint.V3.serverPublic: "server-public"
        case Endpoint.V3.serverDetails: "server-details"
        default: nil
        }
        let server = CapturedGenerationsTests.hosts.first { $0.value == url.host }?.key
        let body = name.flatMap { name in
            server.flatMap { try? BookDecodingTests.fixture($0.fixture(name)) }
        }
        let response = HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private actor BetaTokens: TokenProviding {
    func currentToken() async -> String? { "probe-token" }
    func invalidate() async {}
}
