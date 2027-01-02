import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import Observation

/// The listening session the whole Watch is in, shared by every book opened
/// in it: the speaker question is asked once a sitting, not once a book.
@MainActor
public final class WatchListeningClock {
    public var session = ListeningSessionClock()

    public init() {}
}

/// One book being listened to on the Watch, with no screen in it.
///
/// It opens a downloaded read-along the way the car does on the iPhone, with
/// no reader anywhere: a track list over the book's own narration chunks,
/// played by `AudiobookCoordinator`. Around that engine it does the four
/// things a Watch needs done and a phone does not. It keeps only a window of
/// chunks unpacked, and has the right one ready before any move. It asks the
/// Watch for the audio before every play, and decides from the answer whether
/// to play, to ask about the speaker, or to say what is missing. It finds
/// where to open the book, between the Watch's own place and the library's.
/// And it saves the place as the book plays.
///
/// The screens read it and call it; nothing here knows what they look like.
@MainActor
@Observable
public final class WatchListeningSession {
    public enum Phase: Equatable, Sendable {
        case closed
        case opening
        /// Open at its place, playing or not.
        case ready
        /// Not on the Watch, or it would not open or play.
        case unplayable
    }

    /// Headphones went away under a playing book.
    public struct Disconnection: Equatable, Sendable {
        /// What they were called, where the Watch said.
        public var name: String?

        public init(name: String?) {
            self.name = name
        }
    }

    /// What a bookmark was made at, for the screen that says so.
    public struct BookmarkReceipt: Equatable, Sendable {
        public var bookTime: TimeInterval
        public var chapterNumber: Int?
    }

    /// What became of "Play on iPhone".
    public struct HandoffReceipt: Equatable, Sendable {
        public var outcome: WatchHandoff.Outcome
        /// The place handed over, in seconds into the book.
        public var bookTime: TimeInterval
    }

    @MainActor
    public struct Dependencies {
        public var ports: WatchPlayerPorts
        public var sound: any WatchSoundEnvironment
        public var places: WatchPlaceStore
        public var clock: WatchListeningClock
        public var status: WatchSyncStatus?
        public var now: @MainActor () -> Date
        /// Waits. A test hands in one that returns when it is told to.
        public var sleep: @Sendable (TimeInterval) async -> Void

        public init(
            ports: WatchPlayerPorts,
            sound: any WatchSoundEnvironment,
            places: WatchPlaceStore = WatchPlaceStore(),
            clock: WatchListeningClock = WatchListeningClock(),
            status: WatchSyncStatus? = nil,
            now: @escaping @MainActor () -> Date = { Date() },
            sleep: @escaping @Sendable (TimeInterval) async -> Void = {
                try? await Task.sleep(for: .seconds($0))
            },
        ) {
            self.ports = ports
            self.sound = sound
            self.places = places
            self.clock = clock
            self.status = status
            self.now = now
            self.sleep = sleep
        }
    }

    public let bookID: String
    public private(set) var phase: Phase = .closed
    public private(set) var details: WatchBookDetails?
    /// The engine, once the book is open.
    public private(set) var coordinator: AudiobookCoordinator?
    /// Where the sound is going, while a book plays.
    public private(set) var badge: SoundBadge?
    /// A screen to show in place of playing.
    public private(set) var prompt: SoundPrompt?
    /// Set when headphones went away under the book, until the next play.
    public private(set) var disconnection: Disconnection?
    /// Set when the book opened at another device's place, for a few seconds.
    public private(set) var pickedUp: ResumeDecision.PickedUp?
    /// The book played to its end.
    public private(set) var isFinished = false
    /// A press of Play is waiting on the Watch's answer about the audio.
    public private(set) var isStarting = false
    /// The speed the book plays at.
    public private(set) var speed: Double = 1

    /// Called when the chapter being played changes, however it changed.
    @ObservationIgnored public var onChapterChange: (@MainActor () -> Void)?
    /// Called when a chapter ran out under the wearer, and only then: what a
    /// sleep timer set to "end of chapter" waits for.
    @ObservationIgnored public var onChapterEnded: (@MainActor () -> Void)?
    /// Called when the book starts or stops sounding.
    @ObservationIgnored public var onPlayingChange: (@MainActor (Bool) -> Void)?
    /// Called once the book has played to its end and the shelf has been told.
    @ObservationIgnored public var onFinished: (@MainActor () -> Void)?

    /// Where the wearer has been in this book, and the way back.
    @ObservationIgnored public private(set) lazy var history = WatchBookHistory(bookID: bookID, now: now) {
        [weak self] in self?.historyPlace()
    }

    @ObservationIgnored private let ports: WatchPlayerPorts
    @ObservationIgnored private let sound: any WatchSoundEnvironment
    @ObservationIgnored private let places: WatchPlaceStore
    @ObservationIgnored private let clock: WatchListeningClock
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async -> Void
    @ObservationIgnored private let writer: WatchPositionWriter

    @ObservationIgnored private var readaloud: WatchReadaloud?
    @ObservationIgnored private var window: ChunkWindowStore?
    /// The chunk the window was last brought round.
    @ObservationIgnored private var windowCentre: Int?
    /// Whether the shelf has been told this book is in the player, and not
    /// yet that it has left it.
    @ObservationIgnored private var shelfHoldsBook = false
    /// How many slides of the window have been asked for: each one's number,
    /// by which the store tells the newest from one it has overtaken.
    @ObservationIgnored private var slidesAsked: UInt64 = 0
    @ObservationIgnored private var writing: Task<Void, Never>?
    /// How far through the book the last save was made, or -1 for none.
    @ObservationIgnored private var lastSavedProgress: Double = -1
    /// The headphones the book was last heard through.
    @ObservationIgnored private var lastHeadphones: String?
    /// Counts the bars and notices shown, so a timer started for one does
    /// not take down the next.
    @ObservationIgnored private var badgeEpoch = 0
    @ObservationIgnored private var pickedUpEpoch = 0
    /// How many times the audio has been given back, for tests: giving it
    /// back does nothing a Mac can see.
    @ObservationIgnored private(set) var audioReleases = 0
    /// The save a stop began, while it is out.
    @ObservationIgnored private var stopSave: Task<Void, Never>?
    /// How many times the book has been closed. An opening or a press of
    /// Play notes it as it begins and looks again after every wait: one
    /// that finds it changed was overtaken by a close, and goes no further.
    /// Without it a book closed while it opened came back, ready, in the
    /// player, and with autoplay sounding under the next book.
    @ObservationIgnored private var closings = 0
    /// When the last try for the audio ended, the wearer's or the app's own.
    @ObservationIgnored private var lastTryEnded: Date?
    /// A try the app is making by itself, while it is under way.
    @ObservationIgnored private var tryingByItself: Task<Void, Never>?
    /// The tries the screen up may still make by itself. Filled again by a
    /// press, and by nothing else.
    @ObservationIgnored private var automaticTriesLeft = WatchTimings.automaticTries
    /// A change of outputs or a return to the app that came too soon after
    /// a try, or while one was under way: tried once the gap has passed.
    @ObservationIgnored private var heldTrigger: SoundDirector.Trigger?
    /// The wait for that gap to pass, while one is under way.
    @ObservationIgnored private var gapWait: Task<Void, Never>?
    /// A press that came while the app was trying by itself, to be made
    /// once that try has ended.
    @ObservationIgnored private var pressIsHeld = false
    /// The headphones the wearer asked to change away from, which no try
    /// made by itself plays through while the screen that sent them to
    /// Control Centre is up.
    @ObservationIgnored private var ignoredHeadphones: String?
    /// The look at the outputs a try is waiting for, and how to end the
    /// wait early when they change.
    @ObservationIgnored private var routeLook: (number: Int, wake: CheckedContinuation<Void, Never>)?
    @ObservationIgnored private var routeLooksTaken = 0

