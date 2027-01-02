import Foundation
import IssaCore

/// A locator for a place inside an audiobook, on the audio's own clock.
///
/// The href is the track, since that is the only resource an audiobook has,
/// and `totalProgression` is what every other client reads to show percent
/// complete, Storyteller's own web player included.
///
/// A pure function of four things, so that every device that plays a book's
/// narration chunks writes the same locator for the same place. The car's
/// writer has its own copy of this arithmetic (`AppModel.audioLocator`), and
/// the Apple Watch writes through this one; a test in `IssaSharedTests` holds
/// the two to the same answer, so a place saved on the wrist is the place the
/// car would have saved.
public enum AudioLocator {
    /// - Parameters:
    ///   - manifest: the track list being played.
    ///   - trackIndex: which playable track the audio is in.
    ///   - bookProgress: how far through the whole book, 0...1.
    ///   - chapterTitle: the chapter the listener is in, or an empty string
    ///     where the book has none to name. On a manifest synthesised over
    ///     narration chunks a chapter is not a track, and a track's own title
    ///     would read "Track 87" for a place the reader knows as chapter
    ///     twelve.
    public static func make(
        manifest: AudiobookManifest,
        trackIndex: Int,
        bookProgress: Double,
        chapterTitle: String,
    ) -> ReadiumLocator {
        let tracks = manifest.playableTracks
        let index = min(trackIndex, max(tracks.count - 1, 0))
        let track = tracks.indices.contains(index) ? tracks[index] : nil
        let trackStart = manifest.startTime(ofTrackAt: index)
        let seconds = bookProgress * manifest.totalDuration - trackStart
        let within = (track?.duration ?? 0) > 0 ? seconds / (track?.duration ?? 1) : 0
        return ReadiumLocator(
            href: track?.href ?? "",
            type: track?.type ?? "audio/mpeg",
            title: track.map { chapterTitle.isEmpty ? manifest.title(of: $0, at: index) : chapterTitle },
            locations: .init(
                // The seconds, which is all Storyteller 3 goes by; see
                // `ReadiumLocator.fragment(atSeconds:)`.
                fragments: ReadiumLocator.fragment(atSeconds: max(seconds, 0)).map { [$0] },
                progression: (within.asProgression ?? 0),
                totalProgression: bookProgress,
            ),
        )
    }

    /// The same, read off a coordinator as it stands.
    @MainActor
    public static func make(for coordinator: AudiobookCoordinator) -> ReadiumLocator {
        make(
            manifest: coordinator.manifest,
            trackIndex: coordinator.trackIndex,
            bookProgress: coordinator.bookProgress,
            chapterTitle: coordinator.chapterTitle,
        )
    }
}
