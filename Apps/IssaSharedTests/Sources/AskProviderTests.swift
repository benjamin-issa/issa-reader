import Foundation
import IssaAsk
import IssaCore
import Testing

@testable import IssaReader_iOS

/// A reader's own Anthropic or OpenAI key: where a question goes, and where it
/// must not.
///
/// One scripted model per place — the device, Apple's servers, and each
/// provider — so every test says which one was reached. The keys live in
/// memory; nothing here touches the Keychain or a network.
@Suite("A reader's own AI key")
@MainActor
struct AskProviderTests {
    final class MemoryKeychain: TokenPersisting, @unchecked Sendable {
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

    @MainActor
    final class Rig {
        let coordinator: AskCoordinator
        let device: ScriptedAnswerModel
        let cloud: ScriptedAnswerModel
        var providers: [ProviderKind: ScriptedAnswerModel] = [:]
        /// Every model the coordinator built for a key, in order: (provider, model id, key, baseURL).
        var built: [(ProviderKind, String, String, URL?)] = []
        let keychain: MemoryKeychain
        let directory: URL
        let suite: String

        init(
            deviceReady: Bool = true,
            providerTurns: [ProviderKind: [ScriptedAnswerModel.Turn]] = [:],
        ) throws {
            directory = URL.temporaryDirectory.appending(path: "issa-ask-provider-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let (defaults, suite) = SharedFixtures.scratchDefaults()
            self.suite = suite
            device = ScriptedAnswerModel(turns: [.answer("On the device: a rabbit.\nSources: 1")])
            cloud = ScriptedAnswerModel(turns: [.answer("On the server: a rabbit.\nSources: 1")], contextSize: 32_768)
            keychain = MemoryKeychain()
            let keys = AIKeys(keychain: keychain, defaults: defaults)
            for kind in ProviderKind.allCases {
                providers[kind] = ScriptedAnswerModel(
                    // Lowercase: a capitalised "Anthropic" is a name the book never
                    // used, and the engine's spoiler guard would withhold it.
                    turns: providerTurns[kind] ?? [.answer("via \(kind.rawValue): Alice followed a white rabbit.\nSources: 1")],
                    contextSize: 200_000,
                )
            }
            var builder: ((ProviderKind, ProviderModel, String, URL?) -> any AnswerModel)!
            coordinator = AskCoordinator(
                store: AskIndexStore(directory: directory),
                model: device,
                cloudModel: cloud,
                cloudAvailability: { .available(CloudQuota(isLimitReached: false, isApproachingLimit: false, resetDate: nil)) },
                notifier: nil,
                defaults: defaults,
                keys: keys,
                providerModel: { kind, model, key, baseURL in builder(kind, model, key, baseURL) },
                catalog: { _, _, _ in [] },
                deviceAvailability: { deviceReady ? .available : .unsupportedDevice },
            )
            builder = { [unowned self] kind, model, key, baseURL in
                built.append((kind, model.id, key, baseURL))
                return providers[kind]!
            }
        }

        func register(_ kind: ProviderKind, model id: String = "model-a") {
            coordinator.keys.register(
                kind, key: "key-\(kind.rawValue)",
                model: ProviderModel(id: id, displayName: "Model \(id)", contextSize: 200_000),
            )
        }

        func ask(_ answerer: AskAnswerer) async throws -> AskJob {
            let job = try #require(coordinator.ask(
                "What did Alice follow?", source: try AskCoordinatorTests.source(),
                boundary: AskCoordinatorTests.boundary(), answerer: answerer,
            ))
            await job.task?.value
            return job
        }

        func cleanUp() { AskCoordinatorTests.cleanUp(directory, suite) }
    }

    static func text(_ job: AskJob) -> String? {
        if case let .answered(answer) = job.state { return answer.text }
        return nil
    }

    // MARK: - Routing