    /// How far a stopped book has to have moved since its last save, in
    /// seconds of the book, to be saved again: more than one tick of the
    /// engine's clock, which can still arrive after the stop.
    private static let stoppedPlaceMoves: TimeInterval = 2

    public init(bookID: String, dependencies: Dependencies) {
        self.bookID = bookID
        ports = dependencies.ports
        sound = dependencies.sound
        places = dependencies.places
        clock = dependencies.clock
        now = dependencies.now
        sleep = dependencies.sleep
        let clockNow = dependencies.now
        writer = WatchPositionWriter(
            bookID: bookID, places: dependencies.places, ports: dependencies.ports,
            status: dependencies.status,
            now: { (clockNow().timeIntervalSince1970 * 1000).rounded() })
    }

    // MARK: - What the screens read

    public var isPlaying: Bool { coordinator?.player.isPlaying ?? false }

    /// Where the book is, for the Now Playing page. Nil until it is open.
    public var state: NowPlayingPresentation.State? {
        guard let coordinator else { return nil }
        let span = coordinator.chapterSpan
        return NowPlayingPresentation.State(
            bookTitle: details?.title ?? coordinator.manifest.metadata.displayTitle ?? "",
            chapterIndex: coordinator.chapterIndex,
            chapterCount: coordinator.chapters.count,
            chapterTitle: coordinator.chapterTitle,
            bookTime: coordinator.bookTime,
            totalDuration: coordinator.totalDuration,
            chapterStart: span?.start,
            chapterDuration: span?.duration,
            isPlaying: coordinator.player.isPlaying)
    }

    /// Where the sound is going, as far as anything has said.
    public var route: SoundRoute? {
        switch badge {
        case let .headphones(name): .headphones(name: name)
        case .speakerBar, .speakerChip: .speaker
        case nil: nil
        }
    }

    /// The rows of the Sound list.
    public var soundRows: [SoundList.Row] {
        SoundList.rows(route: route, hasPlayedFromSpeaker: sound.hasPlayedFromSpeaker)
    }

    /// Which chunks are unpacked now. For a test, and for the log.
    public func unpackedChunks() async -> Set<Int> {
        await window?.present() ?? []
    }

    // MARK: - Opening

    /// Opens the book at its place, without playing it.
    ///
    /// A close while it is under way is the last word: from its next step
    /// the opening goes no further, and the book stays closed.
    public func open() async {
        guard phase == .closed || phase == .unplayable else { return }
        phase = .opening
        let turn = closings
        let details = await ports.shelf.details(for: bookID)
        guard turn == closings else { return }
        self.details = details
        let files = await ports.shelf.files(for: bookID)
        guard turn == closings else { return }
        guard let files else {
            IssaLog.warning("watch book is not on the Watch", ["book": bookID])
            phase = .unplayable
            return
        }
        let title = details?.title
        // Off the main actor: reading the archive's directory and every
        // chapter's overlay is tens of thousands of sentences for a long book.
        let opened = await Task.detached(priority: .userInitiated) { () -> WatchReadaloud? in
            do {
                return try WatchReadaloud.open(
                    archive: files.archive, audioDirectory: files.audioDirectory, title: title)
            } catch {
                IssaLog.failure("open a read-along on the Watch", error, [:])
                return nil
            }
        }.value
        guard turn == closings else { return }
        guard var book = opened else {
            phase = .unplayable
            return
        }
        await ports.shelf.recordOpened(bookID, at: now())
        // Closed while the shelf was being told, and so before there was
        // anything for the close to let go of: told now that the player has
        // let go, which is said once for every opening.
        guard turn == closings else {
            await ports.shelf.recordClosed(bookID)
            return
        }
        shelfHoldsBook = true

        let local = await places.place(for: bookID)
        let server = await storedPosition()
        let phoneWrites = await places.rememberPhoneWrites(await ports.link.phoneWrites())
        guard turn == closings else { return }
        func decide(over book: WatchReadaloud) -> ResumeDecision {
            ResumeDecision.resolve(
                bookID: bookID, local: local, server: server, manifest: book.manifest,
                timeline: book.timeline, phoneWrites: phoneWrites)
        }

        // The chunk the book opens in, before anything is asked of the
        // engine. And measured: with its real length known the clock it
        // opens on is truer than the overlay alone could make it.
        let window = book.window()
        var decision = decide(over: book)
        let first = book.manifest.locate(bookTime: decision.bookTime ?? 0)?.index ?? 0
        let unpacked = await window.prepare(first)
        guard turn == closings else { return }
        guard unpacked else {
            if Task.isCancelled { await giveUpOpening() } else { phase = .unplayable }
            return
        }
        let measured = await window.measured()
        guard turn == closings else { return }
        book = book.remeasured(with: measured)
        decision = decide(over: book)
        let start = decision.bookTime ?? 0
        let index = book.manifest.locate(bookTime: start)?.index ?? 0
        if index != first { await window.prepare(index) }
        guard turn == closings else { return }
        guard !Task.isCancelled else {
            await giveUpOpening()
            return
        }

        let coordinator = AudiobookCoordinator(
            manifest: book.manifest, source: .files(book.files), chapters: book.chapters)
        let settings = await ports.settings.settings()
        guard turn == closings else { return }
        let library = await ports.sync.historyStore()
        guard turn == closings else { return }
        await history.begin(in: library, settings: settings)
        guard turn == closings else { return }
        speed = PlaybackRate.clamped(settings.playbackSpeed.value)
        coordinator.player.rate = Float(speed)
        attach(coordinator)
        readaloud = book
        self.window = window
        self.coordinator = coordinator

        let total = coordinator.totalDuration
        writer.begin(
            openedAt: total > 0 ? (start / total).asProgression : nil,
            stored: server, hasPlaceOnRecord: server != nil || local != nil,
            isTrusted: decision.isTrusted, totalDuration: total)

        let landing = await coordinator.seek(toBookTime: start)
        // Closed while the chunk opened: the close has let go of the engine.
        guard turn == closings else { return }
        guard landing != .unplayable else {
            IssaLog.warning("watch book would not open at its place", ["book": bookID])
            phase = .unplayable
            return
        }
        // Where it opened is where it was already saved, or is another
        // device's place: neither is this Watch's news to write.
        lastSavedProgress = coordinator.bookProgress
        phase = .ready
        showPickedUp(decision.pickedUp)
        if decision.pickedUp != nil, let local { history.pickedUp(from: historyPlace(of: local)) }
        IssaLog.info("watch book opened", [
            "book": bookID,
            "chunks": String(coordinator.tracks.count),
            "chapters": String(coordinator.chapters.count),
            "atBookTime": String(format: "%.1f", start),
            "trusted": String(decision.isTrusted),
            "pickedUp": String(decision.pickedUp != nil),
        ])
        slideWindow(to: coordinator.trackIndex)
        startSaving()
    }

