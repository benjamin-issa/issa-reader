import Foundation
import IssaCore
import os
import Testing

@testable import IssaReader_iOS

/// A catalog that is not there, for the app's catalog tests: the same idea as
/// the package suite's `StubNetwork`, which this bundle cannot reach.
///
/// A `URLProtocol`, so the library under test talks through its real client;
/// the stub answers by a closure, can challenge for a password, and keeps a
/// record of every request and every answer to a challenge. Each test makes
/// its own, whose hosts carry its id, so suites running side by side never
/// see each other's requests.
final class CatalogStub: Sendable {
    enum Reply: Sendable {
        case respond(status: Int = 200, type: String = "application/atom+xml", body: Data = Data())
        case unreachable
        /// Nothing comes back until the request is cancelled.
        case hang
        /// Asks for a password; the right one gets `granted`, anything else a 401.
        case guarded(username: String, password: String, granted: Data, type: String = "application/atom+xml")
        /// `reply`, once the test opens the gate: a page that arrives when
        /// the test says, and not before.
        indirect case held(CatalogStubGate, Reply)

        static func feed(_ xml: String) -> Reply { .respond(body: Data(xml.utf8)) }
    }

    enum Event: Equatable, Sendable {
        case request(String, authorization: String?)
        case answered(username: String?, password: String?)
    }

    let id = UUID().uuidString.prefix(8).lowercased()
    private let handler: @Sendable (URLRequest) -> Reply
    private let log = OSAllocatedUnfairLock(initialState: [Event]())

    init(_ handler: @escaping @Sendable (URLRequest) -> Reply) {
        self.handler = handler
        CatalogStubProtocol.stubs.withLock { $0[id] = Weak(stub: self) }
    }

    deinit { CatalogStubProtocol.stubs.withLock { $0[id] = nil } }

    var host: String { "library-\(id).opds.test" }

    func url(_ path: String = "/opds", scheme: String = "https") -> URL {
        URL(string: "\(scheme)://\(host)\(path)")!
    }

    var events: [Event] { log.withLock { $0 } }
    var requested: [String] {
        events.compactMap { if case let .request(url, _) = $0 { url } else { nil } }
    }
    /// Every credential a challenge was answered with, `-` where none was.
    var credentials: [String] {
        events.compactMap {
            if case let .answered(username, password) = $0 { username.map { "\($0):\(password ?? "")" } ?? "-" } else { nil }
        }
    }
    var authorizations: [String] {
        events.compactMap { if case let .request(_, header) = $0 { header } else { nil } }
    }

    fileprivate func record(_ event: Event) { log.withLock { $0.append(event) } }
    fileprivate func reply(to request: URLRequest) -> Reply { handler(request) }

    /// A local library whose catalogs talk to this stub and nothing else,
    /// with its own folders under a temporary directory.
    @MainActor
    func library() throws -> (library: LocalLibrary, base: URL) {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-catalogs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let catalogs = CatalogLibrary(
            store: CatalogStore(
                directory: base.appending(path: "Catalogs"), secrets: CatalogLibrary.MemorySecrets()),
            protocolClasses: [CatalogStubProtocol.self],
            scratch: base.appending(path: "Downloads", directoryHint: .isDirectory))
        let library = LocalLibrary(
            root: base.appending(path: "Local", directoryHint: .isDirectory),
            storeDirectory: base.appending(path: "Store", directoryHint: .isDirectory),
            catalogs: catalogs)
        library.addedHold = .milliseconds(10)
        return (library, base)
    }

    /// An acquisition feed of one book, offered as an EPUB at `href`.
    static func oneBook(id: String = "urn:test:alice", title: String = "Alice's Adventures in Wonderland", href: String) -> String {
        """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Shelf</title>
          <entry><id>\(id)</id><title>\(title)</title><author><name>Lewis Carroll</name></author>
            <link rel="http://opds-spec.org/acquisition/open-access" type="application/epub+zip" href="\(href)"/>
          </entry>
        </feed>
        """
    }
}

