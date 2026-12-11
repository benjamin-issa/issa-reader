import Foundation

/// Turning what someone typed into a catalog's address.
///
/// The sign-in form's twin (`ServerAddress`), with a catalog's rules rather
/// than Storyteller's: no default port and no API path to trim, and the query
/// is kept, because some servers put the reader's key there.
public enum OPDSAddress {
    /// One address to try.
    public struct Candidate: Equatable, Sendable {
        public let url: URL
        /// Plain HTTP for an address typed without a scheme: tried only when
        /// the `https` candidate before it got no HTTP answer at all.
        public let isFallback: Bool
    }

    /// Every address worth trying, in the order to try them.
    ///
    /// "Typing https:// is not required": a bare address is tried over HTTPS
    /// first, and over plain HTTP only if nothing spoke HTTPS there. An
    /// address with a scheme is taken at its word, so a deliberate `http://`
    /// on a home network is the one thing tried. `opds://`, which some
    /// catalogs print as their address, names no transport and is read as a
    /// bare one.
    public static func candidates(for input: String) -> [Candidate] {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        if text.lowercased().hasPrefix("opds://") { text.removeFirst("opds://".count) }
        if let scheme = typedScheme(text) {
            guard scheme == "http" || scheme == "https", let url = normalize(text) else { return [] }
            return [Candidate(url: url, isFallback: false)]
        }
        var found: [Candidate] = []
        if let secure = normalize("https://" + text) { found.append(Candidate(url: secure, isFallback: false)) }
        if let plain = normalize("http://" + text) { found.append(Candidate(url: plain, isFallback: true)) }
        return found
    }

    /// The scheme an address was typed with, in lower case, or nil for a bare
    /// one. Only what stands before the first `://` and reads as a scheme: a
    /// bare address may carry a whole URL in its query.
    static func typedScheme(_ text: String) -> String? {
        guard let separator = text.range(of: "://") else { return nil }
        let prefix = text[..<separator.lowerBound]
        guard let first = prefix.first, first.isLetter,
              prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
        else { return nil }
        return prefix.lowercased()
    }

    /// One `http` or `https` address, cleaned up: a host is required, the
    /// fragment goes, and so does userinfo. A reader behind a password types
    /// `https://ben:hunter2@books.example.org`, and kept, the whole string
    /// would be stored in the catalog list and drawn on its row. The password
    /// belongs in the form's own field, and from there in the Keychain.
    static func normalize(_ text: String) -> URL? {
        guard var components = URLComponents(string: text), let host = components.host, !host.isEmpty,
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.fragment = nil
        return components.url
    }

    /// Whether what was typed would be spoken to in the clear whatever
    /// answers: the reader wrote `http://` themselves.
    public static func isExplicitCleartext(_ input: String) -> Bool {
        typedScheme(input.trimmingCharacters(in: .whitespacesAndNewlines)) == "http"
    }
}

/// Scheme, host and port: the one place a catalog's sign-in may be sent.
///
/// A feed is free to point its covers and its books at any address it likes,
/// and a server is free to redirect anywhere. Neither is the catalog vouching
/// for that address, so the username and password go to the origin the reader
/// added and nowhere else: the same host over the other scheme, or on another
/// port, is somewhere else.
public struct OPDSOrigin: Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty
        else { return nil }
        self.scheme = scheme
        self.host = host
        port = url.port ?? (scheme == "https" ? 443 : 80)
    }

    public init(scheme: String, host: String, port: Int) {
        self.scheme = scheme.lowercased()
        self.host = host.lowercased()
        self.port = port
    }

    public func contains(_ url: URL) -> Bool { OPDSOrigin(url) == self }

    public var isEncrypted: Bool { scheme == "https" }

    /// "http://192.168.1.10:8080": what the button that sends a password in
    /// the clear names. The port is left off when it is the scheme's own.
    public var address: String {
        let isDefault = port == (scheme == "https" ? 443 : 80)
        let name = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(name)" + (isDefault ? "" : ":\(port)")
    }
}
