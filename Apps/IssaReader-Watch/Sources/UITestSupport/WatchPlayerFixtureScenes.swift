#if ISSA_UITEST_FIXTURE
import CoreGraphics
import Foundation
import IssaCore
import IssaPlayback
import IssaWatchCore
import SwiftUI
import UIKit

/// The player's screens, each reachable by name on a simulator.
///
/// Two kinds. Most are a screen handed made-up words, the design's own
/// (chapter twelve of The Salt Road, six minutes twenty in), so a picture of
/// it can be laid beside the design's. `player.live` is the real thing: the
/// player over a real read-along bundled with Debug builds, with stand-ins
/// only for what a simulator has none of (a shelf, an iPhone, a library).
@MainActor
enum WatchPlayerFixtureScenes {
    /// Every scene's name, for the test that photographs them all.
    static let names = [
        "player.nowPlaying", "player.nowPlaying.playing", "player.nowPlaying.speakerBar",
        "player.nowPlaying.speakerChip", "player.nowPlaying.disconnected", "player.nowPlaying.pickedUp",
        "player.nowPlaying.playFirst", "player.nowPlaying.playFirst.pickedUp", "player.nowPlaying.volume",
        "player.nowPlaying.dimmed", "player.nowPlaying.dimmed.headphones", "player.nowPlaying.longTitle",
        "player.more", "player.history", "player.history.empty", "player.speed",
        "player.chapters", "player.sleepTimer", "player.sound", "player.speakerQuestion",
        "player.connectHeadphones", "player.connectInControlCentre", "player.noSpeakerWhileCharging",
        "player.soundBusy", "player.bookmark", "player.handoff.waiting", "player.handoff.playing",
        "player.handoff.ready",
        "player.wontPlay", "player.glances", "player.glances.face", "player.live",
    ]

    static func scene(named name: String) -> AnyView? {
        switch name {
        case "player.nowPlaying":
            // The balanced layout as the design draws it, with nothing above
            // the cover.
            nowPlaying { _ in }
        case "player.nowPlaying.playing":
            nowPlaying {
                $0.isPlaying = true
                $0.badge = .headphones(name: "AirPods Pro")
            }
        case "player.nowPlaying.speakerBar":
            nowPlaying {
                $0.isPlaying = true
                $0.badge = .speakerBar
            }
        case "player.nowPlaying.speakerChip":
            nowPlaying {
                $0.isPlaying = true
                $0.badge = .speakerChip
            }
        case "player.nowPlaying.disconnected":
            nowPlaying { $0.disconnected = WatchPlayerText.disconnected("AirPods Pro") }
        case "player.nowPlaying.pickedUp":
            nowPlaying {
                $0.isPlaying = true
                $0.pickedUp = PickedUpNotice(.init(source: .phone, wayBack: 4 * 3600 + 12 * 60))
            }
        case "player.nowPlaying.playFirst":
            nowPlaying { $0.arrangement = .playFirst }
        case "player.nowPlaying.playFirst.pickedUp":
            nowPlaying {
                $0.arrangement = .playFirst
                $0.pickedUp = PickedUpNotice(.init(source: .anotherDevice, wayBack: 4 * 3600 + 12 * 60))
            }
        case "player.nowPlaying.volume":
            nowPlaying {
                $0.isPlaying = true
                $0.badge = .headphones(name: "AirPods Pro")
                $0.volume = 0.6
            }
        case "player.nowPlaying.dimmed":
            nowPlaying {
                $0.isPlaying = true
                $0.isDimmed = true
            }
        case "player.nowPlaying.dimmed.headphones":
            // "player.nowPlaying.playing" with the wrist down: the same
            // page, to be laid over it.
            nowPlaying {
                $0.isPlaying = true
                $0.badge = .headphones(name: "AirPods Pro")
                $0.isDimmed = true
            }
        case "player.nowPlaying.longTitle":
            nowPlaying {
                $0.isPlaying = true
                $0.badge = .speakerChip
                $0.chapterTitle = "In Which the Ferry Leans into the Current at Dusk"
                $0.bookTitle = "The Patient Record of the Days"
            }
        case "player.more":
            titled(WatchPlayerText.moreTitle) {
                MorePage(content: MorePresentation(
                    speed: 1, chapterIndex: 11, chapterCount: 38, sleepTimer: .off, sleepRemaining: nil,
                    route: .headphones(name: "AirPods Pro")), actions: MoreActions(history: {}))
            }
        case "player.history":
            stack { HistoryList(moments: moments) { _ in } }
        case "player.history.empty":
            stack { HistoryList(moments: []) { _ in } }
        case "player.speed":
            stack { SpeedList(current: 1) { _ in } }
        case "player.chapters":
            stack {
                ChapterList(
                    chapters: (0 ..< 38).map { ChapterChoice(id: $0, title: chapterTitles[$0 % chapterTitles.count]) },
                    current: 11) { _ in }
            }
        case "player.sleepTimer":
            stack { SleepTimerList(current: .duration(15 * 60)) { _ in } }
        case "player.sound":
            stack {
                SoundListView(rows: SoundList.rows(route: .speaker, hasPlayedFromSpeaker: true)) {}
            }
        case "player.speakerQuestion":
            prompt(.speakerQuestion)
        case "player.connectHeadphones":
            prompt(.connectHeadphones)
        case "player.connectInControlCentre":
            prompt(.connectInControlCentre)
        case "player.noSpeakerWhileCharging":
            prompt(.noSpeakerWhileCharging)
        case "player.soundBusy":
            prompt(.busy)
        case "player.bookmark":
            titled(WatchPlayerText.bookmarkTitle) {
                BookmarkAddedView(bookTime: 5 * 3600 + 2 * 60, chapterNumber: 15)
            }
        case "player.handoff.playing":
            AnyView(HandoffNowPlayingScene(outcome: .playing))
        case "player.handoff.waiting":
            titled("The Salt Road") { HandoffWaitingView() }
        case "player.handoff.ready":
            AnyView(HandoffNowPlayingScene(outcome: .ready))
        case "player.wontPlay":
            titled(WatchPlayerText.nowPlayingTitle) { WontPlayView() }
        case "player.glances":
            stack { GlanceGallery(part: .cards) }
        case "player.glances.face":
            stack { GlanceGallery(part: .face) }
        case "player.live":
            AnyView(LivePlayerScene())
        default:
            nil
        }
    }

