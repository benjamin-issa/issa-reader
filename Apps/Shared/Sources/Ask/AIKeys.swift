#if !os(tvOS)
import Foundation
import IssaAsk
import IssaCore
import Observation

/// The reader's own AI keys: which providers they registered, with which model.
///
/// Opt-in. Nothing here exists until a reader adds a key or signs in, in
/// Settings › Ask AI, and agrees to the screen that says what will be sent,
/// and to whom.
///
/// - **The key is in the Keychain, on this device only**
///   (`AfterFirstUnlockThisDeviceOnly`, under its own service). It is never
///   synced, never in a backup, never in the defaults, never logged.
/// - **The registration — provider, model, when — is in the defaults**, which
///   do travel in a backup. So a provider counts as registered only while its
///   key is in the Keychain: a backup restored to another device brings the
///   registration and not the key, and that device has no key.
/// - **Removed only by the reader**, or with the app (`InstallMarker` purges
///   this service on a fresh install). Signing out of the server does not
///   touch it: the key is the reader's account with the provider, not with
///   the server.
@Observable
@MainActor
final class AIKeys {
    enum AuthMethod: String, Codable, Hashable, Sendable {
        case apiKey
        case chatGPTOAuth
        case noKey
    }

    struct Registration: Codable, Hashable, Sendable {
        var kind: ProviderKind
        var model: ProviderModel
        var added: Date
        var authMethod: AuthMethod
        /// Base API URL for `.openAICompatible` servers; nil for fixed-endpoint providers.
        var baseURL: URL?
        /// Optional `reasoning_effort` override for `.openAICompatible` servers.
        var thinking: OpenAICompatibleThinking

        init(
            kind: ProviderKind,
            model: ProviderModel,
            added: Date,
            authMethod: AuthMethod = .apiKey,
            baseURL: URL? = nil,
            thinking: OpenAICompatibleThinking = .serverDefault,
        ) {
            self.kind = kind
            self.model = model
            self.added = added
            self.authMethod = authMethod
            self.baseURL = baseURL
            self.thinking = thinking
        }

        private enum CodingKeys: String, CodingKey {
            case kind, model, added, authMethod, baseURL, thinking
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try container.decode(ProviderKind.self, forKey: .kind)
            model = try container.decode(ProviderModel.self, forKey: .model)
            added = try container.decode(Date.self, forKey: .added)
            authMethod = try container.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? .apiKey
            baseURL = try container.decodeIfPresent(URL.self, forKey: .baseURL)
            thinking = try container.decodeIfPresent(OpenAICompatibleThinking.self, forKey: .thinking) ?? .serverDefault
        }
    }

    /// The Keychain service the keys live under, apart from the server's token.
    nonisolated static let service = InstallMarker.aiKeyService
    private static let registrationsKey = "issa.ask.providerKeys"
    private static let openAIHostIDKey = "issa.ask.openaiHostID"
    private static let openAIClientIDKey = "issa.ask.openaiClientID"
    /// The count of sign-ins in a row that sent the client id and heard
    /// nothing back, kept beside it.
    private static let openAIClientIDUnansweredKey = "issa.ask.openaiClientIDUnanswered"
    /// How many unanswered sign-ins in a row it takes to give a client id up.
    static let unansweredSignInLimit = 2

    private static func oauthAccount(for kind: ProviderKind) -> String {
        "\(kind.rawValue).oauth"
    }

    /// Registered providers whose key the Keychain gave back, oldest first.
    private(set) var registrations: [Registration] = []
    /// Every registration in the defaults, readable key or not. What is
    /// saved: a key the Keychain would not give up this once — before first
    /// unlock, say — is not a registration to forget for good.
    private var stored: [Registration] = []

    /// How many times each provider's credential has been registered or
    /// removed since launch. See `credentialGeneration(for:)`.
    @ObservationIgnored private var credentialChanges: [ProviderKind: Int] = [:]

    private let keychain: any TokenPersisting
    private let defaults: UserDefaults

