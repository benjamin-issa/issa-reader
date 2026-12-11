import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

@Suite("What a download looks like on the Watch")
struct DownloadPresentationTests {
    typealias Conditions = DownloadPresentation.Conditions

    static let onWiFiCharging = Conditions(isOnWiFi: true, isCharging: true, idle: 0)
    static let size: Int64 = 640_000_000
    static let fetching = DownloadManager.State.downloading(
        fractionCompleted: 0.42, bytesWritten: 270_000_000, totalBytes: 640_000_000)

    static func make(
        _ state: DownloadManager.State?, onWatch: Bool = false, stall: StalledDownloads.Reason? = nil,
        _ conditions: Conditions = DownloadPresentationTests.onWiFiCharging,
    ) -> DownloadPresentation? {
        DownloadPresentation.make(
            state: state, isOnWatch: onWatch, expectedBytes: size, stall: stall, conditions: conditions)
    }

    // MARK: - The four states

    @Test("Downloading: bytes are arriving over Wi-Fi")
    func downloading() {
        #expect(Self.make(Self.fetching)
            == .downloading(fraction: 0.42, writtenBytes: 270_000_000, totalBytes: 640_000_000))
        // The same off the charger, while bytes keep coming.
        let onBattery = Conditions(isOnWiFi: true, isCharging: false, idle: 3)
        #expect(Self.make(Self.fetching, onBattery)
            == .downloading(fraction: 0.42, writtenBytes: 270_000_000, totalBytes: 640_000_000))
    }

    @Test("a download just asked for is Downloading at nothing, with the catalogue's size")
    func queued() {
        #expect(Self.make(.queued) == .downloading(fraction: 0, writtenBytes: 0, totalBytes: Self.size))
        // A transfer that has not learnt its length shows the catalogue's.
        let unsized = DownloadManager.State.downloading(fractionCompleted: 0, bytesWritten: 1_000, totalBytes: -1)
        #expect(Self.make(unsized) == .downloading(fraction: 0, writtenBytes: 1_000, totalBytes: Self.size))
    }

    @Test("Waiting: the Watch is off Wi-Fi")
    func waitingOffWiFi() {
        let offWiFi = Conditions(isOnWiFi: false, isCharging: true, idle: 0)
        #expect(Self.make(Self.fetching, offWiFi) == .waiting)
        #expect(Self.make(.queued, offWiFi) == .waiting)
    }

    /// Neither download waits for the charger now. Off it, the system gives
    /// a transfer less of its time, and the screen says so rather than
    /// claiming it waits for power.
    @Test("Slow: nothing has arrived for twenty seconds and the Watch is not charging")
    func slowOffTheCharger() {
        #expect(Self.make(Self.fetching, Conditions(isOnWiFi: true, isCharging: false, idle: 19.9))
            == .downloading(fraction: 0.42, writtenBytes: 270_000_000, totalBytes: 640_000_000))
        #expect(Self.make(Self.fetching, Conditions(isOnWiFi: true, isCharging: false, idle: 20))
            == .slow(fraction: 0.42, writtenBytes: 270_000_000, totalBytes: 640_000_000))
        #expect(Self.make(.queued, Conditions(isOnWiFi: true, isCharging: false, idle: 45))
            == .slow(fraction: 0, writtenBytes: 0, totalBytes: Self.size))
        // Off Wi-Fi as well: the one thing it does wait for.
        #expect(Self.make(Self.fetching, Conditions(isOnWiFi: false, isCharging: false, idle: 45)) == .waiting)
        // On the charger and on Wi-Fi, silence is only a slow server.
        #expect(Self.make(Self.fetching, Conditions(isOnWiFi: true, isCharging: true, idle: 600))
            == .downloading(fraction: 0.42, writtenBytes: 270_000_000, totalBytes: 640_000_000))
        // Nobody was timing it: not known to be stalled.
        #expect(Self.make(Self.fetching, Conditions(isOnWiFi: true, isCharging: false, idle: nil))
            == .downloading(fraction: 0.42, writtenBytes: 270_000_000, totalBytes: 640_000_000))
        #expect(DownloadPresentation.stallAfter == 20)
    }

    /// The slow screen is only ever drawn with the app open: the stall clock
    /// runs on the in-front tick. "It's faster with Issa Reader open" told
    /// the wearer to do what they were doing.
    @Test("Slow says it will finish, and to keep the app open, not to open it")
    func slowWords() {
        #expect(DownloadPresentation.slowHeading == "Downloading slowly")
        #expect(DownloadPresentation.slowText == "It will finish on its own. Keep Issa Reader open to hurry it along.")
        for words in [DownloadPresentation.slowHeading, DownloadPresentation.slowText] {
            #expect(!words.lowercased().contains("charg"))
            #expect(!words.contains("faster with Issa Reader open"))
        }
    }

    /// A Watch woken in the background builds its status before the network
    /// has said where it is. Taken for Wi-Fi, a book the system was holding
    /// back was told to the iPhone as downloading.
    @Test("Waiting, not Downloading, while the Watch has not heard whether it is on Wi-Fi")
    func waitingWhileWiFiIsUnknown() {
        let unknown = Conditions(isOnWiFi: nil, isCharging: false, idle: nil)
        #expect(Self.make(.queued, unknown) == .waiting)
        #expect(Self.make(Self.fetching, unknown) == .waiting)
        // Paused is the wearer's, whatever the network.
        #expect(Self.make(.paused(fractionCompleted: 0.42), unknown) == .paused(fraction: 0.42))
        #expect(Self.make(nil, onWatch: true, unknown) == .readyOffline)
    }

    @Test("Ready offline: the archive is in place, whatever the download manager remembers")
    func readyOffline() {
        #expect(Self.make(nil, onWatch: true) == .readyOffline)
        #expect(Self.make(.finished) == .readyOffline)
        #expect(Self.make(Self.fetching, onWatch: true) == .readyOffline)
        #expect(Self.make(.failed("anything"), onWatch: true, stall: .failed("anything")) == .readyOffline)
    }

    @Test("Not enough room: refused before it began")
    func notEnoughRoomBeforeStarting() {
        let stall = StalledDownloads.Reason.noRoom(needed: 640_000_000, free: 310_000_000)
        #expect(Self.make(nil, stall: stall) == .notEnoughRoom(needed: 640_000_000, free: 310_000_000))
    }

    @Test("Not enough room: the same screen when room runs out part-way")
    func notEnoughRoomPartWay() {
        let stall = StalledDownloads.Reason.noRoom(needed: 370_000_000, free: 40_000_000)
        #expect(Self.make(.failed("The operation couldn’t be completed."), stall: stall)
            == .notEnoughRoom(needed: 370_000_000, free: 40_000_000))
    }

    // MARK: - Where the buttons lead

    @Test("Pause leaves the ring where it stopped")
    func paused() {
        #expect(Self.make(.paused(fractionCompleted: 0.42)) == .paused(fraction: 0.42))
        // Paused is the wearer's doing: it is not waiting, wherever the Watch is.
        #expect(Self.make(.paused(fractionCompleted: 0.42), Conditions(isOnWiFi: false, isCharging: false, idle: 99))
            == .paused(fraction: 0.42))
    }

    @Test("a failure keeps its reason, from the download manager or, after a relaunch, from the list")
    func failed() {
        #expect(Self.make(.failed("The server returned 500.")) == .failed("The server returned 500."))
        #expect(Self.make(nil, stall: .failed("The server returned 500.")) == .failed("The server returned 500."))
    }

    @Test("a download under way again is no longer whatever stopped it before")
    func restarted() {
        let stall = StalledDownloads.Reason.noRoom(needed: 1, free: 0)
        #expect(Self.make(Self.fetching, stall: stall)
            == .downloading(fraction: 0.42, writtenBytes: 270_000_000, totalBytes: 640_000_000))
    }

    @Test("no download and no book is nothing to show")
    func nothing() {
        #expect(Self.make(nil) == nil)
    }

    @Test("which states are in hand, and which need the wearer")
    func kinds() {
        let inFlight: [DownloadPresentation] = [
            .downloading(fraction: 0, writtenBytes: 0, totalBytes: 0), .slow(fraction: 0, writtenBytes: 0, totalBytes: 0),
            .waiting, .paused(fraction: 0),
        ]
        let stopped: [DownloadPresentation] = [.notEnoughRoom(needed: 1, free: 0), .failed("x")]
        #expect(inFlight.allSatisfy { $0.isInFlight && !$0.needsAttention })
        #expect(stopped.allSatisfy { !$0.isInFlight && $0.needsAttention })
        #expect(!DownloadPresentation.readyOffline.isInFlight)
        #expect(!DownloadPresentation.readyOffline.needsAttention)
    }

    // MARK: - The clock behind "no bytes for twenty seconds"

    @Test("the stall clock counts from when the byte count last moved")
    func stallClock() {
        let start = Date(timeIntervalSince1970: 1_796_500_000)
        var clock = DownloadStallClock()
        #expect(clock.idle("dracula", at: start) == nil)

        clock.observe("dracula", bytes: 0, at: start)
        #expect(clock.idle("dracula", at: start.addingTimeInterval(12)) == 12)
        // Seen again with nothing new: still counting from the first sight.
        clock.observe("dracula", bytes: 0, at: start.addingTimeInterval(12))
        #expect(clock.idle("dracula", at: start.addingTimeInterval(25)) == 25)
        // Bytes arrive: the count starts over.
        clock.observe("dracula", bytes: 4_096, at: start.addingTimeInterval(26))
        #expect(clock.idle("dracula", at: start.addingTimeInterval(30)) == 4)
        // Each book has its own.
        #expect(clock.idle("alice", at: start.addingTimeInterval(30)) == nil)

        clock.forget("dracula")
        #expect(clock.idle("dracula", at: start.addingTimeInterval(31)) == nil)
    }
}

