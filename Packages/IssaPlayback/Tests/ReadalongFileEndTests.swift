import Foundation
import IssaCore
import IssaEPUB
import Testing

@testable import IssaPlayback

/// The end of an audio file whose clips the CTC aligner left out of time
/// order, played by the coordinator over the v3 fixture's own files.
///
/// The clip playing when such a file runs out is the one that ends last, and
/// it need not be the file's last entry. The advance asked for the entry after
/// it, got another clip of the same file, seeked back into the file, and the
/// file ended on the same clip again — for ever, and without a chapter ever
/// ending, so an end-of-chapter sleep timer never paused it.
@MainActor
@Suite("The read-along leaves a file whose clips are out of order at its end")
struct ReadalongFileEndTests {
    init() { StartChecks.byHand() }

    typealias Shapes = ReadalongV3ShapesTests
    static let chapterThree = "OEBPS/ch03.xhtml", track3 = "OEBPS/Audio/track3.mp3"

    /// The last two rows of each shape below: the next two files.
    static let nextFiles: [(fragment: String, text: String, audio: String,
                            start: TimeInterval, end: TimeInterval, audioOnly: Bool)] = [
        ("ch02-s0", Shapes.chapterTwo, Shapes.track2, 0, 5, false),
        ("ch03-s0", chapterThree, track3, 0, 4, false),
    ]

    /// Takes the clock off the player and counts chapter endings, the way the
    /// shapes tests do, so the test says exactly where the audio is.
    static func take(
        _ subject: ReadalongCoordinator,
    ) throws -> (tick: (TimeInterval) -> Void, endings: () -> Int) {
        let tick = try #require(subject.player.onTimeUpdate)
        subject.player.onTimeUpdate = nil
        let counter = Counter()
        subject.onChapterChangeObserved = { counter.value += 1 }
        return (tick, { counter.value })
    }

    ///      0  ch01-s0  track1   0–5
    ///      1  ch01-s1  track1   10–44   heard last, runs to the end of the file
    ///      2  ch01-s2  track1   5–10    listed last
    ///      3  ch02-s0  track2a  0–5
    ///      4  ch03-s0  track3   0–4
    @Test("the end of a file whose last-heard clip is not its last entry moves on to the next file")
    func outOfOrderFileEnds() async throws {
        let timeline = Shapes.narration([
            ("ch01-s0", Shapes.chapterOne, Shapes.track1, 0, 5, false),
            ("ch01-s1", Shapes.chapterOne, Shapes.track1, 10, 44, false),
            ("ch01-s2", Shapes.chapterOne, Shapes.track1, 5, 10, false),
        ] + Self.nextFiles)
        let (subject, directory) = try Shapes.make(timeline)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entries = timeline.entries

        // Prepared rather than played, so no real end of file joins in.
        #expect(await subject.prepare(at: entries[0]))
        let (tick, endings) = try Self.take(subject)
        tick(40)
        #expect(subject.activeEntry == entries[1])

        subject.player.onFinishedFile?()
        let advanced = await ReadalongV3Tests.waitUntil {
            subject.activeEntry == entries[3] && subject.movesInFlight == 0
        }
        #expect(advanced, "the end of the file went back into the same file")
        #expect(subject.activeEntry == entries[3])
        #expect(subject.player.currentAudioHref == Shapes.track2)
        #expect(endings() == 1, "chapter one ended, once")
    }

    ///      0  ch01-s0             track1   0–5
    ///      1  ch01-s0  hole       track1   5–21    over the next two, to the end
    ///      2  ch01-s1             track1   10–15
    ///      3  ch01-s2             track1   15–20
    ///      4  ch02-s0             track2a  0–5
    ///      5  ch03-s0             track3   0–4
    @Test("the end of a file whose hole spans its last clips moves on to the next file")
    func holeOverTheLastClipsEnds() async throws {
        let timeline = Shapes.narration([
            ("ch01-s0", Shapes.chapterOne, Shapes.track1, 0, 5, false),
            ("ch01-s0", Shapes.chapterOne, Shapes.track1, 5, 21, true),
            ("ch01-s1", Shapes.chapterOne, Shapes.track1, 10, 15, false),
            ("ch01-s2", Shapes.chapterOne, Shapes.track1, 15, 20, false),
        ] + Self.nextFiles)
        let (subject, directory) = try Shapes.make(timeline)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entries = timeline.entries

        #expect(await subject.prepare(at: entries[0]))
        let (tick, endings) = try Self.take(subject)
        tick(20.5)
        #expect(subject.activeEntry == entries[1], "only the hole is still playing at 20.5 s")

        subject.player.onFinishedFile?()
        let advanced = await ReadalongV3Tests.waitUntil {
            subject.activeEntry == entries[4] && subject.movesInFlight == 0
        }
        #expect(advanced, "the end of the file went back into the same file")
        #expect(subject.player.currentAudioHref == Shapes.track2)
        #expect(endings() == 1)
    }

    /// The end of track1 reaches the coordinator just as the listener moves to
    /// chapter two, and the advance it schedules runs at the move's first
    /// suspension, with `activeEntry` already on chapter two. Answered, it
    /// advanced from there — past the rest of chapter two, into chapter three,
    /// and reported chapter two as ended.
    @Test("an ending that arrives while the listener is moving elsewhere is not acted on")
    func aStaleEndingIsDropped() async throws {
        let timeline = Shapes.narration([
            ("ch01-s0", Shapes.chapterOne, Shapes.track1, 0, 5, false),
            ("ch01-s1", Shapes.chapterOne, Shapes.track1, 5, 44, false),
        ] + Self.nextFiles)
        let (subject, directory) = try Shapes.make(timeline)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entries = timeline.entries

        #expect(await subject.prepare(at: entries[0]))
        let (_, endings) = try Self.take(subject)

        // Queued on the main actor before the move begins, so it runs at the
        // move's own suspension inside AVFoundation.
        subject.player.onFinishedFile?()
        #expect(await subject.prepare(at: entries[2]))
        #expect(await ReadalongV3Tests.waitUntil { subject.movesInFlight == 0 })

        #expect(subject.activeEntry == entries[2], "the move the listener made is where the book is")
        #expect(subject.player.currentAudioHref == Shapes.track2)
        #expect(endings() == 0, "a chapter the listener moved into did not end")
    }
}

