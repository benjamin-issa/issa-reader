#if !os(tvOS)
import IssaAsk
import IssaCore
import IssaUI
import SwiftUI

/// Where the "Add an AI account" sheet opens.
enum AskAddAccountStart: Hashable, Identifiable {
    /// The ways to connect (08): only where the reader has not already
    /// picked one, as from the Default row's "None yet".
    case options
    /// ChatGPT's page, before signing in (09), as the sheet's first page.
    case chatGPT
    /// A provider's key page (13, 16), as the sheet's first page.
    case key(ProviderKind)
    /// An OpenAI-compatible server's address & optional key page.
    case customServer

    var id: String {
        switch self {
        case .options: "options"
        case .chatGPT: "chatGPT"
        case let .key(kind): "key.\(kind.rawValue)"
        case .customServer: "customServer"
        }
    }
}

/// A step inside the sheet.
enum AskAddRoute: Hashable {
    case chatGPT
    case key(ProviderKind)
    case customServer
    /// Choose a model, after signing in (11).
    case chatGPTModels
    /// Choose a model and agree, after the key was checked (14, 18).
    case keyModels(ProviderKind)
    /// Choose a model (or enter one manually), set context length, and agree.
    case customServerModels
}

/// What the sheet's steps share: the credential the provider accepted, the
/// models it offers, and the reader's choices. Nothing in here is stored
/// anywhere until the last step's button: the session or key lives in memory
/// only, and goes with the sheet if the reader leaves.
@Observable
@MainActor
final class AskConnectFlow {
    var session: OpenAIOAuthSession?
    var checkedKey: String?
    var serverURL: URL?
    var models: [ProviderModel] = []
    var chosen: ProviderModel?
    var manualModelID = ""
    var makeDefault = true
    var problem: String?
    var isSigningIn = false
    @ObservationIgnored var signIn: Task<Void, Never>?
    /// Which sign-in is the current one. A sign-in cancelled and started
    /// again must not have the first one's ending speak for the second.
    @ObservationIgnored var signInID: UUID?

    /// Forgets everything a step had: the reader went back.
    func reset() {
        signIn?.cancel()
        signIn = nil
        signInID = nil
        session = nil
        checkedKey = nil
        serverURL = nil
        models = []
        chosen = nil
        manualModelID = ""
        problem = nil
        isSigningIn = false
        makeDefault = true
    }
}

/// "Add an AI account" (08), and every step after it, in one sheet.
struct AskAddAccountSheet: View {
    let start: AskAddAccountStart
    @State private var path: [AskAddRoute] = []
    @State private var flow = AskConnectFlow()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: AskAddRoute.self) { route in
                    switch route {
                    case .chatGPT:
                        AskChatGPTConnect(path: $path)
                    case let .key(kind):
                        AskProviderKeyEntry(kind: kind, path: $path)
                    case .customServer:
                        AskCustomServerEntry(path: $path)
                    case .chatGPTModels:
                        AskProviderModelChoice(kind: .openAI, isChatGPT: true) { dismiss() }
                    case let .keyModels(kind):
                        AskProviderModelChoice(kind: kind, isChatGPT: false) { dismiss() }
                    case .customServerModels:
                        AskProviderModelChoice(kind: .openAICompatible, isChatGPT: false) { dismiss() }
                    }
                }
        }
        .environment(flow)
        .tint(Palette.tangerineText.color)
        #if os(macOS)
        // Inside the 560 × 520 Settings window: a sheet taller than its window
        // is cut off, with the step's button out of reach. Each step scrolls.
        .frame(minWidth: 460, idealWidth: 500, minHeight: 440, idealHeight: 480)
        #endif
        // Going back to the ways abandons whatever a step had in hand.
        // A sheet that opened on a step has nothing behind it: going back to
        // that step keeps what it had, as going back to it always has.
        .onChange(of: path) { _, now in
            if now.isEmpty, start == .options { flow.reset() }
        }
        .onDisappear { flow.reset() }
    }

    /// The sheet's first page: the ways, or — where the reader already
    /// picked one — that way's own page, with Cancel and nothing behind it.
    ///
    /// The sheet's own dismiss is handed down: on the Mac, a dismiss read
    /// inside the stack's root did not close the sheet, and Cancel and Escape
    /// did nothing.
    @ViewBuilder private var root: some View {
        switch start {
        case .options:
            AskAddAccountOptions(path: $path, onCancel: { dismiss() })
        case .chatGPT:
            AskChatGPTConnect(path: $path, isRoot: true)
                .addSheetCancel { dismiss() }
        case let .key(kind):
            AskProviderKeyEntry(kind: kind, path: $path, isRoot: true)
                .addSheetCancel { dismiss() }
        case .customServer:
            AskCustomServerEntry(path: $path, isRoot: true)
                .addSheetCancel { dismiss() }
        }
    }
}

