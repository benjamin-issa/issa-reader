import Foundation
import IssaCore
import IssaEPUB
import Testing

@testable import IssaPlayback

/// A chapter is a place in the book, not a file.
///
/// Storyteller cuts a read-along's narration into chunks by silence — a hundred
/// and seventy-six files for a novel with forty chapters — so once the app plays
/// those chunks instead of the server's single upload, "the chapter" and "the
/// track" come apart. Everything that used to read `trackIndex` and be right by
/// accident is wrong here: the sleep timer would end the book at the next chunk,
/// the scrubber would call two minutes a chapter, and the mini bar would name
/// the wrong one.
@Suite("Chapters over chunks")
@MainActor
struct ChapterClockTests {
    init() { StartChecks.byHand() }

    /// Built through the public initialisers, which is how a synthesised
    /// manifest is built in production too — see `AudiobookManifestInitTests`
    /// for why that is the same manifest the server's JSON decodes into.
    static func manifest(trackCount: Int, each: Double) -> AudiobookManifest {
        AudiobookManifest(
            metadata: .init(title: ["und": "A Book In Chunks"]),
            readingOrder: (0 ..< trackCount).map { index in
                .init(href: "chunk\(index).mp3", type: "audio/mpeg", duration: each)
            },
        )
    }

    /// Every track pointed at a real, silent file.
    ///
    /// `.files` is the source under test, so the tests have to use it even where
    /// the audio is beside the point — `.local` would prove nothing about a
    /// per-track lookup. These pointed at `/dev/null` until a file that will not
    /// open became a load that fails, which is what it always was; see
    /// `SilentAudio`.
    static func silence(_ manifest: AudiobookManifest) -> [String: URL] {
        Dictionary(uniqueKeysWithValues: manifest.readingOrder.map { ($0.href, SilentAudio.url) })
    }

    static func coordinator(
        _ manifest: AudiobookManifest,
        chapters: [AudiobookChapter] = [],
        files: [String: URL]? = nil,
    ) -> AudiobookCoordinator {
        AudiobookCoordinator(
            manifest: manifest,
            source: .files(files ?? silence(manifest)),
            chapters: chapters,
        )
    }

    /// The coordinator's own clock hook, unhooked from the player.
    ///
    /// These tests state exactly which samples arrive. Against a real (if
    /// unplayable) `AVPlayer` the periodic observer fires on its own with a time
    /// of zero — `BookClockTests` documents the same hazard — which would
    /// overwrite the sample under test between the call and the assertion, and
    /// make a chapter announcement look like it had been withdrawn.
    ///
    /// Required, not defaulted: a missing hook used to come back as a closure
    /// that did nothing, and every sample a test then delivered was silently
    /// dropped while its assertions held on the untouched state.
    static func detachClock(_ subject: AudiobookCoordinator) throws -> (TimeInterval) -> Void {
        let tick = try #require(subject.player.onTimeUpdate, "the coordinator installs no clock")
        subject.player.onTimeUpdate = nil
        return tick
    }

    /// Waits for work that hops through a `Task` — `onFinishedFile` does.
    static func settle(until condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The fixture read-along, synthesised into a manifest over its own chunks.
    static func fixture() throws -> (result: ChunkManifest.Result, directory: URL) {
        let url = try #require(
            Bundle.module.url(forResource: "Fixtures/readalong", withExtension: "epub"))
        let package = try EPUBPackage.open(url: url)
        let timeline = SMILParser.timeline(for: package)
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-chapter-clock-\(UUID().uuidString)")
        let files = try AudioExtraction.extractAudio(
            from: package, timeline: timeline, bookID: "chapter-clock", into: directory)
        let result = ChunkManifest.make(
            timeline: timeline, package: package, audioFiles: files,
            durations: [:], title: "Fixture")
        return (result, directory)
    }

    // MARK: - The source

    /// `.local` hands one URL to every track. A book cut into chunks needs one
    /// per track, or chunk one plays under all of them while the clock counts on.
    @Test("a files source loads the right file for each track")
    func filesSourceLoadsTheRightFilePerTrack() async throws {
        let (built, directory) = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let subject = Self.coordinator(built.manifest, files: built.files)
        _ = try Self.detachClock(subject)

        let first = try #require(built.manifest.playableTracks.first?.duration)
        await subject.seek(toBookTime: first + 1)

        #expect(subject.trackIndex == 1)
        #expect(subject.player.currentAudioHref == "OEBPS/Audio/track2.mp3")
        // Real bytes behind it, not just the right name: a duration only
        // resolves for an asset AVFoundation could actually open.
        #expect(subject.player.duration > 0)
    }

