import IssaWatchCore
import SwiftUI

// The Watch's buttons and cards, drawn in the design's colours. Styles of
// their own, not the system's tinted ones: those draw a prominent button's
// label in white, and the design's is the dark ink on orange.

/// The primary button: a full-width pill in the accent, its label in the
/// dark ink drawn on it.
struct WatchPrimaryButtonStyle: ButtonStyle {
    /// The home screen's Resume: the one big button, taller than a pill.
    var isLarge = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font((isLarge ? Font.headline : Font.body).weight(.semibold))
            .foregroundStyle(WatchColors.onAccent.color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: isLarge ? 46 : WatchMetrics.pillHeight)
            .background(WatchColors.accent.color, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The grey button: a full-width pill in the control colour.
struct WatchSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: WatchMetrics.pillHeight)
            .background(WatchColors.control.color, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The button that confirms a removal: red-tinted, never the accent.
struct WatchDestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(WatchColors.destructiveText.color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: WatchMetrics.pillHeight)
            .background(WatchColors.destructiveFill.color, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A grey link: for the way to the last resort, which is not a button to be
/// pressed by accident.
struct WatchLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote)
            .foregroundStyle(WatchColors.secondaryText.color)
            .underline()
            .frame(maxWidth: .infinity, minHeight: 30)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension View {
    /// A row or a panel on the card colour.
    func watchCard(selected: Bool = false) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? WatchColors.selectedFill.color : WatchColors.card.color,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(WatchColors.selectedBorder.color, lineWidth: WatchMetrics.selectedBorderWidth)
                }
            }
    }

    /// A list row's own background, on the card colour, for a `List` whose
    /// rows are drawn by the system.
    func watchListRow(selected: Bool = false) -> some View {
        listRowBackground(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? WatchColors.selectedFill.color : WatchColors.card.color)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                WatchColors.selectedBorder.color, lineWidth: WatchMetrics.selectedBorderWidth)
                    }
                })
    }
}

/// A screen that is a heading, a few words and one or two buttons: most of
/// the Watch's screens that are not lists.
///
/// One column inside the screen's margins, which scrolls when the words wrap
/// at a larger text size, so nothing is ever cut off.
struct WatchMessageScreen<Symbol: View, Actions: View>: View {
    let heading: String
    let message: String?
    @ViewBuilder var symbol: Symbol
    @ViewBuilder var actions: Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                symbol
                Text(heading)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("watch.message.heading")
                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(WatchColors.secondaryText.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("watch.message.body")
                }
                VStack(spacing: 6) { actions }
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
    }
}

extension WatchMessageScreen where Symbol == EmptyView {
    init(heading: String, message: String?, @ViewBuilder actions: () -> Actions) {
        self.init(heading: heading, message: message, symbol: { EmptyView() }, actions: actions)
    }
}

/// A round orange badge with a glyph in the dark ink: the tick on Ready
/// offline and Finished.
struct WatchBadge: View {
    let systemName: String
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(WatchColors.onAccent.color)
            .frame(width: size, height: size)
            .background(WatchColors.accent.color, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A progress ring: the track in the control colour, what has arrived in the
/// accent, and whatever is put in the middle.
struct WatchProgressRing<Center: View>: View {
    let fraction: Double
    var lineWidth: CGFloat = 7
    @ViewBuilder var center: Center

    var body: some View {
        ZStack {
            Circle().stroke(WatchColors.progressTrack.color, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(WatchColors.progressFill.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
        }
        .padding(lineWidth / 2)
    }
}
