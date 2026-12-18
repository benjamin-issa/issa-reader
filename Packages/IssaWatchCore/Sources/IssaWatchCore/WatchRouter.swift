import Foundation
import IssaCore
import Observation

/// Takes the Watch app to what is playing (`WatchListeningRoute`), and
/// remembers what that needs remembering: whether the app is in front,
/// whether the wearer has moved since it came there, the link just opened,
/// the sheets held, and the one route under way.
///
/// Told what happens by the app, and acting on it through `Ports`, so every
/// order in which watchOS can say things is a `swift test` away: the app
/// coming to the front, its delegate's word that the iPhone has started, a
/// complication's link, and what is playing changing.
@MainActor
@Observable
public final class WatchRouter<Route: Equatable> {
    /// What the router reads and does, through the app.
    public struct Ports {
        /// What is playing now.
        public var listening: @MainActor () -> ListeningNow
        /// The stack of screens.
        public var path: @MainActor () -> [Route]
        /// Sets the stack, as the app and not the wearer.
        public var movePath: @MainActor ([Route]) -> Void
        /// What a screen in the stack shows, where it is one of the two.
        public var screen: (Route) -> WatchListeningRoute.Destination?
        /// The screen to push for a destination.
        public var make: (WatchListeningRoute.Destination) -> Route
        /// Whether anything is laid over the screens: a question, a list,
        /// a sheet, or one of the app's own sheets on its way down.
        public var coversOpen: @MainActor () -> Bool
        /// Asks everything laid over the screens to close.
        public var closeCovers: @MainActor () -> Void
        /// The Finished screen and the news, as the app would show them.
        public var sheets: @MainActor () -> (finishedBookID: String?, notice: WatchNotice?)
        /// Now Playing for the iPhone's audio was put on top: the Watch's
        /// own player stands back from the system's (`PhoneNowPlayingStandBack`).
        public var nowPlayingShown: @MainActor () -> Void
        /// A clock that only goes forward, in seconds, for the link's moment.
        public var uptime: @MainActor () -> TimeInterval
        /// Waits a moment before the covers are looked at again.
        public var look: @Sendable () async -> Void

