#if !os(tvOS)
import Foundation
import IssaCore

/// The words of the screens a reader without Storyteller sees, in one place:
/// the design's, exactly as written, and the few lines it left to be written
/// (what went wrong, and what a book's download is doing).
@MainActor
enum CatalogCopy {
    // MARK: Sign-in

    static let withoutStoryteller = "Use Issa Reader without Storyteller"
    static let withoutStorytellerCaption = "Read your own EPUB files, or browse an OPDS catalog."

    // MARK: Add your books

    static let addBooksEyebrow = "Without Storyteller"
    static let addBooksTitle = "Add your books."
    static var addBooksLead: String {
        "Books you add are kept on this \(LocalDevice.noun), along with your place and highlights."
    }
    static let catalogCardTitle = "Add an OPDS catalog"
    static let catalogCardDetail = "Browse and download books from an online catalog."
    static let filesCardTitle = "Choose EPUB files"
    static var filesCardDetail: String {
        #if os(macOS)
        "From Finder or iCloud Drive. They're copied here and read on this Mac only."
        #else
        "From Files or iCloud Drive. They're copied here and read on this \(LocalDevice.noun) only."
        #endif
    }
    static var addBooksFooter: String {
        "Issa Reader contacts a catalog only to browse and download. Your books stay on this \(LocalDevice.noun)."
    }

    // MARK: Add a catalog

    static let addCatalogTitle = "Add a catalog"
    static let addressLabel = "Catalog address"
    static let addressExample = "https://books.example.org/opds"
    static let addressHelper = "The OPDS address from your library or book server."
    static func found(_ name: String) -> String { "Found “\(name)”" }
    static let noSignInNeeded = "No sign-in needed."
    static let nameLabel = "Name"
    static let nameHelper = "Shown in your list. Filled in from the catalog; change it if you like."
    static let addCatalog = "Add Catalog"
    static let nothingDownloaded = "Nothing is downloaded until you choose a book."

    static let asksToSignIn = "This catalog asks you to sign in."
    static let useItsCredentials = "Use the username and password for this catalog."
    /// The same, when the address typed handed the question on to another
    /// host: the reader is told whose username and password are being asked
    /// for before they type them.
    static func useCredentials(for host: String) -> String { "Use the username and password for \(host)." }
    static let usernameLabel = "Username"
    static let passwordLabel = "Password"
    static let signInAndAdd = "Sign in and Add Catalog"
    static let notEncrypted = "Not encrypted — this catalog is on http://."
    static func signInOver(_ address: String) -> String { "Sign in over \(address) (not encrypted)" }
    static let plainTextWarning =
        "Your password would cross this network as plain text. Nothing is sent until you press the button."

    static let checking = "Looking for a catalog…"
    static let alreadyListed = "This catalog is already on your list."
    static var couldNotSave: String { "The catalog couldn't be saved on this \(LocalDevice.noun). Try again." }

    /// Why an address did not turn out to be a catalog, or a sign-in did not
    /// work, as one line under the form.
    static func failure(_ error: OPDSError) -> String {
        switch error {
        case .unreachable:
            "Couldn't reach this address. Check it, and that this \(LocalDevice.noun) is online."
        case .notACatalog:
            "Something answered at this address, but it isn't an OPDS catalog."
        case .signInRequired:
            "That username or password wasn't accepted."
        case .unsupportedSignIn:
            "This catalog uses a kind of sign-in Issa Reader doesn't support."
        case let .server(status):
            "The catalog's server had a problem (\(status)). Try again in a while."
        case .tooLarge:
            "This catalog's page is too large to read."
        case .notABook, .cancelled:
            "Something went wrong. Try again."
        }
    }

    // MARK: The list

    static let catalogsHeader = "Catalogs"
    static let booksHeader = "Books"
    static let notEncryptedMark = "· Not encrypted"
    static var noBooksYet: String { "No books on this \(LocalDevice.noun) yet" }
    static let noBooksHint = "Open a catalog to download one, or use + to choose EPUB files."

    static func removeTitle(_ name: String) -> String { "Remove “\(name)”?" }
    static var removeDetail: String {
        "Its sign-in is forgotten. Books you downloaded from it stay on this \(LocalDevice.noun)."
    }

    // MARK: Browsing

    static let notSupported = "Not supported"
    static var onThisDevice: String { "On this \(LocalDevice.noun)" }
    static let adding = "Adding…"
    static let emptyFeed = "Nothing here yet"
    static let noResults = "No results"
    /// What a page with no entries says: a search that found nothing is not
    /// a folder with nothing in it yet.
    static func empty(searched: Bool) -> String { searched ? noResults : emptyFeed }
    static let tryAgain = "Try Again"
    static let signInAgainTitle = "Sign in to this catalog"
    static let signInAgainDetail = "Its saved sign-in is missing or no longer works."
    static let signIn = "Sign In"

