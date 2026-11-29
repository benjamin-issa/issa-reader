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

    var body: some View {
        Form {
            if let models {
                ProviderModelList(kind: kind, models: models, chosen: $chosen, isChatGPTPlan: isChatGPTPlan)
                Section {
                    Button("Use This Model") {
                        if let chosen { coordinator.keys.choose(chosen, for: kind) }
                        dismiss()
                    }
                    .disabled(chosen == nil || chosen == current)
                    .accessibilityIdentifier("aiKey.useModel")
                }
            } else if let problem {
                Text(problem)
            } else {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Model")
        .task {
            do {
                guard let token = try await coordinator.validToken(for: kind) else {
                    problem = isChatGPTPlan
                        ? "Your ChatGPT sign-in isn't on this \(AskDevice.noun) any more."
                        : "The key for \(kind.displayName) isn't on this \(AskDevice.noun) any more."
                    return
                }
                let list = try await coordinator.models(for: kind, key: token)
                chosen = list.first { $0.id == current.id }
                models = list
            } catch let failure as OpenAIOAuth.Failure {
                problem = failure.userMessage
            } catch {
                problem = error.providerMessage(kind)
            }
        }
    }
}

/// The list a reader picks a model from: newest first, the app's tested
/// models marked, the preferred one first.
struct ProviderModelList: View {
    let kind: ProviderKind
    let models: [ProviderModel]
    @Binding var chosen: ProviderModel?
    var isChatGPTPlan: Bool = false

    var body: some View {
        // Through `SettingsSection`, so the footer wraps on the Mac rather
        // than stopping at one line.
        SettingsSection(note: isChatGPTPlan ? AskAICopy.modelFooterPlan : AskAICopy.modelFooterKey) {
            ForEach(models) { model in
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
        } header: {
            Text(isChatGPTPlan ? AskAICopy.modelHeaderPlan : AskAICopy.modelHeaderKey)
        }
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