    // MARK: - Made-up words

    /// The design's own example, to be changed a field at a time.
    struct Canned {
        var chapterTitle = "The Ferry at Dusk"
        var bookTitle = "The Salt Road"
        var isPlaying = false
        var arrangement = NowPlayingArrangement.controls
        var badge: SoundBadge?
        var disconnected: String?
        var pickedUp: PickedUpNotice?
        var volume: Double?
        var isDimmed = false
    }

    static let chapterTitles = [
        "The Ferry at Dusk", "A Bell Begins to Count", "The Far Shore", "Salt", "What the Rope Sang",
    ]

    /// The evening of the iPhone's Sync history design, as the wrist lists it.
    private static var moments: [HistoryMoment] {
        func line(
            _ id: Int64, _ hour: Int, _ minute: Int, _ kind: HistoryEvent.Kind, _ chapter: String, _ clock: Double,
            seconds: Double? = nil,
        ) -> HistoryMoment {
            let parts = DateComponents(year: 2026, month: 12, day: 28, hour: hour, minute: minute)
            let at = Calendar(identifier: .gregorian).date(from: parts)?.timeIntervalSince1970 ?? 0
            return HistoryMoment(event: HistoryEvent(
                bookUUID: "salt-road", at: at * 1000, kind: kind,
                place: HistoryPlace(
                    locator: ReadiumLocator(href: "OEBPS/ch01.xhtml", type: "application/xhtml+xml", locations: .init()),
                    chapter: chapter, clock: clock),
                mode: .listening, seconds: seconds, id: id))
        }
        return [
            line(6, 23, 27, .sleepEnded, "Chapter 13", 372),
            line(5, 23, 12, .tick, "Chapter 12", 252),
            line(4, 22, 57, .sleepSet, "Chapter 11", 252, seconds: 1_800),
            line(3, 22, 54, .beforeSkip, "In Which the Ferry Leans into the Current at Dusk", 117, seconds: -45),
            line(2, 22, 49, .paused, "Chapter 10", 777),
            line(1, 22, 41, .started, "Chapter 10", 297),
        ]
    }