    /// An opening whose caller gave up part-way: a cancelled task unpacks
    /// nothing more. That is not a book that will not play, and it is left
    /// closed, to be opened when it is next asked for.
    private func giveUpOpening() async {
        phase = .closed
        await letGoOfShelf()
    }

    /// The position the library holds for the book: the server's own answer
    /// where it gives one in time, and otherwise the Watch's copy of it.
    private func storedPosition() async -> StoredPosition? {
        guard let library = await ports.sync.library() else { return nil }
        let cached = (try? await library.store.book(bookID))?.position
        let fresh = await Self.fetchPosition(bookID: bookID, client: library.client)
        guard let fresh else { return cached }
        guard let cached else { return fresh }
        // The same place is better said by the Watch's own copy, which has the
        // second it was left at.
        return fresh.timestamp > cached.timestamp ? fresh : cached
    }

    /// Asks the server where the book was left, and gives up after a few
    /// seconds: a book the wearer has asked to hear must not wait on a
    /// server at home that the Watch cannot see from the street.
    private static func fetchPosition(bookID: String, client: APIClient) async -> StoredPosition? {
        let answer = PositionAnswer()
        let answered = await BoundedWait.run(for: .seconds(WatchTimings.serverPlaceWait)) {
            await answer.set(try? await ProgressService(client: client)
                .current(for: bookID, format: .readaloud))
        }
        return answered ? await answer.position : nil
    }

    private actor PositionAnswer {
        var position: StoredPosition?
        func set(_ position: StoredPosition?) { self.position = position }
    }

    private func attach(_ coordinator: AudiobookCoordinator) {
        coordinator.onChapterChange = { [weak self] _ in self?.trackOrChapterChanged() }
        coordinator.onChapterChangeObserved = { [weak self] in self?.onChapterEnded?() }
        coordinator.onBeforeMove = { [weak self] in self?.history.aboutToMove($0) }
        coordinator.player.onRouteLoss = { [weak self] in self?.headphonesWentAway() }
        coordinator.player.setRateObserver(for: self) { [weak self] rate in
            self?.rateChanged(rate)
        }
        // The engine moves to the next chunk when one runs out, and stops
        // when the last one does. That last one is the end of the book, and
        // the one moment nothing else reports.
        let advance = coordinator.player.onFinishedFile
        coordinator.player.onFinishedFile = { [weak self, weak coordinator] in
            let wasLast = coordinator.map { $0.trackIndex >= $0.tracks.count - 1 } ?? false
            if wasLast { self?.bookEnded() }
            advance?()
        }
        sound.onRouteChange = { [weak self] in self?.routeChanged() }
    }

    // MARK: - The window of chunks

    private func trackOrChapterChanged() {
        if let coordinator { slideWindow(to: coordinator.trackIndex) }
        onChapterChange?()
    }

    /// Brings the window round the chunk now playing, behind the audio.
    private func slideWindow(to index: Int) {
        guard let window, windowCentre != index else { return }
        windowCentre = index
        slidesAsked += 1
        let turn = slidesAsked
        Task { [weak self] in
            await window.settle(around: index, turn: turn)
            await self?.recoverIfTheNextChunkWasLate()
        }
    }

    /// Carries on if the audio ran into a chunk that was still being
    /// unpacked. The engine stops there and says the file would not open; by
    /// now it will, and the wearer did not ask for the silence.
    private func recoverIfTheNextChunkWasLate() async {
        guard let coordinator, coordinator.player.itemHasFailed,
              coordinator.player.lastStopReason == .itemFailed
        else { return }
        IssaLog.info("watch chunk arrived late; carrying on", ["book": bookID])
        await coordinator.resume()
    }

    /// Makes a move with the chunk it goes into unpacked first, and held
    /// there until the move is over.
    ///
    /// Held, because having it unpacked is not enough. A slide asked for
    /// earlier may still be bringing the window round where the book was,
    /// and it finishes by removing everything outside that window: this
    /// chunk among them, as the engine opens it, and the book then plays on
    /// from where it was. The store removes nothing that is held. A move
    /// that lands in another chunk asks for its own slide as it lands, and
    /// letting go of the hold tells the store so.
    @discardableResult
    private func moving<Outcome>(intoChunk index: Int?, _ move: () async -> Outcome) async -> Outcome {
        guard let window, let index else { return await move() }
        await window.hold(index, asOf: slidesAsked)
        let outcome = await move()
        await window.release(index, asOf: slidesAsked)
        return outcome
    }

    /// The chunk a place in the book falls in.
    private func chunk(atBookTime bookTime: TimeInterval) -> Int? {
        coordinator?.manifest.locate(bookTime: bookTime)?.index
    }

    // MARK: - Play and pause

