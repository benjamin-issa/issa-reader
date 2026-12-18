#if !os(tvOS)
import IssaUI
import SwiftUI

/// "Ask across a series", in Ask AI's Book extras, and the sentence under it.
///
/// A view of its own, so the settings page places it with one line: the row
/// is the skip-paratext row's shape, a switch at its end, on a group of its
/// own with a gap above, since the note above it belongs to that row.
///
/// What it decides is `PlaybackSettings.askSeries`. Turned off, the Ask sheet
/// stops offering to ask across a series, and every ebook fetched for it is
/// removed: `SeriesEbookWiring` follows the setting, so the switch only has
/// to change it.
struct AskSeriesSwitchRow: View {
    @Environment(PlaybackSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Group {
            HStack(spacing: 12) {
                Text(AskAICopy.seriesSwitchTitle)
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(AskAICopy.seriesSwitchTitle, isOn: $settings.askSeries)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(Palette.tangerine)
                    .accessibilityIdentifier("settings.ask.series")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .askRowGroup()
            .padding(.top, 16)
            AskSectionNote(text: AskAICopy.seriesSwitchNote)
                .accessibilityIdentifier("settings.ask.seriesNote")
        }
    }
}
#endif
