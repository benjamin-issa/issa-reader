#if !os(tvOS)
import Foundation
import Observation

/// Where one window is in the local books' flow, on iPhone and iPad.
///
/// Per window, the way `MacBookSelection` is per window on the Mac: an iPad can
/// have two windows on this app, and opening a book in one must not cover the
/// other. Owned by `RootView`, which presents the reader above its phase switch
/// so a session expiring mid-read cannot take the book away, and handed to the
/// screens below through the environment.
@Observable
@MainActor
public final class LocalBooksRoute {
    /// A book to open, by uuid.
    public struct OpenBook: Identifiable, Hashable, Sendable {
        public let uuid: String
        public var id: String { uuid }
    }

    /// The book whose reader is presented over this window, if any.
    public var openBook: OpenBook?

    /// Whether this window shows the local list in place of the sign-in form
    /// while no server is connected.
    ///
    /// Remembered, so a reader with no server lands on their books on every
    /// launch rather than on a form they have no use for. Cleared by signing
    /// in (`RootView`), and at a launch that finds nothing here to show.
    public var showsListSignedOut: Bool {
        didSet { defaults.set(showsListSignedOut, forKey: Self.showsListKey) }
    }

    /// Whether this window is on "Add your books": the screen a reader with
    /// nothing here yet meets the first time they choose to do without
    /// Storyteller. For this run only. It is a step on the way to the list,
    /// never a place to open on.
    public private(set) var showsAddBooks = false

    /// Whether the reader has asked for the sign-in form for now: "Connect to
    /// a Storyteller server", or Back from "Add your books". For this run
    /// only, so a reader who looks at the form and leaves still opens on
    /// their books next time.
    public private(set) var isChoosingServer = false

    /// Whether there has ever been a book or a catalog here. Once there has,
    /// "Add your books" does not come back: the list, even empty, is where
    /// the button leads.
    public private(set) var hasAddedBefore: Bool {
        didSet { defaults.set(hasAddedBefore, forKey: Self.hasAddedKey) }
    }

    static let showsListKey = "issa.local.showsListSignedOut"
    static let hasAddedKey = "issa.local.hasAddedBefore"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsListSignedOut = defaults.bool(forKey: Self.showsListKey)
        hasAddedBefore = defaults.bool(forKey: Self.hasAddedKey)
    }

    public func open(_ uuid: String) { openBook = OpenBook(uuid: uuid) }

    /// Whether the list, rather than the sign-in form, is what a signed-out
    /// window shows now.
    public var showsList: Bool { showsListSignedOut && !isChoosingServer }

    // MARK: - What the reader asked for

    /// "Use Issa Reader without Storyteller", on the sign-in form and on the
    /// session-ended notice.
    ///
    /// With nothing here and nothing ever added, that is "Add your books".
    /// Otherwise it is the list.
    ///
    /// - Parameter hasAnything: whether the list has a book, a catalog, or a
    ///   file on its way in.
    public func useWithoutStoryteller(hasAnything: Bool) {
        isChoosingServer = false
        if hasAnything || hasAddedBefore {
            showsAddBooks = false
            showsListSignedOut = true
        } else {
            showsAddBooks = true
        }
    }

    /// "Connect to a Storyteller server", Back on "Add your books", and a
    /// sign-in the reader started: the form, for now.
    public func showSignIn() {
        showsAddBooks = false
        if showsListSignedOut { isChoosingServer = true }
    }

    /// What is here has changed: a file was chosen, a catalog was added, a
    /// book arrived or left.
    ///
    /// The first thing to appear takes the reader from "Add your books" to
    /// the list, where it shows. And the first book or catalog to exist
    /// settles that "Add your books" has done its job.
    ///
    /// - Parameters:
    ///   - hasAnything: a book, a catalog, or a file on its way in.
    ///   - hasBookOrCatalog: a book or a catalog that is really here: a file
    ///     still being checked may yet be refused.
    public func contentsChanged(hasAnything: Bool, hasBookOrCatalog: Bool) {
        if hasBookOrCatalog, !hasAddedBefore { hasAddedBefore = true }
        if showsAddBooks, hasAnything {
            showsAddBooks = false
            showsListSignedOut = true
        }
    }

    // MARK: - What the app found

    /// The library has loaded, at launch.
    ///
    /// The design's rule (5 Spec, §3): "With no server connected and at least
    /// one book here, the list is the app's root" — and 4a: "the app opens on
    /// the list (or sign-in, if the list is empty)". So a launch that finds the
    /// list empty opens on sign-in, whatever was remembered. Within a session
    /// the list stays, empty state and all, once the reader has removed the
    /// last book (2c).
    ///
    /// A catalog counts the way a book does (1.11.0, 3.5): "This is where the
    /// app opens whenever no server is connected, once the first catalog or
    /// book exists." So with something here and no server this install has
    /// ever connected to, the list is the root whatever was remembered; with
    /// a server remembered, what was remembered stands — a reader whose
    /// session has ended is shown that, not their other books.
    ///
    /// - Parameters:
    ///   - hasAnything: a book, a catalog, or a file on its way in.
    ///   - hasServer: a server address is remembered from an earlier connect.
    public func libraryLoaded(hasAnything: Bool, hasServer: Bool) {
        if !hasAnything {
            showsListSignedOut = false
        } else if !hasServer, !showsListSignedOut {
            showsListSignedOut = true
        }
    }

    /// The app's phase moved. Signed in, the list is a row in Settings from
    /// then on; signed out, the books are where the app opens if there are any
    /// (4a), and the sign-in form if there are none.
    public func phaseChanged(from old: AppModel.Phase, to new: AppModel.Phase, hasAnything: Bool) {
        switch new {
        case .ready:
            showsListSignedOut = false
            showsAddBooks = false
            isChoosingServer = false
        case .chooseServer where old == .ready:
            showsListSignedOut = hasAnything
            isChoosingServer = false
        default:
            break
        }
    }
}
#endif