    init(
        keychain: any TokenPersisting = KeychainStorage(service: AIKeys.service),
        defaults: UserDefaults = .standard,
    ) {
        self.keychain = keychain
        self.defaults = defaults
        stored = (defaults.data(forKey: Self.registrationsKey)
            .flatMap { try? JSONDecoder().decode([Registration].self, from: $0) } ?? [])
            .sorted { $0.added < $1.added }
        refresh()
    }

    /// Reads again which keys the Keychain has. Called when Ask or Settings
    /// opens, so a key unreadable at launch counts once it can be read.
    func refresh() {
        let readable = stored.filter { hasCredential(for: $0) }
        if readable != registrations { registrations = readable }
    }

    private func hasCredential(for registration: Registration) -> Bool {
        switch registration.authMethod {
        case .apiKey:
            if registration.kind == .openAICompatible, registration.baseURL == nil { return false }
            return keychain.read(account: registration.kind.rawValue) != nil
        case .chatGPTOAuth:
            return readOAuthSession(for: registration.kind) != nil
        case .noKey:
            return registration.kind == .openAICompatible && registration.baseURL != nil
        }
    }

    /// The providers a question can be sent to, in the order they were added.
    var registered: [ProviderKind] { registrations.map(\.kind) }

    var hasAny: Bool { !registrations.isEmpty }

    /// Every provider the reader has connected, whether or not its key could
    /// be read when last asked, in the order they were added.
    ///
    /// What the search model's rule counts (`SearchModelAutoDownload`): a key
    /// the Keychain gives back only after the first unlock is an account the
    /// reader already had, not one just connected, so `refresh()` never
    /// changes this. Only connecting and removing do.
    var connected: [ProviderKind] { stored.map(\.kind) }

    func registration(for kind: ProviderKind) -> Registration? {
        registrations.first { $0.kind == kind }
    }

    /// A registration whose key or sign-in the Keychain would not give back
    /// when last asked: the reader's to enter again. Not registered, so no
    /// question can go there; only Settings says so.
    func unreadableRegistration(for kind: ProviderKind) -> Registration? {
        guard registration(for: kind) == nil else { return nil }
        return stored.first { $0.kind == kind }
    }

    /// The key, read when a question is sent, and for the last three
    /// characters Settings shows of it. At no other time.
    func key(for kind: ProviderKind) -> String? {
        guard let reg = registration(for: kind), reg.authMethod == .apiKey else { return nil }
        return keychain.read(account: kind.rawValue)
    }

    /// The OAuth session, read from the Keychain when refreshing or sending.
    func oauthSession(for kind: ProviderKind) -> OpenAIOAuthSession? {
        guard let reg = registration(for: kind), reg.authMethod == .chatGPTOAuth else { return nil }
        return readOAuthSession(for: kind)
    }

    private func readOAuthSession(for kind: ProviderKind) -> OpenAIOAuthSession? {
        guard let raw = keychain.read(account: Self.oauthAccount(for: kind)),
              let data = raw.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(OpenAIOAuthSession.self, from: data)
    }

    /// Stable per-device host identifier (`urn:uuid:…`) for Sign in with ChatGPT.
    func openAIHostID() -> String {
        if let existing = defaults.string(forKey: Self.openAIHostIDKey), !existing.isEmpty {
            return existing
        }
        let created = "urn:uuid:\(UUID().uuidString.lowercased())"
        defaults.set(created, forKey: Self.openAIHostIDKey)
        return created
    }

