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
/// **Added again on the iPhone, a book is fetched again.** The iPhone shows
/// a book the Watch has let go with its Add button, though it is still in
/// the set (`WatchStatus.ActedOn`), and pressed, that names the book under a
/// revision of its own (`DesiredBooks.added`). One above the last set acted
/// on is a new request, made since: the book is asked for as one switched
/// on for the first time is, and one still here is only noted.
///
/// **A book is acted on once its download has begun**, not when it is asked
/// for. The app begins what a pass asks for one book at a time, after the
/// pass, and watchOS stops a Watch app between one moment and the next: a
/// book marked as done when it was asked for, and stopped before it was
/// begun, would stay wanted and never arrive. So a `.download` is asked for
/// again by every pass until the app says it has begun it, or put it on its
/// stalled list (`began`), or a pass finds it on its way.
///
/// "Keep my current book on the Watch" only ever adds. When the iPhone moves
/// on to another book the one before it is left where it is, for the wearer
/// or for Cleanup: it may be the book in their ears.
///
/// **What has been acted on belongs to one sign-in on the iPhone.** When
/// another account signs in there, its set arrives empty, or as that
/// account's own, under a new epoch. Read against the last account's memory
/// that would be a list of removals, and the Watch keeps its books through
/// a sign-out and a change of account alike. So a new epoch begins with
/// nothing remembered: nothing is removed for it, and what the new set asks
/// for that is not already on the Watch is fetched.
///
/// The revision is forgotten with the rest, and a new epoch is any epoch
/// but the one remembered, lower as readily as higher. An iPhone app that
/// was deleted and installed again counts its revisions from nothing, and
/// its sets would otherwise be ignored as out of date until it had counted
/// past the old install's.
///
/// **A removal the iPhone asks for by command** (`PhoneTransfer.remove`) is
/// sent on every switch-off, as well as the book being dropped from the set,
/// and the two arrive in either order: the command is queued and may be
/// hours behind. Two things keep that from ending wrongly.
///
/// A book the command took off the Watch is still remembered as acted on, so
/// a set that still lists it, because the one that drops it has not arrived,
/// does not fetch it back.
///
/// And the command says which revision it was sent at, with the book
/// switched off (`removalCommanded`). A set numbered above that which lists
/// the book was switched on again afterwards. If such a set has already
/// arrived, the command is out of date and is not obeyed; if it arrives
/// later, the book is fetched again, though it was once acted on. So a
/// switch turned off and back on ends with the book on the Watch whichever
/// way the two arrive, and one turned off ends with it gone.
public struct DesiredBooksReconciler: Equatable, Sendable, Codable {
    public enum Action: Equatable, Sendable {
        /// Fetch it when the system next allows: on Wi-Fi, at its leisure.
        case download(String)
        /// Take it off the Watch, or stop fetching it. Its place is kept.
        case remove(String)
        /// A removal the iPhone commanded, which was waiting for the book to
        /// stop playing, is called off: the book was switched on again.
        case keep(String)
    }

    /// The last revision acted on.
    public private(set) var revision: Int?
    /// The iPhone sign-in everything here was built under.
    public private(set) var epoch: Int?
    /// The books whose switch has been acted on, and is still taken to be on.
    public private(set) var applied: Set<String>
    /// The books fetched for being the iPhone's current book.
    public private(set) var followed: Set<String>
    /// The books the iPhone commanded off the Watch, each with the revision
    /// its command was sent at, until a set numbered above it has been seen.
    public private(set) var commanded: [String: Int]

    public init() {
        revision = nil
        epoch = nil
        applied = []
        followed = []
        commanded = [:]
    }

