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
}