    /// A press of Play, from the screen, the headphones, a double tap or the
    /// Action button: asks the Watch for the audio, and plays if the answer
    /// allows it. One that comes while the app is trying by itself is made
    /// when that try ends, and returns at once.
    public func play() async {
        await attempt(.press)
    }

    /// Asks the Watch for the audio, and plays if the answer allows it.
    ///
    /// - Parameter trigger: what asked. A try the app makes by itself plays
    ///   only through headphones, and only while the screen it was made
    ///   under is still up; any other answer gives the audio back and leaves
    ///   that screen as it was.
    private func attempt(_ trigger: SoundDirector.Trigger) async {
        guard phase == .ready, let coordinator else { return }
        guard !isStarting else {
            // A press while the app tries by itself is the wearer's, and is
            // made once that try has ended. One while their own press is
            // asking adds nothing to it.
            if trigger == .press, tryingByItself != nil { pressIsHeld = true }
            return
        }
        if trigger == .press { automaticTriesLeft = WatchTimings.automaticTries }
        isStarting = true
        defer {
            isStarting = false
            lastTryEnded = now()
            waitOutTheGap()
        }
        // A close while this waits, on the Watch or on a chunk, is the last
        // word: nothing after it plays, or puts anything on the screen.
        let turn = closings
        let shownAtStart = prompt
        let askedAt = now()

        var activation = await sound.activate()
        var routeWait: TimeInterval?
        if activation.activated, activation.route == .nowhere, turn == closings {
            let answeredAt = now()
            activation = await settle(activation, turn: turn)
            routeWait = now().timeIntervalSince(answeredAt)
        }
        if SoundDirector.provesSpeaker(activation) { sound.hasPlayedFromSpeaker = true }
        let settings = await ports.settings.settings()
        // Kept whatever becomes of the press: what the Watch said is the
        // news. A try the app made by itself goes in the log and no
        // further, so the Sound check page still answers for the wearer's
        // last press.
        let record = SoundCheckRecord(
            date: askedAt, activation: activation, isCharging: sound.isCharging,
            speakerPolicy: settings.speakerPolicy.value, trigger: trigger, routeWait: routeWait)
        if trigger == .press { sound.keep(record) }
        guard turn == closings else {
            // Closed while the Watch answered. The close gave back what the
            // book held then; an answer given after it is the audio handed
            // over again, to a book nobody is listening to.
            if activation.activated { releaseAudio(from: coordinator) }
            log(record, outcome: "closed")
            return
        }
        let time = now()
        let decision = SoundDirector.decide(.init(
            activation: activation,
            policy: settings.speakerPolicy.value,
            speakerAllowedThisSession: clock.session.speakerIsAllowed(at: time),
            speakerAnnouncedThisSession: clock.session.speakerWasAnnounced(at: time),
            isCharging: sound.isCharging,
            hasPlayedFromSpeaker: sound.hasPlayedFromSpeaker))

        if trigger.isAutomatic,
           !SoundDirector.playsByItself(decision, ignoring: ignoredHeadphones) || prompt != shownAtStart {
            // Quietly: the screen asking for headphones stays as it was, and
            // the Watch is not left holding an output nobody chose.
            log(record, outcome: "\(Self.describe(decision)), given back")
            releaseAudio()
            return
        }
        log(record, outcome: Self.describe(decision))

        switch decision {
        case let .prompt(prompt):
            if decision.releasesAudio { releaseAudio() }
            badge = nil
            showPrompt(prompt)
        case let .play(badge):
            showPrompt(nil)
            disconnection = nil
            if isFinished {
                // Play on a book that has ended starts it again, which is a
                // place the wearer named. Ended and still at its end: any
                // move short of the end has taken it out of having ended.
                isFinished = false
                await moving(intoChunk: 0) { await coordinator.seek(toProgress: 0) }
                guard turn == closings else { return }
            }
            await window?.prepare(coordinator.trackIndex)
            guard turn == closings else { return }
            let failures = coordinator.player.startFailureSerial
            // The coordinator's own resume, which opens a chunk that failed
            // again where a bare play would be refused. A chunk it has to
            // open is not played over the close's pause, which it counts.
            await coordinator.resume()
            guard turn == closings else { return }
            guard coordinator.player.isPlaying else {
                // Not playing, and not because this press failed: the wearer
                // paused while the chunk was opening, and that is their last
                // word.
                guard coordinator.player.startFailureSerial != failures else { return }
                IssaLog.warning("watch play produced no sound", [
                    "why": coordinator.player.failureToReport.rawValue,
                ])
                if coordinator.player.startFailure == .audioBusy {
                    showPrompt(.busy)
                } else {
                    phase = .unplayable
                }
                return
            }
            show(badge)
        }
    }

    public func pause() {
        coordinator?.player.pause()
    }

    public func togglePlayPause() async {
        if isPlaying { pause() } else { await play() }
    }

    /// The Watch gave the audio and listed nowhere to send it.
    ///
    /// Its outputs can take a moment to settle after the answer, and read at
    /// once they were read as nothing: so they are looked at again, every
    /// fifth of a second, or as soon as they change, for two seconds by the
    /// clock, before nowhere is believed. A change only brings the next look
    /// forward: a Watch that says its outputs changed ten times in a tenth
    /// of a second has not waited for them.
    private func settle(_ activation: SoundActivation, turn: Int) async -> SoundActivation {
        var settled = activation
        let began = now()
        while turn == closings {
            let left = WatchTimings.routeWait - now().timeIntervalSince(began)
            guard left > 0 else { break }
            await nextRouteLook(within: left)
            guard turn == closings else { break }
            settled = settled.reading(sound.currentOutputs())
            if settled.route != .nowhere { break }
        }
        return settled
    }

    /// Waits a fifth of a second, or what is left of the wait if that is
    /// less, or until the outputs change if that is sooner.
    private func nextRouteLook(within left: TimeInterval) async {
        routeLooksTaken += 1
        let number = routeLooksTaken
        let wait = min(WatchTimings.routeLookEvery, left)
        await withCheckedContinuation { continuation in
            routeLook = (number, continuation)
            Task { [weak self, sleep] in
                await sleep(wait)
                self?.endRouteLook(number)
            }
        }
    }

    private func endRouteLook(_ number: Int) {
        guard let look = routeLook, look.number == number else { return }
        routeLook = nil
        look.wake.resume()
    }

