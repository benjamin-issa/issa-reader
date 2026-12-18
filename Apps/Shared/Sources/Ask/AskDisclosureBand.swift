#if !os(tvOS)
import IssaAsk
import IssaUI
import SwiftUI

/// What one place a question can go is sent, said one way everywhere.
///
/// Every screen that names a destination — the cards in Settings, the
/// consent screens, the key pages, the manage pages and the Ask sheet —
/// says it with this band: a heading ("Sent to Apple when you ask with it")
/// and, where anything leaves, the same labels, *Your question*, *The book so
/// far* and *Earlier books, if you ask across the series*. One component, so
/// the same fact never reads two ways. The two cards in Settings that send
/// (Apple's servers and the accounts) put the Default picker's line in place
/// of the labels (1.12.1), so the page says it once, in the same words.
struct AskDisclosure: Hashable {
    enum Kind: Hashable {
        /// Nothing leaves the device.
        case device
        /// Sent to Apple's servers.
        case apple
        /// Sent to a company under the reader's own account.
        case provider
        /// This place cannot answer here.
        case warning
    }

    /// One thing a place is sent, as the band names it in a label.
    enum Sent: Hashable, CaseIterable {
        case question
        case book
        /// Passages from the earlier books of a series, and only for a
        /// question asked across it (1.11.0). Until build 79 no band named
        /// it: the one sentence about it was the caption under the Ask
        /// sheet's send buttons.
        case earlierBooks

        @MainActor var title: String {
            switch self {
            case .question: AskAICopy.labelQuestion
            case .book: AskAICopy.labelBook
            case .earlierBooks: AskAICopy.labelEarlierBooks
            }
        }

        var symbol: String {
            switch self {
            case .question: "text.bubble"
            case .book: "book.closed"
            case .earlierBooks: "books.vertical"
            }
        }
    }

    var kind: Kind
    var heading: String
    /// What the labels under the heading name, in order. Empty where nothing
    /// leaves, and then no label is drawn.
    var sent: [Sent]

    /// Whether any label is drawn: whenever something is sent.
    var showsLabels: Bool { !sent.isEmpty }

    var tone: BandTone {
        switch kind {
        case .device: Palette.Band.device
        case .apple: Palette.Band.apple
        case .provider: Palette.Band.provider
        case .warning: Palette.Band.warning
        }
    }

    var symbol: String {
        switch kind {
        case .device: "lock"
        case .apple, .provider: "arrow.up.right"
        case .warning: "exclamationmark.triangle"
        }
    }

    @MainActor static var device: AskDisclosure {
        AskDisclosure(kind: .device, heading: AskAICopy.bandDevice, sent: [])
    }

    @MainActor static var apple: AskDisclosure {
        AskDisclosure(kind: .apple, heading: AskAICopy.bandApple, sent: Sent.allCases)
    }

    @MainActor static var accounts: AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandAccounts, sent: Sent.allCases)
    }

    @MainActor static func provider(_ kind: ProviderKind) -> AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandProvider(kind), sent: Sent.allCases)
    }

    @MainActor static var chatGPT: AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandChatGPT, sent: Sent.allCases)
    }

    @MainActor static func key(_ kind: ProviderKind) -> AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandKey(kind), sent: Sent.allCases)
    }

    @MainActor static func server(_ host: String) -> AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandServer(host), sent: Sent.allCases)
    }

    static func warning(_ sentence: String) -> AskDisclosure {
        AskDisclosure(kind: .warning, heading: sentence, sent: [])
    }

    /// The Ask sheet's caption for the place a question is going.
    ///
    /// - Parameter offersSeries: whether the sheet is offering to ask this
    ///   question across the series. The sheet speaks for one book, so where
    ///   it has no earlier book to send it does not name any; Settings,
    ///   which speaks for every book, always does.
    @MainActor static func caption(
        for answerer: AskAnswerer, authMethod: AIKeys.AuthMethod, offersSeries: Bool, serverHost: String? = nil,
    ) -> AskDisclosure {
        let sent = offersSeries ? Sent.allCases : [.question, .book]
        switch answerer {
        case .device:
            return .device
        case .cloud:
            return AskDisclosure(kind: .apple, heading: AskAICopy.bandApple, sent: sent)
        case .anthropic, .openAI:
            return AskDisclosure(
                kind: .provider,
                heading: authMethod == .chatGPTOAuth
                    ? AskAICopy.sheetCaptionChatGPT
                    : AskAICopy.sheetCaptionKey(answerer.provider ?? .anthropic),
                sent: sent,
            )
        case .openAICompatible:
            return AskDisclosure(
                kind: .provider,
                heading: serverHost.map(AskAICopy.sheetCaptionServer) ?? AskAICopy.sheetCaptionKey(.openAICompatible),
                sent: sent,
            )
        }
    }
}

/// The tinted band itself.
struct AskDisclosureBand: View {
    let disclosure: AskDisclosure
    /// What the place is sent, as a line, drawn in place of the labels: the
    /// Apple's-servers card and the accounts card in Settings (1.12.1), where
    /// the line is the one the Default picker shows (`AskAICopy.sent(for:)`).
    /// Nil everywhere else, which keeps the labels.
    var sentence: String? = nil
    var identifier: String? = nil

