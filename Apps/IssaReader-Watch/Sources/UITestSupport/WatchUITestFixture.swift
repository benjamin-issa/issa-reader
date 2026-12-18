#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore
import IssaWatchCore
import Observation
import SwiftUI

/// The switch a UI test throws to put the Watch app in a known state.
///
/// Kept out of a shipping build the way the iPhone's `UITestFixture` is, and
/// by the same three things, of which only the first is structural.
/// `project.watch.yml` sets `EXCLUDED_SOURCE_FILE_NAMES` for this directory on
/// Release, so the compiler is never handed these files. `ISSA_UITEST_FIXTURE`
/// is defined for Debug alone, which keeps the call sites out as well. And
/// nothing here does anything unless a launch **argument** asks for it, which
/// only whoever launches the process can set.
///
/// The argument is the iPhone's, on purpose: `scripts/release.sh` greps every
/// archived binary for that one string, the Watch app's and its widget's
/// among them, and fails the release if it finds it.
///
/// With the argument alone the app opens signed in with no books. A second
/// argument, `-IssaUITestScene <name>`, names a scene, and every screen the
/// app has can be reached from one of them. There are two kinds, asked for
/// the same way. One of `Scene`'s cases is a Watch in that state, with no
/// server and no iPhone behind it, drawn by the app itself: its books are
/// real read-alongs, so a book opened from one of them opens in the real
/// player. A name beginning `player.` is one of the player's own screens,
/// drawn alone over the app (`WatchPlayerFixtureScenes`).
///
/// `-IssaUITestOpenURL <link>` hands the app a link once it is up, by the
/// way a tap on a complication does; with `-IssaUITestOpenURLFirst` too, it
/// is handed over just before the app first comes to the front instead.
///
/// What is playing, for any scene: `-IssaUITestPhoneNowPlaying now|late|stale`
/// is the iPhone's word that a book is playing on it, said two minutes
/// before the fixture's now, or arriving a moment after the app is up
/// (`-IssaUITestLateAfter <seconds>`, 3 by default), or said half an hour
/// ago. `-IssaUITestPhoneStartsAudio late|beforeModel` is watchOS's word that
/// the iPhone has started, by the delegate's own door a moment after the app
/// is up, or before there is a model to tell. `-IssaUITestWatchSounding
/// <bookID>` has the Watch's own player say that book is sounding.
///
/// `-IssaUITestCodeApprovedAfter <polls>` has the code screen's library
/// approve the first code it hands out once it has been asked after that
/// many times, and hand out a different code each time after the first.
enum WatchUITestFixture {
    static let argument = "-IssaUITestFixture"
    /// Names the scene: `-IssaUITestScene home`, `-IssaUITestScene
    /// player.more`.
    static let sceneArgument = "-IssaUITestScene"
    /// A link to open once the app is up: `-IssaUITestOpenURL
    /// issareader://book/<id>?paused=1`.
    static let openURLArgument = "-IssaUITestOpenURL"
    static let openURLFirstArgument = "-IssaUITestOpenURLFirst"
    static let phoneNowPlayingArgument = "-IssaUITestPhoneNowPlaying"
    static let phoneStartsAudioArgument = "-IssaUITestPhoneStartsAudio"
    static let watchSoundingArgument = "-IssaUITestWatchSounding"
    static let lateAfterArgument = "-IssaUITestLateAfter"
    static let codeApprovedAfterArgument = "-IssaUITestCodeApprovedAfter"

    /// The iPhone's word that a book is playing on it.
    enum PhoneWord: String {
        /// Said two minutes before the fixture's now, as the app starts.
        case now
        /// Said now, arriving a moment after the app is up.
        case late
        /// Said half an hour ago, by an iPhone app that has said nothing
        /// since: not believed.
        case stale
    }

    /// watchOS's word that the iPhone has started audio.
    enum PhoneStart: String {
        /// A moment after the app is up.
        case late
        /// Before the app has a model to tell.
        case beforeModel
    }

    static var phoneWord: PhoneWord? {
        guard isRequested else { return nil }
        return value(after: phoneNowPlayingArgument).flatMap(PhoneWord.init(rawValue:))
    }

    static var phoneStartsAudio: PhoneStart? {
        guard isRequested else { return nil }
        return value(after: phoneStartsAudioArgument).flatMap(PhoneStart.init(rawValue:))
    }