    /// Previously issued `oaiapp_…` dynamic client ID, reused on re-sign-in.
    func openAIClientID() -> String? {
        defaults.string(forKey: Self.openAIClientIDKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Forgets the client ID, when OpenAI may no longer know it: the next
    /// sign-in registers afresh.
    ///
    /// It was kept for good, and sent with every sign-in. Once OpenAI stopped
    /// accepting it (the reader removed the app in ChatGPT's settings, or a
    /// sign-out's revocation ended it) every later sign-in met an error page
    /// that redirects nowhere, and only deleting the app got past it.
    func forgetOpenAIClientID() {
        defaults.removeObject(forKey: Self.openAIClientIDKey)
        defaults.removeObject(forKey: Self.openAIClientIDUnansweredKey)
    }

    /// A sign-in that sent the saved client ID ended with nothing coming back
    /// from OpenAI: the reader closed the page.
    ///
    /// A client ID OpenAI no longer knows is refused on OpenAI's own page,
    /// which redirects nowhere, so the app is never told: all it sees is a
    /// page the reader closed. One such sign-in is a reader who changed their
    /// mind. The second in a row forgets the ID (`unansweredSignInLimit`), so
    /// the next attempt registers afresh instead of meeting the same page for
    /// ever.
    func signInWentUnanswered() {
        guard openAIClientID() != nil else { return }
        let unanswered = defaults.integer(forKey: Self.openAIClientIDUnansweredKey) + 1
        if unanswered >= Self.unansweredSignInLimit {
            IssaLog.info("ask sign-in client id forgotten after unanswered sign-ins")
            forgetOpenAIClientID()
        } else {
            defaults.set(unanswered, forKey: Self.openAIClientIDUnansweredKey)
        }
    }

    /// OpenAI answered a sign-in, with a code or with a refusal, so it knows
    /// the client ID: the count starts again.
    func signInWasAnswered() {
        defaults.removeObject(forKey: Self.openAIClientIDUnansweredKey)
    }

    /// What a sign-in that did not finish says about the saved client ID.
    ///
    /// - Parameter sentSavedClientID: whether the sign-in sent a client ID
    ///   saved from an earlier one, read before it began.
    func signInFailed(_ failure: OpenAIOAuth.Failure, sentSavedClientID: Bool) {
        if failure.needsNewClient {
            // OpenAI said so itself, in its redirect.
            forgetOpenAIClientID()
        } else if failure.heardFromOpenAI {
            signInWasAnswered()
        } else if failure == .cancelled, sentSavedClientID {
            signInWentUnanswered()
        }
    }

    /// A number that changes whenever `kind`'s credential is registered or
    /// removed, and not when a sign-in's tokens are renewed.
    ///
    /// For whatever holds a credential in memory to know it has been replaced.
    /// Two ChatGPT sign-ins in a row have the same client, host and model, so
    /// nothing else tells the second from the first.
    func credentialGeneration(for kind: ProviderKind) -> Int {
        credentialChanges[kind, default: 0]
    }

    /// Saves a key the reader has agreed to use, with the model they chose.
    /// False when the Keychain refused it, and nothing is registered then.
    @discardableResult
    func register(_ kind: ProviderKind, key: String, model: ProviderModel) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, keychain.write(trimmed, account: kind.rawValue) else {
            IssaLog.error("ask key could not be saved", ["provider": kind.rawValue])
            return false
        }
        _ = keychain.delete(account: Self.oauthAccount(for: kind))
        credentialChanges[kind, default: 0] += 1
        let added = stored.first { $0.kind == kind }?.added ?? Date()
        stored.removeAll { $0.kind == kind }
        stored.append(Registration(kind: kind, model: model, added: added, authMethod: .apiKey))
        stored.sort { $0.added < $1.added }
        save()
        refresh()
        IssaLog.info("ask key registered", ["provider": kind.rawValue, "model": model.id])
        return true
    }

    /// Saves an OpenAI-compatible server registration with an optional API key.
    /// When `key` is nil or blank, no Keychain entry is stored and requests omit
    /// the `Authorization` header.
    @discardableResult
    func registerOpenAICompatible(baseURL: URL, key: String?, model: ProviderModel) -> Bool {
        let kind: ProviderKind = .openAICompatible
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let authMethod: AuthMethod
        if trimmed.isEmpty {
            _ = keychain.delete(account: kind.rawValue)
            authMethod = .noKey
        } else {
            guard keychain.write(trimmed, account: kind.rawValue) else {
                IssaLog.error("ask key could not be saved", ["provider": kind.rawValue])
                return false
            }
            authMethod = .apiKey
        }
        _ = keychain.delete(account: Self.oauthAccount(for: kind))
        credentialChanges[kind, default: 0] += 1
        let existing = stored.first { $0.kind == kind }
        let added = existing?.added ?? Date()
        let thinking = existing?.thinking ?? .serverDefault
        stored.removeAll { $0.kind == kind }
        stored.append(Registration(
            kind: kind, model: model, added: added, authMethod: authMethod, baseURL: baseURL, thinking: thinking,
        ))
        stored.sort { $0.added < $1.added }
        save()
        refresh()
        IssaLog.info("ask server registered", ["provider": kind.rawValue, "model": model.id])
        return true
    }

    /// Saves a Sign in with ChatGPT OAuth session and chosen model.
    @discardableResult
    func registerOAuth(_ kind: ProviderKind, session: OpenAIOAuthSession, model: ProviderModel) -> Bool {
        guard let data = try? JSONEncoder().encode(session),
              let encoded = String(data: data, encoding: .utf8),
              keychain.write(encoded, account: Self.oauthAccount(for: kind))
        else {
            IssaLog.error("ask oauth session could not be saved", ["provider": kind.rawValue])
            return false
        }
        _ = keychain.delete(account: kind.rawValue)
        credentialChanges[kind, default: 0] += 1
        if !session.clientID.isEmpty, session.clientID != OpenAIOAuth.dynamicClientID {
            defaults.set(session.clientID, forKey: Self.openAIClientIDKey)
            defaults.removeObject(forKey: Self.openAIClientIDUnansweredKey)
        }
        let added = stored.first { $0.kind == kind }?.added ?? Date()
        stored.removeAll { $0.kind == kind }
        stored.append(Registration(
            kind: kind,
            model: model,
            added: added,
            authMethod: .chatGPTOAuth,
        ))
        stored.sort { $0.added < $1.added }
        save()
        refresh()
        IssaLog.info("ask oauth registered", ["provider": kind.rawValue, "model": model.id])
        return true
    }

    /// Reads the ChatGPT account email from the device-only Keychain session
    /// rather than persisting PII in iCloud-backed `UserDefaults`.
    func oauthAccountEmail(for kind: ProviderKind) -> String? {
        oauthSession(for: kind)?.accountEmail
    }

    /// Persists rotated OAuth tokens after a silent refresh.
    ///
    /// - Parameter generation: `credentialGeneration(for:)` as it was when the
    ///   session being renewed was read. A renewal that lands after the reader
    ///   has signed in again, or signed out, is of a session that is no longer
    ///   the one kept, and must not be written over the one that is.
    func updateOAuthSession(_ session: OpenAIOAuthSession, for kind: ProviderKind, generation: Int) {
        guard generation == credentialGeneration(for: kind),
              registration(for: kind)?.authMethod == .chatGPTOAuth,
              let data = try? JSONEncoder().encode(session),
              let encoded = String(data: data, encoding: .utf8)
        else { return }
        _ = keychain.write(encoded, account: Self.oauthAccount(for: kind))
    }

    /// Another model for a key already registered.
    func choose(_ model: ProviderModel, for kind: ProviderKind) {
        guard let index = stored.firstIndex(where: { $0.kind == kind }) else { return }
        stored[index].model = model
        save()
        refresh()
        IssaLog.info("ask key model changed", ["provider": kind.rawValue, "model": model.id])
    }

    /// Updates the optional thinking-effort level for an OpenAI-compatible server.
    func setThinking(_ thinking: OpenAICompatibleThinking, for kind: ProviderKind) {
        guard let index = stored.firstIndex(where: { $0.kind == kind }) else { return }
        stored[index].thinking = thinking
        save()
        refresh()
        IssaLog.info("ask server thinking changed", ["provider": kind.rawValue, "thinking": thinking.rawValue])
    }

    /// Deletes the key or OAuth session from the Keychain and forgets the registration.
    func remove(_ kind: ProviderKind) {
        // Signing out of ChatGPT revokes the session, which may end the client
        // it was issued to: the next sign-in does not send that client's ID.
        if stored.contains(where: { $0.kind == kind && $0.authMethod == .chatGPTOAuth }) {
            forgetOpenAIClientID()
        }
        _ = keychain.delete(account: kind.rawValue)
        _ = keychain.delete(account: Self.oauthAccount(for: kind))
        credentialChanges[kind, default: 0] += 1
        stored.removeAll { $0.kind == kind }
        save()
        refresh()
        IssaLog.info("ask key removed", ["provider": kind.rawValue])
    }

    private func save() {
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.registrationsKey)
        }
    }
}

