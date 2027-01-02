import CoreSpotlight
import IssaCore
import IssaUI
import SwiftUI
import UIKit

@main
@MainActor
struct IssaReaderApp: App {
    /// Only so that `AppServices.start()` runs when the *car* is what launched
    /// the app. There is no other reason for a delegate here.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    private let services = AppServices.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(services.app)
                .environment(services.settings)
                .environment(services.nowPlaying)
                .environment(services.ask)
                .environment(services.local)
                // Idempotent, and belt-and-braces: the delegate has normally
                // run by now, but a scene that somehow arrives first must not
                // find an unstarted app.
                .task { AppServices.shared.start() }
                // CarPlay's list is kept fresh by `AppServices`, not here: a
                // car-only launch never evaluates this body, so an `.onChange`
                // in it left the shelves empty for the whole drive.
                .tint(Palette.tangerine)
                .onOpenURL { services.app.open($0) }
                // A Spotlight result carries the book's uuid as its identifier,
                // which is the same handle a deep link uses.
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
                    else { return }
                    // A search result is browsing, not resuming.
                    services.app.requestBook(id, .details)
                }
                .onContinueUserActivity(BookActivity.type) { activity in
                    guard let id = activity.userInfo?[BookActivity.bookIDKey] as? String else { return }
                    // Handoff carries a reading position; it means carry on.
                    services.app.requestBook(id, .read)
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(LocalLibrary.self) private var local
    @Environment(\.scenePhase) private var scenePhase
    /// This window's place in the local books' flow; see `LocalBooksRoute`.
    @State private var localRoute = LocalBooksRoute()
    private let localRequests = LocalBookRequests.shared

    var body: some View {
        content
            // Here, at the window's root, where the size classes are still the
            // window's own; see `AdaptiveSignals`.
            .readsAdaptiveSignals()
        #if ISSA_UITEST_FIXTURE
            // Zero-sized and invisible; see `LayoutProbe`.
            .overlay(alignment: .topLeading) { LayoutProbe() }
            .overlay(alignment: .topLeading) { DuoProbes(scope: "app") }
            // What the last book link was decided to do; see `LinkDecisions`.
            .overlay(alignment: .topLeading) { LinkDecisionProbe() }
            // What the server was asked to change; see `ServerChanges`.
            .overlay(alignment: .topLeading) { ServerChangesProbe() }
        #endif
    }

    /// Whether this window's cover is open on a book no longer in the list.
    private var openBookIsGone: Bool {
        guard let open = localRoute.openBook else { return false }
        return local.book(open.uuid) == nil
    }

    /// A book or a catalog that is really here, as opposed to a file still
    /// being checked, which may yet be refused.
    private var hasBookOrCatalog: Bool {
        !local.books.isEmpty || !local.missingFiles.isEmpty || !local.catalogs.catalogs.isEmpty
    }

    private func takeLocalRequest() {
        guard local.isLoaded, let uuid = localRequests.pending, local.book(uuid) != nil,
              localRequests.take() == uuid else { return }
        localRoute.open(uuid)
    }

    @ViewBuilder
    private var content: some View {
        Group {
            // One sign-in screen for every signed-out phase, so the view a tap
            // started in is the one still on screen when that tap's task
            // finishes; see `RootScreen`.
            switch RootScreen.for(
                phase: app.phase, showsListSignedOut: localRoute.showsList,
                showsAddBooks: localRoute.showsAddBooks) {
            case .launching:
                // Deliberately no content — but painted in the app's own ground
                // so the launch image, this, and the library are one continuous
                // colour. A returning reader never sees the sign-in form flash
                // past on the way to their shelf.
                Palette.paper.ignoresSafeArea()
            case .signIn:
                SignInView()
            case .addBooks:
                // The first time a reader chooses to do without Storyteller,
                // with nothing here yet: the two ways to add a book. Its own
                // stack, for the catalog form it pushes.
                NavigationStack { AddBooksScreen() }
            case .localBooks:
                // A reader with no server who has used the link lands on their
                // books, on this launch and every later one, until they choose
                // to connect.
                NavigationStack { LocalBooksScreen(placement: .standalone) }
            case .library:
                LibraryTabs()
            }
        }
        .environment(localRoute)
        // An answer's notification tapped for a book from the reader's files:
        // its reader is this window's cover, not a screen in the library.
        // Taken, so of two iPad windows only one opens it, and only once the
        // books are loaded, so a cold launch from the banner finds it.
        .onChange(of: localRequests.pending, initial: true) { takeLocalRequest() }
        .onChange(of: local.isLoaded) { takeLocalRequest() }
        // Above the phase switch, so a session expiring mid-chapter swaps the
        // screen underneath the book rather than the book itself, and per
        // window, so an iPad's other window is left alone.
        .fullScreenCover(item: $localRoute.openBook) { open in
            if let book = local.book(open.uuid) {
                ReaderScreen(localBook: book)
                    .environment(localRoute)
            }
        }
        // A book removed while this window has it open — from the list in
        // another window — takes its reader with it. A full-screen cover has
        // no swipe to dismiss, and the reader that owned the close button went
        // with the book, so the window was left on a blank cover nothing could
        // close. As soon as it leaves the list, not when its undo runs out:
        // the cover's content is the list's book, and that is gone at once.
        .onChange(of: openBookIsGone) {
            if openBookIsGone { localRoute.openBook = nil }
        }
        // When the list is the root: the rule is `LocalBooksRoute`'s.
        .onChange(of: local.isLoaded, initial: true) { _, loaded in
            guard loaded else { return }
            localRoute.libraryLoaded(hasAnything: local.hasAnything, hasServer: !app.serverAddress.isEmpty)
            localRoute.contentsChanged(hasAnything: local.hasAnything, hasBookOrCatalog: hasBookOrCatalog)
        }
        .onChange(of: app.phase) { old, new in
            localRoute.phaseChanged(from: old, to: new, hasAnything: local.hasAnything)
        }
        // A file chosen or a catalog added on "Add your books" is on the
        // list, so the list is where this window goes; and the first book or
        // catalog to exist means that screen has done its job for good.
        .onChange(of: local.hasAnything) { _, hasAnything in
            localRoute.contentsChanged(hasAnything: hasAnything, hasBookOrCatalog: hasBookOrCatalog)
        }
        .onChange(of: hasBookOrCatalog) { _, has in
            localRoute.contentsChanged(hasAnything: local.hasAnything, hasBookOrCatalog: has)
        }
        // The session is restored by `AppServices.start()`, so that a car
        // connecting to a never-foregrounded app finds one.
        .task { await app.watchForExpiry() }
        // Here rather than in `LibraryTabs`, which has a scene-phase handler of
        // its own: that view exists only once the reader is signed in, and the
        // display assertion must be released on the way to the background from
        // any state the app can be in.
        //
        // The phase *asks*; it does not answer. `AppModel.isForeground` is one
        // flag for the process and this body runs once per scene — an iPad can
        // have two windows on this app — so writing `phase != .background`
        // straight into it let one window going away release the hold the other
        // window's read-along was still relying on. See `SceneForeground`,
        // which also explains why `.inactive` counts as foreground.
        .onChange(of: scenePhase, initial: true) { _, phase in
            app.setForeground(SceneForeground.isAnyForeground(asking: phase))
            // Signed in, `LibraryTabs` flushes on its own way out. Signed out,
            // a book from the reader's files can still be open — and its last
            // page turn is still two seconds of debounce from being kept.
            // And an answer about it may still be on its way.
            guard app.phase != .ready else { return }
            if phase == .background {
                SuspendFlush.run(app)
                AppServices.shared.ask.appDidEnterBackground()
            } else if phase == .active {
                AppServices.shared.ask.appDidBecomeActive()
            }
        }
    }
}