    /// A half-deleted extraction, or a download removed while the book sat
    /// paused. The old order — index and clock first, then find something to
    /// play — would leave the coordinator claiming a track it never reached,
    /// with the fifteen-second writer persisting progress through silence.
    @Test("a missing chunk file refuses the load and stops cleanly")
    func aMissingChunkFileRefusesTheLoadAndStopsCleanly() async throws {
        let subject = AudiobookCoordinator(
            manifest: Self.manifest(trackCount: 3, each: 100), source: .files([:]))
        _ = try Self.detachClock(subject)

        await subject.start(atProgress: 0)

        #expect(subject.player.currentAudioHref == nil, "nothing may have been loaded")
        #expect(subject.player.isPlaying == false, "a book with no audio must not claim to play")
        #expect(subject.bookTime == 0)
        // And it has no place to offer anybody. `trackIndex` is zero from birth
        // and `bookTime` with it, so this used to answer "chunk one, offset
        // zero" for an engine that had never opened a file — an anchor the
        // hand-off places perfectly well on the overlay's first sentence, and
        // then turns a part-read novel back to page one from.
        #expect(subject.currentAnchor == nil, "an engine that played nothing has nowhere to name")
    }

    // MARK: - Boundaries

    /// The sleep timer's "end of chapter" hangs off `onChapterChangeObserved`
    /// and nothing else. A chunked book crosses a *file* boundary every couple
    /// of minutes; telling the timer that was a chapter ended the book at the
    /// next chunk, which is nowhere a listener would have chosen to stop.
    @Test("the sleep timer hook fires at a chapter boundary, not a chunk boundary")
    func theSleepTimerHookFiresAtAChapterBoundaryNotAChunkBoundary() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 2),
            ],
        )
        var observed = 0
        subject.onChapterChangeObserved = { observed += 1 }

        await subject.seek(toBookTime: 99)
        subject.player.play()
        _ = try Self.detachClock(subject)
        // A load publishes when it *finishes*; `trackIndex` moves before it
        // awaits, so waiting on that would read the chapter mid-load.
        var loads = 0
        subject.onChapterChange = { _ in loads += 1 }

        // Chunk one runs out. Same chapter on the other side of it.
        subject.player.onFinishedFile?()
        await Self.settle { loads == 1 }
        #expect(subject.trackIndex == 1)
        #expect(observed == 0, "a chunk running out is not a chapter ending")
        #expect(subject.chapterIndex == 0)

        // Chunk two runs out, and chapter B begins with chunk three.
        subject.player.onFinishedFile?()
        await Self.settle { loads == 2 }
        #expect(subject.trackIndex == 2)
        #expect(observed == 1, "this one *is* a chapter ending")
        #expect(subject.chapterIndex == 1)
    }

    /// The other half: a chapter that starts part-way through a chunk ends
    /// under the listener with no file boundary anywhere near it, so the clock
    /// is the only thing that can notice.
    @Test("a mid-chunk chapter boundary is observed from the clock")
    func aMidChunkChapterBoundaryIsObservedFromTheClock() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 0, offset: 50),
            ],
        )
        var observed = 0
        subject.onChapterChangeObserved = { observed += 1 }

        await subject.seek(toBookTime: 40)
        let tick = try Self.detachClock(subject)
        #expect(subject.chapterIndex == 0)

        tick(52)
        #expect(subject.chapterIndex == 1)
        #expect(subject.chapterTitle == "B")
        #expect(observed == 1)

        // A scrub back over the same boundary moves the chapter and tells the
        // sleep timer nothing: a chapter the listener left is not one that ended.
        await subject.seek(toBookTime: 10)
        #expect(subject.chapterIndex == 0)
        #expect(observed == 1, "a scrub is not a chapter ending")
    }

    /// Every duration a media overlay can offer is an estimate — the last clip
    /// ends a beat before the file does — so the clock runs past a track's
    /// stated end while that same file is still playing. Announcing the next
    /// file's chapter from that arithmetic names a chapter before a word of it
    /// has been spoken.
    @Test("a tick past a short stated duration does not announce the next file's chapter")
    func aTickPastAShortStatedDurationDoesNotAnnounceTheNextFilesChapter() async throws {
        let subject = Self.coordinator(Self.manifest(trackCount: 3, each: 1_000))
        var observed = 0
        subject.onChapterChangeObserved = { observed += 1 }

        await subject.seek(toBookTime: 0)
        let tick = try Self.detachClock(subject)

        tick(1_005)
        #expect(subject.chapterIndex == 0, "still inside chunk one, whatever the clock says")
        #expect(observed == 0)

        // The file genuinely ending is the one thing that moves between files.
        var loads = 0
        subject.onChapterChange = { _ in loads += 1 }
        subject.player.onFinishedFile?()
        await Self.settle { loads == 1 }
        #expect(subject.trackIndex == 1)
        #expect(subject.chapterIndex == 1)
        #expect(observed == 1)
    }

    /// A deliberate scrub is not a chapter ending.
    ///
    /// The path: `skip(by:)` → `seek(toBookTime:)`'s same-track branch, which
    /// loads nothing and so is not covered by `loadsInFlight` → `await
    /// player.seek` → the player's periodic observer fires with the *post*-seek
    /// time → the clock crosses the boundary the scrub had already crossed, and
    /// the tick claims the crossing. `NowPlayingController` hands that to
    /// `SleepTimer.chapterDidEnd()`, and the book pauses mid-skip.
    @Test("a scrub across a chapter boundary never reaches the sleep timer")
    func aScrubAcrossAChapterBoundaryIsNotAChapterEnding() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 0, offset: 50),
            ],
        )
        // Loads chunk one, so the scrub below is the same-track branch. Stated
        // absolutely rather than through `skip(by:)`, which reads a book clock
        // the real player's first tick may already have written zero over.
        await subject.seek(toBookTime: 40)
        let tick = try Self.detachClock(subject)

        var observed = 0
        var announced: [Int] = []
        subject.onChapterChangeObserved = { observed += 1 }
        subject.onChapterChange = { announced.append($0) }

        // The tick the periodic observer delivers mid-seek, stated rather than
        // raced. Enqueuing a task and trusting the seek to suspend was the old
        // shape, and it did not merely flake: when the seek does not suspend —
        // which it did not, when these tracks were files that never load — the
        // tick landed *after* the scrub, `syncChapter`'s `guard index !=
        // chapterIndex` returned, and this test passed having proved nothing.
        // `landedInFlight` is what makes that impossible now.
        var landedInFlight = 0
        subject.whileSeeking = {
            landedInFlight = subject.seeksInFlight
            tick(60)
        }
        await subject.seek(toBookTime: 60)
        #expect(landedInFlight == 1, "the mid-seek tick has to land inside the seek")

        #expect(subject.chapterIndex == 1, "the scrub crossed the boundary")
        #expect(announced.contains(1), "and said so, for Now Playing and the UI")
        #expect(observed == 0, "but a chapter the listener scrubbed past did not end")
    }

    /// The other sample, and why setting the clock first is not enough alone.
    ///
    /// One carrying a *pre*-seek time lands mid-seek and drags the announced
    /// chapter back to where the scrub started. That move fires nothing itself
    /// — going backwards is never an ending — but it leaves the coordinator a
    /// chapter behind the audio, and the next honest sample then reads `0 → 1`
    /// as an advance and hands the sleep timer an "end of chapter" one tick
    /// late, in the middle of the same deliberate skip.
    @Test("a stale sample delivered mid-seek does not end a chapter one tick late")
    func aStaleSampleMidSeekDoesNotEndAChapterLate() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 0, offset: 50),
            ],
        )
        await subject.seek(toBookTime: 40)
        let tick = try Self.detachClock(subject)

        var observed = 0
        subject.onChapterChangeObserved = { observed += 1 }

        // The player still reporting where it was when the seek began,
        // delivered from inside the seek rather than raced against it.
        //
        // This was a task that yielded until `seeksInFlight` came up. That
        // waited for ever: these tracks pointed at /dev/null, so the player's
        // item never became ready, `AVPlayer` answers the seek immediately on
        // the calling thread, and an `await` whose continuation has already
        // been resumed never yields the actor. The task first ran when the body
        // suspended to read its value — by which time the counter was back down.
        var landedInFlight = 0
        subject.whileSeeking = {
            landedInFlight = subject.seeksInFlight
            tick(40)
        }
        await subject.seek(toBookTime: 60)
        #expect(landedInFlight == 1, "the stale sample has to land inside the seek")

        // And now the clock catches up with the audio, honestly.
        tick(60)

        #expect(subject.chapterIndex == 1, "the scrub crossed the boundary and stayed across it")
        #expect(subject.chapterTitle == "B")
        #expect(observed == 0, "nothing ended under the listener, one tick later or ever")
    }

    /// `ChunkManifest.fileOrder` gives each chunk one track, at its first
    /// appearance — it must, or one file would answer to two stretches of book
    /// clock — so an overlay that comes back to a chunk hands a *later* chapter
    /// an *earlier* track. The timeline `(a.mp3, ch01, 0-5), (b.mp3, ch02,
    /// 0-5), (a.mp3, ch03, 5-9)` is two tracks, nine seconds and five, whose
    /// chapters start at 0, 9 and 5.
    ///
    /// Every reader of those starts broke at once: the binary search answered
    /// with chapter one for a time inside chapter three, `chapterSpan` computed
    /// `5 - 9` and gave the scrubber the whole book, and `nextChapter()` seeked
    /// backwards and marked it `.chosen`.
    @Test("a chapter that starts before the one in front of it is dropped")
    func aChapterThatGoesBackwardsIsDropped() async throws {
        let manifest = AudiobookManifest(
            metadata: .init(title: ["und": "A Book In Chunks"]),
            readingOrder: [
                .init(href: "a.mp3", type: "audio/mpeg", duration: 9),
                .init(href: "b.mp3", type: "audio/mpeg", duration: 5),
            ],
        )
        let subject = Self.coordinator(
            manifest,
            chapters: [
                AudiobookChapter(title: "One", trackIndex: 0),
                AudiobookChapter(title: "Two", trackIndex: 1),
                AudiobookChapter(title: "Three", trackIndex: 0, offset: 5),
            ],
        )
        _ = try Self.detachClock(subject)

        // The two sound ones kept, not one chapter per track for the whole
        // book: forty good boundaries are not worth losing to one bad one.
        #expect(subject.chapters.map(\.title) == ["One", "Two"])

        await subject.seek(toBookTime: 6)
        #expect(subject.chapterIndex == 0)
        #expect(subject.chapterTitle == "One")
        let first = try #require(subject.chapterSpan)
        #expect(first.start == 0)
        #expect(first.duration == 9)

        await subject.seek(toBookTime: 11)
        #expect(subject.chapterIndex == 1, "not the chapter the bad start sorted in front of")
        #expect(subject.chapterTitle == "Two")
        let second = try #require(subject.chapterSpan)
        #expect(second.start == 9)
        #expect(second.duration == 5, "and it runs to the end of the book, not backwards")
    }

    // MARK: - What the surfaces read

    @Test("the chapter span and title cover the chapter, not the chunk")
    func chapterSpanAndTitleCoverTheChapterNotTheChunk() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 1, offset: 30),
            ],
        )
        _ = try Self.detachClock(subject)

        var span = try #require(subject.chapterSpan)
        #expect(span.start == 0)
        #expect(span.duration == 130, "chapter A runs to where B starts, not to chunk one's end")
        #expect(subject.chapterTitle == "A")

        await subject.seek(toBookTime: 150)
        span = try #require(subject.chapterSpan)
        #expect(subject.chapterIndex == 1)
        #expect(span.start == 130)
        #expect(span.duration == 170, "and B runs to the end of the book")
        #expect(subject.chapterTitle == "B")
    }

    /// Picking a chapter from CarPlay's Up Next, or from the phone's list. The
    /// track's start is the end of the *previous* chapter when a chapter begins
    /// mid-chunk.
    @Test("playing a chapter lands on its start inside its chunk")
    func playChapterLandsOnTheChapterStartInsideItsChunk() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 1, offset: 30),
            ],
        )
        _ = try Self.detachClock(subject)

        await subject.play(chapter: 1)

        #expect(subject.trackIndex == 1)
        #expect(abs(subject.bookTime - 130) < 0.001, "landed at \(subject.bookTime)")
        #expect(subject.chapterIndex == 1)
        #expect(subject.consumeSteering(), "the listener named this place")
    }

    /// "Previous" a few seconds in restarts the chapter. Measured on the book
    /// clock against the chapter's start: a chapter beginning mid-chunk is
    /// already thirty seconds into its *file* the moment it starts, so the
    /// player's own clock would restart a chapter nobody had heard yet.
    @Test("previous chapter restarts a mid-chunk chapter before leaving it")
    func previousChapterRestartsAMidChunkChapter() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 1, offset: 30),
            ],
        )
        let tick = try Self.detachClock(subject)

        await subject.play(chapter: 1)
        _ = subject.consumeSteering()
        tick(40) // ten seconds into chapter B, forty into its chunk
        #expect(abs(subject.bookTime - 140) < 0.001)

        await subject.previousChapter()
        #expect(subject.trackIndex == 1, "a restart stays in the same chunk")
        #expect(abs(subject.bookTime - 130) < 0.001, "back to B's start, not chunk one's")
        #expect(subject.chapterIndex == 1)

        // And from the start of a chapter, it moves back one.
        await subject.previousChapter()
        #expect(subject.chapterIndex == 0)
        #expect(subject.trackIndex == 0)
        #expect(subject.bookTime == 0)
    }

    /// The same restart on a book whose tracks are not a round number of
    /// seconds — which is every book, because a duration comes off an audio file.
    ///
    /// With no chapter list passed, each chapter starts at exactly
    /// `startTime(ofTrackAt:)`, and this branch hands that number straight back
    /// to `locate`. The two used to be different roundings of one sum, so on
    /// four chunks of `100.1` seconds the restart resolved to
    /// `300.29999999999995` — a ULP short of the third boundary — and loaded
    /// *chunk three*, positioned a third of a picosecond from its end. Every
    /// fixture in this suite uses whole seconds, which are exact in binary, so
    /// nothing here could see it; `AudiobookManifestLocateTests` states the
    /// arithmetic on its own.
    @Test("previous restarts the chapter, not the chunk before it, on fractional durations")
    func previousRestartsTheChapterNotTheChunkBeforeIt() async throws {
        let subject = Self.coordinator(Self.manifest(trackCount: 4, each: 100.1))
        _ = try Self.detachClock(subject)

        // Ten seconds into the last chapter, which is well past the three that
        // decide between restarting this one and moving back a whole chapter.
        await subject.seek(toBookTime: 310)
        #expect(subject.trackIndex == 3)
        #expect(subject.chapterIndex == 3)

        await subject.previousChapter()

        #expect(subject.trackIndex == 3, "a restart stays in the chapter's own chunk")
        #expect(subject.chapterIndex == 3)
        #expect(subject.bookTime == subject.manifest.startTime(ofTrackAt: 3),
                "and lands on the number the chapter list was built from")
    }

    /// What the listener actually heard when it did fall back.
    ///
    /// A chunk entered a hair from its end runs out inside the second. The
    /// clock, still in the old chunk, drags the announced chapter back a place;
    /// the file then ending loads the chunk the restart was supposed to reach,
    /// `advance()` sees the chapter index move forward, and that is the one
    /// signal the end-of-chapter sleep timer waits for. A listener who tapped
    /// "previous" to hear a paragraph again had the book stop on them instead.
    @Test("the chunk a restart did not fall back into never reports an ending")
    func aRestartDoesNotStrandTheListenerAtTheEndOfTheChunkBefore() async throws {
        let subject = Self.coordinator(Self.manifest(trackCount: 4, each: 100.1))
        var observed = 0
        subject.onChapterChangeObserved = { observed += 1 }

        await subject.seek(toBookTime: 310)
        let tick = try Self.detachClock(subject)

        await subject.previousChapter()
        subject.player.play()

        // The player's own position, whatever the restart made of it, which is
        // what the periodic observer would deliver a moment later. In the
        // chapter's own chunk it is zero and says nothing; in the chunk before
        // it, it is the far end of that file.
        tick(subject.player.currentTime)
        subject.player.onFinishedFile?()
        await Self.settle { observed > 0 || subject.player.isPlaying == false }

        #expect(observed == 0, "nothing ended: the restart was already where it meant to be")
        #expect(subject.trackIndex == 3)
        #expect(subject.player.isPlaying == false, "the book simply ran out, at its own end")
    }

    // MARK: - What counts as the listener naming a place

    /// `consumeSteering()` is what the fifteen-second writer turns into
    /// `.chosen`, and `PositionGuard`'s `.chosen` branch re-baselines the
    /// high-water mark to the candidate and clears `awaitingChoice` without
    /// asking anything else. So a move that never happened must never report
    /// one: a chapter tapped in CarPlay's Up Next that the book no longer has
    /// released the hold protecting a part-read novel and wrote roughly zero
    /// over it. `BookClockTests.nextChapterOnLastTrackDoesNothing` pins the
    /// same contract for `nextChapter()`, which guards before it delegates and
    /// so needed no change.
    @Test("a chapter the book does not have is not the listener naming a place")
    func aChapterOutOfRangeIsNotSteering() async throws {
        let subject = Self.coordinator(Self.manifest(trackCount: 3, each: 100))
        _ = try Self.detachClock(subject)

        await subject.play(chapter: 99)

        #expect(subject.trackIndex == 0, "nothing moved")
        #expect(subject.consumeSteering() == false,
                "a refused move must not be written back as a chosen position")
    }

    /// The routine one. A `.files` track with no file behind it is a refusal,
    /// not a load — a half-deleted extraction, or a download removed while the
    /// book sat paused — and `.files` is every downloaded read-along.
    @Test("a chapter whose chunk is missing is not the listener naming a place")
    func aRefusedLoadIsNotSteering() async throws {
        let subject = AudiobookCoordinator(
            manifest: Self.manifest(trackCount: 3, each: 100), source: .files([:]))
        _ = try Self.detachClock(subject)

        await subject.play(chapter: 0)

        #expect(subject.player.currentAudioHref == nil, "nothing was loaded")
        #expect(subject.player.isPlaying == false)
        #expect(subject.consumeSteering() == false)
    }

    /// A book with no clock behind it at all: `ChunkManifest` emits only the
    /// chunks whose duration it could measure, so a book none of them resolved
    /// for arrives with nothing playable in it. The coordinator is still
    /// installed and still on the lock screen — a start that produced no audio
    /// does not take itself off — so the skip button is genuinely reachable.
    @Test("a skip with no clock behind it is not the listener naming a place")
    func aRefusedSkipIsNotSteering() async throws {
        let subject = Self.coordinator(Self.manifest(trackCount: 0, each: 100))
        let tick = try Self.detachClock(subject)
        // The sample the guard was written for, delivered first: the
        // coordinator's own clock hook refuses a non-finite time, so a NaN can
        // no longer reach the book clock from here and the missing duration is
        // what is left to refuse on.
        tick(.nan)

        await subject.skip(by: 30)

        #expect(subject.bookTime == 0)
        #expect(subject.consumeSteering() == false)
    }

    /// A scrubber handing back a value that means nothing. `asProgression`
    /// refuses it — the inline clamp used to let a NaN through and it was
    /// written back as a chosen position — and the refusal must not be reported
    /// as a place the listener named either.
    @Test("a scrub to nowhere is not the listener naming a place")
    func aRefusedProgressSeekIsNotSteering() async throws {
        let subject = Self.coordinator(Self.manifest(trackCount: 3, each: 100))
        _ = try Self.detachClock(subject)

        await subject.seek(toProgress: .nan)

        #expect(subject.bookTime == 0)
        #expect(subject.consumeSteering() == false)
    }

    /// The other half, so the fix cannot be "never latch": every entry point
    /// that lands still says the listener named the place. Without this the
    /// four rows above are satisfied by a coordinator that has forgotten how to
    /// report a scrub at all, and a deliberate restart would be written back as
    /// ordinary forward progress for the guard to refuse.
    @Test("a move that lands is still the listener naming a place")
    func aLandedMoveIsStillSteering() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 1, offset: 30),
            ],
        )
        _ = try Self.detachClock(subject)

        await subject.seek(toProgress: 0.5)
        #expect(subject.consumeSteering(), "a scrub of the whole book")

        await subject.skip(by: 20)
        #expect(subject.consumeSteering(), "a skip")

        await subject.play(chapter: 1)
        #expect(subject.consumeSteering(), "a chapter tap")

        await subject.previousChapter()
        #expect(subject.consumeSteering(), "and previous, which delegates to it")
    }

    /// `start(atProgress:)` used to carry `defer { steeredAt = false }`, which
    /// is function-scoped in an `async` method and so fired after both of its
    /// awaits. Nothing reachable from `start` has ever *set* the latch — the
    /// resume path deliberately does not, because resuming is the app choosing a
    /// place — so the clear could only ever destroy somebody else's: a chapter
    /// tap or a skip that landed while the start was suspended. The position
    /// writer then labelled that deliberate move ordinary drift, and
    /// `PositionGuard` is entitled to refuse ordinary drift that goes backwards.
    ///
    /// Stated sequentially rather than raced, because the two calls need no
    /// overlap to prove it: the latch simply outlives the start.
    @Test("a start does not spend a latch it did not set")
    func aStartDoesNotSpendALatchItDidNotSet() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 1, offset: 30),
            ],
        )
        _ = try Self.detachClock(subject)

        await subject.play(chapter: 1)
        await subject.start(atProgress: 0)

        #expect(subject.consumeSteering(),
                "the chapter tap named a place, and a resume does not un-name it")
    }

    /// `seeksInFlight` and `loadsInFlight` exist to disbelieve *the player's
    /// clock*, and they were swallowing the steer as well. A finger dragged
    /// along the lock-screen scrubber sends several seeks in a burst, and the
    /// second of them published nothing: the clock crossed a chapter boundary
    /// with `chapterIndex` left behind in the chapter before it, and the next
    /// honest sample then read `0 → 1` as an advance under the listener and
    /// handed the sleep timer an "end of chapter" in the middle of the drag.
    ///
    /// The counters stay on the tick path, which is what
    /// `aStaleSampleMidSeekDoesNotEndAChapterLate` and
    /// `aScrubAcrossAChapterBoundaryIsNotAChapterEnding` deliver their racing
    /// samples through.
    @Test("the second of two overlapping scrubs announces its own chapter")
    func theSecondOfTwoOverlappingScrubsAnnouncesItsOwnChapter() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 0, offset: 50),
            ],
        )
        // Both scrubs below stay inside chunk one, so both take the branch that
        // loads nothing — the one `seeksInFlight` was added for.
        await subject.seek(toBookTime: 10)
        let tick = try Self.detachClock(subject)

        var observed = 0
        var announced: [Int] = []
        subject.onChapterChangeObserved = { observed += 1 }
        subject.onChapterChange = { announced.append($0) }

        // The second scrub begun from inside the first, which is where a second
        // command in a lock-screen drag arrives. The seam is spent when it
        // fires, so the scrub below cannot re-enter it; during that scrub
        // `seeksInFlight` is 2, exactly as in a real overlap.
        var landedInFlight = 0
        subject.whileSeeking = {
            landedInFlight = subject.seeksInFlight
            await subject.seek(toBookTime: 60)
        }
        await subject.seek(toBookTime: 20)
        #expect(landedInFlight == 1, "the second scrub has to begin inside the first")

        #expect(subject.chapterIndex == 1, "the scrub that crossed the boundary said so")
        #expect(subject.chapterTitle == "B")
        #expect(announced.contains(1), "for Now Playing and the UI")
        #expect(observed == 0, "and a boundary the listener scrubbed past did not end")

        // The honest sample that follows, which is where the cost landed: with
        // the chapter left behind, this read as an advance and paused the book.
        tick(60)
        #expect(subject.chapterIndex == 1)
        #expect(observed == 0, "nothing ended under the listener, a tick later or ever")
    }

    // MARK: - The chapter and the clock it is derived from

    /// `chapterIndex` used to be assigned *after* `await player.load`, while
    /// `trackIndex` and `bookTime` moved before it — so for the second or two a
    /// streaming track takes to open, the announced chapter belonged to the
    /// file the listener had just left. Everything that reads the pair together
    /// was wrong at once, and `chapterSpan` is the loudest: it measures the book
    /// clock against `chapterStarts[chapterIndex]`, so a chapter tap that moves
    /// *backwards* gave the lock-screen chapter scrubber a negative elapsed.
    @Test("the chapter never disagrees with the clock it is derived from")
    func theChapterNeverDisagreesWithTheClockMidLoad() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 1, offset: 30),
                AudiobookChapter(title: "C", trackIndex: 2, offset: 40),
            ],
        )
        _ = try Self.detachClock(subject)
        var announced: [Int] = []

        await subject.play(chapter: 2)
        subject.onChapterChange = { announced.append($0) }

        // Sampled from inside the load, the way the lock screen samples. The
        // seam fires once the load has moved the track, the clock and the
        // chapter and before it has asked the player for anything, so the
        // sample can land neither in front of the window nor behind it.
        //
        // Unlike its two siblings above, the task this replaces did still work:
        // a load genuinely suspends, because opening a file is real work even
        // when the file is /dev/null. It hung only by being starved — every
        // test here is on the main actor, and an unbounded yield loop in
        // another one never gives that actor back. Converted anyway: the bet it
        // was making is the same bet, and it should not be able to hang when
        // the next test makes a worse one.
        var seen: (track: Int, chapter: Int, title: String,
                   elapsed: TimeInterval, announced: Bool)?
        subject.whileLoading = {
            seen = (
                subject.trackIndex, subject.chapterIndex, subject.chapterTitle,
                subject.bookTime - (subject.chapterSpan?.start ?? 0), !announced.isEmpty
            )
        }
        await subject.play(chapter: 1)
        let sample = try #require(seen, "the load has to have opened a window to sample")

        #expect(sample.track == 1, "the sample has to land after the load moved the track")
        #expect(sample.announced == false, "and before the load announced anything")
        #expect(sample.chapter == 1, "the chapter the load is going to, not the one it left")
        #expect(sample.title == "B", "which is what Now Playing and CarPlay's Up Next read")
        #expect(sample.elapsed == 0,
                "and the chapter scrubber's elapsed is inside the chapter, not \(sample.elapsed)")
    }

    /// The victim a listener meets: two taps on "next chapter" while a track is
    /// still opening. `nextChapter()` is `chapterIndex + 1`, and with the index
    /// left behind until the load landed, the second tap recomputed the *same*
    /// destination as the first — so a listener who tapped twice moved one
    /// chapter and a listener who held the wheel button moved none at all.
    @Test("two chapter taps inside one load advance two chapters")
    func twoChapterTapsInsideOneLoadAdvanceTwoChapters() async throws {
        let subject = Self.coordinator(
            Self.manifest(trackCount: 3, each: 100),
            chapters: [
                AudiobookChapter(title: "A", trackIndex: 0),
                AudiobookChapter(title: "B", trackIndex: 1, offset: 30),
                AudiobookChapter(title: "C", trackIndex: 2, offset: 40),
            ],
        )
        _ = try Self.detachClock(subject)

        // Enqueued back to back on the main actor, so the second runs at the
        // first one's suspension — a burst of two remote commands, which is what
        // a steering-wheel button sends when it is held.
        let first = Task { @MainActor in await subject.nextChapter() }
        let second = Task { @MainActor in await subject.nextChapter() }
        await first.value
        await second.value

        #expect(subject.chapterIndex == 2, "two taps, two chapters")
        #expect(subject.chapterTitle == "C")
        #expect(subject.trackIndex == 2)
    }

    // MARK: - Which of the three things happened

    /// A `Bool` said the same word for "there is no audio here" and "a newer
    /// load took over", and the two need opposite handling. `AppModel`'s resume
    /// read the second as the first: its `listening === coordinator` check
    /// passes — it is the *same* coordinator — so a CarPlay chapter tap that
    /// overtook the opening seek came back as "that book's audio would not
    /// play", put the error banner up, and tore down a coordinator the car was
    /// already playing out loud.
    ///
    /// The race is made deterministic the way
    /// `aScrubAcrossAChapterBoundaryIsNotAChapterEnding` makes its own: the
    /// newer seek is enqueued on the main actor before the first one begins, so
    /// it runs at the first one's suspension inside AVFoundation — which is
    /// exactly the window supersession lives in.
    @Test("a load a newer one overtook is not a load that would not play")
    func aSupersededLoadIsNotARefusal() async throws {
        let subject = Self.coordinator(Self.manifest(trackCount: 3, each: 100))
        _ = try Self.detachClock(subject)

        let newer = Task { @MainActor in await subject.seek(toBookTime: 250) }
        let overtaken = await subject.seek(toBookTime: 150)
        let winner = await newer.value

        #expect(overtaken == .superseded,
                "the audio is fine and somewhere else, which is not the same as unplayable")
        #expect(winner == .landed, "and the load that took over owns the state")
        #expect(subject.trackIndex == 2, "which is the track the newer seek asked for")
        // And the losing call left nothing behind it to tidy up: it is the
        // caller's belief that was wrong, never the player's state.
        #expect(subject.player.currentAudioHref == "chunk2.mp3")
    }

    /// A scrub inside the track a load is still opening. The load had set the
    /// player's file before it awaited AVFoundation, so the scrub took the
    /// same-track branch and seeked; the load then woke up, ran its trailing
    /// seek over the scrub's and restated `bookTime` from its own offset. The
    /// listener's scrub was lost, and the clock said so only by being wrong.
    ///
    /// Enqueued before the load begins, so it runs at the load's suspension
    /// inside AVFoundation, as `aSupersededLoadIsNotARefusal` arranges its own.
    @Test("a same-track scrub made during a load keeps the clock it set")
    func aSameTrackScrubDuringALoadKeepsItsClock() async throws {
        let manifest = Self.manifest(trackCount: 3, each: 100)
        // Real audio, so the engine goes where each seek sends it.
        let subject = Self.coordinator(manifest, files: Self.silence(manifest))
        _ = try Self.detachClock(subject)

        let scrub = Task { @MainActor in await subject.seek(toBookTime: 130) }
        _ = await subject.seek(toBookTime: 150)
        let scrubbed = await scrub.value

        #expect(scrubbed == .landed)
        #expect(subject.trackIndex == 1)
        #expect(subject.bookTime == 130, "the load restated its own offset over the scrub")
        #expect(abs(subject.player.engineTime - 30) < 0.01,
                "the audio is at \(subject.player.engineTime), not where the scrub put it")
    }

    /// The other half of the same enum, so the fix cannot be "never say no": a
    /// place with no audio behind it still refuses, and says so in the one word
    /// that reaches a listener.
    @Test("a place with no audio behind it is still unplayable, not superseded")
    func aMissingChunkIsUnplayable() async throws {
        let subject = AudiobookCoordinator(
            manifest: Self.manifest(trackCount: 3, each: 100), source: .files([:]))
        _ = try Self.detachClock(subject)

        #expect(await subject.seek(toBookTime: 150) == .unplayable)
        // And a chunk that is there by name and will not open: a file deleted
        // from disk under a paused book. It came back `.landed`, and the
        // resume pressed play on silence.
        let manifest = Self.manifest(trackCount: 3, each: 100)
        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-missing-chunk-\(UUID().uuidString).mp3")
        let gone = Self.coordinator(manifest, files: Dictionary(
            uniqueKeysWithValues: manifest.readingOrder.map { ($0.href, missing) }))
        _ = try Self.detachClock(gone)
        gone.player.play()
        #expect(await gone.seek(toBookTime: 150) == .unplayable)
        #expect(gone.player.isPlaying == false, "a book whose audio will not open claimed to be playing")
        await gone.start(atProgress: 0)
        #expect(gone.player.isPlaying == false, "and a start does not press play on it")
        // And a book with nothing playable in it at all names no track to try.
        let empty = Self.coordinator(Self.manifest(trackCount: 0, each: 100))
        #expect(await empty.seek(toBookTime: 0) == .unplayable)
    }

    /// Today's behaviour, unchanged, for every book that plays the server's own
    /// manifest: no chapters passed means one chapter per track, named as the
    /// manifest names it.
    @Test("without chapters, every track is a chapter")
    func withoutChaptersEveryTrackIsAChapter() async throws {
        let subject = Self.coordinator(Self.manifest(trackCount: 3, each: 100))
        _ = try Self.detachClock(subject)

        #expect(subject.chapters.map(\.title) == ["Track 1", "Track 2", "Track 3"])

        for index in 0 ..< 3 {
            await subject.seek(toBookTime: Double(index) * 100 + 1)
            let span = try #require(subject.chapterSpan)
            #expect(subject.chapterIndex == index)
            #expect(span.start == Double(index) * 100)
            #expect(span.duration == 100, "a chapter is exactly its track here")
        }
    }
}
