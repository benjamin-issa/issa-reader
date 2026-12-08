import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// Books as the library sends them, for the pages.
enum PageBooks {
    static func book(
        _ id: String, _ title: String, readaloudBytes: Int64? = nil, readaloud: Bool = true,
        missing: Bool = false, status: String? = nil, progress: Double? = nil, readAt: Double = 0,
    ) -> Book {
        var json: [String: Any] = [
            "uuid": id, "title": title,
            "authors": [], "narrators": [], "creators": [], "collections": [],
            "identifiers": [], "tags": [], "series": [],
            "ebook": ["uuid": "e", "filepath": "e.epub", "identifiers": []],
        ]
        if let status { json["status"] = ["uuid": "status-\(status)", "name": status] }
        if let progress {
            json["position"] = [
                "locator": ["href": "a", "type": "t", "locations": ["totalProgression": progress]],
                "timestamp": readAt,
            ]
        }
        if readaloud {
            var edition: [String: Any] = ["uuid": "r", "filepath": "r.epub", "identifiers": [], "missing": missing]
            if let readaloudBytes { edition["fileSize"] = readaloudBytes }
            json["readaloud"] = edition
        }
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(Book.self, from: data)
    }

    static let timeMachine = book("book-time-machine", "The Time Machine", readaloudBytes: 640_000_000)
    static let dracula = book("book-dracula", "Dracula", readaloudBytes: 3_200_000_000)
    static let alice = book("book-alice", "Alice’s Adventures in Wonderland", readaloudBytes: 210_000_000)
    /// A read-along whose size the library does not give.
    static let peter = book("book-peter", "Peter and Wendy")
    /// Text only: nothing the Watch could play.
    static let frankenstein = book("book-frankenstein", "Frankenstein", readaloud: false)
    static let library = [timeMachine, dracula, alice, peter, frankenstein]
}

/// A state as the bridge would hold it, built through its own mutations.
func watchState(
    status: WatchStatus? = LinkSamples.watchStatus, keepAtMost: Int64? = nil,
    _ change: (inout PhoneBridgeState) -> Void = { _ in },
) -> PhoneBridgeState {
    var state = PhoneBridgeState()
    state.observe(.signedIn(server: LinkSamples.server, accountID: "account-1", user: LinkSamples.user))
    if let keepAtMost {
        state.changeSettings(at: Date(timeIntervalSince1970: 100)) {
            $0.set(\.keepAtMostBytes, to: keepAtMost, at: $1, on: .phone)
        }
    }
    if let status { state.receive(status: status) }
    change(&state)
    return state
}

@Suite("Whether the iPhone shows anything about a Watch")
struct WatchPresenceTests {
    @Test("only for a paired Watch with the app on it, on a device that pairs with one")
    func theRule() {
        for supported in [false, true] {
            for paired in [false, true] {
                for installed in [false, true] {
                    for reachable in [false, true] {
                        let presence = WatchPresence(
                            isSupported: supported, isPaired: paired, isWatchAppInstalled: installed,
                            isReachable: reachable)
                        #expect(presence.isWatchAppFound == (supported && paired && installed))
                    }
                }
            }
        }
        #expect(!WatchPresence.none.isWatchAppFound)
    }
}

@Suite("Whether a book added to the Watch can be kept there")
struct PhoneKeepCheckTests {
    static let twoGB: Int64 = 2_000_000_000

    @Test("a book that fits beside what is there fits")
    func fits() {
        #expect(PhoneKeepCheck.verdict(bookBytes: 640_000_000, keepAtMost: Self.twoGB, otherBytes: 0) == .fits)
        #expect(PhoneKeepCheck.verdict(bookBytes: 640_000_000, keepAtMost: Self.twoGB, otherBytes: 1_360_000_000) == .fits)
        #expect(PhoneKeepCheck.verdict(bookBytes: Self.twoGB, keepAtMost: Self.twoGB, otherBytes: 0) == .fits)
    }