    /// A page that would not load: what happened, then what to make of it.
    static func browseFailure(_ error: OPDSError) -> (title: String, detail: String) {
        switch error {
        case .unreachable:
            ("Couldn't reach this catalog", "Check that this \(LocalDevice.noun) is online, then try again.")
        case .notACatalog:
            ("This page couldn't be read", "The catalog sent something that isn't a catalog page.")
        case .unsupportedSignIn:
            ("This catalog can't be signed in to", "It uses a kind of sign-in Issa Reader doesn't support.")
        case let .server(status):
            ("The catalog had a problem", "Its server answered with an error (\(status)). Try again in a while.")
        case .tooLarge:
            ("This page is too large", "The catalog sent more than Issa Reader will read as one page.")
        case .signInRequired, .notABook, .cancelled:
            ("Something went wrong", "Try again.")
        }
    }

    /// Why a book did not download, in the few words a row has room for.
    static func downloadFailure(_ error: OPDSError) -> String {
        switch error {
        case .unreachable: "Couldn't download"
        case .signInRequired, .unsupportedSignIn: "Sign-in needed"
        case .notABook, .notACatalog: "Not an EPUB file"
        case .tooLarge: "Too large"
        case .server: "Catalog error"
        case .cancelled: "Stopped"
        }
    }

    // MARK: Names

    /// The longest name a catalog is given.
    nonisolated static let nameLimit = 80

    /// The name a catalog is saved under: what the reader typed, on one line,
    /// or its host when they left the field empty.
    nonisolated static func tidied(name: String, fallback url: URL) -> String {
        let tidy = OPDSText.line(name, limit: nameLimit)
        return tidy.isEmpty ? (url.host(percentEncoded: false) ?? url.absoluteString) : tidy
    }

    /// `Dracula.epub`: the name a downloaded book's file is given, which the
    /// importer keeps as the name the reader knows it by. A title is the
    /// catalog's to write, so anything that means something in a path goes.
    nonisolated static func fileName(for title: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let words = title.components(separatedBy: unsafe).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // No leading dots: a file that hides itself, or names the folder above.
        let stem = String(words.drop { $0 == "." || $0 == " " }.prefix(80)).trimmingCharacters(in: .whitespaces)
        return (stem.isEmpty ? "Book" : stem) + ".epub"
    }
}

/// What the control at the trailing edge of a catalog's book shows.
///
/// One decision for the row and for the book's own page, so the two can never
/// disagree about whether a book is here.
public enum CatalogEntryControl: Equatable, Sendable {
    /// Offered only in a format, or on terms, this app does not take.
    case notSupported
    /// Can be downloaded; its size when the catalog states one.
    case download(size: Int64?)
    /// Arriving: a ring, determinate once the catalog has said how much.
    case downloading(fraction: Double?)
    /// Arrived, and being checked and added.
    case adding
    /// On this device, as this book.
    case onDevice(bookUUID: String)
    /// Did not arrive, and why. Tapping tries again.
    case failed(String)

    /// - Parameters:
    ///   - onDevice: the uuid of the book this entry is on this device as.
    ///   - download: the entry's download, under way or failed.
    public static func decide(
        entry: OPDSEntry, onDevice: String?, download: CatalogDownload?,
    ) -> CatalogEntryControl {
        // Here wins over everything: a second download of a book already on
        // the list would only be refused as a duplicate.
        if let onDevice { return .onDevice(bookUUID: onDevice) }
        if let download {
            switch download.stage {
            case let .downloading(fraction): return .downloading(fraction: fraction)
            case .adding: return .adding
            case let .failed(reason): return .failed(reason)
            }
        }
        guard let link = entry.download else { return .notSupported }
        return .download(size: link.size)
    }
}

/// The "Add a catalog" form's state, and everything the screen derives from
/// it: which button, what it says, whether it can be pressed, what the chip
/// and the lines under the fields read.
///
/// The view has no unit tests, and every one of these is a promise the design
/// makes: that a plain-HTTP sign-in is never behind the ordinary button, that
/// the button names the address, that nothing can be pressed before the
/// catalog has answered.
struct AddCatalogForm: Equatable {
    /// What typing the address has found so far.
    enum Finding: Equatable {
        /// Nothing typed, or nothing looked for yet.
        case nothing
        case checking
        case found(OPDSProbe)
        case failed(OPDSError)
    }

    enum Action: Equatable {
        /// "Add Catalog": no sign-in.
        case add
        /// "Sign in and Add Catalog": a sign-in, over HTTPS.
        case signIn
        /// The red-outlined button that names the address: a sign-in that
        /// would cross the network in the clear.
        case signInInTheClear(address: String)
    }

    var finding: Finding = .nothing
    var name = ""
    var username = ""
    var password = ""
    /// The host that asked for the sign-in, when it is not the one typed.
    var handedOnTo: String?
    /// The catalog found is on the list already.
    var isListed = false
    /// The button has been pressed and its work is not done.
    var isBusy = false
    /// What pressing the button came to, when it did not work.
    var submitFailure: String?

