import IssaUI
import SwiftUI

/// The colours of the iPhone's Watch pages, from the design.
///
/// The page's own, not the palette's: its ground is a shade lighter than the
/// app's paper, and its section titles, footnotes, dividers and switches each
/// have a value the design names. The light halves are those values. The
/// dark halves are the app's usual dark colours, which is what the design
/// asks of dark mode.
enum WatchPageColors {
    static let ground = Color(light: 0xF4EEE2, dark: 0x17150F)
    static let group = Color(light: 0xFFFDF8, dark: 0x1C1915)
    /// Section titles and footnotes.
    static let caption = Color(light: 0x7A7262, dark: 0x9A9080)
    static let divider = Color(light: 0xEDE4D3, dark: 0x3A342A)
    /// Links, icons, the storage bar and a switch that is on.
    static let accent = Color(light: 0x9A4E14, dark: 0xF0AC74)
    static let switchOn = Color(light: 0x9A4E14, dark: 0xC26A25)
    static let switchOff = Color(light: 0xD6CCB8, dark: 0x4A4133)
    static let barTrack = Color(light: 0xE6DCC8, dark: 0x3A342A)
    static let destructive = Color(light: 0xB3402F, dark: 0xE08C84)
}

enum WatchPageMetrics {
    static let groupRadius: CGFloat = 14
    static let rowInset: CGFloat = 16
    /// Nothing tappable is shorter.
    static let rowHeight: CGFloat = 44
    static let coverWidth: CGFloat = 36
    static let barHeight: CGFloat = 10
}

/// A grouped list: rows on the page's surface, with a hairline between them.
struct WatchGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        // By subview, so the hairlines go between whatever rows there are,
        // a `ForEach`'s included, without each caller counting them.
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        WatchPageColors.divider
                            .frame(height: 1)
                            .padding(.leading, WatchPageMetrics.rowInset)
                    }
                    row
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WatchPageColors.group,
            in: RoundedRectangle(cornerRadius: WatchPageMetrics.groupRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: WatchPageMetrics.groupRadius, style: .continuous))
    }
}

/// A section's title: 13 pt capitals.
struct WatchSectionTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.footnote)
            .textCase(.uppercase)
            .foregroundStyle(WatchPageColors.caption)
            .padding(.horizontal, WatchPageMetrics.rowInset)
            .padding(.top, 24)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The sentence under a group.
struct WatchFootnote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(WatchPageColors.caption)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, WatchPageMetrics.rowInset)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// A row's insets and least height inside a `WatchGroup`.
    func watchRow() -> some View {
        padding(.horizontal, WatchPageMetrics.rowInset)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: WatchPageMetrics.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// A switch in the page's own two colours.
///
/// Drawn, because the system's switch takes a tint for on and nothing for
/// off, and the design gives both. It is a button underneath, so a press and
/// a VoiceOver activation arrive the one way, and to assistive technology it
/// says what the system's switch says: that it is one, and whether it is on.
struct WatchSwitch: View {
    let label: String
    let identifier: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Capsule()
                .fill(isOn ? WatchPageColors.switchOn : WatchPageColors.switchOff)
                .frame(width: 51, height: 31)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.15), radius: 1.5, y: 1)
                        .padding(2)
                }
                .animation(.easeOut(duration: 0.18), value: isOn)
                .opacity(isEnabled ? 1 : 0.5)
                // The switch is 31 points tall and a finger is not.
                .frame(minHeight: WatchPageMetrics.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityLabel(label)
        // As the system's own switch reports itself: "1" for on.
        .accessibilityValue(isOn ? "1" : "0")
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier(identifier)
    }
}

/// A row with a title and a switch.
struct WatchSwitchRow: View {
    let title: String
    let identifier: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Said by the switch, which carries it as its label.
                .accessibilityHidden(true)
            WatchSwitch(label: title, identifier: identifier, isOn: $isOn)
        }
        .watchRow()
    }
}

/// Where a row's cover goes when the library has no book to draw one from:
/// a book the Watch holds that this iPhone's catalogue no longer lists.
struct WatchCoverPlaceholder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Metrics.radiusSmall, style: .continuous)
            .fill(WatchPageColors.barTrack)
            .aspectRatio(Metrics.coverAspect, contentMode: .fit)
            .overlay {
                Image(systemName: "book.closed")
                    .font(.footnote)
                    .foregroundStyle(WatchPageColors.caption)
            }
    }
}
