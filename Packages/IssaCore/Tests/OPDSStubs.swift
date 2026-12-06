import Foundation
import Synchronization

@testable import IssaCore

/// Catalogs that are not there, for the client's tests.
///
/// A `URLProtocol`, so the client under test is the real one: its session,
/// its per-task delegate, and through them the credential policy. The stub
/// can do what a server does that matters here — challenge for a password
/// and see what comes back, redirect, refuse the connection — and it writes
/// down every request and every answer to a challenge, which is what the
/// tests assert on: not that a feed arrived, but what was sent to get it.
///
/// Each test makes its own `StubNetwork`, whose hosts carry its id, so
/// suites running in parallel never see each other's requests.
final class StubNetwork: Sendable {
    enum Reply: Sendable {
        case respond(status: Int = 200, headers: [String: String] = [:], body: Data = Data())
        /// The connection is refused: no HTTP answer at all.
        case unreachable
        /// Nothing comes back, ever.
        case hang
        case redirect(URL)
        /// Asks for a password, then answers by what comes back: a credential,
        /// or nil when the client declined to send one.
        case challenge(
            method: String = NSURLAuthenticationMethodHTTPBasic,
            then: @Sendable (_ username: String?, _ password: String?) -> Reply)

        static func feed(_ text: String) -> Reply {
            .respond(headers: ["Content-Type": "application/atom+xml"], body: Data(text.utf8))
        }
    }

    enum Event: Equatable, Sendable {
        /// A request reached a server, with this `Authorization` header.
        case request(String, authorization: String?)
        /// A challenge at this address was answered, with this credential.
        case answered(String, username: String?, password: String?)
    }

    typealias Handler = @Sendable (URLRequest) -> Reply

    let id = UUID().uuidString.prefix(8).lowercased()
    private let handler: Handler
    private let log = Mutex<[Event]>([])

    init(_ handler: @escaping Handler) {
        self.handler = handler
        StubProtocol.networks.withLock { $0[id] = WeakNetwork(network: self) }
    }

    deinit { StubProtocol.networks.withLock { $0[id] = nil } }

    /// A host on this network: `library-1a2b3c4d.opds.test`.
    func host(_ label: String = "library") -> String { "\(label)-\(id).opds.test" }

    func url(_ path: String = "/opds", host label: String = "library", scheme: String = "https") -> URL {
        URL(string: "\(scheme)://\(host(label))\(path)")!
    }

    /// A client whose every request comes here, and never the network.
    func client(
        decoder: any OPDSDecoding = StubDecoder(), deadline: Duration = .seconds(10),
        feedLimit: Int = OPDSClient.feedLimit,
    ) -> OPDSClient {
        OPDSClient(
            decoder: decoder, protocolClasses: [StubProtocol.self], requestTimeout: 10,
            deadline: deadline, feedLimit: feedLimit)
    }

    var events: [Event] { log.withLock { $0 } }
    /// The addresses requested, in order.
    var requested: [String] {
        events.compactMap { if case let .request(url, _) = $0 { url } else { nil } }
    }
    /// Every credential a challenge was answered with; nil where the client
    /// declined.
    var credentials: [String?] {
        events.compactMap { event -> String?? in
            guard case let .answered(_, username, password) = event else { return nil }
            return .some(username.map { "\($0):\(password ?? "")" })
        }
    }
    /// Every `Authorization` header a request arrived with.
    var authorizations: [String] {
        events.compactMap { if case let .request(_, header) = $0 { header } else { nil } }
    }

    fileprivate func record(_ event: Event) { log.withLock { $0.append(event) } }
    fileprivate func reply(to request: URLRequest) -> Reply { handler(request) }
}

/// Held weakly, so a test's network goes when the test does.
private struct WeakNetwork: @unchecked Sendable {
    weak var network: StubNetwork?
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
private final class StubChallengeSender: NSObject, URLAuthenticationChallengeSender, @unchecked Sendable {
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

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    static let networks = Mutex<[String: WeakNetwork]>([:])

    private let state = Mutex<(@Sendable (String?, String?) -> StubNetwork.Reply)?>(nil)

    private var challengeSender: StubChallengeSender?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var network: StubNetwork? {
        // `library-1a2b3c4d.opds.test`: the id is between the first hyphen
        // and the first dot.
        guard let host = request.url?.host(), let hyphen = host.firstIndex(of: "-"),
              let dot = host.firstIndex(of: ".")
        else { return nil }
        let id = String(host[host.index(after: hyphen) ..< dot])
        return Self.networks.withLock { $0[id]?.network }
    }

    override func startLoading() {
        guard let network, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        network.record(.request(url.absoluteString, authorization: request.value(forHTTPHeaderField: "Authorization")))
        perform(network.reply(to: request))
    }