    /// How long after the app is up late word arrives.
    static var lateAfter: Duration {
        .seconds(value(after: lateAfterArgument).flatMap(Double.init) ?? 3)
    }

    /// How many times the library's first code is asked after before it is
    /// approved: never, unless a launch names a number.
    static var codeApprovedAfter: Int? {
        guard isRequested else { return nil }
        return value(after: codeApprovedAfterArgument).flatMap(Int.init)
    }

    /// Whether this launch asked for the fixture.
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains(argument)
    }

    /// The word after an argument, where the launch gave one.
    static func value(after argument: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1)
        else { return nil }
        return arguments[index + 1]
    }

    /// Who can draw a scene by name, over the app. The player keeps its
    /// scenes in a file of its own and is named here once.
    @MainActor static let sceneProviders: [@MainActor (String) -> AnyView?] = [
        WatchPlayerFixtureScenes.scene(named:),
    ]

    /// The scene this launch asked for, if it asked for one that is drawn
    /// over the app and not by it.
    @MainActor static var requestedScene: AnyView? {
        guard isRequested, let name = value(after: sceneArgument) else { return nil }
        for provider in sceneProviders {
            if let scene = provider(name) { return scene }
        }
        return nil
    }

    /// The states the app can be opened in.
    enum Scene: String, CaseIterable {
        /// Signed in, no books: "No books yet".
        case empty
        /// No sign-in and no iPhone: "Sign in on iPhone".
        case signInOnPhone
        /// The code screen, for a library the Watch knows.
        case code
        /// The code screen with its QR code open.
        case qr
        /// The code screen on a Watch that knows no library: the address field.
        case address
        /// "Library session ended", on a Watch with no books.
        case sessionEnded
        /// "Signed out", on a Watch with no books.
        case signedOut
        /// "Signed out", laid over the home screen of a Watch with books.
        case signedOutWithBooks
        /// Home: a book in progress, three more, Get books and Settings.
        case home
        /// Home with one book not yet started.
        case homeNotStarted
        /// Home with no network: the Offline card.
        case homeOffline
        /// Home while the iPhone says a book is playing on it: "Playing on
        /// iPhone" at the top.
        case homePhonePlaying
        /// Home, and then watchOS says the iPhone has started audio: Now
        /// Playing for it, pushed by the delegate's own path.
        case phoneStartedAudio
        /// Home, with the iPhone's word that a book is playing half an hour
        /// old: an iPhone app killed while it played. No row.
        case homePhonePlayingStale
        /// "No books yet" while the iPhone says a book is playing on it:
        /// "Playing on iPhone" at the top of that first screen too.
        case emptyPhonePlaying
        /// "Sign in on iPhone" while the iPhone says a book is playing on it.
        case signInOnPhonePhonePlaying
        /// The Library: books on the Watch, off it, on their way and stopped.
        case library
        /// The download sheet, before anything is fetched.
        case downloadSheet
        case downloading
        /// Downloading, with nothing arriving for longer than the stall
        /// time: "Downloading slowly". Its clock runs thirty times fast.
        case downloadingSlowly
        case waiting
        case paused
        case readyOffline
        /// Refused for want of room.
        case notEnoughRoom
        /// Begun, and failed part-way because the Watch filled up: the
        /// download manager says only that it failed.
        case roomRanOut
        /// Failed for a reason of its own.
        case downloadFailed
        /// "On Watch": four books and the footer.
        case onWatch
        /// "On Watch" with a book that is wanted and has no room.
        case onWatchStopped
        /// The Finished screen, over home.
        case finished
        case settings
        /// Settings on a Watch that is not signed in.
        case settingsSignedOut
        case playbackSpeed
        case speaker
        case actionButton
        case cleanup
        case keepAtMost
        /// The Sound check page, with a try on record.
        case soundCheck
        /// The Sound check page on a Watch that has asked for nothing yet.
        case soundCheckEmpty
        /// The player, opened on The Time Machine as Resume opens it.
        case player
    }

    /// The scene this launch asked for: `empty` when none was named, and
    /// under any of the player's own, which are drawn over it.
    static var scene: Scene {
        value(after: sceneArgument).flatMap(Scene.init(rawValue:)) ?? .empty
    }

    /// Whether the code screen should open its QR code at once.
    static var opensQRCode: Bool { isRequested && scene == .qr }

    // MARK: - The books

    struct FixtureBook {
        let id: String
        let title: String
        let author: String
        let duration: Double
        let bytes: Int64
    }

    // Public-domain titles, with sizes and lengths made up for the screens.
    static let timeMachine = FixtureBook(
        id: "3fd4494b-0000-4000-8000-000000000001", title: "The Time Machine", author: "H. G. Wells",
        duration: 12 * 3600 + 30 * 60, bytes: 640_000_000)
    static let dracula = FixtureBook(
        id: "96bc0e87-0000-4000-8000-000000000002", title: "Dracula", author: "Bram Stoker",
        duration: 15 * 3600 + 28 * 60, bytes: 410_000_000)
    static let alice = FixtureBook(
        id: "35f8896e-0000-4000-8000-000000000003", title: "Alice's Adventures in Wonderland",
        author: "Lewis Carroll", duration: 2 * 3600 + 58 * 60, bytes: 210_000_000)
    static let peterAndWendy = FixtureBook(
        id: "2f65a98c-0000-4000-8000-000000000004", title: "Peter and Wendy", author: "J. M. Barrie",
        duration: 5 * 3600 + 4 * 60, bytes: 240_000_000)
    static let emma = FixtureBook(
        id: "893377f2-0000-4000-8000-000000000005", title: "Emma", author: "Jane Austen",
        duration: 14 * 3600 + 22 * 60, bytes: 3_200_000_000)
    static let littleWomen = FixtureBook(
        id: "020cd17b-0000-4000-8000-000000000006", title: "Little Women", author: "Louisa May Alcott",
        duration: 11 * 3600 + 40 * 60, bytes: 640_000_000)

    static let server = "https://library.example.com"
    /// The moment every fixture runs at.
    static let now = Date(timeIntervalSince1970: 1_796_500_000)

    private static func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

    private static func entry(
        _ book: FixtureBook, openedHoursAgo: Double? = nil, addedHoursAgo: Double = 100, onWatch: Bool = true,
        place: WatchShelf.Place? = nil,
    ) -> WatchShelf.Entry {
        WatchShelf.Entry(
            id: book.id, title: book.title, author: book.author, duration: book.duration, bytes: book.bytes,
            isOnWatch: onWatch, addedAt: hoursAgo(addedHoursAgo), lastOpenedAt: openedHoursAgo.map(hoursAgo),
            place: place)
    }

    /// When the books being read were last read, as the library says it:
    /// The Time Machine an hour ago, Dracula yesterday. The Library lists
    /// them first, under "Currently reading", and the rest under "All books".
    private static let readAt: [String: Double] = [
        timeMachine.id: hoursAgo(1).timeIntervalSince1970 * 1000,
        dracula.id: hoursAgo(30).timeIntervalSince1970 * 1000,
    ]

    private static func libraryEntry(_ book: FixtureBook) -> WatchLibraryEntry {
        WatchLibraryEntry(
            id: book.id, title: book.title, author: book.author, duration: book.duration, bytes: book.bytes,
            isReading: readAt[book.id] != nil, readAt: readAt[book.id])
    }

    /// The Time Machine, part-way through chapter 12.
    private static var inProgress: WatchShelf.Place {
        WatchShelf.Place(
            bookTime: timeMachine.duration - (4 * 3600 + 12 * 60), total: timeMachine.duration,
            chapterTitle: "The Palace of Green Porcelain", chapterNumber: 12, timestamp: 1_796_499_000_000)
    }

    private static var booksOnWatch: [WatchShelf.Entry] {
        let draculaPlace = WatchShelf.Place(
            bookTime: dracula.duration - (9 * 3600 + 5 * 60), total: dracula.duration, timestamp: 1)
        return [
            entry(timeMachine, openedHoursAgo: 1, place: inProgress),
            entry(dracula, openedHoursAgo: 30, place: draculaPlace),
            entry(alice, openedHoursAgo: 50),
            entry(peterAndWendy, addedHoursAgo: 60),
        ]
    }

    /// The shelf a scene opens with.
    private static func shelf(for scene: Scene) -> [WatchShelf.Entry] {
        switch scene {
        case .empty, .signInOnPhone, .code, .qr, .address, .sessionEnded, .signedOut, .downloadSheet,
             .downloading, .downloadingSlowly, .waiting, .paused, .notEnoughRoom, .roomRanOut, .downloadFailed,
             .emptyPhonePlaying, .signInOnPhonePhonePlaying:
            return []
        case .homeNotStarted:
            return [entry(emma, addedHoursAgo: 2)]
        case .library:
            let draculaPlace = WatchShelf.Place(
                bookTime: dracula.duration - (4 * 3600 + 12 * 60), total: dracula.duration, timestamp: 1)
            return [
                entry(timeMachine, openedHoursAgo: 1, place: inProgress),
                entry(dracula, openedHoursAgo: 30, onWatch: false, place: draculaPlace),
            ]
        case .readyOffline:
            return [entry(littleWomen, addedHoursAgo: 0)]
        case .signedOutWithBooks, .home, .homeOffline, .onWatch, .onWatchStopped, .finished, .settings,
             .settingsSignedOut, .playbackSpeed, .speaker, .actionButton, .cleanup, .keepAtMost, .soundCheck,
             .soundCheckEmpty, .player, .homePhonePlaying, .phoneStartedAudio, .homePhonePlayingStale:
            return booksOnWatch
        }
    }

    // MARK: - The model

    /// The app's model for the scene this launch asked for, or nil when the
    /// fixture was not asked for at all.
    @MainActor
    static func model() -> WatchAppModel? {
        guard isRequested else { return nil }
        let scene = Self.scene

        // A folder and a set of defaults of this launch's own, so no run
        // leaves anything for the next.
        let root = Self.root
        try? FileManager.default.removeItem(at: root)
        let suite = "issa.watch.fixture"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let defaults = UserDefaults(suiteName: suite) ?? .standard

        let shelved = shelf(for: scene)
        try? WatchShelfStore.seed(WatchShelf(entries: shelved), in: root)
        // A read-along where each archive would be, so a book on the shelf
        // is a book the real player opens and plays, and one that is removed
        // has a file to lose. The same small one for all of them, bundled
        // with Debug builds: the shelf says which book it is, and how large.
        let books = root.appending(path: "Books", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        let readalong = Bundle.main.url(forResource: "readalong-v3", withExtension: "epub")
        for entry in shelved where entry.isOnWatch {
            let archive = WatchShelfStore.archiveURL(for: entry.id, in: books)
            if let readalong {
                try? FileManager.default.copyItem(at: readalong, to: archive)
            } else {
                try? Data("fixture".utf8).write(to: archive)
            }
        }

        // The sign-in.
        let keychain = FixtureKeychain()
        let accounts = WatchAccountStore(defaults: defaults)
        switch scene {
        case .signInOnPhone, .address, .signInOnPhonePhonePlaying:
            break
        case .code, .qr:
            accounts.save(.init(knownServer: server))
        case .signedOut, .signedOutWithBooks, .settingsSignedOut:
            accounts.save(.init(waitsForTap: true, knownServer: server))
        default:
            keychain.write("fixture-token", account: server)
            let account = WatchAccount(server: server, user: "Wendy", origin: .phone, epoch: 1)
            accounts.save(.init(account: account, knownServer: server))
        }
        // The news was read on an earlier day: Settings is what is on show.
        if scene == .settingsSignedOut { defaults.set(true, forKey: "issa.watch.noticeRead") }
        if scene == .soundCheck { SoundCheckStore(defaults: defaults).save(soundCheckRecord) }

        let downloads = FixtureDownloads()
        let free: Int64 = switch scene {
        case .notEnoughRoom, .onWatchStopped, .library: 310_000_000
        case .roomRanOut: 40_000_000
        default: 6_200_000_000
        }

        // Every scene runs at one moment but the slow download's, whose
        // clock runs fast enough for the stall time to pass within a second
        // or two of its first look.
        let launched = Date()
        let pace: TimeInterval = scene == .downloadingSlowly ? 30 : 0
        var dependencies = WatchDependencies(
            root: root, defaults: defaults, keychain: keychain, link: UnlinkedPhone(), downloads: downloads,
            freeBytes: { free }, now: { now.addingTimeInterval(Date().timeIntervalSince(launched) * pace) },
            isLive: false,
            codeTransport: { _ in FixtureGrantServer(approvedAfter: codeApprovedAfter) }, afterStart: nil)
        let link = value(after: openURLArgument).flatMap(URL.init(string:))
        let linkFirst = ProcessInfo.processInfo.arguments.contains(openURLFirstArgument)
        var afterStart: [@MainActor (WatchAppModel) -> Void] = []
        if scene == .sessionEnded {
            // A session can only end after there was one: the server refuses
            // the token, and there is no iPhone to ask for another.
            afterStart.append { $0.handle(.serverRefusedToken) }
        }
        if scene == .phoneStartedAudio {
            afterStart.append { _ in PhoneNowPlayingFixture.phoneStartsAudio() }
        }
        if let link, !linkFirst {
            // Through the door `.onOpenURL` uses, and no other.
            afterStart.append { $0.open(link) }
        }
        if phoneWord == .late {
            afterStart.append { model in
                Task {
                    try? await Task.sleep(for: lateAfter)
                    // As a context from the iPhone arrives.
                    model.takePhoneNowPlaying(PhoneNowPlayingFixture.saidNow)
                }
            }
        }
        if phoneStartsAudio == .late {
            afterStart.append { _ in
                Task {
                    try? await Task.sleep(for: lateAfter)
                    PhoneNowPlayingFixture.phoneStartsAudio()
                }
            }
        }
        if !afterStart.isEmpty {
            dependencies.afterStart = { model in afterStart.forEach { $0(model) } }
        }
        let model = WatchAppModel(dependencies)

        // The library, as the Watch would have kept it.
        model.library = [alice, dracula, emma, littleWomen, peterAndWendy, timeMachine].map(libraryEntry)
        model.libraryState = .loaded
        open(scene, in: model, downloads: downloads, free: free)
        switch phoneWord {
        case .now: model.takePhoneNowPlaying(PhoneNowPlayingFixture.playing)
        case .stale: model.takePhoneNowPlaying(PhoneNowPlayingFixture.stale)
        case .late, nil: break
        }
        WatchPlayerCenter.shared.standInSounding = value(after: watchSoundingArgument)
        // Handed over as the app first comes to the front, before it routes:
        // the link, then the app's activation, as watchOS can deliver them.
        if let link, linkFirst { model.linkBeforeFirstActivation = link }
        return model
    }

    /// Where a fixture's launch keeps what it writes.
    private static var root: URL {
        FileManager.default.temporaryDirectory.appending(path: "issa-watch-fixture", directoryHint: .isDirectory)
    }

    /// What stands in, on a simulator, for the things the player takes from
    /// the Watch itself: where the sound goes, which a simulator cannot be
    /// asked and the launch says (`-IssaUITestSound headphones|speaker`,
    /// headphones by default); the places it keeps, in this launch's own
    /// folder; and the complications' record, in memory.
    @MainActor
    static func playerStandIns() -> WatchPlayerCenter.StandIns {
        let route: SoundRoute = value(after: "-IssaUITestSound") == "speaker"
            ? .speaker : .headphones(name: "AirPods Pro")
        let memory = PlayerFixtureSnapshotMemory()
        return WatchPlayerCenter.StandIns(
            sound: PlayerFixtureSound(route: route),
            places: WatchPlaceStore(directory: root.appending(path: "WatchPlaces", directoryHint: .isDirectory)),
            glances: .init(writer: WatchSnapshotWriter(storage: memory.storage), reload: {}))
    }

    /// The try the Sound check page shows: refused in the spoken-audio mode,
    /// given in the plain one, and through headphones once the outputs had
    /// settled. Every line the page can have, at its longest. Made at
    /// launch, so it is today's.
    private static var soundCheckRecord: SoundCheckRecord {
        SoundCheckRecord(
            date: Date(),
            activation: SoundActivation(
                activated: true, outputs: [SoundOutput(portType: "BluetoothA2DPOutput", name: "AirPods Pro")],
                askedTwice: true, firstError: SoundError(domain: NSOSStatusErrorDomain, code: 561_017_449)),
            isCharging: false, speakerPolicy: .askEachSession, trigger: .press, routeWait: 0.4)
    }

    /// The downloads a scene has in hand, and the screen it opens on.
    @MainActor
    private static func open(_ scene: Scene, in model: WatchAppModel, downloads: FixtureDownloads, free: Int64) {
        let fetching = DownloadManager.State.downloading(
            fractionCompleted: 0.42, bytesWritten: 270_000_000, totalBytes: 640_000_000)
        func stall(_ book: FixtureBook, origin: StalledDownloads.Origin, _ reason: StalledDownloads.Reason) {
            model.stalled.record(StalledDownloads.Item(
                id: book.id, title: book.title, bytes: book.bytes, origin: origin, reason: reason))
        }
        let download: [WatchRoute] = [.library, .download(bookID: littleWomen.id)]

        switch scene {
        case .empty, .signInOnPhone, .sessionEnded, .signedOut, .signedOutWithBooks, .home, .homeNotStarted:
            break
        case .homeOffline:
            model.conditions.isOnline = false
            model.conditions.isOnWiFi = false
        case .homePhonePlaying, .phoneStartedAudio, .emptyPhonePlaying, .signInOnPhonePhonePlaying:
            // As the iPhone's context would have it: the same book that
            // started the audio.
            model.takePhoneNowPlaying(PhoneNowPlayingFixture.playing)
        case .homePhonePlayingStale:
            model.takePhoneNowPlaying(PhoneNowPlayingFixture.stale)
        case .code, .qr, .address:
            model.path = [.code]
        case .library:
            downloads.states[littleWomen.id] = fetching
            stall(emma, origin: .phone, .noRoom(needed: emma.bytes, free: free))
            model.path = [.library]
        case .downloadSheet, .readyOffline:
            model.path = download
        case .downloading, .downloadingSlowly:
            downloads.states[littleWomen.id] = fetching
            model.path = download
        case .waiting:
            downloads.states[littleWomen.id] = fetching
            model.conditions.isOnWiFi = false
            model.path = download
        case .paused:
            downloads.states[littleWomen.id] = .paused(fractionCompleted: 0.42)
            model.path = download
        case .notEnoughRoom:
            stall(littleWomen, origin: .wearer, .noRoom(needed: littleWomen.bytes, free: free))
            model.path = download
        case .roomRanOut:
            // Nothing is on the stalled list: the app has to notice the
            // failure and work out for itself that room is why.
            downloads.states[littleWomen.id] = .failed("The operation couldn’t be completed.")
            model.path = download
        case .downloadFailed:
            stall(littleWomen, origin: .wearer, .failed("The server returned 500."))
            model.path = download
        case .onWatch:
            model.path = [.onWatch]
        case .onWatchStopped:
            stall(emma, origin: .phone, .noRoom(needed: emma.bytes, free: free))
            model.path = [.onWatch]
        case .finished:
            model.finishedBookID = dracula.id
        case .settings, .settingsSignedOut:
            model.path = [.settings]
        case .playbackSpeed:
            model.path = [.settings, .playbackSpeed]
        case .speaker:
            model.path = [.settings, .speaker]
        case .actionButton:
            model.path = [.settings, .actionButton]
        case .cleanup:
            model.path = [.settings, .cleanup]
        case .keepAtMost:
            model.path = [.settings, .cleanup, .keepAtMost]
        case .soundCheck, .soundCheckEmpty:
            model.path = [.settings, .soundCheck]
        case .player:
            model.path = [.player(bookID: timeMachine.id, autoplay: true)]
        }
    }
}

