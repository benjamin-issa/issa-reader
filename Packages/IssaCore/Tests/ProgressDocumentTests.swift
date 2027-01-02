import Foundation
import Testing

@testable import IssaCore

/// A place as Storyteller 3 keeps one: what is said in it, and how it is read
/// back. The documents are as web-v3.0.1 answered them.
@Suite("A reading place as Storyteller 3 keeps one")
struct ProgressDocumentTests {
    static let device = ProgressDocument.Device(id: "urn:uuid:test", name: "Issa Reader on iPhone")

    static func text(
        _ href: String = "OEBPS/text/ch2.xhtml", fragment: String? = nil, source: Int? = nil,
    ) -> ReadiumLocator {
        ReadiumLocator(
            href: href, type: "application/xhtml+xml", title: "Chapter 2",
            locations: .init(
                fragments: fragment.map { [$0] }, progression: 0.2, totalProgression: 0.4,
                charOffset: source.map { $0 - 700 }, sourceOffset: source),
            text: .init(highlight: "Chapter 2 sentence 11"))
    }

    static func audio(_ href: String, _ seconds: Double?) -> ReadiumLocator {
        ReadiumLocator(
            href: href, type: "audio/mpeg",
            locations: .init(
                fragments: seconds.flatMap(ReadiumLocator.fragment(atSeconds:)).map { [$0] },
                progression: 0.1, totalProgression: 0.05))
    }

    private func references(_ locator: ReadiumLocator) -> [String]? {
        ProgressDocument(locator, timestamp: 1_798_856_309_314, device: Self.device)?.references
    }

    @Test("a page is said by its character in the file, and not by the element after it")
    func textPlaces() {
        #expect(references(Self.text(fragment: "ch2-s11", source: 1600)) == ["OEBPS/text/ch2.xhtml#char=1600"])
        #expect(references(Self.text(fragment: "ch2-s11")) == ["OEBPS/text/ch2.xhtml#ch2-s11"])
        // A fraction of a chapter is no place the server could find again.
        #expect(references(Self.text()) == nil)
        // Nor is an id it would read as something else.
        #expect(references(Self.text(fragment: "char=12")) == nil)
        #expect(references(Self.text(fragment: "epubcfi(/6/4)")) == nil)
    }

    @Test("a listening place is said by its file and seconds")
    func audioPlaces() {
        #expect(references(Self.audio("OEBPS/Audio/track 1.mp3", 12.5)) == ["OEBPS/Audio/track%201.mp3#t=12.5"])
        #expect(references(Self.audio("a.mp3", 0)) == ["a.mp3#t=0"])
        #expect(references(Self.audio("a.mp3", nil)) == nil)
    }