/// The in-front nudge: a transfer that has stalled on Wi-Fi is made again,
/// once a visit, so it leaves the system's discretion.
@Suite("Which stalled downloads are made again while the app is in front")
struct DownloadNudgeTests {
    static let fetching = DownloadManager.State.downloading(
        fractionCompleted: 0.42, bytesWritten: 270_000_000, totalBytes: 640_000_000)

    /// Three books, the first moving and the middle and last stalled: the
    /// answer names exactly the stalled ones, not the first.
    @Test("a transfer under way with nothing for the stall time on Wi-Fi is made again, and one moving is not")
    func stalledOnly() {
        var nudge = DownloadNudge()
        let states: [String: DownloadManager.State] = [
            "alice": Self.fetching, "dracula": .queued, "emma": Self.fetching,
        ]
        let due = nudge.due(states: states, idle: ["alice": 3, "dracula": 20, "emma": 45], isOnWiFi: true)
        #expect(due == ["dracula", "emma"])
    }

    @Test("not before the stall time, nor for a book nobody was timing")
    func theStallTime() {
        var nudge = DownloadNudge()
        let states: [String: DownloadManager.State] = ["alice": Self.fetching]
        let early = nudge.due(states: states, idle: ["alice": 19.9], isOnWiFi: true)
        let untimed = nudge.due(states: states, idle: [:], isOnWiFi: true)
        let stalled = nudge.due(states: states, idle: ["alice": 20], isOnWiFi: true)
        #expect(early.isEmpty)
        #expect(untimed.isEmpty)
        #expect(stalled == ["alice"])
        #expect(DownloadPresentation.stallAfter == 20)
    }

    @Test("off Wi-Fi, or not yet knowing, nothing is made again: it would wait however it was made")
    func onlyOnWiFi() {
        var nudge = DownloadNudge()
        let states: [String: DownloadManager.State] = ["alice": Self.fetching]
        let off = nudge.due(states: states, idle: ["alice": 60], isOnWiFi: false)
        let unknown = nudge.due(states: states, idle: ["alice": 60], isOnWiFi: nil)
        let on = nudge.due(states: states, idle: ["alice": 60], isOnWiFi: true)
        #expect(off.isEmpty)
        #expect(unknown.isEmpty)
        #expect(on == ["alice"])
    }

