#if !os(tvOS)
import IssaUI
import SwiftUI

/// One place a question can be answered, as a card: what it is, whether it
/// is the default, how it is turned on, what it sends, what it costs, and
/// whose privacy policy governs it.
///
/// Used for this device, Apple's servers and the reader's own accounts, so
/// the three read the same way and differ only in what they say.
struct AskPlaceCard<Trailing: View, Content: View>: View {
    let symbol: String
    let tone: BandTone
    let title: String
    var isDefault = false
    let subtitle: String
    var subtitleColor: Color = Palette.inkSecondary
    var disclosure: AskDisclosure?
    /// What the place is sent, as a line in its band in place of the labels
    /// (`AskDisclosureBand.sentence`).
    var bandSentence: String?
    var facts: [AskFact] = []
    var governedBy: AskGovernedBy?
    var identifier: String
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                AskIconCircle(symbol: symbol, tone: tone)
                VStack(alignment: .leading, spacing: 2) {
                    AskTitleWithBadge(title: title, isDefault: isDefault, font: .headline)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(subtitleColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                trailing()
            }
            if let disclosure {
                AskDisclosureBand(disclosure: disclosure, sentence: bandSentence, identifier: "\(identifier).band")
            }
            if !facts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(facts, id: \.self) { AskFactRow(fact: $0) }
                }
            }
            if let governedBy { governedBy }
            content()
        }
        .askCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

extension AskPlaceCard where Content == EmptyView {
    init(
        symbol: String, tone: BandTone, title: String, isDefault: Bool = false, subtitle: String,
        subtitleColor: Color = Palette.inkSecondary, disclosure: AskDisclosure? = nil, bandSentence: String? = nil,
        facts: [AskFact] = [], governedBy: AskGovernedBy? = nil, identifier: String,
        @ViewBuilder trailing: @escaping () -> Trailing,
    ) {
        self.init(
            symbol: symbol, tone: tone, title: title, isDefault: isDefault, subtitle: subtitle,
            subtitleColor: subtitleColor, disclosure: disclosure, bandSentence: bandSentence, facts: facts,
            governedBy: governedBy, identifier: identifier, trailing: trailing, content: { EmptyView() },
        )
    }
}

/// One line of what a place costs or does, with its icon.
struct AskFact: Hashable {
    var symbol: String
    var text: String
}

struct AskFactRow: View {
    let fact: AskFact
    var font: Font = .subheadline

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: fact.symbol)
                .font(font)
                .foregroundStyle(Palette.inkSecondary)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            Text(fact.text)
                .font(font)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The 40-point circle a card's icon sits in, tinted for what the place sends.
struct AskIconCircle: View {
    let symbol: String
    let tone: BandTone
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .regular))
            .foregroundStyle(tone.ink.color)
            .frame(width: size, height: size)
            .background(tone.badge.color, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A title, and the DEFAULT badge beside it when it is the default. The badge
/// wraps under a long title rather than squeezing it.
struct AskTitleWithBadge: View {
    let title: String
    let isDefault: Bool
    var font: Font = .headline

    var body: some View {
        FlowRow(spacing: 8) {
            Text(title)
                .font(font)
                .foregroundStyle(Palette.ink)
            if isDefault { AskDefaultBadge() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isDefault ? "\(title), default" : title)
    }
}

struct AskDefaultBadge: View {
    var body: some View {
        Text(AskAICopy.badgeDefault)
            .font(.caption2.weight(.bold))
            .tracking(0.4)
            .foregroundStyle(Palette.tangerineText.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(Palette.tangerinePressed, lineWidth: 1))
            .fixedSize()
            .accessibilityIdentifier("ask.defaultBadge")
    }
}

/// The small rounded chip used for "Recommended" and the picker's summaries.
struct AskChip: View {
    let symbol: String?
    let title: String
    let tone: BandTone
    var filled = true

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol).font(.caption2.weight(.semibold)).accessibilityHidden(true)
            }
            Text(title).font(.footnote.weight(.semibold))
        }
        .foregroundStyle(tone.ink.color)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(filled ? tone.fill.color : Color.clear, in: Capsule())
    }
}

extension View {
    /// A card on the paper: the surface, a hairline, and a generous corner.
    func askCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Palette.border, lineWidth: 1),
            )
    }

    /// A group of plain rows on the paper, as Settings draws its own.
    func askRowGroup() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// A section's heading on the Ask AI pages.
struct AskSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The sentence under a group of rows.
struct AskSectionNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Palette.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The primary button: white on dark tangerine, full width.
struct AskPrimaryButtonStyle: ButtonStyle {
    var fullWidth = true
    /// A button that cannot be pressed says so: "Check Key" with the field
    /// empty looked exactly like one that could.
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .opacity(isEnabled ? 1 : 0.7)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                Palette.tangerineButton.color.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.35),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A text button in the dark tangerine.
struct AskTextButtonStyle: ButtonStyle {
    var color: Color = Palette.tangerineText.color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(color.opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.6 : 1))
            .contentShape(Rectangle())
    }
}
#endif
