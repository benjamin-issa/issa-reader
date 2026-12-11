import Foundation
import IssaCore
import IssaEPUB
import Testing

@testable import IssaPlayback

/// The locator a listening position is written as, stated without a player.
///
/// The car's writer and the Apple Watch's both save an audio position as a
/// track, a fraction of that track, and a fraction of the whole book. The
/// arithmetic used to exist only inside the app's model, read off a live
/// coordinator; here it is a function of the track list and three numbers, so
/// the cases that matter can be stated: a place in a later track, a chapter
/// that is not a track, and the numbers a server must never be sent.
@Suite("The locator for a place in an audiobook")
struct AudioLocatorTests {
    static let manifest = AudiobookManifest(
        metadata: .init(title: ["und": "The Time Machine"]),
        readingOrder: [
            .init(href: "OEBPS/Audio/00001.mp3", type: "audio/mpeg", duration: 100),
            .init(href: "OEBPS/Audio/00002.m4a", type: "audio/mp4", title: "Two", duration: 300),
            .init(href: "OEBPS/Audio/00003.mp3", duration: 600),
        ])

    @Test("a place in the second track names that track and how far into it")
    func aPlaceInALaterTrack() throws {
        // 250 of 1,000 seconds: 150 seconds into the second track's 300.
        let locator = AudioLocator.make(
            manifest: Self.manifest, trackIndex: 1, bookProgress: 0.25, chapterTitle: "The Morlocks")
        #expect(locator.href == "OEBPS/Audio/00002.m4a")
        #expect(locator.type == "audio/mp4")
        #expect(locator.isAudioScaled)
        #expect(locator.title == "The Morlocks")
        #expect(locator.locations?.totalProgression == 0.25)
        let within = try #require(locator.locations?.progression)
        #expect(abs(within - 0.5) < 1e-9)
    }

    @Test("with no chapter to name, the track's own title stands in, and then its number")
    func theTitleFallsBack() {
        let titled = AudioLocator.make(
            manifest: Self.manifest, trackIndex: 1, bookProgress: 0.25, chapterTitle: "")
        #expect(titled.title == "Two")
        let numbered = AudioLocator.make(
            manifest: Self.manifest, trackIndex: 2, bookProgress: 0.7, chapterTitle: "")
        #expect(numbered.title == "Track 3")
    }

    @Test("a track with no stated type is written as audio, so the clock it is on can be read back")
    func anUntypedTrackIsStillAudio() {
        let locator = AudioLocator.make(
            manifest: Self.manifest, trackIndex: 2, bookProgress: 0.7, chapterTitle: "")
        #expect(locator.type == "audio/mpeg")
        #expect(locator.isAudioScaled)
    }

    @Test("a track index past the end is the last track, never a trap")
    func anIndexPastTheEnd() {
        let locator = AudioLocator.make(
            manifest: Self.manifest, trackIndex: 9, bookProgress: 1, chapterTitle: "")
        #expect(locator.href == "OEBPS/Audio/00003.mp3")
        #expect(locator.locations?.progression == 1)
    }

    @Test("a clock that has run a beat past its track is written as that track's end")
    func theFractionOfATrackIsClamped() {
        // The overlay's lengths are estimates: the book clock can pass a
        // track's stated end while that track is still playing.
        let locator = AudioLocator.make(
            manifest: Self.manifest, trackIndex: 0, bookProgress: 0.11, chapterTitle: "")
        #expect(locator.locations?.progression == 1)
        let early = AudioLocator.make(
            manifest: Self.manifest, trackIndex: 1, bookProgress: 0.05, chapterTitle: "")
        #expect(early.locations?.progression == 0)
    }

    @Test("a book with no playable track gives a locator with no file, and no fraction of one")
    func anEmptyManifest() {
        let empty = AudiobookManifest(metadata: .init(), readingOrder: [])
        let locator = AudioLocator.make(
            manifest: empty, trackIndex: 0, bookProgress: 0, chapterTitle: "")
        #expect(locator.href == "")
        #expect(locator.title == nil)
        #expect(locator.locations?.progression == 0)
    }

    /// The Watch hands a track list every chunk's file before most of them
    /// are on disk, so the name it predicts has to be the name the extraction
    /// writes.
    @Test("an extracted chunk is written exactly where its destination says")
    func theDestinationIsWhereExtractionWrites() throws {
        let url = try #require(
            Bundle.module.url(forResource: "Fixtures/readalong-v3", withExtension: "epub"))
        let package = try EPUBPackage.open(url: url)
        let timeline = SMILParser.timeline(for: package)
        let hrefs = Set(timeline.entries.map(\.audioHref))
        try #require(hrefs.count > 1)
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-destination-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let one = try #require(hrefs.sorted().last)
        let written = try AudioExtraction.extractAudio([one], from: package, into: directory)

        #expect(written[one] == AudioExtraction.destination(for: one, in: directory))
        for href in hrefs {
            let predicted = AudioExtraction.destination(for: href, in: directory)
            #expect(
                FileManager.default.fileExists(atPath: predicted.path) == (href == one),
                "only the chunk asked for is on disk")
        }
        // Two spellings of one member are one file.
        #expect(
            AudioExtraction.destination(for: "./" + one, in: directory)
                == AudioExtraction.destination(for: one, in: directory))
    }
}
