import IssaCore
import IssaPlayback
import IssaUI
import SwiftUI

@main
@MainActor
struct IssaReaderMacApp: App {
    /// Not optional, and not only about quitting: this is the one object the
    /// process itself calls, and `applicationDidFinishLaunching` is where the
    /// app is started. See `TerminationDelegate`.
    @NSApplicationDelegateAdaptor(TerminationDelegate.self) private var termination

    /// The models, owned above every scene rather than by the `App` struct.
    ///
    /// As `@State` here they existed for the life of the process too, so this
    /// is not about lifetime — it is about who *starts* them. The wiring that
    /// went with those `@State`s lived in the library window's `.task`, and a
    /// relaunch that restores only reader windows never runs it. `MacAppServices`
    /// has the full account.
    private let services = MacAppServices.shared

    var body: some Scene {
        // An id, so a menu in a window without a library — Settings' "Show in
        // Library" — can open one (`ShowInLibrary`).
        WindowGroup(id: ShowInLibrary.libraryWindowID) {
            MacRootView()
                .environment(services.app)
                .environment(services.settings)
                .environment(services.nowPlaying)
                .environment(services.ask)
                .environment(services.local)
                // Idempotent, and belt-and-braces: the delegate has normally
                // run by now, but a scene that somehow arrives first must not
                // find an unstarted app.
                .task { MacAppServices.shared.start() }
                .tint(Palette.tangerine)
                .frame(minWidth: 900, minHeight: 560)
        }
        .commands {
            // The File menu's one decision is `MacFileMenu`'s, read by the
            // item itself — and remembered across launches, because macOS
            // adds no menu to the bar after it is built. See that type.
            IssaCommands(
                app: services.app, settings: services.settings,
                nowPlaying: services.nowPlaying, local: services.local,
                fileMenu: services.fileMenu)
        }

        // A book opens in its own window, which is what a Mac reader should do:
        // several books can be open at once, each with its own size, position
        // and full-screen state, and closing one does not disturb the library.
        // `id:`, not a title: `openWindow(id: "Reader", value:)` resolves by
        // scene identifier, and the title-taking initialiser leaves the group
        // unidentified — so every route into a book matched nothing and no
        // reader window ever opened.
        WindowGroup(id: "Reader", for: String.self) { $bookID in
            ReaderWindow(bookID: bookID)
                .environment(services.app)
                .environment(services.settings)
                .environment(services.nowPlaying)
                .environment(services.ask)
                .environment(services.local)
                // No `.task` of its own. It used to repeat the Now Playing
                // wiring, which is the app's and is done once in
                // `MacAppServices.start()` — `NowPlayingController.configure`
                // documents what a scene calling it per window cost.
                .tint(Palette.tangerine)
                .frame(minWidth: 520, minHeight: 640)
        }
        .defaultSize(width: 760, height: 900)

        // The books the reader added from their own files, in a window of
        // their own, reached from the sign-in screen's "Use Issa Reader
        // without Storyteller", Settings › Advanced and File › Add Book….
        // Kept out of the Window menu, as it has been since it was a quiet
        // link: a reader who never looks never sees it.
        Window("Books on This Mac", id: "LocalBooks") {
            // In a stack since 1.11.0: a catalog's pages are pushed over the
            // list, with the toolbar's own way back.
            NavigationStack { LocalBooksScreen(placement: .window) }
                .environment(services.app)
                .environment(services.settings)
                .environment(services.nowPlaying)
                .environment(services.ask)
                .environment(services.local)
                .tint(Palette.tangerine)
                .frame(minWidth: 480, minHeight: 420)
        }
        .defaultSize(width: 720, height: 640)
        .commandsRemoved()

        // A book from the reader's files, in its own window like any other,
        // restorable by uuid.
        WindowGroup(id: "LocalReader", for: String.self) { $bookID in
            LocalReaderWindow(bookID: bookID)
                .environment(services.app)
                .environment(services.settings)
                .environment(services.nowPlaying)
                .environment(services.ask)
                .environment(services.local)
                .tint(Palette.tangerine)
                .frame(minWidth: 520, minHeight: 640)
        }
        .defaultSize(width: 760, height: 900)

        // Now Playing, as a panel that floats over the reading windows.
        //
        // A window rather than a sheet: playback belongs to the app, not to one
        // book's window, and a reader with three books open should not have to
        // remember which of them the player came out of. `.restorationBehavior`
        // is off so a relaunch does not restore an empty one.
        UtilityWindow("Now Playing", id: "NowPlaying") {
            NowPlayingPanel()
                .environment(services.local)
                .environment(services.app)
                .environment(services.settings)
                .environment(services.nowPlaying)
                .tint(Palette.tangerine)
                // 640, not 560: the volume row is another 60 points under the
                // transport, and the panel is `.contentSize`-resizable — so
                // without the extra height the cover would be squeezed to make
                // room rather than the window growing.
                .frame(width: 320, height: 640)
        }
        .defaultSize(width: 320, height: 640)
        .windowResizability(.contentSize)
        .defaultPosition(.topTrailing)
        .restorationBehavior(.disabled)

        // ⌘, — the one place a Mac user looks for preferences.
        Settings {
            MacSettingsView()
                .environment(services.local)
                .environment(services.app)
                .environment(services.settings)
                .environment(services.nowPlaying)
                .environment(services.ask)
                .tint(Palette.tangerine)
                // Wide enough for a column of names beside a column of
                // controls (1.10.0's two-column panes, `SettingsList`); tall
                // panes scroll inside it.
                .frame(width: 660, height: 560)
        }
    }
}

