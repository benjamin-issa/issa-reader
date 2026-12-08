import Foundation
import IssaCore

/// Which stalled downloads to make again while the Watch app is in front.
///
/// A background transfer made while the app is in the background is made at
/// the system's discretion, whatever its session says, and so is one made in
/// the iPhone's session before 1.11.0 (80), when that session was
/// discretionary; in practice either waits for the charger. Made again while
/// the app is in front, from what had arrived, it does not
/// (`DownloadManager.remake`).
///
/// So while the app is in front, a transfer that is under way, on Wi-Fi, and
/// has had nothing for the stall time (`DownloadPresentation.stallAfter`) is
/// made again: once a visit, so that one held up by the library itself is
/// not made again every second. One that is moving never is.
public struct DownloadNudge: Equatable, Sendable {
    /// The books made again in this visit.
    private var nudged: Set<String> = []

    public init() {}

    /// - Parameters:
    ///   - states: each book with a download, by its manager's word.
    ///   - idle: how long since each book's count of bytes last moved
    ///     (`DownloadStallClock`). A book with none was not being timed.
    ///   - isOnWiFi: nil while the Watch has not heard where it stands.
    /// - Returns: the books to make again now, by id. Each is counted as
    ///   made again for the rest of the visit.
    public mutating func due(
        states: [String: DownloadManager.State], idle: [String: TimeInterval], isOnWiFi: Bool?,
    ) -> [String] {
        // Off Wi-Fi a transfer waits however it was made.
        guard isOnWiFi == true else { return [] }
        let due = states.compactMap { bookID, state -> String? in
            // Paused is the wearer's doing, and a failure the wearer's to try
            // again: neither is a transfer to make again.
            guard state.isActive, !nudged.contains(bookID),
                  let idle = idle[bookID], idle >= DownloadPresentation.stallAfter
            else { return nil }
            return bookID
        }.sorted()
        nudged.formUnion(due)
        return due
    }

    /// The app has left the screen: in the next visit each may be made
    /// again.
    public mutating func visitEnded() {
        nudged = []
    }
}
