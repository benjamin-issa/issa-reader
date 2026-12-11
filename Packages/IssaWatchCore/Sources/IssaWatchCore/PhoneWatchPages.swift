import Foundation
import IssaCore

// What the iPhone's Watch pages say, worked out from the bridge's state and
// the library, with no view in it: the Settings row, the Watch Settings page,
// the Add books page, and the button on a book's own screen.

/// The words on the iPhone's Watch pages, as the design gives them.
public enum PhoneWatchCopy {
    public static let settingsRow = "Watch Settings"

    public static let headerTitle = "Your Apple Watch"
    public static let headerInstalled = "Issa Reader is on it"

    public static let onWatchHeader = "On your Watch"
    public static let remove = "Remove"
    public static let addBooks = "Add books to your Watch"
    public static let onWatchNote =
        "Remove takes a book off the Watch only. It stays on this iPhone and in your library, with your place and bookmarks."

    public static let downloadsHeader = "Downloads"
    public static let keepCurrent = "Keep my current book on the Watch"
    public static let removeFinished = "Remove finished books"
    public static let keepAtMost = "Keep at most"
    public static let downloadsNote =
        "A finished book is removed a day later. When the Watch is full, the book you opened longest ago goes first."

    public static let listeningHeader = "Listening"
    public static let speaker = "Watch speaker"
    public static let doubleTap = "Double tap"
    public static let actionButton = "Action button"
    /// The design's sentence, and then the one thing only the Watch's own
    /// Settings can do: the Action button is given to an app there, once.
    public static let listeningNote =
        "The same choices are in Settings on the Watch. Assign Issa Reader to the Action button in the Watch's Settings."

    public static let continuingHeader = "Continuing on your iPhone"
    public static let offerContinue = "Offer to continue on iPhone"
    public static let continuingNote =
        "When on, a card on the iPhone offers to carry on from the place where you stopped listening on the Watch."

    public static let accountHeader = "Account"
    public static let accountRow = "Signed in on the Watch"
    public static let accountSame = "Same as this iPhone"
    public static let signOutWatch = "Sign out of Watch"
    public static let accountNote = "The Watch's downloads stay on it. Signing back in is a tap on the Watch."

    public static let addBooksTitle = "Add books"
    /// What the Watch can promise: at once while its app is open, since a
    /// download it begins in the background is the system's to schedule.
    public static let addBooksNote =
        "Add a book and your Watch downloads it over Wi-Fi. It starts straight away while Issa Reader is open on "
        + "the Watch; otherwise the Watch fetches it when it can. Remove it here, or on the Watch."
    public static let addBooksEmpty = "No read-along books in your library yet."
    public static let currentlyReading = "Currently reading"
    public static let allBooks = "All books"

    public static let addToWatch = "Add to Apple Watch"
    public static let removeFromWatch = "Remove from Apple Watch"
    /// Beside the tick on a book's own screen.
    public static let onAppleWatch = "On Apple Watch"
    public static let waitingForWatch = "Waiting for your Watch"
    public static let waitingForWiFi = "Waiting for Wi-Fi"
    public static let waitingToDownload = "Waiting to download"
    public static let paused = "Paused"

    /// "Downloading · 42%".
    public static func downloading(_ fraction: Double) -> String {
        "Downloading · \(WatchText.percent(fraction))"
    }

    public static let signedIn = "Signed in"
    public static let signedOut = "Signed out"
    public static let notSignedInYet = "Not signed in yet"
    public static let onYourWatch = "On your Watch"
    public static let downloadingToWatch = "Downloading to Watch"

    /// A wanted book that cannot arrive without the wearer doing something
    /// on the Watch. The Watch gives no reason, and the iPhone has none to
    /// guess from: how much room the Watch has is not the iPhone's to know.
    public static let needsAttention = "Couldn't download. Open Issa Reader on your Watch to see why."
    /// A book that fits within "Keep at most" only once others have gone.
    public static let displaces = "To make room, the Watch will remove the book you opened longest ago."

    /// A book larger, on its own, than "Keep at most" allows: "Dracula is
    /// 2.4 GB, more than your Keep at most setting (2 GB). Raise it in
    /// Downloads to keep this book on the Watch."
    public static func largerThanLimit(title: String, bytes: Int64, keepAtMost: Int64) -> String {
        "\(title) is \(ByteCountText.text(bytes)), more than your Keep at most setting "
            + "(\(WatchKeepAtMost.title(keepAtMost))). Raise it in Downloads to keep this book on the Watch."
    }

    public static let continueButton = "Continue"

    public static func title(_ policy: WatchSettings.SpeakerPolicy) -> String {
        switch policy {
        case .askEachSession: "Ask each session"
        case .alwaysAllow: "Always allow"
        case .never: "Never"
        }
    }