/// The menu bar.
///
/// Everything the app can do that a Mac user would look for in a menu, with the
/// shortcuts they would guess. Reading commands post notifications rather than
/// reaching into a reader window: several books can be open at once, and only
/// the frontmost one should answer.
struct IssaCommands: Commands {
    let app: AppModel
    let settings: PlaybackSettings
    let nowPlaying: NowPlayingController
    let local: LocalLibrary
    /// Whether File offers Add Book…, read by `FileMenuAddBook` rather than by
    /// this body: nothing here reads the library itself, and only the one
    /// item is rebuilt when the answer turns.
    let fileMenu: MacFileMenu

    var body: some Commands {
        // Nothing here creates documents, so an enabled New menu would be a
        // lie. Add Book… takes its place once the books from Files have been
        // looked at — never for a server reader who has not.
        CommandGroup(replacing: .newItem) {
            FileMenuAddBook(fileMenu: fileMenu, local: local)
        }

        CommandGroup(after: .toolbar) {
            Button("Refresh Library") { Task { await app.refreshLibrary() } }
                .keyboardShortcut("r", modifiers: .command)
        }

        CommandMenu("Read") {
            Button("Find in Book…") { ReaderCommand.find.post() }
                .keyboardShortcut("f", modifiers: .command)
            Button("Table of Contents") { ReaderCommand.contents.post() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Marks") { ReaderCommand.marks.post() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            // Safari's key for its own.
            Button("Sync History") { ReaderCommand.history.post() }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(!settings.keepsHistory)
            // ⇧⌘A, not ⌘A, which is Select All in every text field on the page.
            Button("Ask About This Book…") { ReaderCommand.ask.post() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Ask by Voice…") { ReaderCommand.askByVoice.post() }
                .keyboardShortcut("a", modifiers: [.command, .shift, .option])
            Divider()
            Button("Add Bookmark") { ReaderCommand.bookmark.post() }
                .keyboardShortcut("d", modifiers: .command)
            Button("Text Options…") { ReaderCommand.typography.post() }
                // Not ⌘T, which is the system's Fonts panel, and not ⇧⌘T,
                // which is Contents two items up.
                .keyboardShortcut("t", modifiers: [.command, .option])
            Divider()
            Button("Next Page") { ReaderCommand.nextPage.post() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Previous Page") { ReaderCommand.previousPage.post() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
        }

        CommandMenu("Playback") {
            // No key equivalent. This carried a bare Space, and AppKit matches
            // menu key equivalents before a key reaches the first responder —
            // so with a book loaded, every space typed into Find or the
            // server field toggled playback instead. The reader page handles
            // Space itself while it has the keyboard, which is the right
            // scope for it.
            PlayPauseCommand(nowPlaying: nowPlaying, settings: settings)

            Button("Skip Forward") {
                perform(.skipForward)
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
            .disabled(nowPlaying.coordinator == nil)

            Button("Skip Back") {
                perform(.skipBackward)
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
            .disabled(nowPlaying.coordinator == nil)

            StopNarrationCommand()
            ReadAlongCommand()

            Divider()
            // Posted, not opened here: `openWindow` reads from the environment,
            // and a `Commands` body has none — the action resolves to a no-op
            // and the menu item silently does nothing. The library window and
            // every reader window listen for this and open the panel, which is
            // also what makes it work with no reader open at all. It used to
            // reach only an active reader scene, so with the library frontmost
            // — where a reader would most want it — this did nothing.
            Button("Show Player") { ReaderCommand.player.post() }
                .keyboardShortcut("p", modifiers: [.command, .option])

            Divider()
            Button("Faster") {
                settings.playbackRate = PlaybackRate.clamped(settings.playbackRate + PlaybackRate.step)
                nowPlaying.coordinator?.player.rate = Float(settings.playbackRate)
            }
            .keyboardShortcut("]", modifiers: .command)
            Button("Slower") {
                settings.playbackRate = PlaybackRate.clamped(settings.playbackRate - PlaybackRate.step)
                nowPlaying.coordinator?.player.rate = Float(settings.playbackRate)
            }
            .keyboardShortcut("[", modifiers: .command)

            Divider()
            // Posted rather than acted on here, unlike the rate above it: the
            // rate is one setting for the whole app, but a level belongs to a
            // book, and the menu has no idea which book the reader means. The
            // key window does — and only one window is ever key.
            Button("Louder for This Book") { ReaderCommand.volumeUp.post() }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Quieter for This Book") { ReaderCommand.volumeDown.post() }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
        }
    }

    private func perform(_ action: PlaybackAction) {
        guard let coordinator = nowPlaying.coordinator else { return }
        Task {
            await coordinator.perform(action, using: settings.commandMap)
            nowPlaying.publish()
        }
    }
}

/// File's Add Book…, when `MacFileMenu` offers it.
///
/// A view, so the answer is observed by the one item it governs. The File menu
/// itself has to exist when the bar is built for this to show — which is why
/// `MacFileMenu` remembers a yes.
struct FileMenuAddBook: View {
    let fileMenu: MacFileMenu
    let local: LocalLibrary

    var body: some View {
        if fileMenu.offersAddBook {
            AddBookCommand(local: local)
        }
    }
}

/// Playback › Play or Pause.
///
/// The player when there is one. Before narration has been started there is
/// none, and the item was disabled over a narrated book's window (F10): now
/// the reader in front is asked to start its narration, as the page's own
/// play button would. A view, so what it reads is observed here and not by
/// the whole menu bar.
struct PlayPauseCommand: View {
    let nowPlaying: NowPlayingController
    let settings: PlaybackSettings
    private let keyReader = KeyReaderNarration.shared

    var body: some View {
        Button(nowPlaying.coordinator?.player.isPlaying == true ? "Pause" : "Play") {
            if let coordinator = nowPlaying.coordinator {
                Task {
                    await coordinator.perform(.playPause, using: settings.commandMap)
                    nowPlaying.publish()
                }
            } else {
                ReaderCommand.playPause.post()
            }
        }
        .disabled(!KeyReaderNarration.playEnabled(
            hasCoordinator: nowPlaying.coordinator != nil,
            narratedReaderIsKey: keyReader.narratedReaderIsKey))
    }
}

/// Playback › Stop Narration: clears the highlight the voice left on the book
/// in front, so the next Play starts on its page.
///
/// A view for the same reason `PlayPauseCommand` is one: it has to observe
/// which reader window is key. Enabled only while that window's book has a
/// mark — with none lit there is nothing for it to clear.
struct StopNarrationCommand: View {
    private let keyReader = KeyReaderNarration.shared

    var body: some View {
        Button("Stop Narration") { ReaderCommand.stopNarration.post() }
            .disabled(!keyReader.keyReaderHasMarker)
    }
}

/// Playback › Download Read-Along, Cancel Download or Switch to Read-Along:
/// what the book in front offers about its read-along while its ebook is
/// open, in the toolbar item's place for a reader at the keyboard.
///
/// A view for the reason `StopNarrationCommand` is one: its words and whether
/// it is enabled follow the reader window that is key. Greyed out, under its
/// first name, when that window has nothing to offer.
struct ReadAlongCommand: View {
    private let keyReader = KeyReaderReadAlong.shared

    var body: some View {
        Button(keyReader.title ?? KeyReaderReadAlong.idleTitle) { ReaderCommand.readAlong.post() }
            .disabled(keyReader.title == nil)
    }
}

/// File › Add Book…: brings up Books on This Mac and asks it for the picker.
///
/// A view, so it has an environment to open a window from — which a
/// `Commands` body does not — and it opens the window itself. It used to only
/// set the library's flag, which only the library window and the list window
/// listened for: with neither open ⌘O did nothing, and the flag left behind
/// popped the picker unasked the next time the list was opened.
struct AddBookCommand: View {
    let local: LocalLibrary
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Add Book…") {
            local.requestAdd()
            openWindow(id: "LocalBooks")
        }
        .keyboardShortcut("o", modifiers: .command)
    }
}

/// Opens a book from the reader's files that a tapped answer left waiting
/// (`LocalBookRequests`), from whichever Mac window takes it first.
struct TakesLocalBookRequests: ViewModifier {
    @Environment(LocalLibrary.self) private var local
    @Environment(\.openWindow) private var openWindow
    private let requests = LocalBookRequests.shared

    func body(content: Content) -> some View {
        content
            .onChange(of: requests.pending, initial: true) { take() }
            .onChange(of: local.isLoaded) { take() }
    }

    private func take() {
        guard local.isLoaded, let uuid = requests.pending, local.book(uuid) != nil,
              requests.take() == uuid else { return }
        openWindow(id: "LocalReader", value: uuid)
    }
}

extension View {
    /// Any Mac window can open a local book's own window, so each takes the
    /// request: with only reader windows open the tap used to be dropped.
    func takesLocalBookRequests() -> some View { modifier(TakesLocalBookRequests()) }
}

/// Resolves a book id into a reader, so the window can be restored by the system
/// after a relaunch without holding a reference to a model.
struct ReaderWindow: View {
    let bookID: String?
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        content.takesLocalBookRequests()
    }

    @ViewBuilder
    private var content: some View {
        if let bookID,
           let book = app.books.first(where: { $0.uuid == bookID }),
           let session = app.session {
            ReaderScreen(book: book, session: session)
                .navigationTitle(book.title)
                // An answer's notification tapped for this book, while it is
                // the reader on screen: the tap asks for the window, not the
                // book, so no request is left for the library window to open
                // again later. `openWindow` with this window's own value
                // focuses it rather than opening a second one.
                .onReceive(NotificationCenter.default.publisher(
                    for: AskNotificationDelegate.bringReaderForward)) { note in
                    guard note.userInfo?[AskNotifier.bookUUIDKey] as? String == bookID else { return }
                    openWindow(id: "Reader", value: bookID)
                }
        } else {
            ContentUnavailableView(
                "Book unavailable",
                systemImage: "book.closed",
                description: Text("Open it again from the library window."),
            )
        }
    }
}

/// A book from the reader's files, by uuid, so the system can restore the window
/// after a relaunch without holding a model.
///
/// Waits for the library to load before deciding anything: a restored window
/// that answered before `load()` would say a book was not here when it was.
struct LocalReaderWindow: View {
    let bookID: String?
    @Environment(LocalLibrary.self) private var local
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        content.takesLocalBookRequests()
    }

    @ViewBuilder
    private var content: some View {
        if !local.isLoaded {
            Palette.paper.ignoresSafeArea()
        } else if let bookID, let book = local.book(bookID), !local.missingFiles.contains(bookID) {
            ReaderScreen(localBook: book)
                .navigationTitle(book.title)
                // An answer tapped for this book while it is the reader on
                // screen: this window comes forward, as `ReaderWindow` does.
                .onReceive(NotificationCenter.default.publisher(
                    for: AskNotificationDelegate.bringReaderForward)) { note in
                    guard note.userInfo?[AskNotifier.bookUUIDKey] as? String == bookID else { return }
                    openWindow(id: "LocalReader", value: bookID)
                }
        } else {
            ContentUnavailableView(
                "Book not on this Mac",
                systemImage: "book.closed",
                description: Text("It was removed, or its file is no longer here. Add it again from Books on This Mac."),
            )
        }
    }
}

/// A real Mac layout: source list on the left, content on the right.
struct MacRootView: View {
    @Environment(AppModel.self) private var app
    @Environment(LocalLibrary.self) private var local
    @Environment(\.openWindow) private var openWindow
    /// The sidebar's row and the pages pushed over it, as one value; see
    /// `MacContentColumn`.
    @State private var column = MacContentColumn()
    /// Which book the inspector is showing. A cover's click writes it; the
    /// shared cells read it to mark themselves selected.
    @State private var inspected = MacBookSelection()
    /// This window's "Show in Library" requests, and no other window's.
    @State private var navigator = LibraryNavigator()
    @State private var isMakingShelf = false

