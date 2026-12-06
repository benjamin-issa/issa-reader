import Foundation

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
    /// What the Watch last said is on it. Nil until it has said.
    ///
    /// Never with the Watch's free space: that figure does not leave the
    /// Watch, and one a Watch sent regardless is dropped as it arrives.
    public private(set) var status: WatchStatus?
    /// The books "Remove" was pressed for, until the Watch says they are
    /// gone: the page stops listing one at once and does not wait to hear.
    /// Not kept between launches.
    public private(set) var removing: Set<String> = []
    /// The books switched back on while their "Remove" was still on its way
    /// to the Watch (see `PhoneDesired.reassert`).
    private var returning: Set<String> = []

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
            writes: signedIn ? writes.wire : PositionWrites())
    }

    // MARK: - The iPhone's own changes

    /// Takes in the app's report of its sign-in.
    public mutating func observe(_ signIn: PhoneSignIn) {
        let change = auth.observe(signIn)
        if change == .epoch, auth.state == .signedOut {
            // The account's, and gone with it: the next account's books have
            // the same identifiers on the same library.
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

    /// "Keep on Apple Watch", switched on.
    ///
    /// A book larger than "Keep at most" could never stay on the Watch, so
    /// it is not asked for: it is held as wanted until the setting allows it
    /// (`PhoneKeepCheck`), and the page says why meanwhile.
    ///
    /// - Parameter bytes: the size of the book's read-along, where the
    ///   library gives one. A book of unknown size is let through.
    public mutating func keep(_ bookID: String, bytes: Int64? = nil) {
        let verdict = PhoneKeepCheck.verdict(
            bookBytes: bytes, keepAtMost: settings.keepAtMostBytes.value, otherBytes: 0)
        if verdict == .largerThanLimit, let bytes {
            desired.hold(bookID, bytes: bytes)
        } else {
            desired.keep(bookID, true)
        }
        // Wanted again, so listed again, though the "Remove" that came before
        // may not have reached the Watch yet. `receive(status:)` sees to it
        // that the book ends up there whichever of the two arrives first.
        if removing.remove(bookID) != nil { returning.insert(bookID) }
    }

    /// "Remove", or the switch turned off: out of the set, and off the page.
    /// The command to the Watch is the bridge's to send.
    public mutating func remove(_ bookID: String) {
        desired.keep(bookID, false)
        returning.remove(bookID)
        if status?.books.contains(where: { $0.id == bookID }) ?? false { removing.insert(bookID) }
    }

    /// The iPhone moved to another book.
    public mutating func setCurrent(_ bookID: String?) {
        desired.setCurrent(bookID)
    }

    public mutating func record(write timestamp: Double, for bookID: String) {
        writes.record(timestamp, for: bookID)
    }

    public mutating func note(bookmark id: String) {
        bookmarks.note(id)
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
        let states = Dictionary(theirs.books.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        // A book that is gone, or is being fetched afresh, has been removed.
        removing = removing.filter { states[$0] == .onWatch }
        for bookID in returning {
            switch states[bookID] {
            case nil:
                // Removed after it was switched back on. Asked for again, in
                // case the Watch acted on the switch before the command.
                returning.remove(bookID)
                if desired.contains(bookID) { desired.reassert() }
            case .onWatch?:
                // The command has not been carried out yet.
                break
            default:
                // On its way back: the Watch heard both.
                returning.remove(bookID)
            }
        }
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

    /// Whether a book's "Keep on Apple Watch" switch is on: it was switched
    /// on here (even one held back for its size, which is still wanted), or
    /// the Watch has it anyway, fetched from the Watch itself. Either way,
    /// turning the switch off takes it off the Watch.
    func keeps(_ bookID: String) -> Bool {
        desired.contains(bookID) || desired.held[bookID] != nil || booksOnWatch.contains { $0.id == bookID }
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
        static let status = "status"
    }
}