/// A key store that holds nothing and keeps nothing: what a coordinator built
/// for a test gets unless the test hands it keys of its own.
struct NoKeys: TokenPersisting {
    func read(account _: String) -> String? { nil }
    @discardableResult
    func write(_: String, account _: String) -> Bool { false }
    @discardableResult
    func delete(account _: String) -> Bool { true }
}

/// Which places a question can go, and where a new one starts.
///
/// Several places can be on at once and one of them is the default:
///
/// - **This device** wherever it could ever answer — ready, or with Apple
///   Intelligence off or still downloading. It has no switch: it is what the
///   default falls back to.
/// - **Apple's servers** only once the reader has turned them on in Settings,
///   having read what they are sent, and only where this device and build can
///   reach them. A spent daily allowance leaves them on the list; the sheet
///   says why they cannot answer today.
/// - **The reader's own providers** that are connected and not switched off.
///
/// The default is the place the reader chose, while it is on; otherwise the
/// first place on the list — the device where it can answer, and on a device
/// that can **never** run Apple Intelligence the first provider, because there
/// it is the only thing that can. A device whose Apple Intelligence is merely
/// off, or downloading, keeps the device as its default: a question goes
/// elsewhere only because the reader chose it, and the sheet says why the
/// device cannot answer yet rather than quietly sending it on.
@MainActor
enum AskDefaults {
    /// The order the reader's own providers are listed in, everywhere a list
    /// shows them: OpenAI, which can be reached with a ChatGPT plan, first.
    static let providerOrder: [ProviderKind] = [.openAI, .anthropic, .openAICompatible]