    /// Writes a try into the app's log, with what was made of it.
    private func log(_ record: SoundCheckRecord, outcome: String) {
        var fields = record.logFields
        fields["book"] = bookID
        fields["outcome"] = outcome
        IssaLog.info("watch asked for the audio", fields)
    }

    /// A decision as the log says it: "play headphones", "connectHeadphones".
    private static func describe(_ decision: SoundDirector.Decision) -> String {
        switch decision {
        case .play(.headphones): "play headphones"
        case .play: "play speaker"
        case let .prompt(prompt): "\(prompt)"
        }
    }

    /// Tries for the audio once, by itself, where the screen asking for
    /// headphones listens for this (`SoundDirector.triesByItself`), and only
    /// with headphones listed already (`SoundDirector.mayTryByItself`).
    /// With none, asking would put the system's list on screen, or take the
    /// audio from another app, and nobody asked for either.
    ///
    /// One at a time, and none within a second of the last try ending, the
    /// wearer's or its own: asking for the audio and giving it back can move
    /// the outputs too, and that must not set off another try, and another.
    /// What comes too soon is held, one at a time, and tried as things stand
    /// once the second has passed: headphones that connect just after a try
    /// still start the book.
    private func tryByItself(after trigger: SoundDirector.Trigger) {
        guard phase == .ready, SoundDirector.triesByItself(on: prompt, after: trigger) else { return }
        if isStarting || tryingByItself != nil {
            // The try under way sets the gap going when it ends.
            heldTrigger = trigger
            return
        }
        if let lastTryEnded, now().timeIntervalSince(lastTryEnded) < WatchTimings.triesApart {
            heldTrigger = trigger
            waitOutTheGap()
            return
        }
        // However the Watch's outputs behave, and however often the wearer
        // raises it, a screen does not go on asking for the audio by itself
        // for as long as it is up.
        guard automaticTriesLeft > 0,
              SoundDirector.mayTryByItself(outputs: sound.currentOutputs(), ignoring: ignoredHeadphones)
        else { return }
        automaticTriesLeft -= 1
        tryingByItself = Task { [weak self] in
            await self?.attempt(trigger)
            self?.tryingByItself = nil
            // Held while this was under way, and so after the try's own end.
            self?.waitOutTheGap()
            await self?.makeHeldPress()
        }
    }

    /// Tries what was held back, once a second has passed since the last
    /// try ended.
    private func waitOutTheGap() {
        guard heldTrigger != nil, gapWait == nil, let lastTryEnded else { return }
        let wait = WatchTimings.triesApart - now().timeIntervalSince(lastTryEnded)
        let turn = closings
        gapWait = Task { [weak self, sleep] in
            await sleep(wait)
            guard let self, turn == self.closings else { return }
            self.gapWait = nil
            guard let trigger = self.heldTrigger else { return }
            self.heldTrigger = nil
            self.tryByItself(after: trigger)
        }
    }

    /// Makes the press that came while the app tried by itself, now that
    /// the try has ended: unless the book is playing by now, which is what
    /// the press asked for.
    private func makeHeldPress() async {
        guard pressIsHeld else { return }
        pressIsHeld = false
        guard !isPlaying else { return }
        await attempt(.press)
    }

    /// The app is on the screen again: back from Control Centre, perhaps,
    /// where the wearer has just chosen their headphones.
    public func returnedToApp() {
        tryByItself(after: .returnToApp)
    }

    /// Waits for a try the app is making by itself, if it is making one.
    /// For tests.
    func triedByItself() async {
        await tryingByItself?.value
    }

    /// Shows where the sound is going. The bar that says "Watch speaker"
    /// settles into the chip a few seconds later.
    private func show(_ badge: SoundBadge) {
        badgeEpoch += 1
        self.badge = badge
        switch badge {
        case let .headphones(name):
            lastHeadphones = name
        case .speakerChip:
            break
        case .speakerBar:
            clock.session.noteSpeakerAnnounced(at: now())
            let epoch = badgeEpoch
            Task { [weak self, sleep] in
                await sleep(WatchTimings.speakerBarSettles)
                guard let self, self.badgeEpoch == epoch, self.badge == .speakerBar else { return }
                self.badge = .speakerChip
            }
        }
    }

    /// Shows that the book opened at another device's place, for a few
    /// seconds.
    private func showPickedUp(_ pickedUp: ResumeDecision.PickedUp?) {
        pickedUpEpoch += 1
        self.pickedUp = pickedUp
        guard pickedUp != nil else { return }
        let epoch = pickedUpEpoch
        Task { [weak self, sleep] in
            await sleep(WatchTimings.pickedUpFades)
            guard let self, self.pickedUpEpoch == epoch else { return }
            self.pickedUp = nil
        }
    }

    /// Gives the audio back, so that the Watch is not left holding an output
    /// it has been told not to use, or one that has gone.
    ///
    /// - Parameter held: the engine that holds it, where the book has
    ///   already let go of that engine.
    private func releaseAudio(from held: AudiobookCoordinator? = nil) {
        audioReleases += 1
        (held ?? coordinator)?.player.endSession()
    }

    /// Puts a screen up in place of playing, or takes it down.
    private func showPrompt(_ shown: SoundPrompt?) {
        // The pair the wearer asked to change away from is passed over only
        // while the screen that sent them to Control Centre is up.
        if shown != .connectInControlCentre { ignoredHeadphones = nil }
        prompt = shown
    }

    private func rateChanged(_ rate: Float) {
        let playing = rate > 0
        if playing {
            clock.session.playbackStarted(at: now())
        } else {
            clock.session.playbackStopped(at: now())
            // Where the wearer stopped, now, and not at the next tick: a
            // Watch app that has gone quiet may not be given one. Not for a
            // book still opening, which no wearer has stopped: the close of
            // one pauses it, at a place it was only being opened at.
            if !isFinished, phase != .opening {
                stopSave = Task { [weak self] in _ = await self?.save(stopping: true) }
            }
        }
        if phase != .opening { history.playingChanged(playing) }
        onPlayingChange?(playing)
    }

    // MARK: - Sound

    /// "Play on speaker".
    public func playOnSpeaker() async {
        clock.session.allowSpeaker(at: now())
        await play()
    }

