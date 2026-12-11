import Foundation
import IssaCore
import SwiftUI
import Testing
import UIKit

@testable import IssaReader_iOS

/// Where a reader with no server lands, what ⌘Z does to a removal, and what
/// is saved when the app goes to the background while signed out.
@Suite("The books from Files as the app's root", .serialized)
@MainActor
struct LocalBooksRootTests {
    // MARK: - The root rule

    /// 5 Spec, §3: "With no server connected and at least one book here, the
    /// list is the app's root." 4a: "the app opens on the list (or sign-in, if
    /// the list is empty)".
    @Test("a launch opens on the list while it has books, and on sign-in when it has none")
    func launchRule() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)
        route.showsListSignedOut = true

        route.libraryLoaded(hasAnything: true, hasServer: false)
        #expect(route.showsListSignedOut, "a reader with books lands on them")
        #expect(LocalBooksRoute(defaults: defaults).showsListSignedOut, "on every later launch too")

        route.libraryLoaded(hasAnything: false, hasServer: false)
        #expect(!route.showsListSignedOut, "an empty list is not the root on a later launch")
    }

    /// 1.11.0, 3.5: "This is where the app opens whenever no server is
    /// connected, once the first catalog or book exists."
    @Test("with something here and no server ever connected, a launch opens on the list whatever was remembered")
    func launchWithoutAServer() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)
        #expect(!route.showsListSignedOut)

        route.libraryLoaded(hasAnything: true, hasServer: false)
        #expect(route.showsList)
        #expect(RootScreen.for(phase: .chooseServer, showsListSignedOut: route.showsList) == .localBooks)
    }

    /// A reader whose session has ended is shown that, not their other books:
    /// with a server remembered, only what was remembered decides.
    @Test("with a server remembered, a launch leaves the root as it was remembered")
    func launchWithAServer() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)

        route.libraryLoaded(hasAnything: true, hasServer: true)
        #expect(!route.showsList, "books added from Settings must not take over the session-ended notice")
        #expect(RootScreen.for(phase: .expired, showsListSignedOut: route.showsList) == .signIn)

        route.showsListSignedOut = true
        route.libraryLoaded(hasAnything: true, hasServer: true)
        #expect(route.showsList, "a reader who signed out with books here still opens on them")
    }

    @Test("signing in hands the root back to the library; signing out returns to the books")
    func phaseRule() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)
        route.showsListSignedOut = true

        route.phaseChanged(from: .signingIn, to: .ready, hasAnything: true)
        #expect(!route.showsListSignedOut)
        route.phaseChanged(from: .ready, to: .chooseServer, hasAnything: true)
        #expect(route.showsListSignedOut, "signed out with books here, the app opens on them")
        route.phaseChanged(from: .ready, to: .chooseServer, hasAnything: false)
        #expect(!route.showsListSignedOut, "and on sign-in when there are none")
        // A connect that fails goes from signing in back to the form: not a
        // sign-out, and nothing about the root changes.
        route.showsListSignedOut = true
        route.phaseChanged(from: .signingIn, to: .chooseServer, hasAnything: false)
        #expect(route.showsListSignedOut)
    }

    // MARK: - Without Storyteller (1.11.0)

    /// 3.2: "Shown after the tap, the first time, with no catalogs or books
    /// yet." 3.5: "'Add your books' does not come back."
    @Test("the button leads to Add your books the first time, and to the list ever after")
    func addBooksOnce() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)

        route.useWithoutStoryteller(hasAnything: false)
        #expect(route.showsAddBooks)
        #expect(!route.showsList)
        #expect(RootScreen.for(
            phase: .chooseServer, showsListSignedOut: route.showsList, showsAddBooks: route.showsAddBooks) == .addBooks)
        #expect(!LocalBooksRoute(defaults: defaults).showsListSignedOut, "Add your books is not a place to open on")

        // A catalog is added: the list, and for good.
        route.contentsChanged(hasAnything: true, hasBookOrCatalog: true)
        #expect(!route.showsAddBooks)
        #expect(route.showsList)
        #expect(route.hasAddedBefore)

        // Everything removed again, on a later launch: the button leads to
        // the list, empty as it is.
        let later = LocalBooksRoute(defaults: defaults)
        later.libraryLoaded(hasAnything: false, hasServer: false)
        #expect(!later.showsList)
        later.useWithoutStoryteller(hasAnything: false)
        #expect(!later.showsAddBooks)
        #expect(later.showsList)
    }

    @Test("a file still being checked shows the list, and settles nothing until it is a book")
    func fileOnItsWayIn() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)
        route.useWithoutStoryteller(hasAnything: false)

        // Chosen in the picker: its row is on the list, so the list shows.
        route.contentsChanged(hasAnything: true, hasBookOrCatalog: false)
        #expect(route.showsList)
        #expect(!route.showsAddBooks)
        #expect(!route.hasAddedBefore, "a file that may yet be refused is not a book")

        // Refused and dismissed: the list stays for now, empty.
        route.contentsChanged(hasAnything: false, hasBookOrCatalog: false)
        #expect(route.showsList)
        // And the next time the button is used with nothing here, the two
        // ways to add are offered again.
        let later = LocalBooksRoute(defaults: defaults)
        later.libraryLoaded(hasAnything: false, hasServer: false)
        later.useWithoutStoryteller(hasAnything: false)
        #expect(later.showsAddBooks)
    }

    @Test("with books or a catalog here already, the button goes straight to the list")
    func buttonWithSomethingHere() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)
        route.useWithoutStoryteller(hasAnything: true)
        #expect(route.showsList)
        #expect(!route.showsAddBooks)
    }

    @Test("Back on Add your books returns to the sign-in form")
    func backFromAddBooks() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)
        route.useWithoutStoryteller(hasAnything: false)
        route.showSignIn()
        #expect(!route.showsAddBooks)
        #expect(RootScreen.for(
            phase: .chooseServer, showsListSignedOut: route.showsList, showsAddBooks: route.showsAddBooks) == .signIn)
    }

    /// The way back is for now, not for good: a reader who looks at the form
    /// and leaves still opens on their books.
    @Test("Connect to a Storyteller server shows the form for now, and the next launch still opens on the books")
    func wayBackIsForNow() {
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let route = LocalBooksRoute(defaults: defaults)
        route.useWithoutStoryteller(hasAnything: true)

        route.showSignIn()
        #expect(!route.showsList)
        #expect(route.isChoosingServer)
        #expect(LocalBooksRoute(defaults: defaults).showsList, "the next launch opens on the books")

        // The button on the form brings the list back.
        route.useWithoutStoryteller(hasAnything: true)
        #expect(route.showsList)

        // And signing in ends all of it.
        route.showSignIn()
        route.phaseChanged(from: .signingIn, to: .ready, hasAnything: true)
        #expect(!route.showsListSignedOut)
        #expect(!route.isChoosingServer)
        // Signed out again with books here: back on them.
        route.phaseChanged(from: .ready, to: .chooseServer, hasAnything: true)
        #expect(route.showsList)
    }

    @Test("a catalog counts the way a book does")
    func catalogCounts() async throws {
        let local = try LocalFixtures()
        defer { local.tearDown() }
        #expect(!local.library.hasAnything)
        let probe = OPDSProbe(url: URL(string: "https://books.example.org/opds")!, title: "Maple Street Library", signIn: nil)
        let catalog = try #require(local.library.catalogs.add(name: "Maple Street Library", found: probe))
        #expect(local.library.hasAnything)
        #expect(!local.library.hasBooks)
        // And is still there on the next launch.
        #expect(local.relaunched().hasAnything)
        local.library.catalogs.remove(catalog.id)
        #expect(!local.library.hasAnything)
    }

    @Test("a book, a missing file or an import in flight is something on the list")
    func hasAnything() async throws {
        let local = try LocalFixtures()
        defer { local.tearDown() }
        #expect(!local.library.hasAnything)
        await local.importAndWait(try local.pick("alice"))
        #expect(local.library.hasAnything)
    }

    // MARK: - ⌘Z

    /// 5 Spec, §7 and 3c: "Edit › Undo ⌘Z also restores it."
    @Test("Undo through the window's undo manager takes a removal back")
    func undoManagerTakesItBack() async throws {
        let local = try LocalFixtures()
        defer { local.tearDown() }
        await local.importAndWait(try local.pick("alice"))
        let book = try #require(local.library.books.first)
        let undo = UndoManager()

        local.library.remove([book.uuid], undoManager: undo)
        #expect(local.library.books.isEmpty)
        #expect(undo.canUndo)
        #expect(undo.undoActionName == "Remove Alice's Adventures in Wonderland")

        undo.undo()
        #expect(local.library.books.map(\.uuid) == [book.uuid])
        #expect(local.library.pendingRemoval == nil)
    }

    /// A removal a later one has carried out leaves no undo on the stack
    /// (R-27), and an undo for it reaching the library anyway — from another
    /// window's manager — takes back neither the later removal nor a book
    /// already deleted.
    @Test("an old undo does not reach a later removal")
    func staleUndoIsHarmless() async throws {
        let local = try LocalFixtures()
        defer { local.tearDown() }
        await local.importAndWait(try local.pick("alice"))
        await local.importAndWait(try local.pick("readalong"))
        let first = try #require(local.library.books.first { $0.title.hasPrefix("Alice") })
        let second = try #require(local.library.books.first { !$0.title.hasPrefix("Alice") })
        let undo = LocalBooksHardeningTests.eventUndoManager()

        LocalBooksHardeningTests.inOneEvent(undo) { local.library.remove([first.uuid], undoManager: undo) }
        // A second removal, a later event, carries out the first and has no
        // undo of its own on this manager.
        local.library.remove([second.uuid])
        #expect(!undo.canUndo, "the carried-out removal's undo was left on the stack")
        local.library.undoRemoval(of: [first.uuid])

        #expect(local.library.pendingRemoval?.books.map(\.uuid) == [second.uuid],
                "the stale undo took back the wrong removal")
        #expect(local.library.book(first.uuid) == nil, "a removal already carried out came back")
    }

    // MARK: - Saved on the way to the background

    /// Signed out, the root's own scene-phase handler is what saves an open
    /// book from the reader's files: `LibraryTabs`, which flushes when signed
    /// in, does not exist. Hosted for real, with the scene phase moved the way
    /// the system moves it.
    @Test("going to the background while signed out saves the open local book")
    func suspendFlushesSignedOut() async throws {
        let persistence = try RecordingPersistence(accepts: true)
        defer { persistence.tearDown() }
        let local = try LocalFixtures()
        defer { local.tearDown() }
        let app = AppModel(keychain: LocalTestTokens(), notificationCentre: NotificationCenter())
        app.phase = .chooseServer
        let model = app.reader(for: persistence.book, persistence: persistence)
        await model.open(pageSize: CGSize(width: 340, height: 560))
        try #require(model.phase == .ready)
        try #require(persistence.positions == 0)

        func root(_ phase: ScenePhase) -> AnyView {
            AnyView(RootView()
                .environment(app)
                .environment(local.library)
                .environment(\.scenePhase, phase))
        }
        let host = UIHostingController(rootView: root(.active))
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        #expect(persistence.positions == 0, "nothing should be saved while the app is in front")

        host.rootView = root(.background)

        let saved = await LocalImportTests.eventually(within: .seconds(5)) { persistence.positions > 0 }
        #expect(saved, "the open local book was not saved on the way to the background")
    }
}