private extension View {
    /// The add sheet's Cancel, on whichever page it opened on.
    func addSheetCancel(_ cancel: @escaping () -> Void) -> some View {
        toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(AskAICopy.cancel, action: cancel)
                    .accessibilityIdentifier("ask.add.cancel")
            }
        }
    }
}

/// The three ways to connect an account (08).
private struct AskAddAccountOptions: View {
    @Binding var path: [AskAddRoute]
    let onCancel: () -> Void
    @Environment(AskCoordinator.self) private var coordinator

    var body: some View {
        // What each way would replace, as the accounts card says it — a key
        // or sign-in that no longer reads included.
        let slots = AskAISettingsPage.accountSlots(keys: coordinator.keys)
        List {
            SettingsSection(note: AskAICopy.addFooter) {
                option(
                    symbol: "person.badge.key", title: AskAICopy.addChatGPTTitle,
                    subtitle: slots.addSubtitle(for: .chatGPT),
                    id: "chatGPT",
                ) { path.append(.chatGPT) }
                option(
                    symbol: "key", title: AskAICopy.addOpenAIKeyTitle,
                    subtitle: slots.addSubtitle(for: .openAIKey),
                    id: "openAIKey",
                ) { path.append(.key(.openAI)) }
                VStack(alignment: .leading, spacing: 10) {
                    option(
                        symbol: "key", title: AskAICopy.addAnthropicKeyTitle,
                        subtitle: slots.addSubtitle(for: .anthropicKey), id: "anthropicKey",
                    ) { path.append(.key(.anthropic)) }
                    AskAnthropicNote(showsHowToGetKey: false)
                }
                option(
                    symbol: "server.rack", title: AskAICopy.addCustomServerTitle,
                    subtitle: slots.addSubtitle(for: .openAICompatible),
                    id: "openAICompatible",
                ) { path.append(.customServer) }
            } header: {
                Text(AskAICopy.addIntro)
                    .font(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
                    .textCase(nil)
            }
            .paperRowBackground()
        }
        .paperListBackground()
        .navigationTitle(AskAICopy.addTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(AskAICopy.cancel) { onCancel() }
                    .accessibilityIdentifier("ask.add.cancel")
            }
        }
        .accessibilityIdentifier("screen.ask.addAccount")
    }

    private func option(
        symbol: String, title: String, subtitle: String, id: String, action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                AskIconCircle(symbol: symbol, tone: Palette.Band.provider, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.inkTertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ask.add.\(id)")
    }
}

/// Why Claude needs a key: Anthropic does not let other apps sign in with a
/// Claude plan. With the links to say so and, on the key page, to get one.
struct AskAnthropicNote: View {
    var showsHowToGetKey: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .accessibilityHidden(true)
                Text(AskAICopy.anthropicWhy)
                    .font(.footnote)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                Link(AskAICopy.anthropicWhyLink, destination: AskAICopy.anthropicWhyURL)
                    .accessibilityIdentifier("ask.anthropic.why")
                if showsHowToGetKey, let url = AskAICopy.keyGetKeyURL(.anthropic) {
                    Link(AskAICopy.anthropicHowToGetKey, destination: url)
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Palette.tangerineText.color)
            .padding(.leading, 24)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 09–10 ChatGPT

/// ChatGPT, before signing in (09) and while the browser is up (10).
///
/// The reader reads what is sent, and agrees, before the sign-in starts; the
/// session it brings back is held here, in memory, until they have chosen a
/// model and pressed Connect (11).
private struct AskChatGPTConnect: View {
    @Binding var path: [AskAddRoute]
    /// The sheet's first page, where nothing in the path stands for it.
    var isRoot = false
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(AskConnectFlow.self) private var flow