/// Holds a stub's answer back until the test lets it go.
final class CatalogStubGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    /// Lets the answer go. Again is harmless, so a test can open it in a
    /// `defer` as well, and never leave a loading thread waiting.
    func open() { semaphore.signal() }

    fileprivate func wait() {
        semaphore.wait()
        semaphore.signal()
    }
}

private struct Weak: @unchecked Sendable {
    weak var stub: CatalogStub?
}

/// A protocol instance, handed to a `@Sendable` closure. `URLProtocol` is
/// declared never to be `Sendable`, and a subclass cannot say otherwise; the
/// loading system calls it from one thread at a time all the same.
private struct WeakBox<Object: AnyObject>: @unchecked Sendable {
    weak var object: Object?
}

/// Where a challenge's answer comes back to.
///
/// An object of its own, not the protocol: `URLAuthenticationChallengeSender`
/// is `Sendable`, and `URLProtocol` is declared never to be.
private final class CatalogStubChallengeSender: NSObject, URLAuthenticationChallengeSender, @unchecked Sendable {
    private let answer: @Sendable (URLCredential?) -> Void
    private let refuse: @Sendable () -> Void

    init(answer: @escaping @Sendable (URLCredential?) -> Void, refuse: @escaping @Sendable () -> Void) {
        self.answer = answer
        self.refuse = refuse
    }

    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) { answer(credential) }
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) { answer(nil) }
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) { answer(nil) }
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) { answer(nil) }
    func cancel(_ challenge: URLAuthenticationChallenge) { refuse() }
}

private final class CatalogStubProtocol: URLProtocol, @unchecked Sendable {
    static let stubs = OSAllocatedUnfairLock(initialState: [String: Weak]())

    private let pending = OSAllocatedUnfairLock<CatalogStub.Reply?>(initialState: nil)

    private var challengeSender: CatalogStubChallengeSender?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private var stub: CatalogStub? {
        guard let host = request.url?.host(), let hyphen = host.firstIndex(of: "-"),
              let dot = host.firstIndex(of: ".")
        else { return nil }
        let id = String(host[host.index(after: hyphen) ..< dot])
        return Self.stubs.withLock { $0[id]?.stub }
    }

    override func startLoading() {
        guard let stub, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        stub.record(.request(url.absoluteString, authorization: request.value(forHTTPHeaderField: "Authorization")))
        perform(stub.reply(to: request))
    }

    private func perform(_ reply: CatalogStub.Reply) {
        guard let url = request.url else { return }
        switch reply {
        case let .respond(status, type, body):
            var headers = ["Content-Type": type, "Content-Length": String(body.count)]
            if status == 401 { headers["WWW-Authenticate"] = "Basic realm=\"Stub\"" }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
            client?.urlProtocolDidFinishLoading(self)
        case .unreachable:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        case .hang:
            break
        case let .held(gate, reply):
            let me = WeakBox(object: self)
            DispatchQueue.global().async {
                gate.wait()
                me.object?.perform(reply)
            }
        case .guarded:
            pending.withLock { $0 = reply }
            let space = URLProtectionSpace(
                host: url.host() ?? "", port: url.port ?? (url.scheme == "https" ? 443 : 80),
                protocol: url.scheme, realm: "Stub", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            let me = WeakBox(object: self)
            let sender = CatalogStubChallengeSender(
                answer: { me.object?.answered($0) },
                refuse: {
                    guard let stub = me.object else { return }
                    stub.client?.urlProtocol(stub, didFailWithError: URLError(.userCancelledAuthentication))
                })
            // Held for as long as the request is: the challenge may not hold it.
            challengeSender = sender
            client?.urlProtocol(self, didReceive: URLAuthenticationChallenge(
                protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
                failureResponse: nil, error: nil, sender: sender))
        }
    }

    private func answered(_ credential: URLCredential?) {
        stub?.record(.answered(username: credential?.user, password: credential?.password))
        guard case let .guarded(username, password, granted, type) = pending.withLock({ $0 }) else { return }
        if credential?.user == username, credential?.password == password {
            perform(.respond(type: type, body: granted))
        } else {
            perform(.respond(status: 401, type: "text/plain", body: Data("Sign in.".utf8)))
        }
    }
}
