#if ISSA_UITEST_FIXTURE
import Foundation
import IssaAsk
import IssaCore
import Synchronization

/// A reader's own AI keys, for the layout sweep, without a provider or a key.
///
/// Excluded from Release with the rest of this directory (`project.yml`), and
/// every argument it answers to contains `UITestFixture`'s marker, so
/// `scripts/release.sh`'s binary grep fails a release that carried any of it.
///
/// - `-IssaUITestFixtureAskProviders` gives the coordinator an in-memory key
///   store, a stub model list and a scripted answer: the add-key flow, the
///   picker and the pill can be driven without a network or a real key. The
///   stub refuses any key that starts with "bad".
/// - `-IssaUITestFixtureAskKeys anthropic,openai` registers fake keys for
///   those providers before the first screen, for the sheet's tests.
/// - `-IssaUITestFixtureAskNoDeviceModel` stands in a device that cannot run
///   Apple Intelligence, which a simulator on an Apple-silicon Mac never is.
/// - `-IssaUITestFixtureAskAppleServersOn` starts with Apple's servers on, as
///   a reader who agreed to them before.
/// - `-IssaUITestFixtureAskSearchModel` draws the search model's card, which
///   a simulator's hardware never qualifies for, and so lets the model come
///   by itself when a method that sends questions is switched on (1.12.1).
///   The model is always a stand-in (`StandInSearchModel`): it "downloads"
///   in a few seconds with no network, so no run can fetch 307 MB.
/// - `-IssaUITestFixtureAskNetwork metered` (or `unmetered`, the default, or
///   `offline`) is the network the search model's rule sees, so the sweep can
///   draw "Download the search model now?" on any machine.
/// - `-IssaUITestFixtureAskSearchModelState waiting` (or `ready`) starts the
///   search model waiting for Wi-Fi, or downloaded.
/// - `-IssaUITestFixtureAskDefault openai` starts with that place as the
///   default, and `-IssaUITestFixtureAskProvidersOff anthropic` with those
///   providers switched off.
///
/// Every launch under `-IssaUITestFixture` starts Ask's settings afresh
/// (`resetSettings`): they are kept between launches, and one test closing
/// the set-up prompt, or turning Ask off, must not change what the next one
/// draws.
enum AskProviderFixture {
    static let providersArgument = "-IssaUITestFixtureAskProviders"
    static let keysArgument = "-IssaUITestFixtureAskKeys"
    static let noDeviceModelArgument = "-IssaUITestFixtureAskNoDeviceModel"
    static let appleServersOnArgument = "-IssaUITestFixtureAskAppleServersOn"
    static let defaultArgument = "-IssaUITestFixtureAskDefault"
    static let providersOffArgument = "-IssaUITestFixtureAskProvidersOff"
    /// Treats this simulator as hardware the search model runs on, so its
    /// card is drawn and the rule can start it. What it starts is the
    /// stand-in's download, which reaches no network.
    static let searchModelArgument = "-IssaUITestFixtureAskSearchModel"
    static let networkArgument = "-IssaUITestFixtureAskNetwork"
    static let searchModelStateArgument = "-IssaUITestFixtureAskSearchModelState"

    /// Ask's settings as a fresh install has them, then whatever the
    /// launch arguments ask for.
    @MainActor
    static func resetSettings(_ settings: PlaybackSettings) {
        let arguments = ProcessInfo.processInfo.arguments
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        settings.askEnabled = true
        settings.askAppleServersOn = arguments.contains(appleServersOnArgument)
        settings.askAppleServersAgreed = arguments.contains(appleServersOnArgument)
        settings.askDefaultAnswerer = value(after: defaultArgument)
        settings.askProvidersOff = value(after: providersOffArgument)?.split(separator: ",").map(String.init) ?? []
        settings.askSetupNudgeDismissed = false
        // "Skip intros and previews" (1.10.0) is kept between launches like
        // the rest, so a test that turns it on must not leave it on for the
        // next.
        settings.askSkipParatext = false
        // The search model's answers (1.12.1), as a fresh install has them:
        // a test that removes the model must not leave the next one declined.
        settings.askSearchModelDeclined = false
        settings.askSearchModelWaiting = value(after: searchModelStateArgument) == "waiting"
    }

