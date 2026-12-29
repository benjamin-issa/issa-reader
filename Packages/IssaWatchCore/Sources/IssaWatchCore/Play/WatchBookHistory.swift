import Foundation
import IssaCore
import IssaPlayback
import Observation

/// Where the wearer has been in the book the Watch is playing, and the way
/// back: the iPhone's sync history, as a short list.
///
/// Kept on the Watch, beside its copy of the library, and never sent. The
/// iPhone tells the Watch's listening in its own words, from the places that
/// reach the server; this is for the wrist, where the timer was set and the
/// skip was made.
@MainActor
@Observable
public final class WatchBookHistory {
    /// How many places the list shows. A month of them is the iPhone's to
    /// show; a wrist is reached for to undo what just happened.
    public static let most = 30

    /// The newest places, newest first.
    public private(set) var moments: [HistoryMoment] = []

    /// Whether there is a list to open: it is kept, and there is somewhere to
    /// keep it. A Watch with no sign-in has no library to keep it in.
    public var isOffered: Bool { keeps && store != nil }

    /// The iPhone's "Keep sync history", which the Watch's settings carry.
    private var keeps = true
    private var store: LibraryStore?
    /// Whether the book is being taken back to a place here: the move that
    /// makes is not the wearer's.
    @ObservationIgnored private var isGoingBack = false
    @ObservationIgnored private let bookID: String
    /// Where the book is now.
    @ObservationIgnored private let place: @MainActor () -> HistoryPlace?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private(set) lazy var recorder = HistoryRecorder(
        store: { [weak self] _ in self?.store },
        keeping: { [weak self] in HistoryKeeping(keeps: self?.keeps ?? false) },
        now: { [now] in (now().timeIntervalSince1970 * 1000).rounded() },
        onChange: { [weak self] _ in Task { await self?.read() } })

    init(bookID: String, now: @escaping @MainActor () -> Date, place: @escaping @MainActor () -> HistoryPlace?) {
        self.bookID = bookID
        self.now = now
        self.place = place
    }

    /// The book has opened with this library behind it, or the Watch has
    /// signed in or out with the book open: from here on its lines are kept
    /// there, and with none nowhere. What was told before is on disk by the
    /// time this returns, so that a library let go of is written to no more.
    func begin(in store: LibraryStore?, settings: WatchSettings) async {
        if self.store !== store {
            self.store = store
            await recorder.settle()
            recorder.forget(bookID)
        }
        await follow(settings)
    }

    /// What the iPhone's Sync history page last said: whether to keep any,
    /// and what to forget.
    public func follow(_ settings: WatchSettings) async {
        keeps = settings.keepsHistory.value
        let cleared = Double(settings.historyClearedAt.value)
        if cleared > 0, let store {
            await recorder.settle()
            try? await store.pruneHistory(before: cleared, perBook: HistoryRecorder.mostPerBook)
            recorder.forget(bookID)
        }
        await read()
    }

    private func read() async {
        let events = (try? await store?.history(of: bookID)) ?? []
        moments = Array(HistorySessions.of(events).flatMap(\.moments).prefix(Self.most))
    }

    func playingChanged(_ isPlaying: Bool) {
        guard !isGoingBack, let place = place() else { return }
        if isPlaying {
            recorder.started(bookID, mode: .listening, source: .device, at: place)
        } else {
            recorder.paused(bookID, mode: .listening, source: .device, at: place)
        }
    }

    func aboutToMove(_ move: ListenerMove) {
        guard !isGoingBack, let place = place() else { return }
        switch move {
        case let .skip(seconds):
            recorder.skipping(bookID, by: seconds, mode: .listening, source: .device, from: place)
        case let .chapter(title):
            recorder.moving(
                bookID, to: ChapterNaming.isDisplayable(title) ? title : "another chapter",
                mode: .listening, source: .device, from: place)
        case .scrub:
            recorder.moving(bookID, to: nil, mode: .listening, source: .device, from: place)
        }
    }

    /// The book opened at another device's place, and not at the Watch's own.
    func pickedUp(from own: HistoryPlace) {
        guard let place = place() else { return }
        recorder.serverMoved(bookID, to: place, from: own)
    }

    /// The book has gone on playing.
    func passing() {
        guard let place = place() else { return }
        recorder.passing(bookID, mode: .listening, source: .device, at: place)
    }

    public func sleepTimerSet(_ mode: SleepTimer.Mode) {
        guard let place = place() else { return }
        let seconds: Double? = if case let .duration(seconds) = mode { seconds } else { nil }
        recorder.sleepTimerSet(bookID, for: seconds, mode: .listening, source: .device, at: place)
    }

    /// The timer ran out. Said before the book is stopped for it, so that the
    /// two are one line.
    public func sleepTimerEnded() {
        guard let place = place() else { return }
        recorder.sleepTimerEnded(bookID, mode: .listening, source: .device, at: place)
    }

    /// Runs a move back to a place in the list, and keeps the place it left.
    ///
    /// - Parameter move: answers whether the book went there.
    /// - Returns: the same.
    func goingBack(isPlaying: @MainActor () -> Bool, _ move: @MainActor () async -> Bool) async -> Bool {
        let from = place()
        isGoingBack = true
        let went = await move()
        isGoingBack = false
        guard went, let from else { return went }
        recorder.wentBack(bookID, from: from, mode: .listening, source: .device)
        if isPlaying() { playingChanged(true) }
        return true
    }

    /// Waits for everything told so far to be on disk, and shown. For tests.
    func settle() async {
        await recorder.settle()
        await read()
    }
}

/// A line of the Watch's list: a place, and under it what happened there and
/// when.
public struct WatchHistoryLine: Identifiable, Equatable, Sendable {
    public let id: Int64
    /// "Ch. 11 · 4:12".
    public let place: String
    /// "Sleep timer set, 30 min · 10:57 PM", or the time alone.
    public let detail: String

    /// - Parameter clock: a time of day as the Watch writes one.
    public init(_ moment: HistoryMoment, clock: (Date) -> String) {
        id = moment.id
        place = HistoryWords.place(moment.place)
        let what = HistoryWords.title(of: moment)
        detail = [what, clock(Date(timeIntervalSince1970: moment.at / 1000))]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