    /// Whether this page is the one showing: a sign-in that ends after the
    /// reader went on, or back, does not push the next step over them.
    private var isShowing: Bool { path.last == .chatGPT || (isRoot && path.isEmpty) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AskPageTitle(title: AskAICopy.chatGPTTitle, intro: AskAICopy.chatGPTIntro)
                VStack(alignment: .leading, spacing: 12) {
                    AskRoute(destination: ProviderKind.openAI.displayName, symbol: "building.2", tone: Palette.Band.provider)
                    AskDisclosureBand(disclosure: .chatGPT)
                    VStack(alignment: .leading, spacing: 8) {
                        AskFactRow(fact: AskFact(symbol: "creditcard", text: AskAICopy.chatGPTFactCost))
                        AskFactRow(fact: AskFact(symbol: "clock", text: AskAICopy.factWhen))
                        AskFactRow(fact: AskFact(symbol: "person", text: AskAICopy.chatGPTFactSignIn))
                        if coordinator.connectingDownloadsSearchModel(.openAI) { AskSearchModelAutoNote() }
                    }
                    AskGovernedBy.provider(.openAI)
                }
                .askCard()
                if flow.isSigningIn {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(AskAICopy.chatGPTSigningIn).foregroundStyle(Palette.ink)
                        Spacer(minLength: 8)
                        Button(AskAICopy.cancel) { cancel() }
                            .buttonStyle(AskTextButtonStyle())
                            .accessibilityIdentifier("ask.chatGPT.cancel")
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .askRowGroup()
                    .accessibilityIdentifier("ask.chatGPT.signingIn")
                } else {
                    // What the button agrees to, directly above it, as a
                    // key's is above Agree and Add Key.
                    Text(AskAICopy.chatGPTConsent)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("ask.chatGPT.consent")
                    VStack(spacing: 4) {
                        Button(AskAICopy.chatGPTAgree) { signIn() }
                            .buttonStyle(AskPrimaryButtonStyle())
                            .accessibilityIdentifier("ask.chatGPT.agree")
                        Button(AskAICopy.useKeyInstead) { path.append(.key(.openAI)) }
                            .buttonStyle(AskTextButtonStyle())
                            .padding(.vertical, 12)
                            .accessibilityIdentifier("ask.chatGPT.useKey")
                    }
                }
                if let problem = flow.problem {
                    AskProblem(text: problem)
                }
                Text(flow.isSigningIn ? AskAICopy.chatGPTSigningInFooter : AskAICopy.chatGPTFooter)
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            .padding(16)
        }
        .background(Palette.paper)
        .navigationTitle(AskAICopy.chatGPTTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        #endif
        .accessibilityIdentifier("screen.ask.chatGPT")
        // Another step's refusal (a key, say) is not ChatGPT's.
        .onAppear { if !flow.isSigningIn { flow.problem = nil } }
    }

    private func signIn() {
        let id = UUID()
        flow.problem = nil
        flow.isSigningIn = true
        flow.signInID = id
        flow.signIn = Task {
            // Only the sign-in still current may change the page: one the
            // reader cancelled, and then started again, has no say.
            defer { if flow.signInID == id { flow.isSigningIn = false } }
            do {
                let session = try await coordinator.signInWithChatGPT()
                let models = try await coordinator.models(for: .openAI, key: session.accessToken)
                guard !Task.isCancelled, flow.signInID == id, isShowing else { return }
                flow.session = session
                flow.models = models
                flow.chosen = ProviderKind.openAI.startingModel(
                    among: models, stored: coordinator.keys.storedModel(for: .openAI))
                path.append(.chatGPTModels)
            } catch let failure as OpenAIOAuth.Failure {
                guard flow.signInID == id else { return }
                flow.problem = failure == .cancelled ? nil : failure.userMessage
            } catch {
                guard !Task.isCancelled, flow.signInID == id else { return }
                flow.problem = error.providerMessage(.openAI)
            }
        }
    }

