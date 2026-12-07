import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import Testing

@testable import IssaReader_iOS

/// The Apple Watch writes the place the car does.
///
/// A listening position is a track, a fraction of it and a fraction of the
/// book, and the car's writer builds that locator inside the app's model
/// (`AppModel.audioLocator`). The Watch cannot link the model, so the same
/// arithmetic also lives in the playback package (`AudioLocator`), where the
/// Watch reads it. Two copies of one rule drift, and a drift here is a place
/// that moves when a book is carried from the wrist to the car. So every
/// state below is asked of both, and they must give one answer.
@Suite("The package's audio locator is the model's")
@MainActor
struct AudioLocatorParityTests {
    private final class BundleMarker {}

    /// The server's shape: one chapter per track, named by the track.
    static func tracks() -> AudiobookCoordinator {
        let subject = AudiobookCoordinator(
            manifest: AudiobookManifest(
                metadata: .init(title: ["und": "A Book"]),
                readingOrder: [
                    .init(href: "t0.wav", type: "audio/wav", duration: 600),
                    .init(href: "t1.wav", type: "audio/wav", title: "The Second", duration: 900),
                    .init(href: "t2.wav", duration: 300),
                ],
            ),
            source: .local(SilentAudio.url),
        )
        // The periodic observer fires on its own with a time of zero and would
        // walk the clock back between the seek and the comparison.
        subject.player.onTimeUpdate = nil
        return subject
    }

    /// A read-along's own chunks, with the overlay's chapters: a chapter is
    /// not a track here, which is the case the title rule exists for.
    static func chunks() throws -> (coordinator: AudiobookCoordinator, directory: URL) {
        let bundle = Bundle(for: BundleMarker.self)
        let url = try #require(
            bundle.url(forResource: "readalong", withExtension: "epub"),
            "the fixture is not in the test bundle")
        let package = try EPUBPackage.open(url: url)
        let timeline = SMILParser.timeline(for: package)
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-locator-parity-\(UUID().uuidString)")
        let files = try AudioExtraction.extractAudio(
            from: package, timeline: timeline, bookID: "locator-parity", into: directory)
        let built = ChunkManifest.make(
            timeline: timeline, package: package, audioFiles: files, durations: [:], title: "Fixture")
        let coordinator = AudiobookCoordinator(
            manifest: built.manifest, source: .files(built.files), chapters: built.chapters)
        coordinator.player.onTimeUpdate = nil
        return (coordinator, directory)
    }

    static func expectSame(_ coordinator: AudiobookCoordinator, _ what: String) {
        let book = SharedFixtures.book("A Book", uuid: "locator-parity", audiobook: true)
        let model = AppModel.audioLocator(for: coordinator, book: book)
        let package = AudioLocator.make(for: coordinator)
        #expect(package == model, "\(what): the two locators differ")
        #expect(package.isAudioScaled, "\(what): not on the audio clock")
    }

    @Test("before anything is loaded, at each track, and at the end of the book")
    func aTrackPerChapter() async {
        let coordinator = Self.tracks()
        Self.expectSame(coordinator, "nothing loaded")
        // Into each track, on a boundary, and past the end, which lands a
        // hair short of it.
        for time: TimeInterval in [0, 1, 299.5, 600, 601.25, 1_499.9, 1_500, 1_650, 1_800, 5_000] {
            await coordinator.seek(toBookTime: time)
            Self.expectSame(coordinator, "book time \(time)")
        }
        // A skip and a chapter jump move the clock by other doors.
        await coordinator.skip(by: -45)
        Self.expectSame(coordinator, "after a skip")
        await coordinator.play(chapter: 1)
        coordinator.player.pause()
        Self.expectSame(coordinator, "after a chapter jump")
    }

    @Test("over a read-along's chunks, where the chapter names the place and the track does not")
    func chaptersOverChunks() async throws {
        let (coordinator, directory) = try Self.chunks()
        defer { try? FileManager.default.removeItem(at: directory) }
        let total = coordinator.totalDuration
        try #require(total > 0, "the fixture has narration")
        Self.expectSame(coordinator, "nothing loaded")
        for fraction in [0, 0.1, 0.45, 0.5, 0.77, 0.999] {
            await coordinator.seek(toBookTime: total * fraction)
            Self.expectSame(coordinator, "\(fraction) of the book")
        }
        #expect(
            AudioLocator.make(for: coordinator).title == coordinator.chapterTitle,
            "the chapter is the title, where there is one")
    }
}
