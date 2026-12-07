#if !os(tvOS)
import IssaAsk
import IssaCore
import IssaUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The pieces the Ask AI pages share for a reader's own provider: the list a
/// model is chosen from, the page that changes it, and the clipboard rule
/// for a pasted key. The pages themselves are `AskAddAccount.swift` and
/// `AskProviderManagePage.swift`.

/// The models the credential can use, read again from the provider.
struct ChangeProviderModel: View {
    let kind: ProviderKind
    let current: ProviderModel
    var isChatGPTPlan: Bool = false
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @State private var models: [ProviderModel]?
    @State private var problem: String?
    @State private var chosen: ProviderModel?
    @State private var manualModelID: String = ""

    private var effectiveModel: ProviderModel? {
        if kind == .openAICompatible {
            let trimmed = manualModelID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ProviderModel(
                    id: trimmed,
                    displayName: trimmed,
                    contextSize: ProviderCatalog.defaultOpenAICompatibleContextSize,
                    hasReportedContextSize: false,
                )
            }
            return chosen
        }
        return chosen
    }

    @ViewBuilder
    private var customServerManualSection: some View {
        SettingsSection(note: nil) {
            TextField(AskAICopy.serverManualModelPlaceholder, text: $manualModelID)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier("aiKey.manualModel")
                .onChange(of: manualModelID) { _, newValue in
                    if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        chosen = nil
                    }
                }
        } header: {
            Text(AskAICopy.serverManualModelHeader)
        }
    }

    var body: some View {
        Form {
            if let models {
                if kind == .openAICompatible {
                    customServerManualSection
                }
                if !models.isEmpty {
                    ProviderModelList(kind: kind, models: models, chosen: $chosen, isChatGPTPlan: isChatGPTPlan)
                        .onChange(of: chosen) { _, selected in
                            guard kind == .openAICompatible, selected != nil else { return }
                            manualModelID = ""
                        }
                }
            } else if let problem {
                Text(problem)
                if kind == .openAICompatible {
                    customServerManualSection
                }
            } else {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        // On the paper, as every other list here is, so the bar below stands
        // on the same ground as the rows above it.
        .paperListBackground()
        // The button below the list was the list's last row, and a list of
        // every model an account may use is long: see `AskPinnedBar`.
        .askPinnedBar(isShown: models != nil || (kind == .openAICompatible && problem != nil)) {
            Button("Use This Model") {
                if let effectiveModel { coordinator.keys.choose(effectiveModel, for: kind) }
                dismiss()
            }
            .buttonStyle(AskPrimaryButtonStyle())
            .disabled(effectiveModel == nil || effectiveModel == current)
            .accessibilityIdentifier("aiKey.useModel")
        }
        .navigationTitle("Model")
        .task {
            do {
                guard let token = try await coordinator.validToken(for: kind) else {
                    problem = isChatGPTPlan
                        ? "Your ChatGPT sign-in isn't on this \(AskDevice.noun) any more."
                        : "The key for \(kind.displayName) isn't on this \(AskDevice.noun) any more."
                    return
                }
                let baseURL = coordinator.keys.registration(for: kind)?.baseURL
                let list = try await coordinator.models(for: kind, key: token, baseURL: baseURL)
                if let match = list.first(where: { $0.id == current.id }) {
                    chosen = match
                } else if kind == .openAICompatible {
                    manualModelID = current.id
                }
                models = list
            } catch let failure as OpenAIOAuth.Failure {
                problem = failure.userMessage
            } catch {
                if kind == .openAICompatible {
                    manualModelID = current.id
                }
                problem = error.providerMessage(kind)
            }
        }
    }
}

/// The list a reader picks a model from: the app's tested models, the
/// preferred one first, and the rest one row down, under "Other models".
///
/// What goes where is `ProviderModelGroups`' to say. This draws it.
struct ProviderModelList: View {
    let kind: ProviderKind
    let models: [ProviderModel]
    @Binding var chosen: ProviderModel?
    var isChatGPTPlan: Bool
    /// Whether "Other models" is unfolded. Decided once, as the list is first
    /// drawn, and the reader's from then on: read from the choice each time,
    /// it would fold the row away the moment they ticked a model above it.
    @State private var othersOpen: Bool

    init(
        kind: ProviderKind, models: [ProviderModel], chosen: Binding<ProviderModel?>,
        isChatGPTPlan: Bool = false,
    ) {
        self.kind = kind
        self.models = models
        _chosen = chosen
        self.isChatGPTPlan = isChatGPTPlan
        _othersOpen = State(
            initialValue: kind.modelGroups(for: models, chosen: chosen.wrappedValue).othersStartOpen)
    }

    private var headerText: String {
        if kind == .openAICompatible { return AskAICopy.modelHeaderServer }
        return isChatGPTPlan ? AskAICopy.modelHeaderPlan : AskAICopy.modelHeaderKey
    }

    private var footerText: String {
        if kind == .openAICompatible { return AskAICopy.modelFooterServer }
        return isChatGPTPlan ? AskAICopy.modelFooterPlan : AskAICopy.modelFooterKey
    }

    var body: some View {
        let groups = kind.modelGroups(for: models, chosen: chosen)
        // Through `SettingsSection`, so the footer wraps on the Mac rather
        // than stopping at one line.
        SettingsSection(note: footerText) {
            ForEach(groups.shown) { row($0) }
            if !groups.others.isEmpty {
                DisclosureGroup(isExpanded: $othersOpen) {
                    ForEach(groups.others) { row($0) }
                } label: {
                    HStack {
                        Text(AskAICopy.modelOthers).foregroundStyle(Palette.ink)
                        Spacer(minLength: Metrics.spacing8)
                        // Folded over the reader's own choice, the row says
                        // which it is: a tick nobody can see is how a model
                        // gets connected by accident.
                        if !othersOpen, let chosen, groups.isAmongOthers(chosen) {
                            Text(chosen.displayName)
                                .foregroundStyle(Palette.inkSecondary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .accessibilityIdentifier("aiKey.model.others")
                }
                .tint(Palette.inkSecondary)
            }
        } header: {
            Text(headerText)
        }
    }

    private func row(_ model: ProviderModel) -> some View {
        Button {
            chosen = model
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: Metrics.spacing4) {
                    Text(model.displayName).foregroundStyle(Palette.ink)
                    if kind.testedModelIDs.contains(model.id) {
                        Text(AskAICopy.modelTested)
                            .font(.footnote)
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                Spacer()
                if chosen == model {
                    Image(systemName: "checkmark").foregroundStyle(Palette.tangerinePressed)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("aiKey.model.\(model.id)")
        .accessibilityAddTraits(chosen == model ? .isSelected : [])
    }
}

// MARK: - The bar under a list of models

extension View {
    /// Fixes what a "choose a model" page asks, and its one button, under this
    /// list: see `AskPinnedBar`.
    ///
    /// - Parameter isShown: false while the page has nothing to finish yet,
    ///   and then no bar is drawn at all.
    func askPinnedBar<Bar: View>(
        isShown: Bool = true, @ViewBuilder _ bar: () -> Bar,
    ) -> some View {
        modifier(AskPinnedBarInset(isShown: isShown, bar: bar()))
    }
}

/// Puts the bar in the list's bottom inset, and tells it how much of the page
/// it may take.
private struct AskPinnedBarInset<Bar: View>: ViewModifier {
    let isShown: Bool
    let bar: Bar
    /// The page's height, read outside the inset so the bar's own height has
    /// no part in it.
    @State private var pageHeight: CGFloat = 0

    /// Half the page, so that where the limit is reached at all the list
    /// keeps as much of the page as the bar has. No limit until the page has
    /// been measured.
    private var limit: CGFloat { pageHeight > 0 ? pageHeight / 2 : .infinity }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isShown {
                    AskPinnedBar(limit: limit) { bar }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
    }
}

/// What a "choose a model" page asks and its one button, fixed to the bottom
/// of the page with the list scrolling above it.
///
/// They were the list's last rows. An account lists every model it may use,
/// and on the iPad's sheet that list filled the card and looked like the end
/// of it: testers ticked a model, took the page for done and closed it,
/// connected to nothing. The button that finishes the page is now always in
/// view, whatever the length of the list.
///
/// Opaque paper under a hairline, as the Mac's page bar is, so the rows
/// passing behind it do not show through, and down to the bottom of the
/// screen, so they do not show below it either.
private struct AskPinnedBar<Content: View>: View {
    /// The most height the bar may have.
    ///
    /// At accessibility text sizes a switch, a sentence and a button are most
    /// of a phone's screen: unbounded, the bar would leave the list it belongs
    /// to no room at all. Bounded, the list keeps room to scroll and the bar
    /// scrolls what it cannot show (`AskPinnedBarDetails`).
    var limit: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        HuggingUpTo(limit: limit) {
            VStack(alignment: .leading, spacing: Metrics.spacing12) { content }
                // A sheet's width at most. On a page that fills an iPad the
                // list above runs edge to edge, and a button as wide as the
                // screen is no easier to press for it.
                .frame(maxWidth: 640)
                .padding(.horizontal, Metrics.spacing16)
                .padding(.vertical, Metrics.spacing12)
                .frame(maxWidth: .infinity)
        }
        .background { Palette.paper.ignoresSafeArea(.container, edges: .bottom) }
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.border).frame(height: 1).accessibilityHidden(true)
        }
        // Its own element, so a test can tell where the list stops being
        // reachable; its controls keep their own names inside it.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.pinnedBar")
    }
}

/// The part of the bar above its button: the switch, and the sentence the
/// button agrees to.
///
/// At the largest text sizes these and the button are taller than the bar is
/// allowed to grow. They then scroll inside it, opening at the end, so what
/// sits directly above the button — the sentence pressing it agrees to — is
/// what shows, and the button itself never leaves.
struct AskPinnedBarDetails<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            details
            ScrollView { details }
                .defaultScrollAnchor(.bottom)
                .scrollIndicatorsFlash(onAppear: true)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Lays its content out at its own height, up to a limit.
///
/// A `Layout` because `frame(maxHeight:)` cannot say this: it takes the
/// height on offer up to its maximum, where this takes what the content needs.
///
/// The limit is handed in, from the page's measured height, rather than taken
/// as a share of the height on offer. That was tried, and what an inset is
/// offered is not the page's height everywhere: on the Model page at the
/// largest text the bar came out shorter than what it holds, its ground
/// stopping at the button's lower edge with the list showing below. The same
/// answer whatever height is offered leaves nothing to disagree.
private struct HuggingUpTo: Layout {
    var limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let natural = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: natural.width, height: min(natural.height, limit))
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout (),
    ) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

// MARK: -

/// Takes a pasted key off the clipboard straight away, where nothing else has
/// been copied since: a key left there is readable by the next app that asks.
enum ProviderKeyClipboard {
    @MainActor
    static func clearAfterPaste() {
        #if canImport(UIKit)
        let board = UIPasteboard.general
        let count = board.changeCount
        DispatchQueue.main.async {
            if board.changeCount == count { board.items = [] }
        }
        #elseif canImport(AppKit)
        let board = NSPasteboard.general
        let count = board.changeCount
        DispatchQueue.main.async {
            if board.changeCount == count { board.clearContents() }
        }
        #endif
    }
}

extension Error {
    /// What the reader is told when a provider could not be reached or
    /// refused: the catalogue's own sentence where it has one.
    func providerMessage(_ kind: ProviderKind) -> String {
        (self as? ProviderCatalog.Failure)?.message(kind)
            ?? "Couldn't reach \(kind.displayName). Check your connection and try again."
    }
}
#endif
