import Foundation
import IssaCore
import IssaPlayback
import MediaPlayer
import Observation
#if canImport(UIKit)
import UIKit
private typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
private typealias PlatformImage = NSImage
#endif

/// Connects whatever is playing to the system's Now Playing surfaces.
///
/// One controller owns the remote-command registrations for the whole app, so
/// the lock screen, headphone buttons, CarPlay transport and a car's
/// steering-wheel controls all resolve through the same CommandMap. It is
/// deliberately not owned by a view: playback outlives the reader screen.
@Observable
@MainActor
public final class NowPlayingController {
    public private(set) var coordinator: (any PlaybackDriving)?
    public private(set) var book: Book?
    /// Owned here rather than by the player sheet: a sleep timer that dies when
    /// the sheet is dismissed is a sleep timer that never once worked, since
    /// the whole point is to put the phone down.
    public private(set) var sleepTimer: SleepTimer?
    /// Told when a sleep timer runs out, after the book has stopped.
    ///
    /// `AppModel` listens so an open book's screen may lock again: a reader
    /// who set a timer has said they want the device to stop, and that is the
    /// one exception to the display staying awake while a book is open.
    public var onSleepTimerExpired: (@MainActor () -> Void)?
    /// The books' sync history, told of every start, pause and move of
    /// whatever is attached. `AppModel` hands its own over.
    @ObservationIgnored weak var history: BookHistory?
    /// What the listener is driving from: the car while one is connected.
    var activeSurface: ControlSurface { remote.activeSurface }
    /// Cover art for the Lock Screen, CarPlay and AirPlay receivers.
    private var artwork: MPMediaItemArtwork?
    private var session: Session?
    /// The cover on disk, for a book from the reader's own files: there is no
    /// server to fetch one from, and the one cut at import is the art.
    private var artworkFile: URL?

    private let remote = RemoteCommandCenter()
    private var settings: PlaybackSettings?
    private var refreshTask: Task<Void, Never>?
    /// Stamps each artwork fetch so one that outlives its book cannot land —
    /// the same guard `CurrentBookPublisher.fetchCover` keeps for the widget.
    private var artworkGeneration = 0

    /// How many times the remote command centre has been re-registered.
    ///
    /// Test-visible, and it is the finding's own unit: `configure` used to be
    /// called once per scene and again per reader window, so a dozen open books
    /// meant fourteen `MPRemoteCommandCenter` teardown-and-re-register cycles on
    /// the next nudge of the skip interval. Counting them is the only way to
    /// assert that is over.
    public private(set) var remoteActivations = 0

    /// Bumped by each `configure` that does real work, so an observation chain
    /// installed by an earlier one stops re-arming itself.
    private var observationGeneration = 0

    public init() {}

    /// Idempotent, which it was not.
    ///
    /// Four scenes call this — three on macOS, one each on iOS and tvOS — and
    /// the macOS reader window calls it again for every book opened. Each call
    /// re-registered the whole command set and installed a fresh
    /// `observeCommandMap()` chain that re-arms itself forever and that nothing
    /// removed, so the chains accumulated for the life of the process.
    public func configure(settings: PlaybackSettings) {
        // Identity, not equality: these scenes are all handed the same
        // `@State`-owned instance, so a second call with it is the same
        // configuration and has nothing to do.
        guard self.settings !== settings else { return }
        self.settings = settings
        remote.commandMap = settings.commandMap
        remote.onAction = { [weak self] action in
            self?.remoteAction(action)
        }
        remote.onSeek = { [weak self] seconds in
            guard let self, let coordinator else { return }
            // iOS reports the drag in the same units as the duration it was
            // given, so this must invert exactly what `publish` sent. Dividing
            // by the whole book while a chapter-scoped bar was on screen lands
            // the listener somewhere else entirely.
            let target = readout(for: coordinator).bookProgress(forSeconds: seconds)
            Task {
                await coordinator.seek(toBookProgress: target)
                self.publish()
            }
        }
        remote.onRateChange = { [weak self] rate in
            // Clamped: this value comes from
            // `MPChangePlaybackRateCommandEvent`, which is the system's to
            // populate, and it went straight into both the player and the
            // persisted setting with no bound of any kind.
            let legal = PlaybackRate.clamped(Double(rate))
            self?.coordinator?.player.rate = Float(legal)
            self?.settings?.playbackRate = legal
        }
        remote.activate()
        remoteActivations += 1
        // Every chain installed before this one stops re-arming when it next
        // fires. Re-pointing at a *different* settings object is the case that
        // needs this — the guard above handles the common one — and without it
        // the old object's chain would go on republishing its values forever.
        observationGeneration &+= 1
        observeCommandMap(generation: observationGeneration)
    }

