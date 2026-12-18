import Foundation

/// The one transport every request to a Storyteller server goes through, and
/// the clean-up of what the old one left behind.
///
/// Every request carries the reader's sign-in token as its bearer, and every
/// authenticated answer hands it back in a `Set-Cookie` that refreshes its
/// expiry. Sent through `URLSession.shared`, as every client did until
/// 1.12.1, both were kept on disk outside the Keychain: the requests and
/// their replies (the library, the account, reading positions) in the
/// system's URL cache (`Cache.db` in the app's Caches), and the cookie in its
/// jar (`Library/Cookies`), where a sign-out never reached either. The jar's
/// cookie was also offered back with every later request, and the server
/// prefers a cookie to the bearer, so after a change of account it could
/// speak for the account that had left.
///
/// So the transport keeps nothing: no cache, no cookies and no credentials,
/// in memory or on disk. Authentication is the bearer header `APIClient`
/// attaches to each request, and nothing the server answers depends on a
/// cookie the client sends back; audiobook playback hands its cookie straight
/// to AVFoundation (`AudiobookService.playbackCookies`).
public enum ServerTransport {
    /// The configuration of `shared`, and of a test's own session, which
    /// passes the `URLProtocol` that stands in for the server.
    ///
    /// `.ephemeral` with each store also switched off, the list `OPDSClient`
    /// already uses: ephemeral alone would still keep cookies in memory for
    /// the life of the process, and switching the stores off on a `.default`
    /// configuration would start writing to disk again the day one of these
    /// lines went missing. The timeouts are left at their defaults, which are
    /// `URLSession.shared`'s: sixty seconds without a byte, and no waiting for
    /// a connection. Several waits in the app are written against those.
    public static func configuration(protocolClasses: [AnyClass] = []) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
        return configuration
    }

    /// One session for the life of the process, never invalidated, so every
    /// client shares its connections as they shared `URLSession.shared`'s. A
    /// session per `Session` would leak one per sign-in and lose the pooling
    /// the identity call's retry relies on.
    public static let shared = URLSession(configuration: configuration())

    /// Removes whatever an earlier build left in the system's URL cache and
    /// cookie jar.
    ///
    /// Run at every launch, off the main thread (a first launch after the
    /// upgrade may find a large cache), and at every sign-out or change of
    /// account, where it is synchronous so what follows can rely on it. Every
    /// launch rather than once behind a flag: it costs next to nothing on an
    /// empty cache, and a tester who goes back to an older build and then
    /// forward again would otherwise keep that build's copy.
    ///
    /// Through the stores' own calls, never by path. On Apple TV the Caches
    /// folder that holds `Cache.db` also holds the library, the downloads and
    /// the log (`StorageRoot`). Nothing else in the app uses either store:
    /// covers have a cache of their own, and the browser sign-in keeps its
    /// cookies in Safari's jar, so clearing all of both loses nothing.
    public static func purgeLeftovers() {
        purge(cache: .shared, cookies: .shared)
    }

    /// The purge, on the stores it is given. A seam: a unit test on the Mac
    /// runs as a command-line tool, whose shared stores are not a sandboxed
    /// app's own, so it purges stores of its own instead.
    static func purge(cache: URLCache, cookies: HTTPCookieStorage) {
        cache.removeAllCachedResponses()
        cookies.removeCookies(since: .distantPast)
    }
}