    /// "Choose headphones", from wherever it was offered.
    public func chooseHeadphones() async {
        switch SoundDirector.headphonesChoice(from: prompt) {
        case .activateAgain:
            await play()
        case .showControlCentre:
            // The speaker is all there is, and the wearer does not want it.
            // Nothing a Watch app can call opens the list of outputs, so the
            // book stops and the screen says where to connect them.
            //
            // Headphones it was playing through are the pair being changed
            // away from: still listed, or listed again, they must not start
            // the book by themselves and undo this. Not a pair heard earlier
            // and gone since, as under the speaker's question: connecting
            // that again is what the screen asks for.
            let changingFrom: String? = if case .headphones = badge { lastHeadphones } else { nil }
            pause()
            clock.session.forgetSpeaker()
            releaseAudio()
            badge = nil
            showPrompt(.connectInControlCentre)
            ignoredHeadphones = changingFrom
            // A press, and the end of a try: giving the audio back moves
            // the outputs as a try's end does.
            automaticTriesLeft = WatchTimings.automaticTries
            lastTryEnded = now()
        }
    }

    /// "Try again".
    public func tryAgain() async {
        await play()
    }

    /// Leaves a prompt without playing.
    public func dismissPrompt() {
        guard prompt != nil else { return }
        showPrompt(nil)
        releaseAudio()
        lastTryEnded = now()
    }

    /// Headphones came out or went out of range. The player has already
    /// paused; this says why, and makes sure the next play asks again
    /// before anything sounds from the wrist.
    private func headphonesWentAway() {
        disconnection = Disconnection(name: lastHeadphones)
        badge = nil
        clock.session.forgetSpeaker()
        releaseAudio()
    }

    /// The Watch's outputs changed under the book.
    private func routeChanged() {
        // A try waiting for its outputs to settle looks again now.
        if let routeLook { endRouteLook(routeLook.number) }
        guard let coordinator, coordinator.player.isPlaying else {
            // Headphones may have connected under a screen that asks for
            // them.
            tryByItself(after: .routeChange)
            return
        }
        switch sound.currentRoute() {
        case let .headphones(name):
            // Headphones connected while the speaker was playing, or one
            // pair gave way to another: the sound follows, and so does the
            // chip.
            if badge != .headphones(name: name) { show(.headphones(name: name)) }
        case .speaker:
            // On the speaker, having been on headphones, and still playing:
            // the system moved the sound without stopping it. Never out loud
            // by itself.
            if case .headphones = badge {
                coordinator.player.pause()
                headphonesWentAway()
            }
        case .nowhere:
            break
        }
    }

    // MARK: - Moving

    /// Back fifteen seconds, forward thirty.
    public func skip(by delta: TimeInterval) async {
        guard let coordinator, phase == .ready else { return }
        let target = max(0, min(coordinator.bookTime + delta, coordinator.totalDuration))
        await moving(intoChunk: chunk(atBookTime: target)) { await coordinator.skip(by: delta) }
        moved(to: target)
    }

    /// A place named outright, in seconds into the book: the system's own
    /// scrubber.
    public func seek(toBookTime time: TimeInterval) async {
        guard let coordinator, phase == .ready, time.isFinite else { return }
        let total = coordinator.totalDuration
        guard total > 0 else { return }
        let target = max(0, min(time, total))
        await moving(intoChunk: chunk(atBookTime: target)) {
            await coordinator.seek(toProgress: target / total)
        }
        moved(to: target)
    }

    /// A book that ended and is moved short of its end has not ended any
    /// more: Play carries on from there, and the place is saved again as
    /// it moves. Only Play pressed at the end starts the book again.
    private func moved(to target: TimeInterval) {
        guard let coordinator, target < coordinator.totalDuration else { return }
        isFinished = false
    }

    /// A chapter chosen from the list. It plays from the chapter's start if
    /// the Watch will give it the audio, and is at that place either way.
    public func play(chapter index: Int) async {
        guard let coordinator, phase == .ready, coordinator.chapters.indices.contains(index) else { return }
        let chapter = coordinator.chapters[index]
        if coordinator.player.isPlaying {
            await moving(intoChunk: chapter.trackIndex) { await coordinator.play(chapter: index) }
            return
        }
        // By its time in the book, which `locate` answers exactly where a
        // chunk starts, and a chapter usually starts a chunk. A fraction of
        // the book there can come back an ulp short, at the end of the chunk
        // before, which is not unpacked; and the old place then played.
        let start = coordinator.manifest.startTime(ofTrackAt: chapter.trackIndex) + chapter.offset
        history.aboutToMove(.chapter(chapter.title))
        let landing = await moving(intoChunk: chapter.trackIndex) {
            await coordinator.seek(toBookTime: start)
        }
        // Somewhere else, or nowhere: the book is not at the chapter, and
        // playing where it is was not asked for.
        guard landing == .landed else { return }
        isFinished = false
        // A place the wearer named, which a move by book time does not tell
        // the engine, so it is saved as one here.
        await save(origin: .chosen, stopping: true, always: true)
        await play()
    }

    /// "Back to 4h 12m": the Watch's own place, chosen over the newer one.
    /// It is saved at once as a place the wearer named, so that it is now
    /// the latest place, and the latest place wins on every device.
    public func goBack() async {
        guard let coordinator, let pickedUp, phase == .ready else { return }
        showPickedUp(nil)
        let total = coordinator.totalDuration
        guard total > 0 else { return }
        await moving(intoChunk: chunk(atBookTime: pickedUp.wayBack)) {
            await coordinator.seek(toProgress: pickedUp.wayBack / total)
        }
        moved(to: pickedUp.wayBack)
        await save(origin: .chosen, stopping: !coordinator.player.isPlaying, always: true)
    }

    /// The Watch has signed in or out, or to another library: the open book's
    /// history is kept there from now on.
    public func libraryChanged() async {
        await history.begin(in: await ports.sync.historyStore(), settings: await ports.settings.settings())
    }

    /// Back to a place in the book's history: named by the wearer, and saved
    /// at once as such, as `goBack()`'s is.
    public func goBack(to place: HistoryPlace) async {
        guard let coordinator, phase == .ready else { return }
        let total = coordinator.totalDuration
        // By the chunk and the offset into it, which a chunk measured since
        // does not move, as it moves every place after it in the book.
        let exact = place.anchor(now: now().timeIntervalSince1970).flatMap { coordinator.manifest.bookTime(for: $0) }
        guard total > 0, let time = exact ?? place.progress.map({ $0 * total }) else { return }
        showPickedUp(nil)
        let went = await history.goingBack(isPlaying: { coordinator.player.isPlaying }) {
            await moving(intoChunk: chunk(atBookTime: time)) { await coordinator.seek(toBookTime: time) } == .landed
        }
        // Not there: where the book still stands is no place they chose.
        guard went else { return }
        moved(to: time)
        await save(origin: .chosen, stopping: !coordinator.player.isPlaying, always: true)
    }