    @Test("a paused, failed or finished download is not made again")
    func onlyUnderWay() {
        var nudge = DownloadNudge()
        let states: [String: DownloadManager.State] = [
            "alice": .paused(fractionCompleted: 0.42), "dracula": .failed("The server returned 500."),
            "emma": .finished,
        ]
        let due = nudge.due(states: states, idle: ["alice": 60, "dracula": 60, "emma": 60], isOnWiFi: true)
        #expect(due.isEmpty)
    }

    @Test("once a visit: still stalled, it is not made again until the app has left the screen and come back")
    func onceAVisit() {
        var nudge = DownloadNudge()
        let states: [String: DownloadManager.State] = ["alice": .queued, "dracula": Self.fetching]
        let first = nudge.due(states: states, idle: ["alice": 20], isOnWiFi: true)
        let again = nudge.due(states: states, idle: ["alice": 80], isOnWiFi: true)
        // Another book stalling later in the same visit has its own once.
        let another = nudge.due(states: states, idle: ["alice": 80, "dracula": 20], isOnWiFi: true)
        nudge.visitEnded()
        let nextVisit = nudge.due(states: states, idle: ["alice": 20, "dracula": 5], isOnWiFi: true)
        #expect(first == ["alice"])
        #expect(again.isEmpty)
        #expect(another == ["dracula"])
        #expect(nextVisit == ["alice"])
    }
}

@Suite("Which of the Watch's two downloads fetches a book")
struct WatchDownloadRoutingTests {
    @Test("a book neither manager has goes to the asker's own")
    func fresh() {
        #expect(WatchDownloadRouting.manager(askedBy: .wearer, heldBy: nil) == .wearer)
        #expect(WatchDownloadRouting.manager(askedBy: .phone, heldBy: nil) == .phone)
    }

    @Test("a book is carried on where it is: asked again by its own asker, it is resumed there")
    func same() {
        #expect(WatchDownloadRouting.manager(askedBy: .wearer, heldBy: .wearer) == .wearer)
        #expect(WatchDownloadRouting.manager(askedBy: .phone, heldBy: .phone) == .phone)
    }

    /// The iPhone's no longer waits for the charger. "Resume" on a book the
    /// iPhone added used to move it to the wearer's, from nothing.
    @Test("the wearer resuming a book the iPhone added carries it on in the iPhone's, not from nothing in its own")
    func wearerResumesThePhones() {
        #expect(WatchDownloadRouting.manager(askedBy: .wearer, heldBy: .phone) == .phone)
    }

    @Test("the iPhone asking for a book the wearer is fetching changes nothing")
    func phoneLeavesTheWearers() {
        #expect(WatchDownloadRouting.manager(askedBy: .phone, heldBy: .wearer) == nil)
    }
}

@Suite("The books the iPhone adds to the Watch")
struct DesiredBooksReconcilerTests {
    typealias Action = DesiredBooksReconciler.Action

    static let offered: Set<String> = ["alice", "dracula", "emma", "kim"]

    /// The Watch, as far as the reconciler needs to know it.
    struct Watch {
        var reconciler = DesiredBooksReconciler()
        var onWatch: Set<String> = []
        var inFlight: Set<String> = []
        var playing: String?
        /// Books whose download could not start for want of room: wanted,
        /// stalled, and counted as in hand so they are not asked for again.
        var stalled: Set<String> = []
        var noRoomFor: Set<String> = []
        /// The newest set the iPhone has published, as far as the Watch has
        /// heard.
        var latest: DesiredBooks?
        /// Books commanded off while they were playing: they go when they
        /// stop.
        var waiting: Set<String> = []

        /// One pass, with the actions carried out the way the app does: a
        /// download begun, or stalled for want of room, and the reconciler
        /// told so.
        mutating func apply(
            _ desired: DesiredBooks?, epoch: Int = 1, offered: Set<String>? = DesiredBooksReconcilerTests.offered,
        ) -> [Action] {
            if let desired { latest = desired }
            let actions = reconciler.reconcile(
                desired, epoch: epoch, onWatch: onWatch, inFlight: inFlight.union(stalled), offered: offered,
                playing: playing)
            for action in actions {
                switch action {
                case let .download(id):
                    if noRoomFor.contains(id) { stalled.insert(id) } else { inFlight.insert(id) }
                    if let desired { reconciler.began(id, for: desired) }
                case let .remove(id):
                    onWatch.remove(id)
                    inFlight.remove(id)
                    stalled.remove(id)
                case let .keep(id):
                    waiting.remove(id)
                }
            }
            return actions
        }

        mutating func finishDownloads() {
            onWatch.formUnion(inFlight)
            inFlight = []
        }

        /// The iPhone's `command remove`, as the app carries it out: unless
        /// it is out of date, the book comes off the Watch, or stops being
        /// fetched, or waits for the player to let go of it.
        ///
        /// - Parameter revision: the revision the command was sent at, or
        ///   nil for one that does not say.
        /// - Returns: whether it was obeyed.
        @discardableResult
        mutating func command(remove id: String, at revision: Int?) -> Bool {
            guard reconciler.removalCommanded(id, at: revision, latest: latest) else { return false }
            inFlight.remove(id)
            stalled.remove(id)
            if id == playing { waiting.insert(id) } else { onWatch.remove(id) }
            return true
        }

        /// The book that was playing stopped: what was waiting on it goes.
        mutating func stopPlaying() {
            playing = nil
            onWatch.subtract(waiting)
            waiting = []
        }
    }

    // MARK: - On

    @Test("a book switched on is fetched, once")
    func on() {
        var watch = Watch()
        let desired = DesiredBooks(revision: 1, books: ["dracula", "alice"])
        #expect(watch.apply(desired) == [.download("dracula"), .download("alice")])
        // The same context, handed over again at every launch.
        #expect(watch.apply(desired) == [])
        watch.finishDownloads()
        #expect(watch.apply(desired) == [])
    }

