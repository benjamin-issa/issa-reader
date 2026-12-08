import Foundation

/// Which of the Watch's two download managers fetches a book, when the
/// wearer or the iPhone asks for one.
///
/// Each asker has a manager of its own, a background session with its own
/// identifier. Until 1.11.0 (80) the iPhone's was discretionary, which in
/// practice waited for the charger, and the wearer asking for a book it held
/// moved the book to the wearer's, which did not wait. Neither waits now, so
/// a book stays where it is: moved, a book part-fetched would start again
/// from nothing.
public enum WatchDownloadRouting {
    /// - Parameters:
    ///   - origin: who is asking.
    ///   - holder: the manager that already has the book's download, in
    ///     whatever state, if one does.
    /// - Returns: the manager to start, or resume, the book in; nil where
    ///   there is nothing to do.
    public static func manager(
        askedBy origin: StalledDownloads.Origin, heldBy holder: StalledDownloads.Origin?,
    ) -> StalledDownloads.Origin? {
        guard let holder, holder != origin else { return origin }
        // The iPhone asking for a book the wearer is fetching changes
        // nothing. The wearer asking for one the iPhone's manager holds,
        // "Resume" or "Try again", carries it on there.
        return origin == .wearer ? holder : nil
    }

    /// Whether to make again, under its session as it is now, each of the
    /// iPhone's transfers that has not received a byte
    /// (`DownloadManager.restartUnbegun`): once a launch, after the system's
    /// transfers have been taken back on, and once there is a library to ask
    /// with a token to ask it with. Made any sooner, a transfer would carry
    /// no token, or no library's address.
    public static func remakesWaiting(isReattached: Bool, hasLibrary: Bool, hasRemade: Bool) -> Bool {
        isReattached && hasLibrary && !hasRemade
    }
}
