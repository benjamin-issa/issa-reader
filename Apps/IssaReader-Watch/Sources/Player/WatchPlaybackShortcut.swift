import AppIntents
import IssaWatchCore

/// What the Action button does, once the wearer has given it to Issa Reader.
///
/// Only workout and dive apps may claim the Action button outright. What any
/// app can offer is a shortcut, which the wearer assigns once in the Watch's
/// Settings under Action Button; this is that shortcut. It reads the choice
/// made in Watch Settings (play and pause, or add a bookmark) each time it
/// runs, so changing the choice needs no second visit to the system's
/// Settings.
///
/// An audio playback intent, so the system lets it start sound from the
/// background, with no screen and gloves on.
struct WatchPlaybackButtonIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription(
        "Plays or pauses your book. Watch Settings can make it add a bookmark instead.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await WatchPlayerCenter.shared.performActionButton()
        return .result()
    }
}

struct WatchPlaybackShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WatchPlaybackButtonIntent(),
            phrases: [
                "Play \(.applicationName)",
                "Pause \(.applicationName)",
                "Play my book in \(.applicationName)",
            ],
            shortTitle: "Play or Pause",
            systemImageName: "playpause.fill")
    }
}
