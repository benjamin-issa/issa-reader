import Foundation
import Network
import Synchronization
import Testing

@testable import IssaCore

/// A Storyteller server as the sign-in sees it, on the loopback interface:
/// every answer may be cached for an hour, and every answer sets the sign-in
/// cookie, as Auth.js does when it refreshes a session's expiry.
///
/// A real socket rather than a `URLProtocol`. URLSession reads `Set-Cookie`
/// and writes `Cookie` inside its own HTTP implementation, so a request a
/// stub protocol answers neither fills a jar nor is offered one: a stub
/// would pass the cookie half of these tests on any transport at all.
private final class CookieSettingServer: @unchecked Sendable {
    static let token = "server-cookie-token"
    private static let body = #"{"id":"reader"}"#
    private static let reply = "HTTP/1.1 200 OK\r\n"
        + "Content-Type: application/json\r\n"
        + "Cache-Control: max-age=3600\r\n"
        + "Set-Cookie: st_token=\(token); Path=/; Expires=Fri, 31 Dec 2032 23:59:59 GMT; HttpOnly\r\n"
        + "Content-Length: \(body.utf8.count)\r\n"
        + "Connection: close\r\n\r\n"
        + body

    private let listener: NWListener
    private let received = Mutex<[String]>([])
    private(set) var port: UInt16 = 0

    /// What each request sent, headers and all, in the order they came.
    var requests: [String] { received.withLock { $0 } }

    private init(listener: NWListener) { self.listener = listener }

    static func start() async throws -> CookieSettingServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try CookieSettingServer(listener: NWListener(using: parameters))
        let queue = DispatchQueue(label: "cookie-setting-server")
        server.listener.newConnectionHandler = { [server] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, _ in
                server.received.withLock { $0.append(String(decoding: data ?? Data(), as: UTF8.self)) }
                connection.send(content: Data(Self.reply.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
        server.port = try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce()
            server.listener.stateUpdateHandler = { [listener = server.listener] state in
                let result: Result<UInt16, any Error>? = switch state {
                case .ready: .success(listener.port?.rawValue ?? 0)
                case let .failed(error): .failure(error)
                default: nil
                }
                guard let result, once.claim() else { return }
                continuation.resume(with: result)
            }
            server.listener.start(queue: queue)
        }
        return server
    }

    func stop() { listener.cancel() }

    static func sentCookie(_ request: String) -> Bool {
        request.lowercased().contains("\r\ncookie:")
    }
}

/// A listener reports `.ready` once and may report `.failed` after it; the
/// continuation is resumed by whichever comes first.
private final class ResumeOnce: Sendable {
    private let claimed = Mutex(false)

    func claim() -> Bool {
        claimed.withLock { claimed in
            defer { claimed = true }
            return !claimed
        }
    }
}

private final class NoKeychain: TokenPersisting {
    func read(account: String) -> String? { nil }
    func write(_ token: String, account: String) -> Bool { true }
    func delete(account: String) -> Bool { true }
}

private struct NoTokens: TokenProviding {
    func currentToken() async -> String? { nil }
    func invalidate() async {}
}

@Suite("Requests to the server leave no copy of the sign-in behind")
struct ServerTransportTests {
    private static func host() -> String { "\(UUID().uuidString.lowercased()).transport.test" }

