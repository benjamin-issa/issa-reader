import Foundation

/// Talks to one Storyteller server.
///
/// Deliberately thin: `URLSession` plus typed request building. The auth token
/// is supplied per-request by a `TokenProviding` so that a refresh or a sign-out
/// is never racing a captured value.
public actor APIClient {
    public let baseURL: URL
    private let session: URLSession
    private let tokens: any TokenProviding
    private let decoder: JSONDecoder

    /// - Parameter session: `ServerTransport.shared` in the app, which keeps
    ///   no copy of a request or a reply, and no cookie, anywhere; a test's
    ///   own session in a test.
    public init(
        baseURL: URL,
        tokens: any TokenProviding,
        session: URLSession = ServerTransport.shared,
    ) {
        self.baseURL = baseURL
        self.tokens = tokens
        self.session = session
        decoder = JSONDecoder()
    }

    /// The transport, for a test that asserts which one a client was built on.
    nonisolated var transport: URLSession { session }

    // MARK: - Requests

    public func get<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let (data, _) = try await send(request(path, method: "GET", query: query))
        return try decode(T.self, from: data)
    }

    /// The raw bytes of an asset — a cover — rather than a decoded API answer.
    ///
    /// Two things differ from `get`, both because Storyteller 3.x answers the
    /// cover route with a 307 to `/api/v2/images/{sha256}`:
    ///
    /// - The redirect is followed with the bearer re-attached. URLSession drops
    ///   `Authorization` on every redirect, same origin included (reproduced
    ///   against a plain HTTP server), and the image route refuses a request
    ///   without it. See `RedirectRewrite` for what is and is not re-attached.
    /// - A 401 signs the reader out only when the request was not redirected.
    ///   A 401 on the request this client built is the server's verdict on
    ///   the bearer, as on any JSON route; one at the end of a redirect
    ///   answered URLSession's request, which may not have carried it. See
    ///   `failure(for:)`.
    public func getData(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        let req = request(path, method: "GET", query: query)
        return try await send(req, redirects: .asset).0
    }

    @discardableResult
    public func post<Body: Encodable & Sendable>(
        _ path: String, query: [URLQueryItem] = [], body: Body,
    ) async throws -> Data {
        var req = request(path, method: "POST", query: query)
        req.httpBody = try JSONEncoder().encode(body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(req).0
    }

    @discardableResult
    public func put<Body: Encodable & Sendable>(_ path: String, body: Body) async throws -> Data {
        var req = request(path, method: "PUT")
        req.httpBody = try JSONEncoder().encode(body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(req).0
    }

    @discardableResult
    public func delete(_ path: String) async throws -> Data {
        try await send(request(path, method: "DELETE")).0
    }

    /// Streams a response straight to a file, never holding it in memory.
    ///
    /// `URLSession.download` writes to a temporary file which is deleted as soon
    /// as this returns, so the move happens here rather than at the call site.
    ///
    /// - Returns: the response, for a caller that has to judge what arrived:
    ///   a 2xx says the server answered, not that it answered with the file.
    @discardableResult
    public func download(
        _ path: String, query: [URLQueryItem] = [], to destination: URL,
    ) async throws -> HTTPURLResponse {
        var req = request(path, method: "GET", query: query)
        if let token = await tokens.currentToken() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let location: URL
        let response: URLResponse
        let redirects = RedirectFollower(baseURL: baseURL, mode: .system)
        do {
            (location, response) = try await session.download(for: req, delegate: redirects)
        } catch {
            // The path, never the query: a device-grant poll carries the code.
            IssaLog.failure("download", error, ["path": req.url?.path ?? "?"])
            throw StorytellerError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw StorytellerError.transport("Non-HTTP response")
        }
        // The same mapping `send` uses, rather than a second one written here.
        // The two had drifted: this one had no 403 and no 409 leg, so a reader
        // whose account may not fetch that book was told "The server had a
        // problem (403). It may be restarting" — which is not what happened,
        // and suggests waiting, which will never help.
        if let failure = await failure(
            for: http, data: nil, invalidatingOnUnauthorized: !redirects.wasRedirected)
        {
            throw failure
        }

        // Wrapped, because a `CocoaError` escaping from here is rendered by the
        // generic handler as "Something went wrong." The reasons this fails are
        // ones a reader can act on — a full disk, a folder that cannot be
        // created on a locked device — and `.download` is the case that carries
        // them through.
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            IssaLog.failure("download move", error, ["path": req.url?.path ?? "?"])
            throw StorytellerError.download(error.localizedDescription)
        }
        return http
    }

    /// Returns the raw status without throwing, for capability probing.
    public func probeStatus(_ path: String) async -> Int {
        await probeResponse(path)?.status ?? -1
    }

    /// The status and body, for a probe that has to read what came back.
    ///
    /// Never throws and never invalidates the token: a probe asks whether a
    /// route exists, and no answer to that question — not even a 401 from a
    /// proxy in front of it — says anything about the reader's session.
    ///
    /// - Returns: nil when nothing answered at all, which a caller must keep
    ///   distinct from any status: "no server reached" decides nothing.
    public func probeResponse(_ path: String) async -> (status: Int, data: Data)? {
        var req = request(path, method: "GET")
        if let token = await tokens.currentToken() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse
        else { return nil }
        return (http.statusCode, data)
    }

    // MARK: - Progress documents

    /// Whether this server takes a place as a `ProgressDocument`, once something
    /// it said has settled it.
    private var keepsProgressDocuments: Bool?

    /// Takes in what `/server/public` said, whoever asked.
    ///
    /// The server lists what it can do, and `progress-sync/v3` is its name for
    /// this. Never the version: see `ServerGeneration`.
    ///
    /// - Returns: the answer, or nil when it is none: no reply, a server error,
    ///   or a page from something in front of the server.
    @discardableResult
    func heedPublicProbe(_ probe: (status: Int, data: Data)?) -> Bool? {
        struct Listed: Decodable {
            let id: String
            let capabilities: [String]
        }
        guard let probe else { return nil }
        if probe.status == 404 {
            keepsProgressDocuments = false
        } else if (200 ..< 300).contains(probe.status),
                  let listed = try? JSONDecoder().decode(Listed.self, from: probe.data) {
            keepsProgressDocuments = listed.capabilities.contains("progress-sync/v3")
        } else {
            return nil
        }
        return keepsProgressDocuments
    }

    /// Whether to send a place as a `ProgressDocument`.
    ///
    /// Asked here and not of `Session.capabilities`, because a save does not wait
    /// for those: the queue drains at launch, before they are known, and the
    /// Watch has none. One question for as long as this client lives. Until
    /// there is an answer it is no, and the older route, which every version
    /// has, takes the place.
    public func takesProgressDocuments() async -> Bool {
        if let keepsProgressDocuments { return keepsProgressDocuments }
        return heedPublicProbe(await probeResponse(Endpoint.V3.serverPublic)) ?? false
    }

    /// The route was not there after all: the server was put back to an older
    /// version, and there is no use trying it first every time.
    func lostProgressDocuments() { keepsProgressDocuments = nil }

    // MARK: - Plumbing

    private func request(_ path: String, method: String, query: [URLQueryItem] = []) -> URLRequest {
        var url = baseURL.appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query)
            // Foundation leaves a plus as it is, and a server reads one as a space.
            if var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let written = parts.percentEncodedQuery {
                parts.percentEncodedQuery = written.replacingOccurrences(of: "+", with: "%2B")
                url = parts.url ?? url
            }
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        // The server derives device-verification URLs from Origin when no webUrl
        // is configured. Sending the base URL the user actually typed keeps those
        // URLs reachable; without it the server substitutes its own idea of its
        // address, which inside Docker is a container-private IP.
        req.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    /// Said for a request that ended somewhere other than the server, on a
    /// sign-in page or past a redirect.
    private static let anotherAnswered = "Something other than your server answered."

    /// - Parameter redirects: how a read is redirected: an asset with the
    ///   bearer re-attached, anything else as URLSession would. A write is
    ///   never followed; see `serverTook(status:data:)`.
    private func send(
        _ request: URLRequest, redirects mode: RedirectFollower.Mode = .system,
    ) async throws -> (Data, HTTPURLResponse) {
        var req = request
        if let token = await tokens.currentToken() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let writes = req.httpMethod != "GET"
        let redirects = RedirectFollower(baseURL: baseURL, mode: writes ? .refused : mode)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req, delegate: redirects)
        } catch {
            IssaLog.failure("request", error, ["path": req.url?.path ?? "?"])
            throw StorytellerError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw StorytellerError.transport("Non-HTTP response")
        }

        // Read now that the task has finished, so every hop it took has been
        // counted.
        let redirected = redirects.wasRedirected
        if writes, redirected || !Self.serverTook(status: http.statusCode, data: data) {
            IssaLog.warning("a write was answered by something other than the server", [
                "path": req.url?.path ?? "?", "status": String(http.statusCode),
                "redirected": String(redirected),
            ])
            throw StorytellerError.transport(Self.anotherAnswered)
        }
        // The redirect dropped the sign-in, so this is the answer anyone would
        // get there. Said as what it is, a request that did not reach the
        // reader's account, or it reads as the sign-in having ended.
        if mode == .system, redirected, http.statusCode == 401 {
            IssaLog.warning("a redirected request was refused", ["path": req.url?.path ?? "?"])
            throw StorytellerError.transport(Self.anotherAnswered)
        }
        if let failure = await failure(
            for: http, data: data, invalidatingOnUnauthorized: !redirected)
        {
            throw failure
        }
        return (data, http)
    }

    /// Whether a write's success came from the server, and not from a page in
    /// front of it.
    ///
    /// A hotel's Wi-Fi, or a login proxy whose session has run out, answers
    /// every request with a page of its own and a 200. Read as "saved", that
    /// deleted the reader's unsent place from the queue (IR-2). Storyteller
    /// answers a write with a 204 or with JSON, in every version this client
    /// supports, so anything else is not its answer. It is thrown as
    /// `.transport`, which is what it is: the write did not reach the server.
    /// The queue keeps the row, stops, and does not count it against the row.
    ///
    /// A failure status is left to `failure(for:)`.
    private static func serverTook(status: Int, data: Data) -> Bool {
        guard (200 ..< 300).contains(status), status != 204 else { return true }
        return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil
    }

    /// What a status code means, in one place.
    ///
    /// - Parameter invalidatingOnUnauthorized: whether a 401 proves the token
    ///   dead. It does when it answered the request this client built, one
    ///   that was not redirected. Both of 3.x's asset routes — the cover route and `/api/v2/images` — run their
    ///   auth check before anything else, the cover route before it
    ///   redirects, and answer 401 only for "not authenticated" (a missing
    ///   permission is a 403). So a 401 on an un-redirected asset is the
    ///   server's verdict on the bearer, exactly as on `/api/v2/user`, and
    ///   ignoring it let a dead token go unnoticed for as long as only covers
    ///   were loading: no sign-in prompt, just covers that never came. A 401
    ///   at the end of a redirect is different: it answered a request
    ///   URLSession built, which may have shed the bearer on the way (what
    ///   3.x's cover redirect does to URLSession, and what made loading one
    ///   cover sign 1.2.0's readers out) or gone to another origin, where the
    ///   bearer is never sent. That one is reported and the token left alone.
    ///
    ///   A 401 drops whatever token the store holds when it lands, not the one
    ///   the request carried. Every sign-in goes through `AppModel.connect`,
    ///   which builds a fresh `Session`, and with it a fresh `TokenStore`,
    ///   before a token is adopted — so a late 401 for the previous token
    ///   reaches the previous store, not the new one. Where `connect` returns
    ///   early and leaves the old `Session` in place, the `.expired` re-sign-in
    ///   adopts into it, and a cover built with the old token and answered
    ///   after the new one arrived could drop the new one. That window
    ///   predates covers counting here, and every JSON route has always had
    ///   it; closing it means invalidating only the token a request carried,
    ///   for every route at once.
    /// - Returns: nil for a success, the error to throw otherwise. Invalidating
    ///   the token on a 401 happens here too, which is why this is not `static`:
    ///   a second copy of this mapping that forgot to do that would leave a
    ///   dead token in the keychain looking live. The parameter is required
    ///   rather than defaulted for the same reason — each caller states which
    ///   kind of 401 it is looking at.
    private func failure(
        for http: HTTPURLResponse, data: Data?, invalidatingOnUnauthorized: Bool,
    ) async -> StorytellerError? {
        switch http.statusCode {
        case 200 ..< 300:
            return nil
        case 401:
            if invalidatingOnUnauthorized { await tokens.invalidate() }
            return .notAuthenticated
        case 403:
            return .forbidden
        case 404:
            return .notFound
        case 409:
            return .positionConflict
        default:
            return .server(status: http.statusCode, message: data.flatMap(Self.message(from:)))
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            // The shape the server sent is the thing worth knowing here, and it
            // is exactly what the reader-facing message throws away.
            IssaLog.failure("decode", error,
                            ["type": String(describing: type), "bytes": String(data.count)])
            throw StorytellerError.decoding(String(describing: error))
        }
    }

    private static func message(from data: Data) -> String? {
        struct Envelope: Decodable { let message: String? }
        return try? JSONDecoder().decode(Envelope.self, from: data).message
    }
}

/// Supplies the current bearer token. Implemented by `TokenStore`.
public protocol TokenProviding: Sendable {
    func currentToken() async -> String?
    func invalidate() async
}
