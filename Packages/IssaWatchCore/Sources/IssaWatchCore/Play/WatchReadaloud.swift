import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback

/// A read-along on the Watch, opened far enough to play it: the archive, its
/// overlay, and a track list over the narration inside it.
///
/// The iPhone's `ReadaloudSource` does this by unpacking every chunk first.
/// This does it with none unpacked. The track list is built over the files'
/// names, each where the extraction will write it when its turn in the window
/// comes (`ChunkWindowStore`), and over lengths that are measured where a
/// chunk has passed through before and taken from the overlay where it has
/// not.
public struct WatchReadaloud: Sendable {
    public let package: EPUBPackage
    public let timeline: SMILTimeline
    public let manifest: AudiobookManifest
    public let chapters: [AudiobookChapter]
    /// Every chunk's file, by archive href, whether or not it is on disk.
    public let files: [String: URL]
    /// The folder chunks are unpacked into.
    public let directory: URL
    private let title: String?

    public enum Failure: Error, Equatable, Sendable {
        /// The archive opens and has no narration in it.
        case noNarration
    }

    /// The chunks in the order they play: one per track of `manifest`.
    public var hrefs: [String] { manifest.playableTracks.map(\.href) }

    /// Opens the archive and reads its overlay.
    ///
    /// Blocking: it reads the archive's directory and parses every chapter's
    /// overlay, which for a long book is tens of thousands of sentences.
    /// Callers run it off the main actor.
    ///
    /// - Parameters:
    ///   - archive: the read-along as it was downloaded.
    ///   - audioDirectory: where its chunks are unpacked, and where their
    ///     measured lengths are kept.
    ///   - title: the book's title as the library has it, which is better
    ///     than the one inside the archive where the two differ.
    /// - Throws: whatever opening the archive throws, or `Failure`.
    public static func open(archive: URL, audioDirectory: URL, title: String?) throws -> WatchReadaloud {
        let package = try EPUBPackage.open(url: archive)
        let durations = ChunkDurations.load(fromDirectory: audioDirectory)
        let timeline = SMILParser.timeline(for: package, fileDurations: durations)
        let opened = WatchReadaloud(
            package: package, timeline: timeline, directory: audioDirectory,
            durations: durations, title: title)
        guard !timeline.isEmpty, !opened.manifest.playableTracks.isEmpty else {
            throw Failure.noNarration
        }
        return opened
    }

    /// The same book with lengths measured since it was opened: its tracks
    /// and its chapters are the ones it had, and only the clock is truer.
    public func remeasured(with durations: [String: TimeInterval]) -> WatchReadaloud {
        WatchReadaloud(
            package: package, timeline: timeline, directory: directory,
            durations: durations, title: title)
    }

    private init(
        package: EPUBPackage, timeline: SMILTimeline, directory: URL,
        durations: [String: TimeInterval], title: String?,
    ) {
        var files: [String: URL] = [:]
        for entry in timeline.entries where files[entry.audioHref] == nil {
            files[entry.audioHref] = AudioExtraction.destination(for: entry.audioHref, in: directory)
        }
        let built = ChunkManifest.make(
            timeline: timeline, package: package, audioFiles: files,
            durations: durations, title: title)
        self.package = package
        self.timeline = timeline
        self.directory = directory
        self.title = title
        manifest = built.manifest
        chapters = built.chapters
        self.files = built.files
    }

    /// A window over this book's chunks.
    public func window() -> ChunkWindowStore {
        ChunkWindowStore(
            hrefs: hrefs, package: package, directory: directory,
            durations: ChunkDurations.load(fromDirectory: directory))
    }
}
