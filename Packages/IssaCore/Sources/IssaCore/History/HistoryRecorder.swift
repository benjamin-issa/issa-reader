import Foundation

/// Writes down where the reader was, whenever they might want to go back.
///
/// Told of everything and keeps what matters: a start that found the book
/// already playing is no start, a second skip made on the heels of the first
/// is the same skip going further, and a place only a few seconds on from the
/// last line is not a line of its own.
///
/// One line of rows for one store at a time, in the order they happened,
/// however long the disk takes.
@MainActor
public final class HistoryRecorder {
    /// A quiet place is kept this often.
    public static let tickMilliseconds: Double = 5 * 60 * 1000
    /// Presses this close together are one.
    public static let togetherMilliseconds: Double = 10 * 1000
    /// How long a line is kept.
    public nonisolated static let keptMilliseconds: Double = 30 * 24 * 60 * 60 * 1000
    /// The most lines kept for one book: more than eighty hours of listening.
    public nonisolated static let mostPerBook = 1000

    /// A row that may yet be added to: the skip or the jump just made.
    private final class Row {
        var event: HistoryEvent
        init(_ event: HistoryEvent) { self.event = event }
    }

    /// What one book was last heard doing.
    private struct Book {
        var isPlaying = false
        var lastAt: Double?
        var lastProgress: Double?
        var move: Row?
    }

    private let store: (String) -> LibraryStore?
    private let keeping: () -> HistoryKeeping
    private let now: () -> Double
    private let onChange: (String) -> Void
    private var books: [String: Book] = [:]
    private var tail: Task<Void, Never>?

    /// - Parameters:
    ///   - store: where a book's lines are kept: the server's own file for a
    ///     server's book, the device's for the reader's own. Nil when there is
    ///     none, and then nothing is kept.
    ///   - keeping: what the reader has chosen to have kept, read each time.
    ///   - now: the time, in milliseconds since 1970.
    ///   - onChange: told once a book's lines have changed, for a list on
    ///     screen.
    public init(
        store: @escaping (_ bookUUID: String) -> LibraryStore?,
        keeping: @escaping () -> HistoryKeeping,
        now: @escaping () -> Double = ProgressService.now,
        onChange: @escaping (_ bookUUID: String) -> Void = { _ in },
    ) {
        self.store = store
        self.keeping = keeping
        self.now = now
        self.onChange = onChange
    }

    // MARK: - What the reader did

    public func started(_ bookUUID: String, mode: HistoryMode, source: HistorySource, at place: HistoryPlace) {
        guard books[bookUUID]?.isPlaying != true else { return }
        books[bookUUID, default: Book()].isPlaying = true
        keep(HistoryEvent(bookUUID: bookUUID, at: now(), kind: .started, place: place, mode: mode, source: source))
    }

    public func paused(_ bookUUID: String, mode: HistoryMode, source: HistorySource, at place: HistoryPlace) {
        guard books[bookUUID]?.isPlaying == true else { return }
        books[bookUUID]?.isPlaying = false
        keep(HistoryEvent(bookUUID: bookUUID, at: now(), kind: .paused, place: place, mode: mode, source: source))
    }

    /// - Returns: to be told where that was more exactly: a page's number can
    ///   take a moment to be known.
    @discardableResult
    public func opened(_ bookUUID: String, at place: HistoryPlace) -> (HistoryPlace) -> Void {
        guard let row = keep(HistoryEvent(bookUUID: bookUUID, at: now(), kind: .opened, place: place))
        else { return { _ in } }
        return { [weak self] exactly in
            row.event.place = exactly
            self?.amend(row)
        }
    }

    public func closed(_ bookUUID: String, at place: HistoryPlace) {
        keep(HistoryEvent(bookUUID: bookUUID, at: now(), kind: .closed, place: place))
    }