    @Test("a book already on the Watch, or on its way, is not fetched again")
    func alreadyThere() {
        var watch = Watch()
        watch.onWatch = ["dracula"]
        watch.inFlight = ["alice"]
        #expect(watch.apply(DesiredBooks(revision: 1, books: ["dracula", "alice", "emma"])) == [.download("emma")])
    }

    @Test("a book the wearer removed is not fetched again for a switch that never moved")
    func removedOnTheWatch() {
        var watch = Watch()
        let desired = DesiredBooks(revision: 1, books: ["dracula"])
        _ = watch.apply(desired)
        watch.finishDownloads()
        // Removed on the Watch, or cleared a day after it was finished.
        watch.onWatch = []
        #expect(watch.apply(desired) == [])
        // Nor when some other switch moves.
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["dracula", "alice"])) == [.download("alice")])
    }

    /// The iPhone shows a book the Watch let go with its Add button, and
    /// pressed, the book is named under a revision of its own.
    @Test("a book the wearer removed is fetched again once it is added again on the iPhone, and once only")
    func addedAgain() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"], added: ["dracula": 1]))
        watch.finishDownloads()
        watch.onWatch = []
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["dracula", "alice"], added: ["dracula": 1, "alice": 2]))
            == [.download("alice")], "a book let go was fetched again for a switch that never moved")

        let again = DesiredBooks(revision: 3, books: ["dracula", "alice"], added: ["dracula": 3, "alice": 2])
        #expect(watch.apply(again) == [.download("dracula")])
        #expect(watch.reconciler.applied == ["dracula", "alice"])
        // The same context, handed over again at every launch.
        watch.finishDownloads()
        watch.onWatch = []
        #expect(watch.apply(again) == [])
    }

    @Test("a book added again that is still on the Watch, or on its way, is only noted")
    func addedAgainWhileThere() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula", "alice"], added: ["dracula": 1, "alice": 1]))
        watch.finishDownloads()
        watch.inFlight = ["alice"]
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["dracula", "alice"], added: ["dracula": 2, "alice": 2]))
            == [])
        #expect(watch.reconciler.applied == ["dracula", "alice"])
    }

    /// Added again while the Watch could not see the iPhone, and some other
    /// change made since: the newest set names the add, and that is enough.
    @Test("an add made between two sets the Watch heard is still a new request")
    func addedAgainUnheard() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 4, books: ["dracula"], added: ["dracula": 4]))
        watch.finishDownloads()
        watch.onWatch = []
        #expect(watch.apply(DesiredBooks(revision: 9, books: ["dracula", "emma"], added: ["dracula": 6, "emma": 9]))
            == [.download("dracula"), .download("emma")])
    }

    /// A Watch that acted on sets which named no adds holds books without
    /// the revision they were added at. An iPhone of 1.11.0 (80) names none
    /// for a book it added before it either.
    @Test("a book acted on before sets named their adds is not fetched again once they do")
    func addsNamedLater() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 5, books: ["dracula"]))
        watch.finishDownloads()
        watch.onWatch = []
        #expect(watch.apply(DesiredBooks(revision: 6, books: ["dracula", "alice"], added: ["alice": 6]))
            == [.download("alice")])
    }

    @Test("what the Watch says it has acted on: the newest set, and the books of it in hand")
    func actedOn() {
        var watch = Watch()
        #expect(watch.reconciler.acted == nil)
        let desired = DesiredBooks(revision: 3, books: ["dracula", "a-book-with-no-read-along"])
        // No catalogue yet: the set is read, and nothing is in hand.
        _ = watch.apply(desired, offered: nil)
        #expect(watch.reconciler.acted == WatchStatus.ActedOn(revision: 3, books: []))
        // Asked for and begun: in hand. The one the Watch cannot fetch is not.
        _ = watch.apply(desired)
        #expect(watch.reconciler.acted == WatchStatus.ActedOn(revision: 3, books: ["dracula"]))
        // Let go on the Watch, and still acted on.
        watch.finishDownloads()
        watch.onWatch = []
        _ = watch.apply(desired)
        #expect(watch.reconciler.acted == WatchStatus.ActedOn(revision: 3, books: ["dracula"]))
        // Switched off: no longer.
        _ = watch.apply(DesiredBooks(revision: 4, books: []))
        #expect(watch.reconciler.acted == WatchStatus.ActedOn(revision: 4, books: []))
    }

    /// What an iPhone of 1.11.0 (79) sends names no adds; one of 1.11.0 (80)
    /// does. Both are read, and only the second asks again.
    @Test("an older iPhone's set asks nothing again, and a newer one's add is a new request")
    func addsFromTheFixtures() throws {
        let older = try #require(try PhoneContext(propertyList: WatchLinkFixtureTests.fixture("phone-context")).desired)
        #expect(older.added.isEmpty)
        let newer = try #require(
            try PhoneContext(propertyList: WatchLinkFixtureTests.fixture("phone-context-added")).desired)
        #expect(newer.added == ["book-time-machine": 9, "book-dracula": 12])

        let offered: Set<String> = ["book-time-machine", "book-dracula"]
        let cases: [(DesiredBooks, [Action])] = [(older, []), (newer, [.download("book-dracula")])]
        for (desired, fetched) in cases {
            var watch = Watch()
            // Acted on before Dracula was added again, and Dracula since let go.
            _ = watch.apply(DesiredBooks(revision: 11, books: older.books), offered: offered)
            watch.finishDownloads()
            watch.onWatch.remove("book-dracula")
            #expect(watch.apply(desired, offered: offered) == fetched)
        }
    }

    /// watchOS stops a Watch app often, and the books a pass asks for are
    /// begun one at a time after it: a book is not taken as done until it
    /// is on its way.
    @Test("a book asked for and never begun, the Watch having stopped first, is asked for again")
    func stoppedBeforeBeginning() {
        var watch = Watch()
        let desired = DesiredBooks(revision: 1, books: ["dracula", "alice"])
        // Heard, and the first begun; then the Watch was stopped.
        let heard = watch.reconciler.reconcile(
            desired, epoch: 1, onWatch: [], inFlight: [], offered: Self.offered, playing: nil)
        #expect(heard == [.download("dracula"), .download("alice")])
        watch.inFlight = ["dracula"]
        // Launched again, and handed the same context.
        #expect(watch.apply(desired) == [.download("alice")])
        #expect(watch.apply(desired) == [])
        #expect(watch.reconciler.applied == ["dracula", "alice"])
    }

    @Test("a book is marked as asked for when it is begun, for its switch or as the iPhone's current book")
    func markedWhenBegun() {
        var reconciler = DesiredBooksReconciler()
        let desired = DesiredBooks(revision: 1, books: ["dracula"], keepCurrent: true, current: "alice")
        func pass() -> [Action] {
            reconciler.reconcile(desired, epoch: 1, onWatch: [], inFlight: [], offered: Self.offered, playing: nil)
        }
        #expect(pass() == [.download("dracula"), .download("alice")])
        #expect(reconciler.applied.isEmpty)
        #expect(reconciler.followed.isEmpty)
        // Not yet begun: asked for again.
        #expect(pass() == [.download("dracula"), .download("alice")])

        reconciler.began("dracula", for: desired)
        reconciler.began("alice", for: desired)
        #expect(reconciler.applied == ["dracula"])
        #expect(reconciler.followed == ["alice"])
        // Both arrived and were removed on the Watch before the next pass:
        // neither is fetched again.
        #expect(pass() == [])
    }

    @Test("the iPhone's current book, switched on as well, is asked for once")
    func currentAndSwitchedOn() {
        var watch = Watch()
        let desired = DesiredBooks(revision: 1, books: ["dracula"], keepCurrent: true, current: "dracula")
        #expect(watch.apply(desired) == [.download("dracula")])
        #expect(watch.reconciler.applied == ["dracula"])
        #expect(watch.reconciler.followed.isEmpty)
    }

    @Test("a book the Watch cannot play is not asked for, and is tried again once it can")
    func notOffered() {
        var watch = Watch()
        let desired = DesiredBooks(revision: 1, books: ["a-book-with-no-read-along", "dracula"])
        #expect(watch.apply(desired) == [.download("dracula")])
        #expect(watch.apply(desired) == [])
        // The server has since aligned it.
        let wider = Self.offered.union(["a-book-with-no-read-along"])
        #expect(watch.apply(desired, offered: wider) == [.download("a-book-with-no-read-along")])
    }

    @Test("with no catalogue yet, nothing is fetched and nothing is marked done")
    func noCatalogue() {
        var watch = Watch()
        let desired = DesiredBooks(revision: 1, books: ["dracula"])
        #expect(watch.apply(desired, offered: nil) == [])
        #expect(watch.apply(desired) == [.download("dracula")])
    }

    @Test("a book listed twice is fetched once")
    func listedTwice() {
        var watch = Watch()
        #expect(watch.apply(DesiredBooks(revision: 1, books: ["dracula", "dracula"])) == [.download("dracula")])
    }

    // MARK: - Off

    @Test("a book switched off comes off the Watch, once")
    func off() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula", "alice"]))
        watch.finishDownloads()
        let desired = DesiredBooks(revision: 2, books: ["alice"])
        #expect(watch.apply(desired) == [.remove("dracula")])
        #expect(watch.onWatch == ["alice"])
        #expect(watch.apply(desired) == [])
    }

    @Test("a book switched off while it is still on its way stops being fetched")
    func offWhileFetching() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"]))
        #expect(watch.apply(DesiredBooks(revision: 2, books: [])) == [.remove("dracula")])
        #expect(watch.inFlight.isEmpty)
    }

    @Test("a book the wearer downloaded themselves is not removed by a switch that was never on")
    func neverSwitchedOn() {
        var watch = Watch()
        watch.onWatch = ["emma"]
        #expect(watch.apply(DesiredBooks(revision: 1, books: [])) == [])
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["dracula"])) == [.download("dracula")])
        #expect(watch.apply(DesiredBooks(revision: 3, books: [])) == [.remove("dracula")])
        #expect(watch.onWatch == ["emma"])
    }

    @Test("the book that is playing is not removed until it has stopped")
    func offWhilePlaying() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"]))
        watch.finishDownloads()
        watch.playing = "dracula"
        let desired = DesiredBooks(revision: 2, books: [])
        #expect(watch.apply(desired) == [])
        #expect(watch.onWatch == ["dracula"])
        // The next pass, with the same context and nothing playing.
        watch.playing = nil
        #expect(watch.apply(desired) == [.remove("dracula")])
    }

    @Test("off and on again fetches it again")
    func offAndOn() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"]))
        watch.finishDownloads()
        _ = watch.apply(DesiredBooks(revision: 2, books: []))
        #expect(watch.apply(DesiredBooks(revision: 3, books: ["dracula"])) == [.download("dracula")])
    }

    // MARK: - Keep my current book

    @Test("the iPhone's current book follows onto the Watch when the switch is on")
    func keepCurrent() {
        var watch = Watch()
        #expect(watch.apply(DesiredBooks(revision: 1, books: [], keepCurrent: false, current: "dracula")) == [])
        let desired = DesiredBooks(revision: 2, books: [], keepCurrent: true, current: "dracula")
        #expect(watch.apply(desired) == [.download("dracula")])
        #expect(watch.apply(desired) == [])
    }

    @Test("when the iPhone moves on, the next book follows and the last is left where it is")
    func currentMovesOn() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: [], keepCurrent: true, current: "dracula"))
        watch.finishDownloads()
        let moved = DesiredBooks(revision: 2, books: [], keepCurrent: true, current: "alice")
        #expect(watch.apply(moved) == [.download("alice")])
        #expect(watch.onWatch.contains("dracula"))
        // Nor does turning the switch off take anything away.
        watch.finishDownloads()
        #expect(watch.apply(DesiredBooks(revision: 3, books: [], keepCurrent: false, current: "alice")) == [])
        #expect(watch.onWatch == ["dracula", "alice"])
    }

    @Test("a book switched off that is still the current book stays, as the current book")
    func switchedOffButCurrent() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"], keepCurrent: true, current: "dracula"))
        watch.finishDownloads()
        #expect(watch.apply(DesiredBooks(revision: 2, books: [], keepCurrent: true, current: "dracula")) == [])
        #expect(watch.onWatch == ["dracula"])
    }

    // MARK: - Stale revisions

    @Test("a set numbered below the last one acted on is ignored whole")
    func stale() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 5, books: ["dracula"]))
        watch.finishDownloads()
        let before = watch.reconciler
        #expect(watch.apply(DesiredBooks(revision: 4, books: ["alice"])) == [])
        #expect(watch.reconciler == before)
        #expect(watch.onWatch == ["dracula"])
        // The next real change is acted on from where things stood.
        #expect(watch.apply(DesiredBooks(revision: 6, books: ["alice"])) == [.remove("dracula"), .download("alice")])
    }

    @Test("a revision that rises over a set that has not changed asks for nothing")
    func revisionRisesUnchanged() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula", "alice"]))
        watch.finishDownloads()
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["dracula", "alice"])) == [])
        #expect(watch.apply(DesiredBooks(revision: 7, books: ["alice", "dracula"])) == [])
        #expect(watch.onWatch == ["dracula", "alice"])
    }

    // MARK: - The iPhone signed out, or signed in as someone else

    @Test("a context with no set at all, the iPhone being signed out, removes nothing")
    func absentIsNotEmpty() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 3, books: ["dracula", "alice"]))
        watch.finishDownloads()
        let before = watch.reconciler
        #expect(watch.apply(nil, epoch: 2) == [])
        #expect(watch.apply(nil, epoch: 2) == [])
        #expect(watch.onWatch == ["dracula", "alice"])
        // And nothing is forgotten for it: the same account signing back in
        // with the same switches is asked for nothing.
        #expect(watch.reconciler == before)
    }

    /// The set of the account that signs in next arrives empty, under a new
    /// epoch and a higher revision. It is not a list of removals.
    @Test("another account's empty set does not remove the last account's books")
    func anotherAccount() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 3, books: ["dracula", "alice"], keepCurrent: true, current: "emma"))
        watch.finishDownloads()
        #expect(watch.onWatch == ["dracula", "alice", "emma"])

        #expect(watch.apply(DesiredBooks(revision: 4, books: []), epoch: 2) == [])
        #expect(watch.apply(DesiredBooks(revision: 4, books: []), epoch: 2) == [])
        #expect(watch.onWatch == ["dracula", "alice", "emma"])
        #expect(watch.reconciler.applied.isEmpty)
        #expect(watch.reconciler.followed.isEmpty)

        // The new account's own switches work from there: on fetches, off
        // removes what was switched on under it, and nothing else.
        #expect(watch.apply(DesiredBooks(revision: 5, books: ["kim"]), epoch: 2) == [.download("kim")])
        watch.finishDownloads()
        #expect(watch.apply(DesiredBooks(revision: 6, books: []), epoch: 2) == [.remove("kim")])
        #expect(watch.onWatch == ["dracula", "alice", "emma"])
    }

    @Test("the same account signing in again is not asked for books it already has")
    func sameSetUnderANewEpoch() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 3, books: ["dracula", "alice"]))
        watch.finishDownloads()
        #expect(watch.apply(DesiredBooks(revision: 4, books: ["dracula", "alice"]), epoch: 2) == [])
        // And its switches still switch off.
        #expect(watch.apply(DesiredBooks(revision: 5, books: ["alice"]), epoch: 2) == [.remove("dracula")])
    }

    // MARK: - The iPhone's Remove, by command

    /// The iPhone sends `command remove` on every switch-off as well as
    /// dropping the book from the set, and the two arrive in either order.
    @Test("a switch-off ends the same whichever of the command and the context arrives first")
    func commandAndContextInEitherOrder() {
        var commandFirst = Watch()
        _ = commandFirst.apply(DesiredBooks(revision: 1, books: ["dracula", "alice"]))
        commandFirst.finishDownloads()
        var contextFirst = commandFirst

        // Sent at revision 2, the one that drops the book.
        commandFirst.command(remove: "dracula", at: 2)
        // The context still lists it: the one that drops it is on its way.
        // It is not fetched back.
        #expect(commandFirst.apply(DesiredBooks(revision: 1, books: ["dracula", "alice"])) == [])
        #expect(commandFirst.apply(DesiredBooks(revision: 2, books: ["alice"])) == [])

        #expect(contextFirst.apply(DesiredBooks(revision: 2, books: ["alice"])) == [.remove("dracula")])
        contextFirst.command(remove: "dracula", at: 2)

        for watch in [commandFirst, contextFirst] {
            #expect(watch.onWatch == ["alice"])
            #expect(watch.inFlight.isEmpty)
            #expect(watch.reconciler.applied == ["alice"])
        }
        #expect(commandFirst.reconciler == contextFirst.reconciler)
        // And later passes ask for nothing in either.
        #expect(commandFirst.apply(DesiredBooks(revision: 2, books: ["alice"])) == [])
        #expect(contextFirst.apply(DesiredBooks(revision: 2, books: ["alice"])) == [])
    }

    @Test("a command to remove a book that is still on its way stops it, and it is not asked for again")
    func commandWhileFetching() {
        var watch = Watch()
        let desired = DesiredBooks(revision: 1, books: ["dracula"])
        #expect(watch.apply(desired) == [.download("dracula")])
        watch.command(remove: "dracula", at: 2)
        #expect(watch.inFlight.isEmpty)
        #expect(watch.apply(desired) == [])
        #expect(watch.apply(DesiredBooks(revision: 2, books: [])) == [])
        #expect(watch.reconciler.applied.isEmpty)
    }

    @Test("a command naming a book the Watch does not have changes nothing")
    func commandForAnUnknownBook() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["alice"]))
        watch.finishDownloads()
        let before = watch
        watch.command(remove: "a-book-never-here", at: 1)
        #expect(watch.onWatch == before.onWatch)
        #expect(watch.reconciler.applied == before.reconciler.applied)
        #expect(watch.apply(DesiredBooks(revision: 1, books: ["alice"])) == [])
        // What is remembered of the command goes with the next revision.
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["alice"])) == [])
        #expect(watch.reconciler.commanded.isEmpty)
    }

    // MARK: - Switched off, and back on before the Remove arrived

    /// The iPhone switched Dracula off at revision 2, which sent a Remove
    /// numbered 2, and back on at revision 3. The Watch may hear the two
    /// sets and the command in any order, and may never hear revision 2 at
    /// all: a context is replaced by the next one before it is delivered.
    /// Every order ends with the book on the Watch.
    @Test(
        "a book switched off and back on ends on the Watch, in whatever order the Watch hears of it",
        arguments: BackOnOrder.allCases)
    func switchedOffAndBackOn(_ order: BackOnOrder) {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula", "alice"]))
        watch.finishDownloads()
        let off = DesiredBooks(revision: 2, books: ["alice"])
        let on = DesiredBooks(revision: 3, books: ["alice", "dracula"])

        switch order {
        case .setThenCommand:
            // The usual way round for a quick change of mind: only the last
            // set arrives, and the command after it.
            #expect(watch.apply(on) == [])
            #expect(watch.command(remove: "dracula", at: 2) == false, "a Remove older than the switch-on was obeyed")
        case .commandThenSet:
            #expect(watch.command(remove: "dracula", at: 2) == true)
            #expect(watch.onWatch == ["alice"])
            #expect(watch.apply(on) == [.download("dracula")])
        case .offCommandOn:
            #expect(watch.apply(off) == [.remove("dracula")])
            #expect(watch.command(remove: "dracula", at: 2) == true)
            #expect(watch.apply(on) == [.download("dracula")])
        case .offOnCommand:
            #expect(watch.apply(off) == [.remove("dracula")])
            #expect(watch.apply(on) == [.download("dracula")])
            // Still on its way when the old command lands: it is left alone.
            #expect(watch.command(remove: "dracula", at: 2) == false)
            #expect(watch.inFlight == ["dracula"])
        case .commandOffOn:
            #expect(watch.command(remove: "dracula", at: 2) == true)
            #expect(watch.apply(off) == [])
            #expect(watch.apply(on) == [.download("dracula")])
        }

        watch.finishDownloads()
        #expect(watch.onWatch == ["dracula", "alice"])
        #expect(watch.reconciler.applied == ["dracula", "alice"])
        #expect(watch.reconciler.commanded.isEmpty)
        // And nothing more is asked, at this revision or a later one.
        #expect(watch.apply(on) == [])
        #expect(watch.apply(DesiredBooks(revision: 4, books: ["alice", "dracula"])) == [])
    }

    enum BackOnOrder: CaseIterable {
        case setThenCommand, commandThenSet, offCommandOn, offOnCommand, commandOffOn
    }

    @Test("off, on and off again: each Remove is weighed against the newest set, and the last word stands")
    func offOnOff() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"]))
        watch.finishDownloads()
        // Off at 2, on at 3, off at 4, on at 5: only the last set arrives,
        // then both commands.
        #expect(watch.apply(DesiredBooks(revision: 5, books: ["dracula"])) == [])
        #expect(watch.command(remove: "dracula", at: 2) == false)
        #expect(watch.command(remove: "dracula", at: 4) == false)
        #expect(watch.onWatch == ["dracula"])
        // Off for good at 6, the command first.
        #expect(watch.command(remove: "dracula", at: 6) == true)
        #expect(watch.onWatch.isEmpty)
        #expect(watch.apply(DesiredBooks(revision: 5, books: ["dracula"])) == [], "fetched back by the set it overtook")
        #expect(watch.apply(DesiredBooks(revision: 6, books: [])) == [])
        #expect(watch.reconciler.applied.isEmpty)
    }

    @Test("a Remove for a book the wearer fetched, then switched on from the iPhone, is weighed the same way")
    func removedThenSwitchedOnForTheFirstTime() {
        // The Watch fetched Kim itself: no switch was ever on for it, so the
        // iPhone's Remove left the revision where it was, at 1.
        var setFirst = Watch()
        setFirst.onWatch = ["kim"]
        _ = setFirst.apply(DesiredBooks(revision: 1, books: []))
        var commandFirst = setFirst

        #expect(setFirst.apply(DesiredBooks(revision: 2, books: ["kim"])) == [])
        #expect(setFirst.command(remove: "kim", at: 1) == false)
        #expect(setFirst.onWatch == ["kim"])

        #expect(commandFirst.command(remove: "kim", at: 1) == true)
        #expect(commandFirst.onWatch.isEmpty)
        #expect(commandFirst.apply(DesiredBooks(revision: 2, books: ["kim"])) == [.download("kim")])
    }

    @Test("a Remove for the iPhone's current book is obeyed while it is still the current book")
    func removingTheCurrentBook() {
        var watch = Watch()
        let following = DesiredBooks(revision: 1, books: [], keepCurrent: true, current: "emma")
        #expect(watch.apply(following) == [.download("emma")])
        watch.finishDownloads()
        // Another switch has moved since, and Emma is still the book being
        // read: that is not Emma being switched on again.
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["alice"], keepCurrent: true, current: "emma"))
            == [.download("alice")])
        #expect(watch.command(remove: "emma", at: 1) == true)
        #expect(!watch.onWatch.contains("emma"))
        #expect(watch.apply(DesiredBooks(revision: 3, books: ["alice"], keepCurrent: true, current: "emma")) == [])
    }

    @Test("a removal waiting on the player is called off when the book is switched back on")
    func removalWaitingOnThePlayer() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"]))
        watch.finishDownloads()
        watch.playing = "dracula"
        #expect(watch.command(remove: "dracula", at: 2) == true)
        #expect(watch.waiting == ["dracula"])
        #expect(watch.onWatch == ["dracula"], "taken from under the wearer's ears")

        #expect(watch.apply(DesiredBooks(revision: 3, books: ["dracula"])) == [.keep("dracula")])
        #expect(watch.waiting.isEmpty)
        watch.stopPlaying()
        #expect(watch.onWatch == ["dracula"])
        #expect(watch.reconciler.applied == ["dracula"])
    }

    @Test("a removal waiting on the player goes ahead when the book stays switched off")
    func removalWaitingGoesAhead() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"]))
        watch.finishDownloads()
        watch.playing = "dracula"
        #expect(watch.command(remove: "dracula", at: 2) == true)
        #expect(watch.apply(DesiredBooks(revision: 2, books: [])) == [])
        watch.stopPlaying()
        #expect(watch.onWatch.isEmpty)
        #expect(watch.apply(DesiredBooks(revision: 2, books: [])) == [])
        #expect(watch.reconciler.applied.isEmpty)
    }

    /// A sender that does not number its commands. The Watch then takes the
    /// command to be as new as the newest set it has heard: always obeyed,
    /// and the book fetched again only for a set numbered above that.
    @Test("a Remove with no revision is obeyed, and a later revision that lists the book fetches it again")
    func unnumberedCommand() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 3, books: ["dracula"]))
        watch.finishDownloads()
        #expect(watch.command(remove: "dracula", at: nil) == true)
        #expect(watch.onWatch.isEmpty)
        // The same set, read again at the next launch: not fetched back.
        #expect(watch.apply(DesiredBooks(revision: 3, books: ["dracula"])) == [])
        #expect(watch.apply(DesiredBooks(revision: 4, books: ["dracula"])) == [.download("dracula")])

        // With no set ever heard, the first that lists the book is newer.
        var fresh = Watch()
        fresh.onWatch = ["kim"]
        #expect(fresh.command(remove: "kim", at: nil) == true)
        #expect(fresh.apply(DesiredBooks(revision: 0, books: ["kim"])) == [.download("kim")])
    }

    // MARK: - The iPhone app installed again

    /// Deleting the iPhone app takes its count of revisions with it. The new
    /// install starts from nothing, under an epoch the Watch has not heard.
    @Test("a new epoch's sets are acted on though they are numbered below the last epoch's")
    func aReinstalledPhoneIsListenedTo() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 40, books: ["dracula"]), epoch: 818_192_800)
        watch.finishDownloads()
        watch.command(remove: "alice", at: 40)

        #expect(watch.apply(DesiredBooks(revision: 1, books: ["alice"]), epoch: 818_300_000) == [.download("alice")])
        #expect(watch.reconciler.revision == 1)
        #expect(watch.reconciler.commanded.isEmpty)
        // Dracula was the last install's to ask for, and is not this one's
        // to take away.
        #expect(watch.onWatch == ["dracula"])
        watch.finishDownloads()
        #expect(watch.apply(DesiredBooks(revision: 2, books: []), epoch: 818_300_000) == [.remove("alice")])
        // Within the epoch, an older set is still an older set.
        #expect(watch.apply(DesiredBooks(revision: 1, books: ["alice"]), epoch: 818_300_000) == [])
    }

    @Test("any other epoch is a new one, a lower number as readily as a higher")
    func aLowerEpochIsStillNew() {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 9, books: ["dracula"]), epoch: 9)
        watch.finishDownloads()
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["kim"]), epoch: 5) == [.download("kim")])
        #expect(watch.reconciler.epoch == 5)
        #expect(watch.reconciler.applied == ["kim"])
        #expect(watch.onWatch == ["dracula"])
    }

    // MARK: - No room

    /// The owner's rule: a book the iPhone asked for that there is no room
    /// for stays wanted, and is not asked for again in a loop.
    @Test("a book there is no room for stays wanted and is not asked for again")
    func noRoomIsNotRetried() {
        var watch = Watch()
        watch.noRoomFor = ["dracula"]
        let desired = DesiredBooks(revision: 1, books: ["dracula", "alice"])
        #expect(watch.apply(desired) == [.download("dracula"), .download("alice")])
        #expect(watch.stalled == ["dracula"])
        // Pass after pass, launch after launch: nothing more is asked.
        for _ in 0 ..< 5 { #expect(watch.apply(desired) == []) }
        #expect(watch.reconciler.applied == ["dracula", "alice"])
        // Another switch moving does not ask for it again either.
        #expect(watch.apply(DesiredBooks(revision: 2, books: ["dracula", "alice", "emma"])) == [.download("emma")])
        #expect(watch.stalled == ["dracula"])
    }

    @Test("switching off a book there was no room for takes it off the list")
    func noRoomThenSwitchedOff() {
        var watch = Watch()
        watch.noRoomFor = ["dracula"]
        _ = watch.apply(DesiredBooks(revision: 1, books: ["dracula"]))
        #expect(watch.apply(DesiredBooks(revision: 2, books: [])) == [.remove("dracula")])
        #expect(watch.stalled.isEmpty)
    }

    @Test("what has been acted on is kept between launches")
    func kept() throws {
        var watch = Watch()
        _ = watch.apply(DesiredBooks(revision: 3, books: ["dracula"], keepCurrent: true, current: "alice"))
        let data = try JSONEncoder().encode(watch.reconciler)
        let back = try JSONDecoder().decode(DesiredBooksReconciler.self, from: data)
        #expect(back == watch.reconciler)
        #expect(back.revision == 3)
        #expect(back.applied == ["dracula"])
        #expect(back.followed == ["alice"])

        // A command's memory is kept too: the app may not be running when
        // the set that overtakes it arrives.
        watch.finishDownloads()
        watch.command(remove: "dracula", at: 4)
        let commanded = try JSONDecoder().decode(
            DesiredBooksReconciler.self, from: try JSONEncoder().encode(watch.reconciler))
        #expect(commanded == watch.reconciler)
        #expect(commanded.commanded == ["dracula": 4])
    }

    @Test("a record kept before commands were remembered is read for what it has")
    func keptByAnEarlierBuild() throws {
        let kept = Data(#"{"revision":3,"epoch":1,"applied":["dracula"],"followed":["alice"]}"#.utf8)
        let back = try JSONDecoder().decode(DesiredBooksReconciler.self, from: kept)
        #expect(back.revision == 3)
        #expect(back.epoch == 1)
        #expect(back.applied == ["dracula"])
        #expect(back.followed == ["alice"])
        #expect(back.commanded.isEmpty)
    }
}
