import Foundation
import Synchronization

/// Reads a catalog's documents into the model.
///
/// The parsers live in IssaEPUB, beside the XML reader they are built on, and
/// that package depends on this one; so the client is handed its decoder
/// rather than reaching for it.
public protocol OPDSDecoding: Sendable {
    /// A feed from a response's body: Atom or OPDS 2.0 JSON, told apart by
    /// the content type and, where that is missing or wrong, by the bytes.
    ///
    /// - Parameter url: the address the document was served from, which its
    ///   relative links are resolved against.
    func feed(from data: Data, contentType: String?, url: URL) throws -> OPDSFeed

    /// The search template an OpenSearch description document offers for
    /// catalog results, as written, or nil when it offers none.
    func searchTemplate(fromDescription data: Data) -> String?
}

/// What a typed address turned out to be.
public struct OPDSProbe: Equatable, Sendable {
    /// Where the catalog answered, after any redirect: the address that is
    /// saved, and whose origin a sign-in is for.
    public let url: URL
    /// The catalog's name for itself, when it gave one: its feed's title, or,
    /// behind a sign-in, its Authentication Document's.
    public let title: String?
    /// How it wants its username and password, or nil when it wants none.
    public let signIn: OPDSCatalog.SignInScheme?

    public init(url: URL, title: String?, signIn: OPDSCatalog.SignInScheme?) {
        self.url = url
        self.title = title
        self.signIn = signIn
    }
}

/// Talks to OPDS catalogs: any number of them, none of them trusted.
///
/// One ephemeral `URLSession` with no cookie store, no credential store and
/// no cache, so nothing from one catalog is ever offered to another and
/// nothing outlives the process. Every request is a `GET` to an `http` or
/// `https` address, and every request's credentials are decided by
/// `OPDSCredentialPolicy` from the `OPDSSignIn` the caller passes: with none,
/// nothing is sent, and a 401 comes back as `OPDSError.signInRequired`.
public final class OPDSClient: Sendable {
    /// The most a feed, or a search description, may weigh.
    public static let feedLimit = 16 * 1024 * 1024
    /// The most a cover may weigh.
    public static let imageLimit = 12 * 1024 * 1024
    /// The largest book fetched: the importer's own limit.
    public static let bookLimit: Int64 = 4 * 1024 * 1024 * 1024

    private let session: URLSession
    private let decoder: any OPDSDecoding
    private let feedLimit: Int
    /// How long one document may take from request to last byte.
    private let deadline: Duration
    /// Search templates already read from their description documents.
    private let templates = Mutex<[URL: SearchTemplate]>([:])

    private struct SearchTemplate: Sendable {
        let template: String
        let base: URL
    }