    /// - Parameters:
    ///   - desired: what the iPhone's context says, or nil when it says
    ///     nothing: the iPhone is signed out. That is not an empty set, and
    ///     nothing is done about it: a sign-out keeps the Watch's books.
    ///   - epoch: the iPhone's sign-in epoch, from the same context.
    ///   - onWatch: the books whose archives are on the Watch.
    ///   - inFlight: the books being downloaded.
    ///   - offered: the books the Watch's library offers, or nil while the
    ///     Watch has no catalogue: then nothing new is fetched, and nothing
    ///     is marked done, so the next pass tries again.
    ///   - playing: the book that is playing, which is never removed. Its
    ///     removal waits for a later pass.
    public mutating func reconcile(
        _ desired: DesiredBooks?, epoch: Int, onWatch: Set<String>, inFlight: Set<String>, offered: Set<String>?,
        playing: String?,
    ) -> [Action] {
        guard let desired else { return [] }
        if let known = self.epoch, known != epoch {
            // Another sign-in on the iPhone, or another install of its app.
            // Its set is not a verdict on the books the last one asked for,
            // and its revisions are not counted from where the last one's
            // were.
            revision = nil
            applied = []
            followed = []
            commanded = [:]
        }
        self.epoch = epoch
        if let revision, desired.revision < revision { return [] }
        let before = revision
        revision = desired.revision

        var actions: [Action] = []
        let switched = Set(desired.books)
        let current = desired.keepCurrent ? desired.current : nil

        // Commanded off, and now overtaken by a set numbered above the
        // command. One that lists the book switched it on again afterwards.
        for (id, at) in commanded.sorted(by: { $0.key < $1.key }) where desired.revision > at {
            commanded[id] = nil
            guard switched.contains(id) else { continue }
            applied.remove(id)
            // Still here only if its going was waiting on the player.
            if onWatch.contains(id) { actions.append(.keep(id)) }
        }

        // Added again since the last set acted on: asked for afresh, below.
        for id in switched where applied.contains(id) {
            if let at = desired.added[id], at > (before ?? .min) { applied.remove(id) }
        }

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

        // Switched on, in the order the iPhone lists them. One asked for now
        // is marked when it has begun.
        var seen = Set<String>()
        for id in desired.books where seen.insert(id).inserted && !applied.contains(id) {
            if fetch(id, onWatch: onWatch, inFlight: inFlight, offered: offered, into: &actions) == .inHand {
                applied.insert(id)
                followed.remove(id)
            }
        }

        if let current, !applied.contains(current), !followed.contains(current), !seen.contains(current) {
            if fetch(current, onWatch: onWatch, inFlight: inFlight, offered: offered, into: &actions) == .inHand {
                followed.insert(current)
            }
        }
        return actions
    }

    /// What the Watch tells the iPhone of the sets it has acted on: the
    /// newest, and the books of it in hand. A book still being asked for, or
    /// one the Watch cannot fetch yet, is not among them. Nil until a set has
    /// been acted on.
    public var acted: WatchStatus.ActedOn? {
        revision.map { WatchStatus.ActedOn(revision: $0, books: applied) }
    }

    /// The app has begun the download a `.download` asked for, or put the
    /// book on its stalled list with the reason it could not: either way it
    /// is in hand, and it is not asked for again while its switch stays on,
    /// or while it is the iPhone's current book.
    ///
    /// - Parameter desired: the set the `.download` was asked for under.
    public mutating func began(_ id: String, for desired: DesiredBooks) {
        if desired.books.contains(id) {
            applied.insert(id)
            followed.remove(id)
        } else if desired.keepCurrent, desired.current == id {
            followed.insert(id)
        }
    }

    /// The iPhone's "Remove" for a book has arrived (`PhoneTransfer.remove`).
    ///
    /// - Parameters:
    ///   - revision: the revision the command says it was sent at, with the
    ///     book switched off. Nil from a sender that does not say: then the
    ///     command is always obeyed, and is taken to be as new as the newest
    ///     set seen.
    ///   - latest: the newest set the iPhone has published, as far as the
    ///     Watch has heard, whether or not it has been acted on yet.
    /// - Returns: whether to take the book off the Watch. False when a set
    ///   numbered above the command already lists the book: it was switched
    ///   on again after the command was sent, and the command is the older
    ///   word.
    public mutating func removalCommanded(_ bookID: String, at revision: Int?, latest: DesiredBooks?) -> Bool {
        if let revision, let latest, latest.revision > revision, latest.books.contains(bookID) {
            return false
        }
        let seen = [self.revision, latest?.revision].compactMap(\.self).max()
        if let at = revision ?? seen {
            commanded[bookID] = max(at, commanded[bookID] ?? at)
        } else {
            // No set has ever been seen: the first that lists the book is
            // newer than this command, whatever its number.
            commanded[bookID] = Int.min
        }
        return true
    }

    /// Where a book a switch wants stands.
    private enum Wanted {
        /// On the Watch, or on its way.
        case inHand
        /// Asked for in this pass.
        case asked
        /// Not something the Watch can fetch yet.
        case notYet
    }

    private func fetch(
        _ id: String, onWatch: Set<String>, inFlight: Set<String>, offered: Set<String>?,
        into actions: inout [Action],
    ) -> Wanted {
        if onWatch.contains(id) || inFlight.contains(id) { return .inHand }
        // Not a book the Watch can play, or not one it has heard of yet.
        guard let offered, offered.contains(id) else { return .notYet }
        actions.append(.download(id))
        return .asked
    }

    // MARK: - Kept between launches

    private enum CodingKeys: String, CodingKey {
        case revision, epoch, applied, followed, commanded
    }

    /// Reads what an earlier launch kept. Every part is optional, so a
    /// record written before a part existed is read for what it has and not
    /// thrown away: without it the Watch would fetch again every book the
    /// wearer had removed.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        revision = try container.decodeIfPresent(Int.self, forKey: .revision)
        epoch = try container.decodeIfPresent(Int.self, forKey: .epoch)
        applied = try container.decodeIfPresent(Set<String>.self, forKey: .applied) ?? []
        followed = try container.decodeIfPresent(Set<String>.self, forKey: .followed) ?? []
        commanded = try container.decodeIfPresent([String: Int].self, forKey: .commanded) ?? [:]
    }
}
