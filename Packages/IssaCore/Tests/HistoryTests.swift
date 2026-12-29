import Foundation
import Testing

@testable import IssaCore

/// What the history keeps, how it is told, and that it goes when it should.
@Suite("Sync history")
struct HistoryTests {
    static let uuid = "treasure-island"
    static let minute = 60_000.0
    /// 10:41 one evening.
    static let evening = 1_798_500_060_000.0

    static func place(_ chapter: Int, _ clock: Double? = nil, page: String? = nil, progress: Double? = nil) -> HistoryPlace {
        let progress = progress ?? Double(chapter) / 34 + (clock ?? 0) / 100_000
        return HistoryPlace(
            locator: ReadiumLocator(
                href: "OEBPS/ch\(chapter).xhtml", type: "application/xhtml+xml",
                locations: .init(totalProgression: progress)),
            audioHref: clock.map { _ in "OEBPS/audio/\(chapter).mp3" }, audioOffset: clock,
            chapter: "Chapter \(chapter): A Name", clock: clock, page: page, progress: progress)
    }

    static func event(
        _ kind: HistoryEvent.Kind, _ minutes: Double, _ place: HistoryPlace,
        mode: HistoryMode = .listening, source: HistorySource = .device,
        seconds: Double? = nil, name: String? = nil,
    ) -> HistoryEvent {
        let order = HistoryEvent.Kind.allCases.firstIndex(of: kind) ?? 0
        return HistoryEvent(
            bookUUID: uuid, at: evening + minutes * minute, kind: kind, place: place, mode: mode, source: source,
            seconds: seconds, name: name, id: Int64(minutes * 100) + Int64(order) + 1)
    }

    static func numbered(_ events: [HistoryEvent]) -> [HistoryEvent] {
        events.enumerated().map { index, event in
            var event = event
            event.id = Int64(index + 1)
            return event
        }
    }

    static func told(_ session: HistorySession) -> [String] {
        session.moments.map { "\(HistoryWords.title(of: $0)) @ \(HistoryWords.place($0.place))" }
    }

    // MARK: - Told as sessions

