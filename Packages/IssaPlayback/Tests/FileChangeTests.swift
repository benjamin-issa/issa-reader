import AVFoundation
import Foundation
import IssaCore
import IssaEPUB
import Synchronization
import Testing

@testable import IssaPlayback

/// The narration running off the end of one audio file and into the next.
///
/// On 17 Dec 2026 a read-along went silent on an iPhone's speaker at exactly
/// this moment, screen locked, while the player's clock ran on at full speed
/// and the log said nothing. The cause was not found. Three things happened
/// at a file change and nowhere else, and each is held here to what it does
/// now:
///
/// - the rate went back on the moment the new file's tracks had loaded,
///   whether or not its item was ready, where every other start waits on a
///   seek;
/// - the audio session was asked for again, though the book had never stopped
///   holding it;
/// - a new gain tap was put on the new item, even for a book at its recorded
///   level.
///
/// And each file change now writes a line, so the next one can be read.
///
/// None of this shows the silence is gone. A Mac has no lock screen, no
/// background and no audio session; what these hold is that the player does
/// what it is described as doing.
@MainActor
@Suite("The narration crossing from one file to the next", .serialized)
struct FileChangeTests {
    init() { StartChecks.byHand() }

    /// A player whose timers a test drives by hand.
    private func quiet(_ player: AudioPlayer) {
        player.watchdogInterval = .seconds(3600)
        player.startCheckDelay = .seconds(3600)
        player.startCheckPatience = .seconds(3600)
        player.startReportDelay = .seconds(3600)
    }

    /// Two files of silence, and a player that has the first loaded.
    private func twoFiles() async throws -> (player: AudioPlayer, second: URL, directory: URL) {
        let directory = try SilentNarration.directory()
        let first = try SilentNarration.file(seconds: 4, named: "one.m4a", in: directory)
        let second = try SilentNarration.file(seconds: 4, named: "two.m4a", in: directory)
        let player = AudioPlayer()
        quiet(player)
        #expect(await player.load(url: first, href: "one.m4a") == .loaded)
        return (player, second, directory)
    }

    /// One field of a line of the log, as it was written.
    private static func field(_ key: String, of line: String) -> String? {
        line.split(separator: " ").first { $0.hasPrefix("\(key)=") }.map { String($0.dropFirst(key.count + 1)) }
    }

    /// The lines of the log that are about a file, by its tag.
    private func lines(_ message: String, about href: String, as key: String) -> [String] {
        let field = "\(key)=\(AudioPlayer.fileTag(href))"
        return IssaLog.export().split(separator: "\n").map(String.init).filter {
            $0.contains(message) && $0.contains(field)
        }
    }

    // MARK: - Ready before rate

