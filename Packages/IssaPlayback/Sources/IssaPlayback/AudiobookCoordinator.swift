import AVFoundation
import Foundation
import IssaCore
import Observation

/// Plays a plain audiobook: many files, presented as one continuous book.
///
/// A readaloud has a SMIL timeline to drive it; an audiobook has only a list of
/// tracks, so this builds the same virtual book clock from track durations —
/// one scrubber across the whole book, chapter navigation that knows where the
/// boundaries are, and a position that means something when it is written back
/// to the server as a fraction of the book rather than of a file.
@Observable
@MainActor
public final class AudiobookCoordinator {
    public enum Source: Sendable {
        /// Tracks streamed from the server, authenticated by cookie.
        case streaming(base: URL, cookies: [HTTPCookie])
        /// A file already on disk, played whole.
        case local(URL)
        /// One file per track, keyed by `Track.href` — the archive path the
        /// media overlay names and `AudioAnchor` carries.
        ///
        /// `.local` cannot stand in: it hands the *same* URL to every track, so
        /// a manifest synthesised over a book's hundred and seventy-six
        /// narration chunks would play chunk one under every one of them while
        /// the book clock counted on regardless.
        case files([String: URL])
    }

    /// What became of an attempt to put the audio somewhere.
    ///
    /// Three outcomes, because a `Bool` had two and the middle one was being
    /// silently rounded into the wrong neighbour. `load` can end in any of
    /// them — no such track, no file behind the href, or a newer load that took
    /// over while this one was awaiting AVFoundation — and `false` said the same
    /// word for all three. The two that matter are opposites: one is a book that
    /// will not play and has to be reported, the other is this call losing a
    /// race it was never going to win, where the *correct* response is to keep
    /// quiet and let the winner get on with it.
    ///
    /// Deliberately not `Bool?`, which would have left `nil` quietly meaning
    /// "superseded" at five call sites, and deliberately not `throws`: a thrown
    /// error invites `try?`, which collapses straight back into the two-way loss
    /// this exists to undo. The precedent is `AppModel.ListeningAttachment`,
    /// which draws the same three lines one layer up and for the same reason.
    public enum MoveOutcome: Equatable, Sendable {
        /// The audio is where it was asked to be, and this call owns the state.
        case landed
        /// There is no audio behind the place that was asked for — a time that
        /// names no track, or a `.files` track whose chunk is not on disk. The
        /// one outcome worth telling a listener about.
        case unplayable
        /// A newer load took over while this one was suspended, and owns the
        /// player and the clock now.
        ///
        /// **Not a refusal.** Nothing may pause, tear down, or say the book
        /// would not play on the strength of this: the audio is fine, it is
        /// simply somewhere else, because something asked for somewhere else.
        case superseded
    }

    public let manifest: AudiobookManifest
    public let player: AudioPlayer
    public private(set) var trackIndex = 0
    /// Seconds into the whole book, not into the current file.
    public private(set) var bookTime: TimeInterval = 0

    /// The places in this book a listener would call chapters.
    ///
    /// Not the tracks. For the server's own upload the two coincide and this is
    /// built from the track list, which is exactly today's behaviour; for a
    /// manifest synthesised over a read-along's narration chunks a chapter
    /// starts wherever the overlay says, which is usually part-way into a file.
    /// Everything that shows a chapter — Now Playing, the scrubber, CarPlay's
    /// Up Next, the sleep timer's "end of chapter" — reads this rather than
    /// `trackIndex`.
    public let chapters: [AudiobookChapter]
    /// Which of them is playing.
    public private(set) var chapterIndex = 0
    /// Where each chapter begins on the book clock. Computed once: it is read
    /// on every tick, and `startTime(ofTrackAt:)` reduces over a computed
    /// filter.
    ///
    /// **Strictly ascending**, which is a promise the chapter list itself does
    /// not make. An overlay that revisits a chunk gives a later chapter an
    /// earlier track — `ChunkManifest.fileOrder` records each file at its first
    /// appearance and must, or one file would answer to two stretches of book
    /// clock — and starts of `[0, 9, 5]` broke every reader of them at once:
    /// the binary search below returned chapter one for a time inside chapter
    /// three, `chapterSpan` computed `5 - 9` and handed the scrubber the whole
    /// book instead, and `nextChapter()` seeked *backwards* and marked it
    /// `.chosen`, the one origin `PositionGuard` never refuses.
    private let chapterStarts: [TimeInterval]
    /// How many loads are between choosing a track and having loaded it.
    ///
    /// A load moves `trackIndex` and `bookTime` before it awaits, and the
    /// player's periodic observer keeps firing across the change with the *old*
    /// item's time. Announcing a chapter off that arithmetic is announcing one
    /// the listener is not in, so the clock is ignored until the load settles.
    ///
    /// Internal rather than private so a test can see the window it opens.
    var loadsInFlight = 0
    /// How many seeks are between the clock moving and the audio following it.
    ///
    /// `loadsInFlight`'s twin, for the branch that loads nothing: a scrub
    /// inside the current file never reaches `load`, so nothing counted it,
    /// and the player's periodic observer keeps firing across the await.
    ///
    /// The clock and the chapter are set before that await — see
    /// `seek(toBookTime:)` — which already makes a sample carrying the *post*-
    /// seek time harmless. This is for the one carrying a *pre*-seek time: it
    /// drags the announced chapter back to where the scrub started, which fires
    /// nothing on its own because going backwards is never an ending, and then
    /// the next honest sample reads that as an advance and hands the sleep
    /// timer an "end of chapter" in the middle of a deliberate skip.
    ///
    /// Internal rather than private so a test can see the window it opens.
    var seeksInFlight = 0