    /// - Parameters:
    ///   - protocolClasses: stands in for the network, in a test and under
    ///     the UI tests' fixture; empty in the app.
    ///   - requestTimeout: how long a request may go without hearing anything.
    ///   - deadline: how long a feed may take in all.
    ///   - feedLimit: the most a feed may weigh; a test passes a small one.
    public init(
        decoder: any OPDSDecoding,
        protocolClasses: [AnyClass] = [],
        requestTimeout: TimeInterval = 20,
        deadline: Duration = .seconds(60),
        feedLimit: Int = OPDSClient.feedLimit,
    ) {
        self.decoder = decoder
        self.deadline = deadline
        self.feedLimit = feedLimit
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.waitsForConnectivity = false
        if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
        session = URLSession(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    // MARK: - Finding a catalog

    /// Asks a typed address what it is, sending nothing but the question.
    ///
    /// HTTPS first for an address typed bare, and plain HTTP only when
    /// nothing spoke HTTPS there at all. Any HTTPS answer, an error status
    /// included, means HTTPS is there, and it is not given up.
    ///
    /// - Throws: `.unreachable` when nothing answered, `.notACatalog` when
    ///   something did that is not a catalog, `.unsupportedSignIn` when it
    ///   wants a sign-in this app cannot do.
    public func probe(_ typed: String) async throws(OPDSError) -> OPDSProbe {
        let candidates = OPDSAddress.candidates(for: typed)
        guard !candidates.isEmpty else { throw .notACatalog }
        for candidate in candidates {
            do {
                return try await probe(candidate.url)
            } catch .unreachable {
                continue
            } catch {
                throw error
            }
        }
        throw .unreachable
    }

    private func probe(_ url: URL) async throws(OPDSError) -> OPDSProbe {
        let answer = try await get(url, signIn: nil, limit: feedLimit, accept: Self.feedTypes)
        switch answer.status {
        case 200 ..< 300:
            guard let feed = try? decoder.feed(from: answer.data, contentType: answer.contentType, url: answer.url)
            else { throw .notACatalog }
            return OPDSProbe(url: answer.url, title: feed.title.isEmpty ? nil : feed.title, signIn: nil)
        case 401:
            switch answer.demand {
            case let .password(scheme, title): return OPDSProbe(url: answer.url, title: title, signIn: scheme)
            case .unsupported: throw .unsupportedSignIn
            }
        case 500...:
            throw .server(status: answer.status)
        default:
            throw .notACatalog
        }
    }

    // MARK: - Reading it

    /// One page of a catalog.
    ///
    /// - Throws: `.signInRequired` for a 401 that a username and password
    ///   would answer: none was passed, or the ones passed were refused.
    public func feed(at url: URL, signIn: OPDSSignIn?) async throws(OPDSError) -> OPDSFeed {
        let answer = try await get(url, signIn: signIn, limit: feedLimit, accept: Self.feedTypes)
        try check(answer)
        guard let feed = try? decoder.feed(from: answer.data, contentType: answer.contentType, url: answer.url)
        else { throw .notACatalog }
        return feed
    }

    /// A cover's bytes. Sent the catalog's sign-in only when the picture is
    /// on the catalog's own origin; most are not.
    public func image(at url: URL, signIn: OPDSSignIn?) async throws(OPDSError) -> Data {
        let answer = try await get(url, signIn: signIn, limit: Self.imageLimit, accept: "image/*")
        try check(answer)
        return answer.data
    }

    /// The address a search for `query` is sent to.
    ///
    /// A templated link is filled in where it stands. An OpenSearch
    /// description is fetched once, and its template remembered for the life
    /// of the client.
    public func searchURL(
        for link: OPDSSearchLink, query: String, signIn: OPDSSignIn?,
    ) async throws(OPDSError) -> URL {
        let template: String
        let base: URL
        switch link {
        case let .template(written, from):
            (template, base) = (written, from)
        case let .description(url):
            if let known = templates.withLock({ $0[url] }) {
                (template, base) = (known.template, known.base)
            } else {
                let answer = try await get(
                    url, signIn: signIn, limit: 256 * 1024,
                    accept: "application/opensearchdescription+xml, application/xml;q=0.9, */*;q=0.5")
                try check(answer)
                guard let found = decoder.searchTemplate(fromDescription: answer.data) else { throw .notACatalog }
                (template, base) = (found, answer.url)
                templates.withLock { $0[url] = SearchTemplate(template: found, base: answer.url) }
            }
        }
        guard let url = OPDSSearch.url(template: template, base: base, query: query) else { throw .notACatalog }
        return url
    }

    // MARK: - Downloading a book

    /// Fetches a book to a file, and says how far it has got.
    ///
    /// Streamed to disk, never held in memory. What arrives is checked for
    /// being a ZIP at all before it is handed back: a server that answers a
    /// book's link with a sign-in page says 200 as well.
    ///
    /// - Parameters:
    ///   - destination: where the finished file goes. Its folder is created.
    ///   - progress: 0...1 as the bytes arrive, when the server said how many
    ///     to expect. Called on an arbitrary queue.
    /// - Throws: `.cancelled` when the calling task was cancelled.
    public func download(
        _ url: URL, signIn: OPDSSignIn?, to destination: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in },
    ) async throws(OPDSError) {
        guard url.isWebLink else { throw .notABook }
        let policy = TaskPolicy(signIn: signIn, progress: progress, byteLimit: Self.bookLimit)
        let request = Self.request(url, signIn: signIn, accept: "application/epub+zip, */*;q=0.1")
        let location: URL
        let response: URLResponse
        do {
            (location, response) = try await session.download(for: request, delegate: policy)
        } catch {
            if policy.exceededLimit { throw .tooLarge }
            throw Self.transportFailure(error)
        }
        // The system's temporary file is this call's to remove, on every path
        // that does not move it.
        var moved = false
        defer { if !moved { try? FileManager.default.removeItem(at: location) } }
        guard let http = response as? HTTPURLResponse else { throw .notABook }
        switch http.statusCode {
        case 200 ..< 300: break
        case 401: throw .signInRequired
        case 500...: throw .server(status: http.statusCode)
        default: throw .notABook
        }
        guard Self.looksLikeZIP(location) else { throw .notABook }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            moved = true
        } catch {
            IssaLog.failure("keep catalog download", error)
            throw .notABook
        }
    }

    /// Whether a file begins the way every EPUB does: a ZIP's local file
    /// header.
    static func looksLikeZIP(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data([0x50, 0x4B, 0x03, 0x04])
    }

    // MARK: - One request

    private static let feedTypes =
        "application/atom+xml;profile=opds-catalog, application/opds+json;q=0.9, application/atom+xml;q=0.8, */*;q=0.5"

    private struct Answer {
        let status: Int
        /// The address that answered, after any redirect.
        let url: URL
        let contentType: String?
        let wwwAuthenticate: String?
        let data: Data

