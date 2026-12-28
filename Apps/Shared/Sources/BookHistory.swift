import Foundation
import IssaCore
import IssaPlayback
import Observation

/// Sync history: where the reader has been in each book, and the way back.
///
/// What there is to tell comes from four places, and each has one hook: the
/// player (`NowPlayingController`, which every engine attaches to), an open
/// reader (`ReaderHistory`), the server's answers (`serverAnswered`) and the
/// way back itself (`goBack`). `recorder` decides what is worth a line.
///
/// On this device only. Nothing here is sent anywhere.
@Observable
@MainActor
final class BookHistory {
    /// What the reader chose to have kept. Handed over at launch.
    @ObservationIgnored var keeping: () -> HistoryKeeping = { HistoryKeeping() }

    /// The device's own store, for the reader's own books. Handed over with
    /// the local library.
    @ObservationIgnored var localStore: () -> LibraryStore? = { nil }

    /// Whether the reader's watch wrote the position with this stamp. Handed
    /// over with the link to it; a server does not say which device wrote.
    @ObservationIgnored var isFromWatch: (_ bookUUID: String, _ timestamp: Double) -> Bool = { _, _ in false }

    /// Told when the reader has cleared every book's history, for the lines
    /// kept elsewhere: the Watch keeps its own.
    @ObservationIgnored var onCleared: () -> Void = {}

    /// Moves on whenever a line is written, for a list on screen to read
    /// again.
    private(set) var revision = 0

    /// The time, in milliseconds since 1970. A test seam.
    @ObservationIgnored var now: () -> Double = { ProgressService.now() }

    @ObservationIgnored private weak var app: AppModel?

    /// Whether a place is being gone back to: the moves that makes are not the
    /// listener's.
    @ObservationIgnored private var isGoingBack = false

    @ObservationIgnored private(set) lazy var recorder = HistoryRecorder(
        store: { [weak self] in self?.store(for: $0) },
        keeping: { [weak self] in self?.keeping() ?? HistoryKeeping(keeps: false) },
        now: { [weak self] in self?.now() ?? ProgressService.now() },
        onChange: { [weak self] _ in self?.revision += 1 })

    init(app: AppModel) {
        self.app = app
    }

    private func store(for bookUUID: String) -> LibraryStore? {
        guard let app else { return nil }
        return app.localBookUUIDs().contains(bookUUID) ? localStore() : app.store
    }

    // MARK: - The player

    /// Where an engine is, now. Nil for a book whose place cannot be named.
    private func place(of coordinator: any PlaybackDriving, in book: Book) -> HistoryPlace? {
        guard let audiobook = coordinator as? AudiobookCoordinator else {
            return app?.openReader(book.uuid)?.historyPlaceOfVoice()
        }
        guard let (locator, anchor) = app?.listeningPlace(of: audiobook, book: book) else { return nil }
        let now = audiobook.bookProgress * audiobook.totalDuration
        return HistoryPlace(
            locator: locator,
            audioHref: anchor?.audioHref,
            audioOffset: anchor?.offset,
            chapter: audiobook.displayChapterTitle,
            clock: now.isFinite ? max(0, now - (audiobook.chapterSpan?.start ?? 0)) : nil,
            progress: audiobook.bookProgress)
    }

    private var source: HistorySource {
        app?.nowPlayingController?.activeSurface == .carPlay ? .car : .device
    }

    /// Reading along is having the page in front of one while the voice goes;
    /// a phone locked on the bedside table is listening.
    private func modeOfVoice(_ bookUUID: String) -> HistoryMode {
        app?.isReading(bookUUID) == true && source == .device ? .readingAlong : .listening
    }

    func rateChanged(_ coordinator: any PlaybackDriving, book: Book, isPlaying: Bool) {
        guard !isGoingBack, let place = place(of: coordinator, in: book) else { return }
        let mode = modeOfVoice(book.uuid)
        if isPlaying {
            recorder.started(book.uuid, mode: mode, source: source, at: place)
        } else {
            recorder.paused(book.uuid, mode: mode, source: source, at: place)
        }
    }