    /// The place a skip is about to leave.
    ///
    /// Skips pressed one after another the same way are one: the place is the
    /// one before the first of them, and the distance all of them together.
    public func skipping(
        _ bookUUID: String, by seconds: Double, mode: HistoryMode, source: HistorySource, from place: HistoryPlace,
    ) {
        let at = now()
        if let last = books[bookUUID]?.move, let already = last.event.seconds, last.event.kind == .beforeSkip,
           (already < 0) == (seconds < 0), isTogether(bookUUID, at) {
            books[bookUUID]?.lastAt = at
            last.event.seconds = already + seconds
            amend(last)
            return
        }
        keep(HistoryEvent(
            bookUUID: bookUUID, at: at, kind: .beforeSkip, place: place, mode: mode, source: source, seconds: seconds,
        ), amendable: true)
    }

    /// The place a jump is about to leave.
    ///
    /// A jump into another chapter lands twice, on the chapter and then on the
    /// place in it, and a scrubber dragged back and forth is one search for a
    /// place: what counts is where the reader was before any of it.
    ///
    /// - Parameter destination: where to, to follow "Before going to"; nil for
    ///   a drag along the scrubber, which has no name for where it ends.
    public func moving(
        _ bookUUID: String, to destination: String?, mode: HistoryMode, source: HistorySource, from place: HistoryPlace,
    ) {
        let at = now()
        if let last = books[bookUUID]?.move, last.event.kind == .beforeMove, isTogether(bookUUID, at) {
            books[bookUUID]?.lastAt = at
            if let destination, destination != last.event.name {
                last.event.name = destination
                amend(last)
            }
            return
        }
        keep(HistoryEvent(
            bookUUID: bookUUID, at: at, kind: .beforeMove, place: place, mode: mode, source: source, name: destination,
        ), amendable: true)
    }

    private func isTogether(_ bookUUID: String, _ at: Double) -> Bool {
        at - (books[bookUUID]?.lastAt ?? 0) < Self.togetherMilliseconds
    }

    /// - Parameter seconds: how long for, or nil for the end of the chapter.
    public func sleepTimerSet(
        _ bookUUID: String, for seconds: Double?, mode: HistoryMode, source: HistorySource, at place: HistoryPlace,
    ) {
        keep(HistoryEvent(
            bookUUID: bookUUID, at: now(), kind: .sleepSet, place: place, mode: mode, source: source, seconds: seconds,
        ))
    }

    /// The timer ran out, which is also what stopped the book: that is one line
    /// and not two.
    public func sleepTimerEnded(_ bookUUID: String, mode: HistoryMode, source: HistorySource, at place: HistoryPlace) {
        guard keeping().sleepTimer else { return paused(bookUUID, mode: mode, source: source, at: place) }
        books[bookUUID, default: Book()].isPlaying = false
        keep(HistoryEvent(bookUUID: bookUUID, at: now(), kind: .sleepEnded, place: place, mode: mode, source: source))
    }

    /// Where the book is now: a line, once it has moved for five minutes with
    /// none.
    public func passing(_ bookUUID: String, mode: HistoryMode, source: HistorySource, at place: HistoryPlace) {
        let at = now()
        guard let last = books[bookUUID]?.lastAt else {
            // The first word of this book since the app started, with its
            // start not kept: five minutes from here.
            books[bookUUID, default: Book()].lastAt = at
            books[bookUUID]?.lastProgress = place.progress
            return
        }
        guard at - last >= Self.tickMilliseconds else { return }
        if let before = books[bookUUID]?.lastProgress, let progress = place.progress, abs(progress - before) < 1e-9 {
            return
        }
        keep(HistoryEvent(bookUUID: bookUUID, at: at, kind: .tick, place: place, mode: mode, source: source))
    }

    // MARK: - What the server did

    /// Another device's place took over from the one here.
    ///
    /// - Parameter before: the place it took over from, nil when there was
    ///   none.
    public func serverMoved(
        _ bookUUID: String, to place: HistoryPlace, from before: HistoryPlace?, source: HistorySource = .other,
    ) {
        let at = now()
        if let before {
            keep(HistoryEvent(bookUUID: bookUUID, at: at, kind: .placeBefore, place: before, source: source))
        }
        keep(HistoryEvent(bookUUID: bookUUID, at: at, kind: .serverPlace, place: place, source: source))
    }

