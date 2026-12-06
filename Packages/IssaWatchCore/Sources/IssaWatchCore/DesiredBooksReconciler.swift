import Foundation

/// Turns the iPhone's "Keep on Apple Watch" switches into things to do.
///
/// The iPhone does not send commands for these. It publishes the whole set
/// of books it wants on the Watch (`DesiredBooks`) in its application
/// context, which the Watch is handed whenever it next runs, and handed again
/// at every launch after that. So the same set arrives many times, and a set
/// can arrive out of date.
///
/// What makes that safe is remembering what has already been acted on. A
/// book is downloaded for its switch once: if the wearer later removes it on
/// the Watch, or Cleanup does, the switch still being on is not a reason to
/// fetch it again. A book is removed for its switch going off once. And a
/// set numbered below the last one acted on is ignored whole.
///
/// "Keep my current book on the Watch" only ever adds. When the iPhone moves
/// on to another book the one before it is left where it is, for the wearer
/// or for Cleanup: it may be the book in their ears.
public struct DesiredBooksReconciler: Equatable, Sendable, Codable {
    public enum Action: Equatable, Sendable {
        /// Fetch it when the system next allows: on Wi-Fi, at its leisure.
        case download(String)
        /// Take it off the Watch, or stop fetching it. Its place is kept.
        case remove(String)
    }

    /// The last revision acted on.
    public private(set) var revision: Int?
    /// The books whose switch has been acted on, and is still taken to be on.
    public private(set) var applied: Set<String>
    /// The books fetched for being the iPhone's current book.
    public private(set) var followed: Set<String>

    public init() {
        revision = nil
        applied = []
        followed = []
    }

    /// - Parameters:
    ///   - desired: what the iPhone's context says.
    ///   - onWatch: the books whose archives are on the Watch.
    ///   - inFlight: the books being downloaded.
    ///   - offered: the books the Watch's library offers, or nil while the
    ///     Watch has no catalogue: then nothing new is fetched, and nothing
    ///     is marked done, so the next pass tries again.
    ///   - playing: the book that is playing, which is never removed. Its
    ///     removal waits for a later pass.
    public mutating func reconcile(
        _ desired: DesiredBooks, onWatch: Set<String>, inFlight: Set<String>, offered: Set<String>?,
        playing: String?,
    ) -> [Action] {
        if let revision, desired.revision < revision { return [] }
        revision = desired.revision

        var actions: [Action] = []
        let switched = Set(desired.books)
        let current = desired.keepCurrent ? desired.current : nil

        // Switched off. Not while it is playing, and not if it is also the
        // book being followed.
        for id in applied.subtracting(switched).sorted() {
            if id == playing { continue }
            applied.remove(id)
            if id == current {
                followed.insert(id)
            } else if onWatch.contains(id) || inFlight.contains(id) {
                actions.append(.remove(id))
            }
        }

        // Switched on, in the order the iPhone lists them.
        var seen = Set<String>()
        for id in desired.books where seen.insert(id).inserted && !applied.contains(id) {
            if fetch(id, onWatch: onWatch, inFlight: inFlight, offered: offered, into: &actions) {
                applied.insert(id)
                followed.remove(id)
            }
        }

        if let current, !applied.contains(current), !followed.contains(current) {
            if fetch(current, onWatch: onWatch, inFlight: inFlight, offered: offered, into: &actions) {
                followed.insert(current)
            }
        }
        return actions
    }

    /// Whether the book is now accounted for: there already, or asked for.
    private func fetch(
        _ id: String, onWatch: Set<String>, inFlight: Set<String>, offered: Set<String>?,
        into actions: inout [Action],
    ) -> Bool {
        if onWatch.contains(id) || inFlight.contains(id) { return true }
        // Not a book the Watch can play, or not one it has heard of yet.
        guard let offered, offered.contains(id) else { return false }
        actions.append(.download(id))
        return true
    }
}
