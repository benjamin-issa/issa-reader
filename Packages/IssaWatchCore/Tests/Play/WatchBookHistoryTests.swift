import Foundation
import IssaCore
import Testing

@testable import IssaPlayback
@testable import IssaWatchCore

/// The Watch's short list of places, and the way back from each of its rows.
@Suite("Sync history on the Watch")
@MainActor
struct WatchBookHistoryTests {
    private typealias Rig = WatchListeningSessionTests.Rig
    private static let bookID = WatchListeningSessionTests.bookID

    /// A Watch signed in to a library, with twenty hours of book over the
    /// fixture's six short files: three chunks of half a minute, then three
    /// long ones. Nothing plays, so that nothing moves by itself: the speaker
    /// question is never answered.
    private static func rig() async throws -> Rig {
        let rig = await Rig()
        try rig.claimLengths([30, 30, 30, 24_000, 24_000, 24_000])
        try await rig.signIn(holding: nil)
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        return rig
    }

    /// The kinds of the list's rows, from the top.
    private static func rows(_ rig: Rig) async -> [HistoryEvent.Kind] {
        await rig.session.history.settle()
        return rig.session.history.moments.map(\.event.kind)
    }

    @Test("each move leaves the place it left, and the list's middle row and its last one go back to their own")
    func goingBack() async throws {
        let rig = try await Self.rig()
        await rig.session.open()
        let coordinator = try rig.coordinator
        #expect(rig.session.history.isOffered)
        #expect(await Self.rows(rig) == [], "opening a book is not a place left")

        // From the first chunk by a skip, from the second by a chapter, and
        // from the sixth by the scrubber.
        await rig.session.skip(by: 30.05)
        rig.time.advance(by: 60)
        await rig.session.play(chapter: 3)
        rig.time.advance(by: 60)
        await rig.session.seek(toBookTime: 60.02)
        #expect(coordinator.trackIndex == 2)
        #expect(await Self.rows(rig) == [.beforeMove, .beforeMove, .beforeSkip])
        let left = rig.session.history.moments
        #expect(left.map(\.place.audioHref) == [5, 1, 0].map { coordinator.tracks[$0].href })
        #expect(left.last?.event.seconds == 30.05)

        // The middle row.
        rig.time.advance(by: 60)
        await rig.session.goBack(to: left[1].place)
        #expect(coordinator.trackIndex == 1)
        let middle = try #require(await rig.places.place(for: Self.bookID))
        #expect(middle.anchor.audioHref == coordinator.tracks[1].href)
        #expect(abs(middle.anchor.offset - 0.05) < 0.001)
        #expect(middle.timestamp == rig.time.milliseconds, "the place chosen was not saved at once")

        // The place it was left from is a row of its own, and the last row
        // is still the first place of all.
        #expect(await Self.rows(rig) == [.wentBack, .beforeMove, .beforeMove, .beforeSkip])
        let now = rig.session.history.moments
        #expect(now[0].place.audioHref == coordinator.tracks[2].href)
        rig.time.advance(by: 60)
        await rig.session.goBack(to: try #require(now.last).place)
        #expect(coordinator.trackIndex == 0)
        #expect(coordinator.bookTime < 0.01)
        #expect(await rig.places.place(for: Self.bookID)?.anchor.audioHref == coordinator.tracks[0].href)
        await rig.session.settle()
        await rig.tearDown()
    }

    /// The bar that offers "Back to" is up for eight seconds.
    @Test("a book opened at another device's place keeps the Watch's own in the list, and goes back to it")
    func anotherDevicesPlace() async throws {
        let rig = await Rig()
        let own = try await rig.leaveOwnPlace()
        try await rig.signIn(holding: PlayFixtures.audioPosition(
            href: "OEBPS/Audio/track3.mp3", within: 0.25, of: 0.9, timestamp: own.timestamp + 60_000))
        await rig.session.open()
        let coordinator = try rig.coordinator
        #expect(coordinator.trackIndex == 5)

        #expect(await Self.rows(rig) == [.serverPlace, .placeBefore])
        let mine = try #require(rig.session.history.moments.last)
        #expect(mine.place.audioHref == own.anchor.audioHref)
        #expect(mine.place.chapter == "Chapter 1")
        rig.time.advance(by: 60)
        await rig.session.goBack(to: mine.place)
        #expect(coordinator.trackIndex == 0)
        #expect(rig.session.pickedUp == nil)
        #expect(await rig.places.place(for: Self.bookID)?.anchor.audioHref == own.anchor.audioHref)
        await rig.session.settle()
        await rig.tearDown()
    }

    @Test("listening, and the sleep timer that ended it, are lines")
    func theSleepTimer() async throws {
        let rig = try await Self.rig()
        rig.sound.answer = SoundActivation(activated: true, route: .headphones(name: "AirPods Pro"))
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.isPlaying)
        rig.time.advance(by: 1)
        rig.session.history.sleepTimerSet(.duration(30 * 60))
        rig.time.advance(by: 30 * 60)
        // As the player's model does it: told first, and the book stopped by it.
        rig.session.history.sleepTimerEnded()
        rig.session.pause()
        #expect(await Self.rows(rig) == [.sleepEnded, .sleepSet, .started])

        let lines = rig.session.history.moments.map { WatchHistoryLine($0) { _ in "22:57" } }
        #expect(lines.map(\.detail) == [
            "Sleep timer ended · 22:57", "Sleep timer set, 30 min · 22:57", "Started · 22:57",
        ])
        #expect(lines.last?.place == "Ch. 1 · 0:00")
        await rig.tearDown()
    }

    @Test("turned off on the iPhone nothing is kept and no list is offered; cleared there, the Watch's go too")
    func theIPhonesSwitch() async throws {
        let rig = try await Self.rig()
        await rig.session.open()
        let history = rig.session.history
        await rig.session.skip(by: 30.05)
        #expect(await Self.rows(rig) == [.beforeSkip])

        // Off: what is there stays, out of sight, as it does on the iPhone.
        var settings = WatchSettings()
        settings.set(\.keepsHistory, to: false, at: rig.time.date, on: .phone)
        await history.follow(settings)
        #expect(!history.isOffered)
        rig.time.advance(by: 60)
        await rig.session.skip(by: 30)
        #expect(await Self.rows(rig) == [.beforeSkip])

        // Cleared, and on again.
        rig.time.advance(by: 60)
        settings.set(\.keepsHistory, to: true, at: rig.time.date, on: .phone)
        settings.set(\.historyClearedAt, to: Int64(rig.time.milliseconds), at: rig.time.date, on: .phone)
        await history.follow(settings)
        #expect(history.isOffered)
        #expect(await Self.rows(rig) == [])
        rig.time.advance(by: 60)
        await rig.session.skip(by: -15)
        #expect(await Self.rows(rig) == [.beforeSkip])
        // The clearing is heard once, and not again by what came after it.
        await history.follow(settings)
        #expect(await Self.rows(rig) == [.beforeSkip])
        await rig.session.settle()
        await rig.tearDown()
    }

    /// The Action button can have a book open before the library has said who
    /// is signed in; and a sign-out leaves the book in the wearer's ears.
    @Test("a sign-in that comes later is where the history is kept, and a sign-out leaves nothing in it")
    func theSignInComesAndGoes() async throws {
        let rig = await Rig()
        try rig.claimLengths([30, 30, 30, 24_000, 24_000, 24_000])
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.session.open()
        await rig.session.skip(by: 30.05)
        #expect(!rig.session.history.isOffered)

        try await rig.signIn(holding: nil)
        await rig.session.libraryChanged()
        #expect(rig.session.history.isOffered)
        rig.time.advance(by: 60)
        await rig.session.skip(by: 30)
        #expect(await Self.rows(rig) == [.beforeSkip])

        // Signed out as the app does it: let go of, and then cleared.
        let store = try #require(await rig.fakes.sync.library()).store
        rig.time.advance(by: 60)
        await rig.session.skip(by: -15)
        await rig.fakes.sync.signIn(nil)
        await rig.session.libraryChanged()
        #expect(try await store.history(of: Self.bookID).count == 2, "what was told before is written before")
        try await store.clearAccountData()
        #expect(!rig.session.history.isOffered)
        rig.time.advance(by: 60)
        await rig.session.play(chapter: 3)
        #expect(await Self.rows(rig) == [])
        #expect(try await store.history(of: Self.bookID).isEmpty, "a line outlived the sign-out")
        await rig.session.settle()
        await rig.tearDown()
    }

    @Test("a Watch with no sign-in has nowhere to keep a history, and offers none")
    func signedOut() async throws {
        let rig = await Rig()
        await rig.session.open()
        await rig.session.skip(by: 0.05)
        #expect(!rig.session.history.isOffered)
        #expect(await Self.rows(rig) == [])
        await rig.tearDown()
    }
}
