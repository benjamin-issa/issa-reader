import Foundation
import IssaCore
import IssaEPUB
import Testing

@testable import IssaReader_iOS

/// Which chapter opening a book lands on.
///
/// The reverse of the listening ladder, and the half a listener actually sees:
/// they finish a drive, pick the phone up, and the book has to open where the
/// car left off. The audio position the car wrote names a track, which is not a
/// chapter of anything — only the media overlay can turn one into the other.
@Suite("Where opening a book lands")
@MainActor
struct ReaderLandingTests {
    private final class BundleMarker {}

    static func package() throws -> EPUBPackage {
        let bundle = Bundle(for: BundleMarker.self)
        let url = try #require(bundle.url(forResource: "readalong", withExtension: "epub"),
                               "the fixture is not in the test bundle")
        return try EPUBPackage.open(url: url)
    }

    static func timeline(_ package: EPUBPackage) -> SMILTimeline {
        SMILParser.timeline(for: package)
    }

    static func audioLocator(_ href: String, _ progress: Double?) -> ReadiumLocator {
        ReadiumLocator(
            href: href, type: "audio/mpeg",
            locations: .init(totalProgression: progress))
    }

    /// When the stored position was written, as the server keeps it: epoch
    /// **milliseconds**, on a day this decade.
    static let storedMillis = 1_766_070_000_000.0
    /// The same instant as `open` hands it over: through the position's own
    /// conversion, so the test and the app cannot disagree about the unit.
    static var storedAt: Date {
        StoredPosition(locator: audioLocator("OEBPS/Audio/track2.mp3", nil), timestamp: storedMillis).writtenAt
    }
    /// An anchor's stamp is epoch **seconds**. A second after the position,
    /// and a minute before it: a slip between the two units puts the anchor
    /// decades away from it, on the wrong side of one of these.
    static let secondAfter = storedMillis / 1000 + 1
    static let secondBefore = storedMillis / 1000 - 60
    /// Written with the position by the audiobook engine, whose two readings
    /// of the clock can put the anchor a millisecond before it.
    static let millisecondBefore = storedMillis / 1000 - 0.001

    /// The drive-then-read case. The stored href is a track, so no spine item
    /// matches it; the anchor names the same track and an offset, and the
    /// overlay says which sentence that is. The anchor is the car's own,
    /// written just after the position.
    @Test("an audio position written by the car lands on the sentence its anchor names")
    func anAudioPositionWrittenByTheCarLandsOnTheSentenceItsAnchorNames() throws {
        let package = try Self.package()
        let landing = ReaderModel.resolveLanding(
            stored: Self.audioLocator("OEBPS/Audio/track2.mp3", 0.9),
            storedAt: Self.storedAt,
            anchor: AudioAnchor(audioHref: "OEBPS/Audio/track2.mp3", offset: 1.0, writtenAt: Self.secondAfter),
            package: package, timeline: Self.timeline(package))

        #expect(landing.how == .audioAnchor)
        #expect(landing.index == 1, "track two narrates the second chapter")
        #expect(landing.restoring?.locations?.fragments == ["ch02-s0"])
    }

    /// The 2026-09-09 shape, on this side of the bridge. The anchor names the
    /// server's single upload, which the EPUB's overlay has never heard of, so
    /// there is no sentence to land on and the whole-book fraction is all that
    /// is left. Approximate — but it is the reader's own number, not the other
    /// clock's, so it is bounded.
    @Test("an anchor naming the original upload falls back to progression")
    func anAnchorNamingTheOriginalUploadFallsBackToProgression() throws {
        let package = try Self.package()
        let stored = Self.audioLocator("The Outsider.mp3", 0.5181)
        let landing = ReaderModel.resolveLanding(
            stored: stored,
            storedAt: nil,
            anchor: AudioAnchor(audioHref: "The Outsider.mp3", offset: 16, writtenAt: 1),
            package: package, timeline: Self.timeline(package))

        #expect(landing.how == .progression)
        let expected = try #require(
            ReaderModel.spinePosition(atTotalProgression: 0.5181, in: package))
        #expect(landing.index == expected.index)
    }

    /// A reading position names its own chapter, and an anchor left over from
    /// some earlier listening must not get a vote. This is the case the audio
    /// branch has to stay out of: it re-anchors on a sentence, and doing that
    /// to a text position would throw away the character offset the reader
    /// actually stopped at.
    @Test("a text position is untouched by the anchor")
    func aTextPositionIsUntouchedByTheAnchor() throws {
        let package = try Self.package()
        let stored = ReadiumLocator(
            href: "OEBPS/ch02.xhtml", type: "application/xhtml+xml",
            locations: .init(fragments: ["ch02-s1"], totalProgression: 0.8))
        let landing = ReaderModel.resolveLanding(
            stored: stored,
            storedAt: nil,
            anchor: AudioAnchor(audioHref: "OEBPS/Audio/track1.mp3", offset: 0, writtenAt: 1),
            package: package, timeline: Self.timeline(package))

        #expect(landing.how == .storedHref)
        #expect(landing.index == 1)
        #expect(landing.restoring == stored, "the reader's own locator, not a synthesised one")
    }

    // MARK: - An anchor older than the position

    /// Listened to on this device, then listened on elsewhere: the position
    /// is newer than this device's anchor, and is where the listener is. The
    /// anchor names the second chapter; the position's own fraction, the first.
    @Test("an anchor older than the stored position gives way to the position's own fraction")
    func anOlderAnchorGivesWayToProgression() throws {
        let package = try Self.package()
        let expected = try #require(ReaderModel.spinePosition(atTotalProgression: 0.1, in: package))
        try #require(expected.index != 1, "the fraction has to name another chapter than the anchor")

        let landing = ReaderModel.resolveLanding(
            stored: Self.audioLocator("OEBPS/Audio/track2.mp3", 0.1),
            storedAt: Self.storedAt,
            anchor: AudioAnchor(audioHref: "OEBPS/Audio/track2.mp3", offset: 1.0, writtenAt: Self.secondBefore),
            package: package, timeline: Self.timeline(package))

        #expect(landing.how == .progression)
        #expect(landing.index == expected.index)
    }

    /// The same two places with the anchor written after the position: the
    /// anchor wins, which is what makes the test above a test of age.
    @Test("an anchor newer than the stored position lands on its sentence")
    func aNewerAnchorLandsOnItsSentence() throws {
        let package = try Self.package()
        let landing = ReaderModel.resolveLanding(
            stored: Self.audioLocator("OEBPS/Audio/track2.mp3", 0.1),
            storedAt: Self.storedAt,
            anchor: AudioAnchor(audioHref: "OEBPS/Audio/track2.mp3", offset: 1.0, writtenAt: Self.secondAfter),
            package: package, timeline: Self.timeline(package))

        #expect(landing.how == .audioAnchor)
        #expect(landing.index == 1)
    }

    /// This device's own listening: the engine wrote the position and its
    /// anchor together, the anchor's clock reading a millisecond earlier.
    /// They are one record, and the anchor's sentence is the exact place.
    @Test("an anchor written with the stored position lands on its sentence")
    func anAnchorWrittenWithThePositionLandsOnItsSentence() throws {
        let package = try Self.package()
        let landing = ReaderModel.resolveLanding(
            stored: Self.audioLocator("OEBPS/Audio/track2.mp3", 0.1),
            storedAt: Self.storedAt,
            anchor: AudioAnchor(audioHref: "OEBPS/Audio/track2.mp3", offset: 1.0, writtenAt: Self.millisecondBefore),
            package: package, timeline: Self.timeline(package))

        #expect(landing.how == .audioAnchor)
        #expect(landing.index == 1)
    }

    /// With no fraction to land by, an older anchor is still a sentence of
    /// this book, and beats the front of it.
    @Test("an older anchor is the last resort when the position has no fraction")
    func anOlderAnchorIsTheLastResort() throws {
        let package = try Self.package()
        let landing = ReaderModel.resolveLanding(
            stored: Self.audioLocator("OEBPS/Audio/track2.mp3", nil),
            storedAt: Self.storedAt,
            anchor: AudioAnchor(audioHref: "OEBPS/Audio/track2.mp3", offset: 1.0, writtenAt: Self.secondBefore),
            package: package, timeline: Self.timeline(package))

        #expect(landing.how == .olderAudioAnchor)
        #expect(landing.index == 1)
        #expect(landing.restoring?.locations?.fragments == ["ch02-s0"])
    }

    /// Through `open`, as a reader meets it: the book opens on the position's
    /// fraction, not the old anchor's sentence, and closing it writes nothing
    /// — the landing is the place the server holds.
    @Test("opening with an older anchor lands by the fraction, and closing writes nothing")
    func openingWithAnOlderAnchorLandsByTheFraction() async throws {
        let stored = StoredPosition(
            locator: Self.audioLocator("OEBPS/Audio/track2.mp3", 0.1), timestamp: Self.storedMillis)
        let opening = try ReaderOpening(epub: ReaderOpening.readalongFixture(), position: stored)
        defer { opening.tearDown() }
        let model = opening.model()
        model.loadAudioAnchor = {
            AudioAnchor(audioHref: "OEBPS/Audio/track2.mp3", offset: 1.0, writtenAt: Self.secondBefore)
        }
        var writes = 0
        model.enqueuePosition = { _, _, _ in
            writes += 1
            return true
        }
        let package = try Self.package()
        let expected = try #require(ReaderModel.spinePosition(atTotalProgression: 0.1, in: package))
        try #require(expected.index != 1)

        await model.open(pageSize: CGSize(width: 340, height: 560))

        try #require(model.phase == .ready)
        #expect(model.chapterIndex == expected.index, "the old anchor's chapter was opened")
        await model.saveProgress()
        #expect(writes == 0, "closing on the place the server holds wrote it again")
    }
}
