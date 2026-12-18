#if !os(tvOS)
import SwiftUI

extension View {
    /// "Download the search model now?", asked when a method that sends
    /// questions was switched on over a metered network (1.12.1): Download
    /// Now, or Wait for Wi-Fi.
    ///
    /// On each Ask AI page a switch can turn such a method on from: the page
    /// itself and an account's own page pushed over it. Only the one on screen
    /// asks, and only once no sheet over it is up or still going away: an
    /// alert asked for while Apple's servers' consent or the add-account
    /// sheet is sliding down is dropped, and the question with it.
    ///
    /// - Parameter sheetUp: whether a sheet this page presented is up, or has
    ///   not yet finished going (its `onDismiss` has not run).
    func askSearchModelPrompt(sheetUp: Bool) -> some View {
        modifier(AskSearchModelPrompt(sheetUp: sheetUp))
    }
}

/// "Also downloads the on-device search model (307 MB) on Wi-Fi. You can
/// remove it in Ask AI.": the line on Apple's servers' consent and on the
/// add-account screens, shown where switching the method on would download it.
struct AskSearchModelAutoNote: View {
    var body: some View {
        AskFactRow(fact: AskFact(
            symbol: "arrow.down.circle", text: AskAICopy.searchAutoNote(AskSearchModelCard.formattedSize),
        ))
        .accessibilityIdentifier("ask.searchModel.autoNote")
    }
}

private struct AskSearchModelPrompt: ViewModifier {
    let sheetUp: Bool
    @Environment(AskCoordinator.self) private var coordinator
    @State private var onScreen = false

    func body(content: Content) -> some View {
        content
            .onAppear { onScreen = true }
            .onDisappear { onScreen = false }
            .alert(AskAICopy.searchAskTitle, isPresented: presented) {
                Button(AskAICopy.searchAskNow) { coordinator.answerSearchModelPrompt(downloadNow: true) }
                    .accessibilityIdentifier("ask.searchModel.ask.now")
                Button(AskAICopy.searchAskWait, role: .cancel) { coordinator.answerSearchModelPrompt(downloadNow: false) }
                    .accessibilityIdentifier("ask.searchModel.ask.wait")
            } message: {
                Text(AskAICopy.searchAskBody(AskSearchModelCard.formattedSize))
            }
    }

    /// Up while the coordinator wants an answer and this page can show it.
    /// Its buttons answer; the binding's own write, as the alert goes, has
    /// nothing to add.
    private var presented: Binding<Bool> {
        Binding(
            get: { onScreen && !sheetUp && coordinator.asksToDownloadSearchModel },
            set: { _ in },
        )
    }
}
#endif
