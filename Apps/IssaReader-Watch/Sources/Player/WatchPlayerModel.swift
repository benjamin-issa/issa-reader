import Foundation
import IssaCore
import IssaPlayback
import IssaWatchCore
import MediaPlayer
import Observation
import SwiftUI
import UIKit
import WidgetKit

/// The player as its screens see it: one book's listening session, and what
/// sits round it that only an app can do.
///
/// The session (`WatchListeningSession`) is the listening itself and knows
/// nothing of the system. This is where it meets the system: the Watch's own
/// Now Playing and the headphones' buttons, the sleep timer, the record the
/// complications read, and which of the player's screens is up. It outlives
/// the screen that made it, because a book goes on playing when the wearer
/// leaves the player for the rest of the app.
@MainActor
@Observable
final class WatchPlayerModel {
    enum Page: Hashable {
        case nowPlaying
        case more
    }

    /// A list pushed from the More page.
    enum List: Hashable, Identifiable {
        case speed
        case chapters
        case sleepTimer
        case sound
        case history

        var id: Self { self }
    }

    /// A screen that says what just happened.
    enum Notice: Equatable {
        case bookmark(WatchListeningSession.BookmarkReceipt)
        case handoff(WatchListeningSession.HandoffReceipt)
    }

    let bookID: String
    let session: WatchListeningSession
    var page = Page.nowPlaying
    var list: List?
    private(set) var notice: Notice?
    /// Whether "Play on iPhone" is waiting for the iPhone's answer. The
    /// iPhone answers only once it has tried to play, which from a cold
    /// start can take ten seconds and more.
    private(set) var isHandingOff = false
    private(set) var arrangement = NowPlayingArrangement.controls
    private(set) var cover: Image?
    private(set) var settings = WatchSettings()
    let sleepTimer: SleepTimer
    let volume = VolumeWatcher()
    /// Told when the book has played to its end, once the shelf knows.
    @ObservationIgnored var onFinished: (@MainActor () -> Void)?

    @ObservationIgnored private let ports: WatchPlayerPorts
    @ObservationIgnored private let remote = RemoteCommandCenter()
    @ObservationIgnored private let snapshots: WatchSnapshotWriter
    @ObservationIgnored private let reloadGlances: @MainActor () -> Void
    @ObservationIgnored private var coverData: Data?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    /// The book's opening, once asked for. The model's own task and not the
    /// screen's: a screen left while its book opens cancels its own task,
    /// and an opening cancelled part-way stops short of the book.
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// Set when the player is closed. An opening or a start still under way
    /// finds it at its next step and goes no further: a book closed while it
    /// opened came back, and played under the next one.
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var noticeEpoch = 0
    /// Whether the player has stood back from the system's Now Playing for
    /// the iPhone's audio, and when it takes it back.
    @ObservationIgnored private var standBack = PhoneNowPlayingStandBack()
    /// The book that was open before this one, being closed.
    @ObservationIgnored private let earlier: Task<Void, Never>?

    /// - Parameters:
    ///   - earlier: the closing of the book this one replaces. Waited for
    ///     before this one opens: closing gives the audio back, and that
    ///     must not land on top of this book having just been given it.
    ///   - snapshots: where the complications' record goes. The app's group
    ///     by default; a fixture keeps it in memory.
    ///   - reloadGlances: asks the system to draw the complications again.
    init(
        bookID: String, session: WatchListeningSession, ports: WatchPlayerPorts,
        after earlier: Task<Void, Never>? = nil,
        snapshots: WatchSnapshotWriter = WatchSnapshotWriter(),
        reloadGlances: @escaping @MainActor () -> Void = {
            WidgetCenter.shared.reloadTimelines(ofKind: CurrentBookSnapshotStore.widgetKind)
        },
    ) {
        self.bookID = bookID
        self.session = session
        self.ports = ports
        self.earlier = earlier
        self.snapshots = snapshots
        self.reloadGlances = reloadGlances
        // The timer stops the book and, being the end of listening for the
        // night, gives the audio back. It fades the last seconds first.
        sleepTimer = SleepTimer(
            onExpire: { [weak session] in
                session?.history.sleepTimerEnded()
                session?.coordinator?.player.endSession()
            },
            fade: { [weak session] level in session?.coordinator?.player.volume = level })
        sleepTimer.isPlaying = { [weak session] in session?.isPlaying ?? false }
        sleepTimer.onChosen = { [weak session] in session?.history.sleepTimerSet($0) }
        wire()
    }

