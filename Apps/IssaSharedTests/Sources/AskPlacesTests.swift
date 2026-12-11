import Foundation
import IssaAsk
import Testing

@testable import IssaReader_iOS

/// Which places a question can go, and where a new one starts (Ask AI
/// settings, 1.9.0 (73)).
///
/// Several places can be on at once and one of them is the default. The
/// tests hold the rules to the table in the design's spec (§4.3): which places
/// are offered and in what order, what the default falls back to, and how the
/// two settings of builds up to 1.9.0 (72) are carried over.
@Suite("Where questions can go")
@MainActor
struct AskPlacesTests {
    private static func settings() -> (PlaybackSettings, String) {
        let suite = "test.\(UUID().uuidString)"
        return (PlaybackSettings(suiteName: suite), suite)
    }

    private static func clean(_ suite: String) {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    // MARK: - Migration

    /// What builds up to 1.9.0 (72) could have stored, and what each should
    /// become.
    struct Legacy: Sendable, CustomTestStringConvertible {
        var cloudByDefault: Bool?
        var provider: String?
        var expectedDefault: String?
        var expectedServersOn: Bool
        var testDescription: String { "cloud \(String(describing: cloudByDefault)), provider \(provider ?? "none")" }
    }

    nonisolated static let legacies: [Legacy] = [
        Legacy(cloudByDefault: nil, provider: nil, expectedDefault: nil, expectedServersOn: false),
        Legacy(cloudByDefault: false, provider: nil, expectedDefault: nil, expectedServersOn: false),
        Legacy(cloudByDefault: true, provider: nil, expectedDefault: "cloud", expectedServersOn: true),
        Legacy(cloudByDefault: nil, provider: "openai", expectedDefault: "openai", expectedServersOn: false),
        Legacy(cloudByDefault: false, provider: "anthropic", expectedDefault: "anthropic", expectedServersOn: false),
        Legacy(cloudByDefault: true, provider: "anthropic", expectedDefault: "anthropic", expectedServersOn: true),
    ]

    @Test("the old settings are carried over once, and the old keys removed", arguments: legacies)
    func migration(_ legacy: Legacy) {
        let suite = "test.\(UUID().uuidString)"
        defer { Self.clean(suite) }
        let store = UserDefaults(suiteName: suite)!
        if let cloud = legacy.cloudByDefault { store.set(cloud, forKey: PlaybackSettings.legacyAppleServersByDefaultKey) }
        if let provider = legacy.provider { store.set(provider, forKey: PlaybackSettings.legacyDefaultProviderKey) }

        let settings = PlaybackSettings(suiteName: suite)
        #expect(settings.askDefaultAnswerer == legacy.expectedDefault)
        #expect(settings.askAppleServersOn == legacy.expectedServersOn)
        #expect(settings.askAppleServersAgreed == legacy.expectedServersOn,
                "a reader who turned the servers on before is not asked again")
        #expect(store.object(forKey: PlaybackSettings.legacyAppleServersByDefaultKey) == nil)
        #expect(store.object(forKey: PlaybackSettings.legacyDefaultProviderKey) == nil)

        // A second launch changes nothing, and a reader who has since turned
        // the servers off stays off.
        settings.askAppleServersOn = false
        let relaunched = PlaybackSettings(suiteName: suite)
        #expect(relaunched.askDefaultAnswerer == legacy.expectedDefault)
        #expect(!relaunched.askAppleServersOn)
    }

    @Test("a default this build already wrote is not overwritten by an old key")
    func migrationKeepsANewDefault() {
        let suite = "test.\(UUID().uuidString)"
        defer { Self.clean(suite) }
        let store = UserDefaults(suiteName: suite)!
        store.set("device", forKey: "issa.ask.defaultAnswerer")
        store.set("openai", forKey: PlaybackSettings.legacyDefaultProviderKey)
        #expect(PlaybackSettings(suiteName: suite).askDefaultAnswerer == "device")
    }

    @Test("a reader who never chose has nothing stored, and Apple's servers off")
    func freshInstall() {
        let (settings, suite) = Self.settings()
        defer { Self.clean(suite) }
        #expect(settings.askDefaultAnswerer == nil)
        #expect(!settings.askAppleServersOn)
        #expect(!settings.askAppleServersAgreed)
        #expect(settings.askProvidersOff.isEmpty)
        #expect(!settings.askSetupNudgeDismissed)
    }

    @Test("every new setting is what a relaunch restores")
    func persistence() {
        let (settings, suite) = Self.settings()
        defer { Self.clean(suite) }
        settings.askDefaultAnswerer = "anthropic"
        settings.askAppleServersOn = true
        settings.askAppleServersAgreed = true
        settings.askProvidersOff = ["openai"]
        settings.askSetupNudgeDismissed = true
        let relaunched = PlaybackSettings(suiteName: suite)
        #expect(relaunched.askDefaultAnswerer == "anthropic")
        #expect(relaunched.askAppleServersOn)
        #expect(relaunched.askAppleServersAgreed)
        #expect(relaunched.askProvidersOff == ["openai"])
        #expect(relaunched.askSetupNudgeDismissed)
    }