    var body: some View {
        let ink = disclosure.tone.ink.color
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: disclosure.symbol)
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
                Text(disclosure.heading)
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(ink)
            if let sentence {
                Text(sentence)
                    .font(.footnote)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else if disclosure.showsLabels {
                // Wrapped, and a label wider than the band wraps inside its
                // own chip: the third is a clause, not two words, and on a
                // 375-point phone or at the larger text sizes it does not fit
                // on a line.
                FlowRow(spacing: 6) {
                    ForEach(disclosure.sent, id: \.self) { sent in
                        AskDisclosureLabel(symbol: sent.symbol, title: sent.title)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(disclosure.tone.fill.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        // One element, read as one sentence: "Sent to Apple when you ask with
        // it: Your question, The book so far, Earlier books, if you ask
        // across the series.", or with the line in place of the labels.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sentence.map { disclosure.spoken(sentence: $0) } ?? disclosure.spoken)
        .modifier(BandIdentifier(identifier: identifier))
    }

    /// The band's identifier where it was given one, and none of its own
    /// otherwise: most bands are found by what they say.
    private struct BandIdentifier: ViewModifier {
        let identifier: String?

        func body(content: Content) -> some View {
            if let identifier {
                content.accessibilityIdentifier(identifier)
            } else {
                content
            }
        }
    }
}

extension AskDisclosure {
    /// The band as VoiceOver reads it: the heading, then everything it names
    /// as sent.
    @MainActor var spoken: String {
        guard showsLabels else { return heading }
        return "\(heading): \(sent.map(\.title).joined(separator: ", "))"
    }

    /// The band as VoiceOver reads it where a line stands in place of the
    /// labels: the heading, then the line.
    func spoken(sentence: String) -> String {
        "\(heading): \(sentence)"
    }
}

/// One of the things that are sent, drawn as a small chip in the band.
private struct AskDisclosureLabel: View {
    let symbol: String
    let title: String
    /// A capsule while the label is on one line, at any text size: a corner
    /// wider than half the chip is drawn as half of it. A label that has
    /// wrapped keeps this corner, where a capsule two lines tall would be all
    /// curve.
    @ScaledMetric(relativeTo: .footnote) private var corner: CGFloat = 14

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(Palette.inkSecondary)
            Text(title)
                .font(.footnote)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .background(Palette.surface, in: shape)
        .overlay(shape.strokeBorder(Palette.border, lineWidth: 1))
    }
}

/// "Governed by {Company}'s privacy policy.", with the name a link: the one
/// thing said about what happens after something is sent.
struct AskGovernedBy: View {
    struct Policy: Hashable {
        var name: String
        var url: URL
    }

    let policies: [Policy]
    /// The sentence's start: "Governed by" everywhere on Apple's platforms.
    var lead: String = AskAICopy.governedBy
    /// Plain text used when no fixed third-party privacy policy URL exists
    /// (for a reader's own OpenAI-compatible server).
    var plainText: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.shield")
                .font(.footnote)
                .foregroundStyle(Palette.inkSecondary)
                .accessibilityHidden(true)
            Group {
                if let plainText {
                    Text(plainText)
                } else {
                    Text(attributed)
                }
            }
            .font(.footnote)
            .foregroundStyle(Palette.inkSecondary)
            .tint(Palette.tangerineText.color)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("ask.governedBy")
    }

    /// "Governed by Apple’s privacy policy." or "Governed by OpenAI’s or
    /// Anthropic’s privacy policy.", each name linked.
    private var attributed: AttributedString {
        var text = AttributedString(lead + " ")
        if policies.count == 1, let policy = policies.first {
            var link = AttributedString(policy.name)
            link.link = policy.url
            text += link
        } else {
            for (index, policy) in policies.enumerated() {
                // "OpenAI’s" — the name and its possessive, linked; the shared
                // "privacy policy" follows once, after the last.
                let possessive = policy.name.replacingOccurrences(of: " privacy policy", with: "")
                var link = AttributedString(possessive)
                link.link = policy.url
                if index > 0 { text += AttributedString(index == policies.count - 1 ? " or " : ", ") }
                text += link
            }
            text += AttributedString(" privacy policy")
        }
        text += AttributedString(".")
        return text
    }

    @MainActor static var apple: AskGovernedBy {
        AskGovernedBy(policies: [Policy(name: AskAICopy.applePolicyName, url: AskAICopy.applePrivacyURL)])
    }

    @MainActor static func provider(_ kind: ProviderKind) -> AskGovernedBy {
        if let url = kind.privacyPolicyURL {
            return AskGovernedBy(policies: [Policy(name: AskAICopy.policyName(kind), url: url)])
        }
        return AskGovernedBy(policies: [], plainText: AskAICopy.serverGovernedBy)
    }

    @MainActor static var accounts: AskGovernedBy {
        AskGovernedBy(policies: AskDefaults.providerOrder.compactMap { kind in
            kind.privacyPolicyURL.map { Policy(name: AskAICopy.policyName(kind), url: $0) }
        })
    }
}
#endif
