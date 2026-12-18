import Foundation
import IssaCore

/// Everything the iPhone holds about its Apple Watch: what it tells the
/// Watch, and what the Watch has told it.
///
/// One value, so that what the iPhone's application context says and what
/// its Watch Settings page shows are read from the same place, and so that
/// each thing that can happen to it (a sign-out, a switch, a context from the
/// Watch) is one mutation with its consequences in it. `PhoneBridge` holds
/// one, saves it whenever it changes, and publishes `context` whenever that
/// does.
public struct PhoneBridgeState: Equatable, Sendable {
    public private(set) var auth = PhoneAuthLedger()
    /// The iPhone's copy of the Watch's settings.
    public private(set) var settings = WatchSettings()
    public private(set) var desired = PhoneDesired()
    /// The positions this iPhone wrote.
    public private(set) var writes = PhoneWrites()
    /// What the Watch has said of listening on it.
    public private(set) var listening = WatchListening()
    public private(set) var bookmarks = PhoneBookmarks()
    /// The bookmarks from the Watch waiting for the account they were made
    /// under. Never one in `bookmarks`: a bookmark is waiting or saved, not
    /// both. Kept through a sign-out, which is what they wait out.
    public private(set) var waitingBookmarks = PhoneWaitingBookmarks()
    /// What the Watch last said is on it. Nil until it has said.
    ///
    /// Never with the Watch's free space: that figure does not leave the
    /// Watch, and one a Watch sent regardless is dropped as it arrives.
    public private(set) var status: WatchStatus?
    /// The books "Remove" was pressed for, until the Watch says they are
    /// gone: the page stops listing one at once and does not wait to hear.
    /// Not kept between launches.
    public private(set) var removing: Set<String> = []
    /// The books added here that the Watch has yet to list, each with when
    /// it was added, for `waitLimit` at most. Only a Watch that says what it
    /// has acted on (`WatchStatus.ActedOn`) can say it has let a book go;
    /// one that does not, before 1.11.0 (80), is not asked after a book for
    /// ever. Not kept between launches.
    public private(set) var asked: [String: Date] = [:]
    /// The book playing on this iPhone, for the Watch's "Playing on iPhone".
    /// Not kept in this record between launches: a book that was playing
    /// when the app was last stopped is not playing now. The Watch has the
    /// last context sent all the same, and goes by the time in it
    /// (`PhoneNowPlaying.at`).
    public private(set) var nowPlaying: PhoneNowPlaying?

    public init() {}

    // MARK: - What the iPhone tells the Watch

    /// The iPhone's application context. Nil until the sign-in has once been
    /// known: until then there is nothing true to say.
    ///
    /// The books switched on, and the iPhone's own writes, are an account's
    /// and are said only while it is signed in.
    public var context: PhoneContext? {
        guard let status = auth.status else { return nil }
        let signedIn = status.state == .signedIn
        return PhoneContext(
            auth: status, settings: settings, desired: signedIn ? desired.wire : nil,
            writes: signedIn ? writes.wire : PositionWrites(), nowPlaying: nowPlaying)
    }

    // MARK: - The iPhone's own changes

    /// Takes in the app's report of its sign-in.
    ///
    /// - Parameter now: when it was reported (see `PhoneAuthLedger`).
    public mutating func observe(_ signIn: PhoneSignIn, at now: Date? = nil) {
        let change = auth.observe(signIn, at: now)
        if change == .epoch, auth.state == .signedOut {
            // The account's, and gone with it: the next account's books have
            // the same identifiers on the same library. The bookmarks waiting
            // stay: each says whose it is, and waits for that account.
            writes.removeAll()
            listening.removeAll()
        }
        if let owner = auth.owner { desired.adopt(owner: owner) }
    }

    /// Changes one or more settings, as the person holding the iPhone did.
    public mutating func changeSettings(at now: Date, _ change: (inout WatchSettings, Date) -> Void) {
        change(&settings, now)
        followSettings()
    }