    /// Takes the "Picked up from" bar down without going back.
    public func dismissPickedUp() {
        showPickedUp(nil)
    }

    /// The wearer chose a speed.
    public func setSpeed(_ rate: Double) async {
        let legal = PlaybackRate.clamped(rate)
        speed = legal
        coordinator?.player.choose(rate: Float(legal))
        await ports.settings.setPlaybackSpeed(legal)
    }

    /// A command from outside the screen: headphones, the system's Now
    /// Playing, a shortcut. Every one that starts sound goes through `play`,
    /// which asks the Watch for the audio first.
    public func perform(_ action: PlaybackAction, using map: CommandMap = CommandMap()) async {
        guard let coordinator, phase == .ready else { return }
        switch action {
        case .play:
            await play()
        case .pause:
            pause()
        case .playPause:
            await togglePlayPause()
        case .skipForward, .nextSentence, .nextParagraph:
            await skip(by: map.skipForwardInterval)
        case .skipBackward, .previousSentence, .previousParagraph:
            await skip(by: -map.skipBackwardInterval)
        case .nextChapter:
            await play(chapter: coordinator.chapterIndex + 1)
        case .previousChapter:
            // Back to the start of this chapter when a few seconds in, as
            // every player does; to the one before it otherwise.
            let start = coordinator.chapterSpan?.start ?? 0
            let index = coordinator.bookTime - start > 3
                ? coordinator.chapterIndex : coordinator.chapterIndex - 1
            await play(chapter: max(index, 0))
        case .speedUp:
            await setSpeed(speed + PlaybackRate.step)
        case .speedDown:
            await setSpeed(speed - PlaybackRate.step)
        case .sleepTimer, .none:
            break
        }
    }

    // MARK: - The place

    /// The place the engine is at, ready to save. Nil until a chunk is open.
    public func sample() -> PlaceSample? {
        guard let coordinator, let anchor = coordinator.currentAnchor else { return nil }
        let number = coordinator.chapters.count > 1 ? coordinator.chapterIndex + 1 : nil
        return PlaceSample(
            locator: AudioLocator.make(for: coordinator), anchor: anchor,
            bookTime: coordinator.bookTime, totalDuration: coordinator.totalDuration,
            chapterNumber: number,
            chapterTitle: WatchPlayerText.chapterTitle(coordinator.chapterTitle, number: number ?? 1))
    }

    /// The same place, as the history keeps one.
    private func historyPlace() -> HistoryPlace? {
        guard let coordinator, let sample = sample() else { return nil }
        return HistoryPlace(
            locator: sample.locator, audioHref: sample.anchor.audioHref, audioOffset: sample.anchor.offset,
            chapter: historyChapter(sample.chapterNumber, sample.chapterTitle),
            clock: max(0, sample.bookTime - (coordinator.chapterSpan?.start ?? 0)),
            progress: sample.totalDuration > 0 ? sample.bookTime / sample.totalDuration : nil)
    }

    /// A place the Watch saved earlier, the same way.
    private func historyPlace(of place: WatchPlace) -> HistoryPlace {
        let start = coordinator.flatMap { coordinator in
            coordinator.chapters.dropFirst((place.chapterNumber ?? 1) - 1).first.map {
                coordinator.manifest.startTime(ofTrackAt: $0.trackIndex) + $0.offset
            }
        }
        return HistoryPlace(
            locator: place.locator, audioHref: place.anchor.audioHref, audioOffset: place.anchor.offset,
            chapter: historyChapter(place.chapterNumber, place.chapterTitle),
            clock: start.map { max(0, place.bookTime - $0) },
            progress: place.totalDuration > 0 ? place.bookTime / place.totalDuration : nil)
    }

    /// "Chapter 12" where the book numbers its chapters, which is what a list
    /// this narrow has the room to say.
    private func historyChapter(_ number: Int?, _ title: String?) -> String? {
        number.map { WatchPlayerText.chapterName(number: $0) } ?? title
    }

    /// Saves the place every fifteen seconds while it moves.
    private func startSaving() {
        writing?.cancel()
        writing = Task { [weak self, sleep] in
            while !Task.isCancelled {
                await sleep(WatchTimings.placeIsSavedEvery)
                // A cancel that lands inside the sleep must not run the body:
                // it spends the wearer's steering, which labels the next
                // write as a place they chose.
                guard !Task.isCancelled, let self else { return }
                await self.save(stopping: false)
                if self.isPlaying { self.history.passing() }
            }
        }
    }

    /// Saves the place, if it has moved since it was last saved.
    ///
    /// - Parameters:
    ///   - origin: given when the caller knows the wearer named the place.
    ///     Otherwise the engine is asked whether they steered since the last
    ///     save: a skip or a chapter is a place named, and the clock running
    ///     on is not.
    ///   - always: save even where it has not moved: a place the wearer has
    ///     just chosen is news whether or not it is far.
    @discardableResult
    private func save(origin: PositionOrigin? = nil, stopping: Bool, always: Bool = false) async -> Bool {
        guard let coordinator, let sample = sample() else { return false }
        let progress = coordinator.bookProgress
        let distance = abs(progress - lastSavedProgress)
        // Only when it moved: a paused book must not be written every
        // fifteen seconds for ever, each time under a newer stamp that takes
        // the place back from a device that has read on. A stop is measured
        // in seconds, not as a share of the book: on a twenty-hour book the
        // share is thirty-six seconds of listening, and a pause, a move to
        // the background or a close inside them saved nothing.
        let hasMoved = stopping
            ? distance * coordinator.totalDuration > Self.stoppedPlaceMoves
            : distance > 0.0005
        guard always || hasMoved else { return false }
        // Before the write is awaited, so that a second save arriving while
        // it is out finds the place already taken.
        lastSavedProgress = progress
        let steered = coordinator.consumeSteering()
        return await writer.write(
            sample, origin: origin ?? (steered ? .chosen : .derived), stopping: stopping)
    }

    /// Saves the place now. For the app going to the background, and for
    /// the player being closed.
    public func saveNow() async {
        await save(stopping: true)
        // And the one a pause began, if it is still out: the place is kept
        // by the time this returns, whoever was keeping it.
        await stopSave?.value
    }

    /// Whether the clock is held: the book opened somewhere the Watch could
    /// not vouch for, and nothing is saved until the wearer names a place.
    public var isHeld: Bool { writer.isHeld }