/// Saves the open books and sends the backlog while the app is suspended.
///
/// Inside a background task, because the point is the network call: without
/// one the system suspends the process the moment the frame is committed and
/// the POST never leaves. The expiration handler must end the assertion, or
/// iOS kills the app for holding it too long.
@MainActor
enum SuspendFlush {
    static func run(_ app: AppModel) {
        // A box, not a captured `var`. The expiration handler and the Task both
        // closed over one boxed local and are not mutually exclusive: on a slow
        // network iOS ran the handler at ~30s, it ended the real assertion and
        // zeroed the identifier, and the Task then called endBackgroundTask on
        // `.invalid`. In the reverse race the handler ended `.invalid` and the
        // real assertion was never ended, which is what iOS kills the app for —
        // the outcome the comment above says this exists to prevent.
        let assertion = BackgroundAssertion()
        assertion.begin(name: "issa.flushPosition")

        Task {
            // Not gated on the assertion. `beginBackgroundTask` returns
            // `.invalid` when background execution is unavailable — Background
            // App Refresh off, Low Power Mode — and returning there skipped
            // `flushOpenReaders()` altogether, including the on-device
            // `saveProgress()` for every open reader. The network half is what
            // needs the assertion; the local save needs nothing and is the part
            // that must not be lost.
            await app.flushOpenReaders()
            assertion.end()
        }
    }
}

