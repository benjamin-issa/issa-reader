import Foundation
import Testing

@testable import IssaWatchCore

/// A screen in a stack, as the Watch app's routes stand in these tests: two
/// of them are the destinations, and the player carries how it was opened,
/// as the app's does.
enum TestRoute: Hashable {
    case settings
    case cleanup
    case onWatch
    case library
    case code
    case phoneNowPlaying
    case player(String, autoplay: Bool)

    static func screen(_ route: TestRoute) -> WatchListeningRoute.Destination? {
        switch route {
        case .phoneNowPlaying: .phoneNowPlaying
        case let .player(bookID, _): .watchPlayer(bookID: bookID)
        default: nil
        }
    }

    /// As the app makes them: a player it opens by itself never plays.
    static func make(_ destination: WatchListeningRoute.Destination) -> TestRoute {
        switch destination {
        case .phoneNowPlaying: .phoneNowPlaying
        case let .watchPlayer(bookID): .player(bookID, autoplay: false)
        }
    }
}

@Suite("What the Watch counts as playing")
struct ListeningNowTests {
    static let now = Date(timeIntervalSince1970: 1_796_500_000)
    /// Said two minutes before `now`.
    static let phone = PhoneNowPlaying(bookID: "book-time-machine", title: "The Time Machine", at: 1_796_499_880)

    static func resolve(
        watch: String? = nil, sounding: Bool = false, busy: Bool = false,
        phone: PhoneNowPlaying? = nil, startedSecondsAgo: TimeInterval? = nil, now: Date = now,
    ) -> ListeningNow {
        ListeningNow.resolve(
            watchBookID: watch, watchIsSounding: sounding, watchIsBusy: busy, phone: phone,
            phoneStartedAudioAt: startedSecondsAgo.map { now.addingTimeInterval(-$0) }, now: now)
    }

    @Test("nothing, with nothing open and nothing said")
    func nothing() {
        #expect(Self.resolve() == .nothing)
        #expect(Self.resolve(watch: "book-dracula") == .nothing, "a book open and quiet is not playing")
    }

    @Test("the Watch's book sounding, and the iPhone's: the Watch's")
    func theWatchsOwnBookFirst() {
        #expect(Self.resolve(watch: "book-dracula", sounding: true) == .watch(bookID: "book-dracula"))
        #expect(Self.resolve(watch: "book-dracula", sounding: true, phone: Self.phone, startedSecondsAgo: 5)
            == .watch(bookID: "book-dracula"))
    }

    @Test("a speaker question, Play waiting on the audio or a hand-off is the Watch busy, over the iPhone")
    func busy() {
        #expect(Self.resolve(watch: "book-dracula", busy: true) == .watchBusy(bookID: "book-dracula"))
        #expect(Self.resolve(watch: "book-dracula", busy: true, phone: Self.phone) == .watchBusy(bookID: "book-dracula"))
        #expect(Self.resolve(watch: "book-dracula", sounding: true, busy: true) == .watch(bookID: "book-dracula"))
        #expect(Self.resolve(busy: true) == .nothing, "busy with no book open")
    }

    @Test("the iPhone, for as long as its word is believed: 25 minutes, as the row")
    func thePhone() {
        #expect(Self.resolve(phone: Self.phone) == .phone)
        let said = Self.phone.confirmed(at: Self.now)
        #expect(Self.resolve(phone: said, now: Self.now.addingTimeInterval(25 * 60)) == .phone)
        #expect(Self.resolve(phone: said, now: Self.now.addingTimeInterval(25 * 60 + 1)) == .nothing)
        #expect(Self.resolve(phone: PhoneNowPlaying(bookID: "b", title: "B")) == .nothing, "said with no time")
    }

    @Test("watchOS's word that the iPhone started is the iPhone for 90 seconds, and no longer")
    func watchOSsWord() {
        #expect(ListeningNow.startedAudioBelievedFor == 90)
        #expect(Self.resolve(startedSecondsAgo: 0) == .phone)
        #expect(Self.resolve(startedSecondsAgo: 90) == .phone)
        #expect(Self.resolve(startedSecondsAgo: 91) == .nothing)
    }

    /// The iPhone tells a start only once it has held for a moment, so its
    /// last context can still be the one from before the book started.
    @Test("a context naming nothing does not take back watchOS's word inside its 90 seconds")
    func aStaleStopDoesNotCancel() {
        #expect(Self.resolve(phone: nil, startedSecondsAgo: 30) == .phone)
        let old = Self.phone.confirmed(at: Self.now.addingTimeInterval(-3600))
        #expect(Self.resolve(phone: old, startedSecondsAgo: 30) == .phone)
    }

    @Test("Playing on iPhone shows on watchOS's word alone, with no book under it")
    func untitledRowOnWatchOSsWord() {
        let started = Self.now.addingTimeInterval(-10)
        #expect(PhoneNowPlayingRow.resolve(nil, startedAudioAt: started, now: Self.now)
            == PhoneNowPlayingRow(bookTitle: nil))
        #expect(PhoneNowPlayingRow.resolve(Self.phone, startedAudioAt: started, now: Self.now)
            == PhoneNowPlayingRow(bookTitle: "The Time Machine"), "the iPhone's own word names the book")
        #expect(PhoneNowPlayingRow.resolve(nil, startedAudioAt: Self.now.addingTimeInterval(-91), now: Self.now) == nil)
        #expect(PhoneNowPlayingRow.resolve(nil, startedAudioAt: nil, now: Self.now) == nil)
    }
}