    @Test("a file change at the next file's first second starts the engine on an item that is ready")
    func theNextFileStartsReady() async throws {
        let (player, second, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        player.play()

        let outcome = await player.load(url: second, href: "two.m4a", fileChange: true)

        #expect(outcome == .loaded)
        #expect(player.readyWhenRateRestored == true, "the rate went back on an item that was not ready")
        #expect(player.engineRate == player.rate, "the book was left stopped at the file change")
        #expect(player.isPlaying)
    }

    /// The item held back by hand, since a file on disk is ready too soon to
    /// catch: for its first looks it says it is not ready, and the engine is
    /// read each time it is asked.
    @Test("the rate is not restored while the next file's item is not ready")
    func theRateWaitsForTheItem() async throws {
        let (player, second, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        player.play()
        player.readyPoll = .milliseconds(5)
        var notReady = 4
        var ratesSeen: [Float] = []
        player.itemStatusReading = {
            ratesSeen.append(player.engineRate)
            guard notReady > 0 else { return .readyToPlay }
            notReady -= 1
            return .unknown
        }

        let outcome = await player.load(url: second, href: "two.m4a", fileChange: true)

        #expect(outcome == .loaded)
        #expect(notReady == 0, "the placement never asked whether its item was ready")
        #expect(ratesSeen.allSatisfy { $0 == 0 }, "the engine was started before its item was ready: \(ratesSeen)")
        #expect(player.readyWhenRateRestored == true)
        #expect(player.engineRate == player.rate, "and started once it was")
    }

    @Test("an item that never says it is ready is started all the same, late, rather than never")
    func anItemThatNeverSaysReadyStillStarts() async throws {
        let (player, second, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        player.play()
        player.readyPoll = .milliseconds(5)
        player.readyPatience = .milliseconds(60)
        player.itemStatusReading = { .unknown }

        let outcome = await player.load(url: second, href: "two.m4a", fileChange: true)

        #expect(outcome == .loaded)
        #expect(player.engineRate == player.rate, "the book was left stopped for good")
        #expect(player.readyWhenRateRestored == false, "and the log is told the item was not ready")
    }

    @Test("a pause while the next file's item is getting ready is the last word")
    func aPauseWhileWaitingWins() async throws {
        let (player, second, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        player.play()
        player.readyPoll = .milliseconds(5)
        var looks = 0
        player.itemStatusReading = {
            looks += 1
            if looks == 2 { player.pause() }
            return looks < 4 ? .unknown : .readyToPlay
        }

        _ = await player.load(url: second, href: "two.m4a", fileChange: true)

        #expect(!player.isPlaying)
        #expect(player.engineRate == 0, "the placement started a book the listener had paused")
    }

    // MARK: - The session

    @Test("a file change does not ask for the audio session again while the player holds it")
    func noSecondActivation() async throws {
        let (subject, timeline, directory, hrefs) = try SilentNarration.book(files: 2, seconds: 4)
        defer { try? FileManager.default.removeItem(at: directory) }
        quiet(subject.player)
        var asked = 0
        subject.player.activateSession = {
            asked += 1
            return true
        }
        #expect(await subject.play(from: timeline.entries[0]))
        #expect(asked == 1)
        // Held still, so the only end of a file is the one delivered below.
        subject.player.rate = 0

        subject.player.onFinishedFile?()
        #expect(await ReadalongV3Tests.waitUntil {
            subject.player.currentAudioHref == hrefs[1] && subject.movesInFlight == 0
        })
        for _ in 0 ..< 50 { await Task.yield() }

        #expect(subject.player.isPlaying)
        #expect(asked == 1, "the session was asked for again at the file change")
        let started = lines("audio playing", about: hrefs[1], as: "tag")
        #expect(!started.isEmpty, "the next file's start was not written to the log")
        // By tag alone: a file's name can carry the book's title, and this
        // line is written at every boundary of a long book.
        #expect(started.allSatisfy { !$0.contains(hrefs[1]) && !$0.contains(" file=") },
                "the next file's start wrote the file's own name")
    }

    @Test("a file change asks again once the player has heard of the session being taken")
    func asksAgainAfterTheSessionWent() async throws {
        let (player, _, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        var asked = 0
        player.activateSession = {
            asked += 1
            return true
        }
        player.play()
        #expect(player.holdsSession)

        // An interruption, ended and resumed: the session was the system's in
        // between, and the resume asked for it.
        player.interruptionBegan()
        #expect(!player.holdsSession)
        player.interruptionEnded(shouldResume: true)
        #expect(player.isPlaying)
        let afterResume = asked
        player.play(because: .nextFile)
        #expect(asked == afterResume, "held again since the resume, so not asked for")

        // The audio services restarting take it with them.
        player.mediaServicesWereReset()
        await player.rebuildTask?.value
        let afterReset = asked
        player.endSession()
        #expect(!player.holdsSession)
        player.play()
        #expect(asked == afterReset + 1, "a play after the session was given back did not ask for it")
    }

    // MARK: - The tap

    @Test("a book at its recorded level has no tap, and can still be made louder")
    func noTapAtTheRecordedLevel() async throws {
        let (player, second, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(!player.tapAttached, "a tap was put on a book nobody has made louder")
        #expect(player.tapCarriesGain == true, "the volume row would say this book cannot be made louder")
        #expect(player.underlyingVolume == 1)

        // Quieter is the player's own volume, with no tap.
        player.gain = VolumeTrim.gain(-6)
        #expect(!player.tapAttached)
        #expect(abs(player.underlyingVolume - VolumeTrim.gain(-6)) < 1e-6)

        // And stays so across a file change.
        player.play()
        #expect(await player.load(url: second, href: "two.m4a", fileChange: true) == .loaded)
        #expect(!player.tapAttached)
        #expect(player.tapCarriesGain == true)
        #expect(abs(player.underlyingVolume - VolumeTrim.gain(-6)) < 1e-6,
                "the next file dropped the book's level")
    }

    @Test("a boost chosen mid-file is attached to the item that is playing, and turning down leaves it")
    func aBoostAttachesLive() async throws {
        let (player, second, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        player.play()
        let item = player.itemGenerationForTests

        player.gain = VolumeTrim.gain(6)

        #expect(player.tapAttached, "the boost has nothing to carry it")
        #expect(player.itemGenerationForTests == item, "the file was loaded again for a change of level")
        #expect(player.underlyingVolume == 1, "the gain is in the samples, not the player's volume")
        #expect(player.isPlaying)

        // Turned back down: the tap stays for this file and carries the level.
        player.gain = VolumeTrim.gain(-6)
        #expect(player.tapAttached)
        #expect(player.underlyingVolume == 1, "the level was applied twice: by the tap and by the player")
        #expect(player.itemGenerationForTests == item)

        // The next file needs none, and the player's own volume takes over.
        #expect(await player.load(url: second, href: "two.m4a", fileChange: true) == .loaded)
        #expect(!player.tapAttached)
        #expect(abs(player.underlyingVolume - VolumeTrim.gain(-6)) < 1e-6)
    }

    @Test("a book set louder gets its tap at each file, and the sleep timer's fade keeps the player's volume")
    func aBoostedBookIsTappedAtEachFile() async throws {
        let (player, second, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        player.gain = VolumeTrim.gain(8)
        player.play()

        #expect(await player.load(url: second, href: "two.m4a", fileChange: true) == .loaded)

        #expect(player.tapAttached)
        #expect(player.underlyingVolume == 1)
        player.volume = 0.5
        #expect(player.underlyingVolume == 0.5)
    }

    /// Whether a tap attached to an item that is already playing is fed. Where
    /// the system runs a tap at all — it does not on every output — the one
    /// attached live has to be fed as the one attached at the load is.
    @Test("a tap attached mid-file is given the audio, wherever one attached at the load is")
    func aLiveTapIsFed() async throws {
        let directory = try SilentNarration.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try SilentNarration.file(seconds: 20, named: "long.m4a", in: directory)

        let atLoad = AudioPlayer()
        quiet(atLoad)
        atLoad.gain = VolumeTrim.gain(6)
        #expect(await atLoad.load(url: file, href: "long.m4a") == .loaded)
        atLoad.play()
        try await Task.sleep(for: .milliseconds(1500))
        let fedAtLoad = atLoad.gainTap.readings().frames
        atLoad.pause()

        let live = AudioPlayer()
        quiet(live)
        #expect(await live.load(url: file, href: "long.m4a") == .loaded)
        live.play()
        try await Task.sleep(for: .milliseconds(500))
        live.gain = VolumeTrim.gain(6)
        #expect(live.tapAttached)
        try await Task.sleep(for: .milliseconds(1500))
        let fedLive = live.gainTap.readings().frames
        live.pause()

        if fedAtLoad > 0 {
            #expect(fedLive > 0, "a tap attached to a playing item was never given its audio")
        }
    }

    // MARK: - A tap that is not given the audio

    /// A boosted book, playing, its clock in the test's hands.
    private func boosted() async throws -> (player: AudioPlayer, second: URL, directory: URL, clock: Clock) {
        let (player, second, directory) = try await twoFiles()
        let clock = Clock()
        player.engineClock = { clock.time }
        player.gain = VolumeTrim.gain(6)
        player.play()
        #expect(player.tapAttached)
        return (player, second, directory, clock)
    }

    @Test("a tap whose errors rise while the clock runs is taken off, and the book plays on")
    func aStarvedTapIsTakenOff() async throws {
        let (player, second, directory, clock) = try await boosted()
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = player.itemGenerationForTests

        player.checkTap()
        player.gainTap.sourceErrors.wrappingAdd(40, ordering: .relaxed)
        clock.time += 2
        player.checkTap()
        #expect(player.tapAttached, "one look with errors was taken for starvation")
        player.gainTap.sourceErrors.wrappingAdd(40, ordering: .relaxed)
        clock.time += 2
        player.checkTap()

        #expect(!player.tapAttached, "a tap passing on silence was left on the item")
        #expect(player.boostStoodDown)
        #expect(player.isPlaying, "the book was stopped for it")
        #expect(player.engineRate == player.rate)
        #expect(player.itemGenerationForTests == item, "the file was loaded again")
        #expect(player.underlyingVolume == 1, "louder falls back to as recorded")
        #expect(player.tapCarriesGain == true, "the book itself can still be made louder")

        // Not put back at the next file.
        #expect(await player.load(url: second, href: "two.m4a", fileChange: true) == .loaded)
        #expect(!player.tapAttached)

        // Until the app is next in front.
        player.appCameToFront()
        #expect(player.tapAttached)
        #expect(!player.boostStoodDown)
    }

    @Test("one refused block, with the audio flowing again after it, leaves the boost on")
    func oneBadBlockIsNotStarvation() async throws {
        let (player, _, directory, clock) = try await boosted()
        defer { try? FileManager.default.removeItem(at: directory) }

        player.checkTap()
        // A block refused while the output changed hands, and none after it.
        player.gainTap.sourceErrors.wrappingAdd(1, ordering: .relaxed)
        clock.time += 2
        player.checkTap()
        for _ in 0 ..< 4 {
            clock.time += 2
            player.checkTap()
        }
        // And another, long after: each alone is still one look.
        player.gainTap.sourceErrors.wrappingAdd(1, ordering: .relaxed)
        clock.time += 2
        player.checkTap()
        clock.time += 2
        player.checkTap()

        #expect(player.tapAttached)
        #expect(!player.boostStoodDown)
    }

    @Test("frames that stop arriving are not a fault by themselves")
    func flatFramesAreNotAFault() async throws {
        let (player, _, directory, clock) = try await boosted()
        defer { try? FileManager.default.removeItem(at: directory) }

        for _ in 0 ..< 5 {
            player.checkTap()
            clock.time += 2
        }

        #expect(player.tapAttached)
        #expect(!player.boostStoodDown)
    }

    @Test("errors over a clock that is not running, or across a seek, take nothing off")
    func errorsWithoutARunningClockAreLeft() async throws {
        let (player, _, directory, clock) = try await boosted()
        defer { try? FileManager.default.removeItem(at: directory) }

        // The clock has not moved between the two looks.
        player.checkTap()
        player.gainTap.sourceErrors.wrappingAdd(3, ordering: .relaxed)
        player.checkTap()
        #expect(player.tapAttached)

        // A seek between two looks starts the count again.
        player.gainTap.sourceErrors.wrappingAdd(3, ordering: .relaxed)
        await player.seek(to: 1)
        clock.time += 2
        player.checkTap()
        #expect(player.tapAttached, "errors from the audio a seek let go were read as starvation")

        // A paused book is not looked at.
        player.pause()
        player.gainTap.sourceErrors.wrappingAdd(3, ordering: .relaxed)
        clock.time += 2
        player.checkTap()
        #expect(player.tapAttached)
        #expect(!player.boostStoodDown)
    }

    // MARK: - The log

    @Test("each file change writes its line, and the next file's start is said")
    func aFileChangeIsWritten() async throws {
        let (subject, timeline, directory, hrefs) = try SilentNarration.book(files: 3, seconds: 4)
        defer { try? FileManager.default.removeItem(at: directory) }
        quiet(subject.player)
        #expect(await subject.play(from: timeline.entries[0]))
        subject.player.rate = 0  // held still: the only file ends are the two delivered here

        for next in 1 ... 2 {
            subject.player.onFinishedFile?()
            #expect(await ReadalongV3Tests.waitUntil {
                subject.player.currentAudioHref == hrefs[next] && subject.movesInFlight == 0
            })
            for _ in 0 ..< 50 { await Task.yield() }

            let written = lines("audio file change", about: hrefs[next], as: "to")
            #expect(written.count == 1, "file \(next): \(written)")
            let line = written.first ?? ""
            #expect(line.contains("from=\(AudioPlayer.fileTag(hrefs[next - 1]))"), "\(line)")
            #expect(line.contains("outcome=loaded"), "\(line)")
            #expect(line.contains("tap=false"), "\(line)")
            #expect(line.contains("volume=1.00"), "\(line)")
            #expect(line.contains("loadMs="), "\(line)")
            let length = Self.field("duration", of: line).flatMap(Double.init) ?? 0
            #expect(abs(length - 4) < 0.2, "the file that ended was four seconds long: \(line)")
            #expect(line.contains("readyAtStart=true"), "\(line)")
            #expect(!line.contains("narration-"), "the line names the file: \(line)")

            let started = lines("audio playing", about: hrefs[next], as: "tag")
            #expect(started.contains { $0.contains("why=nextFile") }, "\(started)")
        }
        // The first file was a start, not a file change.
        #expect(lines("audio file change", about: hrefs[0], as: "to").isEmpty)
    }

    @Test("a file change whose file will not open is written with what became of it")
    func aFailedFileChangeIsWritten() async throws {
        let (player, _, directory) = try await twoFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        player.play()
        let missing = directory.appending(path: "gone-\(UUID().uuidString).m4a")

        let outcome = await player.load(url: missing, href: missing.lastPathComponent, fileChange: true)

        #expect(outcome == .failed)
        let written = lines("audio file change", about: missing.lastPathComponent, as: "to")
        #expect(written.count == 1)
        #expect(written.first?.contains("outcome=failed") == true, "\(written)")
    }

    @Test("two seconds after a start the engine's own account is written")
    func theStartIsReportedOn() async throws {
        let directory = try SilentNarration.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = "report-\(UUID().uuidString.prefix(8)).m4a"
        let file = try SilentNarration.file(seconds: 4, named: name, in: directory)
        let player = AudioPlayer()
        quiet(player)
        player.startReportDelay = .milliseconds(50)
        #expect(await player.load(url: file, href: name) == .loaded)

        player.play()
        #expect(await ReadalongV3Tests.waitUntil {
            !self.lines("audio after its start", about: name, as: "file").isEmpty
        })

        let line = lines("audio after its start", about: name, as: "file").first ?? ""
        #expect(line.contains("why=reader"), "\(line)")
        #expect(line.contains("item=ready"), "\(line)")
        #expect(line.contains("tap=false"), "\(line)")
        #expect(line.contains("waiting="), "\(line)")
        #expect(!line.contains(name), "the line names the file: \(line)")

        // A start paused before the look writes nothing about it.
        player.pause()
        let before = lines("audio after its start", about: name, as: "file").count
        player.play()
        player.pause()
        try await Task.sleep(for: .milliseconds(150))
        #expect(lines("audio after its start", about: name, as: "file").count == before)
    }