/// Library, Reading and Settings.
///
/// Two homes with two jobs: the Library is for looking around, the Reading tab
/// is for getting back to your book. There was once a Listening tab over the
/// same catalogue minus the text-only books, which testers read as two
/// libraries rather than one filtered view; its job is a shelf chip now.
/// (`ListeningView` stays — the macOS sidebar and tvOS still use it.)
struct LibraryTabs: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    /// The window's local reader cover, which a server book's deep link has
    /// to take down to be seen.
    @Environment(LocalBooksRoute.self) private var localRoute: LocalBooksRoute?
    /// This window's "Show in Library" requests, and no other window's.
    @State private var navigator = LibraryNavigator()
    @State private var libraryPath = NavigationPath()
    @State private var readingPath = NavigationPath()
    /// Opens on Reading: the tab is where you left off, and a launch is
    /// almost always to carry on. Library stays first in the bar.
    @State private var selectedTab = Destination.reading
    @State private var showsPlayer = false
    /// Where this window is in the link it is handling; see `BookLinkFlow`.
    @State private var flow = BookLinkFlow()
    /// Which window this is, for the request it claims.
    @State private var windowID = UUID()
    /// Bumped to rebuild the Library tab's stack from its root. Emptying the
    /// path is not enough: most screens are pushed by
    /// `NavigationLink(destination:)` and never appear in it.
    @State private var libraryStackGeneration = 0
    /// The book beside the shelf on iPhone Duo's inner display; see
    /// `LibrarySplit`.
    @State private var splitSelection = SplitBookSelection()

    /// No Playing tab. There used to be one, and the mini player was removed
    /// while it was showing so the same transport was not on screen twice —
    /// but `.tabViewBottomAccessory` is what shapes the bar, so an accessory
    /// that came and went with the selected tab made the tab bar resize on
    /// every switch. Apple's answer to the duplication is not a conditional
    /// accessory; it is not having a full-player tab. The mini bar expands
    /// into a sheet, as it does in Music. The objection was to a tab that
    /// shaped the accessory, not to a third tab: Reading shapes nothing.
    // Named `Destination` rather than `Tab`, which is now SwiftUI's own
    // type in this scope.
    enum Destination: Hashable { case library, reading, settings }

    /// What this window sees of the request, for `BookLinkFlow`.
    ///
    /// A window takes the request if none has yet (a background one only when
    /// no window is in the foreground), and then the others leave it alone: the pending request and the reader on
    /// screen are the app's, so every window of an iPad app is woken by them,
    /// and only one may close its sheets and push the page.
    private func linkSituation() -> BookLinkFlow.Situation {
        let pending = app.pendingBook
        let owner = pending.map { app.claimBookLink($0, for: windowID) }
        return BookLinkFlow.Situation(
            pending: pending,
            libraryHasBook: pending.map { request in app.books.contains { $0.uuid == request.uuid } } ?? false,
            visibleReader: app.visibleReaderUUID,
            isOwner: owner ?? false,
            mayHaveSheet: app.playback != nil)
    }

    /// Decides what the link does now; see `BookLinkFlow` for the stages.
    ///
    /// Not for the reader already on screen for the same book: tearing down
    /// the stack then pushed a *different* `Book` value (a book being read has
    /// a moving `position`), rebuilt the page and dismissed the reader
    /// mid-session, so such a link is dropped. A reader for another book is
    /// closed first: it is a cover owned by the page it was opened from (or by
    /// the player sheet), which a path reset does not take down. Each owner
    /// closes its cover on `requestCoversClosed`, the reader's disappearance
    /// saves its position and releases `visibleReaderUUID`, and the change of
    /// that comes back here, after a beat for the dismissal, since UIKit
    /// refuses a presentation made while one is ending. The request is dropped
    /// rather than consumed for the same book: consuming arms the one-shot
    /// reader request, which then reopened the reader the next time that
    /// book's screen appeared.
    private func openPendingBook() {
        apply(flow.evaluate(linkSituation()))
    }

    private func apply(_ step: BookLinkFlow.Step) {
        guard let request = app.pendingBook else { return }
        switch step {
        case .nothing:
            return
        case .discard:
            logRouting("leave", request)
            app.discardPendingBook()
        case let .closeCovers(reader, token):
            logRouting("close first", request)
            app.requestCoversClosed(reader: reader)
            closeOwnCovers()
            // A reader that never reports itself gone is asked again once,
            // and then the request is dropped: pushing the page under it was
            // the fault this replaces.
            Task {
                try? await Task.sleep(for: .seconds(2))
                apply(flow.closeTimedOut(token: token, linkSituation()))
            }
        case let .closeSheetsThenSettle(token):
            logRouting("close sheets", request)
            app.requestCoversClosed(reader: nil)
            closeOwnCovers()
            armSettle(token)
        case let .settle(token):
            logRouting("route after close", request)
            armSettle(token)
        case .route:
            logRouting("route", request)
            routePendingBook()
        case .giveUp:
            logRouting("gave up: the reader would not close", request)
            app.discardPendingBook()
        }
    }

    /// The beat a cover's dismissal needs before the page is pushed.
    private func armSettle(_ token: Int) {
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            apply(flow.settleElapsed(token: token, linkSituation()))
        }
    }

    private func closeOwnCovers() {
        showsPlayer = false
        if localRoute?.openBook != nil { localRoute?.openBook = nil }
    }

    /// One line in the diagnostics log for each decision, so a report of a link
    /// that did not open its book can be read back. Ids only, never a title.
    private func logRouting(_ action: String, _ request: AppModel.PendingBook) {
        #if ISSA_UITEST_FIXTURE
        LinkDecisions.shared.record(action, book: request.uuid)
        #endif
        IssaLog.info("book link", [
            "action": action,
            "book": request.uuid,
            "destination": "\(request.destination)",
            "readerVisible": app.visibleReaderUUID ?? "none",
            "scenePhase": "\(scenePhase)",
        ])
    }

    /// Spends the request: pushes the page, which opens its reader as it
    /// appears when the request was to read.
    private func routePendingBook() {
        guard let pending = app.consumePendingBook() else { return }
        // The expanded player is a sheet now, not a tab, so switching tabs no
        // longer moves it out of the way. Left up, it sat over the navigation
        // below while the one-shot reader request was spent behind it — and
        // the reader's own cover cannot present while it is showing.
        showsPlayer = false
        // So is a book from the reader's files, open in this window's cover
        // above the whole tab view: the request was consumed and the server
        // book pushed underneath it, where nothing could be seen and its own
        // reader could not present. The local book's page turns are saved as
        // its reader closes, as they are for Back.
        if localRoute?.openBook != nil { localRoute?.openBook = nil }
        // Presented on whichever book stack is showing. The Reading tab's own
        // Continue card takes this route, and a Continue that flipped the app
        // to the Library tab would be answering a question nobody asked; a
        // widget or Handoff arriving while Settings is up lands on Library; a
        // cold launch runs this with Reading selected, so it lands there.
        if selectedTab == .settings { selectedTab = .library }
        // Pushed either way, so Back from the reader lands on the book and then
        // the tab it came from. `consumePendingBook` has already recorded
        // whether the book's own screen should go straight through to the
        // reader.
        switch selectedTab {
        case .reading:
            readingPath = NavigationPath()
            readingPath.append(pending.book)
        case .library, .settings:
            splitSelection.show(pending.book, in: &libraryPath)
        }
    }

    /// The Library tab with nothing pushed on it.
    private func showLibraryRoot() {
        selectedTab = .library
        libraryPath = NavigationPath()
        libraryStackGeneration &+= 1
    }

    /// What the Reading tab does when it points at the Library: the flat grid
    /// on a shelf for a "See all", the library's landing for "Go to Library"
    /// (`LibraryModeSwitch.fromReading`) — from the tab's root either way, so
    /// a page pushed there earlier or a search left in its field does not
    /// stand in front of what was asked for.
    private func showLibrary(_ shelf: LibraryArrangement.Shelf?) {
        app.showLibrary(fromReading: shelf)
        showLibraryRoot()
    }

    /// The modern `Tab` builder rather than `.tabItem` + `.tag`: the legacy
    /// pair goes through `UITabBarItem` compatibility instead of `UITab`, and
    /// this bar's metrics are the whole point of the change.
    private var tabs: some View {
        TabView(selection: $selectedTab) {
            Tab("Library", systemImage: "books.vertical", value: Destination.library) {
                LibrarySplit(selection: splitSelection, path: $libraryPath) {
                    NavigationStack(path: $libraryPath) {
                        LibraryView()
                            .navigationTitle("Library")
                            .onAppear { splitSelection.shelfAppeared() }
                            .onDisappear { splitSelection.shelfDisappeared() }
                            .navigationDestination(for: Book.self) { book in
                                BookDetailView(book: book)
                                    .id(book.uuid)
                                    .onAppear { splitSelection.pageAppeared(book) }
                                    .onDisappear { splitSelection.pageDisappeared(book) }
                            }
                    }
                    .id(libraryStackGeneration)
                    .background(AccessoryBandReservation(height: reservedBand))
                    // Per tab, on the stack: a book's menu can remove a download
                    // from any screen in it, and the undo has to be where the
                    // reader is. See `downloadRemovalToast`.
                    .downloadRemovalToast()
                }
            }

            Tab("Reading", systemImage: "bookmark", value: Destination.reading) {
                NavigationStack(path: $readingPath) {
                    ReadingView(showLibrary: showLibrary)
                        .navigationTitle("Reading")
                        .navigationDestination(for: Book.self) { book in
                            // Keyed on the book: a link for another book
                            // replaces a one-page path with another one-page
                            // path, which SwiftUI reads as the same page with
                            // a new value, so the page's `.task` never ran
                            // for the new book and its reader request was
                            // never taken. The same book again keeps its page,
                            // which takes the request as it is made.
                            BookDetailView(book: book).id(book.uuid)
                        }
                }
                .background(AccessoryBandReservation(height: reservedBand))
                .downloadRemovalToast()
            }

            Tab("Settings", systemImage: "gearshape", value: Destination.settings) {
                NavigationStack {
                    SettingsView().navigationTitle("Settings")
                }
                .background(AccessoryBandReservation(height: reservedBand))
                .downloadRemovalToast()
            }
        }
    }

    /// The tab bar's accessory slot, which is what iOS 26 provides for exactly
    /// this. As a `.safeAreaInset` the mini player was drawn over the floating
    /// tab bar rather than above it, so starting an audiobook hid Library and
    /// Settings entirely.
    ///
    /// It has to be gated on there being something to show. The slot is placed
    /// whether or not its content draws anything, so a `MiniPlayer` that
    /// returned nothing still got a glass capsule at its minimum height, plus
    /// the bottom safe area it reserves — an empty second bar above the tab bar
    /// on every screen, with the library scrolling behind it.
    ///
    /// `isEnabled:` arrived in iOS 26.1 and the deployment target is 26.0, so
    /// the older path applies the modifier conditionally instead. `#available`
    /// is fixed for the life of the process, so the branch it picks never
    /// changes and the 26.1 path never churns view identity; only the fallback
    /// can, and losing the library's scroll position when playback starts is
    /// still better than a bar that is always there and always empty.
    ///
    /// Gated on playback and on nothing else. It briefly also excluded the
    /// Playing tab, which made the accessory — and therefore the bar's whole
    /// shape — a function of the selection, so the tab bar resized on every
    /// switch and the 26.0 branch churned the `TabView`'s identity with it.
    private var showsMiniPlayer: Bool {
        app.playback != nil
    }

    /// The height the accessory adds to the content's bottom safe area on an
    /// iPhone: 139pt with the mini player up against 83pt without, measured
    /// on the iPhone 17 Pro simulator, and the same at the largest
    /// accessibility text size — the bar does not scale with type.
    ///
    /// Reserved while nothing plays, so that starting a book does not shove
    /// every scroll view's bottom edge up by a bar's height and stopping one
    /// does not drop it back. The accessory itself stays gated: the slot
    /// cannot be kept without its glass capsule, so the space is held from the
    /// content's side instead, and the padding here and the accessory below
    /// both follow `playback` in the same update. The idle band is empty
    /// paper, which is the design's chosen trade.
    ///
    /// Phones only. iPad puts its tab bar at the top and floats the accessory
    /// elsewhere, and no iPad simulator was to hand to measure it; there the
    /// content keeps moving with the bar, as it always has.
    private static let accessoryBand: CGFloat = 56

    /// The scheme the app is actually drawing in, read outside the accessory
    /// so it can be handed back to the content inside it.
    @Environment(\.colorScheme) private var colorScheme

    private var reservedBand: CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .phone, !showsMiniPlayer else { return 0 }
        return Self.accessoryBand
    }

    @ViewBuilder
    private var shell: some View {
        if #available(iOS 26.1, *) {
            tabs.tabViewBottomAccessory(isEnabled: showsMiniPlayer) { miniPlayer }
        } else if showsMiniPlayer {
            tabs.tabViewBottomAccessory { miniPlayer }
        } else {
            tabs
        }
    }

    /// Saves the open book and sends the backlog while being suspended.
    ///
    /// Inside a background task, because the point is the network call: without
    /// one the system suspends the process the moment the frame is committed
    /// and the POST never leaves. The expiration handler must end the
    /// assertion, or iOS kills the app for holding it too long.
    private func flushOnSuspend() {
        SuspendFlush.run(app)
    }

    private var miniPlayer: some View {
        MiniPlayer { showsPlayer = true }
            // The palette's colours are trait-adaptive, and inside the tab
            // bar's glass accessory they were resolving against a dark trait
            // while the capsule itself rendered light — so on the Library tab
            // the title came out cream on near-white and all but vanished,
            // while the chapter line under it, a mid-grey either way, stayed
            // legible. Pinning the scheme to the one the rest of the app is
            // drawing in makes the bar read correctly whatever the container
            // decides about its own material.
            .environment(\.colorScheme, colorScheme)
    }

    var body: some View {
        shell
        // Presented from the shell rather than from the accessory: the mini bar
        // is unmounted the moment playback stops, and a sheet owned by it would
        // be torn down mid-gesture.
        .sheet(isPresented: $showsPlayer) { NowPlayingSheet() }
        .onChange(of: app.playback == nil) { _, stopped in
            // Nothing to expand into once the book has stopped.
            if stopped { showsPlayer = false }
        }
        // A link can arrive before the library has loaded, so this waits for
        // the book to exist rather than dropping the request on the floor.
        .onChange(of: app.pendingBook) { openPendingBook() }
        .onChange(of: app.books) { openPendingBook() }
        // A reader closed for a link has left: the page can be pushed.
        .onChange(of: app.visibleReaderUUID) { if app.pendingBook != nil { openPendingBook() } }
        // A window that held a request and closed gives it to the others.
        .onChange(of: app.bookLinkOwner?.window) { openPendingBook() }
        .onChange(of: scenePhase, initial: true) {
            app.window(windowID, isInForeground: scenePhase != .background)
        }
        .onDisappear { app.releaseBookLinks(of: windowID) }
        // "Show in Library" on a tag or author page: the Library tab, at its
        // root, where the page has already set the filter or the search.
        // This window's, from its own environment: one navigator for the
        // process reset every iPad window to its library root and sent the
        // author search to whichever window's library appeared first.
        .onChange(of: navigator.showRequests) { showLibraryRoot() }
        .environment(navigator)
        // Indexed off the main path: a large library should not delay the
        // first frame to make itself searchable. Keyed on the same version the
        // index compares, not on the count: a title corrected on the server,
        // or one book swapped for another, keeps the count and left Spotlight
        // naming the old library until the next launch.
        .task(id: SpotlightIndex.version(of: app.books)) { await SpotlightIndex.index(app.books) }
        .task {
            // An intent runs outside the scene and cannot navigate, so it
            // leaves the book in an inbox. Collected here, as the library
            // appears — a cold launch from Siri writes it before this view
            // exists — and below, whenever it is written while it does.
            AppIntentInbox.shared.deliver(to: app)
            openPendingBook()
        }
        .onChange(of: AppIntentInbox.shared.bookID) { AppIntentInbox.shared.deliver(to: app) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                flushOnSuspend()
                // Holds the app awake long enough to finish an answer the
                // reader has been promised a notification about.
                AppServices.shared.ask.appDidEnterBackground()
                return
            }
            guard phase == .active else { return }
            AppServices.shared.ask.appDidBecomeActive()
            // A download can finish while the app is in the background, and the
            // finish hook only fires in-process.
            app.refreshDownloadedSet()
            AppIntentInbox.shared.deliver(to: app)
        }
    }
}

