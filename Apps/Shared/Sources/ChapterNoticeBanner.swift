import IssaCore
import IssaUI
import SwiftUI

/// A chapter that would not open — or narration that would not play — said
/// over the page for a few seconds; narration that stopped or would not start
/// is said until it is tapped away or narration plays again.
///
/// A notice rather than the failure screen: the chapter the reader was on is
/// still laid out and still theirs. It goes on its own, and is spoken, because
/// a page that simply did not turn says nothing to anyone who cannot see the
/// banner.
///
/// One view for the phone, the Mac and the television. The two copies that
/// were in `ReaderView` and `TVReadalongView` differed only in size and in
/// whether a tap takes the banner down, and a change to what a notice *does* —
/// the announcement, the lifetime, which notice a timer may dismiss — had to
/// be made twice.
struct ChapterNoticeBanner: View {
    /// How the banner is drawn where it is shown.
    struct Style {
        var font: Font
        var horizontalPadding: CGFloat
        var verticalPadding: CGFloat
        var shadowOpacity: Double
        var shadowRadius: CGFloat
        var shadowOffset: CGFloat
        var maxWidth: CGFloat?
        /// How long it stays before it takes itself down, unless the notice
        /// `persists`.
        var lifetime: Duration
        /// The same for a notice that offers something to do: long enough to
        /// read it and reach its button.
        var actionLifetime: Duration
        /// Whether a tap takes it down. Not on the television: the remote's
        /// focus belongs to the page, and a select press there plays narration.
        var dismissesOnTap: Bool

        /// The phone's and the Mac's.
        static let reader = Style(
            font: Typography.footnote,
            horizontalPadding: Metrics.spacing16, verticalPadding: Metrics.spacing12,
            shadowOpacity: 0.15, shadowRadius: 12, shadowOffset: 4,
            maxWidth: nil, lifetime: .seconds(5), actionLifetime: .seconds(8), dismissesOnTap: true)

        /// `reader` at ten-foot size.
        static let television = Style(
            font: Typography.sans(26),
            horizontalPadding: Metrics.spacing24, verticalPadding: Metrics.spacing16,
            shadowOpacity: 0.2, shadowRadius: 16, shadowOffset: 6,
            maxWidth: 1100, lifetime: .seconds(6), actionLifetime: .seconds(6), dismissesOnTap: false)
    }

    let model: ReaderModel
    let style: Style

    /// How long a notice stays before it takes itself down here, or nil for
    /// one that waits to be tapped away or for narration to play again.
    /// Narration that stopped is not news that can expire: a reader who
    /// looked away for five seconds came back to a play button and silence.
    static func lifetime(of notice: ReaderModel.ChapterNotice, in style: Style) -> Duration? {
        if notice.persists { return nil }
        return notice.action == nil ? style.lifetime : style.actionLifetime
    }

    /// What VoiceOver is told when a notice goes up: its words, and the
    /// button's where there is one to find.
    static func spoken(_ notice: ReaderModel.ChapterNotice, in style: Style) -> String {
        guard let action = notice.action, style.dismissesOnTap else { return notice.message }
        return "\(notice.message). \(title(of: action))"
    }

    /// The words on a notice's button.
    static func title(of action: ReaderModel.ChapterNotice.Action) -> String {
        switch action {
        case .listenToReadAlong: ReadAlongOffer.listenTitle
        }
    }

    /// Does what a notice's button offers, once the notice is down.
    private func perform(_ action: ReaderModel.ChapterNotice.Action) {
        switch action {
        case .listenToReadAlong:
            Task { await model.switchToReadAlong() }
        }
    }

    var body: some View {
        if let notice = model.chapterNotice {
            HStack(spacing: style.horizontalPadding) {
                Text(notice.message)
                    .font(style.font)
                    .foregroundStyle(model.style.theme.text)
                    .multilineTextAlignment(.center)
                // Only where a press can reach it: on the television the
                // remote's focus is the page's, and nothing offers an action
                // there.
                if let action = notice.action, style.dismissesOnTap {
                    Button(Self.title(of: action)) {
                        model.dismissChapterNotice(notice)
                        perform(action)
                    }
                    .buttonStyle(.plain)
                    .font(style.font.weight(.semibold))
                    .foregroundStyle(model.style.theme.accentText)
                    .accessibilityIdentifier("reader.notice.action")
                }
            }
                .padding(.horizontal, style.horizontalPadding)
                .padding(.vertical, style.verticalPadding)
                // The page's own surface, as the selection menu has it: a
                // system material goes dark over a light page in Dark Mode.
                .background(
                    model.style.theme.background,
                    in: RoundedRectangle(cornerRadius: Metrics.radiusLarge, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Metrics.radiusLarge, style: .continuous)
                        .stroke(model.style.theme.text.opacity(0.15), lineWidth: 1))
                .shadow(color: .black.opacity(style.shadowOpacity),
                        radius: style.shadowRadius, y: style.shadowOffset)
                .frame(maxWidth: style.maxWidth)
                .transition(.opacity)
                .allowsHitTesting(style.dismissesOnTap)
                .onTapGesture { model.dismissChapterNotice(notice) }
                .task(id: notice.id) {
                    AccessibilityNotification.Announcement(Self.spoken(notice, in: style)).post()
                    // One that persists waits for a tap, or for narration to
                    // play again (`ReaderModel.narrationPlayed`).
                    guard let lifetime = Self.lifetime(of: notice, in: style) else { return }
                    try? await Task.sleep(for: lifetime)
                    model.dismissChapterNotice(notice)
                }
                .onDisappear {
                    // Where it cannot be tapped away — the television — it goes
                    // with the screen, so it cannot stay for ever.
                    if notice.persists, !style.dismissesOnTap { model.dismissChapterNotice(notice) }
                }
        }
    }
}

extension ReaderTheme {
    /// The accent, dark enough to be read as words on this page: a button
    /// with no fill behind it.
    ///
    /// `accent` is a fill. On the two light pages it is 2.7:1 against the
    /// paper, so words there take the darker tangerine the rest of the app
    /// sets its text buttons in (`Palette.tangerineText`); on the dark pages
    /// the accent is already light enough.
    var accentText: Color {
        isDark ? accent : Color(hex: Palette.tangerineText.light)
    }
}