    @Test("a book that fits only once others have gone fits by displacing")
    func fitsByDisplacing() {
        #expect(PhoneKeepCheck.verdict(bookBytes: 640_000_000, keepAtMost: Self.twoGB, otherBytes: 1_360_000_001)
            == .fitsByDisplacing)
        #expect(PhoneKeepCheck.verdict(bookBytes: Self.twoGB, keepAtMost: Self.twoGB, otherBytes: 1) == .fitsByDisplacing)
        #expect(PhoneKeepCheck.verdict(bookBytes: 1, keepAtMost: Self.twoGB, otherBytes: .max) == .fitsByDisplacing)
        #expect(PhoneKeepCheck.fitsByDisplacing.isAllowed)
    }

    @Test("a book larger than Keep at most on its own is not allowed, whatever else is there")
    func largerThanLimit() {
        #expect(PhoneKeepCheck.verdict(bookBytes: 2_400_000_000, keepAtMost: Self.twoGB, otherBytes: 0) == .largerThanLimit)
        #expect(PhoneKeepCheck.verdict(bookBytes: Self.twoGB + 1, keepAtMost: Self.twoGB, otherBytes: 5) == .largerThanLimit)
        #expect(PhoneKeepCheck.verdict(bookBytes: 1, keepAtMost: 0, otherBytes: 0) == .largerThanLimit)
        #expect(!PhoneKeepCheck.largerThanLimit.isAllowed)
    }

    @Test("a book of unknown size is let through")
    func unknownSize() {
        #expect(PhoneKeepCheck.verdict(bookBytes: nil, keepAtMost: Self.twoGB, otherBytes: 0) == .unknownSize)
        #expect(PhoneKeepCheck.verdict(bookBytes: 0, keepAtMost: 0, otherBytes: .max) == .unknownSize)
        #expect(PhoneKeepCheck.verdict(bookBytes: -4, keepAtMost: Self.twoGB, otherBytes: 0) == .unknownSize)
        #expect(PhoneKeepCheck.unknownSize.isAllowed)
        #expect(PhoneKeepCheck.fits.isAllowed)
    }

    @Test("the sentence for a book that is too large names the book, its size and the setting")
    func theSentence() {
        #expect(PhoneWatchCopy.largerThanLimit(title: "Dracula", bytes: 2_400_000_000, keepAtMost: Self.twoGB)
            == "Dracula is 2.4 GB, more than your Keep at most setting (2 GB). "
            + "Raise it in Downloads to keep this book on the Watch.")
    }

    // MARK: - Behind the switch

    /// Dracula is 3.2 GB and the default limit is 2 GB.
    @Test("a book larger than Keep at most is held as wanted, and not asked of the Watch")
    func heldBack() {
        var state = watchState(status: nil)
        state.keep("book-dracula", bytes: 3_200_000_000)
        #expect(state.keeps("book-dracula"), "the switch sprang back")
        #expect(state.desired.held == ["book-dracula": 3_200_000_000])
        #expect(state.context?.desired == DesiredBooks(revision: 0, books: []))

        let row = WatchAddBooks.row(for: PageBooks.dracula, state: state)
        #expect(row.isOn)
        #expect(row.warning == "Dracula is 3.2 GB, more than your Keep at most setting (2 GB). "
            + "Raise it in Downloads to keep this book on the Watch.")
        #expect(row.note == nil)
    }

    @Test("raising Keep at most lets in the book it was holding back, from either device")
    func released() {
        var state = watchState(status: nil)
        state.keep("book-dracula", bytes: 3_200_000_000)
        state.changeSettings(at: Date(timeIntervalSince1970: 200)) {
            $0.set(\.keepAtMostBytes, to: 2_500_000_000, at: $1, on: .phone)
        }
        #expect(state.desired.held["book-dracula"] != nil, "let in under a limit it is still over")

        // Raised on the Watch, and heard of through its context.
        var theirs = state.settings
        theirs.set(\.keepAtMostBytes, to: 4_000_000_000, at: Date(timeIntervalSince1970: 300), on: .watch)
        state.receive(WatchContext(status: WatchStatus(signedIn: true), settings: theirs))
        #expect(state.desired.held.isEmpty)
        #expect(state.context?.desired == DesiredBooks(revision: 1, books: ["book-dracula"]))
        #expect(WatchAddBooks.row(for: PageBooks.dracula, state: state).warning == nil)
    }

    @Test("a held book switched off is no longer wanted, and nothing was ever asked for")
    func heldThenSwitchedOff() {
        var state = watchState(status: nil)
        state.keep("book-dracula", bytes: 3_200_000_000)
        state.remove("book-dracula")
        #expect(!state.keeps("book-dracula"))
        #expect(state.desired.held.isEmpty)
        #expect(state.desired.revision == 0)
    }

    @Test("a held book comes back held after a relaunch, and goes with its account")
    func heldIsKept() throws {
        var state = watchState(status: nil)
        state.keep("book-dracula", bytes: 3_200_000_000)
        #expect(PhoneBridgeState(propertyList: try crossed(state.propertyList)) == state)
        state.observe(.signedIn(server: LinkSamples.server, accountID: "account-2", user: "second"))
        #expect(state.desired.held.isEmpty)
    }

    @Test("a book of unknown size, or one that fits, goes straight into the set")
    func allowedThrough() {
        var state = watchState(status: nil)
        state.keep("book-peter", bytes: nil)
        state.keep("book-alice", bytes: 210_000_000)
        #expect(state.desired.books == ["book-peter", "book-alice"])
        #expect(state.desired.held.isEmpty)
    }
}

