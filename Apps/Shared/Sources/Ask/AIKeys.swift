#if !os(tvOS)
import Foundation
import IssaAsk
import IssaCore
import Observation

/// The reader's own AI keys: which providers they registered, with which model.
///
/// Advanced and opt-in. Nothing here exists until a reader adds a key in
/// Settings › Advanced and agrees to the screen that says what will be sent,
/// and to whom. Until then the Ask sheet has no picker and nothing changes.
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
    }

    struct Registration: Codable, Hashable, Sendable {
        var kind: ProviderKind
        var model: ProviderModel
        var added: Date
        var authMethod: AuthMethod

        init(
            kind: ProviderKind,
            model: ProviderModel,
            added: Date,
            authMethod: AuthMethod = .apiKey,
        ) {
            self.kind = kind
            self.model = model
            self.added = added
            self.authMethod = authMethod
        }

        private enum CodingKeys: String, CodingKey {
            case kind, model, added, authMethod
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try container.decode(ProviderKind.self, forKey: .kind)
            model = try container.decode(ProviderModel.self, forKey: .model)
            added = try container.decode(Date.self, forKey: .added)
            authMethod = try container.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? .apiKey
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
            return keychain.read(account: registration.kind.rawValue) != nil
        case .chatGPTOAuth:
            return readOAuthSession(for: registration.kind) != nil
        }
    }

    /// The providers a question can be sent to, in the order they were added.
    var registered: [ProviderKind] { registrations.map(\.kind) }

    var hasAny: Bool { !registrations.isEmpty }

    func registration(for kind: ProviderKind) -> Registration? {
        registrations.first { $0.kind == kind }
    }

    /// The key, read when a question is sent and at no other time.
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

/// Where a new question starts.
///
/// As it always has, unless the reader has said otherwise: on the device.
/// Apple's servers when the reader turned that default on and they can take a
/// question. A registered provider when the reader made it the default — and
/// on a device that can **never** run Apple Intelligence, the first provider
/// they added, because there it is the only thing that can.
///
/// A device whose Apple Intelligence is merely off, or still downloading, is
/// not that device. Its reader's default stays where they left it: a question
/// goes to a provider only because they chose it, and the sheet says why the
/// device cannot answer yet rather than quietly sending it elsewhere.
@MainActor
enum AskDefaults {
    /// - Parameter deviceSupported: whether this device can run Apple
    ///   Intelligence at all — ready, off or downloading.
    static func answerer(
        settings: PlaybackSettings, registered: [ProviderKind], deviceSupported: Bool, cloudUsable: Bool,
    ) -> AskAnswerer {
        if let name = settings.askDefaultProvider, let kind = ProviderKind(rawValue: name),
           registered.contains(kind) {
            return AskAnswerer(kind)
        }
        guard deviceSupported else {
            return registered.first.map(AskAnswerer.init) ?? .device
        }
        if settings.askUsesAppleServers, cloudUsable { return .cloud }
        return .device
    }

    /// Every place a question could go from here, in the order the picker
    /// lists them. The device is listed wherever it could ever answer, so a
    /// reader whose Apple Intelligence is downloading still sees it chosen.
    static func choices(
        registered: [ProviderKind], deviceSupported: Bool, cloudUsable: Bool,
    ) -> [AskAnswerer] {
        var choices: [AskAnswerer] = []
        if deviceSupported { choices.append(.device) }
        if deviceSupported, cloudUsable { choices.append(.cloud) }
        choices += registered.map(AskAnswerer.init)
        return choices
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
        case .cloud: "Apple's servers"
        case .anthropic, .openAI:
            model.map { "\(answerer.placeName) · \($0)" } ?? answerer.placeName
        }
    }

    /// The sentence under the picker: what leaves the device, and to whom.
    static func caption(for answerer: AskAnswerer) -> String {
        caption(for: answerer, authMethod: .apiKey)
    }

    static func caption(for answerer: AskAnswerer, authMethod: AIKeys.AuthMethod) -> String {
        switch answerer {
        case .device:
            "Answered on this \(AskDevice.noun). Nothing leaves it."
        case .cloud:
            AskSheet.appleServersSentence
        case .anthropic, .openAI:
            switch authMethod {
            case .apiKey:
                "Sends your question and the book so far to \(answerer.placeName), using your key."
            case .chatGPTOAuth:
                "Sends your question and the book so far to \(answerer.placeName), using your ChatGPT plan."
            }
        }
    }
}
#endif