    /// The server turned out to hold an older place than this device, which
    /// kept its own.
    public func keptOwnPlace(_ bookUUID: String, kept: HistoryPlace, theirs: HistoryPlace) {
        let at = now()
        keep(HistoryEvent(bookUUID: bookUUID, at: at, kind: .serverOlder, place: theirs, source: .other))
        keep(HistoryEvent(bookUUID: bookUUID, at: at, kind: .keptPlace, place: kept, source: .other))
    }

    // MARK: - Going back

    /// The reader went back to a place in the list, from this one.
    ///
    /// A voice that went with them is said to start there, by the `started`
    /// that follows: what they hear from now on is a sitting of its own.
    public func wentBack(_ bookUUID: String, from place: HistoryPlace, mode: HistoryMode, source: HistorySource) {
        keep(HistoryEvent(bookUUID: bookUUID, at: now(), kind: .wentBack, place: place, mode: mode, source: source))
        books[bookUUID, default: Book()].isPlaying = false
    }

    /// They changed their mind: the last way back never was, nor the start at
    /// the end of it.
    ///
    /// - Parameter isPlaying: whether the voice goes on, where they were
    ///   before.
    public func tookBackGoingBack(_ bookUUID: String, isPlaying: Bool) {
        books[bookUUID, default: Book()].isPlaying = isPlaying
        enqueue(bookUUID) { store in
            let lines = try await store.history(of: bookUUID)
            guard let went = lines.last(where: { $0.kind == .wentBack }) else { return }
            try await store.deleteHistory(id: went.id)
            for line in lines where line.id > went.id && line.kind == .started {
                try await store.deleteHistory(id: line.id)
            }
        }
    }

    /// Forgets the skip or jump one book, or every book, was last heard
    /// making, when its lines have been deleted.
    public func forget(_ bookUUID: String? = nil) {
        for uuid in bookUUID.map({ [$0] }) ?? Array(books.keys) { books[uuid]?.move = nil }
    }

    /// Waits for everything told so far to be on disk.
    public func settle() async {
        await tail?.value
    }

    // MARK: - Keeping

    @discardableResult
    private func keep(_ event: HistoryEvent, amendable: Bool = false) -> Row? {
        // A different line ends the skip or the jump: the next one is its own.
        books[event.bookUUID, default: Book()].move = nil
        guard keeping().keeps(event.kind) else { return nil }
        // Another device's news says nothing of when this one last wrote.
        if !Self.serversKinds.contains(event.kind) {
            books[event.bookUUID]?.lastAt = event.at
            books[event.bookUUID]?.lastProgress = event.place.progress
        }
        let row = Row(event)
        if amendable { books[event.bookUUID]?.move = row }
        enqueue(event.bookUUID) { store in
            row.event.id = try await store.addHistory(row.event)
            if event.kind == .started || event.kind == .opened {
                try await store.pruneHistory(before: event.at - Self.keptMilliseconds, perBook: Self.mostPerBook)
            }
        }
        return row
    }

    private func amend(_ row: Row) {
        enqueue(row.event.bookUUID) { store in
            if row.event.id != 0 { try await store.updateHistory(row.event) }
        }
    }

    private func enqueue(_ bookUUID: String, _ work: @escaping @MainActor (LibraryStore) async throws -> Void) {
        guard let store = store(bookUUID) else { return }
        let previous = tail
        tail = Task {
            await previous?.value
            do {
                try await work(store)
            } catch {
                // A line lost is a line lost: nothing the reader does waits on
                // it.
                IssaLog.failure("history not kept", error, ["book": bookUUID])
                return
            }
            onChange(bookUUID)
        }
    }

    private static let serversKinds: Set<HistoryEvent.Kind> = [.serverPlace, .placeBefore, .keptPlace, .serverOlder]
}