    public static func title(_ action: WatchSettings.ButtonAction) -> String {
        switch action {
        case .playPause: "Play / pause"
        case .bookmark: "Bookmark"
        }
    }

    /// "1.5 GB of books". The Watch's free space is the Watch's to show: it
    /// is never sent to the iPhone, so no "free" figure follows.
    public static func storage(_ bytes: Int64) -> String {
        bytes > 0 ? "\(ByteCountText.text(bytes)) of books" : storageEmpty
    }

    public static let storageEmpty = "No books yet"
}

/// Where a book stands on the Watch, as the iPhone's pages say it.
enum WatchStanding: Equatable {
    /// After the book's size, in the same quiet line: "On your Watch".
    case plain(String)
    /// A line of its own, in the warning colour.
    case warning(String)

    /// The state a Watch gives a wanted book that cannot arrive until the
    /// wearer does something there, most often for want of room. Matched by
    /// its name on the wire: the constant itself is the Watch's to declare.
    private static let needsAttention = WatchBookStatus.State(rawValue: "needsAttention")

    /// Nil for a state a later version of the Watch app names: the book
    /// still shows, with its size and nothing claimed about it.
    init?(_ state: WatchBookStatus.State) {
        switch state {
        case .onWatch: self = .plain(PhoneWatchCopy.onYourWatch)
        case .downloading, .waiting, .paused: self = .plain(PhoneWatchCopy.downloadingToWatch)
        case .failed, Self.needsAttention: self = .warning(PhoneWatchCopy.needsAttention)
        default: return nil
        }
    }

    var plain: String? {
        if case let .plain(text) = self { text } else { nil }
    }

    var warning: String? {
        if case let .warning(text) = self { text } else { nil }
    }
}

/// Whether a book added to the Watch can be kept there, as far as the
/// iPhone may judge.
///
/// The iPhone is never told how much room the Watch has. What it does know
/// is the wearer's own limit, "Keep at most", and what the app's books on
/// the Watch take up, and those two answer the question that can be answered
/// before anything is sent: a book larger than the limit can never stay, and
/// one that fits only beside fewer books than are there will push one out.
/// Whether the Watch itself has the room is the Watch's to say, afterwards
/// (`PhoneWatchCopy.needsAttention`).
public enum PhoneKeepCheck: Equatable, Sendable {
    /// Within the limit, beside everything already there.
    case fits
    /// Within the limit on its own, and over it with what is already there:
    /// the Watch will remove the book opened longest ago to make room.
    case fitsByDisplacing
    /// Larger than the limit all by itself. It is not asked for until the
    /// limit is raised.
    case largerThanLimit
    /// The library gave no size. Let through: the Watch will find out.
    case unknownSize

    /// - Parameters:
    ///   - bookBytes: the size of the book's read-along, where known.
    ///   - keepAtMost: the "Keep at most" setting, in bytes.
    ///   - otherBytes: what the other books on the Watch, or on their way to
    ///     it, take up.
    public static func verdict(bookBytes: Int64?, keepAtMost: Int64, otherBytes: Int64) -> PhoneKeepCheck {
        guard let bookBytes, bookBytes > 0 else { return .unknownSize }
        guard bookBytes <= keepAtMost else { return .largerThanLimit }
        let (total, overflowed) = bookBytes.addingReportingOverflow(max(otherBytes, 0))
        return overflowed || total > keepAtMost ? .fitsByDisplacing : .fits
    }

    /// Whether the book may be asked of the Watch.
    public var isAllowed: Bool { self != .largerThanLimit }
}

