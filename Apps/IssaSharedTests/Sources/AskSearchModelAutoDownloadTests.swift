#if !os(tvOS)
import Foundation
import IssaAsk
import Synchronization
import Testing

@testable import IssaReader_iOS

/// The search model comes with a method that sends questions (1.12.1).
///
/// Every test drives the coordinator the way the app does: by writing the
/// reader's settings and registering keys, never through a view. The
/// coordinator's own observation of them is what applies the rule, so a test
/// that passes here passes because that observation called it.
@Suite("The search model downloads by itself")
@MainActor
struct AskSearchModelAutoDownloadTests {
    /// The model's files, with no network: each download waits for the test
    /// to say how it ends.
    final class ScriptedFiles: SearchModelFiles {
        enum Verdict: Sendable {
            case finish
            /// The connection is lost.
            case fail
            /// A failure of the model's own, which no network causes.
            case refuse(CoreMLEmbeddingModel.ModelError)
        }

        private struct State {
            var installed: Bool
            var verdict: Verdict?
            var downloads: [EmbeddingDownloadNetworks] = []
            var running = 0
            var removals: [Int] = []
        }

        private let state: Mutex<State>

        init(installed: Bool = false) {
            state = Mutex(State(installed: installed))
        }

        /// Every download begun, by the networks it was allowed.
        var downloads: [EmbeddingDownloadNetworks] { state.withLock { $0.downloads } }
        var running: Int { state.withLock { $0.running } }
        /// Every `removeModel`, by how many downloads were running when it came.
        var removals: [Int] { state.withLock { $0.removals } }

        func end(_ verdict: Verdict) { state.withLock { $0.verdict = verdict } }

        func isInstalledOnDisk() -> Bool { state.withLock { $0.installed } }

        func downloadModel(networks: EmbeddingDownloadNetworks, progress _: (@Sendable (Double) -> Void)?) async throws {
            state.withLock {
                $0.downloads.append(networks)
                $0.verdict = nil
                $0.running += 1
            }
            defer { state.withLock { $0.running -= 1 } }
            while true {
                try Task.checkCancellation()
                switch state.withLock({ $0.verdict }) {
                case .finish?:
                    state.withLock { $0.installed = true }
                    return
                case .fail?:
                    throw URLError(.networkConnectionLost)
                case let .refuse(error)?:
                    throw error
                case nil:
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        func removeModel() async {
            state.withLock {
                $0.removals.append($0.running)
                $0.installed = false
            }
        }

        func bytesOnDisk() -> Int64 { isInstalledOnDisk() ? 1_000 : 0 }
    }

    /// A coordinator, the settings it watches, and everything a test drives.
    @MainActor
    final class Rig {
        let coordinator: AskCoordinator
        let settings: PlaybackSettings
        let files: ScriptedFiles
        let network: FixedAskNetwork
        /// The defaults suite the settings are saved in.
        let suite: String
        private let directory: URL

        /// - Parameter savedIn: the suite of an earlier rig, for the same
        ///   reader's next launch; a new one when nil.
        init(
            network: SearchModelAutoDownload.Network = .unmetered, hardware: Bool = true,
            installed: Bool = false, savedIn earlier: String? = nil,
            configure: (PlaybackSettings, AIKeys) -> Void = { _, _ in },
        ) throws {
            directory = URL.temporaryDirectory.appending(path: "issa-ask-auto-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let (defaults, suite) = earlier.map { (UserDefaults(suiteName: $0)!, $0) } ?? SharedFixtures.scratchDefaults()
            self.suite = suite
            settings = PlaybackSettings(suiteName: suite, centre: NotificationCenter())
            settings.askEnabled = true
            files = ScriptedFiles(installed: installed)
            self.network = FixedAskNetwork(network)
            let keys = AIKeys(keychain: AskProviderTests.MemoryKeychain(), defaults: defaults)
            coordinator = AskCoordinator(
                store: AskIndexStore(directory: directory),
                model: ScriptedAnswerModel(),
                notifier: nil,
                defaults: defaults,
                keys: keys,
                embeddingHardwareSupported: hardware,
                searchModelFiles: files,
                network: self.network,
                downloadWake: { _ in },
                centre: NotificationCenter(),
            )
            // The test's own windows are not the reader's: leaving is leaving.
            coordinator.isAnyWindowInFront = { false }
            // What the reader had before this launch: the baseline.
            configure(settings, keys)
        }

        /// As the app starts: the coordinator is handed the settings, and the
        /// app's window comes to the front.
        func launch() {
            coordinator.observe(settings: settings)
            coordinator.appDidBecomeActive()
        }

        func register(_ kind: ProviderKind, key: String = "a-key") {
            coordinator.keys.register(kind, key: key, model: ProviderModel(id: "m", displayName: "M", contextSize: 100_000))
            AskDefaults.providerConnected(kind, makeDefault: false, settings: settings)
        }

        var isDownloading: Bool {
            if case .downloading = coordinator.embeddingModelState { true } else { false }
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    /// Waits for `condition`, for up to two seconds.
    private static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// Lets the coordinator's observation run, then says whether anything
    /// started: long enough that a download that was going to start has.
    private static func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(100))
    }

    @Test("Apple's servers switched on over Wi-Fi start the download at once, with no question and no hold")
    func gainOnWiFiStarts() async throws {
        let rig = try Rig(network: .unmetered)
        defer { rig.cleanUp() }
        rig.launch()
        await Self.settle()
        #expect(!rig.isDownloading, "nothing was switched on")

        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.isDownloading })
        #expect(!rig.coordinator.asksToDownloadSearchModel, "the reader was asked on Wi-Fi")
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)
        #expect(!rig.coordinator.holdsAwakeForDownload, "a download the app started holds the screen awake")
        #expect(await Self.eventually { rig.files.running == 1 })
        #expect(rig.files.downloads == [.unmeteredOnly], "an automatic download may move onto cellular")

        rig.files.end(.finish)
        #expect(await Self.eventually { rig.coordinator.embeddingModelState == .ready })
        #expect(rig.coordinator.searchModelStatus == .ready)
        #expect(rig.coordinator.searchModelBytesOnDisk == 1_000, "Downloads & storage would not count the model")
    }