    private func wire() {
        session.onChapterEnded = { [weak self] in self?.sleepTimer.chapterDidEnd() }
        session.onChapterChange = { [weak self] in
            self?.publishNowPlaying()
            self?.publishGlance()
        }
        session.onPlayingChange = { [weak self] playing in
            guard let self else { return }
            // Played once, the page is the ordinary one for good. And
            // sounding, the book is the one the buttons are for, however it
            // was started: the sound prompts start it from the session.
            if playing {
                arrangement = .controls
                takeBack()
            }
            publishNowPlaying()
            if !playing { publishGlance() }
        }
        session.onFinished = { [weak self] in
            guard let self else { return }
            // Nothing left to carry on with.
            snapshots.clear()
            reloadGlances()
            onFinished?()
        }
        remote.onAction = { [weak self] action in
            Task { [weak self] in
                await self?.session.perform(action)
                self?.publishNowPlaying()
            }
        }
        remote.onSeek = { [weak self] seconds in
            Task { [weak self] in
                await self?.session.seek(toBookTime: seconds)
                self?.publishNowPlaying()
            }
        }
        remote.onRateChange = { [weak self] rate in
            Task { [weak self] in
                await self?.session.setSpeed(Double(rate))
                self?.publishNowPlaying()
            }
        }
    }

    // MARK: - Opening

    /// Opens the book, and plays it if asked to.
    ///
    /// - Parameter autoplay: false for a player opened from a complication
    ///   or the Smart Stack card. A tap from outside the app never starts
    ///   sound: the page opens with Play as the biggest thing on it.
    func start(autoplay: Bool) async {
        // An opening already under way is waited for: the screen was left
        // while the book opened, and has come back to it.
        await opening?.value
        guard !isClosed else { return }
        // The wearer asked for the Watch's book. Before anything else: the
        // same book, open already, is not opened again, and nothing else
        // would register the buttons it let go of.
        takeBack()
        guard session.phase.opensWhenAskedFor else {
            // The same book asked for again: Resume plays it, a tap on a
            // complication only shows it.
            if autoplay, !session.isPlaying { await session.play() }
            return
        }
        // Opened for the first time, or again: a book that would not open
        // or play is tried afresh when it is asked for again.
        arrangement = autoplay ? .controls : .playFirst
        let opening = Task { [weak self] in
            guard let self else { return }
            await open()
        }
        self.opening = opening
        await opening.value
        guard !isClosed, session.phase == .ready else { return }
        if autoplay { await session.play() }
    }

    /// Opens the book, once the one it replaces has closed.
    private func open() async {
        await earlier?.value
        guard !isClosed else { return }
        settings = await ports.settings.settings()
        guard !isClosed else { return }
        // A book that opened and then would not play still holds its
        // engine, which is let go of, its place kept, before another opens.
        if session.phase == .unplayable { await session.close() }
        guard !isClosed else { return }
        await session.open()
        guard !isClosed, session.phase == .ready else { return }
        if let data = session.details?.cover {
            coverData = data
            if let image = UIImage(data: data) {
                cover = Image(uiImage: image)
                artwork = Self.artwork(from: image)
            }
        }
        remote.activate()
        publishNowPlaying()
        publishGlance()
    }

    /// Reads the settings again: they can change on the iPhone, or on the
    /// Watch's own Settings screen, while the player is open.
    func refreshSettings() async {
        settings = await ports.settings.settings()
        await session.history.follow(settings)
    }

    // MARK: - What the pages show

    var nowPlaying: NowPlayingPresentation.State? { session.state }

    var more: MorePresentation {
        let state = session.state
        return MorePresentation(
            speed: session.speed,
            chapterIndex: state?.chapterIndex ?? 0, chapterCount: state?.chapterCount ?? 0,
            sleepTimer: sleepTimer.mode, sleepRemaining: sleepTimer.remainingText,
            route: session.route)
    }

    var chapters: [ChapterChoice] {
        (session.coordinator?.chapters ?? []).enumerated().map { index, chapter in
            ChapterChoice(id: index, title: chapter.title)
        }
    }

    var doubleTapBookmarks: Bool { settings.doubleTap.value == .bookmark }

    // MARK: - What the buttons do

    func playPause() async {
        takeBack()
        await session.togglePlayPause()
    }

    func skipBack() async {
        takeBack()
        await session.skip(by: -15)
        publishNowPlaying()
    }

    func skipForward() async {
        takeBack()
        await session.skip(by: 30)
        publishNowPlaying()
    }

    func choose(speed: Double) async {
        takeBack()
        await session.setSpeed(speed)
        publishNowPlaying()
        list = nil
    }

    func choose(chapter index: Int) async {
        takeBack()
        list = nil
        page = .nowPlaying
        await session.play(chapter: index)
        publishNowPlaying()
    }

    func choose(sleep mode: SleepTimer.Mode) {
        takeBack()
        if mode == .off { sleepTimer.cancel() } else { sleepTimer.choose(mode) }
        list = nil
    }