    /// Called from inside a seek, once, while `seeksInFlight` is still up.
    ///
    /// A test seam, nil on every path a listener can reach, and the only honest
    /// way to *state* that window rather than race for it. The tests that cover
    /// it used to enqueue a task on the main actor before the seek and trust it
    /// to run at the seek's own suspension point — but there is no suspension
    /// point when the item the player holds never loaded. `AVPlayer` calls such
    /// a seek's completion handler straight back on the calling thread, and a
    /// continuation resumed before its task reaches the suspend point does not
    /// suspend the task at all. The tasks then waited for a counter that had
    /// already come down, and waited for ever, at full CPU, naming no test.
    ///
    /// Spent when it fires, which is load-bearing twice: a second scrub made
    /// from inside it — the thing one of those tests is about — cannot re-enter
    /// it and recurse, and a closure stored here that captured this object
    /// stops holding it the moment it has been used.
    ///
    /// The `await` below sits inside an `if let`, so a shipping build adds no
    /// suspension point and no behaviour.
    var whileSeeking: (@MainActor () async -> Void)?

    /// `whileSeeking`'s twin for the other window, called once the track, the
    /// clock and the chapter have all moved and before the player has been
    /// asked to open anything — which is the state a load is judged on, and the
    /// state a superseded load has not yet returned from.
    var whileLoading: (@MainActor () async -> Void)?

    /// Called when the playing chapter changes, for Now Playing and the UI.
    ///
    /// Carries the chapter index, which is an index into `chapters` and no
    /// longer a track index — the two differ the moment a chapter starts
    /// mid-file.
    public var onChapterChange: ((Int) -> Void)?
    /// Called only when a chapter *ended* — the audio ran off the end of one
    /// chapter into the next under the listener. Not for a chapter the listener
    /// picked, nor a scrub that crossed a boundary.
    ///
    /// A chapter, not a file. A book played from its own narration chunks
    /// crosses a file boundary every couple of minutes; only some of those are
    /// chapter boundaries, and only some chapter boundaries are file boundaries
    /// at all — see `AudiobookChapter`.
    ///
    /// The sleep timer's "end of chapter" hangs off this and nothing else.
    /// It used to hang off `onChapterChange`, which every track load fires,
    /// so picking a chapter from the list stopped the book and disarmed the
    /// timer. The read-along coordinator draws the same line.
    public var onChapterChangeObserved: (() -> Void)?
    public var onBeforeMove: ((ListenerMove) -> Void)?

    private let source: Source

