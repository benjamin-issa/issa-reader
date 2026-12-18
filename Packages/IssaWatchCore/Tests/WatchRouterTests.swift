import Foundation
import Testing

@testable import IssaWatchCore

/// The Watch app's side of the router, as `WatchAppModel` wires it: a stack
/// of screens, what is playing, the covers a screen lays over itself, the
/// two sheets, and a clock moved by hand.
@MainActor
final class RouterRig {
    var path: [TestRoute] = [] {
        didSet { if path != oldValue { router.pathChanged() } }
    }
    var listening = ListeningNow.nothing
    /// The questions, lists and sheets that are up.
    var covers: Set<String> = []
    /// Covers that do not close when asked.
    var stuck: Set<String> = []
    var finishedBookID: String?
    var notice: WatchNotice?
    var uptime: TimeInterval = 1000
    private(set) var closings = 0
    private(set) var moves = 0
    private(set) var nowPlayingShown = 0
    /// Asked to close, and closing at the next look: a sheet goes down over
    /// a moment, not at once.
    private var closing = false

    lazy var router = WatchRouter<TestRoute>(ports: .init(
        listening: { [unowned self] in self.listening },
        path: { [unowned self] in self.path },
        movePath: { [unowned self] next in
            self.moves += 1
            self.path = next
        },
        screen: TestRoute.screen, make: TestRoute.make,
        coversOpen: { [unowned self] in !self.covers.isEmpty },
        closeCovers: { [unowned self] in
            self.closings += 1
            self.closing = true
        },
        sheets: { [unowned self] in (self.finishedBookID, self.notice) },
        nowPlayingShown: { [unowned self] in self.nowPlayingShown += 1 },
        uptime: { [unowned self] in self.uptime },
        look: { [unowned self] in await self.lookedAt() }))

    private func lookedAt() async {
        await Task.yield()
        if closing {
            covers = covers.intersection(stuck)
            closing = false
        }
    }

    /// The route under way, if any, to its end.
    func settle() async {
        await router.pending?.value
    }

    /// A complication's link opened, as the app opens it: the book's player
    /// in place of whatever was up.
    func openLink(to bookID: String) {
        path = [.player(bookID, autoplay: false)]
        router.linkOpened()
    }

    /// The wearer goes to a screen.
    func wearerGoes(to route: TestRoute) {
        path.append(route)
        router.wearerMoved()
    }

    func wearerGoesBack() {
        path.removeLast()
        router.wearerMoved()
    }

    /// What the app's sheets show, held or not.
    var shownFinished: String? { router.held.shownFinished(finishedBookID) }
    var shownNotice: WatchNotice? { router.held.shownNotice(notice) }
}

@Suite("The Watch app goes to what is playing, event by event")
@MainActor
struct WatchRouterTests {
    @Test("coming to the front while the iPhone plays lands on Now Playing, over whatever was up")
    func comingToTheFront() async {
        let rig = RouterRig()
        rig.path = [.settings, .cleanup]
        rig.listening = .phone
        rig.router.cameToFront()
        await rig.settle()
        #expect(rig.path == [.settings, .cleanup, .phoneNowPlaying])
        #expect(rig.nowPlayingShown == 1, "the Watch's player was not asked to stand back")
    }

    @Test("every return to the front lands on it again, after a short dip too")
    func everyReturn() async {
        let rig = RouterRig()
        rig.listening = .phone
        rig.router.cameToFront()
        #expect(rig.path == [.phoneNowPlaying])
        rig.wearerGoesBack()
        rig.wearerGoes(to: .settings)
        // The wrist down for a moment, and up.
        rig.router.leftFront()
        rig.uptime += 1
        rig.router.cameToFront()
        #expect(rig.path == [.settings, .phoneNowPlaying])
    }

    @Test("a code screen is gone over like any other, and stays under")
    func overACode() {
        let rig = RouterRig()
        rig.path = [.code]
        rig.listening = .phone
        rig.router.cameToFront()
        #expect(rig.path == [.code, .phoneNowPlaying])
    }

    @Test("with nothing playing, or the Watch busy, the screen stays")
    func nothingPlaying() {
        let rig = RouterRig()
        rig.path = [.settings]
        rig.router.cameToFront()
        rig.listening = .watchBusy(bookID: "book-dracula")
        rig.router.leftFront()
        rig.router.cameToFront()
        #expect(rig.path == [.settings])
        #expect(rig.moves == 0)
    }

    // MARK: - A link from a complication

