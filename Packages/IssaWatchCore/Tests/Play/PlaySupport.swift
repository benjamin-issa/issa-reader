import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback

@testable import IssaWatchCore

/// What the player's suites share: the read-along fixtures, read where the
/// playback package keeps them, and stand-ins for the rest of the Watch app.
enum PlayFixtures {
    /// The checkout's root: this file is `Packages/IssaWatchCore/Tests/Play/…`.
    static var root: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { url.deleteLastPathComponent() }
        return url
    }

    /// A read-along fixture of the playback package: `readalong` is the one
    /// a Storyteller 2 server aligned (two chunks), `readalong-v3` the one a
    /// Storyteller 3 server did (six).
    static func readalong(_ name: String = "readalong-v3") -> URL {
        root.appending(path: "Packages/IssaPlayback/Tests/Fixtures/\(name).epub")
    }

    static func scratch(_ label: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-watch-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// A book as the catalogue sends one, with only what these suites read.
    static func book(
        _ uuid: String, title: String = "The Time Machine", status: String? = nil,
        position: StoredPosition? = nil,
    ) -> Book {
        var json: [String: Any] = [
            "uuid": uuid, "title": title,
            "authors": [], "narrators": [], "creators": [], "collections": [],
            "identifiers": [], "tags": [], "series": [],
            "readaloud": ["uuid": "r", "filepath": "r.epub", "identifiers": []],
        ]
        if let status { json["status"] = ["uuid": "status-\(status)", "name": status] }
        var book = try! JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))
        book.position = position
        return book
    }

    /// A listening position on a chunk's own clock.
    static func audioPosition(
        href: String, within: Double, of total: Double, timestamp: Double,
    ) -> StoredPosition {
        StoredPosition(
            locator: ReadiumLocator(
                href: href, type: "audio/mpeg",
                locations: .init(progression: within, totalProgression: total)),
            timestamp: timestamp)
    }
}

actor PlayerShelfStub: WatchShelfPort {
    var books: [String: WatchBookFiles] = [:]
    var titles: [String: WatchBookDetails] = [:]
    var current: String?
    private(set) var opened: [String] = []
    private(set) var closed: [String] = []
    private(set) var places: [String: [WatchShelfPlace]] = [:]
    private(set) var finished: [String] = []
    /// How many times a book's files have been asked for.
    private(set) var filesAsked = 0
    /// Whether the shelf takes its time finding a book's files, and who is
    /// waiting.
    private var holdsFiles = false
    private var waitingForFiles: [CheckedContinuation<Void, Never>] = []

    func add(_ bookID: String, files: WatchBookFiles, details: WatchBookDetails) {
        books[bookID] = files
        titles[bookID] = details
    }

    /// The shelf takes its time: no files until `releaseFiles()`.
    func holdFiles() { holdsFiles = true }
    func releaseFiles() {
        holdsFiles = false
        waitingForFiles.forEach { $0.resume() }
        waitingForFiles = []
    }

    func files(for bookID: String) async -> WatchBookFiles? {
        filesAsked += 1
        if holdsFiles { await withCheckedContinuation { waitingForFiles.append($0) } }
        return books[bookID]
    }
    func details(for bookID: String) async -> WatchBookDetails? { titles[bookID] }
    func currentBookID() async -> String? { current }
    func recordOpened(_ bookID: String, at date: Date) async {
        opened.append(bookID)
        current = bookID
    }
    func recordClosed(_ bookID: String) async { closed.append(bookID) }
    func recordPlace(_ place: WatchShelfPlace, for bookID: String) async {
        places[bookID, default: []].append(place)
    }
    func markFinished(_ bookID: String, at date: Date) async { finished.append(bookID) }
}