    @Test("a watchdog tick that comes late is said, and one on time is not")
    func aLateTickIsSaid() async throws {
        let directory = try SilentNarration.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = "late-\(UUID().uuidString.prefix(8)).m4a"
        let file = try SilentNarration.file(seconds: 4, named: name, in: directory)
        let player = AudioPlayer()
        quiet(player)
        #expect(await player.load(url: file, href: name) == .loaded)

        player.noteWatchdogTick(after: .seconds(2), expecting: .seconds(2))
        player.noteWatchdogTick(after: .milliseconds(4900), expecting: .seconds(2))
        #expect(lines("audio watchdog woke late", about: name, as: "tag").isEmpty)

        player.noteWatchdogTick(after: .seconds(41), expecting: .seconds(2))
        let written = lines("audio watchdog woke late", about: name, as: "tag")
        #expect(written.count == 1)
        #expect(written.first?.contains("gap=41.0") == true, "\(written)")
    }

    @Test("a route is written by the kind of its outputs, and a change by its reason")
    func routesAreNamedByKind() {
        #expect(AudioPlayer.describe(outputs: []) == "none")
        #expect(AudioPlayer.describe(outputs: ["Speaker"]) == "Speaker")
        #expect(AudioPlayer.describe(outputs: ["Speaker", "BluetoothA2DPOutput"]) == "Speaker+BluetoothA2DPOutput")
        #expect(PlaybackEnvironmentLog.name(ofRouteChange: 1) == "newDeviceAvailable")
        #expect(PlaybackEnvironmentLog.name(ofRouteChange: 2) == "oldDeviceUnavailable")
        #expect(PlaybackEnvironmentLog.name(ofRouteChange: 3) == "categoryChange")
        #expect(PlaybackEnvironmentLog.name(ofRouteChange: 4) == "override")
        #expect(PlaybackEnvironmentLog.name(ofRouteChange: 8) == "routeConfigurationChange")
        #expect(PlaybackEnvironmentLog.name(ofRouteChange: 99) == "reason99")
        #expect(PlaybackEnvironmentLog.name(ofRouteChange: nil) == "none")
    }