    private func cancel() {
        flow.signIn?.cancel()
        flow.signIn = nil
        flow.signInID = nil
        flow.isSigningIn = false
    }
}

// MARK: - 13, 16, 17 Keys

/// A provider's key: what it sends, then the key itself, checked with the
/// provider before anything else. A refused key says so under the field,
/// scrolled into view; nothing is stored here.
private struct AskProviderKeyEntry: View {
    let kind: ProviderKind
    @Binding var path: [AskAddRoute]
    /// The sheet's first page, where nothing in the path stands for it.
    var isRoot = false
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(AskConnectFlow.self) private var flow
    @State private var key = ""
    @State private var isChecking = false
    /// The check under way, so leaving the page stops it rather than letting
    /// it push the next step over wherever the reader went.
    @State private var checking: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool

    /// Whether this page is the one showing.
    private var isShowing: Bool { path.last == .key(kind) || (isRoot && path.isEmpty) }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AskPageTitle(title: AskAICopy.keyTitle(kind), intro: nil)
                    if kind == .anthropic { AskAnthropicNote(showsHowToGetKey: true) }
                    VStack(alignment: .leading, spacing: 12) {
                        AskDisclosureBand(disclosure: .key(kind))
                        VStack(alignment: .leading, spacing: 8) {
                            AskFactRow(fact: AskFact(symbol: "creditcard", text: AskAICopy.keyFactCost(kind)))
                            AskFactRow(fact: AskFact(symbol: "clock", text: AskAICopy.factWhen))
                            if coordinator.connectingDownloadsSearchModel(kind) { AskSearchModelAutoNote() }
                        }
                        AskGovernedBy.provider(kind)
                    }
                    .askCard()
                    AskSectionHeader(title: AskAICopy.keyHeader).padding(.horizontal, -16).padding(.bottom, -16)
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(AskAICopy.keyField)
                                .font(.footnote)
                                .foregroundStyle(Palette.inkSecondary)
                            SecureField(AskAICopy.keyPlaceholder(kind), text: $key)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                                .textContentType(.password)
                                .focused($fieldFocused)
                                .disabled(isChecking)
                                .accessibilityLabel(AskAICopy.keyField)
                                .accessibilityIdentifier("aiKey.field")
                        }
                        .padding(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(flow.problem == nil ? Palette.border : Palette.alert, lineWidth: flow.problem == nil ? 1 : 2),
                        )
                        .padding(16)
                        if let problem = flow.problem {
                            AskProblem(text: problem)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 12)
                                .id("problem")
                        }
                        HStack(spacing: 12) {
                            PasteButton(payloadType: String.self) { strings in
                                guard let pasted = strings.first else { return }
                                Task { @MainActor in
                                    key = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                    ProviderKeyClipboard.clearAfterPaste()
                                }
                            }
                            .disabled(isChecking)
                            .accessibilityIdentifier("aiKey.paste")
                            Spacer(minLength: 0)
                            Button {
                                check(scroller)
                            } label: {
                                if isChecking { ProgressView() } else { Text(AskAICopy.keyCheck) }
                            }
                            .buttonStyle(AskPrimaryButtonStyle(fullWidth: false))
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isChecking)
                            .accessibilityIdentifier("aiKey.check")
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                    }
                    .askRowGroup()
                    VStack(alignment: .leading, spacing: 6) {
                        Text(AskAICopy.keyFooter(kind))
                            .font(.footnote)
                            .foregroundStyle(Palette.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let url = AskAICopy.keyGetKeyURL(kind) {
                            Link(AskAICopy.keyGetKey, destination: url)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Palette.tangerineText.color)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .padding(16)
            }
        }
        .background(Palette.paper)
        .navigationTitle(AskAICopy.keyTitle(kind))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        #endif
        .accessibilityIdentifier("screen.ask.key.\(kind.rawValue)")
        .onAppear { flow.problem = nil }
        .onDisappear {
            // Only when the reader went back: on the way forward, the check
            // has already finished.
            if !path.contains(.key(kind)) {
                checking?.cancel()
                checking = nil
            }
        }
    }

    private func check(_ scroller: ScrollViewProxy) {
        let candidate = key.trimmingCharacters(in: .whitespacesAndNewlines)
        flow.problem = nil
        isChecking = true
        checking?.cancel()
        checking = Task {
            defer { isChecking = false }
            do {
                let models = try await coordinator.models(for: kind, key: candidate)
                // Still on this page: a reader who went back while the key was
                // being checked does not have the next step pushed over them.
                guard !Task.isCancelled, isShowing else { return }
                flow.checkedKey = candidate
                flow.models = models
                flow.chosen = kind.startingModel(among: models, stored: coordinator.keys.storedModel(for: kind))
                path.append(.keyModels(kind))
            } catch {
                guard !Task.isCancelled, isShowing else { return }
                flow.problem = error.providerMessage(kind)
                // Where it can be seen: at the largest text sizes the field's
                // section reaches below the screen.
                withAnimation { scroller.scrollTo("problem", anchor: .center) }
            }
        }
    }
}