    private static func nowPlaying(_ change: (inout Canned) -> Void) -> AnyView {
        var canned = Canned()
        change(&canned)
        // Chapter 12 of 38, 6:20 into a chapter of 18:40, 4h 12m left.
        let state = NowPlayingPresentation.State(
            bookTitle: canned.bookTitle, chapterIndex: 11, chapterCount: 38,
            chapterTitle: canned.chapterTitle,
            bookTime: 5 * 3600 + 2 * 60, totalDuration: 9 * 3600 + 14 * 60 + 30,
            chapterStart: 5 * 3600 + 2 * 60 - 380, chapterDuration: 1_120,
            isPlaying: canned.isPlaying)
        return titled(WatchPlayerText.nowPlayingTitle, isDimmed: canned.isDimmed) {
            NowPlayingPage(
                content: NowPlayingPresentation(state, isDimmed: canned.isDimmed),
                cover: PlayerFixtureCover.image, arrangement: canned.arrangement, badge: canned.badge,
                disconnected: canned.disconnected, pickedUp: canned.pickedUp, volume: canned.volume)
                .environment(\.isLuminanceReduced, canned.isDimmed)
        }
    }

    private static func prompt(_ prompt: SoundPrompt) -> AnyView {
        titled(SoundPromptView.title(for: prompt)) { SoundPromptView(prompt: prompt) }
    }

    /// A screen with a title of its own, in a stack of its own.
    private static func titled(
        _ title: String, isDimmed: Bool = false, @ViewBuilder _ content: () -> some View,
    ) -> AnyView {
        let content = content()
        return AnyView(NavigationStack {
            content
                .background(WatchColors.screen.color.ignoresSafeArea())
                .playerTitle(title, isDimmed: isDimmed)
        })
    }

    /// A screen that titles itself.
    private static func stack(@ViewBuilder _ content: () -> some View) -> AnyView {
        let content = content()
        return AnyView(NavigationStack { content })
    }
}

/// A cover drawn in code: the sketches' own placeholder, a gradient.
@MainActor
enum PlayerFixtureCover {
    static let cgImage: CGImage? = {
        let side = 320
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(
                  colorsSpace: space,
                  colors: [
                      CGColor(red: 0x3E / 255, green: 0x7C / 255, blue: 0x87 / 255, alpha: 1),
                      CGColor(red: 0x17 / 255, green: 0x3F / 255, blue: 0x4A / 255, alpha: 1),
                  ] as CFArray,
                  locations: [0, 1])
        else { return nil }
        context.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: side), end: CGPoint(x: side, y: 0), options: [])
        return context.makeImage()
    }()

    static var image: Image? {
        cgImage.map { Image(decorative: $0, scale: 2) }
    }

    static var data: Data? {
        cgImage.flatMap { UIImage(cgImage: $0).pngData() }
    }
}

/// The four complications and the Smart Stack card, side by side: a watch
/// face cannot be asked for a picture of one. In two parts, each a screen.
struct GlanceGallery: View {
    enum Part {
        /// The Smart Stack card and the rectangle, with a book and without.
        case cards
        /// The small ones a watch face has room for.
        case face
    }

    let part: Part