extension ReadalongFileEndTests {
    /// The other half of the test above. An ending that arrives during a move
    /// is not acted on then; but when the move lands at the very end of its
    /// file there is no second ending to come, and dropping the first left the
    /// book "playing" over silence (the 17 Nov 2026 report). Deferred, it is
    /// looked at again once the move is done.
    @Test("an ending that arrives during a move to the end of a file is acted on once the move lands")
    func anEndingDuringAMoveToTheEndStands() async throws {
        let track3 = Self.track3
        let timeline = Shapes.narration([
            ("ch01-s0", Shapes.chapterOne, Shapes.track1, 0, 5, false),
            ("ch02-s0", Shapes.chapterTwo, Shapes.track2, 0, 5, false),
            ("ch02-s1", Shapes.chapterTwo, Shapes.track2, SilentAudio.duration - 0.3, SilentAudio.duration, false),
            ("ch03-s0", Self.chapterThree, track3, 0, 4, false),
        ])
        let (subject, directory) = try Shapes.make(timeline)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entries = timeline.entries

        #expect(await subject.prepare(at: entries[0]))
        _ = try Self.take(subject)
        // Playing, as far as the narration knows, with the engine held at rate
        // 0: a real engine would run the last 0.3 s out and announce its own
        // end, and the test would pass without the deferral it is about.
        subject.player.rate = 0
        subject.player.isPlaying = true

        // The end of the first file, arriving while the move into the second
        // is still opening it — which is exactly when the guard drops it.
        subject.player.whileLoadingAsset = {
            subject.player.onFinishedFile?()
            for _ in 0..<20 { await Task.yield() }
        }
        #expect(await subject.prepare(at: entries[2]))
        let advanced = await ReadalongV3Tests.waitUntil {
            subject.activeEntry == entries[3] && subject.movesInFlight == 0
        }
        #expect(advanced, "the ending was dropped, and the book sat at the end of its file")
        #expect(subject.player.currentAudioHref == track3)
    }

    /// A file runs out and the move into the next one is still opening it when
    /// the listener taps Stop and then a sentence. That move comes back taken
    /// back — not failed — and pausing for it stopped the narration the
    /// listener had just started.
    @Test("a move to the next file replaced by Stop and a new start leaves the new narration playing")
    func aReplacedAdvanceLeavesTheNewStartPlaying() async throws {
        let timeline = Shapes.narration([
            ("ch01-s0", Shapes.chapterOne, Shapes.track1, 0, 5, false),
        ] + Self.nextFiles)
        let (subject, directory) = try Shapes.make(timeline)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entries = timeline.entries

        #expect(await subject.prepare(at: entries[0]))
        _ = try Self.take(subject)
        subject.player.rate = 0  // playing as far as the narration knows; the engine stays still
        // Waited for by name: track 1 with nothing in flight is also where the
        // test begins, before the ending has been acted on at all.
        var restarted = false
        subject.player.whileLoadingAsset = {
            subject.clearPosition()
            _ = await subject.play(from: entries[0])
            restarted = true
        }
        subject.player.onFinishedFile?()
        #expect(await ReadalongV3Tests.waitUntil {
            restarted && subject.movesInFlight == 0 && subject.player.currentAudioHref == Shapes.track1
        })
        for _ in 0..<50 { await Task.yield() }

        #expect(subject.player.isPlaying, "the narration the listener started is still playing")
        #expect(subject.activeEntry == entries[0])
    }

    /// The same ending and the same move, paused — the car's hand-off. Acted on,
    /// it moved a paused book into the next chapter, turned the page and told
    /// the end-of-chapter timer a chapter had ended. Paused, the place the move
    /// landed on is where the book starts from.
    @Test("an ending deferred during a paused move to the end of a file leaves the book where it landed")
    func aPausedMoveToTheEndStays() async throws {
        let timeline = Shapes.narration([
            ("ch01-s0", Shapes.chapterOne, Shapes.track1, 0, 5, false),
            ("ch02-s0", Shapes.chapterTwo, Shapes.track2, 0, 5, false),
            ("ch02-s1", Shapes.chapterTwo, Shapes.track2, SilentAudio.duration - 0.3, SilentAudio.duration, false),
            ("ch03-s0", Self.chapterThree, Self.track3, 0, 4, false),
        ])
        let (subject, directory) = try Shapes.make(timeline)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entries = timeline.entries

        #expect(await subject.prepare(at: entries[0]))
        let (_, endings) = try Self.take(subject)
        subject.player.whileLoadingAsset = {
            subject.player.onFinishedFile?()
            for _ in 0..<20 { await Task.yield() }
        }
        #expect(await subject.prepare(at: entries[2]))
        #expect(await ReadalongV3Tests.waitUntil { subject.movesInFlight == 0 })
        for _ in 0..<50 { await Task.yield() }

        #expect(subject.activeEntry == entries[2], "a paused book stays where the move put it")
        #expect(subject.player.currentAudioHref == Shapes.track2)
        #expect(endings() == 0, "no chapter ended")
    }
}

/// A count a closure can bump, for the chapter endings above.
@MainActor
private final class Counter {
    var value = 0
}