    /// The sidebar's entries; see `MacSidebar`.
    typealias Destination = MacSidebar

    private var selection: Destination? { column.selection }

    /// The sidebar's binding: a row picked there goes through
    /// `MacContentColumn.select`, which takes the pages down in the same write.
    private var sidebarSelection: Binding<Destination?> {
        Binding(get: { column.selection }, set: { column.select($0) })
    }

    var body: some View {
        Group {
            // No `.onAppear { app.startRestore() }` on these two any more, and
            // no expiry watch below. Both are the process's work and both are
            // started by `MacAppServices`, which runs whether or not this window
            // exists — a relaunch into restored reader windows does not have one.
            switch app.phase {
            case .launching:
                Palette.paper.ignoresSafeArea()
            case .chooseServer, .signingIn, .expired:
                SignInView()
            case .ready:
                readyBody
            }
        }
        // Show Player, from anywhere. A reader window answers this too when it
        // is the active scene; both call the same window id, and opening a
        // window that is already open just brings it forward.
        .onReceive(NotificationCenter.default.publisher(for: ReaderCommand.player.notification)) { _ in
            openWindow(id: "NowPlaying")
        }
        // An answer tapped for a book from the reader's files: its own window.
        .takesLocalBookRequests()
        // File › Add Book… opens the list window itself now; this stays for a
        // request made any other way while this window is up.
        .onChange(of: local.addRequested) { _, requested in
            if requested { openWindow(id: "LocalBooks") }
        }
        // Counted, so "Show in Library" from Settings knows whether there is
        // a library window to take its request.
        .onAppear { LibraryWindows.shared.appeared() }
        .onDisappear { LibraryWindows.shared.disappeared() }
        // The Mac declared the `issareader` scheme in its Info.plist and then
        // handled nothing: a widget, Spotlight or Handoff link brought the app
        // to the front and did nothing else. `AppModel.open` is shared and
        // already parses `issareader://book/{uuid}`.
        .onOpenURL { app.open($0) }
        // In this window, not a new one. Without a preference SwiftUI answers
        // an external event by opening another window of the group the
        // handler is in, so every `issareader://book/…` opened from Finder,
        // a widget or `open` added a library window (F7). Preferring every
        // event routes it to the library window already open; with none
        // open the group still makes one.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        // The other half of the Handoff the reader has always advertised. The
        // reader's `.userActivity` runs on macOS too, but nothing here ever
        // listened, so continuing a book from the phone landed on the shelf.
        .onContinueUserActivity(BookActivity.type) { activity in
            guard let id = activity.userInfo?[BookActivity.bookIDKey] as? String else { return }
            app.requestBook(id, .read)
        }
        // Both, because a link can arrive before the library can answer it:
        // `consumePendingBook` returns nil until the book is in `books`, so the
        // request has to be retried when the shelf lands. Equal values do not
        // re-fire, and consuming clears the request, so this settles.
        .onChange(of: app.pendingBook) { openPendingBook() }
        .onChange(of: app.books) { openPendingBook() }
        // And once as the window appears, because a request can be waiting
        // before there is any library window to change: an Ask notification
        // tapped while only a reader window was open arms one. Neither
        // `onChange` fires for a value that was already there, so the request
        // sat until the next change to `books` — a position saved in another
        // book — and opened its reader then, unasked. iOS has had this `.task`
        // all along.
        .task { openPendingBook() }
    }

