import Foundation
import IssaCore
import IssaEPUB
import Testing

@testable import IssaPlayback
@testable import IssaWatchCore

private actor SessionTokens: TokenProviding {
    func currentToken() async -> String? { "watch-test-token" }
    func invalidate() async {}
}

/// A server nothing reaches: every request fails the way a Watch out of
/// range of a home network fails it.
private final class UnreachableServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

/// One book listened to on the Watch, from opening it to its last chunk.
///
/// Over the playback package's own six-chunk read-along, with real files and
/// the real engine. What a Mac has no way to stage (which output the Watch
/// offers, whether it is charging, headphones leaving) comes from a stand-in
/// that answers as the Watch would; what the audio itself would do when a
/// chunk runs out is delivered by hand, so that no test waits on a sound
/// card.
@Suite("Listening to a book on the Watch")
@MainActor
struct WatchListeningSessionTests {
    static let bookID = "8f0f6e0a-41c7-4d7c-9d55-0a3c5f6f1b11"

    @MainActor
    final class Rig {
        let fakes = PlayerStubs()
        let sound = PlayerSoundStub()
        let time = PlayerTestTime()
        let sleeper = PlayerManualSleep()
        let clock = WatchListeningClock()
        let places: WatchPlaceStore
        let scratch: URL
        let audio: URL
        private(set) var session: WatchListeningSession!

        init(onShelf: Bool = true) async {
            scratch = PlayFixtures.scratch("session")
            audio = scratch.appending(path: "audio", directoryHint: .isDirectory)
            places = WatchPlaceStore(directory: scratch.appending(path: "places"))
            if onShelf {
                await fakes.shelf.add(
                    WatchListeningSessionTests.bookID,
                    files: WatchBookFiles(
                        archive: PlayFixtures.readalong("readalong-v3"), audioDirectory: audio),
                    details: WatchBookDetails(title: "The Patient Record of the Days", author: "A. Fixture"))
            }
            session = makeSession()
        }

        /// The book as the next launch finds it: closed, and not yet opened.
        func startAgain() {
            session = makeSession()
        }

        /// The Watch's own place, as an earlier listen would have left it: a
        /// twentieth of a second into the first chunk, two minutes ago.
        func leaveOwnPlace() async throws -> WatchPlace {
            let book = try WatchReadaloud.open(
                archive: PlayFixtures.readalong("readalong-v3"), audioDirectory: audio, title: nil)
            let href = book.hrefs[0]
            let place = WatchPlace(
                anchor: AudioAnchor(audioHref: href, offset: 0.05, writtenAt: time.date.timeIntervalSince1970 - 120),
                bookTime: 0.05, totalDuration: book.manifest.totalDuration, chapterNumber: 1,
                locator: AudioLocator.make(
                    manifest: book.manifest, trackIndex: 0,
                    bookProgress: 0.05 / book.manifest.totalDuration, chapterTitle: "Chapter One"),
                timestamp: time.milliseconds - 120_000)
            await places.save(place, for: WatchListeningSessionTests.bookID)
            return place
        }

        /// A session over the same Watch: what the next opening of the book
        /// is, or a second book in the same sitting.
        func makeSession() -> WatchListeningSession {
            let time = time
            let sleeper = sleeper
            return WatchListeningSession(bookID: WatchListeningSessionTests.bookID, dependencies: .init(
                ports: fakes.ports, sound: sound, places: places, clock: clock,
                now: { time.date }, sleep: { await sleeper.sleep($0) }))
        }

        func reopen() async {
            await session.close()
            session = makeSession()
            await session.open()
        }

        var coordinator: AudiobookCoordinator {
            get throws { try #require(session.coordinator) }
        }

        /// The chunk now loaded ran out, as the audio reports when it does.
        func chunkEnds() throws {
            try coordinator.player.onFinishedFile?()
        }

        /// Every chunk runs out in turn, the last one too, and the shelf has
        /// been told the book was finished.
        func runToTheEnd() async throws {
            let coordinator = try coordinator
            for next in 1 ..< coordinator.tracks.count {
                try #require(await playerEventually { await self.session.unpackedChunks().contains(next) })
                try chunkEnds()
                try #require(await playerEventually { coordinator.trackIndex == next })
            }
            try chunkEnds()
            try #require(await playerEventually {
                await self.fakes.shelf.finished == [WatchListeningSessionTests.bookID]
            })
        }

        /// The lengths of the book's six chunks, as an earlier listen would
        /// have measured them: what the clock of the next opening runs on.
        /// The files themselves stay the fixture's, an eighth of a second.
        func claimLengths(_ seconds: [TimeInterval]) throws {
            let book = try WatchReadaloud.open(
                archive: PlayFixtures.readalong("readalong-v3"), audioDirectory: audio, title: nil)
            try #require(book.hrefs.count == seconds.count)
            try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
            try ChunkDurations.save(
                Dictionary(uniqueKeysWithValues: zip(book.hrefs, seconds)), toDirectory: audio)
        }

        /// How many places the shelf has been told of.
        func placesKept() async -> Int {
            await fakes.shelf.places[WatchListeningSessionTests.bookID]?.count ?? 0
        }

        /// A library the Watch is signed in to and cannot reach, holding
        /// this position for the book.
        func signIn(holding position: StoredPosition?) async throws {
            let store = try LibraryStore(serverKey: "https://library.example", directory: scratch)
            try await store.upsert(PlayFixtures.book(
                WatchListeningSessionTests.bookID, status: "Reading", position: position))
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [UnreachableServer.self]
            await fakes.sync.signIn(WatchLibrarySync(
                store: store,
                client: APIClient(
                    baseURL: URL(string: "https://library.example")!, tokens: SessionTokens(),
                    session: URLSession(configuration: configuration)),
                generation: .v3))
        }

