import Foundation
import Testing

@testable import IssaEPUB

/// Runs against a readaloud EPUB produced by a real Storyteller alignment.
///
/// The synthetic fixture proves the parser handles the format as documented;
/// this proves it handles what the server actually emits. The book is
/// Barrie's *Peter and Wendy*, aligned by `web-v2.14.21`. The file is large
/// (~79 MB for five hours of narration, since the aligner embeds the audio), so
/// it is not committed: it is kept in the local stack's store, one folder per
/// server tag, at `Tools/docker/data/real-alignment/web-v2.14.21/pw2.epub` —
/// `web-v2.14.23/` and `web-v2.14.27/` hold the same bytes, since upgrading a
/// server does not re-align its books — and copied to `/tmp/pw2.epub` for a
/// run, from the current pin's folder. Produce a fresh one with:
///
///   cd Tools/docker && PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
///   # import a book with audio, POST /api/v2/books/{id}/process, then
///   curl -H "Authorization: Bearer $TOKEN" \
///     "$SERVER/api/v2/books/$UUID/files?format=readaloud" -o /tmp/pw2.epub
///
/// Skipped when the file is absent so the suite stays green on a clean checkout
/// — except on a release run (`ISSA_RELEASE_RUN=1`, see `ReleaseRun`), where an
/// absent file fails every test that needed it instead.
struct RealAlignmentTests {
    static let path = "/tmp/pw2.epub"

    static var available: Bool { ReleaseRun.shouldRun(needing: [path]) }

    @Test("parses a real aligned EPUB into a usable timeline",
          .enabled(if: RealAlignmentTests.available))
    func parsesRealAlignment() throws {
        guard ReleaseRun.require([Self.path]) else { return }
        let package = try EPUBPackage.open(url: URL(fileURLWithPath: Self.path))
        let timeline = SMILParser.timeline(for: package)

        #expect(!timeline.isEmpty, "real alignment produced no timeline entries")
        // Five hours of narration is thousands of sentences.
        #expect(timeline.entries.count > 1000)
        #expect(timeline.totalDuration > 3600)

        // The aligner writes this with a leading hyphen, unlike the spec's usual
        // example, so a reader that assumes the default highlights nothing.
        #expect(package.metadata.mediaActiveClass == "-epub-media-overlay-active")
        #expect((package.metadata.mediaDuration ?? 0) > 3600)
    }

    @Test("every entry is coherent and the timeline is monotonic",
          .enabled(if: RealAlignmentTests.available))
    func entriesAreCoherent() throws {
        guard ReleaseRun.require([Self.path]) else { return }
        let package = try EPUBPackage.open(url: URL(fileURLWithPath: Self.path))
        let timeline = SMILParser.timeline(for: package)

        var previous: TimeInterval = 0
        for entry in timeline.entries {
            #expect(entry.end > entry.start, "\(entry.fragmentID) has a non-positive clip")
            #expect(entry.duration >= SMILParser.minimumMeaningfulDuration)
            #expect(entry.cumulativeEnd > previous, "cumulative time went backwards at \(entry.fragmentID)")
            previous = entry.cumulativeEnd
            #expect(package.archive.contains(entry.audioHref), "missing audio \(entry.audioHref)")
            #expect(package.archive.contains(entry.textHref), "missing text \(entry.textHref)")
        }
        // The server aligns by the sentence, so no entry is a word of one: the
        // timeline is exactly the one it was before words were read.
        #expect(timeline.entries.allSatisfy { $0.sentenceID == nil })

        // Every track's clips ascend, so the entry playing when a track runs
        // out is its last, and the next file's first entry is the next entry:
        // the end of a file advances exactly as it did.
        let entries = timeline.entries
        let trackEnds = entries.indices.filter { index in
            index == entries.count - 1 || entries[index + 1].audioHref != entries[index].audioHref
        }
        #expect(trackEnds.count > 1)
        for index in trackEnds {
            #expect(timeline.entry(followingFileOf: entries[index]) == timeline.entry(following: entries[index]),
                    "at the end of \(entries[index].audioHref)")
        }
    }

    @Test("clips are contiguous within each track",
          .enabled(if: RealAlignmentTests.available))
    func clipsAreGaplessWithinTracks() throws {
        guard ReleaseRun.require([Self.path]) else { return }
        let package = try EPUBPackage.open(url: URL(fileURLWithPath: Self.path))
        let timeline = SMILParser.timeline(for: package)

        // The aligner collapses gaps so every second of a track belongs to some
        // sentence. Filler entries are dropped when the timeline is built, which
        // leaves small legitimate jumps, so this checks ordering rather than
        // exact adjacency.
        var lastByFile: [String: TimeInterval] = [:]
        for entry in timeline.entries {
            if let last = lastByFile[entry.audioHref] {
                #expect(entry.start >= last - 0.001,
                        "clips went backwards inside \(entry.audioHref) at \(entry.fragmentID)")
            }
            lastByFile[entry.audioHref] = entry.start
        }
        #expect(lastByFile.count > 1, "expected narration spread across several tracks")
    }

    @Test("every fragment resolves back to its own position",
          .enabled(if: RealAlignmentTests.available))
    func lookupsRoundTrip() throws {
        guard ReleaseRun.require([Self.path]) else { return }
        let package = try EPUBPackage.open(url: URL(fileURLWithPath: Self.path))
        let timeline = SMILParser.timeline(for: package)

        // Sample across the book rather than all several-thousand entries.
        for entry in stride(from: 0, to: timeline.entries.count, by: 97).map({ timeline.entries[$0] }) {
            let byFile = try #require(timeline.entry(inFile: entry.audioHref,
                                                     at: entry.start + entry.duration / 2))
            #expect(byFile.fragmentID == entry.fragmentID)

            let bookTime = try #require(timeline.bookTime(forFragment: entry.fragmentID))
            let byBookTime = try #require(timeline.entry(atBookTime: bookTime + entry.duration / 2))
            #expect(byBookTime.fragmentID == entry.fragmentID)
        }
    }

    @Test("the text fragments the SMIL references really exist in the markup",
          .enabled(if: RealAlignmentTests.available))
    func fragmentsExistInMarkup() throws {
        guard ReleaseRun.require([Self.path]) else { return }
        let package = try EPUBPackage.open(url: URL(fileURLWithPath: Self.path))
        let timeline = SMILParser.timeline(for: package)

        // Take one chapter and confirm its span ids are all present. This is
        // what makes highlighting possible at all: a fragment with no matching
        // element highlights nothing.
        let href = try #require(timeline.entries.first?.textHref)
        let html = String(decoding: try package.archive.read(href), as: UTF8.self)
        let chapterEntries = timeline.entries(inDocument: href)
        #expect(chapterEntries.count > 100)

        for entry in chapterEntries.prefix(200) {
            #expect(html.contains("id=\"\(entry.fragmentID)\""),
                    "markup has no element for \(entry.fragmentID)")
        }
    }
}