    /// - Parameter chapters: where this book's chapters start. Empty — the
    ///   default, and what every caller playing the server's own manifest
    ///   passes — means one chapter per playable track, named as the manifest
    ///   names it, which is what this class did before chapters and tracks
    ///   could differ. An entry naming a track this manifest does not have is
    ///   dropped rather than trusted: the chapter list and the track list are
    ///   built by different code, and an out-of-range index would trap on the
    ///   first tick. So is one that does not start after the chapter in front of
    ///   it — see `chapterStarts`.
    public init(
        manifest: AudiobookManifest,
        source: Source,
        chapters: [AudiobookChapter] = [],
        player: AudioPlayer = AudioPlayer(),
    ) {
        self.manifest = manifest
        self.source = source
        self.player = player

        let playable = manifest.playableTracks
        let inRange = chapters.filter { playable.indices.contains($0.trackIndex) }
        let candidates = inRange.isEmpty
            ? playable.enumerated().map { index, track in
                AudiobookChapter(title: manifest.title(of: track, at: index), trackIndex: index)
            }
            : inRange
        // One at a time, keeping only the chapters that move the clock forward.
        // Not a fallback to one chapter per track: a book with one bad boundary
        // still has forty good ones, and throwing them away would cost the
        // listener every chapter marker to fix a marker they never asked for.
        var kept: [AudiobookChapter] = []
        var starts: [TimeInterval] = []
        for chapter in candidates {
            let start = manifest.startTime(ofTrackAt: chapter.trackIndex) + chapter.offset
            guard start.isFinite, starts.last.map({ start > $0 }) ?? (start >= 0) else {
                IssaLog.warning("chapter does not start after the one before it", [
                    "chapter": String(kept.count),
                    "start": String(format: "%.1f", start),
                    "previousStart": String(format: "%.1f", starts.last ?? 0),
                ])
                continue
            }
            kept.append(chapter)
            starts.append(start)
        }
        self.chapters = kept
        chapterStarts = starts

        player.onTimeUpdate = { [weak self] time in
            guard let self, time.isFinite else { return }
            let candidate = manifest.startTime(ofTrackAt: trackIndex) + time
            // Belt as well as braces. The book clock is what Now Playing
            // publishes and what every skip is measured from, so nothing
            // non-finite may enter it — a single NaN latched here and never
            // cleared itself.
            guard candidate.isFinite else { return }
            bookTime = candidate
            syncChapter(fromTick: true)
        }
        // Tracks are contiguous: the end of one is the start of the next, and a
        // listener should hear no seam at a chapter boundary.
        player.onFinishedFile = { [weak self] in
            guard let self else { return }
            Task { await self.advance() }
        }
    }

    public var tracks: [AudiobookManifest.Track] { manifest.playableTracks }

    /// Where the audiobook is, in terms the read-along engine can also act on.
    ///
    /// The other half of `AudioAnchor`'s bridge — see `ReadalongCoordinator`'s
    /// property of the same name. A track and an offset into it, which is what
    /// this engine natively knows and what the media overlay can be matched
    /// against, so the two clocks never have to be converted by arithmetic.
    public var currentAnchor: AudioAnchor? {
        // Nothing has been loaded, so there is nowhere to name. `trackIndex` is
        // zero from birth and `bookTime` with it, so without this a coordinator
        // that never played a note answered "chunk one, offset zero" — which is
        // the ordinary outcome when the `.files` source refuses a chunk, and
        // which `ListeningHandoff.Skip.noAnchor`'s own doc already claims is
        // impossible. `ReadalongCoordinator.currentAnchor` makes that promise
        // through `activeEntry`; this is the same promise, through the one
        // thing that says a file was actually opened. `attachListening` reads
        // the same property for the same reason.
        guard player.currentAudioHref != nil else { return nil }
        let all = tracks
        guard all.indices.contains(trackIndex) else { return nil }
        let start = manifest.startTime(ofTrackAt: trackIndex)
        // Derived from the book clock rather than read off the player, so it
        // agrees with whatever this coordinator last published — the player's
        // own time is per-item and briefly zero across a track change.
        let within = bookTime - start
        guard within.isFinite else { return nil }
        return AudioAnchor(
            audioHref: all[trackIndex].href,
            offset: within,
            writtenAt: Date().timeIntervalSince1970,
        )
    }
    public var totalDuration: TimeInterval { manifest.totalDuration }
    public var isEmpty: Bool { tracks.isEmpty }

    /// Fraction of the whole book, for a scrubber and for the saved position.
    public var progress: Double {
        guard totalDuration > 0, bookTime.isFinite else { return 0 }
        // An explicit gate, not incidental comparison semantics: Swift's
        // min/max return the other operand when a comparison with NaN is false,
        // so `min(max(NaN, 0), 1)` is NaN, not 0.
        return min(max(bookTime / totalDuration, 0), 1)
    }

    /// The current chapter's extent on the book clock.
    ///
    /// The chapter, not the file it happens to start in: a scrubber scoped to
    /// the chapter runs from one chapter marker to the next, and on a
    /// synthesised manifest a chapter spans several chunks and begins inside
    /// one. Cached against the chapter index because a scrubber asks for this
    /// on every tick and the arithmetic below allocates.
    private var cachedChapterSpan: (index: Int, start: TimeInterval, duration: TimeInterval)?

    public var chapterSpan: (start: TimeInterval, duration: TimeInterval)? {
        let index = chapterIndex
        guard chapters.indices.contains(index) else { return nil }
        if let cached = cachedChapterSpan, cached.index == index {
            return (cached.start, cached.duration)
        }
        let start = chapterStarts[index]
        // The next chapter's start, or the end of the book for the last one.
        let end = chapterStarts.indices.contains(index + 1)
            ? chapterStarts[index + 1]
            : totalDuration
        let duration = end - start
        guard duration > 0 else { return nil }
        cachedChapterSpan = (index, start, duration)
        return (start, duration)
    }

    public var chapterTitle: String {
        guard chapters.indices.contains(chapterIndex) else { return "" }
        return chapters[chapterIndex].title
    }