/// The iPhone's Watch Settings page, and the row in Settings that leads to it.
public struct WatchSettingsPage: Equatable, Sendable {
    /// One book on the Watch, or on its way there.
    public struct BookRow: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        /// "640 MB", or "3.2 GB · Downloading to Watch".
        public let detail: String
        /// Said under it in the warning colour, for a book that cannot
        /// arrive as things stand.
        public let warning: String?
    }

    /// At the right of the Settings row: "Signed in". Nil until the Watch
    /// has said.
    public let rowValue: String?
    /// "Issa Reader is on it · Signed in".
    public let headerSubtitle: String
    /// "1.5 GB of books".
    public let storage: String
    /// How full the storage bar is drawn: the books against "Keep at most",
    /// since the Watch's own room is not the iPhone's to know.
    public let storageFraction: Double
    public let books: [BookRow]
    /// The value beside "Signed in on the Watch".
    public let account: String
    /// Whether "Sign out of Watch" has anything to sign out.
    public let offersSignOut: Bool

    /// - Parameter titles: the library's titles by book, for a book the
    ///   Watch reported with none.
    public init(state: PhoneBridgeState, titles: [String: String] = [:]) {
        let signedIn = state.status?.signedIn
        rowValue = signedIn.map { $0 ? PhoneWatchCopy.signedIn : PhoneWatchCopy.signedOut }
        headerSubtitle = [PhoneWatchCopy.headerInstalled, rowValue].compactMap(\.self).joined(separator: " · ")
        switch signedIn {
        case true?: account = PhoneWatchCopy.accountSame
        case false?: account = PhoneWatchCopy.signedOut
        case nil: account = PhoneWatchCopy.notSignedInYet
        }
        offersSignOut = signedIn == true

        books = state.booksOnWatch.map { book in
            let size = book.bytes > 0 ? ByteCountText.text(book.bytes) : nil
            let standing = WatchStanding(book.state)
            // A book that is whole needs no more said than its size: the
            // heading it is under says where it is.
            let place = book.state == .onWatch ? nil : standing?.plain
            return BookRow(
                id: book.id,
                title: book.title.isEmpty ? titles[book.id] ?? "" : book.title,
                detail: [size, place].compactMap(\.self).joined(separator: " · "),
                warning: standing?.warning)
        }
        // The Watch's own figure, less what has just been removed here and
        // the Watch has yet to let go of.
        let leaving = (state.status?.books ?? [])
            .filter { state.removing.contains($0.id) && $0.state == .onWatch }
            .reduce(Int64(0)) { $0 + max($1.bytes, 0) }
        let used = max((state.status?.usedBytes ?? 0) - leaving, 0)
        storage = PhoneWatchCopy.storage(used)
        let limit = state.settings.keepAtMostBytes.value
        storageFraction = limit > 0 ? min(Double(used) / Double(limit), 1) : (used > 0 ? 1 : 0)
    }
}