    @Test("a ChatGPT sign-in that is not on this device is asked for again, not a key")
    func missingSignInIsNotCalledAKey() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let session = OpenAIOAuthSession(
            accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture,
            clientID: "oaiapp_test", hostID: "urn:uuid:test",
        )
        #expect(rig.coordinator.keys.registerOAuth(
            .openAI, session: session,
            model: ProviderModel(id: "model-a", displayName: "Model model-a", contextSize: 200_000),
        ))
        // What a restore from backup leaves: the registration, which travels,
        // and no session, which is kept on one device only.
        rig.keychain.delete(account: "openai.oauth")

        let job = try await rig.ask(.openAI)
        guard case let .failed(failure) = job.state else {
            Issue.record("expected a failure, got \(job.state)")
            return
        }
        let said = failure.message(deviceNoun: "iPhone", answerer: .openAI, chatGPTPlan: job.usesChatGPTPlan)
        #expect(job.usesChatGPTPlan)
        #expect(said.contains("ChatGPT sign-in"))
        #expect(said.contains("Sign in again"))
        #expect(!said.localizedCaseInsensitiveContains("key"))
        #expect(await rig.providers[.openAI]!.received.isEmpty)

        // A key that has gone is still asked for as a key.
        #expect(AskCoordinator.missingCredential(for: .anthropic, chatGPTPlan: false, device: "iPhone")
            == "Add your Anthropic key in Settings › Ask AI to ask Anthropic.")
    }

    @Test("without a key, a question for a provider is not sent anywhere")
    func noKeyNoSend() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let job = try await rig.ask(.anthropic)
        guard case let .failed(failure) = job.state else {
            Issue.record("expected a failure, got \(job.state)")
            return
        }
        #expect(failure.message(deviceNoun: "iPhone", answerer: .anthropic).contains("Settings › Ask AI"))
        #expect(await rig.device.received.isEmpty)
        #expect(await rig.cloud.received.isEmpty)
        #expect(await rig.providers[.anthropic]!.received.isEmpty)
        #expect(rig.built.isEmpty)
    }

    @Test("a question sent to the reader's provider reaches it, with its key, and nothing else")
    func providerWhenChosen() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.register(.anthropic)
        let job = try await rig.ask(.anthropic)
        #expect(job.answeredBy == .anthropic)
        #expect(Self.text(job)?.hasPrefix("via anthropic") == true)
        #expect(job.providerModelName == "Model model-a")
        #expect(rig.built.count == 1)
        #expect(rig.built.first?.2 == "key-anthropic")
        let received = try #require(await rig.providers[.anthropic]!.received.first)
        #expect(received.options.maximumResponseTokens == AskProfile.provider().responseTokens)
        #expect(await rig.device.received.isEmpty, "the device was not chosen")
        #expect(await rig.cloud.received.isEmpty, "Apple's servers were not chosen")
    }

    @Test("each provider gets its own question — OpenAI's row as well as the first")
    func eachProviderByIdentity() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.register(.anthropic)
        rig.register(.openAI)
        let job = try await rig.ask(.openAI)
        #expect(Self.text(job)?.hasPrefix("via openai") == true)
        #expect(await rig.providers[.openAI]!.received.count == 1)
        #expect(await rig.providers[.anthropic]!.received.isEmpty)
        #expect(rig.built.map(\.0) == [.openAI])
        #expect(rig.built.first?.2 == "key-openai")
    }

    @Test("a provider that fails says why, and the device is not asked behind the reader's back")
    func failureIsNotFallenBackFrom() async throws {
        let rig = try Rig(providerTurns: [.anthropic: [ScriptedAnswerModel.Turn(failure: AskFailure.outOfCredit)]])
        defer { rig.cleanUp() }
        rig.register(.anthropic)
        let job = try await rig.ask(.anthropic)
        guard case .failed(.outOfCredit) = job.state else {
            Issue.record("expected out of credit, got \(job.state)")
            return
        }
        #expect(job.answeredBy == .anthropic)
        #expect(AskFailure.outOfCredit.offersDeviceInstead)
        #expect(await rig.device.received.isEmpty, "no silent switch to the device")
    }

    @Test("changing the model builds a new one; asking again with the same reuses it")
    func modelChangeRebuilds() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.register(.anthropic, model: "model-a")
        _ = try await rig.ask(.anthropic)
        _ = try await rig.ask(.anthropic)
        #expect(rig.built.map(\.1) == ["model-a"])
        rig.coordinator.keys.choose(
            ProviderModel(id: "model-b", displayName: "Model B", contextSize: 200_000), for: .anthropic,
        )
        _ = try await rig.ask(.anthropic)
        #expect(rig.built.map(\.1) == ["model-a", "model-b"])
    }

    @Test("a replaced key is used at once, even with the same model")
    func replacedKeyTakesEffect() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.register(.anthropic, model: "model-a")
        _ = try await rig.ask(.anthropic)
        rig.coordinator.keys.register(
            .anthropic, key: "key-replaced",
            model: ProviderModel(id: "model-a", displayName: "Model model-a", contextSize: 200_000),
        )
        _ = try await rig.ask(.anthropic)
        #expect(rig.built.map(\.2) == ["key-anthropic", "key-replaced"])
    }

    @Test("a device whose Apple Intelligence is off or downloading keeps the reader's device default")
    func notReadyIsNotUnsupported() throws {
        let (_, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = PlaybackSettings(suiteName: suite)
        let offered = AskDefaults.offered(
            settings: settings, registered: [.anthropic], deviceSupported: true, cloudOffered: false,
        )
        #expect(AskDefaults.defaultAnswerer(stored: settings.askDefaultAnswerer, offered: offered) == .device,
                "a question goes to a provider only because the reader chose it")
        #expect(AskDefaults.supported(.modelDownloading) && AskDefaults.supported(.appleIntelligenceOff))
        #expect(!AskDefaults.supported(.unsupportedDevice))
    }

    @Test("removing the OpenAI key leaves the Anthropic one, and OpenAI can no longer be asked")
    func removeSecondKey() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.register(.anthropic)
        rig.register(.openAI)
        rig.coordinator.keys.remove(.openAI)
        #expect(rig.coordinator.keys.registered == [.anthropic])
        #expect(rig.keychain.read(account: "openai") == nil)
        #expect(rig.keychain.read(account: "anthropic") == "key-anthropic")
        let job = try await rig.ask(.openAI)
        guard case .failed = job.state else {
            Issue.record("OpenAI was asked after its key was removed")
            return
        }
        #expect(await rig.providers[.openAI]!.received.isEmpty)
    }

    // MARK: - Signing in to ChatGPT again

    private static let modelA = ProviderModel(id: "model-a", displayName: "Model model-a", contextSize: 200_000)

    /// A sign-in good for long enough that nothing asks OpenAI to renew it.
    /// Every one has the same client and host, as a second sign-in on one
    /// device does.
    private static func signIn(_ token: String) -> OpenAIOAuthSession {
        OpenAIOAuthSession(
            accessToken: token, refreshToken: "refresh-\(token)", expiresAt: .distantFuture,
            clientID: "oaiapp_test", hostID: "urn:uuid:test",
        )
    }

    @Test("signing in to ChatGPT again uses the new sign-in's tokens, with the same client and model")
    func reSignInUsesItsOwnTokens() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let keys = rig.coordinator.keys
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("first"), model: Self.modelA))
        #expect(try await rig.coordinator.validToken(for: .openAI) == "first")

        // As the consent screen saves it: straight to the key store, with the
        // model the reader had before.
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("second"), model: Self.modelA))
        #expect(try await rig.coordinator.validToken(for: .openAI) == "second")
        // And asked for again, it is the same sign-in still.
        #expect(try await rig.coordinator.validToken(for: .openAI) == "second")

        // Signed out and in again: the sign-in of before is not what answers.
        // (Through the key store, which is what `removeKey` calls once it has
        // asked OpenAI to revoke the session; a test asks OpenAI nothing.)
        keys.remove(.openAI)
        #expect(try await rig.coordinator.validToken(for: .openAI) == nil)
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("third"), model: Self.modelA))
        #expect(try await rig.coordinator.validToken(for: .openAI) == "third")
    }

    @Test("tokens renewed for a sign-in that has since been replaced are not written over the new one")
    func staleRenewalIsNotSaved() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let keys = rig.coordinator.keys
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("first"), model: Self.modelA))
        let first = keys.credentialGeneration(for: .openAI)

        // Its own renewal is kept, and renewing is not a new credential.
        keys.updateOAuthSession(Self.signIn("first-renewed"), for: .openAI, generation: first)
        #expect(keys.oauthSession(for: .openAI)?.accessToken == "first-renewed")
        #expect(keys.credentialGeneration(for: .openAI) == first)
        // Nor is another model for the same sign-in.
        keys.choose(ProviderModel(id: "model-b", displayName: "Model B", contextSize: 200_000), for: .openAI)
        #expect(keys.credentialGeneration(for: .openAI) == first)

        // Signed in again: a renewal of the first sign-in, landing late, is dropped.
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("second"), model: Self.modelA))
        let second = keys.credentialGeneration(for: .openAI)
        #expect(second != first)
        keys.updateOAuthSession(Self.signIn("first-renewed-again"), for: .openAI, generation: first)
        #expect(keys.oauthSession(for: .openAI)?.accessToken == "second")
        #expect(keys.credentialGeneration(for: .anthropic) == 0, "one provider's sign-in is not another's")

        // Signed out, then a key: each is a credential of its own.
        keys.remove(.openAI)
        let removed = keys.credentialGeneration(for: .openAI)
        #expect(removed != second)
        keys.updateOAuthSession(Self.signIn("second-renewed"), for: .openAI, generation: second)
        #expect(rig.keychain.read(account: "openai.oauth") == nil, "a renewal does not bring back a sign-out")
        #expect(keys.register(.openAI, key: "key-openai", model: Self.modelA))
        #expect(keys.credentialGeneration(for: .openAI) != removed)
    }

    // MARK: - The client ID a sign-in sends

    @Test("two sign-ins in a row that sent the saved client ID and heard nothing back forget it")
    func unansweredSignInsForgetTheClientID() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let keys = rig.coordinator.keys
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("first"), model: Self.modelA))
        #expect(keys.openAIClientID() == "oaiapp_test")

        // One page the reader closed is a reader who changed their mind.
        keys.signInFailed(.cancelled, sentSavedClientID: true)
        #expect(keys.openAIClientID() == "oaiapp_test")
        // An answer of any kind, even a refusal, says OpenAI knows the client:
        // the count starts again.
        keys.signInFailed(.providerError(code: "access_denied", description: nil), sentSavedClientID: true)
        keys.signInFailed(.cancelled, sentSavedClientID: true)
        #expect(keys.openAIClientID() == "oaiapp_test")
        keys.signInWasAnswered()
        keys.signInFailed(.cancelled, sentSavedClientID: true)
        #expect(keys.openAIClientID() == "oaiapp_test")
        // A page that never opened says nothing either way.
        keys.signInFailed(.couldNotOpenBrowser("no window"), sentSavedClientID: true)
        keys.signInFailed(.couldNotStartListener, sentSavedClientID: true)
        #expect(keys.openAIClientID() == "oaiapp_test")

        // The second in a row: OpenAI's own page is refusing the client, and
        // the next sign-in registers afresh.
        keys.signInFailed(.cancelled, sentSavedClientID: true)
        #expect(keys.openAIClientID() == nil)

        // With no saved ID sent there is nothing to forget, and no count kept:
        // one closed page after the next ID is saved is still only one.
        keys.signInFailed(.cancelled, sentSavedClientID: false)
        keys.signInFailed(.cancelled, sentSavedClientID: false)
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("again"), model: Self.modelA))
        keys.signInFailed(.cancelled, sentSavedClientID: true)
        #expect(keys.openAIClientID() == "oaiapp_test")
        // Saving an ID starts the count again as well.
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("once more"), model: Self.modelA))
        keys.signInFailed(.cancelled, sentSavedClientID: true)
        #expect(keys.openAIClientID() == "oaiapp_test")
        keys.signInFailed(.cancelled, sentSavedClientID: true)
        #expect(keys.openAIClientID() == nil)
    }

    @Test("OpenAI saying it does not know the client forgets the ID at once; so does signing out")
    func refusedClientAndSignOutForgetTheClientID() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let keys = rig.coordinator.keys
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("first"), model: Self.modelA))

        // Any other refusal keeps it.
        keys.signInFailed(.providerError(code: "access_denied", description: nil), sentSavedClientID: true)
        keys.signInFailed(.tokenExchangeFailed(status: 500), sentSavedClientID: true)
        #expect(keys.openAIClientID() == "oaiapp_test")
        keys.signInFailed(.providerError(code: "invalid_client", description: nil), sentSavedClientID: true)
        #expect(keys.openAIClientID() == nil)

        // Signing out revokes the session, and with it perhaps the client.
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("second"), model: Self.modelA))
        #expect(keys.openAIClientID() == "oaiapp_test")
        keys.remove(.openAI)
        #expect(keys.openAIClientID() == nil)

        // Removing a key is not signing out of anything: another provider's
        // key going leaves the ID where it was.
        #expect(keys.registerOAuth(.openAI, session: Self.signIn("third"), model: Self.modelA))
        rig.register(.anthropic)
        keys.remove(.anthropic)
        #expect(keys.openAIClientID() == "oaiapp_test")
    }

    // MARK: - Where a question starts

    @Test("a new question starts on the device unless the reader set a default")
    func defaults() throws {
        let (_, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = PlaybackSettings(suiteName: suite)
        let both: [ProviderKind] = [.anthropic, .openAI]
        func start(_ registered: [ProviderKind] = both) -> AskAnswerer? {
            AskDefaults.defaultAnswerer(
                stored: settings.askDefaultAnswerer,
                offered: AskDefaults.offered(
                    settings: settings, registered: registered, deviceSupported: true, cloudOffered: true,
                ),
            )
        }
        #expect(start() == .device)
        settings.askAppleServersOn = true
        AskDefaults.setDefault(.cloud, settings: settings)
        #expect(start() == .cloud)
        AskDefaults.setDefault(.openAI, settings: settings)
        #expect(start() == .openAI)
        // A default naming a provider whose key has gone is passed over.
        #expect(start([.anthropic]) == .device)
    }

    @Test("on a device that cannot answer, a key is what answers: the first added")
    func noDeviceModel() async throws {
        let (_, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = PlaybackSettings(suiteName: suite)
        settings.askAppleServersOn = true
        let offered = AskDefaults.offered(
            settings: settings, registered: [.anthropic, .openAI], deviceSupported: false, cloudOffered: true,
        )
        #expect(AskDefaults.defaultAnswerer(stored: nil, offered: offered, registered: [.anthropic, .openAI])
            == .anthropic, "the first added, as before the default could be chosen")
        #expect(offered == [.openAI, .anthropic],
                "neither the device nor Apple's servers are offered where the device cannot run Apple Intelligence")

        let rig = try Rig(deviceReady: false)
        defer { rig.cleanUp() }
        #expect(!rig.coordinator.canAsk(deviceReady: false, providersOff: []))
        rig.register(.anthropic)
        #expect(rig.coordinator.canAsk(deviceReady: false, providersOff: []))
        #expect(!rig.coordinator.canAsk(deviceReady: false, providersOff: ["anthropic"]),
                "a provider switched off brings nothing")
    }

    @Test("getting ready never warms an unready device model or contacts a provider")
    func preparingSendsNothing() async throws {
        let rig = try Rig(deviceReady: false)
        defer { rig.cleanUp() }
        rig.register(.anthropic)
        let source = try AskCoordinatorTests.source()
        rig.coordinator.prepare(source: source)
        await rig.coordinator.warmUp(for: source.bookUUID)?.value
        #expect(await rig.device.prewarmCount == 0)
        #expect(rig.built.isEmpty, "no provider model was even built")
        #expect(await rig.providers[.anthropic]!.received.isEmpty)
    }

    @Test("a registration restored from a backup without its key is not a key")
    func registrationWithoutKey() throws {
        let (store, suite) = SharedFixtures.scratchDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let first = MemoryKeychain()
        let keys = AIKeys(keychain: first, defaults: store)
        keys.register(.anthropic, key: "k", model: ProviderModel(id: "m", displayName: "M", contextSize: 1))
        // Another device: the same defaults, an empty Keychain.
        let restored = AIKeys(keychain: MemoryKeychain(), defaults: store)
        #expect(!restored.hasAny)
        #expect(restored.key(for: .anthropic) == nil)
    }

    // MARK: - The model a connection starts on

    /// The sweep draws the "Choose a model" page from the fixture's lists, so
    /// they have to be lists the real catalogue could have returned: led by
    /// the model a new connection starts on. For OpenAI that is the newest
    /// Terra, where it was Sol.
    @Test("the UI fixture's lists lead with the model a new connection starts on")
    func fixtureListsLeadWithThePreferredModel() throws {
        for kind in ProviderKind.allCases {
            let models = try #require(AskProviderFixture.models[kind])
            #expect(kind.preferredModel(among: models) == models.first, "\(kind.rawValue)")
        }
        #expect(AskProviderFixture.models[.openAI]?.first?.id == "gpt-6.1-terra")
        #expect(AskProviderFixture.models[.anthropic]?.first?.id == "claude-opus-5-5")
    }

    /// And the OpenAI one has to put both halves of that page on screen: the
    /// short list of tested models, and the row the rest are folded under.
    /// With only tested models in it, as it had, the sweep never drew the row.
    @Test("the UI fixture's OpenAI list has tested models and others")
    func fixtureListExercisesBothGroups() throws {
        let models = try #require(AskProviderFixture.models[.openAI])
        let groups = ProviderKind.openAI.modelGroups(
            for: models, chosen: ProviderKind.openAI.preferredModel(among: models))
        #expect(groups.shown.map(\.id) == ["gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-astra", "gpt-6-luna"])
        #expect(Set(groups.shown.map(\.id)) == ProviderKind.openAI.testedModelIDs)
        #expect(groups.others.map(\.id) == ["gpt-5.6-terra", "gpt-5.6-sol", "gpt-4.1-mini", "gpt-4o"])
        #expect(!groups.othersStartOpen)
        // The rows the sweep presses, by name: a middle one of the folded.
        #expect(groups.others[2].id == "gpt-4.1-mini")
    }

    /// Readers who are already connected keep the model they chose. Replace
    /// Key and Sign In Again ticked the preferred model, and the button
    /// stored whatever was ticked: a reader on Sol was moved to the newest
    /// Terra without a word.
    @Test("a key replaced or a sign-in made again starts on the account's own model while it is listed")
    func aConnectedReaderKeepsTheirModel() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let listed = ["gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-astra", "gpt-6-luna", "gpt-4o", "gpt-4.1-mini"]
            .map { ProviderModel(id: $0, displayName: $0, contextSize: 200_000) }
        let keys = rig.coordinator.keys
        func ticked(_ models: [ProviderModel]) -> String? {
            ProviderKind.openAI.startingModel(among: models, stored: keys.storedModel(for: .openAI))?.id
        }

        #expect(ticked(listed) == "gpt-6.1-terra", "a new connection starts on the preferred model")

        rig.register(.openAI, model: "gpt-6.2-sol")
        #expect(ticked(listed) == "gpt-6.2-sol")
        #expect(ticked(listed.filter { $0.id != "gpt-6.2-sol" }) == "gpt-6.1-terra",
                "a model the provider no longer lists cannot be kept")

        // A ChatGPT sign-in made again is the same account, and so is a key
        // for it: one model per provider, whichever way in.
        let session = OpenAIOAuthSession(
            accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture,
            clientID: "oaiapp_test", hostID: "urn:uuid:test",
        )
        #expect(keys.registerOAuth(
            .openAI, session: session,
            model: ProviderModel(id: "gpt-6-luna", displayName: "Luna", contextSize: 200_000)))
        #expect(ticked(listed) == "gpt-6-luna")

        // A middle row of the folded ones: kept, and the fold opens on it.
        rig.register(.openAI, model: "gpt-4o")
        let kept = ProviderKind.openAI.startingModel(among: listed, stored: keys.storedModel(for: .openAI))
        #expect(kept?.id == "gpt-4o")
        #expect(ProviderKind.openAI.modelGroups(for: listed, chosen: kept).othersStartOpen)

        // An account whose key the Keychain would not give back is still the
        // reader's, and Replace Key is how they put it back.
        rig.keychain.delete(account: ProviderKind.openAI.rawValue)
        keys.refresh()
        #expect(keys.registration(for: .openAI) == nil)
        #expect(ticked(listed) == "gpt-4o")

        // And each provider's account is its own.
        let claude = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]
            .map { ProviderModel(id: $0, displayName: $0, contextSize: 200_000) }
        #expect(ProviderKind.anthropic.startingModel(
            among: claude, stored: keys.storedModel(for: .anthropic))?.id == "claude-opus-5-5")
        rig.register(.anthropic, model: "claude-sonnet-5-5")
        #expect(ProviderKind.anthropic.startingModel(
            among: claude, stored: keys.storedModel(for: .anthropic))?.id == "claude-sonnet-5-5")
    }

    @Test("the origin pill names the provider and the model, never Apple, for a key's answer")
    func pillLabels() {
        let before = AskOriginLabel.forState(.unanswered(.anthropic), providerModel: "Claude Sonnet 5.5")
        #expect(before?.phrase == "Anthropic · Claude Sonnet 5.5")
        let after = AskOriginLabel.forState(.answered(.model, .openAI), providerModel: "GPT-6.2 Sol")
        #expect(after?.phrase == "Answered by OpenAI · GPT-6.2 Sol")
        let custom = AskOriginLabel.forState(.answered(.model, .openAICompatible), providerModel: "qwen4")
        #expect(custom?.phrase == "Answered by Your AI server · qwen4")
        #expect(custom?.glyph == "server.rack")
        #expect(AskOriginLabel.forState(.answered(.withheld, .anthropic)) == nil)
    }

    @Test("an OpenAI-compatible server works without an API key and passes its base URL")
    func openAICompatibleKeylessAndKeyed() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let url = URL(string: "http://127.0.0.1:11434/v1/")!
        let model = ProviderModel(id: "qwen3:32b", displayName: "qwen3:32b", contextSize: 32_768)
        #expect(rig.coordinator.keys.registerOpenAICompatible(baseURL: url, key: nil, model: model))
        #expect(rig.coordinator.keys.registration(for: .openAICompatible)?.authMethod == .noKey)
        #expect(rig.keychain.read(account: ProviderKind.openAICompatible.rawValue) == nil)

        let job = try await rig.ask(.openAICompatible)
        #expect(job.answeredBy == .openAICompatible)
        #expect(rig.built.count == 1)
        #expect(rig.built.first?.0 == .openAICompatible)
        #expect(rig.built.first?.2 == "")
        #expect(rig.built.first?.3 == url)

        // Updating to a keyed remote server rebuilds with the new URL and key.
        let remoteURL = URL(string: "https://openrouter.ai/api/v1/")!
        #expect(rig.coordinator.keys.registerOpenAICompatible(baseURL: remoteURL, key: "or-key-123", model: model))
        #expect(rig.coordinator.keys.registration(for: .openAICompatible)?.authMethod == .apiKey)
        _ = try await rig.ask(.openAICompatible)
        #expect(rig.built.count == 2)
        #expect(rig.built[1].2 == "or-key-123")
        #expect(rig.built[1].3 == remoteURL)
    }
}