    private let content = WatchGlanceContent(
        bookID: "fixture-book", title: "The Salt Road", progress: 0.43,
        remaining: 4 * 3600 + 12 * 60, hasCover: true)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                switch part {
                case .cards:
                    framed("Smart Stack", .smartStack, height: 60)
                    framed("Rectangular", .rectangular, height: 54)
                    framed("Smart Stack, no book", .smartStack, height: 60, hasBook: false)
                case .face:
                    HStack(alignment: .top, spacing: 14) {
                        framed("Circular", .circular, width: 50, height: 50, isCard: false)
                        corner
                    }
                    framed("Inline", .inline, height: 22, isCard: false)
                    framed("Circular, no book", .circular, width: 50, height: 50, isCard: false, hasBook: false)
                }
            }
            .padding(.horizontal, WatchMetrics.edgePadding - 4)
        }
        .background(WatchColors.screen.color)
        .playerTitle("Glances")
    }

    /// The corner complication, with the gauge the system bends round the
    /// corner of the screen drawn here as a quarter of a ring: outside a
    /// watch face there is no corner for it to follow.
    private var corner: some View {
        VStack(alignment: .leading, spacing: 2) {
            label("Corner")
            ZStack {
                Circle()
                    .trim(from: 0.5, to: 0.75)
                    .stroke(WatchColors.progressTrack.color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                Circle()
                    .trim(from: 0.5, to: 0.5 + 0.25 * content.progress)
                    .stroke(WatchColors.accent.color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                WatchGlanceView(place: .corner, content: content, cover: nil)
                    .offset(x: -8, y: -8)
            }
            .frame(width: 64, height: 64)
            .offset(x: 12, y: 12)
            .frame(width: 50, height: 50, alignment: .topLeading)
            .accessibilityIdentifier("glance.Corner")
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(WatchColors.secondaryText.color)
    }

    private func framed(
        _ name: String, _ place: WatchGlancePlace, width: CGFloat? = nil, height: CGFloat,
        isCard: Bool = true, hasBook: Bool = true,
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            label(name)
            WatchGlanceView(
                place: place, content: hasBook ? content : nil, cover: PlayerFixtureCover.image)
                .padding(isCard ? 7 : 0)
                .frame(width: width, height: height)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
                .background(
                    isCard ? WatchColors.card.color : .clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("glance.\(name)")
        }
    }
}

// MARK: - The real player, over stand-ins

/// A shelf with one book on it: the read-along bundled with Debug builds.
actor PlayerFixtureShelf: WatchShelfPort {
    static let bookID = "8f0f6e0a-41c7-4d7c-9d55-0a3c5f6f1b11"

    private let files: WatchBookFiles?
    private let details: WatchBookDetails
    private(set) var finished = false
    private(set) var lastPlace: WatchShelfPlace?

    init(scratch: URL, cover: Data?) {
        files = Bundle.main.url(forResource: "readalong-v3", withExtension: "epub").map {
            WatchBookFiles(archive: $0, audioDirectory: scratch.appending(path: "audio"))
        }
        details = WatchBookDetails(
            title: "The Patient Record of the Days", author: "A. Fixture", cover: cover)
    }

    func files(for bookID: String) async -> WatchBookFiles? { bookID == Self.bookID ? files : nil }
    func details(for bookID: String) async -> WatchBookDetails? { bookID == Self.bookID ? details : nil }
    func currentBookID() async -> String? { Self.bookID }
    func recordOpened(_ bookID: String, at date: Date) async {}
    func recordClosed(_ bookID: String) async {}
    func recordPlace(_ place: WatchShelfPlace, for bookID: String) async { lastPlace = place }
    func markFinished(_ bookID: String, at date: Date) async { finished = true }
}

/// An iPhone that answers a hand-off as the launch said it should.
actor PlayerFixtureLink: WatchLinkPort {
    struct OutOfReach: Error {}

    private let reply: HandoffReply?
    private(set) var queued: [WatchTransfer] = []

    init(reply: HandoffReply?) {
        self.reply = reply
    }

    func handOff(_ handoff: Handoff) async throws -> HandoffReply {
        guard let reply else { throw OutOfReach() }
        // An iPhone answers once it has tried to play, not at once.
        try? await Task.sleep(for: .seconds(4))
        return reply
    }
    func queue(_ transfer: WatchTransfer) async { queued.append(transfer) }
    func publish(lastListen: LastListen) async {}
    func phoneWrites() async -> PositionWrites { PositionWrites() }
}

actor PlayerFixtureSettings: WatchSettingsPort {
    private var value = WatchSettings()

    init(speaker: WatchSettings.SpeakerPolicy) {
        value.set(\.speakerPolicy, to: speaker, at: Date(), on: .watch)
    }

    func settings() async -> WatchSettings { value }
    func setPlaybackSpeed(_ speed: Double) async {
        value.set(\.playbackSpeed, to: speed, at: Date(), on: .watch)
    }
}

/// Nobody signed in: the place is kept on the Watch alone.
struct PlayerFixtureSync: WatchSyncPort {
    func library() async -> WatchLibrarySync? { nil }
}

/// The Watch's audio, really asked for, with the output the launch named.
///
/// The asking is real, because a book cannot be started without it and the
/// simulator can be asked. Where the sound then goes is said by the launch:
/// a simulator has one output, and a test needs to choose between three.
@MainActor
final class PlayerFixtureSound: WatchSoundEnvironment {
    var onRouteChange: (@MainActor () -> Void)?
    var isCharging = false
    var hasPlayedFromSpeaker = false
    private let route: SoundRoute

    init(route: SoundRoute) {
        self.route = route
    }

    func activate() async -> SoundActivation {
        let answer = await AudioPlayer.activateLongFormSession()
        return SoundActivation(answer, outputs: answer.activated ? currentOutputs() : [])
    }

    /// The launch's output, named as a Watch names it.
    func currentOutputs() -> [SoundOutput] {
        switch route {
        case let .headphones(name): [SoundOutput(portType: "BluetoothA2DPOutput", name: name)]
        case .speaker: [SoundOutput(portType: "Speaker", name: "Speaker")]
        case .nowhere: []
        }
    }

    /// Nothing is kept: the Sound check page's scenes bring their own record.
    func keep(_ record: SoundCheckRecord) {}
}

/// The player over the bundled read-along, with what a test reads off it.
///
/// - `-IssaUITestSound headphones|speaker` names the output (headphones by
///   default); `-IssaUITestSpeaker ask|always|never` the setting.
/// - `-IssaUITestPaused` opens it as a complication would: not playing.
/// - `-IssaUITestPhone playing|ready` is the iPhone's answer to a hand-off;
///   with neither, the iPhone is out of reach.
struct LivePlayerScene: View {
    @State private var model: WatchPlayerModel?
    @State private var shelf: PlayerFixtureShelf?
    @State private var probe = LivePlayerProbe()

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    WatchPlayerView(
                        model: model,
                        autoplay: !ProcessInfo.processInfo.arguments.contains("-IssaUITestPaused"))
                } else {
                    ProgressView()
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            // Read by the test; a pixel that draws nothing.
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("probe.player")
                .accessibilityLabel("player probe")
                .accessibilityValue(probe.reading)
                .allowsHitTesting(false)
        }
        .task { await start() }
    }

    private func start() async {
        guard model == nil else { return }
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-watch-fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        let shelf = PlayerFixtureShelf(scratch: scratch, cover: PlayerFixtureCover.data)
        let route: SoundRoute = WatchUITestFixture.value(after: "-IssaUITestSound") == "speaker"
            ? .speaker : .headphones(name: "AirPods Pro")
        let policy: WatchSettings.SpeakerPolicy = switch WatchUITestFixture.value(after: "-IssaUITestSpeaker") ?? "" {
        case "always": .alwaysAllow
        case "never": .never
        default: .askEachSession
        }
        let reply: HandoffReply? = switch WatchUITestFixture.value(after: "-IssaUITestPhone") ?? "" {
        case "playing": .playing
        case "ready": .ready
        default: nil
        }
        let ports = WatchPlayerPorts(
            shelf: shelf, link: PlayerFixtureLink(reply: reply),
            settings: PlayerFixtureSettings(speaker: policy), sync: PlayerFixtureSync())
        let session = WatchListeningSession(bookID: PlayerFixtureShelf.bookID, dependencies: .init(
            ports: ports, sound: PlayerFixtureSound(route: route),
            places: WatchPlaceStore(directory: scratch.appending(path: "places"))))
        // The complications' record is kept out of the simulator's own group.
        let memory = PlayerFixtureSnapshotMemory()
        let model = WatchPlayerModel(
            bookID: PlayerFixtureShelf.bookID, session: session, ports: ports,
            snapshots: WatchSnapshotWriter(storage: memory.storage), reloadGlances: {})
        model.onFinished = { [probe] in probe.finishedTold = true }
        self.shelf = shelf
        self.model = model
        probe.follow(session, shelf: shelf)
    }
}

