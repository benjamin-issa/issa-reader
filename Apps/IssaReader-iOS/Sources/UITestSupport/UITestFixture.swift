#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore

/// Puts the app in front of a stub server for the layout sweep.
///
/// Three things keep this out of a shipping build, and only the first is
/// structural. `project.yml` sets `EXCLUDED_SOURCE_FILE_NAMES` for this
/// directory on Release, so the compiler is never handed these files and no
/// textual condition can leak them. `ISSA_UITEST_FIXTURE` then keeps the
/// fixture out of an ordinary Debug build — note it is defined over exactly
/// the configurations `DEBUG` covers, so on its own it is `#if DEBUG` under
/// another name and was wrongly described here as an independent second gate.
/// And it does nothing unless a launch **argument** asks for it, which only
/// whoever launches the process can set.
///
/// `scripts/release.sh` greps the archived binary for the argument string below
/// and fails the release if it finds it — and proves that grep can fire before
/// trusting it, which it could not for the first two builds it guarded.
enum UITestFixture {
    static let argument = "-IssaUITestFixture"

    /// With the fixture: the sign-in form as a locked-out device sees it, with
    /// the offer to use its saved sign-in over plain HTTP. The stored address
    /// is the fixture's host over `https`, a saved sign-in is filed under its
    /// `http://…:8001` address, and the rescue's two probes are answered here
    /// (`configure`): HTTPS silent, HTTP answering. Nothing is signed in, and
    /// no request reaches the stub, until the button is pressed.
    static let cleartextOfferArgument = "-IssaUITestFixtureCleartextOffer"

    private static var wantsCleartextOffer: Bool {
        ProcessInfo.processInfo.arguments.contains(cleartextOfferArgument)
    }

    /// The `https` address the offer state stores, and the `http` one its
    /// saved sign-in is filed under.
    static var offerStored: String { "https://\(FixtureServer.host)" }
    static var offerSignIn: String { "http://\(FixtureServer.host):8001" }

    /// A scheme-qualified address, deliberately. `AppModel.firstReachable`
    /// probes with an ephemeral session of its own, which the stub cannot
    /// reach — but `ServerAddress.candidates` returns exactly one URL for
    /// anything containing `://`, and `firstReachable` skips the probe
    /// entirely when there is only one candidate.
    static let server = "http://\(FixtureServer.host)"

    /// Returns the pieces `AppModel` needs at birth, or nil when this launch
    /// is an ordinary one. The stub itself is handed over in `configure`.
    static func installIfRequested() -> (tokens: any TokenPersisting, server: String)? {
        guard ProcessInfo.processInfo.arguments.contains(argument) else { return nil }
        // `register(defaults:)`, not `set(_:forKey:)`. `AppModel.init` reads
        // this key, so the fixture does have to supply it — but the
        // registration domain is volatile, so nothing is written to the app's
        // preferences and a later ordinary launch has no trace of the stub. The
        // previous `set` persisted: run the sweep with `--keep-devices`, then
        // launch the app by hand, and it would still be pointed at a host that
        // does not resolve, over cleartext, with ATS permitting it.
        //
        // It also sits below NSArgumentDomain in the lookup order, so
        // `LayoutSweepTests`' `-issa.lastServer ""` still wins where it wants
        // the signed-out screen.
        UserDefaults.standard.register(defaults: ["issa.lastServer": wantsCleartextOffer ? offerStored : server])
        // Something for the Reading tab's Downloaded section to lay out. Without
        // it the sweep only ever measures the empty state, and the rows — a
        // cover, a title, a byline and a right-aligned size — are the part that
        // can overflow a margin.
        FixtureLibrary.plantDownloads()
        return (InMemoryTokens(offer: wantsCleartextOffer), server)
    }

    /// What the model needs that it cannot be handed at birth: the stub, as
    /// the transport of every session `connect` builds, and for the offer
    /// state, the rescue's probes, which go through a session of their own
    /// that the stub cannot reach.
    ///
    /// A transport of the fixture's own, on the app's configuration, rather
    /// than `URLProtocol.registerClass`. The global registry only reaches
    /// `URLSession.shared`, and nothing in the app sends a request to its
    /// server through that any more (`ServerTransport`). A device code is
    /// still asked for on `ServerTransport.shared`, so under the fixture it
    /// finds no server; no UI test asks for one.
    @MainActor
    static func configure(_ app: AppModel) {
        app.sessionTransport = URLSession(
            configuration: ServerTransport.configuration(protocolClasses: [FixtureServer.self]))
        HistoryFixture.plantIfRequested(in: app)
        PlayerFixture.startIfRequested(in: app)
        guard wantsCleartextOffer else { return }
        app.serverProbe = { url in
            url.scheme == "https" ? .noResponse : .answered(status: 404)
        }
    }
}

/// A token store that never touches the keychain.
private final class InMemoryTokens: TokenPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: String] = [:]

    init(offer: Bool = false) {
        // A token, so `restore()` takes the signed-in path rather than the
        // sign-out one. The stub still checks for it on every request.
        stored[UITestFixture.server] = "fixture-token"
        // Where a bare host that answered over HTTP filed its sign-in.
        if offer { stored[UITestFixture.offerSignIn] = "fixture-token" }
    }

    func read(account: String) -> String? { lock.withLock { stored[account] } }
    @discardableResult
    func write(_ token: String, account: String) -> Bool {
        lock.withLock { stored[account] = token }
        return true
    }

    @discardableResult
    func delete(account: String) -> Bool {
        lock.withLock { _ = stored.removeValue(forKey: account) }
        return true
    }
}
#endif
