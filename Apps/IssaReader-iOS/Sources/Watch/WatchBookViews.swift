import IssaCore
import IssaUI
import IssaWatchCore
import SwiftUI

// What the Apple Watch adds to the app's own screens: a switch on a book's
// screen, a line under a book last listened to on the Watch, and the optional
// card that offers to carry on from there. Each draws nothing unless an Apple
// Watch with Issa Reader on it is found, so on an iPhone without one, and on
// every iPad, the screens they sit in are as they were.

/// "Keep on Apple Watch", on a book's own screen: one row in the editions
/// card, for a book with a read-along the Watch could play.
///
/// The same switch as the book's row on the Add books page, saying the same
/// things under it (`WatchAddBooks.row`).
struct WatchKeepRow: View {
    let book: Book

    var body: some View {
        if let watch = AppServices.shared.watch, let row = watch.keepRow(for: book) {
            VStack(alignment: .leading, spacing: Metrics.spacing4) {
                Toggle(isOn: Binding(get: { row.isOn }, set: { watch.keep(book.uuid, onWatch: $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PhoneWatchCopy.keepOnWatch)
                            .font(Typography.callout)
                            .foregroundStyle(Palette.ink)
                        if !row.status.isEmpty {
                            Text(row.status)
                                .font(Typography.caption)
                                .foregroundStyle(Palette.inkSecondary)
                        }
                    }
                }
                .tint(Palette.tangerine)
                .accessibilityIdentifier("bookDetail.keepOnWatch")
                WatchKeepNotes(row: row, font: Typography.caption, quiet: Palette.inkTertiary)
            }
            .padding(Metrics.spacing12)
        }
    }
}

/// "Listened on Apple Watch · 12 min ago": under a book whose place was last
/// written by the Watch (`WatchAttribution`).
struct WatchListenedLine: View {
    let book: Book

    var body: some View {
        if let line = AppServices.shared.watch?.listenedLine(for: book) {
            Text(Self.unbroken(line))
                .font(Typography.caption)
                .foregroundStyle(Palette.inkTertiary)
                .accessibilityLabel(line)
                .accessibilityIdentifier("book.listenedOnWatch")
        }
    }

    /// The line with its "12 min ago" held together. Beside a cover on a
    /// phone the line is a few points too long for its column, and broke
    /// after the number, leaving "min ago" on a line of its own.
    static func unbroken(_ line: String) -> String {
        guard let dot = line.range(of: " · ", options: .backwards) else { return line }
        return String(line[..<dot.upperBound])
            + line[dot.upperBound...].replacingOccurrences(of: " ", with: "\u{00A0}")
    }
}

/// The optional card on the Reading tab: "Continue The Time Machine", from
/// the place where the wearer stopped listening on the Watch.
///
/// Off unless "Offer to continue on iPhone" is on in Watch Settings, and
/// withdrawn as soon as the reader has carried on anywhere since
/// (`WatchContinueOffer`). "Continue" starts the book out loud from the
/// Watch's place, as "Play on iPhone" pressed on the Watch would.
struct WatchContinueCard: View {
    @Environment(AppModel.self) private var app
    @State private var isStarting = false

    var body: some View {
        if let watch = AppServices.shared.watch, let found = watch.continueOffer {
            HStack(spacing: Metrics.spacing12) {
                CoverImage(book: found.book, session: app.session)
                    .frame(width: Metrics.scaled(44))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Metrics.spacing4) {
                    Text(found.offer.title(for: found.book.title))
                        .font(Typography.bookTitle)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                    Text(found.offer.detail)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.inkSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Button(PhoneWatchCopy.continueButton) {
                    isStarting = true
                    Task {
                        await watch.carryOn(found.offer)
                        isStarting = false
                    }
                }
                .buttonStyle(WatchContinueButtonStyle())
                .disabled(isStarting)
                .accessibilityIdentifier("card.continueFromWatch.button")
            }
            .cardChrome()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("card.continueFromWatch")
        }
    }
}

/// The card's one button: white on the dark tangerine, as the app's primary
/// buttons are, and never shorter than a finger.
private struct WatchContinueButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, Metrics.spacing16)
            .frame(minHeight: 44)
            .background(Palette.tangerineButton.color, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.6)
    }
}