    // MARK: - Offered, and in what order

    struct Case: Sendable, CustomTestStringConvertible {
        var deviceSupported: Bool
        var serversOn: Bool
        var cloudOffered: Bool
        var registered: [ProviderKind]
        var off: [String]
        var offered: [AskAnswerer]
        var testDescription: String {
            "device \(deviceSupported), servers \(serversOn)/\(cloudOffered), \(registered.map(\.rawValue)) off \(off)"
        }
    }

    nonisolated static let cases: [Case] = [
        // Nothing connected.
        Case(deviceSupported: true, serversOn: false, cloudOffered: true, registered: [], off: [], offered: [.device]),
        Case(deviceSupported: true, serversOn: true, cloudOffered: true, registered: [], off: [], offered: [.device, .cloud]),
        // On, but this device or build cannot reach the servers.
        Case(deviceSupported: true, serversOn: true, cloudOffered: false, registered: [], off: [], offered: [.device]),
        // A device that cannot run Apple Intelligence offers neither.
        Case(deviceSupported: false, serversOn: true, cloudOffered: true, registered: [], off: [], offered: []),
        // Providers, always OpenAI before Anthropic before OpenAI-compatible whatever order they came in.
        Case(deviceSupported: true, serversOn: true, cloudOffered: true, registered: [.openAICompatible, .anthropic, .openAI], off: [],
             offered: [.device, .cloud, .openAI, .anthropic, .openAICompatible]),
        Case(deviceSupported: true, serversOn: true, cloudOffered: true, registered: [.anthropic, .openAI], off: [],
             offered: [.device, .cloud, .openAI, .anthropic]),
        Case(deviceSupported: true, serversOn: false, cloudOffered: true, registered: [.anthropic], off: [],
             offered: [.device, .anthropic]),
        // One switched off.
        Case(deviceSupported: true, serversOn: false, cloudOffered: true, registered: [.anthropic, .openAI],
             off: ["anthropic"], offered: [.device, .openAI]),
        Case(deviceSupported: false, serversOn: false, cloudOffered: false, registered: [.anthropic, .openAI],
             off: ["openai"], offered: [.anthropic]),
        // Both switched off, on a device that cannot answer: nowhere.
        Case(deviceSupported: false, serversOn: false, cloudOffered: false, registered: [.openAI],
             off: ["openai"], offered: []),
        // A name in the off list that is not connected changes nothing.
        Case(deviceSupported: true, serversOn: false, cloudOffered: true, registered: [.openAI],
             off: ["anthropic"], offered: [.device, .openAI]),
    ]

