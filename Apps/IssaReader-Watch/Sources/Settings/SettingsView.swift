import IssaPlayback
import IssaWatchCore
import SwiftUI

/// The Watch's own Settings: whose library this is, how books play, what is
/// kept, and the way out.
///
/// The same choices as the iPhone's Watch Settings page, held in one
/// document (`WatchSettings`). A change here is stamped as the Watch's and
/// sent to the iPhone; a change there arrives and shows here.
struct SettingsView: View {
    @Environment(WatchAppModel.self) private var model
    @State private var confirmsSignOut = false

    var body: some View {
        let settings = model.settings.settings
        List {
            Section {
                AccountRow(account: model.handshake.account)
                    .watchListRow()
            } header: {
                Text("ACCOUNT")
            }

            Section {
                row("Playback speed", value: WatchText.speed(settings.playbackSpeed.value), to: .playbackSpeed)
                row("Watch speaker", value: WatchText.speakerPolicy(settings.speakerPolicy.value), to: .speaker)
                row("Double tap", value: Self.text(settings.doubleTap.value), to: .doubleTap)
                row("Action button", value: Self.text(settings.actionButton.value), to: .actionButton)
            }

            Section {
                row("Cleanup", value: nil, to: .cleanup)
                row("On Watch", value: WatchText.size(model.shelf.shelf.usedBytes), to: .onWatch)
            }

            Section {
                if model.handshake.account != nil {
                    Button("Sign out of this Watch") { confirmsSignOut = true }
                        .foregroundStyle(WatchColors.destructiveText.color)
                        .watchListRow()
                        .accessibilityIdentifier("watch.settings.signOut")
                } else {
                    Button("Sign in") {
                        model.tryAgain()
                        model.path = [.signIn]
                    }
                    .foregroundStyle(WatchColors.accent.color)
                    .watchListRow()
                    .accessibilityIdentifier("watch.settings.signIn")
                }
            }

            // Last, below everything a wearer sets: it is for the day a book
            // will not start, and someone asks what the Watch said.
            Section {
                row(SoundCheckText.title, value: nil, to: .soundCheck)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        // One more tap before a sign-out, which for a Watch that signed in by
        // code means getting a code again.
        .confirmationDialog("Sign out of this Watch?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                model.signOutHere()
                model.path = []
            }
            .accessibilityIdentifier("watch.settings.signOut.confirm")
            Button("Cancel", role: .cancel) {}
        }
        // Closed, with the Watch still signed in, when the app goes to what
        // is playing. Said by its switch alone: what a dialog shows is drawn
        // by the system, and cannot be relied on to say when it has gone.
        .watchCover("settings.signOut", isPresented: $confirmsSignOut)
    }

    private func row(_ title: String, value: String?, to route: WatchRoute) -> some View {
        Button {
            model.path.append(route)
        } label: {
            SettingRowLabel(title: title, value: value)
        }
        .buttonStyle(.plain)
        .watchListRow()
        .accessibilityIdentifier("watch.settings.\(title)")
    }

    static func text(_ action: WatchSettings.ButtonAction) -> String {
        switch action {
        case .playPause: "Play / pause"
        case .bookmark: "Bookmark"
        }
    }
}

/// A setting's name and what it is set to.
///
/// Side by side where both fit on one line, as "Playback speed 1.0×" does.
/// Where they do not, as "Watch speaker" and "Ask each session" do not on
/// any Watch, the value goes under the name, whole: neither is ever
/// shortened to fit beside the other.
struct SettingRowLabel: View {
    let title: String
    let value: String?