    @Test("a path is encoded once, whether or not it already was")
    func paths() {
        #expect(ProgressDocument.path("OEBPS/a b.xhtml") == "OEBPS/a%20b.xhtml")
        #expect(ProgressDocument.path("/OEBPS/a%20b.xhtml#x") == "OEBPS/a%20b.xhtml")
        #expect(ProgressDocument.path("100%.mp3") == "100%25.mp3")
        #expect(ProgressDocument.path("Part 1: Dawn.mp3") == "Part%201%3A%20Dawn.mp3")
        // As `encodeURIComponent` writes each. 3.0.1 took a comma left bare and
        // matched the place to nothing.
        #expect(ProgressDocument.path("OEBPS/Audio/Tr 2, a & b's (x)=+@;$!*~.mp3")
            == "OEBPS/Audio/Tr%202%2C%20a%20%26%20b's%20(x)%3D%2B%40%3B%24!*~.mp3")
        #expect(ProgressDocument.path("Ünder.mp3") == "%C3%9Cnder.mp3")
        #expect(ProgressDocument.path("") == nil)
        #expect(ProgressDocument.path("https://elsewhere.test/a.mp3") == nil)
    }

    /// A place is known by its timestamp: one millisecond out and this app's own
    /// place is somebody else's, offered back to the reader as news.
    @Test("a timestamp goes to the server and comes back to the millisecond")
    func timestamps() throws {
        for milliseconds in [0, 1, 999, 1_798_856_309_000, 1_798_856_309_001, 1_798_856_309_314, 1_798_856_309_999] {
            let string = try #require(ProgressDocument.string(fromMilliseconds: Double(milliseconds)))
            #expect(ProgressDocument.milliseconds(from: string) == Double(milliseconds), "\(string)")
        }
        #expect(ProgressDocument.string(fromMilliseconds: 1_798_856_309_314) == "2027-01-02T02:18:29.314Z")
        #expect(ProgressDocument.milliseconds(from: "2027-01-02T02:18:29Z") == 1_798_856_309_000)
        #expect(ProgressDocument.milliseconds(from: "2027-01-02T02:18:29.3Z") == 1_798_856_309_300)
        #expect(ProgressDocument.string(fromMilliseconds: .nan) == nil)
        #expect(ProgressDocument.milliseconds(from: "yesterday") == nil)
    }

    /// As 3.0.1 answered for a place saved at character 1600.
    static let answered = Data(#"""
        {"bookUuid":"31699856-8622-46e3-bb00-276f54818a14","title":"Chapter 2","modified":"2027-01-02T02:18:29.314Z",
        "progression":0.4,"references":["OEBPS/text/ch2.xhtml#ch2-s11","OEBPS/text/ch2.xhtml#char=1600",
        "#crengine(/body[1]/DocFragment[3]/body[1]/section[1]/p[14]/span[1]/text()[1].65)",
        "#epubcfi(/6/6!/4/2/30/2[ch2-s13]/1:65)","OEBPS/audio/a2%20b.wav#t=26"],
        "device":{"id":"urn:uuid:2b8a4c1e-5b0a-4c55-9b0e-0d9a5c5f1a10","name":"Storyteller"}}
        """#.utf8)

    @Test("an answer is read for the edition that was asked about")
    func reading() throws {
        let document = try JSONDecoder().decode(ProgressDocument.self, from: Self.answered)
        let readalong = try #require(document.position(in: .readaloud))
        #expect(readalong.timestamp == 1_798_856_309_314)
        #expect(readalong.locator.href == "OEBPS/text/ch2.xhtml")
        #expect(readalong.locator.sentenceID == "ch2-s11")
        #expect(readalong.locator.locations?.sourceOffset == 1600)
        #expect(readalong.locator.locations?.charOffset == nil)
        #expect(readalong.locator.totalProgression == 0.4)
        #expect(!readalong.locator.isAudioScaled)
        // In an ebook the element is a landmark behind the place, not the place.
        #expect(try #require(document.position(in: .ebook)).locator.sentenceID == nil)
        let listening = try #require(document.position(in: .audiobook))
        #expect(listening.locator.href == "OEBPS/audio/a2 b.wav")
        #expect(listening.locator.audioOffset == 26)
        #expect(listening.locator.isAudioScaled)
    }

    @Test("an answer with nothing in it this app can find is none")
    func unreadable() {
        func position(_ references: [String], _ format: BookFormat) -> StoredPosition? {
            ProgressDocument(
                title: nil, modified: "2027-01-02T02:18:29.314Z", device: Self.device, progression: 0.5,
                references: references).position(in: format)
        }
        #expect(position(["#epubcfi(/6/6!/4/2)"], .ebook) == nil)
        #expect(position(["ch.xhtml#char=5"], .audiobook) == nil)
        #expect(position(["ch.xhtml#char="], .ebook) == nil)
        #expect(position([], .readaloud) == nil)
    }

    /// Seen live: a listening place an older app saved, with no seconds in it,
    /// became the newest position and left the document where it was.
    @Test("the newer of the server's two places is the reader's")
    func newer() throws {
        let document = try #require(
            try JSONDecoder().decode(ProgressDocument.self, from: Self.answered).position(in: .readaloud))
        func position(_ timestamp: Double, fraction: Double = 0.743) -> StoredPosition {
            StoredPosition(
                uuid: "p1", locator: ReadiumLocator(
                    href: "OEBPS/text/ch2.xhtml", type: "application/xhtml+xml",
                    locations: .init(totalProgression: fraction, cssSelector: ":nth-child(2)", sourceOffset: 1600)),
                timestamp: timestamp)
        }
        let later = position(document.timestamp + 1)
        #expect(ProgressService.newer(document: document, position: later) == later)
        #expect(ProgressService.newer(document: document, position: position(1)) == document)
        #expect(ProgressService.newer(document: nil, position: later) == later)
        #expect(ProgressService.newer(document: document, position: nil) == document)
        #expect(ProgressService.newer(document: nil, position: nil) == nil)
        // One place, said twice: the document's words, and the fraction the
        // server worked out for the text.
        let same = try #require(
            ProgressService.newer(document: document, position: position(document.timestamp)))
        #expect(same.locator.sentenceID == "ch2-s11")
        #expect(same.locator.totalProgression == 0.743)
        #expect(same.uuid == "p1")
    }

    /// The server finds the words for a second in an audio file. Found again from
    /// the words, without the read-along, it is no second at all.
    @Test("a listening place keeps its second, beside the words the server found")
    func newerListening() throws {
        let document = try #require(
            try JSONDecoder().decode(ProgressDocument.self, from: Self.answered).position(in: .readaloud))
        func listening(_ timestamp: Double) -> StoredPosition {
            StoredPosition(uuid: "p1", locator: Self.audio("a.mp3", 12.5), timestamp: timestamp)
        }
        let same = listening(document.timestamp)
        #expect(ProgressService.newer(document: document, position: same) == same)
        #expect(ProgressService.newer(document: document, position: listening(1)) == document)
    }

    @Test("the device is named for a person, and its number is kept")
    func deviceIdentity() throws {
        let suite = "progress-device-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ProgressDevice.current(defaults: defaults)
        #expect(first.id.hasPrefix("urn:uuid:"))
        #expect(first.name.hasPrefix("Issa Reader on "))
        #expect(ProgressDevice.current(defaults: defaults).id == first.id)
    }

    // MARK: - The offset under its two names

    /// 1.14.0 sent this app's own count as `charOffset`, which is the server's
    /// name for another. What it wrote is still in every reader's library.
    @Test("an offset is known for this app's or the server's by what came with it")
    func offsets() throws {
        func decode(_ json: String) throws -> ReadiumLocator.Locations {
            try #require(try JSONDecoder().decode(
                ReadiumLocator.self, from: Data(#"{"href":"a","type":"application/xhtml+xml",\#(json)}"#.utf8)).locations)
        }
        let old = try decode(#""locations":{"charOffset":900},"text":{"highlight":"words"}"#)
        #expect(old.charOffset == 900 && old.sourceOffset == nil)
        let server = try decode(#""locations":{"charOffset":1500,"cssSelector":":nth-child(2)"}"#)
        #expect(server.charOffset == nil && server.sourceOffset == 1500)
        let now = try decode(#""locations":{"charOffset":1500,"textOffset":900},"text":{"highlight":"words"}"#)
        #expect(now.charOffset == 900 && now.sourceOffset == 1500)

        // And what goes out says each under its own name.
        let written = try JSONEncoder().encode(Self.text(source: 1600))
        let object = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
        let locations = try #require(object["locations"] as? [String: Any])
        #expect(locations["charOffset"] as? Int == 1600)
        #expect(locations["textOffset"] as? Int == 900)
        #expect(try JSONDecoder().decode(ReadiumLocator.self, from: written) == Self.text(source: 1600))
    }

    @Test("a time is written plainly and read strictly")
    func times() {
        #expect(ReadiumLocator.fragment(atSeconds: 12.5) == "t=12.5")
        #expect(ReadiumLocator.fragment(atSeconds: 0.0004) == "t=0")
        #expect(ReadiumLocator.fragment(atSeconds: 61.05) == "t=61.05")
        #expect(ReadiumLocator.fragment(atSeconds: 99_999.9999) == "t=100000")
        #expect(ReadiumLocator.fragment(atSeconds: -1) == nil)
        #expect(ReadiumLocator.fragment(atSeconds: .infinity) == nil)
        #expect(ReadiumLocator.seconds(inFragment: "t=12.5,20") == 12.5)
        #expect(ReadiumLocator.seconds(inFragment: "t=npt:3") == 3)
        #expect(ReadiumLocator.seconds(inFragment: "t=the-end") == nil)
        #expect(ReadiumLocator.seconds(inFragment: "t=") == nil)
        #expect(ReadiumLocator.seconds(inFragment: "ch1-s4") == nil)
        // A sentence whose id only looks like one.
        #expect(Self.text(fragment: "t=tale").sentenceID == "t=tale")
        #expect(Self.audio("a.mp3", 4).sentenceID == nil)
    }
}

/// A Storyteller that keeps places as documents, or one that does not.
private final class ProgressServer: URLProtocol {
    struct Request: Equatable {
        let method: String
        let path: String
        let format: String?
        let body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var publicStatus = 200
    nonisolated(unsafe) private static var capabilities = ["progress-sync/v3"]
    nonisolated(unsafe) private static var writeStatus = 201
    nonisolated(unsafe) private static var positionStatus = 204
    nonisolated(unsafe) private static var held: (document: Data?, position: Data?) = (nil, nil)
    nonisolated(unsafe) private static var requests: [Request] = []

    static func prime(
        publicStatus: Int = 200, capabilities: [String] = ["server-info", "progress-sync/v3"], writeStatus: Int = 201,
        positionStatus: Int = 204, document: Data? = nil, position: Data? = nil,
    ) {
        lock.withLock {
            Self.publicStatus = publicStatus
            Self.capabilities = capabilities
            Self.writeStatus = writeStatus
            Self.positionStatus = positionStatus
            held = (document, position)
            requests = []
        }
    }

    static var made: [Request] { lock.withLock { requests } }
    static func count(_ method: String, _ path: String) -> Int {
        made.filter { $0.method == method && $0.path == path }.count
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let body = request.httpBody ?? request.httpBodyStream.map { stream in
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { data.append(contentsOf: buffer[..<read]) }
            return data
        } ?? Data()
        let format = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "format" }?.value
        let (status, answer): (Int, Data) = Self.lock.withLock {
            Self.requests.append(.init(method: method, path: url.path, format: format, body: body))
            switch (method, url.path) {
            case (_, Endpoint.V3.serverPublic):
                let listed = Self.capabilities.map { "\"\($0)\"" }.joined(separator: ",")
                return (Self.publicStatus, Data(#"{"id":"s1","capabilities":[\#(listed)]}"#.utf8))
            case ("POST", let path) where path.hasPrefix("/api/v3/"):
                return (Self.writeStatus, Data("{}".utf8))
            case ("GET", let path) where path.hasPrefix("/api/v3/"):
                return Self.held.document.map { (200, $0) } ?? (404, Data("{}".utf8))
            case ("GET", let path) where path.hasSuffix("/positions"):
                return Self.held.position.map { (200, $0) } ?? (404, Data("{}".utf8))
            case ("POST", let path) where path.hasSuffix("/positions"):
                return (Self.positionStatus, Data("{}".utf8))
            default:
                return (200, Data("{}".utf8))
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Serialized: the server's answers are in `static` state, as in
/// `MutationDrainTests`.
@Suite("Saving and asking for a place on either generation", .serialized)
struct ProgressRouteTests {
    private struct Tokens: TokenProviding {
        func currentToken() async -> String? { "test-token" }
        func invalidate() async {}
    }

    private let book = "31699856-8622-46e3-bb00-276f54818a14"
    private var documents: String { Endpoint.V3.progress(book) }
    private var positions: String { Endpoint.positions(book) }

    private func client() -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProgressServer.self]
        return APIClient(
            baseURL: URL(string: "https://storyteller.test")!, tokens: Tokens(),
            session: URLSession(configuration: configuration))
    }

    private func drain(_ rows: [(String, BookFormat?, ReadiumLocator)]) async throws -> (sent: Int, left: Int) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-progress-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = try MutationQueue(store: LibraryStore(serverKey: "http://example.test", directory: directory))
        for (index, row) in rows.enumerated() {
            let timestamp = 1_798_856_309_314 + Double(index)
            try await queue.enqueue(
                .position, bookUUID: row.0,
                payload: JSONEncoder().encode(
                    MutationDrain.PositionPayload(locator: row.2, timestamp: timestamp, format: row.1)),
                supersedes: timestamp)
        }
        let sent = await MutationDrain(queue: queue, client: client()).drain()
        return (sent, try await queue.count)
    }

    @Test("a server that keeps documents is sent one, for the edition the place is in")
    func sendsADocument() async throws {
        ProgressServer.prime()
        let result = try await drain([(book, .readaloud, ProgressDocumentTests.text(source: 1600))])
        #expect(result == (1, 0))
        let request = try #require(ProgressServer.made.first { $0.method == "POST" })
        #expect(request.path == documents && request.format == "readaloud")
        let document = try JSONDecoder().decode(ProgressDocument.self, from: request.body)
        #expect(document.references == ["OEBPS/text/ch2.xhtml#char=1600"])
        #expect(document.modified == "2027-01-02T02:18:29.314Z")
        #expect(document.progression == 0.4)
        // And as the older kind, of the same moment: the library goes by it, and
        // the server makes it from a document only for words it has audio for.
        let older = try #require(ProgressServer.made.last)
        #expect(older.method == "POST" && older.path == positions)
        let body = try #require(try JSONSerialization.jsonObject(with: older.body) as? [String: Any])
        #expect(body["timestamp"] as? Double == 1_798_856_309_314)
    }

    /// It answers 409 for a time it already has another place at, and that is
    /// its own, made from the document a moment before.
    @Test("a place the server has made its own position from is saved", arguments: [409, 404])
    func savedBothWays(status: Int) async throws {
        ProgressServer.prime(positionStatus: status)
        let result = try await drain([(book, .ebook, ProgressDocumentTests.text(source: 1600))])
        #expect(result == (1, 0))
        #expect(ProgressServer.count("POST", documents) == 1)
        #expect(ProgressServer.count("POST", positions) == 1)
    }

    @Test("a place only half saved waits to be sent again")
    func halfSaved() async throws {
        ProgressServer.prime(positionStatus: 503)
        let result = try await drain([(book, .ebook, ProgressDocumentTests.text(source: 1600))])
        #expect(result == (0, 1))
    }

    /// Seen on 3.0.1: as a document, a second in an audiobook with no read-along
    /// stayed with the audiobook, and no other device was told of it.
    @Test("a place in the audiobook goes the older way alone, to the second")
    func audiobookPlace() async throws {
        ProgressServer.prime()
        let result = try await drain([(book, .audiobook, ProgressDocumentTests.audio("a.mp3", 12.5))])
        #expect(result == (1, 0))
        #expect(ProgressServer.count("POST", documents) == 0)
        let request = try #require(ProgressServer.made.last)
        #expect(request.path == positions)
        #expect(String(decoding: request.body, as: UTF8.self).contains("t=12.5"))
    }

    @Test("a place in a read-along's audio is said as a document")
    func readAlongAudioPlace() async throws {
        ProgressServer.prime()
        let result = try await drain([(book, .readaloud, ProgressDocumentTests.audio("OEBPS/Audio/1.mp3", 12.5))])
        #expect(result == (1, 0))
        let request = try #require(ProgressServer.made.first { $0.path == documents })
        #expect(request.format == "readaloud")
        #expect(ProgressServer.count("POST", positions) == 1)
    }

    /// The question is asked once for as long as the client lives, by whoever
    /// gets there first, and the older route is never tried in between.
    @Test("the server is asked what it keeps once, and not for every save")
    func asksOnce() async throws {
        ProgressServer.prime()
        let other = "7293065a-29b6-450a-b0a5-d677b6596f2d"
        let result = try await drain([
            (book, .ebook, ProgressDocumentTests.text(source: 1600)),
            (other, .readaloud, ProgressDocumentTests.audio("a.mp3", 3)),
        ])
        #expect(result == (2, 0))
        #expect(ProgressServer.count("GET", Endpoint.V3.serverPublic) == 1)
        #expect(ProgressServer.count("POST", Endpoint.V3.progress(other)) == 1)
    }

    @Test("Storyteller 2, an early 3, and a server that cannot be asked take a position",
          arguments: [(404, []), (200, ["server-info"]), (502, ["progress-sync/v3"])] as [(Int, [String])])
    func sendsAPosition(status: Int, capabilities: [String]) async throws {
        ProgressServer.prime(publicStatus: status, capabilities: capabilities)
        let result = try await drain([(book, .ebook, ProgressDocumentTests.text(source: 1600))])
        #expect(result == (1, 0))
        #expect(ProgressServer.count("POST", documents) == 0)
        let request = try #require(ProgressServer.made.last)
        #expect(request.path == positions)
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["timestamp"] as? Double == 1_798_856_309_314)
        #expect(body["format"] == nil, "the older route is sent what it always was")
    }

    /// 3.0.1 answers a chapter it cannot find with a 500, and an edition it has
    /// lost with one too. The place is still a place.
    @Test("a document the server will not take goes as a position", arguments: [400, 404, 500])
    func fallsBack(status: Int) async throws {
        ProgressServer.prime(writeStatus: status)
        let result = try await drain([(book, .ebook, ProgressDocumentTests.text(source: 1600))])
        #expect(result == (1, 0))
        #expect(ProgressServer.count("POST", documents) == 1)
        #expect(ProgressServer.count("POST", positions) == 1)
    }

    @Test("a newer place on the server stands, and nothing else is sent")
    func conflict() async throws {
        ProgressServer.prime(writeStatus: 409)
        let result = try await drain([(book, .ebook, ProgressDocumentTests.text(source: 1600))])
        #expect(result == (0, 0), "ours is out of date, so it is dropped")
        #expect(ProgressServer.count("POST", positions) == 0)
    }

    @Test("a server that is down keeps the place waiting", arguments: [502, 503])
    func down(status: Int) async throws {
        ProgressServer.prime(writeStatus: status)
        let result = try await drain([(book, .ebook, ProgressDocumentTests.text(source: 1600))])
        #expect(result == (0, 1))
        #expect(ProgressServer.count("POST", positions) == 0)
    }

    /// A row 1.14.0 queued says no edition, and a place with nothing in it the
    /// server could find says nothing worth sending as a document.
    @Test("a row from an older build, and a place with no words, go as they would have")
    func goesAsItWould() async throws {
        ProgressServer.prime()
        let other = "7293065a-29b6-450a-b0a5-d677b6596f2d"
        let result = try await drain([
            (book, nil, ProgressDocumentTests.text(source: 1600)), (other, .ebook, ProgressDocumentTests.text()),
        ])
        #expect(result == (2, 0))
        #expect(ProgressServer.made.map(\.path) == [positions, Endpoint.positions(other)])
    }

    @Test("the place asked for is the newer of the two the server keeps")
    func asksForBoth() async throws {
        let position = Data(#"""
            {"uuid":"p1","timestamp":1798856309999,"locator":{"href":"a.mp3","type":"audio/mpeg","locations":{"totalProgression":0.9}}}
            """#.utf8)
        ProgressServer.prime(document: ProgressDocumentTests.answered, position: position)
        let place = try await ProgressService(client: client()).current(for: book, format: .readaloud)
        #expect(place?.timestamp == 1_798_856_309_999)
        #expect(ProgressServer.made.first { $0.path == documents }?.format == "readaloud")

        ProgressServer.prime(document: ProgressDocumentTests.answered)
        #expect(try await ProgressService(client: client()).current(for: book, format: .readaloud)?
            .locator.locations?.sourceOffset == 1600)

        ProgressServer.prime(publicStatus: 404, position: position)
        #expect(try await ProgressService(client: client()).current(for: book, format: .readaloud)?.uuid == "p1")
        #expect(ProgressServer.count("GET", documents) == 0)

        ProgressServer.prime()
        #expect(try await ProgressService(client: client()).current(for: book, format: .ebook) == nil)
    }

    @Test("where somebody was listening, the server's words for it come beside the second")
    func wordsBesideTheSecond() async throws {
        func listening(_ timestamp: Int) -> Data {
            Data(#"""
                {"uuid":"p1","timestamp":\#(timestamp),"locator":{"href":"a.mp3","type":"audio/mpeg",
                "locations":{"fragments":["t=12.5"],"totalProgression":0.9}}}
                """#.utf8)
        }
        ProgressServer.prime(document: ProgressDocumentTests.answered, position: listening(1_798_856_309_314))
        var held = try await ProgressService(client: client()).held(for: book, format: .ebook)
        #expect(held.place?.locator.audioOffset == 12.5)
        #expect(held.words?.locator.locations?.sourceOffset == 1600)

        // Not the words of an older place.
        ProgressServer.prime(document: ProgressDocumentTests.answered, position: listening(1_798_856_309_999))
        held = try await ProgressService(client: client()).held(for: book, format: .ebook)
        #expect(held.place?.locator.audioOffset == 12.5)
        #expect(held.words == nil)
    }
}