        public init(
            listening: @escaping @MainActor () -> ListeningNow,
            path: @escaping @MainActor () -> [Route],
            movePath: @escaping @MainActor ([Route]) -> Void,
            screen: @escaping (Route) -> WatchListeningRoute.Destination?,
            make: @escaping (WatchListeningRoute.Destination) -> Route,
            coversOpen: @escaping @MainActor () -> Bool,
            closeCovers: @escaping @MainActor () -> Void,
            sheets: @escaping @MainActor () -> (finishedBookID: String?, notice: WatchNotice?),
            nowPlayingShown: @escaping @MainActor () -> Void,
            uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
            look: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .milliseconds(50)) },
        ) {
            self.listening = listening
            self.path = path
            self.movePath = movePath
            self.screen = screen
            self.make = make
            self.coversOpen = coversOpen
            self.closeCovers = closeCovers
            self.sheets = sheets
            self.nowPlayingShown = nowPlayingShown
            self.uptime = uptime
            self.look = look
        }
    }

    /// How long after a link nothing is routed, whichever of the link and
    /// the app's coming to the front arrives first: long enough to cover
    /// both, as watchOS delivers them a moment apart.
    public static var linkLatch: TimeInterval { 2 }
    /// How many times the covers are looked at, a moment apart, before they
    /// are asked again, and then before the stack is changed regardless.
    public static var coverLooks: Int { 20 }

    /// The sheets held under the screen routed to.
    public private(set) var held = WatchHeldSheets()
    /// The app is in front.
    @ObservationIgnored public private(set) var isInFront = false
    /// The wearer has gone to another screen, or opened a question or a
    /// list, since the app came to the front; or opened a link, which counts
    /// until the next time it does.
    @ObservationIgnored public private(set) var wearerHasMoved = false
    @ObservationIgnored private var linkOpenedAt: TimeInterval?
    /// What was playing when last looked at, for a change to be told from.
    @ObservationIgnored private var lastListening: ListeningNow?
    /// Counts the routes asked for: one that finds the number moved on has
    /// been overtaken, by another route, a link, or the app leaving.
    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private var routing: Task<Void, Never>?
    @ObservationIgnored private let ports: Ports

    public init(ports: Ports) {
        self.ports = ports
    }

    /// The route waiting on the covers to close, if one is: for a test to
    /// wait on.
    public var pending: Task<Void, Never>? { routing }

    // MARK: - What happens

    /// The app came to the front.
    ///
    /// Every time, with no grace for a short dip: what is playing is shown.
    /// Except in the moment after a link, which shows the book it names; the
    /// wearer then counts as moved until the next time.
    public func cameToFront() {
        isInFront = true
        if !linkJustOpened { wearerHasMoved = false }
        lastListening = ports.listening()
        route(.activation)
    }

    /// The app left the front, or the wrist went down: a route still waiting
    /// on the covers is dropped.
    public func leftFront() {
        isInFront = false
        overtake()
    }

    /// watchOS said the iPhone has started audio. The app's model has
    /// stamped the time first, so what is playing says so.
    public func phoneStartedAudio() {
        lastListening = ports.listening()
        route(.phoneStartedAudio)
    }

    /// A complication's or the Smart Stack card's link was opened, and the
    /// app has opened the book it names: nothing routes over it now, and a
    /// route under way is dropped.
    public func linkOpened() {
        linkOpenedAt = ports.uptime()
        wearerHasMoved = true
        overtake()
    }

    /// The wearer went somewhere: to another screen, or into a question or
    /// a list.
    public func wearerMoved() {
        wearerHasMoved = true
    }

    /// Something that goes into what is playing changed. Routed if what is
    /// playing did, as `WatchListeningRoute.resolve` says for a change.
    public func listeningMayHaveChanged() {
        let now = ports.listening()
        let before = lastListening
        lastListening = now
        guard let before, before != now, isInFront else { return }
        route(.change(from: before))
    }

    /// The stack of screens changed, whoever changed it.
    public func pathChanged() {
        let path = ports.path()
        held.pathChanged { destination in path.contains { ports.screen($0) == destination } }
    }

    // MARK: - Going

    private var linkJustOpened: Bool {
        guard let linkOpenedAt else { return false }
        return ports.uptime() - linkOpenedAt <= Self.linkLatch
    }

    /// Drops the route under way. Sheets held for a screen it never put in
    /// the stack come back.
    private func overtake() {
        ticket += 1
        routing?.cancel()
        routing = nil
        pathChanged()
    }

    private func route(_ moment: WatchListeningRoute.Moment) {
        guard let destination = WatchListeningRoute.resolve(
            ports.listening(), at: moment, wearerHasMoved: wearerHasMoved, linkJustOpened: linkJustOpened)
        else { return }
        // One route at a time: the newest, whichever said it.
        overtake()
        IssaLog.info("watch going to what is playing", ["to": Self.name(destination), "on": Self.name(moment)])
        let mine = ticket
        let sheets = ports.sheets()
        held.hold(finishedBookID: sheets.finishedBookID, notice: sheets.notice, under: destination)
        guard ports.coversOpen() else {
            go(to: destination)
            return
        }
        // Asked at once; the stack is changed once they have closed.
        ports.closeCovers()
        routing = Task { [weak self] in
            await self?.waitForCovers(thenGoTo: destination, ticket: mine)
        }
    }

    /// Goes once what was laid over the screens has closed: a screen pushed
    /// under a sheet on its way down can be lost. Looked at, a moment apart,
    /// until it says it has; asked once more if it has not; and then the
    /// stack is changed regardless.
    private func waitForCovers(thenGoTo destination: WatchListeningRoute.Destination, ticket mine: Int) async {
        var asked = 1
        var looks = 0
        while ports.coversOpen() {
            if looks == Self.coverLooks {
                guard asked < 2 else { break }
                ports.closeCovers()
                asked += 1
                looks = 0
            }
            await ports.look()
            guard ticket == mine, !Task.isCancelled else { return }
            looks += 1
        }
        guard ticket == mine, !Task.isCancelled else { return }
        if ports.coversOpen() { IssaLog.warning("watch covers still up after asking twice; going regardless") }
        routing = nil
        go(to: destination)
    }

    /// For the log: what kind of screen, and never which book.
    private static func name(_ destination: WatchListeningRoute.Destination) -> String {
        switch destination {
        case .phoneNowPlaying: "phoneNowPlaying"
        case .watchPlayer: "watchPlayer"
        }
    }

    private static func name(_ moment: WatchListeningRoute.Moment) -> String {
        switch moment {
        case .activation: "activation"
        case .phoneStartedAudio: "phoneStartedAudio"
        case .change: "change"
        }
    }

    private func go(to destination: WatchListeningRoute.Destination) {
        if let next = WatchListeningRoute.path(ports.path(), to: destination, screen: ports.screen, make: ports.make) {
            ports.movePath(next)
            pathChanged()
        }
        if destination == .phoneNowPlaying { ports.nowPlayingShown() }
    }
}