/// A keychain that is a dictionary, and gone with the process.
private final class FixtureKeychain: TokenPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    func read(account: String) -> String? { lock.withLock { tokens[account] } }

    @discardableResult
    func write(_ token: String, account: String) -> Bool {
        lock.withLock { tokens[account] = token }
        return true
    }

    @discardableResult
    func delete(account: String) -> Bool {
        lock.withLock { tokens[account] = nil }
        return true
    }
}

/// The downloads as a table a scene fills in. The buttons work: Download
/// starts one, Pause pauses it, Cancel forgets it. None of them finishes on
/// its own.
@Observable
@MainActor
final class FixtureDownloads: WatchDownloading {
    var states: [String: DownloadManager.State] = [:]
    var onFinished: ((String) -> Void)?
    var onReattached: (() -> Void)?

    func state(for bookID: String) -> DownloadManager.State? { states[bookID] }

    func origin(of bookID: String) -> StalledDownloads.Origin? { states[bookID] == nil ? nil : .wearer }

    var inFlight: Set<String> {
        var books = Set<String>()
        for (bookID, state) in states {
            switch state {
            case .queued, .downloading, .paused: books.insert(bookID)
            case .finished, .failed: break
            }
        }
        return books
    }

    var failed: [String: String] {
        var books: [String: String] = [:]
        for (bookID, state) in states {
            if case let .failed(reason) = state { books[bookID] = reason }
        }
        return books
    }