        var demand: OPDSSignInDemand { .read(wwwAuthenticate: wwwAuthenticate, body: data) }
    }

    /// Maps the statuses every document shares.
    private func check(_ answer: Answer) throws(OPDSError) {
        switch answer.status {
        case 200 ..< 300:
            return
        case 401:
            switch answer.demand {
            case .password: throw .signInRequired
            case .unsupported: throw .unsupportedSignIn
            }
        case 500...:
            throw .server(status: answer.status)
        default:
            throw .notACatalog
        }
    }

    private static func request(_ url: URL, signIn: OPDSSignIn?, accept: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let header = OPDSCredentialPolicy.header(for: url, signIn: signIn) {
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// One `GET`, read into memory up to `limit` and no further.
    private func get(
        _ url: URL, signIn: OPDSSignIn?, limit: Int, accept: String,
    ) async throws(OPDSError) -> Answer {
        guard url.isWebLink else { throw .notACatalog }
        let request = Self.request(url, signIn: signIn, accept: accept)
        let session = session
        let deadline = deadline
        do {
            return try await withThrowingTaskGroup(of: Answer.self) { group in
                group.addTask {
                    let policy = TaskPolicy(signIn: signIn)
                    let (bytes, response) = try await session.bytes(for: request, delegate: policy)
                    guard let http = response as? HTTPURLResponse else { throw OPDSError.notACatalog }
                    if http.expectedContentLength > Int64(limit) { throw OPDSError.tooLarge }
                    var data = Data()
                    if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
                    for try await byte in bytes {
                        data.append(byte)
                        if data.count > limit { throw OPDSError.tooLarge }
                    }
                    return Answer(
                        status: http.statusCode, url: http.url ?? url,
                        contentType: http.value(forHTTPHeaderField: "Content-Type"),
                        wwwAuthenticate: http.value(forHTTPHeaderField: "WWW-Authenticate"),
                        data: data)
                }
                group.addTask {
                    try await Task.sleep(for: deadline)
                    throw OPDSError.unreachable
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw OPDSError.unreachable }
                return first
            }
        } catch let error as OPDSError {
            throw error
        } catch {
            throw Self.transportFailure(error)
        }
    }

    /// A transfer that ended without an HTTP answer: stopped by the caller,
    /// or never got through.
    private static func transportFailure(_ error: any Error) -> OPDSError {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
            return .cancelled
        }
        return .unreachable
    }
}

/// One task's delegate: the credential policy, applied.
///
/// Per task, not per session, so each request carries its own answer to "may
/// this one send a sign-in, and where": a cover fetched for one catalog and a
/// feed fetched for another share the session and nothing else.
private final class TaskPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let signIn: OPDSSignIn?
    private let progress: (@Sendable (Double) -> Void)?
    private let byteLimit: Int64?
    private let lock = NSLock()
    private var observations: [NSKeyValueObservation] = []
    private var overLimit = false

    init(signIn: OPDSSignIn?, progress: (@Sendable (Double) -> Void)? = nil, byteLimit: Int64? = nil) {
        self.signIn = signIn
        self.progress = progress
        self.byteLimit = byteLimit
    }

    /// Whether the transfer was stopped for outgrowing its limit.
    var exceededLimit: Bool { lock.withLock { overLimit } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        let asked = OPDSCredentialPolicy.Challenge(
            method: space.authenticationMethod, scheme: space.protocol, host: space.host, port: space.port,
            isProxy: space.isProxy(), previousFailures: challenge.previousFailureCount)
        switch OPDSCredentialPolicy.answer(asked, signIn: signIn) {
        case let .credential(username, password):
            // `.none`: held for this one answer. Nothing is left in a store
            // for a later request, to this address or any other, to pick up.
            return (.useCredential, URLCredential(user: username, password: password, persistence: .none))
        case .nothing:
            // No credential, and carry on: the 401 itself reaches the caller.
            return (.useCredential, nil)
        case .systemDefault:
            return (.performDefaultHandling, nil)
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
    ) async -> URLRequest? {
        OPDSCredentialPolicy.redirect(request, signIn: signIn)
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard progress != nil || byteLimit != nil else { return }
        let fraction = task.progress.observe(\.fractionCompleted) { [progress] observed, _ in
            // Indeterminate until the server has said how much is coming.
            guard observed.totalUnitCount > 0 else { return }
            progress?(min(max(observed.fractionCompleted, 0), 1))
        }
        let received = task.observe(\.countOfBytesReceived) { [weak self] task, _ in
            guard let self, let byteLimit, task.countOfBytesReceived > byteLimit else { return }
            lock.withLock { overLimit = true }
            task.cancel()
        }
        lock.withLock { observations = [fraction, received] }
    }
}