@Suite("The iPhone's Watch Settings page")
struct WatchSettingsPageTests {
    @Test("the page says what the Watch last said: signed in, its books and their sizes")
    func thePage() {
        let page = WatchSettingsPage(state: watchState())
        #expect(page.rowValue == "Signed in")
        #expect(page.headerSubtitle == "Issa Reader is on it · Signed in")
        #expect(page.account == "Same as this iPhone")
        #expect(page.offersSignOut)
        #expect(page.books == [
            .init(id: "book-time-machine", title: "The Time Machine", detail: "640 MB", warning: nil),
            .init(id: "book-dracula", title: "Dracula", detail: "3.2 GB · Downloading to Watch", warning: nil),
            .init(id: "book-alice", title: "Alice’s Adventures in Wonderland",
                  detail: "210 MB · Downloading to Watch", warning: nil),
        ])
    }

    /// The Watch's free space is never the iPhone's to show: the line has no
    /// "free" figure, and the bar is drawn against the wearer's own limit.
    @Test("storage is the size of the books, against Keep at most, with no free figure")
    func storage() {
        let page = WatchSettingsPage(state: watchState())
        #expect(page.storage == "1.5 GB of books")
        #expect(!page.storage.lowercased().contains("free"))
        #expect(page.storageFraction == 0.75)

        #expect(WatchSettingsPage(state: watchState(keepAtMost: 1_000_000_000)).storageFraction == 1)
        #expect(WatchSettingsPage(state: watchState(keepAtMost: 0)).storageFraction == 1)
        let empty = WatchSettingsPage(state: watchState(status: WatchStatus(signedIn: true)))
        #expect(empty.storage == "No books yet")
        #expect(empty.storageFraction == 0)
        #expect(empty.books.isEmpty)
    }

    @Test("before the Watch has said anything, nothing is claimed for it")
    func nothingKnownYet() {
        let page = WatchSettingsPage(state: watchState(status: nil))
        #expect(page.rowValue == nil)
        #expect(page.headerSubtitle == "Issa Reader is on it")
        #expect(page.account == "Not signed in yet")
        #expect(!page.offersSignOut)
        #expect(page.books.isEmpty)
    }

    @Test("a Watch that is signed out says so, and has nothing left to sign out")
    func signedOut() {
        let page = WatchSettingsPage(state: watchState(status: WatchStatus(signedIn: false)))
        #expect(page.rowValue == "Signed out")
        #expect(page.headerSubtitle == "Issa Reader is on it · Signed out")
        #expect(page.account == "Signed out")
        #expect(!page.offersSignOut)
    }

    @Test("a book that cannot arrive says so in the warning line, with no reason and no figure")
    func needsAttention() {
        let status = WatchStatus(
            signedIn: true,
            books: [
                WatchBookStatus(id: "book-time-machine", title: "The Time Machine", bytes: 640_000_000,
                                state: .onWatch, fraction: 1),
                WatchBookStatus(id: "book-dracula", title: "Dracula", bytes: 3_200_000_000,
                                state: .init(rawValue: "needsAttention"), fraction: 0),
                WatchBookStatus(id: "book-alice", title: "", bytes: 0, state: .failed, fraction: 0.3),
            ],
            usedBytes: 640_000_000)
        let page = WatchSettingsPage(state: watchState(status: status), titles: ["book-alice": "Alice"])
        let sentence = "Couldn't download. Open Issa Reader on your Watch to see why."
        #expect(page.books == [
            .init(id: "book-time-machine", title: "The Time Machine", detail: "640 MB", warning: nil),
            .init(id: "book-dracula", title: "Dracula", detail: "3.2 GB", warning: sentence),
            .init(id: "book-alice", title: "Alice", detail: "", warning: sentence),
        ])
    }

    @Test("a state a later Watch names shows the book with its size and claims nothing")
    func unknownStates() {
        let status = WatchStatus(
            signedIn: true,
            books: [WatchBookStatus(id: "b", title: "Dracula", bytes: 5_000_000, state: .init(rawValue: "verifying"), fraction: 1)])
        #expect(WatchSettingsPage(state: watchState(status: status)).books
            == [.init(id: "b", title: "Dracula", detail: "5 MB", warning: nil)])
    }

    @Test("a book just removed leaves the list and the figure at once")
    func afterRemove() {
        let state = watchState { $0.remove("book-time-machine") }
        let page = WatchSettingsPage(state: state)
        #expect(page.books.map(\.id) == ["book-dracula", "book-alice"])
        #expect(page.storage == "860 MB of books")
    }

    @Test("the choices read as the design names them")
    func choiceTitles() {
        #expect(WatchSettings.SpeakerPolicy.allCases.map { PhoneWatchCopy.title($0) }
            == ["Ask each session", "Always allow", "Never"])
        #expect(WatchSettings.ButtonAction.allCases.map { PhoneWatchCopy.title($0) } == ["Play / pause", "Bookmark"])
        #expect(WatchKeepAtMost.title(WatchSettings.defaultKeepAtMostBytes) == "2 GB")
        #expect(WatchKeepAtMost.choices.map { WatchKeepAtMost.title($0) }
            == ["1 GB", "2 GB", "4 GB", "8 GB", "16 GB", "32 GB"])
        #expect(WatchKeepAtMost.choices(including: 2_000_000_000) == WatchKeepAtMost.choices)
        #expect(WatchKeepAtMost.choices(including: 3_000_000_000).map { WatchKeepAtMost.title($0) }
            == ["1 GB", "2 GB", "3 GB", "4 GB", "8 GB", "16 GB", "32 GB"])
    }

    @Test("the defaults are the ones the design names")
    func defaults() {
        let settings = PhoneBridgeState().settings
        #expect(settings.keepCurrentBook.value == false)
        #expect(settings.clearFinished.value == true)
        #expect(settings.keepAtMostBytes.value == 2_000_000_000)
        #expect(settings.speakerPolicy.value == .askEachSession)
        #expect(settings.doubleTap.value == .playPause)
        #expect(settings.actionButton.value == .playPause)
        #expect(settings.offerContinueOnPhone.value == false)
    }
}

