#if !os(tvOS)
import IssaAsk
import IssaUI
import SwiftUI

/// One connected account (20, 22): whether Ask offers it, whether it is the
/// default, which model, what is sent when it is asked, and the way to change
/// or remove it.
struct AskProviderManagePage: View {
    let kind: ProviderKind
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(PlaybackSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var availability = AskAvailability.current()
    @State private var cloud: CloudAvailability = .unavailable(reason: "not read yet")
    @State private var confirmingRemoval = false
    @State private var replacing: AskAddAccountStart?

    private var isOn: Bool { !settings.askProvidersOff.contains(kind.rawValue) }

    private var isDefault: Bool {
        AskDefaults.defaultAnswerer(
            stored: settings.askDefaultAnswerer,
            offered: AskDefaults.offered(
                settings: settings, registered: coordinator.keys.registered,
                deviceSupported: AskDefaults.supported(availability),
                cloudOffered: availability.isReady && cloud.offersSwitch,
            ),
            registered: coordinator.keys.registered,
        ) == AskAnswerer(kind)
    }

    var body: some View {
        Group {
            if let registration = coordinator.keys.registration(for: kind) {
                content(registration)
            } else {
                // Removed from under the page (signed out elsewhere): nothing
                // left to manage.
                Color.clear.onAppear { dismiss() }
            }
        }
        .background(Palette.paper)
        .navigationTitle(kind.displayName)
        .accessibilityIdentifier("screen.ask.manage.\(kind.rawValue)")
        .sheet(item: $replacing) { start in
            AskAddAccountSheet(start: start)
        }
        .task {
            availability = coordinator.deviceAvailability()
            cloud = coordinator.cloudAvailability()
        }
    }

    private func content(_ registration: AIKeys.Registration) -> some View {
        let isChatGPT = registration.authMethod == .chatGPTOAuth
        let on = Binding(
            get: { isOn },
            set: { AskDefaults.setProvider(kind, on: $0, settings: settings) },
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    AskIconCircle(symbol: "person", tone: Palette.Band.provider, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        AskTitleWithBadge(title: kind.displayName, isDefault: isDefault, font: .title3.weight(.semibold))
                        Text(isChatGPT ? AskAICopy.manageSubtitleChatGPT : AskAICopy.manageSubtitleKey)
                            .font(.subheadline)
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)

                VStack(spacing: 0) {
                    Toggle(AskAICopy.manageUse, isOn: on)
                        .toggleStyle(.switch)
                        .tint(Palette.tangerine)
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .accessibilityIdentifier("aiKey.use")
                    divider
                    if isDefault {
                        LabeledContent(AskAICopy.manageDefault, value: AskAICopy.manageDefaultYes)
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            .accessibilityIdentifier("aiKey.default")
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Button(AskAICopy.manageMakeDefault) {
                                AskDefaults.setDefault(AskAnswerer(kind), settings: settings)
                            }
                            .buttonStyle(AskTextButtonStyle())
                            .disabled(!isOn)
                            .accessibilityIdentifier("aiKey.makeDefault")
                            if !isOn {
                                Text(AskAICopy.manageMakeDefaultOff)
                                    .font(.footnote)
                                    .foregroundStyle(Palette.inkSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                    }
                }
                .askRowGroup()
                .padding(.top, 8)

                VStack(spacing: 0) {
                    if isChatGPT {
                        LabeledContent(
                            AskAICopy.manageAccount,
                            value: coordinator.keys.oauthAccountEmail(for: kind) ?? AskAICopy.chatGPTTitle,
                        )
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .accessibilityIdentifier("aiKey.account")
                    } else {
                        LabeledContent(AskAICopy.manageKey, value: maskedKey)
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            .accessibilityIdentifier("aiKey.key")
                    }
                    divider
                    NavigationLink {
                        ChangeProviderModel(kind: kind, current: registration.model, isChatGPTPlan: isChatGPT)
                            .settingsPage()
                    } label: {
                        HStack {
                            Text(AskAICopy.manageModel).foregroundStyle(Palette.ink)
                            Spacer()
                            Text(registration.model.displayName).foregroundStyle(Palette.inkSecondary)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Palette.inkTertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("aiKey.changeModel")
                }
                .askRowGroup()
                .padding(.top, 20)

                AskSectionHeader(title: AskAICopy.manageHeader)
                VStack(alignment: .leading, spacing: 12) {
                    AskDisclosureBand(disclosure: .provider(kind))
                    AskFactRow(fact: AskFact(
                        symbol: "creditcard",
                        text: isChatGPT ? AskAICopy.chatGPTFactCost : AskAICopy.keyFactCost(kind),
                    ))
                    AskGovernedBy.provider(kind)
                }
                .askCard()

                VStack(alignment: .leading, spacing: 0) {
                    if isChatGPT {
                        // An expired or revoked sign-in is still kept until
                        // the reader signs out, and the errors send them here
                        // to sign in again: this is where they can.
                        Button(AskAICopy.accountSignInAgain) { replacing = .chatGPT }
                            .buttonStyle(AskTextButtonStyle())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            .accessibilityIdentifier("aiKey.signInAgain")
                        divider
                    }
                    Button(isChatGPT ? AskAICopy.useKeyInstead : AskAICopy.manageReplaceKey) {
                        // Straight to the key page: the reader chose a key.
                        // A ChatGPT sign-in in place of an OpenAI key is the
                        // accounts card's ChatGPT row, which says it replaces
                        // the key.
                        replacing = .key(kind)
                    }
                    .buttonStyle(AskTextButtonStyle())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .accessibilityIdentifier("aiKey.replace")
                    divider
                    Button(isChatGPT ? AskAICopy.manageSignOut : AskAICopy.manageRemoveKey, role: .destructive) {
                        confirmingRemoval = true
                    }
                    .buttonStyle(AskTextButtonStyle(color: Palette.alert))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .accessibilityIdentifier("aiKey.remove")
                }
                .askRowGroup()
                .padding(.top, 20)
                AskSectionNote(text: isChatGPT ? AskAICopy.manageFooterSignIn : AskAICopy.manageFooterKey)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .alert(
            isChatGPT ? AskAICopy.signOutTitle : AskAICopy.removeKeyBody(kind),
            isPresented: $confirmingRemoval,
        ) {
            Button(AskAICopy.cancel, role: .cancel) {}
            Button(isChatGPT ? AskAICopy.signOutConfirm : AskAICopy.manageRemoveKey, role: .destructive) {
                coordinator.removeKey(kind)
                AskDefaults.providerRemoved(kind, settings: settings)
                dismiss()
            }
            .accessibilityIdentifier("aiKey.remove.confirm")
        } message: {
            if isChatGPT { Text(AskAICopy.signOutBody) }
        }
    }

    private var divider: some View {
        Rectangle().fill(Palette.border).frame(height: 1).padding(.leading, 18)
    }

    /// "sk-ant-…7Qx": enough to tell which key it is, and no more. Read from
    /// the Keychain here and nowhere else but when a question is sent.
    private var maskedKey: String {
        guard let key = coordinator.keys.key(for: kind), key.count > 6 else {
            return AskAICopy.keyPlaceholder(kind)
        }
        let prefix = kind == .anthropic ? "sk-ant-" : (key.hasPrefix("sk-proj-") ? "sk-proj-" : "sk-")
        return "\(prefix)…\(key.suffix(3))"
    }
}
#endif