    /// A command from the lock screen, headphones, the car or a wheel:
    /// performed, and then published, so the system's picture of the book is
    /// the one the command left.
    ///
    /// Internal, and handing back its task, so a test can deliver a command as
    /// the command centre does and wait for it to be done.
    @discardableResult
    func remoteAction(_ action: PlaybackAction) -> Task<Void, Never>? {
        guard let coordinator, let settings else { return nil }
        return Task {
            await coordinator.perform(action, using: settings.commandMap)
            self.publish()
        }
    }

    /// Keeps the system's buttons in step with the reader's choices.
    ///
    /// `syncCommandMap()` existed but had no caller, so changing a binding or
    /// the skip amount in Settings did nothing until the app was relaunched —
    /// and worse, the new interval reached `perform` (which reads the live
    /// settings) but not `preferredIntervals`, so the lock screen said "30" and
    /// jumped by whatever had been typed. One observer here rather than an
    /// `.onChange` in each of the three app targets, none of which had one.
    private func observeCommandMap(generation: Int) {
        guard let settings, generation == observationGeneration else { return }
        withObservationTracking {
            _ = settings.commandMap
            // The scope changes what the Lock Screen's numbers mean, so it has
            // to be republished the moment it is changed rather than at the
            // next five-second tick.
            _ = settings.progressScope
        } onChange: { [weak self] in
            // The callback runs before the value changes, so read it back on
            // the next turn — and re-arm, because tracking is one-shot.
            Task { @MainActor [weak self] in
                guard let self, generation == observationGeneration else { return }
                syncCommandMap()
                publish()
                observeCommandMap(generation: generation)
            }
        }
    }