    /// The tag a file goes by in these lines is the same on both clients, so
    /// a line from either names a file the same way: these are the values
    /// Android's `FileChangeLogTest` holds its own `fileTag` to.
    @Test("a file is tagged as the Android app tags it")
    func aFileIsTaggedAsAndroidTagsIt() {
        #expect(AudioPlayer.fileTag("OEBPS/Audio/track1.mp3") == "58e64cdf")
        #expect(AudioPlayer.fileTag("track1.mp3") == "58e64cdf")
        #expect(AudioPlayer.fileTag("a.wav") == "64e99f10")
        #expect(AudioPlayer.fileTag(nil) == "")
        #expect(AudioPlayer.fileTag("") == "")
    }

    /// What `SilentNarration` says of its files, held to: the many-file test
    /// below is only worth keeping if what it plays is decoded the way a
    /// listener's narration is.
    @Test("the silence these tests play is encoded as narration is")
    func theSilenceIsShapedLikeNarration() async throws {
        let directory = try SilentNarration.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try SilentNarration.file(seconds: 1, named: "shape.m4a", in: directory)

        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let description = try #require(try await track.load(.formatDescriptions).first)
        let format = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee)
        #expect(format.mFormatID == kAudioFormatMPEG4AAC, "not AAC")
        #expect(format.mSampleRate == 22_050)
        #expect(format.mChannelsPerFrame == 2)
        let seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - 1) < 0.1, "a second of silence came out \(seconds) s long")
    }

    // MARK: - Many files, through the real engine

    /// A regression test, and not evidence about the silence of 17 Dec 2026:
    /// this is a Mac, with no lock screen, no background and no audio session,
    /// and nothing here can hear. It holds that a book of many short files —
    /// in the codec and shape real narration has — is played through to its
    /// end by the real engine, with every file change on a ready item, one
    /// request for the session, no tap, and its line in the log.
    @Test("a book of many files plays through every file change to its end")
    func manyFilesPlayThrough() async throws {
        let count = 8
        let (subject, timeline, directory, hrefs) = try SilentNarration.book(files: count, seconds: 0.6)
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = subject.player
        player.watchdogInterval = .seconds(3600)
        player.startReportDelay = .seconds(3600)
        var asked = 0
        player.activateSession = {
            asked += 1
            return true
        }
        var notReady = 0
        var taps = 0

        #expect(await subject.play(from: timeline.entries[0]))
        var seen: Set<String> = []
        let deadline = ContinuousClock.now + .seconds(60)
        while player.sessionsEnded == 0, ContinuousClock.now < deadline {
            if let href = player.currentAudioHref, subject.movesInFlight == 0, !seen.contains(href) {
                seen.insert(href)
                if player.readyWhenRateRestored == false { notReady += 1 }
                if player.tapAttached { taps += 1 }
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(player.sessionsEnded == 1, "the book did not reach its end: it is at \(player.currentAudioHref ?? "nothing")")
        #expect(!player.isPlaying)
        #expect(asked == 1, "the session was asked for \(asked) times across \(count - 1) file changes")
        #expect(notReady == 0)
        #expect(taps == 0)
        for next in 1 ..< count {
            let written = lines("audio file change", about: hrefs[next], as: "to")
            #expect(written.count == 1, "file \(next): \(written)")
            #expect(written.first?.contains("outcome=loaded") == true, "\(written)")
            #expect(written.first?.contains("intent=playing") == true, "\(written)")
            #expect(written.first?.contains("readyAtStart=true") == true, "\(written)")
        }
    }
}

/// An engine clock a test moves.
@MainActor
private final class Clock {
    var time: TimeInterval = 10
}