    func start(_ bookID: String, origin _: StalledDownloads.Origin) async {
        let fraction = states[bookID]?.fraction ?? 0
        states[bookID] = .downloading(
            fractionCompleted: fraction, bytesWritten: Int64(fraction * 640_000_000), totalBytes: 640_000_000)
    }

    /// A table has no transfer to make again: a stalled scene stays as it
    /// is drawn.
    func remake(_: String) async -> Bool { false }

    func pause(_ bookID: String) {
        states[bookID] = .paused(fractionCompleted: states[bookID]?.fraction ?? 0)
    }

    func cancel(_ bookID: String) { states[bookID] = nil }

    func stopAll() { states = [:] }

    func use(server _: URL) {}

    func finishBackgroundEvents(for _: String) async {}
}

/// A library that hands out one code and never hears it approved, so the
/// code screen can be looked at for as long as a test likes.
///
/// Unless a launch names a number (`-IssaUITestCodeApprovedAfter`): then the
/// first code it handed out, and only that one, is approved once it has been
/// asked after that many times, and every code after the first is another.
/// A test can then tell the code on screen went on being asked after: a code
/// that stopped is never approved, and neither is a fresh one.
private struct FixtureGrantServer: DeviceGrantTransport {
    static let firstDeviceCode = "3f9c1e7a5b2d4c6e8f0a1b3c5d7e9f1a"
    let approvedAfter: Int?