    /// The evening of the design: listened, skipped back, set the timer, and
    /// fell asleep.
    @Test("an evening's listening is one session, newest line first")
    func anEveningIsOneSession() throws {
        let sessions = HistorySessions.of([
            Self.event(.sleepEnded, 46, Self.place(13, 372)),
            Self.event(.tick, 5, Self.place(10, 597)),
            Self.event(.started, 0, Self.place(10, 297)),
            Self.event(.sleepSet, 16, Self.place(11, 252), seconds: 1800),
            Self.event(.paused, 8, Self.place(10, 777)),
            Self.event(.beforeSkip, 13, Self.place(11, 117), seconds: -45),
            Self.event(.started, 10, Self.place(10, 777)),
            Self.event(.tick, 21, Self.place(11, 552)),
        ])
        #expect(sessions.count == 1)
        let session = try #require(sessions.first)
        #expect(HistoryWords.title(of: session, device: "this iPhone") == "Listened on this iPhone")
        #expect(HistoryWords.span(of: session) == "Ch. 10 to 13")
        #expect(session.usedSleepTimer)
        #expect(session.start == Self.evening)
        #expect(session.end == Self.evening + 46 * Self.minute)
        #expect(Self.told(session) == [
            "Sleep timer ended @ Ch. 13 · 6:12",
            " @ Ch. 11 · 9:12",
            "Sleep timer set, 30 min @ Ch. 11 · 4:12",
            "Before skipping back 45 s @ Ch. 11 · 1:57",
            "Paused for 2 min @ Ch. 10 · 12:57",
            " @ Ch. 10 · 9:57",
            "Started @ Ch. 10 · 4:57",
        ])
    }

    @Test("a longer pause, another surface and the server each begin a session of their own")
    func whatBeginsASession() {
        let sessions = HistorySessions.of(Self.numbered([
            Self.event(.started, 0, Self.place(5, 245), source: .car),
            Self.event(.paused, 4, Self.place(5, 485), source: .car),
            Self.event(.started, 6, Self.place(5, 485)),
            Self.event(.paused, 9, Self.place(5, 665)),
            Self.event(.started, 14.5, Self.place(5, 665)),
            Self.event(.placeBefore, 16, Self.place(5, 755), source: .other),
            Self.event(.serverPlace, 16, Self.place(8, page: "61"), source: .other),
            Self.event(.tick, 17, Self.place(8, 20)),
            Self.event(.wentBack, 18, Self.place(8, 80)),
        ]))
        #expect(sessions.map { HistoryWords.title(of: $0, device: "this iPhone") } == [
            "You went back", "Listened on this iPhone", "Updated from the server",
            "Listened on this iPhone", "Listened on this iPhone", "Listened with CarPlay",
        ])
        guard sessions.count == 6 else { return }
        #expect(sessions[2].moments.map(HistoryWords.title(of:)) == ["New place", "Your place before"])
        #expect(HistoryWords.span(of: sessions[2]) == "Ch. 5 to 8")
        #expect(HistoryWords.aside(of: sessions[2]) == "another device")
    }

    /// Reading along belongs with reading and with listening, and with nothing
    /// else: a way back is its own, whatever follows it.
    @Test("reading along after going back is a session of its own", arguments: [
        (HistoryEvent.Kind.wentBack, "You went back"), (.serverPlace, "Updated from the server"),
    ])
    func readingAlongAfterGoingBack(kind: HistoryEvent.Kind, title: String) {
        let sessions = HistorySessions.of(Self.numbered([
            Self.event(kind, 0, Self.place(5, 245)),
            Self.event(.started, 0.1, Self.place(5, 245), mode: .readingAlong),
            Self.event(.tick, 5, Self.place(5, 545), mode: .readingAlong),
        ]))
        #expect(sessions.map { HistoryWords.title(of: $0, device: "this iPhone") } == ["Read along on this iPhone", title])
    }

    /// A book left on its page at night and closed in the morning was not read
    /// all night, and a skip at breakfast is not last night's listening.
    @Test("a night in between ends the session")
    func aNightInBetween() {
        let read = HistorySessions.of(Self.numbered([
            Self.event(.opened, 0, Self.place(5, progress: 0.2), mode: .reading),
            Self.event(.tick, 10, Self.place(5, progress: 0.22), mode: .reading),
            Self.event(.closed, 540, Self.place(5, progress: 0.23), mode: .reading),
        ]))
        #expect(read.map(\.end) == [Self.evening + 10 * Self.minute])
        let heard = HistorySessions.of(Self.numbered([
            Self.event(.started, 0, Self.place(5, 245)),
            Self.event(.paused, 20, Self.place(5, 1_445)),
            Self.event(.beforeSkip, 21, Self.place(5, 1_445), seconds: -30),
            Self.event(.beforeSkip, 540, Self.place(5, 1_415), seconds: -30),
            Self.event(.tick, 545, Self.place(5, 1_685)),
        ]))
        #expect(heard.map(\.start) == [Self.evening + 540 * Self.minute, Self.evening])
    }

    /// With only the timer kept, or the app gone without a word.
    @Test("audio still going is one session however few lines are kept, and a new start is a new one")
    func howLongASessionLasts() {
        #expect(HistorySessions.of([
            Self.event(.sleepSet, 16, Self.place(11, 252), seconds: 1800),
            Self.event(.sleepEnded, 46, Self.place(13, 372)),
        ]).count == 1)
        #expect(HistorySessions.of([
            Self.event(.started, 0, Self.place(10, 297)), Self.event(.started, 600, Self.place(10, 297)),
        ]).count == 2)
        let opened = Self.event(.opened, 0, Self.place(8, page: "61"), mode: .reading)
        let read = Self.event(.tick, 5, Self.place(8, page: "63"), mode: .reading)
        var last = Self.event(.tick, 60, Self.place(8, page: "64", progress: 0.3), mode: .reading)
        #expect(HistorySessions.of([opened, read, last]).count == 2)
        last.kind = .closed
        #expect(HistorySessions.of([opened, last]).count == 1)
    }

    @Test("reading along is one session with the reading around it, and a file change is no pause")
    func readingAlongIsOneSession() {
        let sessions = HistorySessions.of([
            Self.event(.opened, 0, Self.place(8, page: "61"), mode: .reading),
            Self.event(.started, 1, Self.place(8, 30), mode: .readingAlong),
            Self.event(.paused, 3, Self.place(8, 150), mode: .readingAlong),
            Self.event(.started, 3.02, Self.place(9, 0), mode: .readingAlong),
            Self.event(.closed, 6, Self.place(9, page: "66"), mode: .reading),
        ])
        #expect(sessions.map { HistoryWords.title(of: $0, device: "this iPhone") } == ["Read along on this iPhone"])
        #expect(sessions.first?.moments.map(HistoryWords.title(of:)) == ["Closed the book", "Started", "Opened the book"])
    }

    @Test("a book opened and shut again is not worth a line")
    func openedAndShut() {
        let here = Self.place(8, page: "61")
        #expect(HistorySessions.of([
            Self.event(.opened, 0, here, mode: .reading), Self.event(.closed, 0.5, here, mode: .reading),
        ]).isEmpty)
    }

    @Test("an older place on the server is told with the one that was kept")
    func anOlderPlaceOnTheServer() throws {
        let session = try #require(HistorySessions.of(Self.numbered([
            Self.event(.serverOlder, 1, Self.place(3, page: "24"), source: .other),
            Self.event(.keptPlace, 1, Self.place(8, page: "61"), source: .other),
        ])).first)
        #expect(HistoryWords.title(of: session, device: "this iPhone") == "Server had an older place")
        #expect(HistoryWords.aside(of: session) == "kept yours")
        #expect(HistoryWords.span(of: session) == "Ch. 8")
        #expect(Self.told(session) == ["Kept your place @ Ch. 8 · p. 61", "Place on the server @ Ch. 3 · p. 24"])
    }

    @Test("chapters are named by their number when they have one", arguments: [
        ("Chapter 11: What I Heard in the Apple Barrel", "Ch. 11"), ("CHAPTER XIV", "Ch. XIV"), ("Ch. 3", "Ch. 3"),
        ("11. What I Heard", "Ch. 11"), ("7", "Ch. 7"), ("The Voyage", nil), ("1984", nil), ("20,000 Leagues", nil),
        ("Chapter Eleven", nil), ("Chapter Civil War", nil),
    ] as [(String, String?)])
    func shortChapters(name: String, expected: String?) {
        #expect(HistoryWords.shortChapter(name) == expected)
    }

    @Test("a place without a number is named by what is known")
    func placesWithoutANumber() {
        var place = Self.place(4, 72)
        place.chapter = "The Sea Chest and What Was in It"
        #expect(HistoryWords.place(place) == "The Sea Chest and Wha… · 1:12")
        (place.chapter, place.clock, place.progress) = (nil, nil, 0.29)
        #expect(HistoryWords.place(place) == "29%")
        #expect(HistoryWords.clock(3852.4) == "1:04:12")
    }

    // MARK: - The way back to a sleep timer

    @Test("the way back to a sleep timer is offered until the listener has moved on")
    func theWayBackToASleepTimer() {
        let night = [
            Self.event(.started, 0, Self.place(10, 297)),
            Self.event(.sleepSet, 16, Self.place(11, 252), seconds: 1800),
            Self.event(.sleepEnded, 46, Self.place(13, 372)),
        ]
        let morning = Self.evening + 9 * 60 * Self.minute
        #expect(HistorySessions.sleepTimerPlace(night, now: morning)?.place == Self.place(11, 252))
        let listeningAgain = night + [Self.event(.started, 540, Self.place(13, 372))]
        #expect(HistorySessions.sleepTimerPlace(listeningAgain, now: morning)?.place == Self.place(11, 252))
        for moved in [HistoryEvent.Kind.tick, .wentBack, .sleepSet] {
            let lines = listeningAgain + [Self.event(moved, 546, Self.place(13, 700))]
            #expect(HistorySessions.sleepTimerPlace(lines, now: morning) == nil, "\(moved)")
        }
        #expect(HistorySessions.sleepTimerPlace(night, now: Self.evening + 26 * 60 * Self.minute) == nil)
        #expect(HistorySessions.sleepTimerPlace(Array(night.dropLast()), now: morning) == nil)
    }
}