/// What the test reads off the live player: which chunk is open, which are
/// unpacked, every chunk that has been open and every window there has
/// been, in order.
@MainActor
@Observable
final class LivePlayerProbe {
    private(set) var reading = "starting"
    var finishedTold = false

    @ObservationIgnored private var tracks: [Int] = []
    @ObservationIgnored private var windows: [String] = []

    func follow(_ session: WatchListeningSession, shelf: PlayerFixtureShelf) {
        Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.read(session, shelf: shelf)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func read(_ session: WatchListeningSession, shelf: PlayerFixtureShelf) async {
        let chunks = await session.unpackedChunks().sorted().map(String.init).joined(separator: ",")
        if let track = session.coordinator?.trackIndex, tracks.last != track { tracks.append(track) }
        if !chunks.isEmpty, windows.last != chunks { windows.append(chunks) }
        let shelved = await shelf.finished
        let saved = await shelf.lastPlace != nil
        reading = [
            "phase=\(session.phase)",
            "playing=\(session.isPlaying ? 1 : 0)",
            "tracks=\(tracks.map(String.init).joined(separator: ","))",
            "windows=\(windows.joined(separator: "|"))",
            "finished=\(session.isFinished ? 1 : 0)",
            "shelfFinished=\(shelved ? 1 : 0)",
            "told=\(finishedTold ? 1 : 0)",
            "saved=\(saved ? 1 : 0)",
        ].joined(separator: ";")
    }
}

/// The complications' record, in memory.
final class PlayerFixtureSnapshotMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: CurrentBookSnapshot?

    var storage: WatchSnapshotWriter.Storage {
        .init(
            read: { self.lock.withLock { self.snapshot } },
            write: { value in self.lock.withLock { self.snapshot = value } },
            writeCover: { _ in },
            clear: { self.lock.withLock { self.snapshot = nil } })
    }
}
#endif
