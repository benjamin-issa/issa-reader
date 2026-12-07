import Foundation
import IssaCore
import IssaWatchCore
import Observation
import SwiftUI
import UIKit

/// The Watch's book covers: small, fetched once, and kept.
///
/// A cover is asked of the library at the size the Watch draws it, written
/// under `Covers/`, and from then on read from there, so the books on the
/// Watch keep their covers with no network and no sign-in. A book with no
/// cover yet, or none at all, is drawn as a tile with its initial.
@Observable
@MainActor
final class WatchCovers {
    private var images: [String: UIImage] = [:]
    /// Books the library has said have no cover, so a row scrolling by does
    /// not ask again each time it appears.
    private var absences = WatchCoverAbsences()
    private var loading: Set<String> = []
    private let directory: URL

    /// The longest edge asked for, in pixels: the hero's cover at the
    /// Watch's own scale, which every smaller cover is drawn down from.
    private static let pixels = 240

    init(root: URL) {
        directory = root.appending(path: "Covers", directoryHint: .isDirectory)
    }

    func image(for bookID: String) -> UIImage? { images[bookID] }

    /// The cover as it was kept, for the player: its own screen, the
    /// system's Now Playing and the complications. Nil for a book whose
    /// cover was never fetched.
    func data(for bookID: String) -> Data? {
        try? Data(contentsOf: file(for: bookID))
    }

    private func file(for bookID: String) -> URL {
        directory.appending(path: "\(bookID.safePathComponent).img")
    }

    /// Finds a book's cover: in memory, on disk, or from the library.
    ///
    /// - Parameter fetch: asks the library for the cover. Nil when there is
    ///   no library to ask, signed out or in a fixture.
    func load(_ bookID: String, fetch: (@Sendable (Int) async -> WatchCoverAnswer)?) async {
        guard images[bookID] == nil, !absences.isAbsent(bookID), loading.insert(bookID).inserted else { return }
        defer { loading.remove(bookID) }

        let file = file(for: bookID)
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            images[bookID] = image
            return
        }
        guard let fetch else { return }
        // A row that scrolled away calls its asking off, and that is no
        // answer: the cover is asked for again when the row comes back.
        let answer = await fetch(Self.pixels)
        guard case let .cover(data) = answer else {
            absences.note(answer, for: bookID)
            return
        }
        // An answer that is not a picture is the library's word too, and
        // asking again would only bring the same bytes.
        guard let image = UIImage(data: data) else {
            absences.note(.absent, for: bookID)
            return
        }
        images[bookID] = image
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            IssaLog.failure("save watch cover", error)
        }
    }

    /// A book has left the Watch and the library: its cover goes with it.
    func forget(_ bookID: String) {
        images[bookID] = nil
        try? FileManager.default.removeItem(at: file(for: bookID))
    }

    /// Signed out: the covers of books that are not on the Watch belong to a
    /// library it can no longer see.
    func prune(keeping kept: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".img") {
            let id = String(name.dropLast(4))
            guard !kept.contains(id) else { continue }
            images[id] = nil
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
        absences = WatchCoverAbsences()
    }
}
