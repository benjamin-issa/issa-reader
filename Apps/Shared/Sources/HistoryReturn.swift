import IssaCore
import IssaUI
import SwiftUI

/// What there is to say of a way back just taken, or not found: "Back at
/// Ch. 11 · 4:12", with Undo.
private struct ReturnWords: Equatable {
    static let notFound = "That place isn’t in this book any more."
    /// Listening, and the place was one read.
    static let isInThePages = "Open the book to go back to that place."

    let message: String
    let action: String
    let spoken: String
    let isUndo: Bool

    /// Nil when there is nothing to say of this book.
    @MainActor
    init?(_ bookUUID: String, in history: BookHistory) {
        if let returned = history.returned, returned.bookUUID == bookUUID {
            message = "Back at \(HistoryWords.place(returned.to))"
            action = "Undo"
            #if os(tvOS)
            spoken = "\(message)."
            #else
            spoken = "\(message). Undo available."
            #endif
            isUndo = true
        } else if history.couldNotReturn == bookUUID {
            message = history.mayBeInThePages(bookUUID) ? Self.isInThePages : Self.notFound
            action = "OK"
            spoken = message
            isUndo = false
        } else {
            return nil
        }
    }

    @MainActor
    func act(on history: BookHistory) {
        if isUndo { history.undoSoon() } else { history.dismissReturned() }
    }
}

/// Speaks the words as they go up, and takes them down once there has been
/// time to read them: longer for a reader who has to find the button first.
private struct SaysReturn: ViewModifier {
    let words: ReturnWords
    let history: BookHistory
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var hasSwitchControl

    func body(content: Content) -> some View {
        content.task(id: history.returned) {
            let said = history.returned
            AccessibilityNotification.Announcement(words.spoken).post()
            try? await Task.sleep(for: .seconds(hasVoiceOver || hasSwitchControl ? 30 : 10))
            guard !Task.isCancelled, history.returned == said else { return }
            history.dismissReturned()
        }
    }
}

#if !os(tvOS)
/// The way back just taken, said over the page.
struct HistoryReturnToast: View {
    let bookUUID: String
    @Environment(AppModel.self) private var app

    var body: some View {
        let words = ReturnWords(bookUUID, in: app.history)
        ZStack {
            if let words {
                LocalToast(message: words.message, action: words.action, spoken: words.spoken) {
                    words.act(on: app.history)
                }
                .modifier(SaysReturn(words: words, history: app.history))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: words)
    }
}

/// The morning after: the player's way back to where the sleep timer was set.
/// And once one is taken, from here or from the history, its Undo in the same
/// place and of the same size, so that nothing under the finger moves.
///
/// Draws nothing with nothing to offer, so whoever shows it keeps `timer`.
struct SleepTimerReturn: View {
    let bookUUID: String
    /// Where the timer was set, while going back there is worth offering.
    let timer: HistoryEvent?
    @Environment(AppModel.self) private var app

    var body: some View {
        if let words = ReturnWords(bookUUID, in: app.history) {
            said(words, app.history)
        } else if let timer, timer.bookUUID == bookUUID {
            offer(timer, app.history)
        }
    }

    private func said(_ words: ReturnWords, _ history: BookHistory) -> some View {
        HStack(spacing: Metrics.spacing12) {
            Text(words.message)
                .font(Typography.callout)
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(words.action) { words.act(on: history) }
                .buttonStyle(.plain)
                .font(Typography.callout.weight(.semibold))
                .foregroundStyle(Palette.tangerineText.color)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityIdentifier("toast.action")
        }
        .modifier(PlayerPill())
        .modifier(SaysReturn(words: words, history: history))
    }

    private func offer(_ timer: HistoryEvent, _ history: BookHistory) -> some View {
        Button { history.goBackSoon(bookUUID, to: timer.place) } label: {
            HStack(spacing: Metrics.spacing12) {
                Image(systemName: "arrow.uturn.backward")
                    .font(Typography.callout.weight(.semibold))
                    .foregroundStyle(Palette.tangerineText.color)
                Text("Back to where you set the timer")
                    .font(Typography.callout.weight(.semibold))
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(HistoryTime(now: history.now()).clock(timer.at))
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkCaption.color)
            }
            .modifier(PlayerPill())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.backToTimer")
    }
}

private struct PlayerPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Metrics.spacing16)
            .frame(maxWidth: 520, minHeight: 50)
            .background(Palette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.outline.color, lineWidth: 1))
            .contentShape(Capsule())
    }
}
#else
/// The television's: said and gone. A button here would take the remote's
/// focus from the page, and the way back from it is the first line of the
/// history.
struct HistoryReturnNote: View {
    let bookUUID: String
    @Environment(AppModel.self) private var app

    var body: some View {
        let words = ReturnWords(bookUUID, in: app.history)
        ZStack {
            if let words {
                Text(words.message)
                    .font(Typography.sans(26))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, Metrics.spacing24)
                    .padding(.vertical, Metrics.spacing16)
                    .background(Palette.surfaceRaised, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
                    .modifier(SaysReturn(words: words, history: app.history))
                    .transition(.opacity)
                    .accessibilityIdentifier("history.returned")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: words)
        .allowsHitTesting(false)
    }
}
#endif