@Suite("The Add books page")
struct WatchAddBooksTests {
    @Test("it lists the library's read-along books and no others, by title, when nobody is reading")
    func theList() {
        let page = WatchAddBooks(state: watchState(status: nil), library: PageBooks.library)
        #expect(page.rows.map(\.title) == [
            "Alice’s Adventures in Wonderland", "Dracula", "Peter and Wendy", "The Time Machine",
        ])
        #expect(page.sections.map(\.title) == ["All books"], "a list with nothing in it is shown")
        #expect(!WatchAddBooks.offers(PageBooks.frankenstein))
        #expect(!WatchAddBooks.offers(PageBooks.book("x", "Lost", missing: true)), "a read-along the library has lost")
    }

    /// The owner's ask: in a long list, the book wanted is the one being
    /// read, so those come first.
    @Test("the books being read come first, under Currently reading, most recently read first")
    func currentlyReadingFirst() {
        let library = [
            PageBooks.book("book-alice", "Alice’s Adventures in Wonderland"),
            PageBooks.book("book-wuthering", "Wuthering Heights", status: "Reading", progress: 0.2, readAt: 3_000),
            PageBooks.book("book-time-machine", "The Time Machine", progress: 0.5, readAt: 7_000),
            PageBooks.book("book-dracula", "Dracula", status: "Read", progress: 1, readAt: 9_000),
            PageBooks.book("book-middlemarch", "Middlemarch", status: "To read", progress: 0.3, readAt: 8_000),
            PageBooks.book("book-emma", "Emma", status: "Reading", progress: 0.1, readAt: 3_000),
            PageBooks.frankenstein,
        ]
        let page = WatchAddBooks(state: watchState(status: nil), library: library)
        #expect(page.sections.map(\.title) == ["Currently reading", "All books"])
        #expect(page.sections[0].rows.map(\.title) == ["The Time Machine", "Emma", "Wuthering Heights"])
        #expect(page.sections[1].rows.map(\.title) == ["Alice’s Adventures in Wonderland", "Dracula", "Middlemarch"])
        #expect(page.rows.map(\.id) == page.sections.flatMap { $0.rows.map(\.id) })

        // Everyone reading: no "All books" with nothing under it.
        let reading = WatchAddBooks(state: watchState(status: nil), library: [library[1], library[5]])
        #expect(reading.sections.map(\.title) == ["Currently reading"])
        #expect(WatchAddBooks(state: watchState(status: nil), library: []).sections.isEmpty)
    }

    @Test("each row says the size, then where the book stands on the Watch")
    func statusLines() {
        let page = WatchAddBooks(state: watchState(keepAtMost: 8_000_000_000), library: PageBooks.library)
        let rows = Dictionary(uniqueKeysWithValues: page.rows.map { ($0.id, $0) })
        #expect(rows["book-time-machine"]?.status == "640 MB · On your Watch")
        #expect(rows["book-dracula"]?.status == "3.2 GB · Downloading · 42%")
        // Waiting, and the Watch gave no reason.
        #expect(rows["book-alice"]?.status == "210 MB · Waiting to download")
        // Not on the Watch, and its size unknown: nothing to say.
        #expect(rows["book-peter"]?.status == "")
        #expect(page.rows.allSatisfy { $0.warning == nil })
        let controls = rows.mapValues { $0.control }
        #expect(controls == [
            "book-time-machine": .onWatch, "book-dracula": .downloading(fraction: 0.42), "book-alice": .waiting,
            "book-peter": .add,
        ])
    }

    @Test("Remove is offered for a book wanted here, and for one the Watch has anyway")
    func switches() {
        let state = watchState(status: LinkSamples.watchStatus, keepAtMost: 8_000_000_000) {
            $0.keep("book-peter")
        }
        let rows = Dictionary(uniqueKeysWithValues:
            WatchAddBooks(state: state, library: PageBooks.library).rows.map { ($0.id, $0.isOn) })
        #expect(rows == [
            "book-time-machine": true, "book-dracula": true, "book-alice": true, "book-peter": true,
        ])
        let none = WatchAddBooks(state: watchState(status: nil), library: PageBooks.library)
        #expect(none.rows.allSatisfy { !$0.isOn })
    }

    @Test("a book the Watch could not fetch is still wanted, with the warning under it")
    func needsAttention() {
        var status = LinkSamples.watchStatus
        status.books[1].state = .init(rawValue: "needsAttention")
        let row = WatchAddBooks.row(for: PageBooks.dracula, state: watchState(status: status))
        #expect(row.isOn)
        #expect(row.control == .attention)
        #expect(row.status == "3.2 GB")
        #expect(row.warning == "Couldn't download. Open Issa Reader on your Watch to see why.")
        #expect(row.note == nil)
    }

    @Test("a book that will push another off the Watch says so, quietly")
    func displaces() {
        // 640 MB is on the Watch, and Alice is waiting with 210 MB: 850 MB
        // of a 1 GB limit. Peter and Wendy at 400 MB fits, but not beside
        // them.
        var status = LinkSamples.watchStatus
        status.books.remove(at: 1)
        let peter = PageBooks.book("book-peter", "Peter and Wendy", readaloudBytes: 400_000_000)
        let state = watchState(status: status, keepAtMost: 1_000_000_000) {
            $0.keep("book-peter", bytes: 400_000_000)
        }
        let row = WatchAddBooks.row(for: peter, state: state)
        #expect(row.isOn)
        #expect(row.control == .waitingForWatch)
        #expect(row.status == "400 MB · Waiting for your Watch")
        #expect(row.warning == nil)
        #expect(row.note == "To make room, the Watch will remove the book you opened longest ago.")
        #expect(state.desired.books == ["book-peter"], "a book that fits by displacing was not asked for")

        // Not added, there is nothing to warn of.
        let off = WatchAddBooks.row(for: peter, state: watchState(status: status, keepAtMost: 1_000_000_000))
        #expect(!off.isOn)
        #expect(off.note == nil)
        // And once it is on the Watch, the room has been made.
        status.books.append(WatchBookStatus(
            id: "book-peter", title: "Peter and Wendy", bytes: 400_000_000, state: .onWatch, fraction: 1))
        let there = WatchAddBooks.row(for: peter, state: watchState(status: status, keepAtMost: 1_000_000_000))
        #expect(there.note == nil)
        #expect(there.status == "400 MB · On your Watch")
    }

    @Test("the Watch's own size for a book is the one shown")
    func theWatchsSize() {
        var status = LinkSamples.watchStatus
        status.books[0].bytes = 655_000_000
        let row = WatchAddBooks.row(for: PageBooks.timeMachine, state: watchState(status: status))
        #expect(row.status == "655 MB · On your Watch")
    }
}

