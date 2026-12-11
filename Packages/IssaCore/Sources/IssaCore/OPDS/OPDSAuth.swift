import Foundation

/// What a catalog's 401 asks for, read without sending it anything.
public enum OPDSSignInDemand: Equatable, Sendable {
    /// A username and password, and how they are to be sent.
    ///
    /// - Parameter title: the name the catalog gives itself in its
    ///   Authentication Document, when it sent one. A 401 says nothing else
    ///   about what is behind it.
    case password(scheme: OPDSCatalog.SignInScheme, title: String?)
    /// Something else: OAuth, a bearer token, a library's own card flow.
    case unsupported

    /// The two HTTP schemes `URLSession` answers for itself.
    private static let answerable: Set<String> = ["basic", "digest"]
    /// OPDS Authentication 1.0's name for "a username and password, sent as
    /// HTTP Basic".
    static let basicFlow = "http://opds-spec.org/auth/basic"

    /// Reads a 401.
    ///
    /// A `WWW-Authenticate` challenge for Basic or Digest comes first: that is
    /// a challenge the system can answer, on the server's terms. Failing
    /// that, an OPDS Authentication Document that offers Basic: the header is
    /// then sent unasked, to the catalog's own origin. Anything else cannot
    /// be signed in to from here.
    public static func read(wwwAuthenticate: String?, body: Data) -> OPDSSignInDemand {
        let document = AuthenticationDocument(body)
        let schemes = challengeSchemes(in: wwwAuthenticate ?? "")
        if !schemes.isDisjoint(with: answerable) {
            return .password(scheme: .challenge, title: document?.title)
        }
        if let document, document.flows.contains(basicFlow) {
            return .password(scheme: .basicHeader, title: document.title)
        }
        return .unsupported
    }

    /// The scheme names in a `WWW-Authenticate` value, in lower case.
    ///
    /// One header can carry several challenges, run together with their own
    /// parameters: `Digest realm="a", nonce="b", Basic realm="c"`. A scheme
    /// is the word that begins a comma-separated piece and is not itself a
    /// `name=value`.
    static func challengeSchemes(in header: String) -> Set<String> {
        var found: Set<String> = []
        for piece in header.split(separator: ",") {
            let word = piece.trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            if !word.isEmpty, !word.contains("="), !word.contains("\"") { found.insert(word.lowercased()) }
        }
        return found
    }

    /// As much of an OPDS Authentication Document as decides anything here:
    /// its title, and the flows it offers.
    private struct AuthenticationDocument {
        let title: String?
        let flows: Set<String>

        init?(_ body: Data) {
            // A 401's body is as often a web page; only an object with an
            // `authentication` list is the document.
            guard body.count <= 256 * 1024,
                  let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let offered = object["authentication"] as? [Any]
            else { return nil }
            title = (object["title"] as? String).map { OPDSText.line($0) }.flatMap { $0.isEmpty ? nil : $0 }
            flows = Set(offered.compactMap { ($0 as? [String: Any])?["type"] as? String })
        }
    }
}

/// The username and password the reader has allowed to be sent, and the one
/// origin they may be sent to.
///
/// Made only once the reader has pressed the button that says so: "Sign in
/// and Add Catalog", or, on plain HTTP, the button that names the address
/// and says it is not encrypted. A saved catalog's is made from what that
/// press stored. Nothing in the client sends a credential without one of
/// these in hand, and nothing sends it anywhere but `origin`.
public struct OPDSSignIn: Equatable, Sendable {
    public let origin: OPDSOrigin
    public let username: String
    public let password: String
    public let scheme: OPDSCatalog.SignInScheme

    /// - Parameter origin: the origin the reader pressed the button for.
    public init(
        confirmedFor origin: OPDSOrigin, username: String, password: String,
        scheme: OPDSCatalog.SignInScheme = .challenge,
    ) {
        self.origin = origin
        self.username = username
        self.password = password
        self.scheme = scheme
    }
}

/// Where a catalog's sign-in goes, decided in one place a test can ask.
///
/// Three questions, and every request the client makes passes through them:
/// whether to answer a server's authentication challenge, whether a request
/// carries the Basic header unasked, and what a redirect is followed with.
/// Each answers "nothing" unless the reader has confirmed a sign-in and the
/// address in question is that sign-in's own origin.
public enum OPDSCredentialPolicy {
    /// The part of a challenge the decision turns on.
    public struct Challenge: Equatable, Sendable {
        public var method: String
        public var scheme: String?
        public var host: String
        public var port: Int
        public var isProxy: Bool
        public var previousFailures: Int

        public init(
            method: String, scheme: String?, host: String, port: Int,
            isProxy: Bool = false, previousFailures: Int = 0,
        ) {
            self.method = method
            self.scheme = scheme
            self.host = host
            self.port = port
            self.isProxy = isProxy
            self.previousFailures = previousFailures
        }
    }

    public enum Answer: Equatable, Sendable {
        /// Answer with the reader's username and password.
        case credential(username: String, password: String)
        /// Send nothing: the 401 is the answer the caller gets.
        case nothing
        /// Not a question about a username and password at all (the server's
        /// certificate, say): the system's own handling.
        case systemDefault
    }

    /// Whether a challenge is answered.
    ///
    /// Only an HTTP Basic or Digest challenge, from the server itself and
    /// not a proxy in between, at exactly the confirmed origin, and only the
    /// first time: a second challenge on one request means the first answer
    /// was refused, and repeating it would hammer the account's lock-out.
    public static func answer(_ challenge: Challenge, signIn: OPDSSignIn?) -> Answer {
        guard challenge.method == NSURLAuthenticationMethodHTTPBasic
            || challenge.method == NSURLAuthenticationMethodHTTPDigest
        else {
            // NTLM and Negotiate are the other two that take a password, and
            // neither is ever given one.
            let asksForPassword = challenge.method == NSURLAuthenticationMethodNTLM
                || challenge.method == NSURLAuthenticationMethodNegotiate
                || challenge.method == NSURLAuthenticationMethodDefault
            return asksForPassword ? .nothing : .systemDefault
        }
        guard let signIn, !challenge.isProxy, challenge.previousFailures == 0,
              let scheme = challenge.scheme,
              OPDSOrigin(scheme: scheme, host: challenge.host, port: challenge.port) == signIn.origin
        else { return .nothing }
        return .credential(username: signIn.username, password: signIn.password)
    }

    /// The `Authorization` header a request sets for itself: none, unless the
    /// catalog is one that never challenges (`SignInScheme.basicHeader`) and
    /// the request is to its own origin.
    public static func header(for url: URL, signIn: OPDSSignIn?) -> String? {
        guard let signIn, signIn.scheme == .basicHeader, signIn.origin.contains(url) else { return nil }
        let pair = Data("\(signIn.username):\(signIn.password)".utf8).base64EncodedString()
        return "Basic \(pair)"
    }

    /// The request a redirect is followed with, or nil to stop at the
    /// redirect itself.
    ///
    /// Only to a web address. And whatever `Authorization` the proposed
    /// request carries is replaced by what a fresh request to that address
    /// would carry: nothing for another origin, since a redirect is not the
    /// catalog vouching for where it points.
    public static func redirect(_ proposed: URLRequest, signIn: OPDSSignIn?) -> URLRequest? {
        guard let target = proposed.url, target.isWebLink else { return nil }
        var next = proposed
        next.setValue(header(for: target, signIn: signIn), forHTTPHeaderField: "Authorization")
        return next
    }
}