    @Test("the places offered, in order", arguments: cases)
    func offered(_ test: Case) {
        #expect(AskDefaults.offered(
            registered: test.registered, providersOff: test.off, deviceSupported: test.deviceSupported,
            appleServersOn: test.serversOn, cloudOffered: test.cloudOffered,
        ) == test.offered)
    }

    // MARK: - The default

    @Test("the stored default while it is on; otherwise the first place offered")
    func defaultRule() {
        let all: [AskAnswerer] = [.device, .cloud, .openAI, .anthropic]
        #expect(AskDefaults.defaultAnswerer(stored: nil, offered: all) == .device)
        #expect(AskDefaults.defaultAnswerer(stored: "cloud", offered: all) == .cloud)
        #expect(AskDefaults.defaultAnswerer(stored: "openai", offered: all) == .openAI)
        #expect(AskDefaults.defaultAnswerer(stored: "anthropic", offered: all) == .anthropic)
        // Off, not connected, or a name nothing knows: the fallback.
        #expect(AskDefaults.defaultAnswerer(stored: "anthropic", offered: [.device, .openAI]) == .device)
        #expect(AskDefaults.defaultAnswerer(stored: "cloud", offered: [.device]) == .device)
        #expect(AskDefaults.defaultAnswerer(stored: "mistral", offered: all) == .device)
        // No device: the first provider the reader added that is on, not the
        // first listed; nothing at all: nowhere.
        #expect(AskDefaults.defaultAnswerer(stored: "device", offered: [.openAI, .anthropic]) == .openAI)
        #expect(AskDefaults.defaultAnswerer(
            stored: nil, offered: [.openAI, .anthropic], registered: [.anthropic, .openAI]) == .anthropic)
        #expect(AskDefaults.defaultAnswerer(
            stored: nil, offered: [.openAI], registered: [.anthropic, .openAI]) == .openAI,
            "the first added is switched off: the next")
        #expect(AskDefaults.defaultAnswerer(stored: nil, offered: []) == nil)
    }

    @Test("lists put the default first, then the rest in order")
    func defaultFirst() {
        let all: [AskAnswerer] = [.device, .cloud, .openAI, .anthropic]
        #expect(AskDefaults.defaultFirst(all, default: .openAI) == [.openAI, .device, .cloud, .anthropic])
        #expect(AskDefaults.defaultFirst(all, default: .device) == all)
        #expect(AskDefaults.defaultFirst(all, default: nil) == all)
        #expect(AskDefaults.defaultFirst([.device], default: .anthropic) == [.device])
    }

    @Test("a stored value names each place, and only those")
    func settingsValues() {
        for answerer in AskAnswerer.allCases {
            #expect(AskDefaults.answerer(settingsValue: AskDefaults.settingsValue(answerer)) == answerer)
        }
        #expect(AskDefaults.settingsValue(.openAI) == ProviderKind.openAI.rawValue)
        #expect(AskDefaults.answerer(settingsValue: nil) == nil)
        #expect(AskDefaults.answerer(settingsValue: "openAI") == nil, "the provider's raw name, not the case's")
    }

    // MARK: - Turning things off and on

    @Test("turning off the default falls back, and turning it on again restores it")
    func turningOffTheDefault() {
        let (settings, suite) = Self.settings()
        defer { Self.clean(suite) }
        let registered: [ProviderKind] = [.openAI, .anthropic]
        func start() -> AskAnswerer? {
            AskDefaults.defaultAnswerer(
                stored: settings.askDefaultAnswerer,
                offered: AskDefaults.offered(
                    settings: settings, registered: registered, deviceSupported: true, cloudOffered: true,
                ),
            )
        }
        AskDefaults.setDefault(.anthropic, settings: settings)
        #expect(start() == .anthropic)
        AskDefaults.setProvider(.anthropic, on: false, settings: settings)
        #expect(start() == .device)
        #expect(AskDefaults.switchedOff(registered: registered, providersOff: settings.askProvidersOff) == [.anthropic])
        AskDefaults.setProvider(.anthropic, on: true, settings: settings)
        #expect(start() == .anthropic)
        #expect(settings.askProvidersOff.isEmpty)

        // Apple's servers, the same way.
        settings.askAppleServersOn = true
        AskDefaults.setDefault(.cloud, settings: settings)
        #expect(start() == .cloud)
        settings.askAppleServersOn = false
        #expect(start() == .device)
    }

    @Test("switching a provider off twice lists it once")
    func switchingIsIdempotent() {
        let (settings, suite) = Self.settings()
        defer { Self.clean(suite) }
        AskDefaults.setProvider(.openAI, on: false, settings: settings)
        AskDefaults.setProvider(.openAI, on: false, settings: settings)
        #expect(settings.askProvidersOff == ["openai"])
    }

    @Test("signing out of the default clears it, and forgets its switch")
    func removingTheDefault() {
        let (settings, suite) = Self.settings()
        defer { Self.clean(suite) }
        AskDefaults.setDefault(.openAI, settings: settings)
        AskDefaults.setProvider(.openAI, on: false, settings: settings)
        AskDefaults.providerRemoved(.openAI, settings: settings)
        #expect(settings.askDefaultAnswerer == nil)
        #expect(settings.askProvidersOff.isEmpty)

        // Another provider's default is not touched.
        AskDefaults.setDefault(.anthropic, settings: settings)
        AskDefaults.providerRemoved(.openAI, settings: settings)
        #expect(settings.askDefaultAnswerer == "anthropic")
    }

    @Test("a provider just connected is on, and the default only when asked")
    func connecting() {
        let (settings, suite) = Self.settings()
        defer { Self.clean(suite) }
        settings.askProvidersOff = ["anthropic"]
        AskDefaults.providerConnected(.anthropic, makeDefault: false, settings: settings)
        #expect(settings.askProvidersOff.isEmpty)
        #expect(settings.askDefaultAnswerer == nil)
        AskDefaults.providerConnected(.openAI, makeDefault: true, settings: settings)
        #expect(settings.askDefaultAnswerer == "openai")
    }

    @Test("Ask is offered on a device without Apple Intelligence only while a provider is on")
    func providerOn() {
        #expect(!AskDefaults.hasProviderOn(registered: [], providersOff: []))
        #expect(AskDefaults.hasProviderOn(registered: [.openAI], providersOff: []))
        #expect(!AskDefaults.hasProviderOn(registered: [.openAI], providersOff: ["openai"]))
        #expect(AskDefaults.hasProviderOn(registered: [.openAI, .anthropic], providersOff: ["openai"]))
    }
}