    /// The chapter playing at a point on the book clock: the last one that
    /// starts at or before it. Binary search, because a tick asks per second.
    private func chapterIndex(atBookTime time: TimeInterval) -> Int {
        guard !chapterStarts.isEmpty else { return 0 }
        var low = 0
        var high = chapterStarts.count - 1
        var result = 0
        while low <= high {
            let mid = (low + high) / 2
            if chapterStarts[mid] <= time {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }

    /// Brings the announced chapter into line with the book clock.
    ///
    /// - Parameter fromTick: whether this came from the player's clock rather
    ///   than from a load or a seek. **A tick may never move into a later
    ///   file.** Every duration a media overlay can offer is an estimate — the
    ///   last clip ends a beat before the file does — so a stated duration
    ///   shorter than the real one leaves the clock running past the track
    ///   boundary while that same file is still playing, and the listener would
    ///   be told the next chapter had begun before a word of it was spoken.
    ///   Only `advance()` moves between files, so only `advance()` may announce
    ///   a chapter that lives in the next one.
    ///
    ///   It also decides whether the in-flight counters apply. They exist to
    ///   ignore *the player's clock* while it is describing somewhere the
    ///   listener is not — mid-load it describes neither the old file nor the
    ///   new one, mid-seek neither where the listener was nor where they asked
    ///   to go. The other caller is the thing that moved the clock, so there is
    ///   nothing about it to disbelieve, and the guard used to swallow it: the
    ///   second of two overlapping scrubs published nothing because the first
    ///   was still counted, the clock crossed a chapter boundary with
    ///   `chapterIndex` left behind, and the next honest sample read that as an
    ///   advance and handed the sleep timer an "end of chapter" mid-burst.
    ///
    ///   The asymmetry is the safe direction. A suppressed steer leaves the
    ///   chapter stale for a tick to misread as an ending; an extra steer during
    ///   a load is one redundant Now Playing rebuild, which the landing load
    ///   corrects a moment later — and this path can never reach
    ///   `onChapterChangeObserved`, so the sleep timer cannot hear it either way.
    private func syncChapter(fromTick: Bool) {
        var index = chapterIndex(atBookTime: bookTime)
        if fromTick {
            guard loadsInFlight == 0, seeksInFlight == 0 else { return }
            while index > 0, chapters[index].trackIndex > trackIndex { index -= 1 }
        }
        guard index != chapterIndex else { return }
        let advanced = index > chapterIndex
        chapterIndex = index
        onChapterChange?(index)
        // A chapter that *ended* under the listener, which is the one thing the
        // sleep timer waits for. Going backwards is a scrub, not an ending.
        if fromTick, advanced { onChapterChangeObserved?() }
    }

    // MARK: - Playback

    /// Starts, or resumes, at a fraction of the whole book.
    ///
    /// Clears no steering latch on the way out, and never did anything useful by
    /// clearing one. The `defer { steeredAt = false }` that stood here was
    /// function-scoped in an `async` method, so it fired after both awaits — and
    /// nothing reachable from this method has ever *set* the latch, back to the
    /// commit that introduced it. Its only reachable effect was destroying a
    /// latch that a `play(chapter:)` or `skip(by:)` running concurrently had
    /// set, which turns a place the listener named into ordinary drift for
    /// `PositionGuard` to second-guess. The contract it was standing in for —
    /// resuming is the app choosing a place, not the listener — is kept by
    /// `seek(toBookTime:)` simply not latching, which is where it belongs.
    @discardableResult
    public func start(atProgress progress: Double = 0) async -> MoveOutcome {
        // See ReadalongCoordinator: a NaN survived the inline clamp and was
        // then written back as a chosen position.
        guard let place = progress.asProgression else { return .unplayable }
        // Not `play()` regardless. With one file per track a missing chunk is a
        // real outcome — a half-deleted extraction, a book whose download went
        // while it sat paused — and calling play on a player holding nothing
        // leaves a book that claims to be playing in silence, which is what the
        // fifteen-second writer then persists progress against.
        //
        // `.landed` and nothing else, so `.superseded` does not play either: the
        // newer load owns the player, and pressing play from here would start
        // audio at a place this call no longer has any say over.
        //
        // And not over a pause that landed while the file opened: the
        // listener's last word stands. See `AudioPlayer.pauseCount`.
        let token = player.beginStart()
        let outcome = await seek(toBookTime: totalDuration * place)
        guard outcome == .landed else { return outcome }
        player.playAfterStart(token)
        return outcome
    }

    /// - Returns: what became of it. See `MoveOutcome`, and note that
    ///   `.superseded` means the audio is fine and somewhere else, not that this
    ///   book would not play.
    @discardableResult
    public func seek(toBookTime time: TimeInterval) async -> MoveOutcome {
        guard let (index, offset) = manifest.locate(bookTime: time) else { return .unplayable }
        return await seek(toTrack: index, offset: offset)
    }

    /// The same move, for a caller that already knows the track and the offset
    /// and has no reason to say it in book seconds first.
    ///
    /// A chapter is stored as a track and an offset into it — that is what
    /// `AudiobookChapter` *is* — so restarting one by converting it to a book
    /// time and asking `locate` to convert it back is a round trip through
    /// arithmetic that can only lose. `play(chapter:)` already addresses a
    /// chapter this way; this is the same address for the branch that stays in
    /// the file it is already playing.
    @discardableResult
    private func seek(toTrack index: Int, offset requested: TimeInterval) async -> MoveOutcome {
        // Never exactly onto the end of the book. `locate` answers a time at or
        // past the end with the last track at its full duration, so a skip in
        // the last half minute, a scrub to the far end of the bar, or resuming a
        // finished book all seeked onto the end of the file and restored the
        // rate. Whether AVFoundation then reports the end is the one thing the
        // read-along declines to rely on — see its `endOfEntryMargin` — and
        // this engine had no counterpart: without that report `advance()`
        // never runs and `isPlaying` stays true over a stopped player. Landing
        // a hair short lets the file play out and the book end the ordinary way.
        var offset = requested
        if index == tracks.count - 1, let duration = tracks[index].duration {
            offset = min(offset, max(0, duration - ReadalongCoordinator.endOfEntryMargin))
        }
        if index != trackIndex || player.currentAudioHref == nil {
            // `load` sets the clock and the chapter itself, and is the only one
            // of the two branches that can decline.
            return await load(track: index, startAt: offset)
        }
        // Both BEFORE the await, for the reason `load` corrects its own clock
        // before one: the player's periodic observer keeps firing across the
        // seek, and a tick that lands mid-seek is answered against whatever
        // this coordinator has already published. Left until afterwards, the
        // post-seek time arrived while the chapter was still the pre-seek one,
        // so the tick — not the scrub — announced the crossing, `advanced` was
        // true, and a deliberate skip reached the sleep timer as "the chapter
        // ended" and paused the book mid-skip.
        bookTime = manifest.startTime(ofTrackAt: index) + offset
        // A scrub inside one file can still cross a chapter boundary — chunks
        // are cut by silence, chapters by the book — but crossing one this way
        // is the listener steering, not a chapter ending.
        syncChapter(fromTick: false)
        // And the clock ignored for the length of the seek, exactly as it is
        // for the length of a load. Belt as well as braces: the lines above
        // answer the sample that arrives holding the new time, this one the
        // sample that arrives still holding the old. Counted rather than
        // flagged, because two scrubs in a burst overlap and the second must
        // not reopen the clock while the first is still in flight.
        seeksInFlight += 1
        defer { seeksInFlight -= 1 }
        await player.seek(to: offset)
        // Still inside the window: the engine has been asked and the counter is
        // not down yet, which is where a sample generated before the seek
        // arrives — the observer's cadence is a second, and a seek is not.
        // After the engine call rather than before it, because the overlapping
        // -scrub test issues its second seek from here and a drag really does
        // reach the player in that order.
        if let hook = whileSeeking {
            whileSeeking = nil
            await hook()
        }
        return .landed
    }

    /// Set when the listener steered, cleared when the answer is read.
    ///
    /// The fifteen-second position writer is a timer and cannot know a scrub
    /// happened, so the coordinator — which owns every seek entry point —
    /// records it instead. Deliberately not set by `start(atProgress:)`: resuming
    /// a book is the app choosing a place, not the listener.
    ///
    /// Set once the move has *landed*, never on the way in. Every entry point
    /// below can decline after being asked — a chapter index the book does not
    /// have, a `.files` track whose chunk is missing, a clock with no duration
    /// behind it — and a latch set first survives the refusal. The writer then
    /// labels the next tick `.chosen`, and `PositionGuard`'s `.chosen` branch
    /// re-baselines the high-water mark to the candidate and clears
    /// `awaitingChoice` unconditionally: a chapter tap that produced no audio
    /// released the hold protecting a part-read novel and wrote roughly zero
    /// over it. Latching afterwards costs at most one tick — a scrub that lands
    /// while the writer is mid-flight is read as `.chosen` fifteen seconds
    /// later instead of now — and that is a delay, not a loss.
    ///
    /// `.superseded` does not latch it either, and that is right rather than an
    /// oversight. The latch means "the position that is about to be persisted
    /// was named by the listener" — and under supersession this call did not
    /// determine that position at all. The load that overtook it did, and
    /// latches for itself if whoever asked for it was the listener.
    private var steeredAt: Bool = false

    /// Whether the listener has steered since this was last asked.
    public func consumeSteering() -> Bool {
        defer { steeredAt = false }
        return steeredAt
    }

    /// Latched only if the seek actually landed — see `steeredAt`. A
    /// non-progression is refused a line below, and a refusal that still
    /// counted as steering is a position the guard is not allowed to question.
    public func seek(toProgress progress: Double) async {
        // See ReadalongCoordinator: a NaN survived the inline clamp and was
        // then written back as a chosen position.
        guard let place = progress.asProgression else { return }
        onBeforeMove?(.scrub)
        if await seek(toBookTime: totalDuration * place) == .landed { steeredAt = true }
    }

    /// Latched after the load, not before it — see `steeredAt`. Both refusals
    /// here are ordinary: CarPlay's Up Next can outlive a chapter list that has
    /// been rebuilt, and a `.files` track whose chunk was deleted under a paused
    /// book declines every time.
    public func play(chapter index: Int) async {
        guard chapters.indices.contains(index) else { return }
        let chapter = chapters[index]
        onBeforeMove?(.chapter(chapter.title))
        // Into the chapter's own start, which on a synthesised manifest is part
        // of the way into its chunk. Loading the track at zero would land the
        // listener at the end of the *previous* chapter.
        let token = player.beginStart()
        guard await load(track: chapter.trackIndex, startAt: chapter.offset) == .landed
        else { return }
        steeredAt = true
        // Not over a pause that landed while the file opened.
        player.playAfterStart(token)
    }

    /// Moves a whole chapter, or back to the start of this one.
    ///
    /// Restarting the current chapter when a few seconds in is what every audio
    /// player does, and what a listener who taps "previous" by reflex means.
    public func nextChapter() async {
        // Refuse at the end rather than clamp. `min` on the last track resolved
        // to the *current* track, restarting it at zero — and because
        // `play(chapter:)` marks the move as steered, the position writer sent
        // that backwards jump to the server as `.chosen`, the one origin
        // PositionGuard never refuses. The read-along's `moveChapter` already
        // refuses at the boundary; this is the same contract.
        guard chapters.indices.contains(chapterIndex + 1) else { return }
        await play(chapter: chapterIndex + 1)
    }

    /// Latched by whichever branch lands — see `steeredAt`. The restart branch
    /// reports for itself; the other delegates to `play(chapter:)`, which
    /// latches on its own load.
    public func previousChapter() async {
        guard chapterStarts.indices.contains(chapterIndex) else { return }
        let start = chapterStarts[chapterIndex]
        // Measured against the chapter's start on the book clock, not against
        // the player's position in the file. A chapter that begins mid-chunk is
        // already several seconds into its file when it starts, so the player's
        // own clock would report "well into this chapter" the instant it began
        // and "previous" would restart a chapter nobody had heard yet.
        if bookTime - start > 3 {
            // Addressed the way `play(chapter:)` addresses one — the chapter's
            // own track and offset — rather than by handing its start back
            // through the book clock. `chapterStarts` is built from exactly that
            // pair, so the round trip could only ever agree with itself or lose.
            let chapter = chapters[chapterIndex]
            onBeforeMove?(.chapter(chapter.title))
            if await seek(toTrack: chapter.trackIndex, offset: chapter.offset) == .landed {
                steeredAt = true
            }
        } else {
            await play(chapter: max(chapterIndex - 1, 0))
        }
    }

    /// Skips within the book rather than within the file, so a skip near a
    /// chapter boundary crosses it instead of stopping dead at the edge.
    ///
    /// Latched only once the seek lands — see `steeredAt`. A book with no
    /// playable track at all reaches the lock screen anyway, because a start
    /// that produced no audio leaves the coordinator installed, and its skip
    /// button used to report a chosen position for a book holding nothing.
    public func skip(by delta: TimeInterval) async {
        // Refuse rather than guess. With a non-finite clock the clamp below
        // collapsed to exactly 0, so both rewind and fast-forward threw the
        // listener back to the start of the book — and the position writer then
        // persisted that zero.
        guard bookTime.isFinite, totalDuration > 0 else { return }
        onBeforeMove?(.skip(delta))
        if await seek(toBookTime: max(0, min(bookTime + delta, totalDuration))) == .landed {
            steeredAt = true
        }
    }

    /// Applies a mapped control action, so the lock screen, headphones, CarPlay
    /// and steering-wheel buttons all funnel through one place.
    public func perform(_ action: PlaybackAction, using map: CommandMap) async {
        // The lock screen, the car, headphones and the in-app controls all come
        // through here; which one stopped the book has to be in the log.
        IssaLog.info("playback command", ["action": String(describing: action)])
        switch action {
        case .playPause:
            if player.isPlaying { player.pause() } else { await resume() }
        case .skipForward:
            await skip(by: map.skipForwardInterval)
        case .skipBackward:
            await skip(by: -map.skipBackwardInterval)
        case .nextChapter:
            await nextChapter()
        case .previousChapter:
            await previousChapter()
        // An audiobook has no sentence or paragraph structure to step through,
        // so those map to the nearest thing that exists rather than doing
        // nothing at all when a wheel button is pressed in the car.
        case .nextSentence, .nextParagraph:
            await skip(by: map.skipForwardInterval)
        case .previousSentence, .previousParagraph:
            await skip(by: -map.skipBackwardInterval)
        // Chosen, not merely set, so the speed is remembered — see
        // `AudioPlayer.choose(rate:)`.
        case .speedUp:
            player.choose(rate: Float(PlaybackRate.clamped(Double(player.rate) + PlaybackRate.step)))
        case .speedDown:
            player.choose(rate: Float(PlaybackRate.clamped(Double(player.rate) - PlaybackRate.step)))
        // Discrete on purpose, never a toggle: the system sends these when it
        // has already decided which one it means, and its idea of the state —
        // the published rate — can lag `isPlaying` through a stall.
        case .play:
            await resume()
        case .pause:
            player.pause()
        case .sleepTimer, .none:
            break
        }
    }

    /// Carries on from where the book is: every remote "play".
    ///
    /// When the track the player holds would not play, the press reopens the
    /// book's place rather than calling `AudioPlayer.play()`, which refuses a
    /// dead item — a stream whose request failed can work a minute later, and
    /// a press that only ever played over silence never found out.
    ///
    /// - Returns: what became of the reopening, or nil when there was nothing
    ///   to reopen and the player was simply asked to play.
    @discardableResult
    public func resume() async -> MoveOutcome? {
        guard player.itemHasFailed, tracks.indices.contains(trackIndex) else {
            player.play()
            return nil
        }
        let offset = max(0, bookTime - manifest.startTime(ofTrackAt: trackIndex))
        let token = player.beginStart()
        let outcome = await seek(toTrack: trackIndex, offset: offset.isFinite ? offset : 0)
        if outcome == .landed { player.playAfterStart(token) }
        return outcome
    }

    // MARK: - Plumbing

    private func advance() async {
        guard trackIndex + 1 < tracks.count else {
            // The end of the book: stopped, and the audio route given back so
            // whatever the book interrupted can resume.
            player.endSession()
            return
        }
        let before = chapterIndex
        guard await load(track: trackIndex + 1, startAt: 0, fileChange: true) == .landed else { return }
        // Only when the *chapter* changed, not whenever a file did. A book
        // synthesised over narration chunks crosses a file boundary every couple
        // of minutes and a chapter boundary every half hour; telling the sleep
        // timer that the first was the second ended the book at the next chunk,
        // which is nowhere a listener would have chosen to stop.
        if chapterIndex != before { onChapterChangeObserved?() }
        // Only if the boundary left it playing. An "end of chapter" sleep
        // timer pauses in the call above, and an unconditional play() here
        // undid that pause in the same turn, after the timer had already
        // reset itself, so the rest of the book played on into the night.
        guard player.isPlaying else { return }
        player.play(because: .nextFile)
    }

    /// - Returns: which of the three things happened. See `MoveOutcome`: there
    ///   is no audio here, or a newer load owns the state, or this one does —
    ///   and the first two used to be the same word. A load a same-track scrub
    ///   overtook has landed: its track is the one playing, and the place in it
    ///   is the scrub's.
    ///
    /// - Parameter fileChange: true when the book ran off the end of one track
    ///   and this is the next, which the player writes to the log
    ///   (`AudioPlayer.load`).
    @discardableResult
    private func load(
        track index: Int, startAt offset: TimeInterval, fileChange: Bool = false,
    ) async -> MoveOutcome {
        guard tracks.indices.contains(index) else { return .unplayable }
        let track = tracks[index]
        // Resolved before a single piece of state moves. A `.files` track with
        // no file is a refusal, not a load, and the old order — index and clock
        // first, then find something to play — would have left the coordinator
        // claiming to be in a track it never reached, with the book clock and
        // every position written from it counting through silence.
        let destination: (url: URL, cookies: [HTTPCookie])
        switch source {
        case let .streaming(base, cookies):
            // Hrefs in the manifest are relative to the listen directory.
            destination = (base.appending(path: track.href), cookies)
        case let .local(url):
            destination = (url, [])
        case let .files(files):
            guard let url = files[track.href] else {
                IssaLog.warning("audio chunk has no file", [
                    "href": track.href, "track": String(index),
                ])
                player.pause()
                return .unplayable
            }
            destination = (url, [])
        }

        // Where the book was, for a load that turns out to have nowhere to
        // go: see the `.failed` case below.
        let before = (track: trackIndex, time: bookTime, chapter: chapterIndex)

        // All three of them together, and all three BEFORE the await. The clock
        // was already corrected here — a publish during the load used to report
        // the start of the target track and silently drop the offset — but the
        // chapter was left until afterwards, and for a streaming load that is
        // one or two seconds in which `chapterIndex` names a chapter the book
        // clock is no longer inside.
        //
        // Every reader of the pair assumes `chapterIndex ==
        // chapterIndex(atBookTime: bookTime)`, so all of them were wrong at
        // once, in different ways: `chapterSpan` measured the new book time
        // against the *old* chapter's start and handed the lock-screen chapter
        // scrubber a negative elapsed or one past the end; `chapterTitle` named
        // the chapter the listener had just left, and CarPlay's Up Next
        // highlighted that row; and `nextChapter()` — which is `chapterIndex +
        // 1` — sent a second tap during the same load back to the chapter the
        // first tap had already reached.
        //
        // Assigning it here is safe rather than merely convenient: there is no
        // suspension between this and `loadsInFlight += 1`, so no tick can
        // interleave; `syncChapter`'s `guard index != chapterIndex` is reached
        // only when that counter is zero; and `advance()` captures its `before`
        // *outside* this call, so it still compares against the pre-load
        // chapter.
        trackIndex = index
        bookTime = manifest.startTime(ofTrackAt: index) + offset
        chapterIndex = chapterIndex(atBookTime: bookTime)
        loadsInFlight += 1
        defer { loadsInFlight -= 1 }
        // Inside the window and before the engine is asked, which is where the
        // lock screen samples: the track, the clock and the chapter have moved
        // and nothing has been announced yet. After the counter, so the
        // no-suspension argument above — which is about the three assignments
        // and the counter — is untouched.
        if let hook = whileLoading {
            whileLoading = nil
            await hook()
        }
        // One load at a time. Two interleaved loads left `trackIndex` and
        // `bookTime` set by whichever coroutine resumed last while the audio
        // came from whichever insert won, which is the one way the book clock
        // could genuinely disagree with the playing track.
        //
        // The player's own count says which load is the newest — every load it
        // sees comes from here, and nothing suspends between the assignments
        // above and its call — so this keeps no second count of its own. There
        // was one, `loadGeneration`, which could only ever agree with the
        // player's.
        let outcome = await player.load(
            url: destination.url, href: track.href,
            startAt: offset, cookies: destination.cookies,
            fileChange: fileChange,
        )
        switch outcome {
        case .superseded:
            // A newer load started while this one was awaiting; it owns the
            // state.
            return .superseded
        case .failed:
            // The file is there by name and will not open: a chunk deleted from
            // disk, a stream whose request failed. The same refusal as a track
            // with no file at all, said in the one word that reaches a listener
            // — this used to come back `.landed`, and the caller then pressed
            // play on silence.
            //
            // And the book put back where it was. The track, the clock and the
            // chapter moved before the await — they have to, see above — and
            // left there, Now Playing and CarPlay named a chapter with no audio
            // in it, and the fifteen-second writer persisted that place, with
            // an anchor, for a file that never loaded. Nothing has been
            // announced yet, so there is nothing to take back but the three.
            // The player holds nothing now, so the next play opens this place
            // afresh — see `resume()`.
            trackIndex = before.track
            bookTime = before.time
            chapterIndex = before.chapter
            player.pause()
            return .unplayable
        case .loaded:
            // Restated rather than trusted: the player's periodic observer
            // writes `bookTime` on every tick without consulting the counter —
            // only the chapter announcement is gated — so a sample that landed
            // during the load has left the clock describing the file being
            // replaced.
            bookTime = manifest.startTime(ofTrackAt: index) + offset
            chapterIndex = chapterIndex(atBookTime: bookTime)
        case .overtaken:
            // A scrub inside this same track, made while it was opening, owns
            // the playhead: it took `seek(toTrack:)`'s same-track branch, which
            // set the clock and the chapter itself, and the player has left the
            // audio where it put them. Restating them from this call's offset
            // is the write that used to throw the scrub away — the clock went
            // back to where the load began, and the player's own trailing seek
            // took the audio with it.
            break
        }
        // Announced late, and unconditionally, as every load has always
        // announced: Now Playing rebuilds from this and a reloaded track is a
        // new item there whether or not the chapter around it changed. The
        // assignment moved; the announcement did not, because announcing a
        // chapter the audio has not reached yet is what `loadsInFlight` exists
        // to prevent.
        onChapterChange?(chapterIndex)
        return .landed
    }
}