        func tearDown() async {
            await session.close()
            sleeper.wakeAll()
            try? FileManager.default.removeItem(at: scratch)
        }
    }

    // MARK: - Opening

    @Test("a book opens at its beginning, paused, with its first chunks unpacked and nothing else")
    func opening() async throws {
        let rig = await Rig()
        await rig.session.open()

        #expect(rig.session.phase == .ready)
        #expect(!rig.session.isPlaying)
        let coordinator = try rig.coordinator
        #expect(coordinator.tracks.count == 6)
        #expect(coordinator.chapters.count == 4)
        #expect(coordinator.trackIndex == 0)
        #expect(coordinator.bookTime == 0)
        #expect(coordinator.player.currentAudioHref != nil, "the chunk is open, ready for Play")
        #expect(rig.sound.activations == 0, "opening a book asks the Watch for nothing")
        #expect(await rig.fakes.shelf.opened == [Self.bookID])
        #expect(await playerEventually { await rig.session.unpackedChunks() == [0, 1, 2] })
        #expect(rig.session.state?.bookTitle == "The Patient Record of the Days")
        #expect(rig.session.state?.chapterCount == 4)
        #expect(rig.session.pickedUp == nil)
        #expect(!rig.session.isHeld)
        await rig.tearDown()
    }

    @Test("a book that is not on the Watch, or whose archive is gone, says it will not play")
    func unplayable() async throws {
        let absent = await Rig(onShelf: false)
        await absent.session.open()
        #expect(absent.session.phase == .unplayable)
        await absent.tearDown()

        let missing = await Rig(onShelf: false)
        await missing.fakes.shelf.add(
            Self.bookID,
            files: WatchBookFiles(
                archive: missing.scratch.appending(path: "gone.epub"), audioDirectory: missing.audio),
            details: WatchBookDetails(title: "Gone"))
        await missing.session.open()
        #expect(missing.session.phase == .unplayable)
        await missing.session.play()
        #expect(!missing.session.isPlaying)
        #expect(missing.sound.activations == 0)
        await missing.tearDown()
    }

    /// A screen left while its book opened cancelled the opening, and the
    /// book then said "This book won't play" until another replaced it.
    @Test("an opening whose caller gave up part-way leaves the book closed, not unplayable, and it opens when asked for again")
    func aCancelledOpening() async throws {
        let rig = await Rig()
        let session: WatchListeningSession = rig.session
        let opening = Task { await session.open() }
        opening.cancel()
        await opening.value
        #expect(rig.session.phase == .closed)
        #expect(rig.session.coordinator == nil)
        #expect(await rig.fakes.shelf.opened == [Self.bookID])
        #expect(await rig.fakes.shelf.closed == [Self.bookID], "the player let go of what it never opened")

        #expect(rig.session.phase.opensWhenAskedFor)
        await rig.session.open()
        #expect(rig.session.phase == .ready)
        await rig.session.play()
        #expect(rig.session.isPlaying)
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("a player asked for its book again opens it only where it never opened, or would not open or play")
    func whatAskingAgainOpens() {
        #expect(WatchListeningSession.Phase.closed.opensWhenAskedFor)
        #expect(WatchListeningSession.Phase.unplayable.opensWhenAskedFor)
        #expect(!WatchListeningSession.Phase.opening.opensWhenAskedFor)
        #expect(!WatchListeningSession.Phase.ready.opensWhenAskedFor)
    }

    @Test("a book closed before the shelf heard it was opening stays closed: never ready, never in the player, never played")
    func closedEarlyInItsOpening() async throws {
        let rig = await Rig()
        await rig.fakes.shelf.holdFiles()
        let session: WatchListeningSession = rig.session
        let opening = Task { await session.open() }
        #expect(await playerEventually { await rig.fakes.shelf.filesAsked == 1 })
        #expect(rig.session.phase == .opening)

        await rig.session.close()
        await rig.fakes.shelf.releaseFiles()
        await opening.value
        #expect(rig.session.phase == .closed)
        #expect(rig.session.coordinator == nil)
        #expect(await rig.fakes.shelf.opened.isEmpty, "a closed book was recorded as the one in the player")
        await rig.session.play()
        #expect(rig.sound.activations == 0)
        await rig.tearDown()
    }

    @Test("a book closed after the shelf heard it was opening stays closed, and the shelf hears once that it left")
    func closedLateInItsOpening() async throws {
        let rig = await Rig()
        // The library is asked where the book was left after the shelf has
        // been told the book is in the player.
        await rig.fakes.sync.hold()
        let session: WatchListeningSession = rig.session
        let opening = Task { await session.open() }
        #expect(await playerEventually { await rig.fakes.sync.asked == 1 })
        #expect(await rig.fakes.shelf.opened == [Self.bookID])

        await rig.session.close()
        #expect(await rig.fakes.shelf.closed == [Self.bookID])
        await rig.fakes.sync.release()
        await opening.value
        #expect(rig.session.phase == .closed, "the book closed while it opened came back")
        #expect(rig.session.coordinator == nil)
        #expect(await rig.fakes.shelf.opened == [Self.bookID])
        #expect(await rig.fakes.shelf.closed == [Self.bookID])
        await rig.session.play()
        #expect(rig.sound.activations == 0)
        await rig.tearDown()
    }

    @Test("a press of Play the book is closed under, while the Watch decides about the audio, plays nothing and shows nothing")
    func closedWhilePlayWaits() async throws {
        let rig = await Rig()
        await rig.session.open()
        let coordinator = try rig.coordinator
        rig.sound.holdAnswer()
        let session: WatchListeningSession = rig.session
        let pressing = Task { await session.play() }
        #expect(await playerEventually { rig.sound.activations == 1 })

        await rig.session.close()
        #expect(coordinator.player.sessionsEnded == 1, "the close gave back what it held")
        rig.sound.releaseAnswer()
        await pressing.value
        #expect(!coordinator.player.isPlaying, "the closed book sounded")
        #expect(rig.session.phase == .closed)
        #expect(rig.session.badge == nil)
        #expect(rig.session.prompt == nil)
        // The Watch gave the audio after the close: given back again, or
        // the Watch would hold it, and the music it stopped would stay
        // stopped, for a book nobody is listening to.
        #expect(coordinator.player.sessionsEnded == 2, "the audio the Watch gave after the close was kept")
        #expect(rig.session.audioReleases == 1)
        await rig.tearDown()
    }

    // MARK: - The window follows

    @Test("as each chunk runs out the next is already there, the window moves on, and the last one ends the book")
    func theWindowFollowsToTheEnd() async throws {
        let rig = await Rig()
        await rig.session.open()
        let coordinator = try rig.coordinator
        var ended = 0
        rig.session.onFinished = { ended += 1 }

        let windows: [Set<Int>] = [[0, 1, 2, 3], [1, 2, 3, 4], [2, 3, 4, 5], [3, 4, 5], [4, 5]]
        for (step, expected) in windows.enumerated() {
            let next = step + 1
            // Unpacked before it is wanted: this is the chunk the engine
            // opens the moment the one before it ends.
            #expect(await playerEventually { await rig.session.unpackedChunks().contains(next) })
            try rig.chunkEnds()
            #expect(await playerEventually { coordinator.trackIndex == next }, "chunk \(next) did not open")
            #expect(coordinator.player.currentAudioHref == coordinator.tracks[next].href)
            #expect(
                await playerEventually { await rig.session.unpackedChunks() == expected },
                "after chunk \(next) opened the window was not \(expected.sorted())")
        }
        #expect(!rig.session.isFinished)

        // The last chunk runs out.
        try rig.chunkEnds()
        #expect(rig.session.isFinished)
        #expect(await playerEventually { ended == 1 })
        #expect(await rig.fakes.shelf.finished == [Self.bookID])
        let place = try #require(await rig.places.place(for: Self.bookID))
        #expect(place.locator.totalProgression == 1, "heard to the end is the end, whatever the clock made of it")
        #expect(place.locator.href == coordinator.tracks[5].href)
        // Only once.
        try rig.chunkEnds()
        #expect(await !playerEventually { ended == 2 })
        await rig.tearDown()
    }

    @Test("Play at the end of a book starts it again")
    func playAtTheEnd() async throws {
        let rig = await Rig()
        await rig.session.open()
        try await rig.runToTheEnd()
        #expect(rig.session.isFinished)

        await rig.session.play()
        let coordinator = try rig.coordinator
        #expect(coordinator.trackIndex == 0)
        #expect(coordinator.chapterIndex == 0)
        #expect(!rig.session.isFinished)
        rig.session.pause()
        await rig.tearDown()
    }

    /// Back fifteen seconds after the end, then Play, started the book
    /// from nothing and saved nothing as a place the wearer had chosen,
    /// over the end the server had been told of.
    @Test("moved back from the end, a book has not ended: Play carries on from there, and the place saved is there")
    func movedBackFromTheEnd() async throws {
        let rig = await Rig()
        await rig.session.open()
        try await rig.runToTheEnd()
        let coordinator = try rig.coordinator
        let end = coordinator.bookTime
        #expect(await rig.placesKept() == 1, "the end, saved as the end")

        await rig.session.skip(by: -15)
        #expect(!rig.session.isFinished)
        await rig.session.play()
        #expect(coordinator.trackIndex >= 3, "the book was started again from its beginning")
        rig.session.pause()

        #expect(await playerEventually { await rig.placesKept() >= 2 })
        let kept = await rig.fakes.shelf.places[Self.bookID] ?? []
        #expect(kept.dropFirst().allSatisfy { $0.bookTime > end - 20 }, "saved at \(kept.map(\.bookTime))")
        await rig.tearDown()
    }

    // MARK: - Sound

    @Test("with headphones Play plays, and says which headphones")
    func headphones() async throws {
        let rig = await Rig()
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.isPlaying)
        #expect(rig.session.badge == .headphones(name: "AirPods Pro"))
        #expect(rig.session.prompt == nil)
        #expect(rig.sound.activations == 1, "the Watch is asked for the audio before every play")
        rig.session.pause()
        #expect(!rig.session.isPlaying)

        await rig.session.togglePlayPause()
        #expect(rig.session.isPlaying)
        #expect(rig.sound.activations == 2)
        await rig.session.togglePlayPause()
        #expect(!rig.session.isPlaying)
        #expect(rig.sound.activations == 2, "a pause asks for nothing")
        await rig.tearDown()
    }

    @Test("on the speaker it asks first, plays on a yes, shows the bar, and settles into the chip")
    func theSpeakerQuestion() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.session.open()

        await rig.session.play()
        #expect(!rig.session.isPlaying, "nothing sounds until the wearer has answered")
        #expect(rig.session.prompt == .speakerQuestion)
        #expect(rig.sound.hasPlayedFromSpeaker, "and the Watch is now known to have a speaker")
        #expect(rig.session.audioReleases == 0)

        await rig.session.playOnSpeaker()
        #expect(rig.session.isPlaying)
        #expect(rig.session.prompt == nil)
        #expect(rig.session.badge == .speakerBar)
        rig.session.pause()

        #expect(await playerEventually { rig.sleeper.count(WatchTimings.speakerBarSettles) == 1 })
        rig.sleeper.wake(WatchTimings.speakerBarSettles)
        #expect(await playerEventually { rig.session.badge == .speakerChip })

        // Asked once a session: the next play goes straight to the chip.
        await rig.session.play()
        #expect(rig.session.isPlaying)
        #expect(rig.session.badge == .speakerChip)
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("the answer holds for a second book in the same sitting, and not for one half an hour later")
    func onceASession() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.session.open()
        await rig.session.playOnSpeaker()
        rig.session.pause()

        // Another opening, minutes later.
        rig.time.advance(by: 10 * 60)
        await rig.reopen()
        await rig.session.play()
        #expect(rig.session.isPlaying)
        #expect(rig.session.prompt == nil)
        rig.session.pause()

        rig.time.advance(by: ListeningSessionClock.idleLimit)
        await rig.reopen()
        await rig.session.play()
        #expect(!rig.session.isPlaying)
        #expect(rig.session.prompt == .speakerQuestion)
        await rig.tearDown()
    }

    @Test("told never to use the speaker, it stops, gives the audio back and says where to connect headphones")
    func neverTheSpeaker() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.fakes.settings.use(.never)
        await rig.session.open()
        await rig.session.play()
        #expect(!rig.session.isPlaying)
        #expect(rig.session.prompt == .connectInControlCentre)
        #expect(rig.session.audioReleases == 1)

        // Headphones connected in Control Centre, then Try again.
        rig.sound.answer = SoundActivation(activated: true, route: .headphones(name: "AirPods Pro"))
        await rig.session.tryAgain()
        #expect(rig.session.isPlaying)
        #expect(rig.session.prompt == nil)
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("always allowed, it plays on the speaker without asking")
    func alwaysTheSpeaker() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.fakes.settings.use(.alwaysAllow)
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.isPlaying)
        #expect(rig.session.badge == .speakerBar)
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("refused on the charger it says there is no speaker while charging; off it, to connect headphones")
    func refused() async throws {
        let rig = await Rig()
        rig.sound.answer = .refused
        rig.sound.isCharging = true
        await rig.session.open()
        await rig.session.play()
        #expect(!rig.session.isPlaying)
        #expect(rig.session.prompt == .noSpeakerWhileCharging)

        rig.sound.isCharging = false
        await rig.session.chooseHeadphones()
        #expect(rig.session.prompt == .connectHeadphones)
        #expect(rig.sound.activations == 2, "Choose headphones asks the Watch again, which is what shows its list")

        // The wearer picks a pair from the system's list.
        rig.sound.answer = SoundActivation(activated: true, route: .headphones(name: "Beats"))
        await rig.session.chooseHeadphones()
        #expect(rig.session.isPlaying)
        #expect(rig.session.badge == .headphones(name: "Beats"))
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("Choose headphones from the question stops and says where to connect them; the next play asks again")
    func headphonesInsteadOfTheSpeaker() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.prompt == .speakerQuestion)

        await rig.session.chooseHeadphones()
        #expect(rig.session.prompt == .connectInControlCentre)
        #expect(!rig.session.isPlaying)
        #expect(rig.session.audioReleases == 1)
        #expect(rig.sound.activations == 1, "no call brings up the list while the speaker is there")

        await rig.session.tryAgain()
        #expect(rig.session.prompt == .speakerQuestion, "still no headphones: the question, not the speaker")
        await rig.tearDown()
    }

    @Test("headphones coming out pause the book and say why, and the next play asks about the speaker again")
    func headphonesComeOut() async throws {
        let rig = await Rig()
        await rig.fakes.settings.use(.askEachSession)
        await rig.session.open()
        // The speaker was allowed earlier in the sitting.
        rig.clock.session.allowSpeaker(at: rig.time.date)
        await rig.session.play()
        #expect(rig.session.badge == .headphones(name: "AirPods Pro"))
        let coordinator = try rig.coordinator

        // What the player does when its output goes: it pauses, then says so.
        coordinator.player.pause(reason: .routeLoss)
        coordinator.player.onRouteLoss?()

        #expect(!rig.session.isPlaying)
        #expect(rig.session.disconnection == .init(name: "AirPods Pro"))
        #expect(rig.session.badge == nil)
        #expect(rig.session.audioReleases == 1)

        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.session.play()
        #expect(!rig.session.isPlaying, "never out loud by itself")
        #expect(rig.session.prompt == .speakerQuestion)
        #expect(rig.session.disconnection != nil, "the card stays until something plays")

        await rig.session.playOnSpeaker()
        #expect(rig.session.isPlaying)
        #expect(rig.session.disconnection == nil)
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("sound that moves to the speaker under a playing book is stopped; sound that moves to headphones is followed")
    func theRouteMoves() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.fakes.settings.use(.alwaysAllow)
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.badge == .speakerBar)
        // Headphones connect while the speaker plays.
        rig.sound.route(.headphones(name: "AirPods Pro"))
        #expect(rig.session.isPlaying)
        #expect(rig.session.badge == .headphones(name: "AirPods Pro"))
        // And the system drops back to the speaker without stopping.
        rig.sound.route(.speaker)
        #expect(!rig.session.isPlaying)
        #expect(rig.session.disconnection == .init(name: "AirPods Pro"))
        await rig.tearDown()
    }

    @Test("the Sound list shows where the sound is going")
    func theSoundList() async throws {
        let rig = await Rig()
        await rig.session.open()
        #expect(rig.session.soundRows == [.chooseHeadphones])
        await rig.session.play()
        #expect(rig.session.soundRows == [.headphones(name: "AirPods Pro"), .chooseHeadphones])
        rig.session.pause()
        await rig.tearDown()
    }

    // MARK: - Outputs that settle late

    static let airPods = SoundRoute.headphones(name: "AirPods Pro")
    static let look = WatchTimings.routeLookEvery

    /// The Watch said yes and listed nothing, and the headphones were in its
    /// list a moment later: read at once, that was "Connect headphones" to a
    /// wearer with them in.
    @Test("given the audio with nowhere listed, the outputs are looked at again, and headphones listed a moment later play")
    func headphonesListedLate() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .nowhere)
        await rig.session.open()
        let session: WatchListeningSession = rig.session
        let pressing = Task { await session.play() }

        #expect(await playerEventually { rig.sleeper.count(Self.look) == 1 }, "nowhere was believed at once")
        #expect(!rig.session.isPlaying)
        #expect(rig.session.prompt == nil, "a screen went up before the outputs settled")
        // Listed now, with nothing said about it.
        rig.sound.answer.route = Self.airPods
        rig.sleeper.wake(Self.look)
        await pressing.value

        #expect(rig.session.isPlaying)
        #expect(rig.session.badge == .headphones(name: "AirPods Pro"))
        #expect(rig.session.prompt == nil)
        #expect(rig.sound.activations == 1, "the Watch was asked twice for the audio it had given")
        let record = try #require(rig.sound.records.last)
        #expect(record.given)
        #expect(record.outputs == [SoundOutput(portType: "BluetoothA2DPOutput", name: "AirPods Pro")])
        #expect(record.routeWait != nil, "the record does not say the outputs were waited for")
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("a change of outputs while they are being waited for is looked at at once")
    func headphonesAnnouncedLate() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .nowhere)
        await rig.session.open()
        let session: WatchListeningSession = rig.session
        let pressing = Task { await session.play() }
        #expect(await playerEventually { rig.sleeper.count(Self.look) == 1 })

        // No look's wait is ended: the change is what is heard.
        rig.sound.route(Self.airPods)
        await pressing.value

        #expect(rig.session.isPlaying)
        #expect(rig.session.badge == .headphones(name: "AirPods Pro"))
        #expect(rig.sound.activations == 1)
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("given the audio and still nowhere after two seconds of looking, it says to connect headphones")
    func nowhereAfterLooking() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .nowhere)
        await rig.session.open()
        let session: WatchListeningSession = rig.session
        let pressing = Task { await session.play() }

        try #require(await playerEventually { rig.sleeper.count(Self.look) == 1 }, "the first look never began")
        // Most of the two seconds go by: the last look is only what is left.
        rig.time.advance(by: 1.9)
        rig.sleeper.wake(Self.look)
        try #require(await playerEventually { rig.sleeper.count(near: 0.1) == 1 }, "the last look was not what was left")
        #expect(rig.session.prompt == nil, "nowhere was believed before two seconds had passed")
        rig.time.advance(by: 0.2)
        rig.sleeper.wake(near: 0.1)
        await pressing.value

        #expect(WatchTimings.routeWait == 2)
        #expect(rig.sleeper.count(Self.look) == 0, "it looked on past two seconds")
        #expect(!rig.session.isPlaying)
        #expect(rig.session.prompt == .connectHeadphones)
        #expect(rig.session.audioReleases == 1)
        let record = try #require(rig.sound.records.last)
        #expect(record.given)
        #expect(record.outputs.isEmpty)
        await rig.tearDown()
    }

    /// The wait was ten looks, and a change of outputs ended a look: a
    /// Watch announcing changes in a burst believed nowhere at once.
    @Test("ten changes of outputs in a tenth of a second do not end the wait before two seconds")
    func aBurstOfChangesIsNotTheWait() async throws {
        let rig = await Rig()
        rig.sound.answer = SoundActivation(activated: true, route: .nowhere)
        await rig.session.open()
        let session: WatchListeningSession = rig.session
        let pressing = Task { await session.play() }
        try #require(await playerEventually { rig.sleeper.count(Self.look) == 1 })

        for change in 1 ... 10 {
            rig.time.advance(by: 0.01)
            rig.sound.route(.nowhere)
            // Each change is a look, and the next one begins.
            try #require(
                await playerEventually { rig.sleeper.count(Self.look) == change + 1 },
                "the wait ended at change \(change)")
        }
        #expect(rig.session.isStarting)
        #expect(rig.session.prompt == nil, "nowhere was believed a tenth of a second in")

        rig.time.advance(by: WatchTimings.routeWait)
        rig.sleeper.wake(Self.look)
        await pressing.value
        #expect(rig.session.prompt == .connectHeadphones)
        await rig.tearDown()
    }

    @Test("a refusal is not waited on")
    func aRefusalIsNotWaitedOn() async throws {
        let rig = await Rig()
        rig.sound.answer = .refused
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.prompt == .connectHeadphones)
        #expect(rig.sleeper.count(Self.look) == 0)
        let record = try #require(rig.sound.records.last)
        #expect(!record.given)
        #expect(record.routeWait == nil)
        #expect(record.trigger == .press)
        await rig.tearDown()
    }

    // MARK: - Trying by itself

    static let beats = SoundRoute.headphones(name: "Beats Flex")

    /// "Connect headphones", for a Watch that has never played out loud.
    func showConnectHeadphones(_ rig: Rig) async {
        rig.sound.answer = .refused
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.prompt == .connectHeadphones)
    }

    /// "Connect headphones" for a Watch with a speaker it is told never to
    /// use: the one that says where to connect them.
    func showConnectInControlCentre(_ rig: Rig) async {
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.fakes.settings.use(.never)
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.prompt == .connectInControlCentre)
    }

    /// "No speaker while charging".
    func showNoSpeakerWhileCharging(_ rig: Rig) async {
        rig.sound.answer = .refused
        rig.sound.isCharging = true
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.prompt == .noSpeakerWhileCharging)
    }

    /// The three screens that ask for headphones.
    static let askingForHeadphones: [SoundPrompt] = [.connectHeadphones, .connectInControlCentre, .noSpeakerWhileCharging]

    func show(_ prompt: SoundPrompt, on rig: Rig) async {
        switch prompt {
        case .connectHeadphones: await showConnectHeadphones(rig)
        case .connectInControlCentre: await showConnectInControlCentre(rig)
        case .noSpeakerWhileCharging: await showNoSpeakerWhileCharging(rig)
        case .speakerQuestion, .busy: Issue.record("\(prompt) does not ask for headphones")
        }
    }

    @Test("headphones connecting under Connect headphones start the book, with nothing pressed")
    func headphonesConnectUnderThePrompt() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)
        rig.time.advance(by: WatchTimings.triesApart)

        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        rig.sound.route(Self.airPods)
        await rig.session.triedByItself()

        #expect(rig.sound.activations == 2)
        #expect(rig.session.isPlaying)
        #expect(rig.session.prompt == nil)
        #expect(rig.session.badge == .headphones(name: "AirPods Pro"))
        // The Sound check page still answers for the wearer's press.
        #expect(rig.sound.records.map(\.trigger) == [.press], "a try made by itself took the press's place on the Sound check page")
        rig.session.pause()
        await rig.tearDown()
    }

    /// Asking with nothing listed is what puts the system's list of outputs
    /// on screen, and asking at all takes the audio from another app: a
    /// change of outputs that was AirPods going to the iPhone, or a raise of
    /// the wrist, did both.
    @Test("with no headphones listed nothing is asked for by itself, under any screen asking for them, whatever set it off")
    func noHeadphonesNoTry() async throws {
        for screen in Self.askingForHeadphones {
            let rig = await Rig()
            await show(screen, on: rig)
            let asked = rig.sound.activations
            let releases = rig.session.audioReleases
            for listed: SoundRoute in [.nowhere, .speaker] {
                rig.time.advance(by: WatchTimings.triesApart)
                rig.sound.list(listed)
                await rig.session.triedByItself()
                rig.time.advance(by: WatchTimings.triesApart)
                rig.session.returnedToApp()
                await rig.session.triedByItself()
            }
            #expect(rig.sound.activations == asked, "\(screen): the Watch was asked for the audio with no headphones listed")
            #expect(rig.session.audioReleases == releases, "\(screen)")
            #expect(rig.session.prompt == screen)
            #expect(!rig.session.isPlaying)
            await rig.tearDown()
        }
    }

    /// Each of the three says the book starts when they connect, and
    /// connecting them in Control Centre comes back to the app.
    @Test("coming back to the app under any screen asking for headphones, with them listed, plays")
    func returningWithHeadphones() async throws {
        for screen in Self.askingForHeadphones {
            let rig = await Rig()
            await show(screen, on: rig)
            rig.time.advance(by: WatchTimings.triesApart)

            rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
            rig.session.returnedToApp()
            await rig.session.triedByItself()

            #expect(rig.session.isPlaying, "\(screen): headphones listed on coming back did not start the book")
            #expect(rig.session.prompt == nil)
            #expect(rig.session.badge == .headphones(name: "AirPods Pro"))
            rig.session.pause()
            await rig.tearDown()
        }
    }

    @Test("headphones listed that turn out to be the speaker when asked leave the screen as it was, and give the audio back")
    func onlyTheSpeakerArrives() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)
        let releases = rig.session.audioReleases
        rig.time.advance(by: WatchTimings.triesApart)

        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        rig.sound.list(Self.airPods)
        await rig.session.triedByItself()

        #expect(rig.sound.activations == 2)
        #expect(!rig.session.isPlaying, "the app played out loud by itself")
        #expect(rig.session.prompt == .connectHeadphones, "the app moved the wearer on to another screen by itself")
        #expect(rig.session.badge == nil)
        #expect(rig.session.audioReleases == releases + 1, "the audio was not given back")
        await rig.tearDown()
    }

    @Test("under the screen that says where to connect them, coming back to the app tries once")
    func returningTriesOnce() async throws {
        let rig = await Rig()
        await showConnectInControlCentre(rig)
        rig.time.advance(by: WatchTimings.triesApart)

        // Chosen in Control Centre, and back.
        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        rig.session.returnedToApp()
        rig.session.returnedToApp()
        await rig.session.triedByItself()

        #expect(rig.sound.activations == 2, "one return was not one try")
        #expect(rig.session.isPlaying)
        #expect(rig.session.prompt == nil)
        #expect(rig.sound.records.map(\.trigger) == [.press])
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("with no screen asking for headphones, nothing tries by itself")
    func nothingAsking() async throws {
        let rig = await Rig()
        await rig.session.open()
        rig.time.advance(by: 10)
        rig.sound.route(Self.airPods)
        rig.session.returnedToApp()
        await rig.session.triedByItself()
        #expect(rig.sound.activations == 0)
        #expect(!rig.session.isPlaying)

        // Nor under the question, which is the wearer's to answer.
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.session.play()
        #expect(rig.session.prompt == .speakerQuestion)
        rig.time.advance(by: 10)
        rig.sound.route(Self.airPods)
        rig.session.returnedToApp()
        await rig.session.triedByItself()
        #expect(rig.sound.activations == 1)
        await rig.tearDown()
    }

    /// Asking for the audio and giving it back can themselves move the
    /// outputs. Without a gap, each try would set off the next; and without
    /// holding what comes inside it, headphones connecting then were lost.
    @Test("one try at a time, none within a second of the last ending, and what comes sooner is tried once, after it")
    func triesAreApart() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)
        // Headphones listed, and every try refused: another app has the
        // audio.
        rig.sound.listed = Self.airPods

        // Half a second after the press: held, and not asked yet.
        rig.time.advance(by: 0.5)
        rig.sound.list(Self.airPods)
        await rig.session.triedByItself()
        #expect(rig.sound.activations == 1, "a try began within a second of the press")
        #expect(await playerEventually { rig.sleeper.count(near: 0.5) == 1 }, "nothing waits for the second to pass")

        // The second passes: one try, and none beside it while it waits.
        rig.time.advance(by: 0.5)
        rig.sound.holdAnswer()
        rig.sleeper.wake(near: 0.5)
        #expect(await playerEventually { rig.sound.activations == 2 })
        rig.sound.list(Self.airPods)
        rig.session.returnedToApp()
        rig.sound.releaseAnswer()
        await rig.session.triedByItself()
        #expect(rig.sound.activations == 2, "a second try began while the first was out")
        #expect(rig.session.prompt == .connectHeadphones)

        // What came while it was out is tried once, a second after it ended.
        #expect(await playerEventually { rig.sleeper.count(WatchTimings.triesApart) == 1 })
        rig.time.advance(by: WatchTimings.triesApart)
        rig.sleeper.wake(WatchTimings.triesApart)
        #expect(await playerEventually { rig.sound.activations == 3 })
        await rig.session.triedByItself()
        #expect(await !playerEventually { rig.sound.activations > 3 }, "two held back were tried twice")
        await rig.tearDown()
    }

    /// The press shows Connect headphones after waiting two seconds for an
    /// output, and the AirPods finish connecting a moment later.
    @Test("headphones that connect just after a try are not lost: the book starts once the second has passed")
    func headphonesJustAfterATry() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)

        rig.time.advance(by: 0.4)
        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        rig.sound.route(Self.airPods)
        await rig.session.triedByItself()
        #expect(rig.sound.activations == 1, "a try began within a second of the last")
        #expect(await playerEventually { rig.sleeper.count(near: 0.6) == 1 }, "nothing waits for the second to pass")

        rig.time.advance(by: 0.7)
        rig.sleeper.wake(near: 0.6)
        #expect(await playerEventually { rig.session.isPlaying }, "the headphones that connected were never tried")
        #expect(rig.sound.activations == 2)
        #expect(rig.session.prompt == nil)
        rig.session.pause()
        await rig.tearDown()
    }

    /// A screen whose outputs keep changing, or whose wearer keeps raising
    /// the Watch, while another app holds the audio, would otherwise ask
    /// for it for as long as it is up: and a return to the app filled the
    /// count again.
    @Test("changes of outputs and returns to the app share three tries under one screen, and only a press allows more")
    func automaticTriesAreBounded() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)
        // Headphones listed, and every try refused.
        rig.sound.listed = Self.airPods

        for round in 0 ..< 8 {
            rig.time.advance(by: WatchTimings.triesApart)
            if round.isMultiple(of: 2) { rig.sound.list(Self.airPods) } else { rig.session.returnedToApp() }
            await rig.session.triedByItself()
        }
        #expect(rig.sound.activations == 1 + WatchTimings.automaticTries, "the screen went on asking by itself")
        #expect(rig.session.prompt == .connectHeadphones)

        // The wearer pressing asks, and the screen may try again.
        await rig.session.chooseHeadphones()
        #expect(rig.sound.activations == 2 + WatchTimings.automaticTries)
        rig.time.advance(by: WatchTimings.triesApart)
        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        rig.session.returnedToApp()
        await rig.session.triedByItself()
        #expect(rig.sound.activations == 3 + WatchTimings.automaticTries)
        #expect(rig.session.isPlaying)
        rig.session.pause()
        await rig.tearDown()
    }

    /// From the Sound list, with AirPods playing: the wearer wants other
    /// headphones. Giving the audio back moves the outputs, and the AirPods
    /// are still connected.
    @Test("Choose headphones from the Sound list is not undone by the same pair, still listed or back again; another pair starts the book")
    func choosingOtherHeadphones() async throws {
        let rig = await Rig()
        await rig.session.open()
        await rig.session.play()
        #expect(rig.session.soundRows.first == .headphones(name: "AirPods Pro"))

        await rig.session.chooseHeadphones()
        #expect(rig.session.prompt == .connectInControlCentre)
        #expect(!rig.session.isPlaying)
        let asked = rig.sound.activations

        // The giving back heard at once, then the same pair listed a second
        // later, and the app come back from Control Centre.
        rig.sound.route(Self.airPods)
        rig.time.advance(by: WatchTimings.triesApart)
        rig.sound.route(Self.airPods)
        await rig.session.triedByItself()
        rig.time.advance(by: WatchTimings.triesApart)
        rig.session.returnedToApp()
        await rig.session.triedByItself()
        #expect(rig.sound.activations == asked, "the pair the wearer asked to change away from was asked for again")
        #expect(!rig.session.isPlaying, "the book started again in the headphones the wearer had just left")
        #expect(rig.session.prompt == .connectInControlCentre)

        // Another pair, chosen in Control Centre.
        rig.time.advance(by: WatchTimings.triesApart)
        rig.sound.answer = SoundActivation(activated: true, route: Self.beats)
        rig.sound.route(Self.beats)
        await rig.session.triedByItself()
        #expect(rig.session.isPlaying)
        #expect(rig.session.badge == .headphones(name: "Beats Flex"))
        rig.session.pause()
        await rig.tearDown()
    }

    /// Under the question the sound was on the speaker. The pair last heard,
    /// which went away before it, is not one the wearer is leaving.
    @Test("Choose headphones from the speaker's question passes over no pair: the headphones that went earlier start the book when they connect again")
    func choosingHeadphonesFromTheQuestion() async throws {
        let rig = await Rig()
        await rig.session.open()
        await rig.session.play()
        let coordinator = try rig.coordinator
        coordinator.player.pause(reason: .routeLoss)
        coordinator.player.onRouteLoss?()

        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.session.play()
        #expect(rig.session.prompt == .speakerQuestion)
        await rig.session.chooseHeadphones()
        #expect(rig.session.prompt == .connectInControlCentre)

        rig.time.advance(by: WatchTimings.triesApart)
        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        rig.sound.route(Self.airPods)
        await rig.session.triedByItself()
        #expect(rig.session.isPlaying, "the pair connected in Control Centre was passed over")
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("a try made by itself that the wearer leaves the screen under does not play")
    func leftWhileTrying() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)
        rig.time.advance(by: WatchTimings.triesApart)

        rig.sound.holdAnswer()
        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        rig.sound.route(Self.airPods)
        #expect(await playerEventually { rig.sound.activations == 2 })
        rig.session.dismissPrompt()
        rig.sound.releaseAnswer()
        await rig.session.triedByItself()

        #expect(!rig.session.isPlaying, "the book started under a screen the wearer had left")
        #expect(rig.session.prompt == nil)
        await rig.tearDown()
    }

    /// The headphones' button, the Action button or a double tap, pressed
    /// while the app was asking by itself, did nothing at all.
    @Test("a press while the app tries by itself is made once that try ends")
    func aPressDuringATry() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)
        rig.time.advance(by: WatchTimings.triesApart)

        // Headphones listed; the app's own try is refused, the press given.
        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        rig.sound.answers = [.refused]
        rig.sound.holdAnswer()
        rig.sound.route(Self.airPods)
        #expect(await playerEventually { rig.sound.activations == 2 })
        await rig.session.togglePlayPause()
        #expect(rig.sound.activations == 2, "the press asked while the try was out")
        rig.sound.releaseAnswer()

        #expect(await playerEventually { rig.session.isPlaying }, "the press was lost")
        #expect(rig.sound.activations == 3)
        #expect(rig.sound.records.last?.trigger == .press)
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("a press while the app tries by itself, which plays, asks for nothing more")
    func aPressDuringATryThatPlays() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)
        rig.time.advance(by: WatchTimings.triesApart)

        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        rig.sound.holdAnswer()
        rig.sound.route(Self.airPods)
        #expect(await playerEventually { rig.sound.activations == 2 })
        await rig.session.perform(.play)
        rig.sound.releaseAnswer()
        await rig.session.triedByItself()

        #expect(rig.session.isPlaying)
        #expect(rig.sound.activations == 2, "the book was playing, and was asked for again")
        rig.session.pause()
        await rig.tearDown()
    }

    @Test("the buttons still ask as they did, under a screen that is listening")
    func buttonsStillAsk() async throws {
        let rig = await Rig()
        await showConnectHeadphones(rig)
        // Pressed at once, inside the second a try by itself would wait.
        rig.sound.answer = SoundActivation(activated: true, route: Self.airPods)
        await rig.session.chooseHeadphones()
        #expect(rig.sound.activations == 2)
        #expect(rig.session.isPlaying)
        #expect(rig.sound.records.last?.trigger == .press)
        rig.session.pause()
        await rig.tearDown()
    }

    // MARK: - The place

    @Test("the place is saved fifteen seconds on if it moved, as a place the wearer chose if they moved it")
    func savingAsItMoves() async throws {
        let rig = await Rig()
        await rig.session.open()
        let coordinator = try rig.coordinator
        #expect(await playerEventually { rig.sleeper.count(WatchTimings.placeIsSavedEvery) == 1 })

        // Nothing moved: fifteen seconds pass and nothing is written.
        rig.sleeper.wake(WatchTimings.placeIsSavedEvery)
        #expect(await playerEventually { rig.sleeper.count(WatchTimings.placeIsSavedEvery) == 1 })
        #expect(await rig.places.place(for: Self.bookID) == nil)

        // The wearer skips into a chunk outside the window: the last one,
        // which by the overlay's lengths begins 347.878 seconds in. A few
        // hundredths into it, because the fixture's files are far shorter
        // than its overlay says, and a place past a file's real end is one
        // the engine's own clock walks back from.
        await rig.session.skip(by: 347.9)
        #expect(coordinator.trackIndex == 5)
        #expect(coordinator.player.currentAudioHref == coordinator.tracks[5].href, "the chunk was there to open")
        rig.time.advance(by: 15)
        rig.sleeper.wake(WatchTimings.placeIsSavedEvery)
        #expect(await playerEventually { await rig.places.place(for: Self.bookID) != nil })
        let place = try #require(await rig.places.place(for: Self.bookID))
        #expect(place.anchor.audioHref == coordinator.tracks[5].href)
        #expect(place.timestamp == rig.time.milliseconds)
        // The locator the car would write for this place: the same chunk,
        // on the audio's clock, and the same two fractions.
        let now = AudioLocator.make(for: coordinator)
        #expect(place.locator.href == now.href)
        #expect(place.locator.type == now.type)
        #expect(place.locator.isAudioScaled)
        #expect(place.locator.title == now.title)
        #expect(abs((place.locator.locations?.totalProgression ?? 0) - (now.locations?.totalProgression ?? 1)) < 0.0005)
        #expect(abs((place.locator.locations?.progression ?? 0) - (now.locations?.progression ?? 1)) < 0.01)
        #expect(await rig.fakes.shelf.places[Self.bookID]?.count == 1)
        #expect(await playerEventually { await rig.session.unpackedChunks() == [4, 5] })

        // And not again while it stays put.
        rig.time.advance(by: 15)
        #expect(await playerEventually { rig.sleeper.count(WatchTimings.placeIsSavedEvery) == 1 })
        rig.sleeper.wake(WatchTimings.placeIsSavedEvery)
        #expect(await playerEventually { rig.sleeper.count(WatchTimings.placeIsSavedEvery) == 1 })
        #expect(await rig.fakes.shelf.places[Self.bookID]?.count == 1)
        await rig.tearDown()
    }

    /// The clock's own saves wait for a share of the book, which on a long
    /// one is more than half a minute. A stop used to wait for it too, and
    /// the next opening was that far behind.
    @Test("on a long book a move to the background, a pause and a close each save the place, and a stop that went nowhere saves nothing")
    func stopsSaveALongBook() async throws {
        let rig = await Rig()
        // Twenty hours, in which half a minute is less than the share the
        // clock waits for: three short chunks, then three long ones.
        try rig.claimLengths([30, 30, 30, 24_000, 24_000, 24_000])
        await rig.session.open()
        let coordinator = try rig.coordinator
        #expect(coordinator.totalDuration == 72_090)

        // Half a minute on, into the second chunk (a few hundredths in: the
        // file under it is an eighth of a second long), and to the
        // background.
        await rig.session.skip(by: 30.05)
        #expect(coordinator.trackIndex == 1)
        await rig.session.saveNow()
        let background = try #require(await rig.places.place(for: Self.bookID), "the background saved nothing")
        #expect(background.anchor.audioHref == coordinator.tracks[1].href)
        #expect(await rig.placesKept() == 1)

        // To the background again, having gone nowhere.
        await rig.session.saveNow()
        #expect(await rig.placesKept() == 1)

        // Half a minute more, and a pause.
        await rig.session.skip(by: 30)
        #expect(coordinator.trackIndex == 2)
        rig.session.pause()
        #expect(await playerEventually { await rig.placesKept() == 2 }, "the pause saved nothing")
        #expect(await rig.places.place(for: Self.bookID)?.anchor.audioHref == coordinator.tracks[2].href)

        // And another, and the book closed.
        await rig.session.skip(by: 30)
        let last = coordinator.tracks[3].href
        await rig.session.close()
        #expect(await rig.placesKept() == 3, "the close saved nothing")
        #expect(await rig.places.place(for: Self.bookID)?.anchor.audioHref == last)
        await rig.tearDown()
    }

    /// One audio file to a chapter is the usual book, and the round trip
    /// through a share of the book can miss such a chapter's first second
    /// by an ulp, into the end of the chunk before, which is not unpacked.
    @Test("a chapter picked while paused is the place the book goes to, saved as chosen, even where its start is an ulp from the chunk before")
    func aChapterPickedWhilePaused() async throws {
        let rig = await Rig()
        // Lengths at which the last chunk's start, as a share of the book
        // and back, comes out an ulp short of it.
        try rig.claimLengths([72.917, 222.554, 173.029, 19.307, 11.049, 59.037])
        // A place in the library the Watch cannot read: nothing is saved
        // until the wearer names a place.
        try await rig.signIn(holding: StoredPosition(
            locator: ReadiumLocator(
                href: "OEBPS/ch03.xhtml", type: "application/xhtml+xml",
                locations: .init(totalProgression: 0.8)),
            timestamp: rig.time.milliseconds - 60_000))
        // And the speaker question to answer, so that nothing plays.
        rig.sound.answer = SoundActivation(activated: true, route: .speaker)
        await rig.session.open()
        #expect(rig.session.isHeld)
        let coordinator = try rig.coordinator
        let chapter = try #require(coordinator.chapters.last)
        #expect(chapter.trackIndex == 5)
        #expect(chapter.offset == 0)
        let start = coordinator.manifest.startTime(ofTrackAt: 5)
        let total = coordinator.totalDuration
        #expect(total * (start / total) < start, "the lengths no longer stage the round trip")
        #expect(await playerEventually { await rig.session.unpackedChunks() == [0, 1, 2] })

        await rig.session.play(chapter: 3)
        #expect(coordinator.trackIndex == 5, "the book stayed where it was")
        #expect(coordinator.chapterIndex == 3)
        #expect(coordinator.player.currentAudioHref == coordinator.tracks[5].href)
        #expect(rig.session.prompt == .speakerQuestion)
        let kept = try #require(await rig.places.place(for: Self.bookID), "the chapter was not saved")
        #expect(kept.anchor.audioHref == coordinator.tracks[5].href)
        #expect(kept.anchor.offset == 0)
        #expect(!rig.session.isHeld, "saved as a place the wearer named")
        await rig.session.settle()
        await rig.tearDown()
    }

    @Test("the next opening is at the Watch's own place, in the chunk and at the second it was left")
    func reopeningAtItsPlace() async throws {
        let rig = await Rig()
        await rig.session.open()
        await rig.session.play(chapter: 2)
        rig.session.pause()
        let left = try rig.coordinator
        #expect(left.chapterIndex == 2)
        let track = left.trackIndex
        await rig.reopen()

        let coordinator = try rig.coordinator
        #expect(coordinator.trackIndex == track)
        #expect(coordinator.chapterIndex == 2)
        #expect(rig.session.pickedUp == nil)
        #expect(!rig.session.isHeld)
        let wanted = ChunkWindow.kept(around: track, count: 6).map(Set.init) ?? []
        #expect(await playerEventually { await rig.session.unpackedChunks() == wanted })
        await rig.tearDown()
    }

    @Test("a newer place in the library is opened at, said to be the iPhone's, and can be gone back from")
    func pickedUpFromThePhone() async throws {
        let rig = await Rig()
        // The Watch last played in chapter one.
        let own = try await rig.leaveOwnPlace()

        // The iPhone has since read on, into the last chunk, and said so.
        let later = own.timestamp + 60_000
        try await rig.signIn(holding: PlayFixtures.audioPosition(
            href: "OEBPS/Audio/track3.mp3", within: 0.25, of: 0.9, timestamp: later))
        await rig.fakes.link.phoneWrote(later, for: Self.bookID)

        await rig.session.open()
        let coordinator = try rig.coordinator
        #expect(coordinator.trackIndex == 5)
        #expect(coordinator.tracks[5].href == "OEBPS/Audio/track3.mp3")
        let pickedUp = try #require(rig.session.pickedUp)
        #expect(pickedUp.source == .phone)
        #expect(abs(pickedUp.wayBack - 0.05) < 0.001)
        #expect(!rig.session.isHeld)
        #expect(await playerEventually { await rig.session.unpackedChunks() == [4, 5] })

        // "Back to": the Watch's own place, saved at once as the latest.
        rig.time.advance(by: 5)
        await rig.session.goBack()
        #expect(coordinator.trackIndex == 0)
        #expect(rig.session.pickedUp == nil)
        let chosen = try #require(await rig.places.place(for: Self.bookID))
        #expect(chosen.timestamp == rig.time.milliseconds)
        #expect(chosen.timestamp > later, "newer than the iPhone's, so it wins everywhere")
        #expect(chosen.anchor.audioHref == own.anchor.audioHref)
        #expect(abs(chosen.anchor.offset - 0.05) < 0.001)
        await rig.session.settle()
        await rig.tearDown()
    }

    @Test("the bar fades by itself after eight seconds, and a place from another device is not called the iPhone's")
    func pickedUpFades() async throws {
        let rig = await Rig()
        let own = try await rig.leaveOwnPlace()
        try await rig.signIn(holding: PlayFixtures.audioPosition(
            href: "OEBPS/Audio/track3.mp3", within: 0.25, of: 0.9, timestamp: own.timestamp + 60_000))

        await rig.session.open()
        #expect(rig.session.pickedUp?.source == .anotherDevice)
        #expect(await playerEventually { rig.sleeper.count(WatchTimings.pickedUpFades) == 1 })
        rig.sleeper.wake(WatchTimings.pickedUpFades)
        #expect(await playerEventually { rig.session.pickedUp == nil })
        #expect(try rig.coordinator.trackIndex == 5, "the place stays; only the offer goes")
        await rig.session.settle()
        await rig.tearDown()
    }

    @Test("a place in the library the Watch cannot read holds the clock until the wearer names a place")
    func heldUntilSteered() async throws {
        let rig = await Rig()
        // A reader on another device, in silence: a page with no sentence.
        try await rig.signIn(holding: StoredPosition(
            locator: ReadiumLocator(
                href: "OEBPS/ch03.xhtml", type: "application/xhtml+xml",
                locations: .init(totalProgression: 0.8)),
            timestamp: rig.time.milliseconds - 60_000))
        await rig.session.open()
        #expect(rig.session.phase == .ready)
        #expect(rig.session.isHeld)
        #expect(try rig.coordinator.bookTime == 0)

        // The clock arriving somewhere is not saved over a place it could
        // not read.
        #expect(await playerEventually { rig.sleeper.count(WatchTimings.placeIsSavedEvery) == 1 })
        try rig.chunkEnds()
        #expect(await playerEventually { (try? rig.coordinator.trackIndex) == 1 })
        try rig.chunkEnds()
        #expect(await playerEventually { (try? rig.coordinator.trackIndex) == 2 })
        rig.time.advance(by: 15)
        rig.sleeper.wake(WatchTimings.placeIsSavedEvery)
        #expect(await playerEventually { rig.sleeper.count(WatchTimings.placeIsSavedEvery) == 1 })
        #expect(await rig.places.place(for: Self.bookID) == nil)
        #expect(rig.session.isHeld)

        // A skip is the wearer naming a place.
        await rig.session.skip(by: -60)
        rig.time.advance(by: 15)
        rig.sleeper.wake(WatchTimings.placeIsSavedEvery)
        #expect(await playerEventually { await rig.places.place(for: Self.bookID) != nil })
        #expect(!rig.session.isHeld)
        await rig.session.settle()
        await rig.tearDown()
    }

    // MARK: - Bookmarks, the iPhone, speed

    @Test("Add bookmark leaves a bookmark at the listening place for the iPhone")
    func bookmark() async throws {
        let rig = await Rig()
        await rig.session.open()
        await rig.session.play(chapter: 3)
        rig.session.pause()
        let receipt = try #require(await rig.session.addBookmark())
        let coordinator = try rig.coordinator
        #expect(receipt.chapterNumber == 4)
        #expect(abs(receipt.bookTime - coordinator.bookTime) < 0.05)
        let queued = await rig.fakes.link.queued
        guard case let .bookmarkAdd(mark, _)? = queued.first, queued.count == 1 else {
            Issue.record("expected one bookmark, got \(queued)")
            return
        }
        #expect(mark.bookUUID == Self.bookID)
        #expect(mark.kind == .bookmark)
        #expect(mark.locator.href == coordinator.tracks[coordinator.trackIndex].href)
        #expect(mark.locator.sentenceID?.hasPrefix("ch03-") == true, "a sentence of the chapter chosen")
        await rig.tearDown()
    }

    @Test("Play on iPhone stops here, saves the place as chosen, and says what the iPhone said")
    func playOnPhone() async throws {
        let rig = await Rig()
        await rig.fakes.link.answer(.playing)
        await rig.session.open()
        await rig.session.play(chapter: 1)
        #expect(rig.session.isPlaying)

        let receipt = try #require(await rig.session.handOffToPhone())
        #expect(!rig.session.isPlaying)
        #expect(receipt.outcome == .playing)
        let saved = try #require(await rig.places.place(for: Self.bookID))
        let handoff = try #require(await rig.fakes.link.handoffs.first)
        #expect(handoff.bookID == Self.bookID)
        #expect(handoff.timestamp == saved.timestamp, "the position it stopped at is the one it names")
        #expect(handoff.anchor?.audioHref == saved.anchor.audioHref)
        #expect(handoff.bookTime == receipt.bookTime)
        #expect(rig.session.audioReleases >= 1, "the headphones are the iPhone's to take")
        #expect(rig.session.badge == nil)
        #expect(await rig.fakes.link.listens.last?.timestamp == saved.timestamp)
        await rig.tearDown()
    }

    /// The iPhone answers once it has tried to play, which from a cold
    /// start is ten seconds and more.
    @Test("while the iPhone makes up its mind the Watch has stopped, let go of the sound, and claims nothing")
    func playOnPhoneWaits() async {
        let rig = await Rig()
        await rig.fakes.link.answer(.playing)
        await rig.fakes.link.hold()
        await rig.session.open()
        await rig.session.play(chapter: 1)

        let session: WatchListeningSession = rig.session
        let handingOff = Task { await session.handOffToPhone() }
        #expect(await playerEventually { await !rig.fakes.link.handoffs.isEmpty }, "the iPhone was never asked")
        #expect(!rig.session.isPlaying)
        #expect(rig.session.audioReleases >= 1, "the iPhone was asked to play while the Watch held the headphones")
        #expect(await rig.fakes.link.queued.isEmpty, "left for later while the iPhone was still answering")

        await rig.fakes.link.release()
        #expect(await handingOff.value?.outcome == .playing)
        #expect(await rig.fakes.link.queued.isEmpty)
        await rig.tearDown()
    }

    @Test("with the iPhone out of reach the book is left ready there")
    func phoneOutOfReach() async throws {
        let rig = await Rig()
        await rig.fakes.link.answer(nil)
        await rig.session.open()
        let receipt = try #require(await rig.session.handOffToPhone())
        #expect(receipt.outcome == .ready)
        let queued = await rig.fakes.link.queued
        guard case .handoffReady? = queued.first else {
            Issue.record("expected the hand-off to be queued, got \(queued)")
            return
        }
        await rig.tearDown()
    }

    @Test("the book opens at the Watch's speed, and a speed chosen in the player is kept")
    func speed() async throws {
        let rig = await Rig()
        await rig.fakes.settings.setPlaybackSpeed(1.5)
        await rig.session.open()
        #expect(rig.session.speed == 1.5)
        #expect(try rig.coordinator.player.rate == 1.5)

        await rig.session.setSpeed(2)
        #expect(try rig.coordinator.player.rate == 2)
        #expect(await rig.fakes.settings.speeds == [1.5, 2])
        // Off the ladder's ends is its end.
        await rig.session.setSpeed(9)
        #expect(rig.session.speed == PlaybackRate.maximum)
        await rig.tearDown()
    }

    @Test("commands from outside the screen go through the same play, and the same moves")
    func commands() async throws {
        let rig = await Rig()
        await rig.session.open()
        await rig.session.perform(.play)
        #expect(rig.session.isPlaying)
        #expect(rig.sound.activations == 1)
        await rig.session.perform(.pause)
        #expect(!rig.session.isPlaying)
        await rig.session.perform(.playPause)
        #expect(rig.session.isPlaying)
        #expect(rig.sound.activations == 2)
        rig.session.pause()

        let coordinator = try rig.coordinator
        await rig.session.perform(.nextChapter)
        rig.session.pause()
        #expect(coordinator.chapterIndex == 1)
        await rig.session.perform(.previousChapter)
        rig.session.pause()
        #expect(coordinator.chapterIndex == 0)
        await rig.session.perform(.speedUp)
        #expect(rig.session.speed == 1.25)
        await rig.tearDown()
    }

    /// The shelf clears books from the Watch, and never the one in the
    /// player. It knows which that is by these two words and no others.
    @Test("the shelf is told when the book is in the player, and once when the player lets go of it")
    func theShelfHearsOpeningAndClosing() async throws {
        let rig = await Rig()
        #expect(await rig.fakes.shelf.closed.isEmpty)
        await rig.session.open()
        #expect(await rig.fakes.shelf.opened == [Self.bookID])
        #expect(await rig.fakes.shelf.closed.isEmpty)
        await rig.session.close()
        #expect(await rig.fakes.shelf.closed == [Self.bookID])
        // Closed again, it has nothing more to say.
        await rig.session.close()
        #expect(await rig.fakes.shelf.closed == [Self.bookID])
        // And each opening after that is let go of in its turn.
        await rig.reopen()
        await rig.session.close()
        #expect(await rig.fakes.shelf.opened == [Self.bookID, Self.bookID])
        #expect(await rig.fakes.shelf.closed == [Self.bookID, Self.bookID])
        await rig.tearDown()
    }

    @Test("a book that is not on the Watch was never in the player, and nothing is said of it leaving")
    func aBookThatWouldNotOpen() async throws {
        let rig = await Rig(onShelf: false)
        await rig.session.open()
        #expect(rig.session.phase == .unplayable)
        await rig.session.close()
        #expect(await rig.fakes.shelf.opened.isEmpty)
        #expect(await rig.fakes.shelf.closed.isEmpty)
        await rig.tearDown()
    }

    @Test("closing saves where the book was left")
    func closing() async throws {
        let rig = await Rig()
        await rig.session.open()
        await rig.session.play(chapter: 2)
        rig.session.pause()
        let chunks = try rig.coordinator.tracks.map(\.href)
        await rig.session.close()
        #expect(rig.session.phase == .closed)
        #expect(rig.session.coordinator == nil)
        // In the chapter that was playing, which opens with the fourth
        // chunk, and not back where the book was opened. Which of the
        // chapter's chunks is not asked: the fixture's files are an eighth
        // of a second long, and one can run out under the pause.
        let kept = try #require(await rig.places.place(for: Self.bookID))
        let chunk = try #require(chunks.firstIndex(of: kept.anchor.audioHref))
        #expect(chunk >= 3, "the place kept is before the chapter that was playing")
        await rig.tearDown()
    }

    /// Another reader has signed in on the library. By then the library a
    /// save reaches is theirs, and a close that kept the place wrote the
    /// last reader's into it, under a fresh stamp.
    @Test("closed without its place, a book writes nothing anywhere: not from the close, and not from a pause still on its way")
    func closedWithoutItsPlace() async throws {
        let rig = await Rig()
        try await rig.signIn(holding: nil)
        await rig.session.open()
        await rig.session.skip(by: 60)
        await rig.session.play()
        // The pause leaves a save of its own on its way.
        rig.session.pause()

        await rig.session.close(savingPlace: false)
        await rig.session.settle()
        #expect(rig.session.phase == .closed)
        #expect(await rig.places.place(for: Self.bookID) == nil)
        #expect(await rig.fakes.shelf.places.isEmpty)
        #expect(await rig.fakes.link.listens.isEmpty)
        let library = try #require(await rig.fakes.sync.library())
        #expect(try await MutationQueue(store: library.store).pending().isEmpty)
        #expect(try await library.store.book(Self.bookID)?.position == nil)
        #expect(await rig.fakes.shelf.closed == [Self.bookID], "and the player has let go of it")
        await rig.tearDown()
    }
}