    /// Opens whatever a link, a Handoff or a Spotlight hit asked for.
    ///
    /// `.read` opens the book's window, because on the Mac a book *is* a
    /// window. `.details` selects it into the inspector, which is the screen
    /// that answer always meant and that the Mac has only just gained.
    private func openPendingBook() {
        guard let pending = app.consumePendingBook() else { return }
        // A link that asked for the book's page rather than its text now has
        // somewhere to land. Before the inspector existed this fell through to
        // the reader, which is why the comment below used to say every route
        // ends in a window.
        if pending.destination == .details {
            // And the book where it can be seen: no page left over the
            // library, on a shelf that has it, scrolled to. It used to only
            // select — "Show in Library" from Settings left an author page
            // standing, or a grid with the book far below the fold (F10).
            column.revealBook(
                isOnCurrentShelf: app.arrangedBooks.contains { $0.uuid == pending.book.uuid })
            inspected.reveal(pending.book.uuid)
            return
        }
        // `consumePendingBook` arms the one-shot reader request for `.read`, and
        // on the Mac nothing ever spends it — the screen that does is `#if
        // os(iOS)`. Left armed it is a flag set for the life of the process;
        // this is the same leak that reopened the iPhone's reader unasked.
        _ = app.consumeReaderRequest(for: pending.book)
        // Keyed by the book's uuid, so a second link to a book already open
        // brings its window forward rather than opening a duplicate.
        openWindow(id: "Reader", value: pending.book.uuid)
    }