    override func stopLoading() {}

    private func perform(_ reply: StubNetwork.Reply, failures: Int = 0) {
        guard let url = request.url else { return }
        switch reply {
        case let .respond(status, headers, body):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
            client?.urlProtocolDidFinishLoading(self)
        case .unreachable:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        case .hang:
            break
        case let .redirect(target):
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        case let .challenge(method, then):
            state.withLock { $0 = then }
            let space = URLProtectionSpace(
                host: url.host() ?? "", port: url.port ?? (url.scheme == "https" ? 443 : 80),
                protocol: url.scheme, realm: "Stub", authenticationMethod: method)
            let me = WeakBox(object: self)
            let sender = StubChallengeSender(
                answer: { me.object?.answered(username: $0?.user, password: $0?.password) },
                refuse: {
                    guard let stub = me.object else { return }
                    stub.client?.urlProtocol(stub, didFailWithError: URLError(.userCancelledAuthentication))
                })
            // Held for as long as the request is: the challenge may not hold it.
            challengeSender = sender
            let challenge = URLAuthenticationChallenge(
                protectionSpace: space, proposedCredential: nil, previousFailureCount: failures,
                failureResponse: nil, error: nil, sender: sender)
            failureCount.withLock { $0 = failures }
            client?.urlProtocol(self, didReceive: challenge)
        }
    }

    private let failureCount = Mutex(0)

    /// A challenge was answered, with a credential or without one.
    private func answered(username: String?, password: String?) {
        guard let url = request.url else { return }
        network?.record(.answered(url.absoluteString, username: username, password: password))
        let then = state.withLock { $0 }
        let failures = failureCount.withLock { $0 }
        // A second challenge on the same request is a refused first answer.
        if let then { perform(then(username, password), failures: failures + 1) }
    }
}

/// A feed in a few lines of text, so the client's tests do not need the real
/// parsers, which live a package above this one.
///
/// ```
/// feed: Maple Street Library
/// next: page2
/// search: /search?q={searchTerms}
/// describe: /opensearch.xml
/// nav: Shelves | /shelves
/// book: Dracula | /books/dracula.epub | application/epub+zip
/// ```
struct StubDecoder: OPDSDecoding {
    func feed(from data: Data, contentType: String?, url: URL) throws -> OPDSFeed {
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let first = lines.first, first.hasPrefix("feed:") else { throw OPDSError.notACatalog }
        var feed = OPDSFeed(title: value(first), kind: .navigation)
        for line in lines.dropFirst() {
            let fields = value(line).split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            func resolved(_ index: Int) -> URL? {
                fields.indices.contains(index) ? URL(string: fields[index], relativeTo: url)?.absoluteURL : nil
            }
            if line.hasPrefix("next:") {
                feed.next = resolved(0)
            } else if line.hasPrefix("search:") {
                feed.search = .template(fields[0], base: url)
            } else if line.hasPrefix("describe:") {
                feed.search = resolved(0).map { .description($0) }
            } else if line.hasPrefix("nav:"), let target = resolved(1) {
                feed.entries.append(OPDSEntry(id: target.absoluteString, title: fields[0], content: .navigation(target)))
            } else if line.hasPrefix("book:"), let target = resolved(1) {
                feed.kind = .acquisition
                let link = OPDSAcquisitionLink(
                    url: target, type: fields.indices.contains(2) ? fields[2] : nil,
                    rel: OPDSAcquisitionLink.acquisition)
                feed.entries.append(OPDSEntry(id: target.absoluteString, title: fields[0], content: .publication([link])))
            }
        }
        return feed
    }

    func searchTemplate(fromDescription data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        return text.hasPrefix("template:") ? value(text) : nil
    }

    private func value(_ line: some StringProtocol) -> String {
        guard let colon = line.firstIndex(of: ":") else { return "" }
        return line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Passwords in memory, for the catalog store's tests.
final class MemorySecrets: TokenPersisting, @unchecked Sendable {
    private let stored = Mutex<[String: String]>([:])
    /// Set to make the next writes fail, as a locked Keychain does.
    let refusesWrites = Mutex(false)

    var all: [String: String] { stored.withLock { $0 } }

    func read(account: String) -> String? { stored.withLock { $0[account] } }

    @discardableResult
    func write(_ token: String, account: String) -> Bool {
        if refusesWrites.withLock({ $0 }) { return false }
        stored.withLock { $0[account] = token }
        return true
    }

    @discardableResult
    func delete(account: String) -> Bool {
        stored.withLock { _ = $0.removeValue(forKey: account) }
        return true
    }
}