/// The button at the end of each row on the Add books page, the same one
/// on a book's own screen, and the line under the title that goes with it.
@Suite("What stands at the end of a book's row on the Add books page")
struct WatchAddBooksControlTests {
    static func status(_ state: WatchBookStatus.State, fraction: Double = 0, offWiFi: Bool? = nil) -> WatchStatus {
        WatchStatus(
            signedIn: true,
            books: [WatchBookStatus(
                id: "book-time-machine", title: "The Time Machine", bytes: 640_000_000, state: state,
                fraction: fraction, offWiFi: offWiFi)],
            usedBytes: 0)
    }

    static func row(
        _ status: WatchStatus?, keepAtMost: Int64 = 8_000_000_000, _ change: (inout PhoneBridgeState) -> Void = { _ in },
    ) -> WatchAddBooks.Row {
        WatchAddBooks.row(for: PageBooks.timeMachine, state: watchState(status: status, keepAtMost: keepAtMost, change))
    }

    @Test("not asked for and not on the Watch: Add, and the size alone")
    func add() {
        let row = Self.row(WatchStatus(signedIn: true))
        #expect(row.control == .add)
        #expect(row.status == "640 MB")
        #expect(!row.isOn)
        #expect(row.warning == nil && row.note == nil)
    }

    @Test("asked for, and the Watch has not said it heard: waiting for the Watch")
    func waitingForWatch() {
        let row = Self.row(WatchStatus(signedIn: true)) { $0.keep("book-time-machine", bytes: 640_000_000) }
        #expect(row.control == .waitingForWatch)
        #expect(row.status == "640 MB · Waiting for your Watch")
        #expect(row.isOn)
        // Before the Watch has said anything at all, the same.
        #expect(Self.row(nil) { $0.keep("book-time-machine", bytes: 640_000_000) }.control == .waitingForWatch)
    }