    @Test("a link, then the app coming to the front: the book tapped stays, and the next return shows Now Playing")
    func linkThenActivation() {
        let rig = RouterRig()
        rig.listening = .phone
        rig.openLink(to: "book-dracula")
        rig.uptime += 0.5
        rig.router.cameToFront()
        #expect(rig.path == [.player("book-dracula", autoplay: false)])
        // The iPhone's word arriving late, within the same visit.
        rig.uptime += 1
        rig.router.listeningMayHaveChanged()
        rig.listening = .nothing
        rig.router.listeningMayHaveChanged()
        rig.listening = .phone
        rig.router.listeningMayHaveChanged()
        #expect(rig.path == [.player("book-dracula", autoplay: false)], "routed over the book tapped")
        #expect(rig.nowPlayingShown == 0)

        rig.router.leftFront()
        rig.uptime += 60
        rig.router.cameToFront()
        #expect(rig.path == [.player("book-dracula", autoplay: false), .phoneNowPlaying])
    }

    @Test("the app coming to the front, then a link: the link's book replaces what was routed, and nothing routes over it")
    func activationThenLink() {
        let rig = RouterRig()
        rig.listening = .phone
        rig.router.cameToFront()
        #expect(rig.path == [.phoneNowPlaying])
        rig.uptime += 0.4
        rig.openLink(to: "book-alice")
        #expect(rig.path == [.player("book-alice", autoplay: false)])
        rig.listening = .nothing
        rig.router.listeningMayHaveChanged()
        rig.listening = .phone
        rig.router.listeningMayHaveChanged()
        rig.router.phoneStartedAudio()
        #expect(rig.path == [.player("book-alice", autoplay: false)])
    }

    @Test("a link while a route waits on a cover drops the route")
    func linkWhileWaiting() async {
        let rig = RouterRig()
        rig.path = [.onWatch]
        rig.covers = ["onWatch.remove"]
        rig.listening = .phone
        rig.router.cameToFront()
        #expect(rig.router.pending != nil)
        rig.openLink(to: "book-dracula")
        await rig.settle()
        #expect(rig.path == [.player("book-dracula", autoplay: false)])
        #expect(rig.nowPlayingShown == 0)
    }

    @Test("a link counts only for the moment after it: one opened long before is no latch")
    func latchIsAMoment() {
        let rig = RouterRig()
        rig.openLink(to: "book-dracula")
        rig.uptime += WatchRouter<TestRoute>.linkLatch + 0.1
        rig.listening = .phone
        rig.router.cameToFront()
        #expect(rig.path == [.player("book-dracula", autoplay: false), .phoneNowPlaying])
    }

    // MARK: - Changes while in front

    @Test("late word opens Now Playing for a wearer who has not moved")
    func lateWord() {
        let rig = RouterRig()
        rig.router.cameToFront()
        rig.listening = .phone
        rig.router.listeningMayHaveChanged()
        #expect(rig.path == [.phoneNowPlaying])
    }

    @Test("but not for one who has")
    func lateWordAfterAMove() {
        let rig = RouterRig()
        rig.router.cameToFront()
        rig.wearerGoes(to: .settings)
        rig.listening = .phone
        rig.router.listeningMayHaveChanged()
        #expect(rig.path == [.settings])
    }

    @Test("a model's own moves are not the wearer's")
    func modelMovesAreNotMoves() {
        let rig = RouterRig()
        rig.router.cameToFront()
        rig.listening = .phone
        rig.router.listeningMayHaveChanged()
        #expect(rig.path == [.phoneNowPlaying])
        rig.listening = .watch(bookID: "book-dracula")
        rig.router.listeningMayHaveChanged()
        #expect(rig.path == [.phoneNowPlaying, .player("book-dracula", autoplay: false)])
    }

    @Test("nothing moves while the app is not in front, and the next return goes")
    func notInFront() {
        let rig = RouterRig()
        rig.router.listeningMayHaveChanged()
        rig.listening = .phone
        rig.router.listeningMayHaveChanged()
        #expect(rig.path.isEmpty)
        rig.router.cameToFront()
        #expect(rig.path == [.phoneNowPlaying])
    }

    @Test("the iPhone stopping never pops Now Playing")
    func thePhoneStopping() {
        let rig = RouterRig()
        rig.listening = .phone
        rig.router.cameToFront()
        rig.listening = .nothing
        rig.router.listeningMayHaveChanged()
        #expect(rig.path == [.phoneNowPlaying])
        #expect(rig.moves == 1)
    }

    // MARK: - The Watch's own book

