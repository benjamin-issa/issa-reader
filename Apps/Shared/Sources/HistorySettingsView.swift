import IssaCore
import IssaUI
import SwiftUI

/// Settings' Sync history page: whether it is kept, what of it, and a way to
/// clear it.
struct HistorySettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(PlaybackSettings.self) private var settings
    @State private var isConfirming = false

    var body: some View {
        @Bindable var settings = settings
        SettingsList {
            SettingsSection(note: "Kept on this \(LocalDevice.noun) for 30 days, then removed.") {
                Toggle("Keep sync history", isOn: $settings.keepsHistory)
                    .accessibilityIdentifier("history.keep")
            }
            .paperRowBackground()

            SettingsSection(note: "Places from your other devices are kept too.") {
                Group {
                    Toggle("Starts and pauses", isOn: $settings.historyStarts)
                    Toggle("Skips and chapter changes", isOn: $settings.historyMoves)
                    Toggle("Sleep timer", isOn: $settings.historySleepTimer)
                    Toggle("Every five minutes", isOn: $settings.historyTicks)
                }
                .disabled(!settings.keepsHistory)
            } header: {
                Text("What to keep")
            }
            .paperRowBackground()

            SettingsSection(note: "Your place in each book stays where it is.") {
                Button(role: .destructive) {
                    isConfirming = true
                } label: {
                    #if os(tvOS)
                    PlatterSafeDestructiveTitle("Clear sync history…")
                    #elseif os(macOS)
                    Text("Clear Sync History…")
                    #else
                    Text("Clear sync history…").foregroundStyle(Palette.alert)
                    #endif
                }
                .accessibilityIdentifier("history.clear")
                .confirmationDialog("Clear sync history?", isPresented: $isConfirming, titleVisibility: .visible) {
                    Button("Clear", role: .destructive) { Task { await app.history.clear() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The history of every book on this \(LocalDevice.noun) will be deleted. Your place in each book stays where it is.")
                }
            }
            .paperRowBackground()
        }
        .navigationTitle("Sync history")
        .accessibilityIdentifier("screen.settings.history")
    }
}
