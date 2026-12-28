import Foundation
import IssaCore
import Testing

@testable import IssaPlayback

/// `onBeforeMove` tells of the moves a listener makes, once each and while the
/// playhead is still where they are leaving, and of nothing else.
@MainActor
@Suite("A listener's move is told before it is made")
struct ListenerMoveTests {
    init() { StartChecks.byHand() }

    /// What was told, and where the book was when it was.
    @MainActor
    final class Told {
        private(set) var moves: [(move: ListenerMove, progress: Double)] = []

        init(_ coordinator: any PlaybackDriving) {
            coordinator.onBeforeMove = { [weak self, weak coordinator] move in
                self?.moves.append((move, coordinator?.bookProgress ?? -1))
            }
        }
    }

    @Test("a read-along tells of a skip, a scrub and a chapter, and not of being put somewhere")
    func readalong() async throws {
        let (subject, timeline, directory) = try ReadalongSeekOffsetTests.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let told = Told(subject)
        // Where the app puts a book as it opens, with nothing to leave.
        await subject.seek(toBookProgress: 0.1)
        #expect(told.moves.isEmpty)

        let total = timeline.totalDuration
        await subject.skipBook(by: 30)
        await subject.seek(toBookProgress: 0.5)
        await subject.perform(.nextChapter, using: CommandMap())

        #expect(told.moves.count == 3, "\(told.moves)")
        #expect(told.moves.first?.move == .skip(30))
        #expect(abs((told.moves.first?.progress ?? 0) * total - 0.1 * total) < 0.5)
        #expect(told.moves.dropFirst().first?.move == .scrub)
        guard case .chapter = told.moves.last?.move else {
            Issue.record("the chapter was not told: \(told.moves)")
            return
        }
        #expect(abs((told.moves.last?.progress ?? 0) - 0.5) < 0.01, "from where the scrub went")
    }

    @Test("an audiobook tells of a skip, a scrub and a chapter in the middle and at the end")
    func audiobook() async {
        let coordinator = AudiobookCoordinator(
            manifest: AudiobookManifest(
                metadata: .init(title: ["und": "A Book"]),
                readingOrder: (1 ... 4).map {
                    .init(href: "t\($0).wav", type: "audio/wav", title: "Chapter \($0)", duration: 1_000)
                }),
            source: .local(SilentAudio.url))
        let told = Told(coordinator)

        await coordinator.play(chapter: 1)
        await coordinator.skip(by: -15)
        await coordinator.seek(toBookProgress: 0.5)
        await coordinator.play(chapter: 3)
        await coordinator.play(chapter: 9)

        #expect(told.moves.map(\.move) == [.chapter("Chapter 2"), .skip(-15), .scrub, .chapter("Chapter 4")])
        #expect(told.moves.map { ($0.progress * 40).rounded() / 40 } == [0, 0.25, 0.25, 0.5],
                "each from where the one before it went: \(told.moves)")
    }

    @Test("a sleep timer the listener sets is told, and one carried across or turned off is not")
    func sleepTimer() {
        var told: [SleepTimer.Mode] = []
        let timer = SleepTimer(onExpire: {})
        timer.onChosen = { told.append($0) }

        timer.start(.duration(600))
        timer.choose(.duration(900))
        #expect(timer.mode == .duration(900))
        timer.choose(.endOfChapter)
        timer.choose(.off)

        #expect(timer.mode == .off)
        #expect(told == [.duration(900), .endOfChapter])
    }
}