    /// How a place is written in `PlaybackSettings.askDefaultAnswerer`.
    static func settingsValue(_ answerer: AskAnswerer) -> String {
        switch answerer {
        case .device: "device"
        case .cloud: "cloud"
        case .anthropic: ProviderKind.anthropic.rawValue
        case .openAI: ProviderKind.openAI.rawValue
        case .openAICompatible: ProviderKind.openAICompatible.rawValue
        }
    }

    /// The place a stored value names, if it names one.
    static func answerer(settingsValue value: String?) -> AskAnswerer? {
        switch value {
        case nil: nil
        case "device": .device
        case "cloud": .cloud
        case let name?: ProviderKind(rawValue: name).map(AskAnswerer.init)
        }
    }

    /// Every place a question can go from here, in the order lists show them:
    /// the device, Apple's servers, then the reader's providers.
    ///
    /// - Parameters:
    ///   - deviceSupported: whether this device can run Apple Intelligence at
    ///     all — ready, off or downloading.
    ///   - cloudOffered: whether this device and build can reach Apple's
    ///     servers, today's allowance spent or not.
    static func offered(
        registered: [ProviderKind], providersOff: [String], deviceSupported: Bool,
        appleServersOn: Bool, cloudOffered: Bool,
    ) -> [AskAnswerer] {
        var places: [AskAnswerer] = []
        if deviceSupported { places.append(.device) }
        if deviceSupported, appleServersOn, cloudOffered { places.append(.cloud) }
        for kind in providerOrder where registered.contains(kind) && !providersOff.contains(kind.rawValue) {
            places.append(AskAnswerer(kind))
        }
        return places
    }

    static func offered(
        settings: PlaybackSettings, registered: [ProviderKind], deviceSupported: Bool, cloudOffered: Bool,
    ) -> [AskAnswerer] {
        offered(
            registered: registered, providersOff: settings.askProvidersOff, deviceSupported: deviceSupported,
            appleServersOn: settings.askAppleServersOn, cloudOffered: cloudOffered,
        )
    }

