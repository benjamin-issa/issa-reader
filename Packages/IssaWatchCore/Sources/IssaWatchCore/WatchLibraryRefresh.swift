import Foundation

/// Whether the Watch asks its library for the list of books, when something
/// would have it ask.
///
/// The list is the whole catalogue, in one request, and a Watch app comes to
/// the front at every raise of the wrist. Asked each time, that is dozens of
/// requests a day for a list that seldom changes, each of which can hang for
/// a minute where the library is out of reach. So coming to the front asks
/// only once the last list to arrive is a quarter of an hour old. The rest
/// ask whatever its age: the app starting, a sign-in, the wearer opening the
/// Library, and "Try again" are each someone wanting the list now.
///
/// And never two at once. One asked for while another is under way waits for
/// that one's answer, which is the same list.
public enum WatchLibraryRefresh: Equatable, Sendable {
    /// Ask now.
    case start
    /// Wait for the asking already under way.
    case join
    /// The list in hand is fresh enough.
    case skip

    /// What would have the Watch ask.
    public enum Reason: Equatable, Sendable {
        /// The app started, signed in.
        case launch
        /// An account was signed in to.
        case signIn
        /// The wearer opened the Library.
        case libraryOpened
        /// "Try again", where the list could not be had.
        case tryAgain
        /// The app came to the front.
        case activation
    }

    /// How old the last list must be before coming to the front asks for
    /// another.
    public static let activationInterval: TimeInterval = 15 * 60

    /// - Parameters:
    ///   - isUnderWay: an asking under the same session has not yet been
    ///     answered.
    ///   - lastSuccess: when the last list arrived under this session, or
    ///     nil if none has.
    public static func resolve(
        _ reason: Reason, isUnderWay: Bool, lastSuccess: Date?, now: Date,
    ) -> WatchLibraryRefresh {
        if isUnderWay { return .join }
        guard reason == .activation, let lastSuccess else { return .start }
        let age = now.timeIntervalSince(lastSuccess)
        // A clock put back is no measure of how old the list is.
        return age >= 0 && age < activationInterval ? .skip : .start
    }
}