    /// "Add to Apple Watch".
    ///
    /// A book larger than "Keep at most" could never stay on the Watch, so
    /// it is not asked for: it is held as wanted until the setting allows it
    /// (`PhoneKeepCheck`), and the page says why meanwhile.
    ///
    /// Pressed for a book still in the set, which the Watch has let go
    /// (`isDropped`), it asks for the book again. For one wanted and not let
    /// go, nothing changes.
    ///
    /// - Parameters:
    ///   - bytes: the size of the book's read-along, where the library gives
    ///     one. A book of unknown size is let through.
    ///   - now: when it was pressed.
    public mutating func keep(_ bookID: String, bytes: Int64? = nil, at now: Date = Date()) {
        let verdict = PhoneKeepCheck.verdict(
            bookBytes: bytes, keepAtMost: settings.keepAtMostBytes.value, otherBytes: 0)
        if verdict == .largerThanLimit, let bytes {
            desired.hold(bookID, bytes: bytes)
        } else if isDropped(bookID) {
            desired.askAgain(bookID)
            asked[bookID] = now
        } else if !desired.contains(bookID) {
            desired.keep(bookID, true)
            asked[bookID] = now
        }
        // Wanted again, so listed again, though the "Remove" that came before
        // may not have reached the Watch yet. That command carries the
        // revision it was sent at, and this switch has made a higher one:
        // the Watch keeps the book, or fetches it back, whichever of the two
        // it hears first (`DesiredBooksReconciler`).
        removing.remove(bookID)
    }

    /// "Remove", or the switch turned off: out of the set, and off the page.
    /// The command to the Watch is the bridge's to send.
    public mutating func remove(_ bookID: String) {
        desired.keep(bookID, false)
        asked[bookID] = nil
        if status?.books.contains(where: { $0.id == bookID }) ?? false { removing.insert(bookID) }
    }

    /// How long a book added here is waited for, by a Watch that does not
    /// say what it has acted on, before the page stops asking that Watch
    /// how it is getting on.
    public static let waitLimit: TimeInterval = 120

    /// Lets go of the books added more than `waitLimit` before `now`.
    public mutating func stopWaiting(at now: Date) {
        asked = asked.filter { now.timeIntervalSince($0.value) < Self.waitLimit }
    }

    /// The iPhone moved to another book.
    public mutating func setCurrent(_ bookID: String?) {
        desired.setCurrent(bookID)
    }

    /// A book began playing on the iPhone, or stopped.
    public mutating func setNowPlaying(_ playing: PhoneNowPlaying?) {
        nowPlaying = playing
    }

    public mutating func record(write timestamp: Double, for bookID: String) {
        writes.record(timestamp, for: bookID)
    }

    /// A bookmark from the Watch was saved: remembered as saved, and no
    /// longer waiting.
    public mutating func note(bookmark id: String) {
        bookmarks.note(id)
        waitingBookmarks.remove(id)
    }

    /// Keeps a bookmark from the Watch until its account can have it. One
    /// already saved is not kept again: it is a delivery of one the reader
    /// has, and may since have deleted.
    public mutating func wait(bookmark: Annotation, for owner: BookmarkOwner) {
        guard !bookmarks.contains(bookmark.id) else { return }
        waitingBookmarks.add(bookmark, for: owner)
    }

    /// Takes back bookmarks that waited in another copy of this record: the
    /// one a launch held before it could read the kept one.
    public mutating func keepWaiting(_ other: PhoneWaitingBookmarks) {
        for entry in other.entries { wait(bookmark: entry.bookmark, for: entry.owner) }
    }

    /// "Sign out of Watch" was pressed: shown at once, and confirmed by the
    /// Watch's next word.
    public mutating func expectSignedOutWatch() {
        status?.signedIn = false
    }

    // MARK: - What the Watch says

    /// Takes in the Watch's application context.
    public mutating func receive(_ context: WatchContext) {
        receive(status: context.status)
        if let theirs = context.settings {
            // Per setting, the later change stands. Whether the Watch is then
            // behind is answered by the context itself: it changes if this
            // copy did, and is sent only when it changed.
            settings = settings.receiving(theirs).settings
            followSettings()
        }
        listening.note(context)
    }

    /// Takes in what the Watch says is on it.
    public mutating func receive(status theirs: WatchStatus) {
        var theirs = theirs
        theirs.freeBytes = nil
        status = theirs
        let listed = Set(theirs.books.map(\.id))
        // A book that is gone has been removed. One still listed, in any
        // state, is one the Watch has yet to act on the command for: a poll
        // answered first would otherwise bring back its ring or its tick.
        removing = removing.filter { listed.contains($0) }
        asked = asked.filter { !listed.contains($0.key) }
    }

    /// "Keep my current book on the Watch" is a setting, which either device
    /// may change, and the set the Watch acts on says the same. And "Keep at
    /// most", raised, lets in the books it was holding back.
    private mutating func followSettings() {
        desired.setKeepsCurrent(settings.keepCurrentBook.value)
        desired.release(fitting: settings.keepAtMostBytes.value)
    }
}

// MARK: - What the pages read