    /// Back to a place in the history, at the page that shows it.
    func goBack(to moment: HistoryMoment) async {
        takeBack()
        list = nil
        page = .nowPlaying
        await session.goBack(to: moment.place)
        publishNowPlaying()
    }

    func chooseHeadphones() async {
        takeBack()
        list = nil
        page = .nowPlaying
        await session.chooseHeadphones()
    }

    /// "Add bookmark": makes it, says so, and goes back to the player by
    /// itself.
    func addBookmark(showing: Bool = true) async {
        takeBack()
        guard let receipt = await session.addBookmark(), showing else { return }
        show(.bookmark(receipt))
        let epoch = noticeEpoch
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, self.noticeEpoch == epoch else { return }
            self.dismissNotice()
        }
    }

    /// "Play on iPhone".
    func playOnPhone() async {
        guard !isHandingOff else { return }
        isHandingOff = true
        defer { isHandingOff = false }
        guard let receipt = await session.handOffToPhone() else { return }
        publishGlance()
        apply(standBack.handle(.handedOff(receipt.outcome)))
        show(.handoff(receipt))
    }

    /// "Back to Watch": the player again, at wherever the book was last
    /// heard, which may by now be further on, on the iPhone.
    func backToWatch() async {
        takeBack()
        dismissNotice()
        await session.reconcile()
        publishNowPlaying()
    }

    func dismissNotice() {
        noticeEpoch += 1
        notice = nil
        page = .nowPlaying
    }

    private func show(_ notice: Notice) {
        noticeEpoch += 1
        self.notice = notice
    }

    /// The double tap, and the Action button's shortcut: what the wearer set
    /// each to do.
    func perform(_ action: WatchSettings.ButtonAction) async {
        takeBack()
        switch action {
        case .playPause: await session.togglePlayPause()
        case .bookmark: await addBookmark()
        }
    }

    /// The app is leaving the screen: the place is saved now, since a quiet
    /// Watch app may not be given another moment.
    func appDidLeaveForeground() async {
        await session.saveNow()
        publishGlance()
    }

    /// Stops the book and lets go of it.
    ///
    /// - Parameter savingPlace: false to write nothing of where it stopped,
    ///   anywhere: another reader has signed in.
    func close(savingPlace: Bool = true) async {
        isClosed = true
        sleepTimer.cancel()
        remote.tearDown()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        await session.close(savingPlace: savingPlace)
    }

    // MARK: - The system's Now Playing, and the complications

    /// Now Playing for the iPhone's audio has opened: the player stands back
    /// from the system's, unless its own book is playing
    /// (`PhoneNowPlayingStandBack`).
    func phoneNowPlayingOpened() {
        apply(standBack.handle(.phoneNowPlayingOpened(watchIsPlaying: session.isPlaying)))
    }

    /// The wearer did something in the player, or its book began to sound:
    /// what it stood back from for the iPhone's audio, it takes back.
    private func takeBack() {
        apply(standBack.handle(.watchPlayerUsed))
    }

    private func apply(_ change: PhoneNowPlayingStandBack.Change?) {
        switch change {
        case .standBack:
            remote.tearDown()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        case .takeBack:
            remote.activate()
            publishNowPlaying()
        case nil:
            break
        }
    }

    /// Tells the Watch's own Now Playing what is on, so the headphones'
    /// buttons and the system's screen follow the book. Nothing while the
    /// player stands back for the iPhone's audio: a chapter or a pause
    /// noticed meanwhile would put the Watch's book back over it.
    private func publishNowPlaying() {
        guard !standBack.isStandingBack, let state = session.state, let coordinator = session.coordinator else { return }
        remote.updateNowPlaying(
            title: state.bookTitle,
            author: session.details?.author ?? "",
            chapter: WatchPlayerText.chapterTitle(state.chapterTitle, number: state.chapterIndex + 1),
            elapsed: state.bookTime, duration: state.totalDuration,
            rate: coordinator.player.isPlaying ? coordinator.player.rate : 0,
            artwork: artwork)
    }

    /// Writes the record the complications read, and asks for them to be
    /// drawn again only when they would draw something new.
    private func publishGlance() {
        guard let state = session.state, !session.isFinished else { return }
        let total = state.totalDuration
        let progress = total > 0 ? state.bookTime / total : 0
        let changed = snapshots.write(
            .init(
                bookID: bookID, title: state.bookTitle, author: session.details?.author ?? "",
                chapter: state.chapterTitle, progress: progress,
                remaining: total > 0 ? max(total - state.bookTime, 0) : nil,
                isPlaying: state.isPlaying),
            cover: coverData)
        if changed { reloadGlances() }
    }

    /// Nonisolated on purpose: MediaPlayer asks for the image on a queue of
    /// its own, and a closure formed on the main actor would trap there.
    private nonisolated static func artwork(from image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