/// The Add books page: the library's read-along books, the ones being read
/// first, each with the button that adds it to the Watch or says where it
/// stands there.
public struct WatchAddBooks: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        /// What stands at the end of the row, and on the book's own screen.
        public enum Control: Equatable, Sendable {
            /// Not asked for, and not on the Watch: ⊕, which adds it. Also a
            /// book the Watch fetched and has since let go.
            case add
            /// Asked for, and the Watch has not yet said it has heard.
            ///
            /// - Parameter isFollowed: whether the iPhone still asks the
            ///   Watch how it is getting on: no longer, two minutes after the
            ///   add, of a Watch that never says what it has acted on. The
            ///   row says the same either way.
            case waitingForWatch(isFollowed: Bool)
            /// The Watch has it on its list and has not begun.
            case waiting
            /// A ring as far as the book has got, with a stop square: a tap
            /// takes the book off the Watch's list.
            case downloading(fraction: Double)
            /// The ring where the Watch's wearer stopped it.
            case paused(fraction: Double)
            /// A tick, behind which is "Remove from Apple Watch".
            case onWatch
            /// It cannot arrive as things stand; the warning under the row
            /// says why.
            case attention
            /// A state a later Watch names: the ring where the Watch says the
            /// book has got, and nothing claimed for it.
            case other(fraction: Double)

            /// Whether the book is asked for and on its way: while one is on
            /// screen, the iPhone asks the Watch how it is getting on.
            public var isInFlight: Bool {
                switch self {
                case let .waitingForWatch(isFollowed): isFollowed
                case .waiting, .downloading, .paused: true
                case .add, .onWatch, .attention, .other: false
                }
            }
        }

        public let id: String
        public let title: String
        /// "640 MB", where the size is known.
        public let size: String?
        /// Where the book stands, in the control's words: "Downloading ·
        /// 42%". Nil for a book not asked for, for one whose warning says
        /// it, and for one in a state this iPhone has no words for.
        public let line: String?
        public let control: Control
        /// Whether the book is wanted on the Watch, or there: "Remove" is
        /// offered for it.
        public let isOn: Bool
        /// Said under the row in the warning colour: the book cannot arrive
        /// as things stand, and what would change that.
        public let warning: String?
        /// Said under the row, quietly: what keeping this book will cost.
        public let note: String?

        /// "640 MB · Downloading · 42%": the line under the title on the
        /// Add books page. Empty where neither is known.
        public var status: String { [size, line].compactMap(\.self).joined(separator: " · ") }
    }

    /// One of the page's two lists, under its title.
    public struct Section: Identifiable, Equatable, Sendable {
        public let title: String
        public let rows: [Row]
        public var id: String { title }
    }

    /// "Currently reading", where any book is, then "All books", the rest
    /// A to Z (`ReadingOrder`). A list with nothing in it is left out.
    public let sections: [Section]

    /// Every row, in the page's order.
    public var rows: [Row] { sections.flatMap(\.rows) }

    /// Whether any book on the page is on its way: while one is, the page
    /// asks the Watch how it is getting on, and otherwise it does not.
    public var hasBookInFlight: Bool { rows.contains { $0.control.isInFlight } }

    /// Whether a book can go to the Watch at all: one with a read-along the
    /// library can serve. The Watch plays nothing else.
    public static func offers(_ book: Book) -> Bool {
        !book.isLocal && book.servableFormats.contains(.readaloud)
    }

    /// The size of the edition the Watch would fetch, where the library
    /// gives one.
    public static func bytes(of book: Book) -> Int64? {
        book.readaloud?.$fileSize.flatMap { $0 > 0 ? $0 : nil }
    }

    public init(state: PhoneBridgeState, library: [Book]) {
        let groups = ReadingOrder.groups(library.filter(Self.offers)).map { Self.row(for: $0, state: state) }
        sections = [
            Section(title: PhoneWatchCopy.currentlyReading, rows: groups.reading),
            Section(title: PhoneWatchCopy.allBooks, rows: groups.rest),
        ].filter { !$0.rows.isEmpty }
    }

    /// One book's row: also what the book's own screen shows.
    public static func row(for book: Book, state: PhoneBridgeState) -> Row {
        let onWatch = state.booksOnWatch.first { $0.id == book.uuid }
        let bytes = onWatch.map(\.bytes).flatMap { $0 > 0 ? $0 : nil } ?? Self.bytes(of: book)
        let size = bytes.map { ByteCountText.text($0) }
        let isOn = state.keeps(book.uuid)

        var warning = onWatch.flatMap { WatchStanding($0.state) }?.warning
        var note: String?
        // For a book that is wanted and not there yet, what the iPhone can
        // tell before the Watch has tried. What the Watch found on trying
        // comes first: it knows more.
        if warning == nil, isOn, onWatch?.state != .onWatch {
            let limit = state.settings.keepAtMostBytes.value
            switch PhoneKeepCheck.verdict(
                bookBytes: bytes, keepAtMost: limit, otherBytes: state.bytesOnWatch(excluding: book.uuid)) {
            case .largerThanLimit:
                warning = bytes.map {
                    PhoneWatchCopy.largerThanLimit(title: book.title, bytes: $0, keepAtMost: limit)
                }
            case .fitsByDisplacing:
                note = PhoneWatchCopy.displaces
            case .fits, .unknownSize:
                break
            }
        }
        let control = Self.control(
            onWatch: onWatch, isOn: isOn, hasWarning: warning != nil, isFollowed: state.awaitsWatch(book.uuid))
        return Row(
            id: book.uuid, title: book.title, size: size, line: Self.line(control, onWatch: onWatch),
            control: control, isOn: isOn, warning: warning, note: note)
    }

    /// - Parameters:
    ///   - onWatch: what the Watch last said of the book, if it has.
    ///   - isOn: whether the book is wanted on the Watch, or there.
    ///   - hasWarning: whether the book cannot arrive as things stand.
    ///   - isFollowed: for a book wanted and not yet listed, whether the
    ///     Watch is still to be asked after it (`PhoneBridgeState.awaitsWatch`).
    static func control(onWatch: WatchBookStatus?, isOn: Bool, hasWarning: Bool, isFollowed: Bool) -> Row.Control {
        if hasWarning { return .attention }
        guard let onWatch else { return isOn ? .waitingForWatch(isFollowed: isFollowed) : .add }
        switch onWatch.state {
        case .onWatch: return .onWatch
        case .downloading: return .downloading(fraction: onWatch.fraction)
        case .waiting: return .waiting
        case .paused: return .paused(fraction: onWatch.fraction)
        // A state a later Watch names: on its list, as far as it has got,
        // and nothing more is claimed for it, nor waited for.
        default: return .other(fraction: onWatch.fraction)
        }
    }

    /// What follows the size: where the book stands, in the control's words.
    /// Nil for a book not asked for, for one whose warning says it, and for
    /// one in a state this iPhone has no words for.
    static func line(_ control: Row.Control, onWatch: WatchBookStatus?) -> String? {
        switch control {
        case .add, .attention, .other: nil
        case .waitingForWatch: PhoneWatchCopy.waitingForWatch
        // Off Wi-Fi only where the Watch said so: one that did not say gives
        // no reason, and none is made up for it.
        case .waiting: onWatch?.offWiFi == true ? PhoneWatchCopy.waitingForWiFi : PhoneWatchCopy.waitingToDownload
        case let .downloading(fraction): PhoneWatchCopy.downloading(fraction)
        case .paused: PhoneWatchCopy.paused
        case .onWatch: PhoneWatchCopy.onYourWatch
        }
    }
}