    var body: some View {
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    name.fixedSize()
                    Spacer(minLength: 6)
                    if let value { text(value).fixedSize() }
                }
                VStack(alignment: .leading, spacing: 1) {
                    name.fixedSize(horizontal: false, vertical: true)
                    if let value { text(value).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(WatchColors.secondaryText.color)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private var name: some View {
        Text(title).font(.footnote.weight(.semibold))
    }

    private func text(_ value: String) -> some View {
        Text(value)
            .font(.footnote)
            .foregroundStyle(WatchColors.secondaryText.color)
    }
}

/// Whose library this is: the name, and the library's address.
private struct AccountRow: View {
    let account: WatchAccount?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let account {
                if let user = account.user, !user.isEmpty {
                    Text(user)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .accessibilityIdentifier("watch.settings.account.name")
                }
                Text(WatchText.host(account.server))
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
                    .lineLimit(2)
                    .accessibilityIdentifier("watch.settings.account.server")
            } else {
                Text("Not signed in")
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("watch.settings.account.none")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A list to choose one thing from, with the current one marked the way the
/// design marks a selected card.
private struct ChoiceList<Choice: Hashable>: View {
    let title: String
    let choices: [Choice]
    let current: Choice
    let name: (Choice) -> String
    var footnote: String?
    let choose: (Choice) -> Void

    var body: some View {
        List {
            Section {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        choose(choice)
                    } label: {
                        HStack {
                            Text(name(choice))
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if choice == current {
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.bold))
                                    .foregroundStyle(WatchColors.accent.color)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .watchListRow(selected: choice == current)
                    .accessibilityAddTraits(choice == current ? .isSelected : [])
                    .accessibilityIdentifier("watch.choice.\(name(choice))")
                }
            } footer: {
                if let footnote {
                    Text(footnote)
                        .accessibilityIdentifier("watch.choice.footnote")
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PlaybackSpeedView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        ChoiceList(
            title: "Playback speed", choices: PlaybackRate.ladder,
            current: model.settings.settings.playbackSpeed.value, name: WatchText.speed,
        ) { model.settings.set(\.playbackSpeed, to: $0) }
    }
}

struct SpeakerSettingView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        ChoiceList(
            title: "Watch speaker", choices: WatchSettings.SpeakerPolicy.allCases,
            current: model.settings.settings.speakerPolicy.value, name: WatchText.speakerPolicy,
            // What "Never" does, since the Watch cannot switch a book to
            // headphones by itself.
            footnote: "With Never, a book stops when there are no headphones.",
        ) { model.settings.set(\.speakerPolicy, to: $0) }
    }
}

struct ButtonActionView: View {
    @Environment(WatchAppModel.self) private var model
    let title: String
    let field: WritableKeyPath<WatchSettings, WatchSettings.Field<WatchSettings.ButtonAction>>
    var footnote: String?

    var body: some View {
        ChoiceList(
            title: title, choices: WatchSettings.ButtonAction.allCases,
            current: model.settings.settings[keyPath: field].value, name: SettingsView.text,
            footnote: footnote,
        ) { model.settings.set(field, to: $0) }
    }
}

/// "Cleanup": what the Watch clears on its own.
struct CleanupView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        let settings = model.settings.settings
        List {
            Section {
                Toggle(
                    "Clear finished books",
                    isOn: Binding(
                        get: { model.settings.settings.clearFinished.value },
                        set: { model.settings.set(\.clearFinished, to: $0) }))
                    .font(.footnote.weight(.semibold))
                    .tint(WatchColors.toggleOn.color)
                    .watchListRow()
                    .accessibilityIdentifier("watch.cleanup.clearFinished")
            } footer: {
                Text("A day after you finish a book, it's removed to free room.")
                    .accessibilityIdentifier("watch.cleanup.clearFinished.footnote")
            }

            Section {
                Button {
                    model.path.append(.keepAtMost)
                } label: {
                    SettingRowLabel(title: "Keep at most", value: WatchText.size(settings.keepAtMostBytes.value))
                }
                .buttonStyle(.plain)
                .watchListRow()
                .accessibilityIdentifier("watch.cleanup.keepAtMost")
            } footer: {
                Text("When full, the book you've opened least recently goes first.")
                    .accessibilityIdentifier("watch.cleanup.keepAtMost.footnote")
            }
        }
        .navigationTitle("Cleanup")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct KeepAtMostView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        let current = model.settings.settings.keepAtMostBytes.value
        ChoiceList(
            title: "Keep at most", choices: WatchKeepAtMost.choices(including: current), current: current,
            name: WatchText.size,
        ) { model.settings.set(\.keepAtMostBytes, to: $0) }
    }
}