actor PlayerLinkStub: WatchLinkPort {
    struct Unreachable: Error {}

    /// What the iPhone answers a hand-off with, or nil for one out of reach.
    var reply: HandoffReply?
    var phone = PositionWrites()
    private(set) var handoffs: [Handoff] = []
    private(set) var queued: [WatchTransfer] = []
    private(set) var listens: [LastListen] = []

    /// Whether the iPhone answers with the empty reply it sends for a
    /// message it could not read.
    private var answersEmptily = false
    /// Whether the iPhone is still making up its mind, and who is waiting.
    private var isHeld = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func answer(_ reply: HandoffReply?) { self.reply = reply }
    func answerEmptily() { answersEmptily = true }
    func phoneWrote(_ timestamp: Double, for bookID: String) { phone.timestamps[bookID] = timestamp }

    /// The iPhone takes its time: no answer until `release()`.
    func hold() { isHeld = true }
    func release() {
        isHeld = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func handOff(_ handoff: Handoff) async throws -> HandoffReply {
        handoffs.append(handoff)
        if isHeld { await withCheckedContinuation { waiting.append($0) } }
        // What a real link does with what comes back: reads it, and throws
        // if it is not an answer.
        if answersEmptily { return try HandoffReply(propertyList: [:]) }
        guard let reply else { throw Unreachable() }
        return reply
    }
    func queue(_ transfer: WatchTransfer) async { queued.append(transfer) }
    func publish(lastListen: LastListen) async { listens.append(lastListen) }
    func phoneWrites() async -> PositionWrites { phone }
}

actor PlayerSettingsStub: WatchSettingsPort {
    var value = WatchSettings()
    private(set) var speeds: [Double] = []

    func use(_ policy: WatchSettings.SpeakerPolicy) {
        value.set(\.speakerPolicy, to: policy, at: Date(), on: .watch)
    }
    func settings() async -> WatchSettings { value }
    func setPlaybackSpeed(_ speed: Double) async {
        speeds.append(speed)
        value.set(\.playbackSpeed, to: speed, at: Date(), on: .watch)
    }
}

actor PlayerSyncStub: WatchSyncPort {
    var value: WatchLibrarySync?
    /// Whose a bookmark made now is. Nil: the Watch cannot say.
    var owner: BookmarkOwner?
    /// How many times the library has been asked for.
    private(set) var asked = 0
    /// Whether the answer takes its time, and who is waiting.
    private var holds = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ value: WatchLibrarySync? = nil) {
        self.value = value
    }

    func signIn(_ value: WatchLibrarySync?) { self.value = value }

    func own(_ owner: BookmarkOwner?) { self.owner = owner }

    func bookmarkOwner() async -> BookmarkOwner? { owner }

    /// No answer until `release()`.
    func hold() { holds = true }
    func release() {
        holds = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func library() async -> WatchLibrarySync? {
        asked += 1
        if holds { await withCheckedContinuation { waiting.append($0) } }
        return value
    }
}

@MainActor
final class PlayerSoundStub: WatchSoundEnvironment {
    /// What the Watch answers the next request for the audio with.
    var answer = SoundActivation(activated: true, route: .headphones(name: "AirPods Pro"))
    /// What it answers the next requests with, in turn, before `answer`.
    var answers: [SoundActivation] = []
    /// What the Watch lists without being asked, where that is not where
    /// its answer would send the sound: headphones listed while another app
    /// holds the audio.
    var listed: SoundRoute?
    var isCharging = false
    var hasPlayedFromSpeaker = false
    var onRouteChange: (@MainActor () -> Void)?
    private(set) var activations = 0
    /// Whether the Watch takes its time answering, and who is waiting.
    private var holdsAnswer = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// No answer until `releaseAnswer()`.
    func holdAnswer() { holdsAnswer = true }
    func releaseAnswer() {
        holdsAnswer = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// Every try's record, in the order the Sound check page was given them.
    private(set) var records: [SoundCheckRecord] = []

    func activate() async -> SoundActivation {
        activations += 1
        let scripted = answers.isEmpty ? nil : answers.removeFirst()
        if holdsAnswer { await withCheckedContinuation { waiting.append($0) } }
        var given = scripted ?? answer
        if given.outputs.isEmpty { given.outputs = Self.outputs(for: given.route) }
        return given
    }

    func currentOutputs() -> [SoundOutput] { Self.outputs(for: listed ?? answer.route) }

    func keep(_ record: SoundCheckRecord) { records.append(record) }

    /// The Watch's outputs changed to this, listed and answered alike.
    func route(_ route: SoundRoute) {
        answer.route = route
        listed = nil
        onRouteChange?()
    }

    /// The Watch's outputs changed to this, and its answer did not.
    func list(_ route: SoundRoute) {
        listed = route
        onRouteChange?()
    }

    /// What a Watch lists for each route, as it names its ports.
    static func outputs(for route: SoundRoute) -> [SoundOutput] {
        switch route {
        case let .headphones(name): [SoundOutput(portType: "BluetoothA2DPOutput", name: name)]
        case .speaker: [SoundOutput(portType: "Speaker", name: "Speaker")]
        case .nowhere: []
        }
    }
}

/// Stand-ins for everything a player is handed, with nobody signed in.
struct PlayerStubs {
    let shelf = PlayerShelfStub()
    let link = PlayerLinkStub()
    let settings = PlayerSettingsStub()
    let sync = PlayerSyncStub()

    var ports: WatchPlayerPorts {
        WatchPlayerPorts(shelf: shelf, link: link, settings: settings, sync: sync)
    }
}

/// A clock a test moves by hand.
@MainActor
final class PlayerTestTime {
    var date: Date

    init(_ date: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.date = date
    }

    func advance(by seconds: TimeInterval) { date.addTimeInterval(seconds) }
    var milliseconds: Double { (date.timeIntervalSince1970 * 1000).rounded() }
}

/// A sleep that ends when a test says so, however long was asked for.
final class PlayerManualSleep: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [(seconds: TimeInterval, wake: CheckedContinuation<Void, Never>)] = []

    func sleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            lock.withLock { waiting.append((seconds, continuation)) }
        }
    }

    /// Ends every sleep of exactly this length that is under way.
    ///
    /// - Returns: how many there were.
    @discardableResult
    func wake(_ seconds: TimeInterval) -> Int {
        let due = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let matching = waiting.filter { $0.seconds == seconds }.map(\.wake)
            waiting.removeAll { $0.seconds == seconds }
            return matching
        }
        due.forEach { $0.resume() }
        return due.count
    }

    /// How many sleeps of this length are under way.
    func count(_ seconds: TimeInterval) -> Int {
        lock.withLock { waiting.filter { $0.seconds == seconds }.count }
    }

    /// Ends every sleep within a thousandth of a second of this length: a
    /// wait worked out from a clock, which comes out a hair either side.
    @discardableResult
    func wake(near seconds: TimeInterval) -> Int {
        let due = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let matching = waiting.filter { Self.isNear($0.seconds, seconds) }.map(\.wake)
            waiting.removeAll { Self.isNear($0.seconds, seconds) }
            return matching
        }
        due.forEach { $0.resume() }
        return due.count
    }

    /// How many sleeps within a thousandth of a second of this length are
    /// under way.
    func count(near seconds: TimeInterval) -> Int {
        lock.withLock { waiting.filter { Self.isNear($0.seconds, seconds) }.count }
    }

    private static func isNear(_ one: TimeInterval, _ other: TimeInterval) -> Bool {
        abs(one - other) < 0.001
    }

    /// Ends every sleep, for a test that is done: a continuation left
    /// waiting is a task that never ends.
    func wakeAll() {
        let due = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { waiting.removeAll() }
            return waiting.map(\.wake)
        }
        due.forEach { $0.resume() }
    }
}

/// Lets the tasks a call started run: the main actor is handed round until
/// `condition` holds, or two seconds have passed.
@MainActor
func playerEventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