/// What the recorder writes down, over a real store.
@MainActor
@Suite("Sync history, written down")
struct HistoryRecorderTests {
    typealias Told = HistoryTests

    let uuid = HistoryTests.uuid
    let store: LibraryStore
    let directory: URL

    final class Clock {
        var now = HistoryTests.evening
        var keeping = HistoryKeeping()
    }

    let clock = Clock()
    let recorder: HistoryRecorder

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "issa-history-\(UUID().uuidString)")
        let store = try LibraryStore(serverKey: "https://library.example", directory: directory)
        let clock = clock
        self.store = store
        recorder = HistoryRecorder(store: { _ in store }, keeping: { clock.keeping }, now: { clock.now })
    }

    func lines() async throws -> [HistoryEvent] {
        await recorder.settle()
        return try await store.history(of: uuid)
    }

    @Test("skips pressed one after another are one, from before the first")
    func skipsTogetherAreOne() async throws {
        func skip(_ seconds: Double, after: Double, at clockInChapter: Double) {
            clock.now += after
            recorder.skipping(uuid, by: seconds, mode: .listening, source: .device, from: Told.place(11, clockInChapter))
        }
        recorder.started(uuid, mode: .listening, source: .device, at: Told.place(11, 100))
        skip(-15, after: 1000, at: 117)
        skip(-15, after: 1000, at: 102)
        skip(-15, after: 1000, at: 87)
        skip(30, after: 1000, at: 72)
        skip(30, after: 60_000, at: 162)
        let kept = try await lines().filter { $0.kind == .beforeSkip }
        #expect(kept.map(\.seconds) == [-45, 30, 30])
        #expect(kept.map(\.place.clock) == [117, 72, 162])
    }

    @Test("a jump that lands twice keeps the place before both, and where it was going")
    func aJumpThatLandsTwice() async throws {
        recorder.moving(uuid, to: "Chapter 9: Powder and Arms", mode: .reading, source: .device, from: Told.place(8, page: "66"))
        clock.now += 40
        recorder.moving(uuid, to: "a bookmark", mode: .reading, source: .device, from: Told.place(9, page: "70"))
        let kept = try await lines()
        #expect(kept.map(\.place.page) == ["66"])
        #expect(kept.map { HistoryWords.title(of: HistoryMoment(event: $0)) } == ["Before going to a bookmark"])
    }

    @Test("a quiet place is kept every five minutes, and only for a book that has moved")
    func quietPlaces() async throws {
        recorder.started(uuid, mode: .listening, source: .device, at: Told.place(10, 0))
        // The writer's tick, every fifteen seconds for eleven minutes.
        for step in 1 ... 44 {
            clock.now += 15_000
            recorder.passing(uuid, mode: .listening, source: .device, at: Told.place(10, Double(step) * 15))
        }
        recorder.started(uuid, mode: .listening, source: .device, at: Told.place(10, 660))
        clock.now += 10 * Told.minute
        recorder.passing(uuid, mode: .listening, source: .device, at: Told.place(10, 600))
        let kept = try await lines()
        #expect(kept.map(\.kind) == [.started, .tick, .tick])
        #expect(kept.map(\.place.clock) == [0, 300, 600])
    }

    @Test("the sleep timer's end is one line, and a stop when timers are not kept", arguments: [true, false])
    func theTimersEnd(kept: Bool) async throws {
        clock.keeping.sleepTimer = kept
        recorder.started(uuid, mode: .listening, source: .device, at: Told.place(10, 0))
        recorder.sleepTimerSet(uuid, for: 1800, mode: .listening, source: .device, at: Told.place(10, 10))
        recorder.sleepTimerEnded(uuid, mode: .listening, source: .device, at: Told.place(12, 10))
        recorder.paused(uuid, mode: .listening, source: .device, at: Told.place(12, 10))
        #expect(try await lines().map(\.kind) == (kept ? [.started, .sleepSet, .sleepEnded] : [.started, .paused]))
    }

    @Test("nothing is kept that the reader has turned off")
    func whatIsTurnedOff() async throws {
        func everything() {
            recorder.opened(uuid, at: Told.place(8, page: "61"))
            recorder.started(uuid, mode: .listening, source: .device, at: Told.place(10, 0))
            recorder.skipping(uuid, by: 30, mode: .listening, source: .device, from: Told.place(10, 1))
            recorder.moving(uuid, to: nil, mode: .listening, source: .device, from: Told.place(10, 2))
            recorder.sleepTimerSet(uuid, for: nil, mode: .listening, source: .device, at: Told.place(10, 3))
            recorder.passing(uuid, mode: .listening, source: .device, at: Told.place(10, 4))
            clock.now += 6 * Told.minute
            recorder.passing(uuid, mode: .listening, source: .device, at: Told.place(10, 5))
            recorder.paused(uuid, mode: .listening, source: .device, at: Told.place(10, 6))
            recorder.serverMoved(uuid, to: Told.place(12, 0), from: Told.place(10, 6))
        }
        clock.keeping = HistoryKeeping(starts: false, moves: false, sleepTimer: false, ticks: false)
        everything()
        // "Places from your other devices are kept too."
        #expect(try await lines().map(\.kind) == [.placeBefore, .serverPlace])
        try await store.clearHistory()
        clock.keeping = HistoryKeeping(keeps: false)
        everything()
        #expect(try await lines().isEmpty)
    }

    @Test("a page counted late puts its number on the line already kept")
    func aPageCountedLate() async throws {
        let more = recorder.opened(uuid, at: Told.place(8))
        more(Told.place(8, page: "61"))
        #expect(try await lines().map(\.place.page) == ["61"])
    }

    @Test("changing one's mind takes the way back out of the list, and the start at its end")
    func changingOnesMind() async throws {
        recorder.started(uuid, mode: .listening, source: .device, at: Told.place(10, 0))
        recorder.wentBack(uuid, from: Told.place(13, 372), mode: .listening, source: .device)
        recorder.started(uuid, mode: .listening, source: .device, at: Told.place(10, 0))
        #expect(try await lines().map(\.kind) == [.started, .wentBack, .started])
        recorder.tookBackGoingBack(uuid, isPlaying: true)
        #expect(try await lines().map(\.kind) == [.started])
        // Still the sitting it was: a start would be a second one.
        recorder.started(uuid, mode: .listening, source: .device, at: Told.place(13, 372))
        #expect(try await lines().map(\.kind) == [.started])
    }

    // MARK: - Kept, and not for ever

    @Test("a line comes back as it was written, for its own book")
    func roundTrip() async throws {
        var line = Told.event(.beforeSkip, 1, Told.place(11, 117), seconds: -45)
        var other = line
        other.bookUUID = "another-book"
        line.id = try await store.addHistory(line)
        _ = try await store.addHistory(other)
        #expect(try await store.history(of: uuid) == [line])
        line.seconds = -60
        try await store.updateHistory(line)
        #expect(try await store.history(of: uuid).map(\.seconds) == [-60])
        #expect(try await store.history(of: "another-book").map(\.seconds) == [-45])
        try await store.clearHistory(of: uuid)
        #expect(try await store.history(of: uuid).isEmpty)
        #expect(try await store.history(of: "another-book").count == 1)
    }

    @Test("old lines go after thirty days, and a book keeps only so many")
    func pruning() async throws {
        for minutes in 0 ... 9 {
            _ = try await store.addHistory(Told.event(.tick, Double(minutes), Told.place(10, Double(minutes) * 60)))
        }
        var other = Told.event(.tick, 0, Told.place(1, 0))
        other.bookUUID = "another-book"
        _ = try await store.addHistory(other)
        try await store.pruneHistory(before: Told.evening + 2 * Told.minute, perBook: 5)
        #expect(try await store.history(of: uuid).map(\.place.clock) == [300, 360, 420, 480, 540])
        #expect(try await store.history(of: "another-book").isEmpty)
    }

    /// With the history turned off no line is added, and the old ones still go.
    @Test("a library opened again has let go of what is older than thirty days")
    func openingPrunes() async throws {
        let now = Date().timeIntervalSince1970 * 1000
        for days in [31.0, 29] {
            var line = Told.event(.tick, 0, Told.place(10, days))
            line.at = now - days * 24 * 60 * Told.minute
            _ = try await store.addHistory(line)
        }
        let again = try LibraryStore(serverKey: "https://library.example", directory: directory)
        #expect(try await again.history(of: uuid).map(\.place.clock) == [29])
    }

    @Test("the history goes with the account it was made on")
    func theAccountsHistoryGoes() async throws {
        _ = try await store.addHistory(Told.event(.tick, 1, Told.place(10, 60)))
        try await store.setServerPlaces([uuid: Told.evening], at: Told.evening + 1)
        #expect(try await store.serverPlaces()[uuid] == .init(stamp: Told.evening, at: Told.evening + 1))
        try await store.clearAccountData()
        #expect(try await store.history(of: uuid).isEmpty)
        #expect(try await store.serverPlaces().isEmpty)
    }
}
