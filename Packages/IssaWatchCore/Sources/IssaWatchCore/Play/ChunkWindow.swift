import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback

/// Which of a book's narration chunks are kept unpacked on the Watch.
///
/// A read-along is one archive with the narration inside it, cut into chunks
/// of a few minutes. The iPhone unpacks all of them beside the archive and so
/// keeps the book's audio twice. The Watch has neither the room for a second
/// copy nor anywhere to spend the minutes unpacking one, so the archive stays
/// the only copy and a few chunks around the place being played are unpacked
/// at a time: the one before it, the one playing, and the next two.
///
/// Two ahead, because a chunk ends by itself and the next must already be
/// there: the player opens it the moment the last one runs out, and by then
/// it is too late to start inflating it. One behind, because "back fifteen
/// seconds" near the start of a chunk lands in the one before.
public enum ChunkWindow {
    public static let behind = 1
    public static let ahead = 2

    /// The chunks to keep while `centre` plays, in a book of `count`.
    /// Empty for a book with none.
    public static func kept(around centre: Int, count: Int) -> ClosedRange<Int>? {
        guard count > 0 else { return nil }
        let middle = min(max(centre, 0), count - 1)
        return max(middle - behind, 0) ... min(middle + ahead, count - 1)
    }

    /// The same chunks in the order to unpack them: the one about to play,
    /// then what follows it, then what came before.
    public static func order(around centre: Int, count: Int) -> [Int] {
        guard let kept = kept(around: centre, count: count) else { return [] }
        let middle = min(max(centre, 0), count - 1)
        return [middle] + kept.filter { $0 > middle } + kept.filter { $0 < middle }
    }

    /// Which of the chunks on disk to remove once `centre` is playing.
    public static func evictions(present: Set<Int>, around centre: Int, count: Int) -> [Int] {
        guard let kept = kept(around: centre, count: count) else { return present.sorted() }
        return present.filter { !kept.contains($0) }.sorted()
    }
}

/// Keeps the window on disk: unpacks what it needs from the archive, removes
/// what has fallen out of it, and measures each chunk as it arrives.
///
/// One at a time, which the actor gives for nothing: an unpacking and a
/// removal never meet over one file, and two moves made in a burst (a held
/// skip button) are answered in the order they were made.
public actor ChunkWindowStore {
    /// The book's chunks, in the order they play. An index into this list is
    /// a track of the manifest built over it.
    public let hrefs: [String]
    public let directory: URL
    private let package: EPUBPackage
    /// Lengths measured so far, by href: what was already known when the
    /// book was opened, and every chunk measured since.
    private var durations: [String: TimeInterval]
    /// How many chunks have been unpacked since this was made, for the log
    /// and for a test that wants to know the window moved.
    public private(set) var unpacked = 0

    /// - Parameter durations: the lengths already measured for this book.
    public init(
        hrefs: [String], package: EPUBPackage, directory: URL, durations: [String: TimeInterval],
    ) {
        self.hrefs = hrefs
        self.package = package
        self.directory = directory
        self.durations = durations
    }

    /// Where the chunk at `index` is, or will be.
    public nonisolated func url(of index: Int) -> URL? {
        hrefs.indices.contains(index)
            ? AudioExtraction.destination(for: hrefs[index], in: directory) : nil
    }

    /// Which chunks are unpacked now.
    public func present() -> Set<Int> {
        Set(hrefs.indices.filter { index in
            url(of: index).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        })
    }

    /// Every length measured so far.
    public func measured() -> [String: TimeInterval] { durations }

    /// Makes sure the chunk at `index` is unpacked, and nothing else: what a
    /// seek, a chapter jump or the first play waits on.
    ///
    /// - Returns: whether it is there. False for an index the book does not
    ///   have, an archive that would not give it up, or a task that was
    ///   cancelled part-way.
    @discardableResult
    public func prepare(_ index: Int) async -> Bool {
        guard hrefs.indices.contains(index) else { return false }
        return await unpack([index]).contains(index)
    }

    /// Brings the whole window round `centre`: unpacks what is missing,
    /// nearest first, then removes every chunk outside it.
    ///
    /// The removal comes last and only once the window is whole, so a move
    /// that fails half-way leaves more on disk, never less.
    ///
    /// - Returns: the chunks on disk afterwards.
    @discardableResult
    public func settle(around centre: Int) async -> Set<Int> {
        let wanted = ChunkWindow.order(around: centre, count: hrefs.count)
        let arrived = await unpack(wanted)
        var onDisk = present()
        guard arrived.count == wanted.count else { return onDisk }
        for index in ChunkWindow.evictions(present: onDisk, around: centre, count: hrefs.count) {
            guard let url = url(of: index) else { continue }
            try? FileManager.default.removeItem(at: url)
            onDisk.remove(index)
        }
        IssaLog.info("chunk window moved", [
            "centre": String(centre),
            "kept": onDisk.sorted().map(String.init).joined(separator: ","),
            "of": String(hrefs.count),
        ])
        return onDisk
    }

    /// Unpacks the chunks named that are not on disk yet, in the order
    /// given, and measures the new ones.
    ///
    /// - Returns: which of them are on disk afterwards.
    private func unpack(_ indices: [Int]) async -> Set<Int> {
        var there: Set<Int> = []
        var fresh: [String: URL] = [:]
        for index in indices {
            guard let url = url(of: index) else { continue }
            if FileManager.default.fileExists(atPath: url.path) {
                there.insert(index)
                // A chunk a past listen left behind unmeasured: an app
                // closed between the unpacking and the measuring.
                if durations[hrefs[index]] == nil { fresh[hrefs[index]] = url }
                continue
            }
            guard !Task.isCancelled else { break }
            do {
                // One at a time through the package's own extraction, which
                // writes beside the destination and renames: a chunk is on
                // disk whole or not at all.
                _ = try AudioExtraction.extractAudio([hrefs[index]], from: package, into: directory)
                there.insert(index)
                fresh[hrefs[index]] = url
                unpacked += 1
            } catch {
                IssaLog.failure("unpack narration chunk", error, ["chunk": String(index)])
            }
        }
        await measure(fresh)
        return there
    }

    /// Measures chunks that have just arrived and keeps their lengths beside
    /// them, where the next opening of the book reads them.
    ///
    /// The overlay states only where each sentence ends, so a chunk's own
    /// length is a little more than the overlay can say. Each chunk's real
    /// length is learnt as it passes through the window, and a book listened
    /// to once from end to end has every one.
    private func measure(_ files: [String: URL]) async {
        guard !files.isEmpty else { return }
        let before = durations.count
        durations = await ChunkDurations.measure(files, cached: durations)
        guard durations.count > before else { return }
        try? ChunkDurations.save(durations, toDirectory: directory)
    }
}