    func aboutToMove(_ coordinator: any PlaybackDriving, book: Book, _ move: ListenerMove) {
        guard !isGoingBack, let place = place(of: coordinator, in: book) else { return }
        let mode = modeOfVoice(book.uuid)
        switch move {
        case let .skip(seconds):
            recorder.skipping(book.uuid, by: seconds, mode: mode, source: source, from: place)
        case let .chapter(title):
            recorder.moving(
                book.uuid, to: ChapterNaming.isDisplayable(title) ? title : "another chapter",
                mode: mode, source: source, from: place)
        case .scrub:
            recorder.moving(book.uuid, to: nil, mode: mode, source: source, from: place)
        }
    }

    func sleepTimerSet(_ coordinator: any PlaybackDriving, book: Book, _ timer: SleepTimer.Mode) {
        guard let place = place(of: coordinator, in: book) else { return }
        let seconds: Double? = if case let .duration(seconds) = timer { seconds } else { nil }
        recorder.sleepTimerSet(book.uuid, for: seconds, mode: modeOfVoice(book.uuid), source: source, at: place)
    }

    func sleepTimerEnded(_ coordinator: any PlaybackDriving, book: Book) {
        guard let place = place(of: coordinator, in: book) else { return }
        recorder.sleepTimerEnded(book.uuid, mode: modeOfVoice(book.uuid), source: source, at: place)
    }

    /// The audiobook's writer has just written where it is.
    func passing(_ coordinator: AudiobookCoordinator, book: Book) {
        guard let place = place(of: coordinator, in: book) else { return }
        recorder.passing(book.uuid, mode: modeOfVoice(book.uuid), source: source, at: place)
    }

    // MARK: - The reader

    /// What an open book tells of itself.
    private final class OfReader: ReaderHistory {
        private weak var history: BookHistory?
        private let bookUUID: String

        init(_ history: BookHistory, bookUUID: String) {
            self.history = history
            self.bookUUID = bookUUID
        }

        private var isPlaying: Bool { history?.app?.openReader(bookUUID)?.isPlaying == true }

        private func voice(_ history: BookHistory) -> (mode: HistoryMode, source: HistorySource) {
            isPlaying ? (history.modeOfVoice(bookUUID), history.source) : (.reading, .device)
        }

        func opened(_ place: HistoryPlace) -> (HistoryPlace) -> Void {
            history?.recorder.opened(bookUUID, at: place) ?? { _ in }
        }

        func closed(_ place: HistoryPlace) {
            history?.recorder.closed(bookUUID, at: place)
        }

        func moving(to destination: String, from place: HistoryPlace) {
            guard let history, !history.isGoingBack else { return }
            let (mode, source) = voice(history)
            history.recorder.moving(bookUUID, to: destination, mode: mode, source: source, from: place)
        }

        func passing(_ place: HistoryPlace) {
            guard let history else { return }
            let (mode, source) = voice(history)
            history.recorder.passing(bookUUID, mode: mode, source: source, at: place)
        }
    }

    func ofReader(_ bookUUID: String) -> any ReaderHistory {
        OfReader(self, bookUUID: bookUUID)
    }

    // MARK: - The server