    @Test("waiting on the Watch: for Wi-Fi where the Watch said it is off it, otherwise to download")
    func waiting() {
        let offWiFi = Self.row(Self.status(.waiting, offWiFi: true))
        #expect(offWiFi.control == .waiting)
        #expect(offWiFi.status == "640 MB · Waiting for Wi-Fi")
        #expect(Self.row(Self.status(.waiting, offWiFi: false)).status == "640 MB · Waiting to download")
        // A Watch from before 1.11.0 (80) says nothing of Wi-Fi: no reason is claimed.
        #expect(Self.row(Self.status(.waiting)).status == "640 MB · Waiting to download")
        #expect(offWiFi.isOn)
    }

    @Test("downloading: a ring as far as it has got, and the percentage")
    func downloading() {
        let row = Self.row(Self.status(.downloading, fraction: 0.42))
        #expect(row.control == .downloading(fraction: 0.42))
        #expect(row.status == "640 MB · Downloading · 42%")
        #expect(Self.row(Self.status(.downloading, fraction: 0.29)).status == "640 MB · Downloading · 29%")
        #expect(row.isOn)
    }

    @Test("paused on the Watch: the ring where it stopped")
    func paused() {
        let row = Self.row(Self.status(.paused, fraction: 0.5))
        #expect(row.control == .paused(fraction: 0.5))
        #expect(row.status == "640 MB · Paused")
    }

    @Test("on the Watch: a tick")
    func onWatch() {
        let row = Self.row(Self.status(.onWatch, fraction: 1))
        #expect(row.control == .onWatch)
        #expect(row.status == "640 MB · On your Watch")
        #expect(row.isOn)
    }

