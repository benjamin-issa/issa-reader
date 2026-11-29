#if !os(tvOS)
import IssaAsk
import IssaUI
import SwiftUI

/// What one place a question can go is sent, said one way everywhere.
///
/// Every screen that names a destination — the cards in Settings, the
/// consent screens, the key pages, the manage pages and the Ask sheet —
/// says it with this band: a heading ("Sent to Apple when you ask with it")
/// and, where anything leaves, the same two labels, *Your question* and *The
/// book so far*. One component, so the same fact never reads two ways.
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

    var kind: Kind
    var heading: String
    /// Whether the two labels are drawn: whenever something is sent.
    var showsLabels: Bool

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
        AskDisclosure(kind: .device, heading: AskAICopy.bandDevice, showsLabels: false)
    }

    @MainActor static var apple: AskDisclosure {
        AskDisclosure(kind: .apple, heading: AskAICopy.bandApple, showsLabels: true)
    }

    @MainActor static var accounts: AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandAccounts, showsLabels: true)
    }

    @MainActor static func provider(_ kind: ProviderKind) -> AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandProvider(kind), showsLabels: true)
    }

    @MainActor static var chatGPT: AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandChatGPT, showsLabels: true)
    }

    @MainActor static func key(_ kind: ProviderKind) -> AskDisclosure {
        AskDisclosure(kind: .provider, heading: AskAICopy.bandKey(kind), showsLabels: true)
    }

    static func warning(_ sentence: String) -> AskDisclosure {
        AskDisclosure(kind: .warning, heading: sentence, showsLabels: false)
    }

    /// The Ask sheet's caption for the place a question is going.
    @MainActor static func caption(for answerer: AskAnswerer, authMethod: AIKeys.AuthMethod) -> AskDisclosure {
        switch answerer {
        case .device: .device
        case .cloud: .apple
        case .anthropic, .openAI:
            AskDisclosure(
                kind: .provider,
                heading: authMethod == .chatGPTOAuth
                    ? AskAICopy.sheetCaptionChatGPT
                    : AskAICopy.sheetCaptionKey(answerer.provider ?? .anthropic),
                showsLabels: true,
            )
        }
    }
}

/// The tinted band itself.
struct AskDisclosureBand: View {
    let disclosure: AskDisclosure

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
            if disclosure.showsLabels {
                FlowRow(spacing: 6) {
                    AskDisclosureLabel(symbol: "text.bubble", title: AskAICopy.labelQuestion)
                    AskDisclosureLabel(symbol: "book.closed", title: AskAICopy.labelBook)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(disclosure.tone.fill.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        // One element, read as one sentence: "Sent to Apple when you ask with
        // it: Your question, The book so far."
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("ask.band")
    }

    private var accessibilityText: String {
        guard disclosure.showsLabels else { return disclosure.heading }
        return "\(disclosure.heading): \(AskAICopy.labelQuestion), \(AskAICopy.labelBook)"
    }
}

/// One of the two things that are sent, drawn as a small chip in the band.
private struct AskDisclosureLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(Palette.inkSecondary)
            Text(title)
                .font(.footnote)
                .foregroundStyle(Palette.ink)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .background(Palette.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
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

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.shield")
                .font(.footnote)
                .foregroundStyle(Palette.inkSecondary)
                .accessibilityHidden(true)
            Text(attributed)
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
        AskGovernedBy(policies: [Policy(name: AskAICopy.policyName(kind), url: kind.privacyPolicyURL)])
    }

    @MainActor static var accounts: AskGovernedBy {
        AskGovernedBy(policies: AskDefaults.providerOrder.map {
            Policy(name: AskAICopy.policyName($0), url: $0.privacyPolicyURL)
        })
    }
}
#endif