@Suite("When what is playing moves the screen")
struct WatchListeningRouteResolveTests {
    typealias Route = WatchListeningRoute

    static func resolve(
        _ listening: ListeningNow, at moment: Route.Moment, moved: Bool = false, link: Bool = false,
    ) -> Route.Destination? {
        Route.resolve(listening, at: moment, wearerHasMoved: moved, linkJustOpened: link)
    }

    @Test("the iPhone is Now Playing, the Watch's book its player, and busy or nothing is nowhere")
    func destinations() {
        #expect(Route.destination(for: .phone) == .phoneNowPlaying)
        #expect(Route.destination(for: .watch(bookID: "b")) == .watchPlayer(bookID: "b"))
        #expect(Route.destination(for: .watchBusy(bookID: "b")) == nil)
        #expect(Route.destination(for: .nothing) == nil)
    }

    @Test("every return to the front goes, whatever the wearer did before")
    func activation() {
        #expect(Self.resolve(.phone, at: .activation) == .phoneNowPlaying)
        #expect(Self.resolve(.phone, at: .activation, moved: true) == .phoneNowPlaying)
        #expect(Self.resolve(.watch(bookID: "b"), at: .activation) == .watchPlayer(bookID: "b"))
        #expect(Self.resolve(.nothing, at: .activation) == nil)
        #expect(Self.resolve(.watchBusy(bookID: "b"), at: .activation) == nil)
    }

    @Test("watchOS's word that the iPhone started goes, over a wearer who has moved")
    func phoneStartedAudio() {
        #expect(Self.resolve(.phone, at: .phoneStartedAudio, moved: true) == .phoneNowPlaying)
        #expect(Self.resolve(.watch(bookID: "b"), at: .phoneStartedAudio) == .watchPlayer(bookID: "b"))
    }

    @Test("a link just opened is not routed over, whichever arrives first")
    func theLatch() {
        #expect(Self.resolve(.phone, at: .activation, link: true) == nil)
        #expect(Self.resolve(.phone, at: .phoneStartedAudio, link: true) == nil)
        #expect(Self.resolve(.phone, at: .change(from: .nothing), link: true) == nil)
    }

    @Test("late word goes for a wearer who has not moved, and not for one who has")
    func lateWord() {
        #expect(Self.resolve(.phone, at: .change(from: .nothing)) == .phoneNowPlaying)
        #expect(Self.resolve(.phone, at: .change(from: .nothing), moved: true) == nil)
    }

