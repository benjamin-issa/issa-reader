import IssaWatchCore
import SwiftUI

// What the player's screens are drawn from: a card, the two kinds of pill
// button, the round badge over a confirmation, and a cover.

/// A card: a row of a list, a chip, the panel behind a notice.
struct PlayerCard: ViewModifier {
    /// Highlighted: the darker orange fill with the accent round it.
    var isSelected = false
    /// On a lowered wrist: the darkest fill, and never the highlight.
    var isDimmed = false
    var horizontal: CGFloat = 9
    var vertical: CGFloat = 7

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: WatchPlayerMetrics.cardCorner, style: .continuous)
        content
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill.color, in: shape)
            .overlay {
                if isSelected, !isDimmed {
                    shape.strokeBorder(
                        WatchColors.selectedBorder.color, lineWidth: WatchMetrics.selectedBorderWidth)
                }
            }
    }
}

extension PlayerCard {
    fileprivate var fill: WatchRGB {
        if isDimmed { return WatchColors.Dimmed.progressTrack }
        return isSelected ? WatchColors.selectedFill : WatchColors.card
    }
}

extension View {
    func playerCard(isSelected: Bool = false) -> some View {
        modifier(PlayerCard(isSelected: isSelected))
    }
}

/// The primary button: a full-width pill in the accent, its label in the dark
/// ink drawn on it.
struct PlayerPrimaryButtonStyle: ButtonStyle {
    var height = WatchMetrics.pillHeight

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption2.weight(.semibold))
            .foregroundStyle(WatchColors.onAccent.color)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(WatchColors.accent.color, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The second button beside or under a primary one: the same pill in grey.
struct PlayerGreyButtonStyle: ButtonStyle {
    var height = WatchMetrics.pillHeight
    var font = Font.caption2.weight(.semibold)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(WatchColors.control.color, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A button reduced to its outline, for the dimmed screen.
struct PlayerGhostButtonStyle: ButtonStyle {
    var height = WatchMetrics.pillHeight
    var font = Font.caption2.weight(.semibold)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font)
            .foregroundStyle(WatchColors.Dimmed.ghostText.color)
            .frame(maxWidth: .infinity, minHeight: height)
            .overlay { Capsule().strokeBorder(WatchColors.Dimmed.ghostBorder.color, lineWidth: 1.5) }
    }
}

/// The round badge over a confirmation: a glyph in the ink on the accent.
struct PlayerBadge: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: WatchPlayerMetrics.badge * 0.5, weight: .semibold))
            .foregroundStyle(WatchColors.onAccent.color)
            .frame(width: WatchPlayerMetrics.badge, height: WatchPlayerMetrics.badge)
            .background(WatchColors.accent.color, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A book's cover at a given side, or the book glyph where there is none.
struct PlayerCover: View {
    let image: Image?
    let title: String
    let side: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: WatchPlayerMetrics.coverCorner, style: .continuous)
        Group {
            if let image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    WatchColors.card.color
                    Image(systemName: "book.closed.fill")
                        .font(.system(size: side * 0.4))
                        .foregroundStyle(WatchColors.secondaryText.color)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        // The cover stands for the book, and says which.
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isImage)
    }
}

/// The words of a screen that is one heading, a line under it and buttons.
struct PlayerHeading: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.headline)
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PlayerCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(WatchColors.secondaryText.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