// MARK: - The model ticked

extension ProviderKind {
    /// The model ticked as "Choose a model" opens, once a key or a sign-in
    /// has been checked and the provider has listed what it may use.
    ///
    /// A reader already connected keeps the model they chose. A key
    /// replaced, a sign-in made again, or a sign-in traded for a key ticked
    /// the preferred model, and the button stores whatever is ticked: a
    /// reader on Sol was moved to the newest Terra, and nothing said so.
    /// Only a new connection, or an account whose model the provider no
    /// longer lists, starts on the preferred one.
    ///
    /// - Parameter stored: the model stored with this provider's account
    ///   (`AIKeys.storedModel(for:)`), nil when there is none.
    func startingModel(among models: [ProviderModel], stored: ProviderModel?) -> ProviderModel? {
        if let stored, let listed = models.first(where: { $0.id == stored.id }) { return listed }
        return preferredModel(among: models)
    }
}

extension AIKeys {
    /// The model stored with `kind`'s account, counted as the model page
    /// counts an account: one whose key the Keychain would not give back
    /// when last asked is still the reader's, with the model they chose.
    func storedModel(for kind: ProviderKind) -> ProviderModel? {
        (registration(for: kind) ?? unreadableRegistration(for: kind))?.model
    }
}

// MARK: - OpenAI-compatible server

/// Enter an OpenAI-compatible server address and optional API key. Checks
/// `/v1/models` on connect, and still allows manual model entry when a server
/// disables model listing.
private struct AskCustomServerEntry: View {
    @Binding var path: [AskAddRoute]
    var isRoot = false
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(AskConnectFlow.self) private var flow
    @State private var address = ""
    @State private var key = ""
    @State private var clearSavedKey = false
    @State private var isChecking = false
    @State private var canProceedManually = false
    @State private var checking: Task<Void, Never>?

    private var hasSavedKey: Bool {
        guard !clearSavedKey,
              let registration = coordinator.keys.registration(for: .openAICompatible),
              registration.authMethod == .apiKey,
              let savedURL = registration.baseURL,
              let enteredURL = normalizedURL
        else { return false }
        return Self.sameOrigin(savedURL, enteredURL)
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased()
            && a.host?.lowercased() == b.host?.lowercased()
            && effectivePort(a) == effectivePort(b)
    }