    @Test("over cellular the reader is asked, and Wait for Wi-Fi checks again before it starts")
    func gainOnCellularAsks() async throws {
        let rig = try Rig(network: .metered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.register(.anthropic)
        #expect(await Self.eventually { rig.coordinator.asksToDownloadSearchModel })
        #expect(!rig.isDownloading, "it started on cellular without asking")

        rig.coordinator.answerSearchModelPrompt(downloadNow: false)
        #expect(!rig.coordinator.asksToDownloadSearchModel)
        #expect(rig.settings.askSearchModelWaiting)
        #expect(rig.coordinator.searchModelStatus == .waiting)

        // Another account on cellular: the reader has answered once.
        rig.register(.openAI)
        await Self.settle()
        #expect(!rig.coordinator.asksToDownloadSearchModel, "asked a second time")
        #expect(!rig.isDownloading)

        // Back in front, still on cellular: still waiting.
        rig.coordinator.appDidEnterBackground()
        rig.coordinator.appDidBecomeActive()
        #expect(!rig.isDownloading)

        // On Wi-Fi, in front: checked again, and it starts.
        rig.network.current = .unmetered
        #expect(await Self.eventually { rig.isDownloading })
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)
        #expect(await Self.eventually { rig.files.downloads == [.unmeteredOnly] })
        rig.files.end(.finish)
        #expect(await Self.eventually { rig.coordinator.embeddingModelState == .ready })
        #expect(!rig.settings.askSearchModelWaiting, "the wait outlived the download")
    }

    @Test("a wait whose reason has gone does not start when Wi-Fi comes")
    func waitRecheckedBeforeStarting() async throws {
        let rig = try Rig(network: .metered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.coordinator.asksToDownloadSearchModel })
        rig.coordinator.answerSearchModelPrompt(downloadNow: false)

        // The reader turns Apple's servers off again before reaching Wi-Fi.
        rig.settings.askAppleServersOn = false
        await Self.settle()
        rig.network.current = .unmetered
        await Self.settle()
        #expect(!rig.isDownloading, "it downloaded for a method that is off")
        #expect(!rig.settings.askSearchModelWaiting, "the wait was kept with nothing to wait for")
    }