    @Test("the Watch's book sounding opens its player, over the iPhone's")
    func theWatchsBook() {
        let rig = RouterRig()
        rig.path = [.settings]
        rig.listening = .watch(bookID: "book-alice")
        rig.router.cameToFront()
        #expect(rig.path == [.settings, .player("book-alice", autoplay: false)])
        #expect(rig.nowPlayingShown == 0)
    }

    @Test("the iPhone starting while the Watch plays opens the Watch's player")
    func phoneStartsOverTheWatch() {
        let rig = RouterRig()
        rig.listening = .watch(bookID: "book-alice")
        rig.router.phoneStartedAudio()
        #expect(rig.path == [.player("book-alice", autoplay: false)])
    }

    @Test("a second player for the same book is never pushed")
    func noSecondPlayer() {
        let rig = RouterRig()
        rig.path = [.player("book-alice", autoplay: true)]
        rig.listening = .watch(bookID: "book-alice")
        rig.router.cameToFront()
        rig.router.phoneStartedAudio()
        #expect(rig.path == [.player("book-alice", autoplay: true)])
        #expect(rig.moves == 0)
        // Gone to Settings from the player, and back to the front.
        rig.wearerGoes(to: .settings)
        rig.router.leftFront()
        rig.router.cameToFront()
        #expect(rig.path == [.player("book-alice", autoplay: true)])
    }

    // MARK: - Sheets and covers

    @Test("a sheet up as the app is routed is held, and comes back unread when the wearer leaves")
    func heldSheet() {
        let rig = RouterRig()
        rig.finishedBookID = "book-dracula"
        rig.notice = .sessionEnded
        rig.listening = .phone
        rig.router.cameToFront()
        #expect(rig.path == [.phoneNowPlaying])
        #expect(rig.shownFinished == nil)
        #expect(rig.shownNotice == nil)

        // Back again while Now Playing is still up: still held.
        rig.router.leftFront()
        rig.router.cameToFront()
        #expect(rig.shownFinished == nil)

        rig.wearerGoesBack()
        #expect(rig.shownFinished == "book-dracula")
        #expect(rig.shownNotice == .sessionEnded)
        // Never read: the app's own state is as it was.
        #expect(rig.finishedBookID == "book-dracula")
        #expect(rig.notice == .sessionEnded)
    }

    @Test("a sheet over the screen routed to is held though the stack does not change")
    func heldOverTheSameScreen() {
        let rig = RouterRig()
        rig.path = [.phoneNowPlaying]
        rig.notice = .signedOut
        rig.listening = .phone
        rig.router.cameToFront()
        #expect(rig.moves == 0)
        #expect(rig.shownNotice == nil)
    }

    @Test("a question or a list open is closed first, and the stack changed once it has")
    func coversFirst() async {
        let rig = RouterRig()
        rig.path = [.onWatch]
        rig.covers = ["onWatch.remove"]
        rig.listening = .phone
        rig.router.cameToFront()
        #expect(rig.closings == 1)
        #expect(rig.path == [.onWatch], "pushed under a sheet still going down")
        await rig.settle()
        #expect(rig.covers.isEmpty)
        #expect(rig.path == [.onWatch, .phoneNowPlaying])
        #expect(rig.closings == 1)
    }

    @Test("a cover that does not close is asked once more, and then the stack changes regardless")
    func stuckCover() async {
        let rig = RouterRig()
        rig.covers = ["settings.signOut"]
        rig.stuck = ["settings.signOut"]
        rig.listening = .phone
        rig.router.cameToFront()
        await rig.settle()
        #expect(rig.closings == 2)
        #expect(rig.path == [.phoneNowPlaying])
    }

    @Test("leaving the front drops a route waiting on a cover, and lets go of what it held")
    func leavingDropsTheRoute() async {
        let rig = RouterRig()
        rig.covers = ["player.list"]
        rig.finishedBookID = "book-dracula"
        rig.listening = .watch(bookID: "book-alice")
        rig.router.cameToFront()
        #expect(rig.shownFinished == nil)
        rig.router.leftFront()
        await rig.settle()
        #expect(rig.path.isEmpty)
        #expect(rig.shownFinished == "book-dracula")
    }

    @Test("one route at a time: the newest, whichever said it")
    func oneAtATime() async {
        let rig = RouterRig()
        rig.covers = ["onWatch.remove"]
        rig.listening = .phone
        rig.router.cameToFront()
        rig.listening = .watch(bookID: "book-alice")
        rig.router.phoneStartedAudio()
        await rig.settle()
        #expect(rig.path == [.player("book-alice", autoplay: false)])
        #expect(rig.moves == 1)
    }
}