    private static func get(
        _ url: URL, on session: URLSession, cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
    ) async throws -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: cachePolicy)
        request.setValue("Bearer reader-token", forHTTPHeaderField: "Authorization")
        _ = try await session.data(for: request)
        return request
    }

    @Test("the transport has no cache, no cookie jar and no credential store, and ignores any cached reply")
    func configurationStoresNothing() {
        for configuration in [ServerTransport.configuration(), ServerTransport.shared.configuration] {
            #expect(configuration.urlCache == nil)
            #expect(configuration.httpCookieStorage == nil)
            #expect(configuration.httpShouldSetCookies == false)
            #expect(configuration.urlCredentialStorage == nil)
            #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
            // `URLSession.shared`'s own, which several waits are written against.
            #expect(configuration.timeoutIntervalForRequest == 60)
            #expect(configuration.waitsForConnectivity == false)
        }
    }

    /// The shipped fault, end to end, on the app's own session: a reply the
    /// server says may be kept for an hour, setting the sign-in cookie. The
    /// second request still reaches the server and sends no cookie, and
    /// neither the system's cache nor its jar holds anything afterwards.
    @Test("a reply that may be cached and sets the sign-in cookie is not kept anywhere")
    func cacheableReplyIsNotKept() async throws {
        let server = try await CookieSettingServer.start()
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/api/v2/user"))

        let request = try await Self.get(url, on: ServerTransport.shared)
        _ = try await Self.get(url, on: ServerTransport.shared)

        let seen = server.requests
        #expect(seen.count == 2, "the second request was answered from a cache")
        #expect(seen.last.map(CookieSettingServer.sentCookie) == false, "the sign-in cookie was sent back")
        #expect(URLCache.shared.cachedResponse(for: request) == nil)
        #expect(HTTPCookieStorage.shared.cookies(for: url)?.contains { $0.name == "st_token" } != true)
    }

    /// The control for the test above: the same server, on a session that
    /// keeps what it is given, does keep the reply and the cookie, and sends
    /// the cookie back. Without it, a server whose answers no session could
    /// keep would pass the test above on any transport at all.
    @Test("the same reply on a session with a cache and a jar is kept, which is what the transport prevents")
    func keepingSessionKeepsIt() async throws {
        let server = try await CookieSettingServer.start()
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/api/v2/user"))
        let configuration = URLSessionConfiguration.ephemeral
        let cache = try #require(configuration.urlCache)
        let jar = try #require(configuration.httpCookieStorage)
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let request = try await Self.get(url, on: session)
        // Past the cache, so the second request reaches the server.
        _ = try await Self.get(url, on: session, cachePolicy: .reloadIgnoringLocalCacheData)

        #expect(cache.cachedResponse(for: request) != nil)
        #expect(jar.cookies(for: url)?.first { $0.name == "st_token" }?.value == CookieSettingServer.token)
        #expect(server.requests.count == 2)
        #expect(server.requests.last.map(CookieSettingServer.sentCookie) == true)
    }

    /// Every way the app reaches its server, left to its default. A default
    /// still on `URLSession.shared` is the regression most likely to bring
    /// the fault back, and the one that would pass every other test here.
    @Test("a session, an API client and the device-code sign-in all default to the transport")
    @MainActor
    func defaultsAreTheTransport() throws {
        let server = try #require(URL(string: "http://\(Self.host())"))
        #expect(Session(serverURL: server, keychain: NoKeychain()).client.transport === ServerTransport.shared)
        #expect(APIClient(baseURL: server, tokens: NoTokens()).transport === ServerTransport.shared)
        #expect(HTTPDeviceGrantTransport(baseURL: server).session === ServerTransport.shared)
    }

    /// On stores of the test's own: the shared ones of a command-line test
    /// runner on a Mac are not a sandboxed app's. `SignOutStateTests` purges
    /// the app's own, through a sign-out.
    @Test("the purge removes a cached reply and a cookie")
    func purgeRemovesBoth() throws {
        let host = Self.host()
        let url = try #require(URL(string: "http://\(host)/api/v2/books"))
        let request = URLRequest(url: url)
        let configuration = URLSessionConfiguration.ephemeral
        let cache = try #require(configuration.urlCache)
        let jar = try #require(configuration.httpCookieStorage)

        let reply = try #require(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Cache-Control": "max-age=3600"]))
        cache.storeCachedResponse(
            CachedURLResponse(response: reply, data: Data("[]".utf8), userInfo: nil, storagePolicy: .allowedInMemoryOnly),
            for: request)
        let cookie = try #require(HTTPCookie(properties: [
            .name: "st_token", .value: "left-behind", .domain: host, .path: "/",
            .expires: Date().addingTimeInterval(86400),
        ]))
        jar.setCookie(cookie)
        #expect(cache.cachedResponse(for: request) != nil, "the reply has to be there for the purge to mean anything")
        #expect(jar.cookies(for: url)?.isEmpty == false, "the cookie has to be there for the purge to mean anything")

        ServerTransport.purge(cache: cache, cookies: jar)

        #expect(cache.cachedResponse(for: request) == nil)
        #expect(jar.cookies(for: url)?.isEmpty != false)
    }

    @Test("the background download session has no cookie jar, no cache and no credential store, and still finishes a book while locked")
    func backgroundSessionStoresNothing() {
        let identifier = "issa-tests.transport.\(UUID().uuidString)"
        let configuration = DownloadManager.backgroundConfiguration(identifier: identifier)
        #expect(configuration.identifier == identifier)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.sessionSendsLaunchEvents == true)
        #expect(configuration.isDiscretionary == false)
    }
}