    /// What a server's answer did to the places here, for the books it was
    /// asked about.
    ///
    /// A place another device wrote takes over from an older one here without
    /// a word: this is the word. And one older than the place here is told
    /// too, unless it is only this device's own last-sent place, which every
    /// refresh brings back until the next one has gone.
    ///
    /// - Parameter askedAt: when the question went out, in milliseconds since
    ///   1970: a place this device delivered while the answer was on its way is
    ///   newer than the answer, and not a disagreement.
    @discardableResult
    func serverAnswered(
        before: [Book], answer: [Book], after: [Book], askedAt: Double,
    ) -> Task<Void, Never>? {
        guard let app, let store = app.store else { return nil }
        let generation = app.catalogueGeneration
        let held = Dictionary(before.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Dictionary(after.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        let told = answer.compactMap { book in book.position.map { (uuid: book.uuid, position: $0) } }
        return Task { [weak self] in
            guard let known = try? await store.serverPlaces(),
                  let self, self.app?.catalogueGeneration == generation
            else { return }
            var fresh: [String: Double] = [:]
            for (uuid, theirs) in told {
                let last = known[uuid]
                if let last, last.at > askedAt || last.stamp == theirs.timestamp { continue }
                fresh[uuid] = theirs.timestamp
                // A book new to this device has no history to interrupt.
                guard let mine = held[uuid], let kept = now[uuid]?.position else { continue }
                // Told again of a place the reader is at already.
                if let position = mine.position, Self.isSame(position, theirs) { continue }
                if kept.timestamp == theirs.timestamp, mine.position?.timestamp != theirs.timestamp {
                    recorder.serverMoved(
                        uuid, to: Self.place(of: theirs), from: mine.position.map { Self.place(of: $0) },
                        source: isFromWatch(uuid, theirs.timestamp) ? .watch : .other)
                } else if last != nil, let position = mine.position, theirs.timestamp < position.timestamp,
                          kept.timestamp == position.timestamp {
                    // Told only once the server's own place has been known
                    // here: before that, an older one is no news.
                    recorder.keptOwnPlace(uuid, kept: Self.place(of: position), theirs: Self.place(of: theirs))
                }
            }
            guard !fresh.isEmpty else { return }
            // As of the question, which is all the answer can speak for: one
            // asked since, and answered while this was written, is newer.
            try? await store.setServerPlaces(fresh, at: askedAt)
        }
    }

    /// The same, where the server was asked for one book's place alone: as the
    /// book opens, which goes to whichever place is newer without asking.
    func serverPlaced(_ bookUUID: String, theirs: StoredPosition?) {
        guard let theirs, let book = app?.books.first(where: { $0.uuid == bookUUID }) else { return }
        var answer = book, after = book
        answer.position = theirs
        if theirs.timestamp > book.position?.timestamp ?? 0 { after.position = theirs }
        serverAnswered(before: [book], answer: [answer], after: [after], askedAt: ProgressService.now())
    }

    private static func place(of position: StoredPosition) -> HistoryPlace {
        HistoryPlace(
            locator: position.locator, chapter: position.locator.title,
            progress: position.locator.totalProgression)
    }

    private static func isSame(_ one: StoredPosition, _ other: StoredPosition) -> Bool {
        guard let a = one.locator.totalProgression, let b = other.locator.totalProgression else { return false }
        return one.locator.href == other.locator.href && abs(a - b) < 0.0005
    }

    // MARK: - Reading it

    func events(of bookUUID: String) async -> [HistoryEvent] {
        (try? await store(for: bookUUID)?.history(of: bookUUID)) ?? []
    }

    /// Where a sleep timer was set that has since run out, while going back
    /// there is still the likely thing to want.
    func sleepTimerPlace(in bookUUID: String) async -> HistoryEvent? {
        HistorySessions.sleepTimerPlace(await events(of: bookUUID), now: now())
    }

    /// Whether a book's place has reached its server, as the page says it.
    enum Standing: Equatable, Sendable {
        /// A book with no server has nobody to be up to date with.
        case noServer
        /// When the place the server holds was written, in milliseconds since
        /// 1970; nil for a book never placed.
        case upToDate(at: Double?)
        /// The stamp of the place the server was last known to have; what came
        /// after it is waiting.
        case waiting(since: Double?)
    }

    func standing(of bookUUID: String) async -> Standing {
        guard let app, let store = app.store, !app.localBookUUIDs().contains(bookUUID) else { return .noServer }
        let position = app.books.first { $0.uuid == bookUUID }?.position
        let last = (try? await store.serverPlaces())?[bookUUID]?.stamp
        if position?.unchecked == true { return .waiting(since: last) }
        return await app.hasUnsentPlace(bookUUID) ? .waiting(since: last) : .upToDate(at: position?.timestamp)
    }

    /// Whether there is a server to reach just now.
    var isOnline: Bool { app?.reachability.isOnline ?? false }

    /// Deletes one book's history, or all of it.
    func clear(_ bookUUID: String? = nil) async {
        await recorder.settle()
        if let bookUUID {
            try? await store(for: bookUUID)?.clearHistory(of: bookUUID)
        } else {
            for store in [app?.store, localStore()].compactMap(\.self) { try? await store.clearHistory() }
            onCleared()
        }
        recorder.forget(bookUUID)
        returned = nil
        revision += 1
    }

    /// An account is leaving: what it did is written before its rows are
    /// deleted, or they would be written after.
    func accountIsLeaving() async {
        returned = nil
        couldNotReturn = nil
        await recorder.settle()
        recorder.forget()
    }

    // MARK: - Going back

    /// A way back just taken, for the "Undo" beside it.
    struct Returned: Equatable {
        let bookUUID: String
        let to: HistoryPlace
        let from: HistoryPlace
    }

    private(set) var returned: Returned?

    /// The book a way back was asked for in and not found, to say so.
    private(set) var couldNotReturn: String?

    /// `goBack`, in a task of its own: the sheet it was asked from is closing.
    func goBackSoon(_ bookUUID: String, to place: HistoryPlace) {
        returned = nil
        couldNotReturn = nil
        Task { if await !goBack(bookUUID, to: place) { couldNotReturn = bookUUID } }
    }

    func undoSoon() {
        Task { await undo() }
    }

    func dismissReturned() {
        returned = nil
        couldNotReturn = nil
    }

    /// Where the book is now, whichever has it: the audiobook, or the page.
    private func currentPlace(_ bookUUID: String) -> HistoryPlace? {
        if let listening = app?.listening, let book = app?.listeningBook, book.uuid == bookUUID {
            return place(of: listening, in: book)
        }
        return app?.openReader(bookUUID)?.historyPlaceNow()
    }

    /// Takes the book back to a place in its history, and leaves a way to undo
    /// it: the reader chose the place, and it is saved as chosen.
    ///
    /// - Returns: false when the book would not go there.
    @discardableResult
    func goBack(_ bookUUID: String, to place: HistoryPlace) async -> Bool {
        guard let app, let from = currentPlace(bookUUID) else { return false }
        let isHeard = app.listeningBook?.uuid == bookUUID || app.openReader(bookUUID)?.isPlaying == true
        let mode = isHeard ? modeOfVoice(bookUUID) : .reading
        let source = isHeard ? self.source : .device
        guard await move(bookUUID, to: place) else { return false }
        recorder.wentBack(bookUUID, from: from, mode: mode, source: source)
        if let (coordinator, book) = playing(bookUUID) { rateChanged(coordinator, book: book, isPlaying: true) }
        returned = Returned(bookUUID: bookUUID, to: place, from: from)
        return true
    }

    /// Puts the book where it was before the last way back, which then never
    /// was.
    func undo() async {
        guard let last = returned else { return }
        returned = nil
        guard await move(last.bookUUID, to: last.from) else { return }
        recorder.tookBackGoingBack(last.bookUUID, isPlaying: playing(last.bookUUID) != nil)
    }

    /// What is playing a book aloud now, if anything is.
    private func playing(_ bookUUID: String) -> (coordinator: any PlaybackDriving, book: Book)? {
        if let listening = app?.listening, let book = app?.listeningBook, book.uuid == bookUUID {
            return listening.player.isPlaying ? (listening, book) : nil
        }
        guard let reader = app?.openReader(bookUUID), let readalong = reader.readalong,
              readalong.player.isPlaying
        else { return nil }
        return (readalong, reader.book)
    }

    private func move(_ bookUUID: String, to place: HistoryPlace) async -> Bool {
        guard let app else { return false }
        isGoingBack = true
        defer { isGoingBack = false }
        var isHeard = false
        if app.listeningBook?.uuid == bookUUID { isHeard = await app.returnListening(to: place) }
        // The page too, where it is open: the two would otherwise save over
        // each other.
        let isRead = await app.openReader(bookUUID)?.goBack(to: place) == true
        return isHeard || isRead
    }
}