    /// "Add bookmark".
    public func addBookmark() async -> BookmarkReceipt? {
        guard let sample = sample() else { return nil }
        let annotation = WatchBookmark.annotation(
            bookID: bookID, sample: sample, timeline: readaloud?.timeline, now: now())
        await WatchBookmark.add(annotation, ports: ports)
        return BookmarkReceipt(bookTime: sample.bookTime, chapterNumber: sample.chapterNumber)
    }

    /// "Play on iPhone": stops here, saves the place, and tells the iPhone.
    public func handOffToPhone() async -> HandoffReceipt? {
        guard let coordinator, let sample = sample() else { return nil }
        coordinator.player.pause()
        // Saved as a place the wearer named: carrying the book over at this
        // sentence is exactly that, and it must not be refused for being
        // behind a place this Watch could not read.
        await save(origin: .chosen, stopping: true, always: true)
        let timestamp = writer.lastSavedTimestamp ?? (now().timeIntervalSince1970 * 1000).rounded()
        // The headphones are the iPhone's to take, and before it is asked:
        // it answers "playing" only if the book can be heard there, and
        // takes its time finding out.
        releaseAudio()
        badge = nil
        let outcome = await WatchHandoff.send(
            WatchHandoff.payload(bookID: bookID, sample: sample, timestamp: timestamp),
            over: ports.link)
        return HandoffReceipt(outcome: outcome, bookTime: sample.bookTime)
    }

    /// Looks again at where the book was last heard, for a player coming
    /// back to the Watch: "Back to Watch" after the iPhone has had the book.
    /// If another device has moved on, the book moves there, and the bar
    /// offers the way back.
    public func reconcile() async {
        guard let coordinator, let readaloud, phase == .ready, !coordinator.player.isPlaying else { return }
        // Anything moved here and not yet saved is saved first, so that the
        // Watch's own place is where the book now stands and only a newer
        // one from elsewhere can move it.
        await save(stopping: true)
        let local = await places.place(for: bookID)
        let server = await storedPosition()
        let decision = ResumeDecision.resolve(
            bookID: bookID, local: local, server: server, manifest: readaloud.manifest,
            timeline: readaloud.timeline,
            phoneWrites: await places.rememberPhoneWrites(await ports.link.phoneWrites()))
        guard let time = decision.bookTime, abs(time - coordinator.bookTime) >= 1 else { return }
        let total = coordinator.totalDuration
        writer.begin(
            openedAt: total > 0 ? (time / total).asProgression : nil,
            stored: server, hasPlaceOnRecord: true,
            isTrusted: decision.isTrusted, totalDuration: total)
        let outcome = await moving(intoChunk: chunk(atBookTime: time)) {
            await coordinator.seek(toBookTime: time)
        }
        guard outcome == .landed else { return }
        lastSavedProgress = coordinator.bookProgress
        isFinished = false
        showPickedUp(decision.pickedUp)
        if decision.pickedUp != nil, let local { history.pickedUp(from: historyPlace(of: local)) }
    }

    // MARK: - Ending

    /// The last chunk ran out.
    private func bookEnded() {
        guard !isFinished else { return }
        isFinished = true
        badge = nil
        IssaLog.info("watch book finished", ["book": bookID])
        Task { [weak self] in
            guard let self else { return }
            await self.saveTheEnd()
            await self.ports.shelf.markFinished(self.bookID, at: self.now())
            self.onFinished?()
        }
    }

    /// Saves the end of the book as the end of the book.
    ///
    /// Not as wherever the clock happens to stand: its lengths are partly
    /// the overlay's estimates, and a book whose last second was heard has
    /// been heard to the end, which is what files it as read.
    private func saveTheEnd() async {
        guard var sample = sample() else { return }
        sample.locator.locations = .init(progression: 1, totalProgression: 1)
        sample.bookTime = sample.totalDuration
        lastSavedProgress = 1
        await writer.write(sample, origin: .derived, stopping: true)
    }

    /// Stops, saves the place and lets go of the engine. The chunks already
    /// unpacked are left for the next opening.
    ///
    /// - Parameter savingPlace: false where the place is no longer this
    ///   Watch's to keep: another reader has signed in on its library, and
    ///   where the last one stopped is not to be written into theirs.
    ///   Nothing is then written anywhere, by the close or by any save still
    ///   on its way: not on the Watch, not to the library, not to the iPhone.
    public func close(savingPlace: Bool = true) async {
        // Before anything is waited on: an opening or a press of Play under
        // way finds the book closed at its next step.
        closings += 1
        // Nothing held for later is made after it.
        heldTrigger = nil
        pressIsHeld = false
        gapWait?.cancel()
        gapWait = nil
        if !savingPlace { writer.forget() }
        writing?.cancel()
        writing = nil
        guard let coordinator else {
            phase = .closed
            await letGoOfShelf()
            return
        }
        coordinator.player.pause()
        // Not while it is still opening: where it stands then is where it is
        // being opened at, which is not a place it has been heard to.
        if savingPlace, phase != .opening, !isFinished { await save(stopping: true) }
        // The pause before this one may have a save of its own still out,
        // holding the place this one was then told is already taken. The
        // book is not closed until that place has been kept.
        await stopSave?.value
        stopSave = nil
        coordinator.player.removeRateObservers()
        coordinator.player.endSession()
        coordinator.onChapterChange = nil
        coordinator.onChapterChangeObserved = nil
        coordinator.onBeforeMove = nil
        self.coordinator = nil
        readaloud = nil
        window = nil
        windowCentre = nil
        badge = nil
        showPrompt(nil)
        phase = .closed
        await letGoOfShelf()
    }

    /// Tells the shelf the player no longer has the book, if it was told
    /// that it had. Last, once the place is saved and the engine let go:
    /// from then the book is one the Watch may clear like any other.
    private func letGoOfShelf() async {
        guard shelfHoldsBook else { return }
        shelfHoldsBook = false
        await ports.shelf.recordClosed(bookID)
    }

    /// Waits until every place saved so far has been tried against the
    /// server. For tests, and for the app's way out.
    public func settle() async {
        await writer.settle()
    }
}

extension WatchListeningSession.Phase {
    /// Whether a player asked for its book opens it: one never opened, or
    /// closed, and one that would not open or play, since asking again is
    /// how a wearer tries again. One open, or opening, is already there.
    public var opensWhenAskedFor: Bool {
        self == .closed || self == .unplayable
    }
}