    @Test("Download Now on cellular downloads over any network, as the reader's own download")
    func downloadNowIsTheReadersWord() async throws {
        let rig = try Rig(network: .metered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.coordinator.asksToDownloadSearchModel })
        rig.coordinator.answerSearchModelPrompt(downloadNow: true)
        #expect(rig.isDownloading)
        #expect(rig.coordinator.embeddingDownloadMode == .confirmed)
        #expect(rig.coordinator.holdsAwakeForDownload, "the reader's own download lets the phone lock")
        #expect(await Self.eventually { rig.files.downloads == [.any] }, "Low Data Mode still refused it")
        rig.files.end(.finish)
        #expect(await Self.eventually { rig.coordinator.embeddingModelState == .ready })
    }

    @Test("replacing an account's key starts nothing")
    func replacingAKeyStartsNothing() async throws {
        let rig = try Rig(network: .unmetered) { _, keys in
            keys.register(.openAI, key: "old", model: ProviderModel(id: "m", displayName: "M", contextSize: 100_000))
        }
        defer { rig.cleanUp() }
        rig.launch()
        await Self.settle()
        #expect(!rig.isDownloading, "an account the reader already had started it at launch")

        // A new key for the same account, then a sign-in in its place.
        rig.coordinator.keys.register(.openAI, key: "new", model: ProviderModel(id: "m2", displayName: "M2", contextSize: 100_000))
        await Self.settle()
        #expect(!rig.isDownloading, "a replaced key started it")
        #expect(rig.files.downloads.isEmpty)
    }

    @Test("the first reading at launch starts nothing, whatever is on")
    func launchStartsNothing() async throws {
        let rig = try Rig(network: .unmetered) { settings, keys in
            settings.askAppleServersOn = true
            keys.register(.anthropic, key: "k", model: ProviderModel(id: "m", displayName: "M", contextSize: 100_000))
        }
        defer { rig.cleanUp() }
        rig.launch()
        await Self.settle()
        #expect(!rig.isDownloading)
        #expect(!rig.coordinator.asksToDownloadSearchModel)
        #expect(rig.files.downloads.isEmpty)
    }

    @Test("Ask switched on with an account already on starts it")
    func askSwitchedOnStarts() async throws {
        let rig = try Rig(network: .unmetered) { settings, keys in
            settings.askEnabled = false
            keys.register(.anthropic, key: "k", model: ProviderModel(id: "m", displayName: "M", contextSize: 100_000))
        }
        defer { rig.cleanUp() }
        rig.launch()
        await Self.settle()
        #expect(!rig.isDownloading)

        rig.settings.askEnabled = true
        #expect(await Self.eventually { rig.isDownloading })
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)
    }

    @Test("an account switched back on is a method gained")
    func accountSwitchedOnStarts() async throws {
        let rig = try Rig(network: .unmetered) { settings, keys in
            keys.register(.openAICompatible, key: "k", model: ProviderModel(id: "m", displayName: "M", contextSize: 100_000))
            settings.askProvidersOff = ["openai-compatible"]
        }
        defer { rig.cleanUp() }
        rig.launch()
        await Self.settle()
        #expect(!rig.isDownloading)

        AskDefaults.setProvider(.openAICompatible, on: true, settings: rig.settings)
        #expect(await Self.eventually { rig.isDownloading })
    }

    @Test("removing the model is remembered: nothing starts it again until Download")
    func removeIsRemembered() async throws {
        let rig = try Rig(network: .unmetered, installed: true)
        defer { rig.cleanUp() }
        rig.launch()
        rig.coordinator.removeEmbeddingModel()
        #expect(rig.settings.askSearchModelDeclined)
        #expect(await Self.eventually { rig.coordinator.searchModelBytesOnDisk == 0 })

        rig.settings.askAppleServersOn = true
        rig.register(.anthropic)
        await Self.settle()
        #expect(!rig.isDownloading, "a removed model came back by itself")
        #expect(!rig.coordinator.asksToDownloadSearchModel)

        // Download is the reader's word, and undoes the no.
        rig.coordinator.downloadEmbeddingModel()
        #expect(!rig.settings.askSearchModelDeclined)
        #expect(rig.isDownloading)
        #expect(rig.coordinator.embeddingDownloadMode == .manual)
        #expect(await Self.eventually { rig.files.downloads == [.notConstrained] })
    }

    @Test("cancelling the download is remembered as removing is")
    func cancelIsRemembered() async throws {
        let rig = try Rig(network: .unmetered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.files.running == 1 })
        rig.coordinator.cancelEmbeddingModelDownload()
        #expect(rig.settings.askSearchModelDeclined)
        #expect(rig.coordinator.embeddingModelState == .notInstalled)
        #expect(await Self.eventually { rig.files.running == 0 })

        // Off and on again, and another account: still no.
        rig.settings.askAppleServersOn = false
        await Self.settle()
        rig.settings.askAppleServersOn = true
        rig.register(.openAI)
        await Self.settle()
        #expect(!rig.isDownloading, "a cancelled download started again by itself")
        #expect(rig.files.downloads.count == 1)
    }

    @Test("a download the app started stops quietly, waits, and carries on next time in front on Wi-Fi")
    func automaticFailureIsQuiet() async throws {
        let rig = try Rig(network: .unmetered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.files.running == 1 })
        rig.files.end(.fail)
        #expect(await Self.eventually { !rig.isDownloading })
        #expect(rig.coordinator.embeddingModelState == .notInstalled, "an automatic failure said Couldn’t download")
        #expect(rig.settings.askSearchModelWaiting)
        #expect(rig.coordinator.searchModelStatus == .waiting)
        #expect(!rig.coordinator.holdsAwakeForDownload)

        rig.coordinator.appDidEnterBackground()
        rig.coordinator.appDidBecomeActive()
        #expect(await Self.eventually { rig.files.downloads.count == 2 })
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)
    }

    @Test("a download the reader started still says it failed")
    func manualFailureIsShown() async throws {
        let rig = try Rig(network: .unmetered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.coordinator.downloadEmbeddingModel()
        #expect(await Self.eventually { rig.files.running == 1 })
        rig.files.end(.fail)
        #expect(await Self.eventually {
            if case .failed = rig.coordinator.embeddingModelState { true } else { false }
        })
        #expect(!rig.settings.askSearchModelWaiting)
    }

    @Test("hardware the model is not used on starts nothing, and says nothing of it")
    func unsupportedHardwareStartsNothing() async throws {
        let rig = try Rig(network: .unmetered, hardware: false)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        rig.register(.anthropic)
        await Self.settle()
        #expect(!rig.isDownloading)
        #expect(!rig.coordinator.asksToDownloadSearchModel)
        #expect(!rig.coordinator.searchModelDownloadsByItself, "the consent would promise a download that never comes")
    }

    @Test("with no network the gain waits for one, without a question")
    func offlineWaits() async throws {
        let rig = try Rig(network: .offline)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.settings.askSearchModelWaiting })
        #expect(!rig.coordinator.asksToDownloadSearchModel)
        rig.network.current = .unmetered
        #expect(await Self.eventually { rig.isDownloading })
    }

    @Test("the add-account screens say it downloads only where connecting would download it")
    func autoNoteOnlyWhereTrue() async throws {
        let rig = try Rig(network: .unmetered) { _, keys in
            keys.register(.openAI, key: "k", model: ProviderModel(id: "m", displayName: "M", contextSize: 100_000))
        }
        defer { rig.cleanUp() }
        rig.launch()
        #expect(rig.coordinator.searchModelDownloadsByItself)
        #expect(rig.coordinator.connectingDownloadsSearchModel(.anthropic))
        #expect(!rig.coordinator.connectingDownloadsSearchModel(.openAI), "a key replaced would not download it")
        rig.settings.askSearchModelDeclined = true
        #expect(!rig.coordinator.connectingDownloadsSearchModel(.anthropic))
    }

    // MARK: - Review fixes (1.12.1)

    @Test("a download the lock stopped, reported only once the app is back, starts again at once, and only once")
    func lockedStopRetriesOnce() async throws {
        let rig = try Rig(network: .unmetered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.files.running == 1 })

        // The phone locks with it running and is unlocked again: the app is
        // in front before the transfer says it stopped.
        rig.coordinator.appDidEnterBackground()
        rig.coordinator.appDidBecomeActive()
        #expect(rig.isDownloading)
        rig.files.end(.fail)
        #expect(await Self.eventually { rig.files.downloads.count == 2 }, "it waited for Wi-Fi on Wi-Fi")
        #expect(rig.isDownloading)
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)

        // One trip away, one retry: a stop with no trip away waits.
        #expect(await Self.eventually { rig.files.running == 1 })
        rig.files.end(.fail)
        #expect(await Self.eventually { !rig.isDownloading })
        await Self.settle()
        #expect(rig.files.downloads.count == 2, "it went round again with no trip away")
        #expect(rig.settings.askSearchModelWaiting)
    }

    @Test("a download the app started carries on at the next launch if iOS ended the app part-way")
    func endedMidDownloadCarriesOn() async throws {
        let first = try Rig(network: .unmetered)
        defer { first.cleanUp() }
        first.launch()
        first.settings.askAppleServersOn = true
        #expect(await Self.eventually { first.files.running == 1 })
        // Saved as a wait while it runs, and still shown as a download.
        #expect(first.settings.askSearchModelWaiting)
        #expect(first.coordinator.embeddingModelState == .downloading(progress: 0))
        #expect(first.coordinator.searchModelStatus == .downloading(progress: 0), "it says Waiting while it downloads")

        // Ended part-way: of that run, only its saved settings are left.
        let next = try Rig(network: .unmetered, savedIn: first.suite)
        defer { next.cleanUp() }
        next.launch()
        #expect(await Self.eventually { next.isDownloading }, "the model never came")
        #expect(next.coordinator.embeddingDownloadMode == .automatic)
        #expect(await Self.eventually { next.files.downloads == [.unmeteredOnly] })
        next.files.end(.finish)
        #expect(await Self.eventually { next.coordinator.embeddingModelState == .ready })
        #expect(!next.settings.askSearchModelWaiting)

        // The first run's scripted transfer is let go, so nothing outlives the test.
        first.files.end(.fail)
        #expect(await Self.eventually { first.files.running == 0 })
        await Self.settle()
    }

    @Test("a download the app started stops when the network turns metered, waits without a no, and goes on over Wi-Fi")
    func meteredNetworkStopsAutomatic() async throws {
        let rig = try Rig(network: .unmetered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.files.running == 1 })

        rig.network.current = .metered
        #expect(!rig.isDownloading, "the store's pack would have gone on over cellular")
        #expect(await Self.eventually { rig.files.running == 0 })
        #expect(rig.settings.askSearchModelWaiting)
        #expect(!rig.settings.askSearchModelDeclined, "the app's own stop was taken for the reader's no")
        #expect(rig.coordinator.searchModelStatus == .waiting)
        #expect(!rig.coordinator.asksToDownloadSearchModel)
        await Self.settle()
        #expect(rig.files.removals.isEmpty, "what it had fetched was thrown away")

        rig.network.current = .unmetered
        #expect(await Self.eventually { rig.files.downloads == [.unmeteredOnly, .unmeteredOnly] })
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)
        rig.files.end(.finish)
        #expect(await Self.eventually { rig.coordinator.embeddingModelState == .ready })
        #expect(!rig.settings.askSearchModelWaiting)
    }

    @Test("the reader's own downloads, Download and Download Now, keep going on a metered network")
    func readersDownloadsKeepGoingOffWiFi() async throws {
        let manual = try Rig(network: .unmetered)
        defer { manual.cleanUp() }
        manual.launch()
        manual.coordinator.downloadEmbeddingModel()
        #expect(await Self.eventually { manual.files.running == 1 })
        manual.network.current = .metered
        await Self.settle()
        #expect(manual.isDownloading, "Download was stopped")
        #expect(manual.files.running == 1)
        #expect(!manual.settings.askSearchModelWaiting)

        let confirmed = try Rig(network: .metered)
        defer { confirmed.cleanUp() }
        confirmed.launch()
        confirmed.settings.askAppleServersOn = true
        #expect(await Self.eventually { confirmed.coordinator.asksToDownloadSearchModel })
        confirmed.coordinator.answerSearchModelPrompt(downloadNow: true)
        #expect(await Self.eventually { confirmed.files.running == 1 })
        confirmed.network.current = .unmetered
        confirmed.network.current = .metered
        await Self.settle()
        #expect(confirmed.isDownloading, "Download Now was stopped")
        #expect(confirmed.files.running == 1)
        #expect(confirmed.coordinator.embeddingDownloadMode == .confirmed)
    }

    @Test("Cancel on a download the app started removes what it had fetched, once it has stopped")
    func cancelAutomaticRemovesWhatWasFetched() async throws {
        let rig = try Rig(network: .unmetered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.files.running == 1 })
        rig.coordinator.cancelEmbeddingModelDownload()
        #expect(await Self.eventually { rig.files.removals == [0] }, "its files were kept, or removed under it")
        #expect(rig.settings.askSearchModelDeclined)

        // The reader's own download clears its files itself when cancelled.
        let manual = try Rig(network: .unmetered)
        defer { manual.cleanUp() }
        manual.launch()
        manual.coordinator.downloadEmbeddingModel()
        #expect(await Self.eventually { manual.files.running == 1 })
        manual.coordinator.cancelEmbeddingModelDownload()
        #expect(await Self.eventually { manual.files.running == 0 })
        await Self.settle()
        #expect(manual.files.removals.isEmpty)
    }

    @Test(
        "a download the app started that no wait would help says why, as the reader's own does, and stops waiting",
        arguments: [CoreMLEmbeddingModel.ModelError.insufficientStorage, .checksumMismatch],
    )
    func incurableAutomaticFailureIsShown(_ error: CoreMLEmbeddingModel.ModelError) async throws {
        // Started by a wait for a network, so the wait is what has to end.
        let rig = try Rig(network: .offline)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.settings.askSearchModelWaiting })
        rig.network.current = .unmetered
        #expect(await Self.eventually { rig.files.running == 1 })
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)

        rig.files.end(.refuse(error))
        #expect(await Self.eventually { rig.coordinator.embeddingModelState == .failed(error.userFacingMessage) })
        #expect(!rig.settings.askSearchModelWaiting, "the card says Waiting for Wi-Fi on Wi-Fi")
        #expect(rig.coordinator.searchModelStatus == .absent)
        #expect(!rig.coordinator.holdsAwakeForDownload)

        // Every return on Wi-Fi would only fail again.
        rig.coordinator.appDidEnterBackground()
        rig.coordinator.appDidBecomeActive()
        await Self.settle()
        #expect(rig.files.downloads.count == 1)
    }

    @Test("what waiting for Wi-Fi can cure: the network, not the disk or the files")
    func whatWaitingCures() {
        #expect(AskCoordinator.waitingCanCure(URLError(.networkConnectionLost)))
        #expect(AskCoordinator.waitingCanCure(URLError(.notConnectedToInternet)))
        #expect(AskCoordinator.waitingCanCure(URLError(.timedOut)))
        #expect(AskCoordinator.waitingCanCure(CoreMLEmbeddingModel.ModelError.downloadFailed(statusCode: 503)))
        #expect(!AskCoordinator.waitingCanCure(CoreMLEmbeddingModel.ModelError.insufficientStorage))
        #expect(!AskCoordinator.waitingCanCure(CoreMLEmbeddingModel.ModelError.checksumMismatch))
        #expect(!AskCoordinator.waitingCanCure(CoreMLEmbeddingModel.ModelError.corruptAsset))
        #expect(!AskCoordinator.waitingCanCure(URLError(.cannotWriteToFile)))
        #expect(!AskCoordinator.waitingCanCure(CocoaError(.fileWriteOutOfSpace)))
    }

    @Test("Wait for Wi-Fi, answered when the network is already Wi-Fi, starts at once")
    func waitAnsweredOnWiFiStarts() async throws {
        let rig = try Rig(network: .metered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.register(.anthropic)
        #expect(await Self.eventually { rig.coordinator.asksToDownloadSearchModel })

        // The network is Wi-Fi by the time the reader answers, and the
        // coordinator is not told of the change here: only the answer itself
        // can notice it.
        let heard = rig.network.onChange
        rig.network.onChange = nil
        rig.network.current = .unmetered
        rig.network.onChange = heard
        rig.coordinator.answerSearchModelPrompt(downloadNow: false)
        #expect(rig.isDownloading, "it waited for Wi-Fi on Wi-Fi")
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)
        #expect(await Self.eventually { rig.files.downloads == [.unmeteredOnly] })
    }

    @Test("a question asked on cellular is put away when Wi-Fi comes, and the download starts if it is still wanted")
    func wiFiPutsTheQuestionAway() async throws {
        let rig = try Rig(network: .metered)
        defer { rig.cleanUp() }
        rig.launch()
        rig.settings.askAppleServersOn = true
        #expect(await Self.eventually { rig.coordinator.asksToDownloadSearchModel })
        rig.network.current = .unmetered
        #expect(!rig.coordinator.asksToDownloadSearchModel, "it still asks about a network it is no longer on")
        #expect(rig.isDownloading)
        #expect(rig.coordinator.embeddingDownloadMode == .automatic)
        #expect(!rig.coordinator.holdsAwakeForDownload)
        #expect(await Self.eventually { rig.files.downloads == [.unmeteredOnly] })

        // Turned off again while the question was up: put away, and nothing starts.
        let off = try Rig(network: .metered)
        defer { off.cleanUp() }
        off.launch()
        off.settings.askAppleServersOn = true
        #expect(await Self.eventually { off.coordinator.asksToDownloadSearchModel })
        off.settings.askAppleServersOn = false
        await Self.settle()
        off.network.current = .unmetered
        await Self.settle()
        #expect(!off.coordinator.asksToDownloadSearchModel)
        #expect(!off.isDownloading, "it downloaded for a method that is off")
        #expect(!off.settings.askSearchModelWaiting)
    }
}
#endif