    static let models: [ProviderKind: [ProviderModel]] = [
        .anthropic: [
            ProviderModel(id: "claude-opus-5-5", displayName: "Claude Opus 5.5", contextSize: 1_000_000, supportsEffort: true),
            ProviderModel(id: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5", contextSize: 1_000_000, supportsEffort: true),
            ProviderModel(id: "claude-haiku-5-5", displayName: "Claude Haiku 5.5", contextSize: 1_000_000, supportsEffort: true),
        ],
        // As the catalogue orders an account's list: the model a new
        // connection starts on, then the rest. The four the app was tested
        // with, and four it was not, so the "Choose a model" page draws both
        // its short list and the "Other models" row that holds the rest.
        .openAI: [
            ProviderModel(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra", contextSize: 1_050_000, supportsEffort: true),
            ProviderModel(id: "gpt-6.2-sol", displayName: "GPT-6.2 Sol", contextSize: 1_050_000, supportsEffort: true),
            ProviderModel(id: "gpt-6.2-astra", displayName: "GPT-6.2 Astra", contextSize: 1_050_000, supportsEffort: true),
            ProviderModel(id: "gpt-6-luna", displayName: "GPT-6 Luna", contextSize: 1_050_000, supportsEffort: true),
            ProviderModel(id: "gpt-5.6-terra", displayName: "GPT-5.6 Terra", contextSize: 400_000, supportsEffort: true),
            ProviderModel(id: "gpt-5.6-sol", displayName: "GPT-5.6 Sol", contextSize: 400_000, supportsEffort: true),
            ProviderModel(id: "gpt-4.1-mini", displayName: "GPT-4.1 Mini", contextSize: 1_047_576),
            ProviderModel(id: "gpt-4o", displayName: "GPT-4o", contextSize: 128_000),
        ],
        .openAICompatible: [
            ProviderModel(id: "qwen3:32b", displayName: "qwen3:32b", contextSize: 32_768),
        ],
    ]

    /// The coordinator the app runs with, when a launch argument asks.
    @MainActor
    static func coordinatorIfRequested() -> AskCoordinator? {
        let arguments = ProcessInfo.processInfo.arguments
        let stubsProviders = arguments.contains(providersArgument)
        let noDevice = arguments.contains(noDeviceModelArgument)
        guard stubsProviders || noDevice else { return nil }

        let suite = "issa-ask-provider-fixture"
        UserDefaults().removePersistentDomain(forName: suite)
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let keys = AIKeys(keychain: MemoryKeys(), defaults: defaults)
        if let index = arguments.firstIndex(of: keysArgument), index + 1 < arguments.count {
            for name in arguments[index + 1].split(separator: ",") {
                // The model a reader connecting now would be started on.
                guard let kind = ProviderKind(rawValue: String(name)),
                      let model = kind.preferredModel(among: models[kind] ?? [])
                else { continue }
                keys.register(kind, key: "fixture-\(kind.rawValue)-key", model: model)
            }
        }
        // Runs its own tool loop, as the real provider models do: only then
        // does the engine keep a conversation, and the sheet offer a
        // follow-up. Without it no sweep could ever draw one.
        let answer: @MainActor (ProviderKind, ProviderModel, String, URL?) -> any AnswerModel = { _, _, _, _ in
            ScriptedAnswerModel(
                turns: [.answer("The rabbit hurried past, late for something.\nSources: 1")],
                contextSize: 1_000_000, runsItsOwnToolLoop: true,
            )
        }
        let list: @Sendable (ProviderKind, String, URL?) async throws -> [ProviderModel] = { kind, key, _ in
            if key.hasPrefix("bad") { throw ProviderCatalog.Failure.keyRefused }
            return AskProviderFixture.models[kind] ?? []
        }
        let searchModel: Bool? = arguments.contains(searchModelArgument) ? true : nil
        let files = StandInSearchModel(installed: value(after: searchModelStateArgument) == "ready")
        let kind: SearchModelAutoDownload.Network = switch value(after: networkArgument) ?? "" {
        case "metered": .metered
        case "offline": .offline
        default: .unmetered
        }
        var device: (@MainActor () -> AskAvailability)?
        if noDevice { device = { AskAvailability.unsupportedDevice } }
        return AskCoordinator(
            keys: keys, providerModel: answer, catalog: list, deviceAvailability: device,
            embeddingHardwareSupported: searchModel, searchModelFiles: files, network: FixedAskNetwork(kind),
        )
    }

    private static func value(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

/// The search model, with no files and no network: what the sweep's
/// coordinator downloads, removes and reports, so a test that turns on
/// Apple's servers or adds an account cannot fetch 307 MB.
///
/// Its download goes a little way, holds there long enough for a test to see
/// "Downloading…", and then finishes. Its size is the real model's, so the
/// card and Downloads & storage say what a reader's would.
private final class StandInSearchModel: SearchModelFiles {
    private let installed: Mutex<Bool>

    init(installed: Bool) {
        self.installed = Mutex(installed)
    }

    func isInstalledOnDisk() -> Bool { installed.withLock { $0 } }

    func downloadModel(networks _: EmbeddingDownloadNetworks, progress: (@Sendable (Double) -> Void)?) async throws {
        progress?(0)
        for step in 1...4 {
            try await Task.sleep(for: .milliseconds(150))
            progress?(Double(step) / 10)
        }
        try await Task.sleep(for: .seconds(4))
        installed.withLock { $0 = true }
        progress?(1)
    }

    func removeModel() async { installed.withLock { $0 = false } }

    func bytesOnDisk() -> Int64 { isInstalledOnDisk() ? CoreMLEmbeddingModel.totalDownloadBytes : 0 }
}

/// A key store that never touches the Keychain.
private final class MemoryKeys: TokenPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: String] = [:]
    func read(account: String) -> String? { lock.withLock { stored[account] } }
    @discardableResult
    func write(_ token: String, account: String) -> Bool {
        lock.withLock { stored[account] = token }
        return true
    }
    @discardableResult
    func delete(account: String) -> Bool {
        lock.withLock { _ = stored.removeValue(forKey: account) }
        return true
    }
}
#endif
