import IssaCore
import IssaUI
import SwiftUI

/// The Mac's Settings window, behind ⌘,.
///
/// The same screens as the phone's Settings tab, arranged as tabs rather than a
/// pushed list — a Mac reader expects preferences in a window, not a navigation
/// stack.
struct MacSettingsView: View {
    /// Which tab is showing. Kept in the defaults so the Ask sheet's "Ask AI
    /// Settings…" can open the window on Ask AI.
    @AppStorage(SettingsWindowTab.storageKey) private var tab = SettingsWindowTab.reading.rawValue

    var body: some View {
        TabView(selection: $tab) {
            ReadingSettingsView()
                .tabItem { Label("Reading", systemImage: "textformat") }
                .tag(SettingsWindowTab.reading.rawValue)
            // Ask AI's own page, as the phone's Settings pushes it: where
            // questions can go, what each place is sent, and the reader's own
            // accounts. In a stack of its own, for the pages it opens.
            NavigationStack { AskAISettingsPage() }
                .tabItem { Label("Ask AI", systemImage: "sparkles") }
                .tag(SettingsWindowTab.askAI.rawValue)
            ControlsSettingsView()
                .tabItem { Label("Controls", systemImage: "slider.horizontal.3") }
                .tag(SettingsWindowTab.controls.rawValue)
            DownloadsView()
                // Grey push buttons, as the other tabs' (`SettingsList`).
                .tint(nil)
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
                .tag(SettingsWindowTab.downloads.rawValue)
            AccountSettingsView()
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
                .tag(SettingsWindowTab.account.rawValue)
            AdvancedSettingsView()
                .tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
                .tag(SettingsWindowTab.advanced.rawValue)
        }
        .background(Palette.paper)
        // Names end in a colon in this window's two-column forms
        // (`SettingsList`), and only here: the reader's own Aa popover
        // shares some of these controls and is not a form.
        .environment(\.settingsColumnLabels, true)
        // The window's own undo toast: the Downloads tab's rows and their
        // menus remove downloads here, where the library window's toast
        // cannot be seen. See `downloadRemovalToast`.
        .downloadRemovalToast()
    }
}

/// Signing out, and what the server is — the two account facts worth a screen.
struct AccountSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(NowPlayingController.self) private var nowPlaying
    @State private var confirmingSignOut = false
    /// True from the confirmation until the sign-out has finished, for the
    /// app rather than this pane: see `SignOutProgress`.
    private var isSigningOut: Bool { SignOutProgress.shared.isRunning }

    var body: some View {
        Form {
            if let session = app.session, case let .signedIn(user) = session.state {
                LabeledContent("Signed in as:", value: user.username ?? user.name ?? "—")
                LabeledContent("Server:", value: session.serverURL.absoluteString)
            }
            // Only with a session to leave. The pane is a Settings tab, up
            // whatever the library window shows, and it went on offering an
            // enabled Sign Out… to a reader already signed out (F6).
            if AccountPane.offersSignOut(hasSession: app.session != nil, isSigningOut: isSigningOut) {
                Section {
                    // Held off while one is under way, as on the phone:
                    // signing out tells the server first and waits up to the
                    // logout's own limit for an answer, and in those seconds
                    // nothing here changed and Sign Out could start a second
                    // sign-out behind the first.
                    Button(isSigningOut ? "Signing Out…" : "Sign Out…", role: .destructive) {
                        confirmingSignOut = true
                    }
                    .disabled(isSigningOut)
                }
            } else {
                Section {
                    Text("Not signed in. Connect to your server from the library window.")
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
        }
        // The Mac's own settings layout, as `SettingsList` lays the other
        // tabs out: names in a column of their own, values beside them.
        .formStyle(.columns)
        .tint(nil)
        .frame(maxWidth: 600)
        .padding(.horizontal, Metrics.spacing32)
        .padding(.vertical, Metrics.spacing24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.paper)
        .confirmationDialog(
            "Sign out of Issa Reader?",
            isPresented: $confirmingSignOut, titleVisibility: .visible,
        ) {
            Button("Sign Out and Keep Downloads") { signOut(keepDownloads: true) }
                .disabled(isSigningOut)
            Button("Sign Out and Delete Downloads", role: .destructive) {
                signOut(keepDownloads: false)
            }
            .disabled(isSigningOut)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Downloaded books stay on this Mac unless you remove them.")
        }
    }

    private func signOut(keepDownloads: Bool) {
        Task { [app, nowPlaying] in
            await SignOutProgress.shared.run {
                await app.signOut(keepDownloads: keepDownloads, nowPlaying: nowPlaying)
            }
        }
    }
}

/// Server internals and log export.
///
/// A tab rather than the everyday four, because these serve self-hosting and
/// support rather than reading. Nothing is removed — the same rows the phone
/// keeps under its Advanced disclosure, from the same view.
struct AdvancedSettingsView: View {
    var body: some View {
        // Its own stack: "Export logs" pushes, and a Settings tab has no
        // navigation container of its own.
        NavigationStack {
            // The rows come in sections of their own here, "Server
            // capabilities" as a header rather than a row, each section
            // giving its rows the surface.
            SettingsList {
                AdvancedSettingsRows()
            }
        }
    }
}