    /// Called when a book starts playing, and again when it stops.
    ///
    /// Idempotent, on the same terms as `configure(settings:)` above and for a
    /// sharper reason than sparing the work: this rebuilds `SleepTimer` from
    /// scratch every time, and a rebuilt timer is a disarmed one. Re-attaching
    /// the same coordinator for the same book therefore used to be a silent way
    /// of cancelling a sleep timer the listener had set.
    public func attach(
        coordinator: (any PlaybackDriving)?,
        book: Book?,
        session: Session? = nil,
        artworkFile: URL? = nil,
        chapterTitle: @escaping () -> String? = { nil },
    ) {
        // Identity for the engine, uuid for the book: the `Book` value is
        // re-fetched and re-decoded constantly — every position write rebuilds
        // one — while what matters here is that it is the same novel.
        if let coordinator, let book,
           self.coordinator === coordinator, self.book?.uuid == book.uuid {
            return
        }

        // Captured before anything is replaced, because `cancel()` below resets
        // the mode to `.off` and this is the state that has to survive.
        let previousBook = self.book?.uuid
        let armed = sleepTimer.map { (mode: $0.mode, remaining: $0.remaining) }
        // Cancelled, not merely dropped. `SleepTimer.cancel()` is the only
        // caller of `fade(1)`, so replacing the object during the eight-second
        // fade left `player.volume` stuck at whatever level the fade had reached
        // — a book that plays on at a tenth of its volume, with nothing on any
        // screen to say why.
        sleepTimer?.cancel()

        self.coordinator = coordinator
        self.book = book
        self.session = session
        self.artworkFile = artworkFile
        currentChapterTitle = chapterTitle
        refreshTask?.cancel()
        artwork = nil
        // Detaching must also invalidate any fetch still in flight, or its
        // completion would repopulate `artwork` for a book no longer playing.
        artworkGeneration += 1

        guard let coordinator, let book else {
            sleepTimer = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        // The timer pauses playback and fades the last seconds rather than
        // cutting off mid-word — and, being the end of listening for the
        // night, gives the audio route back, so whatever the book interrupted
        // is told it may resume. A pause alone kept the session active with
        // nothing playing.
        let timer = SleepTimer(
            onExpire: { [weak coordinator, weak self] in
                IssaLog.info("sleep timer ran out", [:])
                // First: the pause below is the timer's, and not the
                // listener's.
                if let coordinator { self?.history?.sleepTimerEnded(coordinator, book: book) }
                coordinator?.player.endSession()
                self?.onSleepTimerExpired?()
            },
            fade: { [weak coordinator] level in coordinator?.player.volume = level },
        )
        // A duration timer counts time spent *listening*, not wall-clock time.
        // Without this, pausing to answer the door and coming back twenty
        // minutes later found it had expired against a paused player, faded the
        // volume down and reset its own mode to off — so the moon read "not
        // armed" and the listener pressed play believing it still was.
        timer.isPlaying = { [weak coordinator] in coordinator?.player.isPlaying ?? false }
        sleepTimer = timer
        // "End of chapter" is driven by the audio running off the end of one,
        // not by a clock, so the timer has to be told — and only of that. A
        // readaloud knows when narration crosses a boundary; an audiobook
        // knows when a track ends. Both coordinators keep that signal apart
        // from the one every chapter change fires, because a chapter the
        // listener picked, or a scrub across a boundary, is not a chapter
        // ending: hung off the general signal, the timer stopped the book
        // the moment a chapter was chosen from the list.
        if let readalong = coordinator as? ReadalongCoordinator {
            readalong.onChapterChangeObserved = { [weak timer, weak self] in
                timer?.chapterDidEnd()
                // iOS extrapolates elapsed from the last publish, so a
                // chapter-scoped bar keeps counting past the chapter's end
                // unless the boundary is announced. The audiobook path below
                // already did this; the read-along one did not.
                self?.publish()
            }
        } else if let audiobook = coordinator as? AudiobookCoordinator {
            audiobook.onChapterChangeObserved = { [weak timer] in timer?.chapterDidEnd() }
            audiobook.onChapterChange = { [weak self] _ in self?.publish() }
        }
        // Publish the moment anything changes, rather than waiting up to five
        // seconds for the poll — a lock screen that lags a play tap looks broken.
        coordinator.player.setRateObserver(for: self) { [weak self] _ in self?.publish() }
        if let history {
            coordinator.onBeforeMove = { [weak history, weak coordinator] move in
                guard let coordinator else { return }
                history?.aboutToMove(coordinator, book: book, move)
            }
            // The listener's own choice, and not a timer carried across below.
            timer.onChosen = { [weak history, weak coordinator] mode in
                guard let coordinator else { return }
                history?.sleepTimerSet(coordinator, book: book, mode)
            }
            coordinator.player.setRateObserver(for: history) { [weak history, weak coordinator] rate in
                guard let coordinator else { return }
                history?.rateChanged(coordinator, book: book, isPlaying: rate > 0)
            }
            // A read-along is attached from inside its own first play, which
            // has already been announced.
            if coordinator.player.isPlaying { history.rateChanged(coordinator, book: book, isPlaying: true) }
        }
        // A speed chosen from a bound control — a wheel, headphone or CarPlay
        // button mapped to speed up or down — is the listener's speed, the same
        // as one picked from a menu or the lock screen. It used to change the
        // player and nothing else, so the next book, the next launch and the
        // car-to-reader hand-off all went back to the saved one.
        coordinator.player.onRateChosen = { [weak self] rate in
            self?.settings?.playbackRate = Double(rate)
        }

        // A sleep timer set before the engine changed hands, carried across.
        //
        // The automatic hand-off at the end of a drive replaces the audiobook
        // coordinator with the reader's read-along for the *same book*, and the
        // rebuilt timer silently disarmed whatever the listener had set: `mode`
        // read `.off`, the moon in the player went hollow, and the book read
        // itself aloud all night. The discarded timer could not save it either —
        // its `onExpire` captures the old coordinator weakly, so its expiry
        // paused nothing.
        //
        // Only for the same book. A different novel starting is the listener
        // choosing something else, and inheriting the old book's timer would be
        // a decision nobody made.
        //
        // `.endOfChapter` is stateless, so it transfers as itself. `.duration`
        // transfers as what is *left* rather than what was set: the listener
        // asked for forty-five minutes forty minutes ago, and five is the honest
        // remainder — the clock does not start again because the engine did.
        if let armed, previousBook == book.uuid {
            switch armed.mode {
            case .off:
                break
            case .endOfChapter:
                timer.start(.endOfChapter)
            case let .duration(seconds):
                timer.start(.duration(armed.remaining ?? seconds))
            }
        }

        loadArtwork(for: book)
        // The system reads Now Playing on a pull, but the elapsed time it shows
        // is extrapolated from the last value and rate — so a periodic refresh
        // keeps the scrubber honest without publishing on every tick.
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.publish()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Bindings resolve against the surface the command came from, so the wheel
    /// can mean one thing in the car and another on the sofa.
    ///
    /// Assigning re-registers the commands, because which of them exist depends
    /// on the surface's own bindings — the car's wheel buttons come into being
    /// on connect and go away again on disconnect.
    public func setSurface(_ surface: ControlSurface) {
        remote.activeSurface = surface
    }

    public func syncCommandMap() {
        guard let settings else { return }
        remote.commandMap = settings.commandMap
        // Skip intervals are baked into the system's buttons, so they have to be
        // re-declared when the user changes them.
        remote.activate()
        remoteActivations += 1
    }

    private var currentChapterTitle: () -> String? = { nil }

    /// What the system's bar should show for a coordinator, under the reader's
    /// chosen scope. The same value the in-app player and the mini bar use.
    private func readout(for coordinator: any PlaybackDriving) -> PlaybackProgress {
        PlaybackProgress(
            scope: settings?.progressScope ?? .book,
            bookProgress: coordinator.bookProgress,
            totalDuration: coordinator.totalDuration,
            chapterSpan: coordinator.chapterSpan,
        )
    }

    public func publish() {
        guard let coordinator, let book else { return }
        let progress = readout(for: coordinator)
        let total = progress.spanDuration
        let elapsed = progress.elapsed
        // Never hand iOS a number it cannot hold. It stores a non-finite
        // elapsed as zero and then extrapolates from there at the published
        // rate — which is exactly the lock screen counting 0:01, 0:02 while the
        // listener is four hours into the book. Publishing nothing leaves the
        // last good value in place, which is always closer to the truth.
        guard total.isFinite, total > 0, elapsed.isFinite else { return }

        let rate = coordinator.player.effectiveRate
        lastPublished = (elapsed, rate)
        remote.updateNowPlaying(
            title: book.title,
            author: book.byline,
            // The real chapter, not the book title a second time.
            chapter: currentChapterTitle(),
            elapsed: elapsed,
            duration: total,
            // From the player, not from intent: `isPlaying` stays true through a
            // buffering stall, and telling iOS the rate is 1 while the audio is
            // stopped makes its clock run away from the sound.
            rate: rate,
            artwork: artwork,
        )
    }

    /// What `publish` last handed the system: where the book was, and the rate
    /// it was said to be moving at. The lock screen counts on from the one at
    /// the other, so a pause that left the rate above zero would keep its
    /// clock running over a stopped book. For tests: the system's own copy is
    /// one for the process, and every controller in a test run writes it.
    @ObservationIgnored private(set) var lastPublished: (elapsed: TimeInterval, rate: Float)?

    /// Wraps a cover for the Now Playing centre.
    ///
    /// Nonisolated deliberately: MediaPlayer invokes this request handler on its
    /// own serial queue whenever it rebuilds the info dictionary, so a closure
    /// formed in main-actor context traps the moment the lock screen, CarPlay or
    /// a Bluetooth head unit asks for the artwork. The closure touches nothing
    /// but the image it was handed.
    private nonisolated static func artwork(from image: PlatformImage, size: CGSize) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: size) { _ in image }
    }