    var probe: OPDSProbe? {
        if case let .found(probe) = finding { return probe }
        return nil
    }

    var needsSignIn: Bool { probe?.signIn != nil }

    /// Found, and spoken to over plain HTTP.
    var isCleartext: Bool { probe?.url.scheme?.lowercased() == "http" }

    var action: Action {
        guard let probe, needsSignIn else { return .add }
        guard isCleartext, let origin = OPDSOrigin(probe.url) else { return .signIn }
        return .signInInTheClear(address: origin.address)
    }

    @MainActor var buttonTitle: String {
        switch action {
        case .add: CatalogCopy.addCatalog
        case .signIn: CatalogCopy.signInAndAdd
        case let .signInInTheClear(address): CatalogCopy.signInOver(address)
        }
    }

    /// The line under the button.
    @MainActor var caption: String {
        if case .signInInTheClear = action { return CatalogCopy.plainTextWarning }
        return CatalogCopy.nothingDownloaded
    }

    /// Nothing can be pressed until the catalog has answered, has a name,
    /// and, where it asks for a sign-in, a username.
    ///
    /// Not a password: some catalogs are signed in to with an address and
    /// nothing else, and a form that insisted on one could not add them.
    var canSubmit: Bool {
        guard probe != nil, !isBusy, !isListed else { return false }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !needsSignIn || !username.isEmpty
    }

    /// The chip's two lines, once a catalog has answered.
    @MainActor var chip: (title: String, detail: String)? {
        guard let probe else { return nil }
        if needsSignIn {
            return (CatalogCopy.asksToSignIn, handedOnTo.map(CatalogCopy.useCredentials) ?? CatalogCopy.useItsCredentials)
        }
        return (CatalogCopy.found(Self.suggestedName(for: probe)), CatalogCopy.noSignInNeeded)
    }

    /// The one line of trouble under the form, if there is any.
    @MainActor var problem: String? {
        if let submitFailure { return submitFailure }
        if isListed { return CatalogCopy.alreadyListed }
        if case let .failed(error) = finding { return CatalogCopy.failure(error) }
        return nil
    }

    /// What the Name field is filled with: the catalog's own title, or its
    /// host when it gave none (behind a sign-in it usually cannot).
    static func suggestedName(for probe: OPDSProbe) -> String {
        if let title = probe.title, !title.isEmpty { return String(title.prefix(CatalogCopy.nameLimit)) }
        return probe.url.host(percentEncoded: false) ?? probe.url.absoluteString
    }

    /// The host a sign-in is for, when the address typed did not name it: a
    /// redirect handed the question to somewhere else.
    static func handedOn(typed: String, found probe: OPDSProbe) -> String? {
        guard probe.signIn != nil, let landed = OPDSOrigin(probe.url) else { return nil }
        let asked = OPDSAddress.candidates(for: typed).compactMap { OPDSOrigin($0.url)?.host }
        return asked.contains(landed.host) ? nil : landed.host
    }
}

/// How a catalog's pages are strung into one list.
enum CatalogPaging {
    /// How close to the end of the list the reader gets before the next page
    /// is asked for.
    static let lookahead = 6
    /// The most rows one list holds, however many pages a catalog offers.
    static let maximumEntries = 20000

    /// Whether the row now appearing means the next page should be fetched.
    static func shouldLoadMore(appearing index: Int, count: Int, hasNext: Bool, isLoading: Bool) -> Bool {
        hasNext && !isLoading && count < maximumEntries && index >= count - lookahead
    }

    /// A page's entries added to the list, without the ones already on it: a
    /// catalog whose pages overlap must not list a book twice, and a list's
    /// rows are told apart by their ids.
    static func appending(_ page: [OPDSEntry], to listed: [OPDSEntry]) -> [OPDSEntry] {
        var seen = Set(listed.map(\.id))
        let fresh = page.filter { seen.insert($0.id).inserted }
        return Array((listed + fresh).prefix(maximumEntries))
    }

    /// The page after this one, unless it has been read already: a catalog
    /// whose last page names itself, or its first, as the next would
    /// otherwise be read round and round.
    static func next(_ url: URL?, visited: Set<URL>) -> URL? {
        guard let url, !visited.contains(url) else { return nil }
        return url
    }

    /// Entries in the runs their headings put them in: an OPDS 2.0 page laid
    /// out in groups, or one run with no heading for every other page.
    static func sections(_ entries: [OPDSEntry]) -> [(title: String?, entries: [OPDSEntry])] {
        var sections: [(title: String?, entries: [OPDSEntry])] = []
        for entry in entries {
            if let last = sections.indices.last, sections[last].title == entry.group {
                sections[last].entries.append(entry)
            } else {
                sections.append((entry.group, [entry]))
            }
        }
        return sections
    }
}
#endif