    /// Where a new question starts: the reader's choice while it is on;
    /// otherwise the device where it can answer; otherwise the first of the
    /// reader's providers they added that is on. Nil when nothing is offered —
    /// a device that cannot run Apple Intelligence, with no provider on.
    ///
    /// The first *added*, not the first listed: that is where a question on
    /// such a device went before the default could be chosen here, and a
    /// reader who never chose must not find their questions billed to another
    /// company after an update.
    ///
    /// - Parameter registered: the reader's providers in the order they were
    ///   added (`AIKeys.registered`).
    static func defaultAnswerer(
        stored: String?, offered: [AskAnswerer], registered: [ProviderKind] = [],
    ) -> AskAnswerer? {
        if let chosen = answerer(settingsValue: stored), offered.contains(chosen) { return chosen }
        if offered.contains(.device) { return .device }
        if let first = registered.map(AskAnswerer.init).first(where: offered.contains) { return first }
        return offered.first
    }

    /// The places as the Default picker and the Ask sheet's menu list them:
    /// the default first, then the rest in their usual order.
    static func defaultFirst(_ offered: [AskAnswerer], default chosen: AskAnswerer?) -> [AskAnswerer] {
        guard let chosen, offered.contains(chosen) else { return offered }
        return [chosen] + offered.filter { $0 != chosen }
    }

    /// The reader's providers that are connected but switched off, in their
    /// usual order: the Default picker's "Off" section.
    static func switchedOff(registered: [ProviderKind], providersOff: [String]) -> [ProviderKind] {
        providerOrder.filter { registered.contains($0) && providersOff.contains($0.rawValue) }
    }

    /// Whether any of the reader's providers is connected and on: what brings
    /// Ask to a device that cannot run Apple Intelligence.
    static func hasProviderOn(registered: [ProviderKind], providersOff: [String]) -> Bool {
        registered.contains { !providersOff.contains($0.rawValue) }
    }

    /// Makes a place the default.
    static func setDefault(_ answerer: AskAnswerer, settings: PlaybackSettings) {
        settings.askDefaultAnswerer = settingsValue(answerer)
    }

    /// Switches one of the reader's providers on or off. Off, it stays
    /// connected and is only left out of the places a question can go; if it
    /// was the default, the default falls back to the next place on the list
    /// until it is on again.
    static func setProvider(_ kind: ProviderKind, on: Bool, settings: PlaybackSettings) {
        var off = settings.askProvidersOff.filter { $0 != kind.rawValue }
        if !on { off.append(kind.rawValue) }
        if off != settings.askProvidersOff { settings.askProvidersOff = off }
    }

    /// A provider has just been connected: it is on, and the default if the
    /// reader asked for that.
    static func providerConnected(_ kind: ProviderKind, makeDefault: Bool, settings: PlaybackSettings) {
        setProvider(kind, on: true, settings: settings)
        if makeDefault { setDefault(AskAnswerer(kind), settings: settings) }
    }

    /// A provider's key or sign-in has gone: it is no longer anyone's
    /// default, and nothing is remembered about its switch.
    static func providerRemoved(_ kind: ProviderKind, settings: PlaybackSettings) {
        if settings.askDefaultAnswerer == kind.rawValue { settings.askDefaultAnswerer = nil }
        let off = settings.askProvidersOff.filter { $0 != kind.rawValue }
        if off != settings.askProvidersOff { settings.askProvidersOff = off }
    }

    /// Whether this availability is a device that could answer at all.
    static func supported(_ availability: AskAvailability) -> Bool {
        switch availability {
        case .available, .appleIntelligenceOff, .modelDownloading: true
        case .unsupportedDevice, .unsupportedOnThisPlatform: false
        }
    }

    /// The picker's label for a place.
    static func choiceTitle(_ answerer: AskAnswerer, model: String? = nil) -> String {
        switch answerer {
        case .device: "This \(AskDevice.noun)"
        case .cloud: "Apple’s servers"
        case .anthropic, .openAI, .openAICompatible:
            model.map { "\(answerer.placeName) · \($0)" } ?? answerer.placeName
        }
    }
}
#endif