    /// Whether the inspector column is open, which is the same question as
    /// whether a book is selected — closing it clears the selection so the grid
    /// goes back to full width and no cover is left ringed.
    private var showsInspector: Binding<Bool> {
        Binding(
            get: { inspected.bookID != nil },
            // Both directions. The `true` case used to be unreachable, which
            // together with the `.disabled` below made this a switch that could
            // be turned off and never on.
            // Animated, because `.inspector` animated and a column that
            // appears between two frames reads as a glitch rather than as a
            // panel opening.
            set: { shown in
                withAnimation(.snappy(duration: 0.2)) {
                    if shown {
                        inspected.bookID = inspected.bookID ?? inspected.lastShownBookID
                    } else {
                        inspected.bookID = nil
                    }
                }
            },
        )
    }

    private var readyBody: some View {
        // The book column sits beside the split view, outside it, in a plain
        // HStack. Two reasons, one per place it has been:
        //
        // - It was an `.inspector` until macOS 27, where an inspector inside a
        //   NavigationSplitView puts AppKit into an update-constraints storm
        //   the second time the selection changes — "more Update Constraints
        //   in Window passes than there are views in the window" — and the
        //   process is killed. The shipped 1.1.1 dies the same way.
        // - It then sat inside the detail column, beside the stack. But a
        //   stack in the detail column is the column's own on macOS 27: a
        //   pushed page replaced the whole column, this with it, so a tag or
        //   author page opened from the inspector took the inspector away
        //   while Book Info still said it was on (F4).
        //
        // Out here a page replaces only the stack. A conditional trailing
        // column has no NSSplitView behind it, collapses the same way, and
        // gives the grid its width back just as the inspector did.
        HStack(spacing: 0) {
            NavigationSplitView {
                sidebar
            } detail: {
                // A stack, because the Browse rails and the book detail both
                // push a series screen, and the inspector's tag chips and a
                // book menu's "More by" push the tag and author pages. The
                // pages are a path (`MacContentColumn`), emptied rather than
                // the stack rebuilt — that type says what rebuilding left
                // behind.
                NavigationStack(path: $column.path) {
                    content
                        .navigationDestination(for: BookRouter.Route.self) { page in
                            BookRouter.destination(for: page)
                        }
                }
                // The window's undo toast, over the content column: a book's
                // menu, or the inspector's edition menu, can remove a
                // download from either. See `downloadRemovalToast`.
                .downloadRemovalToast()
            }
            if showsInspector.wrappedValue {
                Divider()
                // The inspector's old ideal width, and it governs — which it
                // did not in 1.2.0 (41) through (44). The detail inside was
                // pinning itself to `containerRelativeFrame`, which walks past
                // this `HStack`: measured on macOS 27 at a 1114pt window, 894
                // points of content centred on this 320pt frame.
                // `BookDetailView.pinnedToContainerWidth` is where that is
                // fixed, and why.
                //
                // It can no longer be dragged either: that needs the
                // `NSSplitView` behind `.inspector`, which is what crashes on
                // macOS 27.
                MacBookInspector(bookID: inspected.bookID)
                    .frame(width: 320)
                    .frame(maxHeight: .infinity)
                    .transition(.move(edge: .trailing))
            }
        }
        .environment(inspected)
        .environment(navigator)
        // The inspector's series and tag links, and a book menu's Go to
        // Series and More by, ask here (`MacBookSelection.pushed`): none of
        // them has a stack of its own, and this window's content column is
        // the one that answers. Taken at once, so the same request made twice
        // is two requests.
        .onChange(of: inspected.pushed) { _, page in
            guard let page else { return }
            inspected.pushed = nil
            column.push(page)
        }
        // "Show in Library" from a tag or author page: the All books grid,
        // with the filter or search the page has already set.
        .onChange(of: navigator.showRequests) { column.showLibrary() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: showsInspector) {
                    Label("Book Info", systemImage: "sidebar.trailing")
                }
                // Enabled while there is a book to show *or* one to show
                // again. Keyed on `bookID` alone it disabled itself the instant
                // it was switched off.
                .disabled(inspected.bookID == nil && inspected.lastShownBookID == nil)
                .help("Show or hide the selected book's details")
            }
        }
        // The toolbar is painted, and the search field is why. Left on the
        // system material it is very nearly the same white as the search
        // field's own bezel, so the field had no visible edge at all — it read
        // as a gap in the toolbar rather than as somewhere to type. Against
        // paper (0xEFE8DC) the field's surface (0xFFFDF8) stands out properly.
        //
        // It also closes the seam: everything below this line is already paper,
        // so a system-white strip across the top was the one place in the
        // window where the app's ground gave way. The reader window has done
        // this for its own toolbar since it was written; the library window
        // simply never got the same treatment.
        .toolbarBackground(Palette.paper, for: .windowToolbar)
        .onChange(of: app.shelves.shelves?.map(\.uuid)) { _, shelves in
            if let shelves { column.settle(userShelves: shelves) }
        }
        .sheet(isPresented: $isMakingShelf) { NewShelfSheet { column.select(.userShelf($0.uuid)) } }
        // Picking a sidebar shelf sets the same arrangement the phone
        // uses, rather than a second, parallel idea of what a shelf is.
        .onChange(of: column.selection) { _, new in
            if case let .shelf(shelf) = new { app.arrangement.shelf = shelf }
        }
        // And the other direction: the arrangement is restored from
        // UserDefaults while the sidebar starts at `.shelf(.all)` every
        // launch, so without `initial: true` the sidebar highlighted — and the
        // title claimed — "All books" over a grid filtered to the saved shelf.
        // Equal values do not re-fire `.onChange`, so the two writers settle
        // rather than loop.
        .onChange(of: app.arrangement.shelf, initial: true) { _, shelf in
            column.select(.shelf(shelf))
        }
    }

    /// Three named zones: where you are, what you own, and the two machinery
    /// screens. A shelf sets the arrangement, so nothing gained a second idea
    /// of what a shelf is.
    private var sidebar: some View {
        List(selection: sidebarSelection) {
            // The phone's Reading tab: where you are, above where you might
            // look. Its "See all" sets a shelf, and the shelf observer moves
            // the sidebar there.
            Section("Reading") {
                Label(Destination.reading.title, systemImage: Destination.reading.symbol)
                    .tag(Destination.reading)
                    // "Reading" is also a shelf one zone down, and the heading
                    // above says it too. VoiceOver would read the word three
                    // times without this.
                    .accessibilityLabel("Continue reading")
            }
            Section("Library") {
                ForEach(LibraryArrangement.Shelf.allCases) { shelf in
                    let destination = Destination.shelf(shelf)
                    Label(destination.title, systemImage: destination.symbol)
                        .tag(destination)
                }
            }
            if app.hasShelves { userShelves }
            Section("Audio & storage") {
                Label(Destination.listening.title, systemImage: Destination.listening.symbol)
                    .tag(Destination.listening)
                Label(Destination.downloads.title, systemImage: Destination.downloads.symbol)
                    .tag(Destination.downloads)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Palette.paper)
        .navigationSplitViewColumnWidth(min: 200, ideal: 220)
    }

    /// The reader's own shelves, which Storyteller 3 keeps, with how many books
    /// are on each.
    private var userShelves: some View {
        Section {
            ForEach(app.shelves.shelves ?? []) { shelf in
                Label {
                    Text(shelf.name).lineLimit(1)
                } icon: {
                    ShelfMark(shelf: shelf, size: 18)
                }
                .badge(app.shelves.count(of: shelf).map { Text("\($0)") })
                .tag(Destination.userShelf(shelf.uuid))
            }
        } header: {
            HStack {
                Text("Shelves")
                Spacer()
                if app.canChangeThings {
                    Button("New shelf", systemImage: "plus") { isMakingShelf = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("New shelf")
                }
            }
        }
    }

    /// The window's title for a sidebar row. A reader's shelf is called what they
    /// called it.
    private var selectionTitle: String {
        if case let .userShelf(uuid)? = selection { return app.shelves.shelf(uuid)?.name ?? "Shelf" }
        return (selection ?? .shelf(.all)).title
    }

    /// The sidebar row's own screen, at the root of the content column.
    private var content: some View {
        Group {
            switch selection ?? .shelf(.all) {
            case .reading:
                // "See all" is that shelf's grid, "Go to Library" the
                // library's landing (`LibraryModeSwitch.fromReading`); the
                // sidebar follows the shelf.
                ReadingView { shelf in
                    app.showLibrary(fromReading: shelf)
                    column.select(.shelf(app.arrangement.shelf))
                }
            case .shelf: LibraryView()
            case let .userShelf(uuid): ShelfPage(uuid: uuid) { column.showLibrary() }
            case .listening: ListeningView()
            case .downloads: DownloadsView()
            }
        }
        // A fresh screen per row, as the rebuilt stack used to give: one
        // shelf's search and scroll position are not the next one's. The
        // root's identity, not the stack's — see `MacContentColumn`.
        .id(selection)
        .navigationTitle(selectionTitle)
    }
}