public extension PhoneBridgeState {
    /// The books the Watch has, or is fetching, less any just removed.
    var booksOnWatch: [WatchBookStatus] {
        (status?.books ?? []).filter { !removing.contains($0.id) }
    }

    /// Whether a book is wanted on the Watch, or there: it was added here
    /// (even one held back for its size, which is still wanted), or the
    /// Watch has it anyway, fetched from the Watch itself. Either way,
    /// "Remove" takes it off the Watch. Not a book the Watch has let go.
    func keeps(_ bookID: String) -> Bool {
        (desired.contains(bookID) && !isDropped(bookID)) || desired.held[bookID] != nil
            || booksOnWatch.contains { $0.id == bookID }
    }

    /// Whether the Watch acted on the book's latest Add and no longer has
    /// it: cleared once finished, removed on the Watch, pushed off by "Keep
    /// at most", or given up for want of room. The book stays in the set the
    /// Watch is sent, which does not fetch it again for that, and is shown
    /// as not there, with Add, which asks for it again.
    func isDropped(_ bookID: String) -> Bool {
        guard desired.contains(bookID), let status, let acted = status.acted,
              !status.books.contains(where: { $0.id == bookID })
        else { return false }
        return acted.revision >= (desired.added[bookID] ?? 0) && acted.books.contains(bookID)
    }

    /// Whether a book added here, that the Watch has yet to list, is still
    /// to be asked after: always, of a Watch that says what it has acted
    /// on, since it is yet to act on this one; of one that does not, for
    /// `waitLimit` after the add.
    func awaitsWatch(_ bookID: String) -> Bool {
        status?.acted != nil || asked[bookID] != nil
    }

    /// What the other books on the Watch, or on their way to it, take up:
    /// the app's own files, by the sizes the Watch gave for them. The one
    /// thing the iPhone may count against "Keep at most".
    func bytesOnWatch(excluding bookID: String) -> Int64 {
        booksOnWatch.filter { $0.id != bookID }.reduce(Int64(0)) { total, book in
            let (sum, overflowed) = total.addingReportingOverflow(max(book.bytes, 0))
            return overflowed ? .max : sum
        }
    }
}

// MARK: - Kept between launches

public extension PhoneBridgeState {
    /// The state as it rests in the app's preferences. No credential is in
    /// it, since none is in the state.
    var propertyList: [String: Any] {
        var writer = LinkWriter.payload()
        writer.set(Key.auth, auth.fields)
        writer.set(Key.settings, settings.propertyList)
        writer.set(Key.desired, desired.fields)
        writer.set(Key.writes, writes.fields)
        writer.set(Key.listening, listening.fields)
        writer.set(Key.bookmarks, bookmarks.saved as [Any])
        // Left out when none wait, so the record is as an older build wrote
        // it. An older build saving over it drops them: only a downgrade.
        writer.set(Key.bookmarksWaiting, waitingBookmarks.isEmpty ? nil : waitingBookmarks.propertyList)
        writer.set(Key.status, status?.fields)
        return writer.values
    }

    /// Reads kept state. It never fails: a part that is missing, or that this
    /// version cannot read, starts again from nothing, and the Watch's next
    /// context fills in what it can.
    init(propertyList: [String: Any]?) {
        self.init()
        guard let propertyList, let fields = try? LinkFields(payload: propertyList) else { return }
        auth = PhoneAuthLedger(fields.optionalFields(Key.auth))
        settings = fields.optionalFields(Key.settings).map { WatchSettings(propertyList: $0.values) } ?? settings
        desired = PhoneDesired(fields.optionalFields(Key.desired))
        writes = PhoneWrites(fields.optionalFields(Key.writes))
        listening = WatchListening(fields.optionalFields(Key.listening))
        bookmarks = PhoneBookmarks(fields.optionalArray(Key.bookmarks))
        waitingBookmarks = PhoneWaitingBookmarks(fields.optionalArray(Key.bookmarksWaiting))
        // Waiting or saved, never both, whatever was kept.
        for id in bookmarks.saved { waitingBookmarks.remove(id) }
        status = fields.optionalFields(Key.status).flatMap { try? WatchStatus($0) }
        status?.freeBytes = nil
        followSettings()
    }

    private enum Key {
        static let auth = "auth"
        static let settings = "settings"
        static let desired = "desired"
        static let writes = "writes"
        static let listening = "listening"
        static let bookmarks = "bookmarks"
        static let bookmarksWaiting = "bookmarksWaiting"
        static let status = "status"
    }
}
