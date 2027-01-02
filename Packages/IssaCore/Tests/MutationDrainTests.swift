import Foundation
import Testing

@testable import IssaCore

/// `drain()` against a real `APIClient`, stubbed at the `URLProtocol` level so
/// the HTTP status codes that actually drive its error handling are exercised,
/// rather than only the classification logic in isolation.
private actor StubTokenProvider: TokenProviding {
    func currentToken() async -> String? { "test-token" }
    func invalidate() async {}
}

/// Hands out one status code per request, in the order given, then 200 for
/// anything beyond that — so a test states exactly what the server does to
/// each successive item without needing to know which item is sent first.
/// Priming `offline` in place of a status serves a transport-level failure —
/// nothing listening at all — instead of an HTTP response.
private final class StatusQueueProtocol: URLProtocol {
    /// Primed in place of an HTTP status to fail the request the way a dead
    /// network does, before any response exists.
    static let offline = -1

    /// What `/api/v2/user` sends with its status: a user, the way Storyteller
    /// answers it, unless a test primes something else.
    static let storytellerUser = Data(#"{"id":"reader-1","username":"reader"}"#.utf8)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var queue: [Int] = []
    nonisolated(unsafe) private static var requestCount = 0
    nonisolated(unsafe) private static var userRequestCount = 0
    nonisolated(unsafe) private static var userBody = storytellerUser
    nonisolated(unsafe) private static var statusList = Data("{}".utf8)

    static func prime(_ statuses: [Int], userBody: Data = storytellerUser, statusList: String = "{}") {
        lock.withLock {
            queue = statuses
            requestCount = 0
            userRequestCount = 0
            Self.userBody = userBody
            Self.statusList = Data(statusList.utf8)
        }
    }

    static var requestsMade: Int {
        lock.withLock { requestCount }
    }

    /// How many of those asked who the reader is — the drain's question of
    /// whether Storyteller itself is answering.
    static var userRequestsMade: Int {
        lock.withLock { userRequestCount }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let asksForUser = request.url?.path == Endpoint.user
        let asksForStatuses = request.url?.path == Endpoint.statuses
        let (status, body) = Self.lock.withLock { () -> (Int, Data) in
            Self.requestCount += 1
            if asksForUser { Self.userRequestCount += 1 }
            return (Self.queue.isEmpty ? 200 : Self.queue.removeFirst(),
                    asksForUser ? Self.userBody : asksForStatuses ? Self.statusList : Data("{}".utf8))
        }
        guard status != Self.offline else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A network that answers in the server's place: every request gets the same
/// page and a 200, either there and then or at the end of a redirect.
private final class LoginPageProtocol: URLProtocol {
    static let page = Data("<!DOCTYPE html><html><body>Welcome! Sign in to use the Wi-Fi.</body></html>".utf8)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var paths: [String] = []
    nonisolated(unsafe) private static var redirects = false

    static func reset(redirecting: Bool) {
        lock.withLock {
            paths = []
            redirects = redirecting
        }
    }

    /// Every address asked for, in order, as `host/path`.
    static var asked: [String] { lock.withLock { paths } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let redirecting = Self.lock.withLock { () -> Bool in
            Self.paths.append((url.host() ?? "") + url.path)
            return Self.redirects && url.host() != "wifi.test"
        }
        var response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html"])!
        if redirecting {
            let page = "https://wifi.test/login"
            response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": page])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: page)!), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.page)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Serialized: `StatusQueueProtocol` holds its stub queue in `static` state
/// because `URLProtocol` instances are created by the URL loading system, not
/// by the test, so there is nowhere else to put per-test configuration.
/// Running these concurrently would let one test's responses answer another's
/// requests.
@Suite("Draining the mutation queue against real HTTP responses", .serialized)
struct MutationDrainTests {
    private func makeDrain(
        answeredBy stub: URLProtocol.Type = StatusQueueProtocol.self,
    ) async throws -> (MutationDrain, MutationQueue, URL) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-drain-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = try LibraryStore(serverKey: "http://example.test", directory: directory)
        let queue = try MutationQueue(store: store)

        StatusQueueProtocol.prime([])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [stub]
        let session = URLSession(configuration: configuration)
        let client = APIClient(
            baseURL: URL(string: "https://storyteller.test")!,
            tokens: StubTokenProvider(), session: session)
        return (MutationDrain(queue: queue, client: client), queue, directory)
    }

    /// The regression this exists for. A 401 on the first item used to fall
    /// into the "will never succeed, discard it" branch with no `break`, so the
    /// loop carried on to every item behind it — and since the whole session's
    /// token is what's bad, every one of those also 401ed and was also
    /// discarded. One expired token silently emptied the entire backlog.
    @Test("an expired token stops the drain and keeps every item queued")
    func expiredTokenKeepsEverythingQueued() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.status, bookUUID: "a", payload: Data(#"{"status":"reading"}"#.utf8))
        try await queue.enqueue(.status, bookUUID: "b", payload: Data(#"{"status":"reading"}"#.utf8))
        try await queue.enqueue(.status, bookUUID: "c", payload: Data(#"{"status":"reading"}"#.utf8))
        #expect(try await queue.count == 3)

        StatusQueueProtocol.prime([401, 200, 200])
        let sent = await drain.drain()

        #expect(sent == 0, "nothing should count as sent once the session is bad")
        #expect(try await queue.count == 3, "every item, not just the one that 401ed, must survive")
        // The loop must stop at the first 401 rather than trying the rest.
        #expect(StatusQueueProtocol.requestsMade == 1)
    }

    /// IR-2. A hotel's Wi-Fi or an expired login proxy answers everything with
    /// a page and a 200, and each unsent place was deleted as delivered. More
    /// drains than the abandonment limit, because one offline evening is many.
    @Test("a login page in the server's place takes no writes", arguments: [false, true])
    func aLoginPageTakesNoWrites(redirecting: Bool) async throws {
        let (drain, queue, directory) = try await makeDrain(answeredBy: LoginPageProtocol.self)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await enqueueThree(on: queue)
        try await queue.enqueue(.rating, bookUUID: "a", payload: Data(#"{"rating":null}"#.utf8))

        for _ in 1 ... 12 {
            LoginPageProtocol.reset(redirecting: redirecting)
            #expect(await drain.drain() == 0, "nothing reached the server")
            #expect(LoginPageProtocol.asked.count == 1, "the drain stops at the first, and follows it nowhere")
        }

        let pending = try await queue.pending()
        #expect(pending.count == 4, "every write is still waiting")
        #expect(pending.allSatisfy { $0.attempts == 0 }, "and none is nearer being given up on")

        // The Wi-Fi lets the reader through, and everything goes.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StatusQueueProtocol.self]
        let client = APIClient(
            baseURL: URL(string: "https://storyteller.test")!,
            tokens: StubTokenProvider(), session: URLSession(configuration: configuration))
        StatusQueueProtocol.prime([204])
        #expect(await MutationDrain(queue: queue, client: client).drain() == 4)
        #expect(try await queue.count == 0)
    }

    /// The item-specific case, which must keep working exactly as before: a
    /// refusal that is about *this* write does not stop the others.
    @Test("a refusal specific to one item does not block the rest of the queue")
    func itemSpecificRefusalDoesNotBlockOthers() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.status, bookUUID: "gone", payload: Data(#"{"status":"reading"}"#.utf8))
        try await queue.enqueue(.status, bookUUID: "fine", payload: Data(#"{"status":"reading"}"#.utf8))
        #expect(try await queue.count == 2)

        // 404 (not found) on one item, 200 on the other — order-independent:
        // whichever item hits 404 is dropped, whichever hits 200 is sent, and
        // either way the queue should end up empty.
        StatusQueueProtocol.prime([404, 200])
        let sent = await drain.drain()

        #expect(sent == 1)
        #expect(try await queue.count == 0)
        #expect(StatusQueueProtocol.requestsMade == 2, "both items should have been attempted")
    }

    /// Storyteller 3 answers a book moved to a status deleted since with a 500,
    /// which held every place and rating behind it for eight drains.
    @Test("a status deleted on the website does not hold up what is behind it")
    func aDeletedStatusDoesNotBlock() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await queue.enqueue(.status, bookUUID: "a", payload: Data(#"{"status":"gone"}"#.utf8))
        try await queue.enqueue(.status, bookUUID: "b", payload: Data(#"{"status":"someday"}"#.utf8))

        StatusQueueProtocol.prime(
            [500, 200, 204], statusList: #"[{"uuid":"reading","name":"Reading"},{"uuid":"someday","name":"Someday"}]"#)
        #expect(await drain.drain() == 1)
        #expect(try await queue.count == 0)
    }

    @Test("a server in trouble keeps a change to a status that is still there")
    func aStatusStillThereIsKept() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await queue.enqueue(.status, bookUUID: "a", payload: Data(#"{"status":"someday"}"#.utf8))

        StatusQueueProtocol.prime([500, 200], statusList: #"[{"uuid":"someday","name":"Someday"}]"#)
        #expect(await drain.drain() == 0)
        #expect(try await queue.count == 1)
        // And where the list cannot be had, nothing is known.
        StatusQueueProtocol.prime([500, 500])
        #expect(await drain.drain() == 0)
        #expect(try await queue.count == 1)
    }

    private func enqueueThree(on queue: MutationQueue) async throws {
        for book in ["a", "b", "c"] {
            try await queue.enqueue(.status, bookUUID: book, payload: Data(#"{"status":"reading"}"#.utf8))
        }
    }

    /// The regression this exists for. A 404 or a 403 from in front of
    /// Storyteller — a reverse proxy whose container is stopped, a path prefix
    /// that has changed, an auth proxy — is not Storyteller saying a book is
    /// gone. Every row was taken for its own refusal and deleted, so one drain
    /// emptied the whole offline backlog, and the next refresh put the
    /// server's old statuses and ratings back on screen.
    @Test("a front door refusing everything keeps the backlog", arguments: [404, 403])
    func aFrontDoorRefusingEverythingKeepsTheBacklog(status: Int) async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await enqueueThree(on: queue)

        // Three rows, then the question of who is answering — refused alike.
        StatusQueueProtocol.prime([status, status, status, status])
        let sent = await drain.drain()

        #expect(sent == 0)
        #expect(try await queue.count == 3, "nothing proved these refusals were Storyteller's")
        #expect(StatusQueueProtocol.requestsMade == 4, "every row, then one question about the server")
        #expect(StatusQueueProtocol.userRequestsMade == 1)
    }

    /// The other side of it. When Storyteller itself answers, a refusal is its
    /// verdict on the row, and the row goes as it always did — or one write
    /// for a deleted book would be sent on every drain for ever.
    @Test("refusals are dropped once Storyteller is seen to answer")
    func refusalsDropOnceStorytellerAnswers() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await enqueueThree(on: queue)

        StatusQueueProtocol.prime([404, 403, 404, 200])
        let sent = await drain.drain()

        #expect(sent == 0)
        #expect(try await queue.count == 0, "Storyteller answered, so the refusals were its own")
        #expect(StatusQueueProtocol.userRequestsMade == 1)
    }

    /// A front door that answers everything with a page of its own says 200
    /// and says nothing about a user. Only a body that reads as one is
    /// Storyteller answering.
    @Test("a 200 that is not a user is no proof")
    func aPageInPlaceOfAUserIsNoProof() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await enqueueThree(on: queue)

        StatusQueueProtocol.prime(
            [404, 404, 404, 200], userBody: Data("<html><body>Sign in</body></html>".utf8))
        _ = await drain.drain()

        #expect(try await queue.count == 3)
        #expect(StatusQueueProtocol.userRequestsMade == 1)
    }

    /// A drain that stops on a broken connection learns nothing about who
    /// refused what came before it, and asking would only fail the same way.
    @Test("a broken connection asks nothing and drops nothing")
    func aTransportBreakKeepsRefusalsWithoutAsking() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await enqueueThree(on: queue)

        StatusQueueProtocol.prime([404, StatusQueueProtocol.offline])
        _ = await drain.drain()

        #expect(try await queue.count == 3, "the refused row went with nothing to show who refused it")
        #expect(StatusQueueProtocol.requestsMade == 2, "the drain has to stop at the break")
        #expect(StatusQueueProtocol.userRequestsMade == 0)
    }

    @Test("a genuine transport failure stops the drain but keeps the item for retry")
    func transportFailureStopsAndKeeps() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.status, bookUUID: "a", payload: Data(#"{"status":"reading"}"#.utf8))
        try await queue.enqueue(.status, bookUUID: "b", payload: Data(#"{"status":"reading"}"#.utf8))

        // 500 is retryable, so it falls to the generic `catch`, which records a
        // failure and also breaks — this is the existing behaviour, asserted so
        // a future change to the 401 handling cannot accidentally merge the two.
        StatusQueueProtocol.prime([500, 200])
        let sent = await drain.drain()

        #expect(sent == 0)
        #expect(try await queue.count == 2, "a retryable failure must not discard anything")
        #expect(StatusQueueProtocol.requestsMade == 2, "the first row, and whether its status is still there")
    }

    /// 409 means the server already holds something newer, so ours is obsolete
    /// rather than failed and dropping it is right. Asserted because it is one
    /// of only two branches that throw a write away, and both used to do it in
    /// complete silence — a server refusing every position looked exactly like
    /// a client that never sent one, with nothing in the log either way.
    @Test("a superseded write is dropped, and the rest of the queue still goes")
    func supersededWriteIsDroppedWithoutBlocking() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.status, bookUUID: "stale", payload: Data(#"{"status":"reading"}"#.utf8))
        try await queue.enqueue(.status, bookUUID: "fresh", payload: Data(#"{"status":"reading"}"#.utf8))

        StatusQueueProtocol.prime([409, 200])
        let sent = await drain.drain()

        #expect(sent == 1, "the 409 is not a send")
        #expect(try await queue.count == 0, "an obsolete write must not be kept forever")
        #expect(StatusQueueProtocol.requestsMade == 2, "409 must not stop the drain")
    }

    /// The data-loss regression. `recordFailure` abandons — deletes — a write
    /// at 8 attempts, and every offline drain used to count as one; since each
    /// debounced save triggers a drain, a reader who kept reading through a
    /// tunnel burned the limit in well under a minute, and the queue whose
    /// entire purpose is surviving offline deleted their write in silence. A
    /// request that never reached the server says nothing about the item, so
    /// it must not count — no matter how many times it happens.
    @Test("offline drains never count toward abandoning a write")
    func offlineDrainsNeverAbandon() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.status, bookUUID: "kept", payload: Data(#"{"status":"reading"}"#.utf8))

        // Comfortably past the abandon limit of 8.
        for _ in 1 ... 12 {
            StatusQueueProtocol.prime([StatusQueueProtocol.offline])
            let sent = await drain.drain()
            #expect(sent == 0)
        }

        let pending = try await queue.pending()
        #expect(pending.count == 1, "an unreachable server must never cost a queued write")
        #expect(pending.first?.attempts == 0,
                "a transport failure is no evidence against the item, so it must not even count")
    }

    /// R-06. A reverse proxy whose Storyteller is down — the container
    /// restarting — answers every route with a 502, 503 or 504. That is the
    /// front door saying nothing is behind it, not Storyteller choking on the
    /// payload, and a reader who keeps listening through a two-minute restart
    /// drains far more than eight times: since the queue orders by `updatedAt`
    /// a status or rating is the head of every one of those drains, and it was
    /// deleted on the eighth, for the next refresh to revert on screen.
    @Test(
        "a proxy's 502, 503 or 504, or a Cloudflare 52x, never counts toward abandoning a write",
        arguments: [502, 503, 504, 520, 521, 522, 523, 524, 530])
    func gatewayFailuresNeverAbandon(status: Int) async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.status, bookUUID: "kept", payload: Data(#"{"status":"read"}"#.utf8))

        // Comfortably past the abandon limit of 8, each a drain of its own.
        for _ in 1 ... 12 {
            StatusQueueProtocol.prime([status])
            #expect(await drain.drain() == 0)
        }

        let pending = try await queue.pending()
        #expect(pending.count == 1, "an outage behind a proxy must never cost a queued write")
        #expect(pending.first?.attempts == 0, "a gateway's answer is no evidence against the write")
    }

    /// A 408 or a 425 is the server asking for the same request again later. It
    /// was taken for a refusal of the payload: the write was deleted on the
    /// first answer and the drain went on to the next.
    @Test("a 408 or a 425 keeps the write queued, uncounted", arguments: [408, 425])
    func transientRequestStatusesKeepTheWrite(status: Int) async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await queue.enqueue(.status, bookUUID: "kept", payload: Data(#"{"status":"read"}"#.utf8))

        for _ in 1 ... 12 {
            StatusQueueProtocol.prime([status])
            #expect(await drain.drain() == 0)
        }

        let pending = try await queue.pending()
        #expect(pending.count == 1, "a request the server asked to be repeated was thrown away")
        #expect(pending.first?.attempts == 0)
    }

    @Test("the statuses that say to ask again are retryable, the refusals are not")
    func retryableStatuses() {
        for status in [408, 425, 429, 500, 502, 520, 522, 530] {
            #expect(StorytellerError.server(status: status, message: nil).isRetryable, "\(status)")
        }
        for status in [400, 405, 410, 413, 422] {
            #expect(!StorytellerError.server(status: status, message: nil).isRetryable, "\(status)")
        }
    }

    /// The complement: abandonment still exists for writes the server itself
    /// chokes on — a repeated 5xx counts, see `countsTowardAbandonment` for
    /// the judgement — and throwing one away now leaves a line in the log.
    @Test("a write the server keeps choking on is abandoned at the limit, and logged")
    func poisonedWriteIsAbandonedAndLogged() async throws {
        let (drain, queue, directory) = try await makeDrain()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Unique, so the log assertion below cannot match a line left over
        // from an earlier run: the log store is real and keeps six hours.
        let book = "poisoned-\(UUID().uuidString)"
        try await queue.enqueue(.status, bookUUID: book, payload: Data(#"{"status":"reading"}"#.utf8))

        // Eight separate drains, exactly as real ones arrive — each gets one
        // 500 and stops.
        for attempt in 1 ... 8 {
            StatusQueueProtocol.prime([500])
            _ = await drain.drain()
            if attempt < 8 {
                #expect(try await queue.count == 1,
                        "attempt \(attempt) is short of the limit and must not abandon yet")
            }
        }

        #expect(try await queue.count == 0, "the eighth refusal must abandon the write")
        let logged = IssaLog.export().split(separator: "\n").contains {
            $0.contains("sync mutation abandoned") && $0.contains(book)
        }
        #expect(logged, "a write thrown away by the abandon limit must say so in the log")
    }
}