/// The app's own sources, read from the checkout: nothing that talks to the
/// server may go back to `URLSession.shared`.
@Suite("No request to the server goes through the system's shared session")
struct ServerTransportSourceTests {
    /// The checkout's root: this file is `Packages/IssaCore/Tests/…`.
    static var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Every target that sends a request to a Storyteller server.
    static let directories = [
        "Packages/IssaCore/Sources",
        "Packages/IssaWatchCore/Sources",
        "Apps/Shared/Sources",
        "Apps/IssaReader-iOS/Sources",
        "Apps/IssaReader-macOS/Sources",
        "Apps/IssaReader-tvOS/Sources",
        "Apps/IssaReader-Watch/Sources",
    ]

    private static let transportConstructors = ["Session(", "APIClient(", "HTTPDeviceGrantTransport("]

    /// Whether a line of code puts a request on the shared session. A
    /// comment may name it; code may not, whether by name, as a default, or
    /// as the fallback of a client the app builds.
    static func usesSharedSession(_ line: Substring) -> Bool {
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("//") || code.hasPrefix("*") || code.hasPrefix("/*") { return false }
        if code.contains("URLSession.shared") || code.contains("URLSession = .shared") { return true }
        if code.range(of: #"\bsession: \.shared\b"#, options: .regularExpression) != nil { return true }
        return code.contains("?? .shared)") && transportConstructors.contains { code.contains($0) }
    }

    @Test("the check fires on each way of reaching the shared session, and not on a comment")
    func checkFires() {
        #expect(Self.usesSharedSession("let (data, _) = try await URLSession.shared.data(for: request)"))
        #expect(Self.usesSharedSession("    session: URLSession = .shared,"))
        #expect(Self.usesSharedSession("APIClient(baseURL: url, tokens: tokens, session: .shared)"))
        #expect(Self.usesSharedSession("let s = Session(serverURL: url, keychain: k, session: transport ?? .shared)"))
        #expect(!Self.usesSharedSession("    /// which is otherwise `URLSession.shared`."))
        #expect(!Self.usesSharedSession("        // URLSession.shared kept the token"))
        #expect(!Self.usesSharedSession("CoverCache.shared.clear()"))
        #expect(!Self.usesSharedSession("let session = Session(serverURL: url, keychain: k, session: transport ?? ServerTransport.shared)"))
    }

    @Test("no source that talks to the server uses URLSession.shared")
    func noSharedSession() throws {
        var offenders: [String] = []
        var scanned = 0
        for directory in Self.directories {
            let base = Self.root.appendingPathComponent(directory)
            let files = try #require(
                FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil),
                "\(directory) is missing")
            var found = 0
            for case let file as URL in files where file.pathExtension == "swift" {
                found += 1
                let text = try String(contentsOf: file, encoding: .utf8)
                for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                    where Self.usesSharedSession(line)
                {
                    let path = file.path.replacingOccurrences(of: Self.root.path + "/", with: "")
                    offenders.append("\(path):\(number + 1)")
                }
            }
            #expect(found > 0, "\(directory) has no Swift sources: the scan would pass on nothing")
            scanned += found
        }
        #expect(scanned > 100)
        #expect(offenders.isEmpty, "requests on the system's shared session: \(offenders)")
    }
}