    private static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
    private var isShowing: Bool { path.last == .customServer || (isRoot && path.isEmpty) }
    private var normalizedURL: URL? { ProviderKind.normalizeOpenAICompatibleBaseURL(address) }
    private var showsHTTPWarning: Bool {
        guard let url = normalizedURL, url.scheme?.lowercased() == "http" else { return false }
        return !ProviderKind.isLoopbackHost(url)
    }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AskPageTitle(title: AskAICopy.serverTitle, intro: nil)
                    VStack(alignment: .leading, spacing: 12) {
                        AskDisclosureBand(
                            disclosure: normalizedURL.map { .server(ProviderKind.serverDisplayHost($0)) }
                                ?? .provider(.openAICompatible),
                        )
                        VStack(alignment: .leading, spacing: 8) {
                            AskFactRow(fact: AskFact(symbol: "server.rack", text: AskAICopy.serverFactCost))
                            AskFactRow(fact: AskFact(symbol: "clock", text: AskAICopy.factWhen))
                            if coordinator.connectingDownloadsSearchModel(.openAICompatible) { AskSearchModelAutoNote() }
                        }
                        AskGovernedBy.provider(.openAICompatible)
                    }
                    .askCard()
                    AskSectionHeader(title: AskAICopy.serverAddressHeader).padding(.horizontal, -16).padding(.bottom, -16)
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(AskAICopy.serverAddressField)
                                .font(.footnote)
                                .foregroundStyle(Palette.inkSecondary)
                            TextField(AskAICopy.serverAddressPlaceholder, text: $address)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                #endif
                                .disabled(isChecking)
                                .accessibilityLabel(AskAICopy.serverAddressField)
                                .accessibilityIdentifier("aiServer.url")
                        }
                        .padding(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Palette.border, lineWidth: 1),
                        )
                        .padding([.horizontal, .top], 16)

                        if showsHTTPWarning {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle")
                                    .accessibilityHidden(true)
                                Text(AskAICopy.serverHTTPWarning)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.footnote)
                            .foregroundStyle(Palette.Band.warning.ink.color)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(AskAICopy.serverKeyField)
                                .font(.footnote)
                                .foregroundStyle(Palette.inkSecondary)
                            SecureField(
                                hasSavedKey ? AskAICopy.serverKeyKeepPlaceholder : AskAICopy.keyPlaceholder(.openAICompatible),
                                text: $key,
                            )
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                                .textContentType(.password)
                                .disabled(isChecking)
                                .accessibilityLabel(AskAICopy.serverKeyField)
                                .accessibilityIdentifier("aiServer.key")
                            if hasSavedKey, key.isEmpty {
                                Button(AskAICopy.serverClearSavedKey) {
                                    clearSavedKey = true
                                }
                                .font(.footnote)
                                .foregroundStyle(Palette.inkSecondary)
                                .padding(.top, 4)
                                .accessibilityIdentifier("aiServer.clearSavedKey")
                            }
                        }
                        .padding(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Palette.border, lineWidth: 1),
                        )
                        .padding(16)

                        if let problem = flow.problem {
                            AskProblem(text: problem)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 12)
                                .id("problem")
                        }

                        HStack(spacing: 12) {
                            PasteButton(payloadType: String.self) { strings in
                                guard let pasted = strings.first else { return }
                                Task { @MainActor in
                                    key = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                    ProviderKeyClipboard.clearAfterPaste()
                                }
                            }
                            .disabled(isChecking)
                            .accessibilityIdentifier("aiServer.pasteKey")
                            Spacer(minLength: 0)
                            Button {
                                check(scroller)
                            } label: {
                                if isChecking { ProgressView() } else { Text(AskAICopy.serverCheck) }
                            }
                            .buttonStyle(AskPrimaryButtonStyle(fullWidth: false))
                            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isChecking)
                            .accessibilityIdentifier("aiServer.connect")
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)

                        if canProceedManually, let url = normalizedURL {
                            Button(AskAICopy.serverManualProceed) {
                                proceedManually(url: url)
                            }
                            .buttonStyle(AskTextButtonStyle())
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.bottom, 14)
                            .accessibilityIdentifier("aiServer.manualModel")
                        }
                    }
                    .askRowGroup()
                    Text(AskAICopy.serverFooter)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
        }
        .background(Palette.paper)
        .navigationTitle(AskAICopy.serverTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        #endif
        .accessibilityIdentifier("screen.ask.customServer")
        .onAppear {
            flow.problem = nil
            if address.isEmpty, let existing = coordinator.keys.registration(for: .openAICompatible)?.baseURL {
                address = existing.absoluteString
            }
        }
        .onDisappear {
            if !path.contains(.customServer) {
                checking?.cancel()
                checking = nil
            }
        }
    }

    private func resolvedKey() -> String? {
        let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !entered.isEmpty { return entered }
        if hasSavedKey { return coordinator.keys.key(for: .openAICompatible) }
        return nil
    }

    private func check(_ scroller: ScrollViewProxy) {
        guard let url = normalizedURL else {
            flow.problem = AskAICopy.serverInvalidURL
            canProceedManually = false
            withAnimation { scroller.scrollTo("problem", anchor: .center) }
            return
        }
        let candidateKey = resolvedKey() ?? ""
        flow.problem = nil
        canProceedManually = false
        isChecking = true
        checking?.cancel()
        checking = Task {
            defer { isChecking = false }
            do {
                let models = try await coordinator.models(for: .openAICompatible, key: candidateKey, baseURL: url)
                guard !Task.isCancelled, isShowing else { return }
                flow.serverURL = url
                flow.checkedKey = candidateKey.isEmpty ? nil : candidateKey
                flow.models = models
                let existingID = coordinator.keys.registration(for: .openAICompatible)?.model.id
                let chosen = models.first { $0.id == existingID } ?? models.first
                flow.chosen = chosen
                flow.manualModelID = ""
                path.append(.customServerModels)
            } catch let failure as ProviderCatalog.Failure {
                guard !Task.isCancelled, isShowing else { return }
                flow.problem = failure.message(.openAICompatible)
                if failure != .keyRefused {
                    canProceedManually = true
                }
                withAnimation { scroller.scrollTo("problem", anchor: .center) }
            } catch {
                guard !Task.isCancelled, isShowing else { return }
                flow.problem = error.providerMessage(.openAICompatible)
                canProceedManually = true
                withAnimation { scroller.scrollTo("problem", anchor: .center) }
            }
        }
    }

    private func proceedManually(url: URL) {
        let candidateKey = resolvedKey() ?? ""
        flow.serverURL = url
        flow.checkedKey = candidateKey.isEmpty ? nil : candidateKey
        flow.models = []
        flow.chosen = nil
        flow.manualModelID = coordinator.keys.registration(for: .openAICompatible)?.model.id ?? ""
        flow.problem = nil
        path.append(.customServerModels)
    }
}