    @Test("a book that cannot arrive: the warning, whether the Watch found it or the iPhone did")
    func attention() {
        let sentence = "Couldn't download. Open Issa Reader on your Watch to see why."
        for state in [WatchBookStatus.State.failed, .init(rawValue: "needsAttention")] {
            let row = Self.row(Self.status(state))
            #expect(row.control == .attention)
            #expect(row.status == "640 MB", "the warning says it, once")
            #expect(row.warning == sentence)
            #expect(row.isOn)
        }
        // Larger than Keep at most: held on the iPhone, never asked for.
        let held = Self.row(WatchStatus(signedIn: true), keepAtMost: 500_000_000) {
            $0.keep("book-time-machine", bytes: 640_000_000)
        }
        #expect(held.control == .attention)
        #expect(held.warning?.hasPrefix("The Time Machine is 640 MB, more than your Keep at most setting") == true)
        #expect(held.isOn)
    }

    @Test("a state a later Watch names: on the Watch's list, and nothing more claimed")
    func unknownState() {
        let row = Self.row(Self.status(.init(rawValue: "verifying"), fraction: 0.9))
        #expect(row.control == .waitingForWatch)
        #expect(row.isOn)
        #expect(row.warning == nil)
    }

    @Test("a book just removed can be added again at once, before the Watch has said it is gone")
    func removed() {
        let row = Self.row(Self.status(.downloading, fraction: 0.42)) { $0.remove("book-time-machine") }
        #expect(row.control == .add)
        #expect(!row.isOn)
        #expect(row.status == "640 MB")
    }

    @Test("only a book on its way has the page ask the Watch how it is getting on")
    func inFlight() {
        let moving: [WatchAddBooks.Row.Control] = [
            .waitingForWatch, .waiting, .downloading(fraction: 0.1), .paused(fraction: 0.1),
        ]
        let still: [WatchAddBooks.Row.Control] = [.add, .onWatch, .attention]
        #expect(moving.allSatisfy { $0.isInFlight })
        #expect(!still.contains { $0.isInFlight })
    }

    @Test("the words are the design's")
    func words() {
        #expect(PhoneWatchCopy.addBooksNote
            == "Add a book and your Watch downloads it over Wi-Fi. It starts straight away while Issa Reader is "
            + "open on the Watch; otherwise the Watch fetches it when it can. Remove it here, or on the Watch.")
        #expect(!PhoneWatchCopy.addBooksNote.lowercased().contains("charg"))
        #expect(PhoneWatchCopy.addToWatch == "Add to Apple Watch")
        #expect(PhoneWatchCopy.removeFromWatch == "Remove from Apple Watch")
        #expect(PhoneWatchCopy.remove == "Remove")
        #expect(PhoneWatchCopy.onAppleWatch == "On Apple Watch")
        #expect(PhoneWatchCopy.onYourWatch == "On your Watch")
        #expect(PhoneWatchCopy.waitingForWatch == "Waiting for your Watch")
        #expect(PhoneWatchCopy.waitingForWiFi == "Waiting for Wi-Fi")
        #expect(PhoneWatchCopy.waitingToDownload == "Waiting to download")
        #expect(PhoneWatchCopy.downloading(0.42) == "Downloading · 42%")
        #expect(PhoneWatchCopy.paused == "Paused")
        #expect(PhoneWatchCopy.currentlyReading == "Currently reading")
        #expect(PhoneWatchCopy.allBooks == "All books")
    }

    /// The status a 1.11.0 (79) Watch sends has no word on Wi-Fi, and the
    /// one a 1.11.0 (80) Watch sends off Wi-Fi does: both are read here.
    @Test("an older Watch's waiting book is waiting to download, and a newer one's off Wi-Fi is waiting for Wi-Fi")
    func waitingFromTheFixtures() throws {
        let alice = PageBooks.alice
        let older = try StatusReply(propertyList: WatchLinkFixtureTests.fixture("status-reply"))
        #expect(older.status.books.first { $0.id == alice.uuid }?.offWiFi == nil)
        #expect(WatchAddBooks.row(for: alice, state: watchState(status: older.status)).status
            == "210 MB · Waiting to download")
        let newer = try StatusReply(propertyList: WatchLinkFixtureTests.fixture("status-off-wifi"))
        #expect(newer.status.books.first { $0.id == alice.uuid }?.offWiFi == true)
        #expect(WatchAddBooks.row(for: alice, state: watchState(status: newer.status)).status
            == "210 MB · Waiting for Wi-Fi")
    }
}
