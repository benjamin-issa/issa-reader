#if !os(tvOS)
import IssaUI
import SwiftUI

/// One line of "What is sent when you ask", the section under the cards on
/// Settings › Ask AI.
///
/// The cards say where a question can go and name what each is sent in a
/// band. This is the same in one place and in sentences: what goes to each
/// place, what a question across a series, a follow-up and a spoken question
/// add to it, the one identifier that travels with a question, and what no
/// question takes with it. The section was added in 1.11.0 (79), when a
/// review found that nothing in Settings said a series question sends
/// passages from the earlier books as well.
///
/// The order is the order the section is read in: the places first, as the
/// cards above list them, then what changes what they are sent, then what
/// never is.
enum AskSentFact: String, CaseIterable, Hashable {
    /// Answered here: nothing leaves.
    case device
    case appleServers
    case accounts
    case series
    /// A book added from the reader's files is asked about as any other is.
    case ownFiles
    case followUp
    case voice
    /// The caching identifier OpenAI is sent with a question.
    case openAICode
    case neverSent

    /// The rows the section shows on this device, in order.
    ///
    /// Every row but two is true of any reader, connected to anything or to
    /// nothing, so a reader sees what an account would be sent before adding
    /// one. The two that depend on the device follow the cards above, so the
    /// section never names a place the page does not show.
    ///
    /// - Parameters:
    ///   - deviceAnswers: whether this device can run Apple Intelligence at
    ///     all (`AskDefaults.supported`): the device's card then says
    ///     "Nothing leaves", and otherwise that it cannot answer.
    ///   - appleServersShown: whether the page draws the card for Apple's
    ///     servers.
    static func shown(deviceAnswers: Bool, appleServersShown: Bool) -> [AskSentFact] {
        allCases.filter { fact in
            switch fact {
            case .device: deviceAnswers
            case .appleServers: appleServersShown
            default: true
            }
        }
    }

    @MainActor var text: String {
        switch self {
        case .device: AskAICopy.sentDevice
        case .appleServers: AskAICopy.sentApple
        case .accounts: AskAICopy.sentAccounts
        case .series: AskAICopy.sentSeries
        case .ownFiles: AskAICopy.sentOwnFiles
        case .followUp: AskAICopy.sentFollowUp
        case .voice: AskAICopy.sentVoice
        case .openAICode: AskAICopy.sentOpenAICode
        case .neverSent: AskAICopy.sentNever
        }
    }

    /// The places take their cards' icons, so a row is found from its card.
    var symbol: String {
        switch self {
        case .device: "lock"
        case .appleServers: "cloud"
        case .accounts: "key"
        case .series: "books.vertical"
        case .ownFiles: "folder"
        case .followUp: "bubble.left.and.bubble.right"
        case .voice: "mic"
        case .openAICode: "number"
        case .neverSent: "hand.raised"
        }
    }
}

/// The section's card: an icon and a sentence or two per row, as the cards
/// above it list what a place costs (`AskFactRow`).
///
/// A grid, where those are rows of their own: an icon is as wide as it is
/// drawn, and nine sentences that each start a few points left or right of
/// the last read as a ragged edge. The grid gives the icons one column, as
/// wide as the widest, and the sentences one edge.
struct AskWhatIsSentCard: View {
    let facts: [AskSentFact]

    var body: some View {
        // Wider apart than a card's one-line facts: most of these wrap, and
        // at 8 points a row's second line sat as close to the next row as to
        // its own first.
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 12) {
            ForEach(facts, id: \.self) { fact in
                GridRow {
                    Image(systemName: fact.symbol)
                        .font(.subheadline)
                        .foregroundStyle(Palette.inkSecondary)
                        .gridColumnAlignment(.center)
                        .accessibilityHidden(true)
                    Text(fact.text)
                        .font(.subheadline)
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.ask.sent.\(fact.rawValue)")
                }
            }
        }
        .askCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.ask.sent")
    }
}
#endif