/// Holds the mini player's band open in UIKit's safe area.
///
/// SwiftUI's `safeAreaPadding` and `safeAreaInset` on the tab's content draw
/// their band and change nothing: the tab's whole hierarchy is hosted by one
/// UIKit controller (`TabHostingController`, a child of the tab bar
/// controller — there is no `UINavigationController` under a `NavigationStack`
/// on iOS 26), and its scroll views take their insets from UIKit's safe area,
/// which is also where the accessory subtracts its own height. So the
/// reservation goes in the same place — `additionalSafeAreaInsets` on that
/// hosting controller, which every screen in the stack inherits, including a
/// detail screen reached from a rail rather than the path. Sits in each stack's
/// root as a background: a zero-size child controller that sets the inset on
/// its parent, and clears it when the band closes because the accessory has
/// opened.
///
/// The change is animated to the accessory's own duration, so the band handing
/// over to the bar reads as one movement rather than a drop and a rise.
private struct AccessoryBandReservation: UIViewControllerRepresentable {
    let height: CGFloat

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.height = height
        controller.apply(animated: true)
    }

    final class Controller: UIViewController {
        var height: CGFloat = 0
        private var applied: CGFloat?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply(animated: false)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply(animated: false)
        }

        func apply(animated: Bool) {
            guard let host = parent, applied != height else { return }
            applied = height
            let change = { host.additionalSafeAreaInsets.bottom = self.height }
            if animated, let container = host.view {
                UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut]) {
                    change()
                    container.layoutIfNeeded()
                }
            } else {
                change()
            }
        }
    }
}
