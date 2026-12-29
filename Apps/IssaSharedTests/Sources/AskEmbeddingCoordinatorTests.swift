#if !os(tvOS)
import CryptoKit
import Foundation
import IssaAsk
import Testing

@testable import IssaReader_iOS

@Suite("AskEmbeddingCoordinatorTests")
@MainActor
struct AskEmbeddingCoordinatorTests {
    @Test("the search model card hides Download when Ask cannot run, but keeps Remove visible if installed")
    func settingsRowVisibility() {
        // Ask enabled & device ready -> offered.
        #expect(AskAISettingsPage.offersSearchModel(
            availability: .available, providers: [], askEnabled: true, modelState: .notInstalled,
        ))
        // Ask turned off while not installed -> hidden.
        #expect(!AskAISettingsPage.offersSearchModel(
            availability: .available, providers: [], askEnabled: false, modelState: .notInstalled,
        ))
        // Ask turned off while already installed -> stays visible so ~307 MB is never stranded.
        #expect(AskAISettingsPage.offersSearchModel(
            availability: .available, providers: [], askEnabled: false, modelState: .ready,
        ))
        // Apple Intelligence off with no provider keys -> hidden when not installed.
        #expect(!AskAISettingsPage.offersSearchModel(
            availability: .appleIntelligenceOff, providers: [], askEnabled: true, modelState: .notInstalled,
        ))
        // Provider key registered on eligible hardware without Apple Intelligence -> offered.
        #expect(AskAISettingsPage.offersSearchModel(
            availability: .unsupportedDevice, providers: [.openAI], askEnabled: true, modelState: .notInstalled,
            hardwareSupported: true,
        ))
        // Unsupported older hardware (< 4 GB RAM or < 16-core ANE) -> hidden when not installed,
        // so the app falls back cleanly to upstream.
        #expect(!AskAISettingsPage.offersSearchModel(
            availability: .unsupportedDevice, providers: [.openAI], askEnabled: true, modelState: .notInstalled,
            hardwareSupported: false,
        ))
        // If a model was already on disk (e.g. installed before the gate existed or migrated
        // device) on unsupported hardware, keep the row visible so the reader can remove it.
        #expect(AskAISettingsPage.offersSearchModel(
            availability: .unsupportedDevice, providers: [.openAI], askEnabled: true, modelState: .ready,
            hardwareSupported: false,
        ))
    }

    @Test("How it works names both places the one-time download can come from")
    func searchModelSource() {
        #expect(AskAICopy.searchPageSource.contains("From Apple"))
        #expect(AskAICopy.searchPageSource.contains("GitHub"))
        #expect(AskAICopy.searchFactLeaves.contains(AskDevice.noun))
    }

    @Test("the App Store's pack is asked for only by a build set up for it and in its app group")
    func appleHostedPackGate() {
        let complete: [String: Any] = [
            "BAAppGroupID": "group.example",
            "BAHasManagedAssetPacks": true,
            "BAUsesAppleHosting": true,
        ]
        #expect(AppleHostedModelPack.isConfigured(info: complete) { $0 == "group.example" })
        // Not in the group, as the Mac's Debug build is not.
        #expect(!AppleHostedModelPack.isConfigured(info: complete) { _ in false })
        // Any one key missing or off.
        for key in complete.keys {
            var missing = complete
            missing[key] = nil
            #expect(!AppleHostedModelPack.isConfigured(info: missing) { _ in true })
        }
        var off = complete
        off["BAUsesAppleHosting"] = false
        #expect(!AppleHostedModelPack.isConfigured(info: off) { _ in true })
        #expect(!AppleHostedModelPack.isConfigured(info: [:]) { _ in true })
        // The app itself carries the three keys, naming the group it shares
        // with its widgets. On a simulator the store is never asked.
        let info = Bundle.main.infoDictionary ?? [:]
        #expect(info["BAAppGroupID"] as? String == "group.com.benjaminissa.issareader")
        #expect(info["BAHasManagedAssetPacks"] as? Bool == true)
        #expect(info["BAUsesAppleHosting"] as? Bool == true)
        #if targetEnvironment(simulator)
        #expect(AppleHostedModelPack.ifUsable() == nil)
        #endif
    }

    @Test("Download errors translate to plain reader prose without internal paths")
    func errorMessagesStayPlain() {
        let checksum = AskCoordinator.downloadErrorMessage(for: CoreMLEmbeddingModel.ModelError.checksumMismatch)
        #expect(!checksum.contains("weights"))
        #expect(!checksum.contains(".bin"))

        let offline = AskCoordinator.downloadErrorMessage(for: URLError(.notConnectedToInternet))
        #expect(offline.contains("internet"))
    }

    @Test("EmbeddingPolicy catches up hard when behind, self-governs after 10s, and cruises cool in look-ahead")
    func embeddingPolicyPacingMatrix() {
        // 1. Live on-device Ask yields ANE immediately for both tiers.
        let liveAsk = EmbeddingPolicy.DeviceConditions(onDeviceAskRunning: true)
        #expect(EmbeddingPolicy.pace(tier: .catchUp, conditions: liveAsk) == nil)
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: liveAsk) == nil)

        // 2. Nominal on battery: catch-up runs full blast for first 10s, then steps down to 50% duty.
        let nomBattery = EmbeddingPolicy.DeviceConditions(thermalState: .nominal, isCharging: false, batteryLevel: 0.75)
        let burst = EmbeddingPolicy.pace(tier: .catchUp, conditions: nomBattery)
        #expect(burst?.batchSize == 8)
        #expect(burst?.cooldown == .zero)
        #expect(burst?.priority == .utility)

        var sustained = nomBattery
        sustained.sustainedCatchUpSeconds = 12
        let governed = EmbeddingPolicy.pace(tier: .catchUp, conditions: sustained)
        #expect(governed?.batchSize == 4)
        #expect(governed?.cooldown == .milliseconds(200))

        // 3. Look-ahead on battery runs cool micro-bursts at `.background` QoS.
        let lookAhead = EmbeddingPolicy.pace(tier: .lookAhead, conditions: nomBattery)
        #expect(lookAhead?.batchSize == 4)
        #expect(lookAhead?.cooldown == .milliseconds(2_500))
        #expect(lookAhead?.priority == .background)

        // 4. Slowdown > 2x doubles look-ahead cooldown.
        var contended = nomBattery
        contended.slowdownFactor = 2.5
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: contended)?.cooldown == .seconds(5))

        // 5. Charging boost accelerates look-ahead; thermal hysteresis holds look-ahead.
        let charging = EmbeddingPolicy.DeviceConditions(thermalState: .nominal, isCharging: true, batteryLevel: 0.80)
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: charging)?.batchSize == 8)
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: charging)?.cooldown == .milliseconds(400))

        var hysteresis = charging
        hysteresis.inThermalHysteresis = true
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: hysteresis) == nil)

        // 6. Fair thermal pauses look-ahead, throttles catch-up; serious/LPM allow catch-up only when Ask sheet open.
        let fair = EmbeddingPolicy.DeviceConditions(thermalState: .fair, isCharging: false, batteryLevel: 0.80)
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: fair) == nil)
        #expect(EmbeddingPolicy.pace(tier: .catchUp, conditions: fair)?.cooldown == .milliseconds(1_500))

        let lpmClosed = EmbeddingPolicy.DeviceConditions(thermalState: .nominal, isLowPowerMode: true, askSheetOpen: false)
        let lpmOpen = EmbeddingPolicy.DeviceConditions(thermalState: .nominal, isLowPowerMode: true, askSheetOpen: true)
        #expect(EmbeddingPolicy.pace(tier: .catchUp, conditions: lpmClosed) == nil)
        #expect(EmbeddingPolicy.pace(tier: .catchUp, conditions: lpmOpen)?.priority == .userInitiated)
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: lpmOpen) == nil)

        // 7. Low battery (<20% unplugged) holds look-ahead, throttles catch-up.
        let lowBatt = EmbeddingPolicy.DeviceConditions(thermalState: .nominal, isCharging: false, batteryLevel: 0.15)
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: lowBatt) == nil)
        #expect(EmbeddingPolicy.pace(tier: .catchUp, conditions: lowBatt)?.cooldown == .seconds(1))

        // 8. Critical always pauses both tiers, even with Ask sheet open.
        let critical = EmbeddingPolicy.DeviceConditions(thermalState: .critical, askSheetOpen: true)
        #expect(EmbeddingPolicy.pace(tier: .catchUp, conditions: critical) == nil)
        #expect(EmbeddingPolicy.pace(tier: .lookAhead, conditions: critical) == nil)

        // 9. Earlier series volumes match look-ahead pacing across every condition.
        for sample in [liveAsk, nomBattery, contended, charging, hysteresis, fair, lpmClosed, lpmOpen, lowBatt, critical] {
            #expect(
                EmbeddingPolicy.pace(tier: .earlierVolumes, conditions: sample)
                    == EmbeddingPolicy.pace(tier: .lookAhead, conditions: sample),
            )
        }
    }

    @Test("EmbeddingScheduler stop-then-restart keeps the replacement driver intact")
    func schedulerStopRestartDoesNotClearNewDriver() async throws {
        actor SlowMockEmbedder: EmbeddingModel {
            nonisolated let modelID = "slow-mock"
            private var inFlight = 0
            private(set) var maxConcurrent = 0
            private(set) var calls = 0

            func embed(_ texts: [String], mode: EmbeddingMode) async throws -> [[Float]] {
                calls += 1
                inFlight += 1
                maxConcurrent = max(maxConcurrent, inFlight)
                defer { inFlight -= 1 }
                try? await Task.sleep(for: .milliseconds(120))
                return texts.map { _ in [1, 0, 0, 0] }
            }
        }

        let dir = FileManager.default.temporaryDirectory
            .appending(path: "issa-sched-race-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "issa.sched.race.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AskIndexStore(directory: dir)
        let embedder = SlowMockEmbedder()
        let preparer = AskEngine(
            model: ScriptedAnswerModel(), store: store, tools: [], turnstile: AskTurnstile(),
        )
        let scheduler = EmbeddingScheduler(
            store: store,
            preparer: preparer,
            defaults: defaults,
            coreMLEmbedder: nil,
            activeEmbedder: { embedder },
            onIndexingBooksChanged: { _ in },
            centre: NotificationCenter(),
        )

        let bookA = try AskCoordinatorTests.source(uuid: "race-a-\(UUID().uuidString)")
        let bookB = try AskCoordinatorTests.source(uuid: "race-b-\(UUID().uuidString)")

        // Start indexing book A, wait briefly so its batch is mid-flight, then
        // immediately deactivate A and activate B before A's uncancellable batch ends.
        scheduler.activateBook(source: bookA, chapterIndex: 2)
        try await Task.sleep(for: .milliseconds(40))
        scheduler.deactivateBook(bookA.bookUUID)
        scheduler.activateBook(source: bookB, chapterIndex: 2)

        // Wait past A's 120 ms batch unwind; B's driver must still be intact.
        try await Task.sleep(for: .milliseconds(160))
        let totalCalls = await embedder.calls
        #expect(scheduler.isDriverRunning || totalCalls >= 2)
        scheduler.deactivateBook(bookB.bookUUID)
    }

    // MARK: - A driver that has been stopped

    /// A scheduler over its own index directory and defaults, deleted by `cleanUp()`.
    @MainActor
    private final class SchedulerBench {
        let directory: URL
        let defaults: UserDefaults
        let suiteName: String
        let store: AskIndexStore
        let scheduler: EmbeddingScheduler

        init(
            embedder: any EmbeddingModel, coreML: CoreMLEmbeddingModel? = nil,
            prewarm: (@Sendable (CoreMLEmbeddingModel) async -> Bool)? = nil,
        ) throws {
            directory = FileManager.default.temporaryDirectory
                .appending(path: "issa-sched-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            suiteName = "issa.sched.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suiteName))
            store = AskIndexStore(directory: directory)
            scheduler = EmbeddingScheduler(
                store: store,
                preparer: AskEngine(model: ScriptedAnswerModel(), store: store, tools: [], turnstile: AskTurnstile()),
                defaults: defaults,
                coreMLEmbedder: coreML,
                activeEmbedder: { embedder },
                onIndexingBooksChanged: { _ in },
                centre: NotificationCenter(),
                prewarm: prewarm,
            )
        }

        /// Whether any model has been marked as compiled in these defaults.
        var hasCompileMarker: Bool {
            defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("ask.embeddingCompiled.") }
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Waits for something that happens off the test's own task, for as long
    /// as a machine running every other suite at once might need. Returns
    /// whether it happened.
    private static func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<3_000 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    @Test("stopping the driver stops the batch it is in the middle of")
    func stoppedDriverTakesItsBatchWithIt() async throws {
        /// Embeds for as long as it is let, and says when it was told to stop.
        actor PatientEmbedder: EmbeddingModel {
            nonisolated let modelID = "patient-mock"
            private(set) var started = 0
            private(set) var cancelled = 0

            func embed(_ texts: [String], mode: EmbeddingMode) async throws -> [[Float]] {
                started += 1
                do {
                    try await Task.sleep(for: .seconds(20))
                } catch {
                    cancelled += 1
                    throw error
                }
                return texts.map { _ in [1, 0, 0, 0] }
            }
        }

        let embedder = PatientEmbedder()
        let bench = try SchedulerBench(embedder: embedder)
        defer { bench.cleanUp() }
        let book = try AskCoordinatorTests.source(uuid: "stop-\(UUID().uuidString)")

        // With the sheet open, so there is a pace whatever this Mac's thermal state.
        bench.scheduler.askSheetOpened(bookUUID: book.bookUUID)
        bench.scheduler.activateBook(source: book, chapterIndex: 2)
        #expect(await Self.eventually { await embedder.started == 1 })

        bench.scheduler.deactivateBook(book.bookUUID)
        #expect(await Self.eventually { await embedder.cancelled == 1 }, "the batch outlived the driver that asked for it")
        #expect(await embedder.started == 1)
    }

    @Test("a wake that comes as the driver is about to end starts it again")
    func aWakeAtTheEndIsNotLost() async throws {
        /// Settles nothing the first time, once it is let go, which ends the
        /// driver; and works after that.
        actor LateStarter: EmbeddingModel {
            nonisolated let modelID = "late-mock"
            private(set) var started = 0
            private var held: CheckedContinuation<Void, Never>?

            func embed(_ texts: [String], mode: EmbeddingMode) async throws -> [[Float]] {
                started += 1
                guard started == 1 else { return texts.map { _ in [1, 0, 0, 0] } }
                await withCheckedContinuation { held = $0 }
                return []
            }

            func release() {
                held?.resume()
                held = nil
            }
        }

        let embedder = LateStarter()
        let bench = try SchedulerBench(embedder: embedder)
        defer { bench.cleanUp() }
        let book = try AskCoordinatorTests.source(uuid: "wake-\(UUID().uuidString)")

        bench.scheduler.askSheetOpened(bookUUID: book.bookUUID)
        bench.scheduler.activateBook(source: book, chapterIndex: 2)
        #expect(await Self.eventually { await embedder.started == 1 })
        // A chapter turned while the batch is still out.
        bench.scheduler.activateBook(source: book, chapterIndex: 2)
        await embedder.release()
        #expect(await Self.eventually {
            ((try? await bench.store.embeddingProgress(in: book.bookUUID, modelID: embedder.modelID).embedded) ?? 0) > 0
        }, "the wake was lost with the driver that was ending")
        bench.scheduler.deactivateBook(book.bookUUID)
    }

    @Test("a stopped driver whose batch could not be interrupted records nothing when it comes back")
    func stoppedDriverLeavesSharedStateAlone() async throws {
        /// A batch that cannot be interrupted: it ends when the test lets it,
        /// whatever happens meanwhile to the task that asked for it.
        actor StubbornEmbedder: EmbeddingModel {
            nonisolated let modelID = "stubborn-mock"
            private(set) var started = 0
            private(set) var finished = 0
            private var released = false
            private var held: [CheckedContinuation<Void, Never>] = []

            func embed(_ texts: [String], mode: EmbeddingMode) async throws -> [[Float]] {
                started += 1
                if !released {
                    await withCheckedContinuation { held.append($0) }
                }
                finished += 1
                return texts.map { _ in [1, 0, 0, 0] }
            }

            func release() {
                released = true
                for waiting in held { waiting.resume() }
                held = []
            }
        }

        let embedder = StubbornEmbedder()
        let bench = try SchedulerBench(embedder: embedder)
        defer { bench.cleanUp() }
        let book = try AskCoordinatorTests.source(uuid: "late-\(UUID().uuidString)")

        bench.scheduler.askSheetOpened(bookUUID: book.bookUUID)
        bench.scheduler.activateBook(source: book, chapterIndex: 2)
        #expect(await Self.eventually { await embedder.started == 1 })
        bench.scheduler.deactivateBook(book.bookUUID)
        #expect(!bench.scheduler.isDriverRunning)

        // The batch finishes all the same, and its spans are in the store.
        await embedder.release()
        #expect(await Self.eventually { await embedder.finished >= 1 })
        #expect(await Self.eventually {
            ((try? await bench.store.embeddingProgress(in: book.bookUUID, modelID: embedder.modelID).embedded) ?? 0) > 0
        })
        // And the driver it belonged to, stopped meanwhile, wrote nothing of
        // the scheduler's own on its way out.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!bench.hasCompileMarker)
        #expect(!bench.scheduler.isDriverRunning)
    }

    @Test("a prewarm that was cancelled and finishes late does not end the one started after it")
    func latePrewarmLeavesTheNextOneAlone() async throws {
        /// A prewarm that was cancelled comes back at once, as the model's
        /// own does; any other waits to be let go.
        actor Prewarms {
            private(set) var cameBackCancelled = 0
            private(set) var waiting = 0
            private var held: [CheckedContinuation<Void, Never>] = []

            func run() async -> Bool {
                guard !Task.isCancelled else {
                    cameBackCancelled += 1
                    return false
                }
                waiting += 1
                await withCheckedContinuation { held.append($0) }
                return false
            }

            func letGo() {
                for prewarm in held { prewarm.resume() }
                held = []
            }
        }

        let root = FileManager.default.temporaryDirectory
            .appending(path: "issa-prewarm-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let coreML = CoreMLEmbeddingModel(
            modelDirectory: root.appending(path: "test-model", directoryHint: .isDirectory), modelID: "test-model",
        )
        let prewarms = Prewarms()
        let bench = try SchedulerBench(embedder: coreML, coreML: coreML) { _ in await prewarms.run() }
        defer { bench.cleanUp() }

        // The first prewarm is cancelled before it has begun; the second is
        // the one doing the loading.
        bench.scheduler.askSheetOpened(bookUUID: "prewarm-book")
        bench.scheduler.modelRemoved()
        #expect(!bench.scheduler.isPrewarming)
        bench.scheduler.askSheetOpened(bookUUID: "prewarm-book")
        #expect(bench.scheduler.isPrewarming)

        // The first has come back and the second is still at it. What the
        // first then tells the scheduler follows it on the main actor, and is
        // given a moment to land.
        #expect(await Self.eventually {
            let cameBack = await prewarms.cameBackCancelled
            let waiting = await prewarms.waiting
            return cameBack == 1 && waiting == 1
        })
        try await Task.sleep(for: .milliseconds(50))
        #expect(bench.scheduler.isPrewarming, "the cancelled prewarm ended the one that replaced it")

        // And that one ends when it is done, by itself.
        await prewarms.letGo()
        #expect(await Self.eventually { bench.scheduler.isPrewarming == false })
        bench.scheduler.askSheetClosed(bookUUID: "prewarm-book")
        bench.scheduler.modelRemoved()
    }

    // MARK: - One window of two

    /// A coordinator whose search model is `embedder`, over its own index
    /// directory and defaults. Nothing it does reaches the real idle timer.
    private static func coordinator(
        embedding embedder: any EmbeddingModel, wake: @escaping @MainActor (Bool) -> Void = { _ in },
    ) throws -> (AskCoordinator, AskIndexStore, URL, String) {
        let directory = URL.temporaryDirectory.appending(path: "issa-ask-embedding-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (defaults, suite) = SharedFixtures.scratchDefaults()
        let store = AskIndexStore(directory: directory)
        let coordinator = AskCoordinator(
            store: store,
            model: ScriptedAnswerModel(),
            notifier: nil,
            defaults: defaults,
            embeddingModel: embedder,
            downloadWake: wake,
            centre: NotificationCenter(),
        )
        return (coordinator, store, directory, suite)
    }

    /// Counts its batches. The first goes straight through and the rest wait
    /// to be let through, so that the test, and not the clock, decides how far
    /// the indexing had got when a window left.
    private actor GatedEmbedder: EmbeddingModel {
        nonisolated let modelID = "gated-mock"
        private(set) var calls = 0
        private var open = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func embed(_ texts: [String], mode: EmbeddingMode) async throws -> [[Float]] {
            calls += 1
            if calls > 1, !open {
                await withCheckedContinuation { held.append($0) }
            }
            return texts.map { _ in [1, 0, 0, 0] }
        }

        func letThrough() {
            open = true
            for batch in held { batch.resume() }
            held = []
        }
    }

    @Test("one window going to the background does not stop the indexing a window still in front needs")
    func oneWindowLeavingKeepsIndexing() async throws {
        let embedder = GatedEmbedder()
        let (coordinator, _, directory, suite) = try Self.coordinator(embedding: embedder)
        defer { AskCoordinatorTests.cleanUp(directory, suite) }
        let source = try AskCoordinatorTests.source(uuid: "two-windows-\(UUID().uuidString)")
        defer { coordinator.stopBackgroundEmbeddings(for: source.bookUUID) }

        // The sheet open, so there is a pace whatever this Mac's thermal state.
        coordinator.prepare(source: source)
        coordinator.indexEmbeddingsInBackground(source: source, upToSpine: source.package.spine.count - 1)
        // Its second batch is waiting: the indexing is under way, and most of
        // the book is still to do.
        #expect(await Self.eventually { await embedder.calls == 2 })

        // The iPad's other window goes; this one is still being read in.
        coordinator.isAnyWindowInFront = { true }
        coordinator.appDidEnterBackground()
        await embedder.letThrough()
        #expect(
            await Self.eventually { await embedder.calls >= 5 },
            "indexing stopped with a window still in front",
        )
    }

    @Test("the last window going to the background stops the indexing")
    func lastWindowLeavingStopsIndexing() async throws {
        let embedder = GatedEmbedder()
        let (coordinator, _, directory, suite) = try Self.coordinator(embedding: embedder)
        defer { AskCoordinatorTests.cleanUp(directory, suite) }
        let source = try AskCoordinatorTests.source(uuid: "one-window-\(UUID().uuidString)")
        defer { coordinator.stopBackgroundEmbeddings(for: source.bookUUID) }

        coordinator.prepare(source: source)
        coordinator.indexEmbeddingsInBackground(source: source, upToSpine: source.package.spine.count - 1)
        #expect(await Self.eventually { await embedder.calls == 2 })

        coordinator.isAnyWindowInFront = { false }
        coordinator.appDidEnterBackground()
        // The batch that was waiting ends, and no other is begun.
        await embedder.letThrough()
        try await Task.sleep(for: .milliseconds(500))
        #expect(await embedder.calls == 2)
    }

    // MARK: - The download

    /// What the coordinator asked of the device's wakefulness, in order.
    @MainActor
    private final class WakeLog {
        var holds: [Bool] = []
    }

    @Test("only the first report to reach each whole percent is shown, in order, with the end and a fresh start let through")
    func progressSteps() {
        let steps = DownloadProgressSteps()
        #expect(steps.step(for: 0) == 1)
        #expect(steps.step(for: 0.004) == nil, "still nought per cent")
        #expect(steps.step(for: 0.42) == 2)
        #expect(steps.step(for: 0.429) == nil, "the same whole percent")
        #expect(steps.step(for: 0.41) == nil, "behind what has been shown")
        #expect(steps.step(for: 0.43) == 3)
        // The store's pack failed part-way and the download begins.
        #expect(steps.step(for: 0) == 4)
        #expect(steps.step(for: 0.2) == 5)
        #expect(steps.step(for: 1) == 6)
        #expect(steps.step(for: 1) == 7, "the end is always let through")

        // Thousands of reports become at most a hundred and one.
        let many = DownloadProgressSteps()
        let admitted = (0...30_000).compactMap { many.step(for: Double($0) / 30_000) }
        #expect(admitted == Array(1...101))
    }

    @Test("the device is held awake while the search model downloads, and let go however the download ends")
    func downloadHoldsTheDeviceAwake() async throws {
        let server = ScriptedServer.make("search-model")
        defer { ScriptedServer.forget(server) }
        let root = URL.temporaryDirectory.appending(path: "issa-ask-download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        // One small file is the whole model, served as the scripted server encodes it.
        let contents: [String: String] = ["model": "one small file"]
        let bytes = try JSONSerialization.data(withJSONObject: contents)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let transport = ScriptedServer.transport()
        defer { transport.invalidateAndCancel() }
        let model = CoreMLEmbeddingModel(
            modelDirectory: root.appending(path: "test-model", directoryHint: .isDirectory),
            modelID: "test-model",
            baseURL: server.appending(path: "model/"),
            manifest: [.init(relativePath: "config.json", sizeBytes: Int64(bytes.count), sha256: digest)],
            session: transport,
        )
        let wake = WakeLog()
        let (coordinator, _, directory, suite) = try Self.coordinator(embedding: model) { wake.holds.append($0) }
        defer { AskCoordinatorTests.cleanUp(directory, suite) }
        #expect(coordinator.embeddingModelState == .notInstalled)
        #expect(!coordinator.holdsAwakeForDownload)

        // A download that fails: the server has no such file yet.
        coordinator.downloadEmbeddingModel()
        #expect(coordinator.holdsAwakeForDownload)
        #expect(await Self.eventually {
            if case .failed = coordinator.embeddingModelState { true } else { false }
        })
        #expect(!coordinator.holdsAwakeForDownload)
        #expect(wake.holds == [true, false])

        // One the reader cancels while it waits on the server.
        ScriptedServer.answer("/model/config.json", on: server, json: contents)
        ScriptedServer.hold("/model/config.json", on: server)
        coordinator.downloadEmbeddingModel()
        #expect(coordinator.holdsAwakeForDownload)
        #expect(await Self.eventually { ScriptedServer.held("/model/config.json", on: server) == 1 })
        #expect(coordinator.holdsAwakeForDownload, "held for as long as it runs")
        coordinator.cancelEmbeddingModelDownload()
        #expect(!coordinator.holdsAwakeForDownload)
        #expect(wake.holds == [true, false, true, false])

        // And one that finishes.
        ScriptedServer.release("/model/config.json", on: server)
        coordinator.downloadEmbeddingModel()
        #expect(coordinator.holdsAwakeForDownload)
        #expect(await Self.eventually { coordinator.embeddingModelState == .ready })
        #expect(!coordinator.holdsAwakeForDownload)
        #expect(wake.holds == [true, false, true, false, true, false])

        coordinator.removeEmbeddingModel()
        #expect(wake.holds.count == 6, "nothing to let go of twice")
    }

    private final class BundleMarker {}

    @Test("EmbeddingScheduler finishes earlier series books newest-first to 100% readiness with paratext skipped")
    func schedulerEmbedsEarlierVolumesNewestFirst() async throws {
        actor OrderCheckingEmbedder: EmbeddingModel {
            nonisolated let modelID = "fast-series-mock"
            private let store: AskIndexStore
            private let book3UUID: String
            private let book2UUID: String
            private(set) var sawBook3DoneBeforeBook2Started = false
            private(set) var sawBook2BeforeBook3Done = false

            init(store: AskIndexStore, book3UUID: String, book2UUID: String) {
                self.store = store
                self.book3UUID = book3UUID
                self.book2UUID = book2UUID
            }

            func embed(_ texts: [String], mode: EmbeddingMode) async throws -> [[Float]] {
                let p3 = try? await store.embeddingProgress(
                    in: book3UUID, modelID: modelID, upToSpine: nil,
                    ensureSpans: false, paratext: .forced,
                )
                let p2 = try? await store.embeddingProgress(
                    in: book2UUID, modelID: modelID, upToSpine: nil,
                    ensureSpans: false, paratext: .forced,
                )
                if let p3, p3.total > 0, p3.embedded == p3.total, (p2?.embedded ?? 0) == 0 {
                    sawBook3DoneBeforeBook2Started = true
                }
                if let p2, p2.embedded > 0, let p3, p3.embedded < p3.total {
                    sawBook2BeforeBook3Done = true
                }
                return texts.map { _ in [1, 0, 0, 0] }
            }
        }

        let directory = URL.temporaryDirectory.appending(path: "issa-series-embed-\(UUID().uuidString)")
        let suiteName = "AskEmbeddingCoordinatorTests.series.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { AskCoordinatorTests.cleanUp(directory, suiteName) }

        let store = AskIndexStore(directory: directory)
        let fixtureURL = try #require(
            Bundle(for: BundleMarker.self).url(forResource: "readalong", withExtension: "epub"),
        )
        let book4 = try BookSource(bookUUID: "series-b4", fileURL: fixtureURL)
        let book3 = try BookSource(bookUUID: "series-b3", fileURL: fixtureURL)
        let book2 = try BookSource(bookUUID: "series-b2", fileURL: fixtureURL)
        let book1 = try BookSource(bookUUID: "series-b1", fileURL: fixtureURL)

        let embedder = OrderCheckingEmbedder(
            store: store, book3UUID: book3.bookUUID, book2UUID: book2.bookUUID,
        )
        let preparer = AskEngine(
            model: ScriptedAnswerModel(turns: []),
            store: store,
            turnstile: AskTurnstile(),
            embedder: embedder,
        )
        let scheduler = EmbeddingScheduler(
            store: store,
            preparer: preparer,
            defaults: defaults,
            coreMLEmbedder: nil,
            activeEmbedder: { embedder },
            onIndexingBooksChanged: { _ in },
            centre: NotificationCenter(),
            conditionsOverride: { .init(thermalState: .nominal, isCharging: true, batteryLevel: 1.0) },
        )

        // Register newest-first (Book 3 then Book 2) before activating Book 4.
        scheduler.setEarlierVolumes([book3, book2], for: book4.bookUUID)
        scheduler.activateBook(source: book4, chapterIndex: 0)

        let allReady = await Self.eventually {
            let p3 = try? await store.embeddingProgress(
                in: book3.bookUUID, modelID: embedder.modelID, upToSpine: nil,
                ensureSpans: false, paratext: .forced,
            )
            let p2 = try? await store.embeddingProgress(
                in: book2.bookUUID, modelID: embedder.modelID, upToSpine: nil,
                ensureSpans: false, paratext: .forced,
            )
            guard let p3, let p2, p3.total > 0, p2.total > 0 else { return false }
            return p3.embedded == p3.total && p2.embedded == p2.total
        }
        #expect(allReady, "both earlier volumes should reach 100% non-paratext semantic readiness")
        #expect(await embedder.sawBook3DoneBeforeBook2Started, "Book 3 should finish 100% before Book 2 starts")
        #expect(await !embedder.sawBook2BeforeBook3Done, "Book 2 must never embed before Book 3 finishes")

        // Clearing earlier volumes (e.g. switching to device-only) stops Book 1 from ever embedding.
        scheduler.setEarlierVolumes([book1], for: book4.bookUUID)
        scheduler.setEarlierVolumes([], for: book4.bookUUID)
        scheduler.removeBook(book2.bookUUID)
        scheduler.deactivateBook(book4.bookUUID)
    }
}
#endif