    @Test("the iPhone stopping never pops Now Playing")
    func thePhoneStopping() {
        #expect(Self.resolve(.nothing, at: .change(from: .phone)) == nil)
    }

    @Test("the Watch's book stopping never moves the screen, whatever else plays")
    func theWatchStopping() {
        #expect(Self.resolve(.nothing, at: .change(from: .watch(bookID: "b"))) == nil)
        #expect(Self.resolve(.phone, at: .change(from: .watch(bookID: "b"))) == nil)
        #expect(Self.resolve(.watch(bookID: "c"), at: .change(from: .watch(bookID: "b"))) == nil)
    }

    @Test("the Watch's book starting goes, from nothing, from the iPhone, and from starting itself")
    func theWatchStarting() {
        #expect(Self.resolve(.watch(bookID: "b"), at: .change(from: .nothing)) == .watchPlayer(bookID: "b"))
        #expect(Self.resolve(.watch(bookID: "b"), at: .change(from: .phone)) == .watchPlayer(bookID: "b"))
        #expect(Self.resolve(.watch(bookID: "b"), at: .change(from: .watchBusy(bookID: "b")))
            == .watchPlayer(bookID: "b"))
        #expect(Self.resolve(.watch(bookID: "c"), at: .change(from: .watchBusy(bookID: "b"))) == nil, "another book")
        #expect(Self.resolve(.phone, at: .change(from: .watchBusy(bookID: "b"))) == nil, "a hand-off answered")
        #expect(Self.resolve(.watchBusy(bookID: "b"), at: .change(from: .nothing)) == nil)
    }

    @Test("no change is no move")
    func noChange() {
        #expect(Self.resolve(.phone, at: .change(from: .phone)) == nil)
        #expect(Self.resolve(.watch(bookID: "b"), at: .change(from: .watch(bookID: "b"))) == nil)
    }
}

@Suite("How the stack of screens is changed to show it")
struct WatchListeningRoutePathTests {
    static func path(_ path: [TestRoute], to destination: WatchListeningRoute.Destination) -> [TestRoute]? {
        WatchListeningRoute.path(path, to: destination, screen: TestRoute.screen, make: TestRoute.make)
    }

    @Test("pushed over whatever is up")
    func pushed() {
        #expect(Self.path([], to: .phoneNowPlaying) == [.phoneNowPlaying])
        #expect(Self.path([.settings, .cleanup], to: .phoneNowPlaying) == [.settings, .cleanup, .phoneNowPlaying])
        #expect(Self.path([.code], to: .phoneNowPlaying) == [.code, .phoneNowPlaying], "a code screen too")
        #expect(Self.path([.library], to: .watchPlayer(bookID: "b")) == [.library, .player("b", autoplay: false)])
    }

    @Test("on top already, nothing changes")
    func onTop() {
        #expect(Self.path([.phoneNowPlaying], to: .phoneNowPlaying) == nil)
        #expect(Self.path([.settings, .player("b", autoplay: false)], to: .watchPlayer(bookID: "b")) == nil)
    }

    @Test("the same book's player is not pushed twice, however it was opened")
    func notTwice() {
        #expect(Self.path([.player("b", autoplay: true)], to: .watchPlayer(bookID: "b")) == nil)
        #expect(Self.path([.player("b", autoplay: true), .settings, .cleanup], to: .watchPlayer(bookID: "b"))
            == [.player("b", autoplay: true)])
    }

    @Test("lower down, the stack is cut back to it")
    func cutBack() {
        #expect(Self.path([.phoneNowPlaying, .player("b", autoplay: false)], to: .phoneNowPlaying)
            == [.phoneNowPlaying])
        #expect(Self.path([.player("b", autoplay: false), .phoneNowPlaying], to: .watchPlayer(bookID: "b"))
            == [.player("b", autoplay: false)])
    }

    @Test("another book's player in the stack is cut away below it, and the book's pushed")
    func anotherBooksPlayer() {
        #expect(Self.path([.library, .player("c", autoplay: true), .phoneNowPlaying], to: .watchPlayer(bookID: "b"))
            == [.library, .player("b", autoplay: false)])
        // Below the book's own: cut away with everything above it.
        #expect(Self.path([.player("c", autoplay: true), .player("b", autoplay: true)], to: .watchPlayer(bookID: "b"))
            == [.player("b", autoplay: false)])
        // Above the book's own: the stack is cut back to the book's.
        #expect(Self.path([.player("b", autoplay: true), .player("c", autoplay: true)], to: .watchPlayer(bookID: "b"))
            == [.player("b", autoplay: true)])
    }

    @Test("the iPhone's Now Playing goes over the Watch's player, which stays under it")
    func overThePlayer() {
        #expect(Self.path([.player("b", autoplay: true)], to: .phoneNowPlaying)
            == [.player("b", autoplay: true), .phoneNowPlaying])
    }
}