// MARK: - 11, 14, 18 Model and agree

/// The model, whether new questions start here, and the button that stores
/// the credential — the first moment anything is saved.
///
/// The list scrolls; the switch, a key's consent and the button stand under
/// it in a bar that does not.
private struct AskProviderModelChoice: View {
    let kind: ProviderKind
    let isChatGPT: Bool
    let onConnected: () -> Void
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(PlaybackSettings.self) private var settings
    @Environment(AskConnectFlow.self) private var flow
    /// Whether this replaces a key or sign-in the reader already had — read
    /// once, before anything is stored. A replacement keeps the provider's
    /// switch as the reader left it, and starts "Make it my default" at
    /// whether it is the default now.
    @State private var replacing: Bool?

    private var target: ProviderKind { isChatGPT ? .openAI : kind }
    private var isCustomServer: Bool { kind == .openAICompatible }

    private var effectiveModel: ProviderModel? {
        if isCustomServer {
            let trimmed = flow.manualModelID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ProviderModel(
                    id: trimmed,
                    displayName: trimmed,
                    contextSize: ProviderCatalog.defaultOpenAICompatibleContextSize,
                    hasReportedContextSize: false,
                )
            }
            return flow.chosen
        }
        return flow.chosen
    }

    private var consentNote: String? {
        if isChatGPT { return nil }
        if isCustomServer {
            return AskAICopy.serverConsent(ProviderKind.serverDisplayHost(flow.serverURL))
        }
        return AskAICopy.keyConsent(kind)
    }

    private var defaultSubtitleTarget: String {
        if isChatGPT { return AskAICopy.chatGPTTitle }
        if isCustomServer { return ProviderKind.serverDisplayHost(flow.serverURL) }
        return kind.displayName
    }

    private var agreeButtonTitle: String {
        if isChatGPT { return AskAICopy.chatGPTConnect }
        if isCustomServer { return AskAICopy.serverAgree }
        return AskAICopy.keyAgree
    }

    var body: some View {
        @Bindable var flow = flow
        List {
            if isCustomServer {
                SettingsSection(note: nil) {
                    TextField(AskAICopy.serverManualModelPlaceholder, text: $flow.manualModelID)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .accessibilityIdentifier("aiServer.manualModelField")
                        .onChange(of: flow.manualModelID) { _, newValue in
                            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                flow.chosen = nil
                            }
                        }
                } header: {
                    Text(AskAICopy.serverManualModelHeader)
                }
                .paperRowBackground()
            }
            if !flow.models.isEmpty {
                ProviderModelList(kind: kind, models: flow.models, chosen: $flow.chosen, isChatGPTPlan: isChatGPT)
                    .onChange(of: flow.chosen) { _, selected in
                        guard isCustomServer, selected != nil else { return }
                        flow.manualModelID = ""
                    }
            }
        }
        .paperListBackground()
        .accessibilityIdentifier("screen.ask.model")
        // Everything that finishes the page, fixed under the list rather than
        // at the end of it: see `AskPinnedBar` for what went wrong when it
        // scrolled.
        .askPinnedBar {
            AskPinnedBarDetails {
                Toggle(isOn: $flow.makeDefault) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AskAICopy.makeDefaultTitle).foregroundStyle(Palette.ink)
                        Text(AskAICopy.makeDefaultSubtitle(defaultSubtitleTarget))
                            .font(.footnote)
                            .foregroundStyle(Palette.inkSecondary)
                    }
                    // The whole width but the switch's: outside a list's
                    // row nothing else sends the switch to the far edge,
                    // and on the Mac it would sit against its label.
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .tint(Palette.tangerine)
                .accessibilityIdentifier("ask.model.makeDefault")
                // A key's consent, where the button that agrees to it is:
                // pressing the button is the agreement, so the sentence
                // is never further from it than the line above.
                if let consentNote {
                    Text(consentNote)
                        .settingsFooter()
                        .accessibilityIdentifier("ask.model.consent")
                }
            }
            Button(agreeButtonTitle) { connect() }
                .buttonStyle(AskPrimaryButtonStyle())
                .disabled(effectiveModel == nil)
                .accessibilityIdentifier("aiKey.agree")
            if let problem = flow.problem {
                AskProblem(text: problem)
            }
        }
        .navigationTitle(AskAICopy.modelTitle)
        .onAppear {
            guard replacing == nil else { return }
            let had = coordinator.keys.registration(for: target) != nil
                || coordinator.keys.unreadableRegistration(for: target) != nil
            replacing = had
            flow.makeDefault = had ? settings.askDefaultAnswerer == target.rawValue : true
        }
    }

    private func connect() {
        guard let model = effectiveModel else { return }
        let saved: Bool
        if isChatGPT, let session = flow.session {
            saved = coordinator.keys.registerOAuth(.openAI, session: session, model: model)
        } else if isCustomServer, let url = flow.serverURL {
            saved = coordinator.keys.registerOpenAICompatible(baseURL: url, key: flow.checkedKey, model: model)
        } else if let key = flow.checkedKey, !key.isEmpty {
            saved = coordinator.keys.register(kind, key: key, model: model)
        } else {
            saved = false
        }
        guard saved else {
            flow.problem = if isChatGPT {
                "Your ChatGPT sign-in couldn't be saved on this \(AskDevice.noun). Try again."
            } else if isCustomServer {
                "Your AI server settings couldn't be saved on this \(AskDevice.noun). Try again."
            } else {
                "The key couldn't be saved on this \(AskDevice.noun). Try again."
            }
            return
        }
        if replacing == true {
            // A new key or sign-in for an account the reader already had: its
            // switch stays where they left it, and only the default follows
            // the switch on this page.
            if flow.makeDefault {
                AskDefaults.setDefault(AskAnswerer(target), settings: settings)
            } else if settings.askDefaultAnswerer == target.rawValue {
                settings.askDefaultAnswerer = nil
            }
        } else {
            AskDefaults.providerConnected(target, makeDefault: flow.makeDefault, settings: settings)
        }
        flow.reset()
        onConnected()
    }
}

// MARK: - Shared pieces

/// A page's own large title, and the sentence under it.
struct AskPageTitle: View {
    let title: String
    let intro: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            if let intro {
                Text(intro)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Something the provider or the Keychain refused, in the alert colour.
struct AskProblem: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(Palette.alert)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("aiKey.problem")
    }
}
#endif
