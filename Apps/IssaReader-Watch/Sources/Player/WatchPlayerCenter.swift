import Foundation
import IssaCore
import IssaWatchCore
import Observation
import SwiftUI
import WidgetKit

/// The one player the Watch has, wherever in the app the wearer is.
///
/// A book goes on playing when its screen is left, so what plays it cannot
/// belong to that screen. It belongs here: the screen asks for the player of
/// a book and is handed the one already playing it, or a new one in place of
/// whatever was. The Action button's shortcut comes here too, and finds the
/// same player with no screen on at all.
///
/// The rest of the app hands it the four things a player needs (the shelf,
/// the link to the iPhone, the settings, the library) once, at launch.
@MainActor
@Observable
final class WatchPlayerCenter {
    static let shared = WatchPlayerCenter()

    /// The book that is open, playing or not.
    private(set) var player: WatchPlayerModel?
    /// Whether the Watch's listening is reaching the library: the Offline
    /// card's condition.
    let syncStatus = WatchSyncStatus()

    @ObservationIgnored private var ports: WatchPlayerPorts?
    @ObservationIgnored private let clock = WatchListeningClock()
    @ObservationIgnored private let places = WatchPlaceStore()
    @ObservationIgnored private lazy var sound = WatchLiveSound()
    @ObservationIgnored private var reachability: Reachability?

    /// Hands the player what it needs from the rest of the app. Once, when
    /// the app starts: the Action button can ask for a book to be played
    /// before any screen has been drawn.
    func configure(ports: WatchPlayerPorts) {
        self.ports = ports
        guard reachability == nil else { return }
        let reachability = Reachability()
        self.reachability = reachability
        syncStatus.pathChanged(isDown: !reachability.isOnline)
        reachability.onBecameOnline = { [weak self] in
            Task { [weak self] in await self?.catchUp() }
        }
        observePath(of: reachability)
    }

    /// Follows the network path for the Offline card. `Reachability` reports
    /// only the way back online, so the way down is watched for.
    private func observePath(of reachability: Reachability) {
        withObservationTracking {
            syncStatus.pathChanged(isDown: !reachability.isOnline)
        } onChange: { [weak self, weak reachability] in
            Task { @MainActor [weak self, weak reachability] in
                guard let self, let reachability else { return }
                self.observePath(of: reachability)
            }
        }
    }

    /// The player for a book: the one already open on it, or a new one, the
    /// last book stopped and its place saved first.
    func model(for bookID: String, ports: WatchPlayerPorts? = nil) -> WatchPlayerModel? {
        if let ports { configure(ports: ports) }
        if let player, player.bookID == bookID { return player }
        guard let ports = self.ports else { return nil }
        let closing = player.map { previous in Task { await previous.close() } }
        let session = WatchListeningSession(bookID: bookID, dependencies: .init(
            ports: ports, sound: sound, places: places, clock: clock, status: syncStatus))
        let model = WatchPlayerModel(bookID: bookID, session: session, ports: ports, after: closing)
        player = model
        return model
    }

    /// Puts a player made elsewhere in the slot: a fixture's, over stand-ins.
    func adopt(_ model: WatchPlayerModel) {
        player = model
    }

    /// Stops whatever is open and lets go of it: the book was removed from
    /// the Watch, or the wearer signed out and its files went.
    func close(bookID: String? = nil) async {
        guard let player, bookID == nil || player.bookID == bookID else { return }
        self.player = nil
        await player.close()
    }

    /// The Action button's shortcut: plays or pauses, or adds a bookmark,
    /// as the wearer chose in Watch Settings.
    ///
    /// With nothing open it plays the book the Watch was last in, which is
    /// what the button is for: a press with gloves on, and no screen.
    ///
    /// - Returns: whether there was anything to act on.
    @discardableResult
    func performActionButton() async -> Bool {
        guard let ports else { return false }
        let action = await ports.settings.settings().actionButton.value
        if let player {
            await player.refreshSettings()
            switch action {
            case .playPause: await player.playPause()
            case .bookmark: await player.addBookmark(showing: false)
            }
            return true
        }
        guard action == .playPause, let bookID = await ports.shelf.currentBookID(),
              let opened = model(for: bookID)
        else { return false }
        await opened.start(autoplay: true)
        return opened.session.phase == .ready
    }

    /// The book a link from a complication or the Smart Stack card names,
    /// and that it opens paused.
    func route(for url: URL) -> WatchPlayerLink.Route? {
        WatchPlayerLink.route(for: url)
    }

    /// Sends what the Watch saved while it had nobody to send it to. For
    /// the launch, the app coming forward, the network coming back and a
    /// sign-in returning.
    func catchUp() async {
        guard let ports else { return }
        // What the iPhone says it wrote, each time there is a chance to
        // look: it publishes only its newest, and "Picked up from iPhone"
        // may be about the one before.
        _ = await places.rememberPhoneWrites(await ports.link.phoneWrites())
        let unsent = await WatchPositionWriter.catchUp(places: places, sync: ports.sync)
        if await ports.sync.library() != nil { syncStatus.triedToSend(leaving: unsent) }
    }

    /// The app left the screen.
    func appDidLeaveForeground() async {
        await player?.appDidLeaveForeground()
    }

    /// Writes the complications' record for a book nobody is playing: the
    /// shelf's current book after a download, say. A book that is open
    /// writes its own.
    func showOnGlances(bookID: String) async {
        guard player?.bookID != bookID, let ports,
              let details = await ports.shelf.details(for: bookID)
        else { return }
        let place = await places.place(for: bookID)
        let total = place?.totalDuration ?? details.totalDuration ?? 0
        let time = place?.bookTime ?? 0
        let changed = WatchSnapshotWriter().write(
            .init(
                bookID: bookID, title: details.title, author: details.author,
                chapter: place?.chapterTitle, progress: total > 0 ? time / total : 0,
                remaining: total > 0 ? max(total - time, 0) : nil),
            cover: details.cover)
        if changed { WidgetCenter.shared.reloadTimelines(ofKind: CurrentBookSnapshotStore.widgetKind) }
    }

    /// Takes the complications' record away: no book on the Watch is in
    /// progress.
    func clearGlances() {
        WatchSnapshotWriter().clear()
        WidgetCenter.shared.reloadTimelines(ofKind: CurrentBookSnapshotStore.widgetKind)
    }
}