@Suite("The Finished screen and the news, held under what is playing")
struct WatchHeldSheetsTests {
    @Test("what is up is held, unread, and comes back when the wearer leaves the screen")
    func heldAndBack() {
        var held = WatchHeldSheets()
        held.hold(finishedBookID: "book-dracula", notice: .signedOut, under: .phoneNowPlaying)
        #expect(held.isHolding)
        #expect(held.shownFinished("book-dracula") == nil)
        #expect(held.shownNotice(.signedOut) == nil)

        held.pathChanged { $0 == .phoneNowPlaying }
        #expect(held.isHolding, "let go of while the screen is still up")
        held.pathChanged { _ in false }
        #expect(!held.isHolding)
        #expect(held.shownFinished("book-dracula") == "book-dracula")
        #expect(held.shownNotice(.signedOut) == .signedOut)
    }

    @Test("with nothing up, nothing is held, and a Finished screen that comes later shows")
    func nothingToHold() {
        var held = WatchHeldSheets()
        held.hold(finishedBookID: nil, notice: nil, under: .watchPlayer(bookID: "b"))
        #expect(!held.isHolding)
        #expect(held.shownFinished("b") == "b")
    }

    @Test("news that arrives once held is shown as it always is")
    func laterNews() {
        var held = WatchHeldSheets()
        held.hold(finishedBookID: "book-dracula", notice: nil, under: .phoneNowPlaying)
        #expect(held.shownNotice(.sessionEnded) == .sessionEnded)
        #expect(held.shownFinished("book-alice") == "book-alice")
    }

    @Test("held again under another screen, what was held stays held")
    func heldAgain() {
        var held = WatchHeldSheets()
        held.hold(finishedBookID: "book-dracula", notice: nil, under: .phoneNowPlaying)
        held.hold(finishedBookID: "book-dracula", notice: .signedOut, under: .watchPlayer(bookID: "b"))
        #expect(held.under == .watchPlayer(bookID: "b"))
        #expect(held.shownFinished("book-dracula") == nil)
        #expect(held.shownNotice(.signedOut) == nil)
    }
}

@Suite("Home's Playing on Watch row")
struct WatchPlayingRowTests {
    static func title(_ bookID: String) -> String? {
        ["book-dracula": "Dracula", "book-blank": " "][bookID]
    }

    @Test("shown while the Watch's book sounds, with the book under it")
    func shown() {
        #expect(WatchPlayingRow.title == "Playing on Watch")
        #expect(WatchPlayingRow.resolve(.watch(bookID: "book-dracula"), title: Self.title)
            == WatchPlayingRow(bookID: "book-dracula", bookTitle: "Dracula"))
        #expect(WatchPlayingRow.resolve(.watch(bookID: "book-blank"), title: Self.title)
            == WatchPlayingRow(bookID: "book-blank", bookTitle: nil))
    }

    @Test("and not while it is quiet, starting, or the iPhone plays")
    func notShown() {
        #expect(WatchPlayingRow.resolve(.nothing, title: Self.title) == nil)
        #expect(WatchPlayingRow.resolve(.phone, title: Self.title) == nil)
        #expect(WatchPlayingRow.resolve(.watchBusy(bookID: "book-dracula"), title: Self.title) == nil)
    }
}