    func start() async throws -> DeviceAuthorization {
        var deviceCode = Self.firstDeviceCode
        var userCode = "K7FQ-29QX"
        if approvedAfter != nil {
            let number = await FixtureGrantLedger.shared.handOut()
            if number > 1 {
                deviceCode += "-\(number)"
                userCode = String(format: "N4WC-%04d", number)
            }
        }
        let json = """
            {"device_code": "\(deviceCode)", "user_code": "\(userCode)",
             "verification_uri": "https://library.example.com/device",
             "verification_uri_complete": "https://library.example.com/device?device_code=\(deviceCode)",
             "expires_in": 900, "interval": 5}
            """
        return try JSONDecoder().decode(DeviceAuthorization.self, from: Data(json.utf8))
    }

    func poll(deviceCode: String) async -> DevicePollResult {
        guard let approvedAfter, deviceCode == Self.firstDeviceCode else { return .error(.authorizationPending) }
        let asked = await FixtureGrantLedger.shared.askedAfter(deviceCode)
        return asked >= approvedAfter ? .token("fixture-code-token") : .error(.authorizationPending)
    }

    func wait(seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}

/// What the fixture's library has handed out and been asked, across the
/// code screens of one launch: each asks a server of its own.
private actor FixtureGrantLedger {
    static let shared = FixtureGrantLedger()
    private var handedOut = 0
    private var asked: [String: Int] = [:]

    /// The number of the code being handed out, from 1.
    func handOut() -> Int {
        handedOut += 1
        return handedOut
    }

    /// How many times a code has been asked after, this time included.
    func askedAfter(_ deviceCode: String) -> Int {
        asked[deviceCode, default: 0] += 1
        return asked[deviceCode, default: 0]
    }
}

/// The scene a launch asked for, over the whole screen, or nothing.
///
/// Drawn from the probe's place in the app, which is over its first screen:
/// a scene of the player's has to be reachable without the app's root.
struct WatchFixtureSceneHost: View {
    var body: some View {
        if let scene = WatchUITestFixture.requestedScene {
            scene
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WatchColors.screen.color.ignoresSafeArea())
        }
    }
}

/// Publishes the numbers the Watch's UI tests measure against.
///
/// For the reason the iPhone's `LayoutProbe` gives: a test that asserts a
/// margin of 13 holds a second copy of `WatchMetrics.edgePadding`, and a
/// margin drifting from its token is exactly what such a test exists to
/// catch. The test reads the token out of the running app instead.
///
/// An invisible element of its own, so that it changes nothing it measures.
struct WatchLayoutProbe: View {
    static let identifier = "probe.layout"

    var body: some View {
        ZStack(alignment: .topLeading) {
            WatchFixtureSceneHost()
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier(Self.identifier)
                .accessibilityLabel("layout probe")
                .accessibilityValue(Self.reading)
                .allowsHitTesting(false)
        }
    }

    /// `edge=13;pill=36`
    static var reading: String {
        "edge=\(Self.number(WatchMetrics.edgePadding));pill=\(Self.number(WatchMetrics.pillHeight))"
    }

    private static func number(_ value: Double) -> String {
        String(format: "%g", value)
    }
}
#endif
