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
/// the link to the iPhone, the settings, the library) once, at launch, and
/// tells it when the network comes and goes: there is one watch kept on
/// that, and it is the app's.
@MainActor
@Observable
final class WatchPlayerCenter {
    static let shared = WatchPlayerCenter()

    /// The book that is open, playing or not.
    private(set) var player: WatchPlayerModel?
    #if ISSA_UITEST_FIXTURE
    /// A book a UI test says is sounding, where the fixture's books are too
    /// short to be caught sounding. Set once, before the app is up.
    @ObservationIgnored var standInSounding: String?
    #endif

    /// The open book, and whether it is sounding or about to: what the app
    /// counts as the Watch playing (`ListeningNow`).
    struct SoundingState: Equatable {
        var bookID: String?
        var isSounding = false
        /// A question about the speaker is up, Play is waiting on the
        /// Watch's answer about the audio, or "Play on iPhone" is waiting on
        /// the iPhone's.
        var isBusy = false
    }

    var soundingState: SoundingState {
        #if ISSA_UITEST_FIXTURE
        if let standInSounding { return SoundingState(bookID: standInSounding, isSounding: true) }
        #endif
        guard let player else { return SoundingState() }
        let session = player.session
        return SoundingState(
            bookID: player.bookID, isSounding: session.isPlaying,
            isBusy: session.prompt != nil || session.isStarting || player.isHandingOff)
    }
    /// Whether the Watch's listening is reaching the library: the Offline
    /// card's condition.
    let syncStatus = WatchSyncStatus()

    /// What stands in for the Watch's own audio, its record of places and
    /// its complications where there are none to use: a UI test's fixture,
    /// on a simulator.
    struct StandIns {
        var sound: any WatchSoundEnvironment
        var places: WatchPlaceStore
        var glances: Glances
    }

    /// Where the complications' record is kept, and how they are asked to
    /// draw it again.
    struct Glances {
        var writer: WatchSnapshotWriter
        var reload: @MainActor () -> Void

        /// The app's group, which the widget extension reads, and WidgetKit.
        static var live: Glances {
            Glances(writer: WatchSnapshotWriter()) {
                WidgetCenter.shared.reloadTimelines(ofKind: CurrentBookSnapshotStore.widgetKind)
            }
        }
    }

    @ObservationIgnored private var ports: WatchPlayerPorts?
    @ObservationIgnored private let clock = WatchListeningClock()
    @ObservationIgnored private var places = WatchPlaceStore()
    @ObservationIgnored private var standInSound: (any WatchSoundEnvironment)?
    @ObservationIgnored private lazy var liveSound = WatchLiveSound()
    @ObservationIgnored private var glances = Glances.live

    private var sound: any WatchSoundEnvironment { standInSound ?? liveSound }

    /// Hands the player what it needs from the rest of the app. Once, when
    /// the app starts: the Action button can ask for a book to be played
    /// before any screen has been drawn.
    ///
    /// - Parameter standIns: for a fixture. Nil in the app.
    func configure(ports: WatchPlayerPorts, standIns: StandIns? = nil) {
        self.ports = ports
        guard let standIns else { return }
        standInSound = standIns.sound
        places = standIns.places
        glances = standIns.glances
    }

    /// The network came or went, as the app's one watch of it says.
    ///
    /// The Offline card's first condition, and the moment to send what was
    /// saved while there was nobody to send it to.
    func pathChanged(isOnline: Bool) {
        let wasDown = syncStatus.condition.pathIsDown
        syncStatus.pathChanged(isDown: !isOnline)
        if isOnline, wasDown { Task { await catchUp() } }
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
        let model = WatchPlayerModel(
            bookID: bookID, session: session, ports: ports, after: closing,
            snapshots: glances.writer, reloadGlances: glances.reload)
        player = model
        return model
    }

    /// Puts a player made elsewhere in the slot: a fixture's, over stand-ins.
    func adopt(_ model: WatchPlayerModel) {
        player = model
    }

    /// Stops whatever is open and lets go of it: the book was removed from
    /// the Watch, or the wearer signed out and its files went.
    ///
    /// - Parameter savingPlace: false to write nothing of where it stopped.
    func close(bookID: String? = nil, savingPlace: Bool = true) async {
        guard let player, bookID == nil || player.bookID == bookID else { return }
        self.player = nil
        await player.close(savingPlace: savingPlace)
    }

    /// The Watch's copy of the library is another one now, or gone: the open
    /// book's history follows it.
    func libraryChanged() async {
        await player?.session.libraryChanged()
    }

    /// Lets go of every place the Watch has kept, and of the book that is
    /// open: another reader has signed in, and where the last one left each
    /// book is not theirs to start from or to have written into their
    /// library.
    ///
    /// The open book is let go of with nothing saved: by now the library a
    /// save reaches is the new reader's, and a close that kept the place
    /// wrote the last reader's into it under a fresh stamp.
    func forgetListening() async {
        await close(savingPlace: false)
        await places.removeAll()
        clearGlances()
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
        let changed = glances.writer.write(
            .init(
                bookID: bookID, title: details.title, author: details.author,
                chapter: place?.chapterTitle, progress: total > 0 ? time / total : 0,
                remaining: total > 0 ? max(total - time, 0) : nil),
            cover: details.cover)
        if changed { glances.reload() }
    }

    /// Takes the complications' record away: no book on the Watch is in
    /// progress.
    func clearGlances() {
        glances.writer.clear()
        glances.reload()
    }
}