    /// Fetches the square audiobook cover for the Lock Screen.
    ///
    /// Storyteller keeps two covers; the square one is the right shape for a
    /// Now Playing tile, where the portrait ebook cover would be letterboxed.
    private func loadArtwork(for book: Book) {
        if let artworkFile {
            loadArtwork(from: artworkFile)
            return
        }
        guard let session else { return }
        artworkGeneration += 1
        let generation = artworkGeneration
        // By the book rather than its uuid, so a 3.x server is asked for the
        // art by content hash instead of through its redirecting uuid route.
        // This runs once per attach, and `attach` ignores the same book again,
        // so a book taken before the first refresh brought its references is
        // never handed over twice. The service decides from the book alone,
        // so such a book is asked for by uuid, which 3.x redirects to the
        // same art.
        Task { [weak self] in
            guard let data = try? await LibraryService(client: session.client)
                .coverData(for: book, shape: .square, pixelWidth: 600),
                let image = PlatformImage(data: data) else { return }
            let size = image.size
            // A slow fetch for a previous book must not overwrite the current
            // one — the lock screen and CarPlay would show this book's title
            // over that book's jacket until the next attach.
            guard let self, self.artworkGeneration == generation else { return }
            self.artwork = Self.artwork(from: image, size: size)
            self.publish()
        }
    }

    /// The cover cut from a local book at import, read off the disk. Never a
    /// request: a book from the reader's files has no server, and its uuid
    /// means nothing to one.
    private func loadArtwork(from file: URL) {
        artworkGeneration += 1
        let generation = artworkGeneration
        Task { [weak self] in
            let data = await Task.detached(priority: .utility) { try? Data(contentsOf: file) }.value
            guard let data, let image = PlatformImage(data: data) else { return }
            let size = image.size
            guard let self, self.artworkGeneration == generation else { return }
            self.artwork = Self.artwork(from: image, size: size)
            self.publish()
        }
    }
}
