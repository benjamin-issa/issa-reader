import IssaWatchCore
import SwiftUI
import WatchKit

/// Now Playing for audio on the iPhone: the system's own screen, with the
/// iPhone's controls, the Crown as its volume, and the AirPlay button.
///
/// As Apple asks of it: filling the screen, in a container that does not
/// scroll, with nothing added. It takes the app's tint. What it shows is what
/// the iPhone publishes (`NowPlayingController` there): the book, its
/// chapter, the time, the cover and the commands. The system's back chevron
/// is the way out.
struct PhoneNowPlayingView: View {
    static let identifier = "watch.phoneNowPlaying"

    var body: some View {
        NowPlayingView()
            // For the UI tests to find the screen by: a container around the
            // system view's own controls, which adds nothing to the screen.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(Self.identifier)
    }
}

/// "Playing on iPhone", and the book under it: the first screen's way back
/// to Now Playing for the iPhone's audio.
struct PhoneNowPlayingRowLabel: View {
    let row: PhoneNowPlayingRow

    var body: some View {
        PlayingRowLabel(systemImage: "iphone", title: PhoneNowPlayingRow.title, bookTitle: row.bookTitle)
    }
}

/// A row that says something is playing, and where: a glyph for the device,
/// what it says, and the book under it where it is known.
struct PlayingRowLabel: View {
    let systemImage: String
    let title: String
    let bookTitle: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(WatchColors.accent.color)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let bookTitle {
                    // Whole, as every title on the Watch is: its last word may
                    // be the one that says which book.
                    Text(bookTitle)
                        .font(.footnote)
                        .foregroundStyle(WatchColors.secondaryText.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(WatchColors.secondaryText.color)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 28)
        .watchCard()
        .contentShape(Rectangle())
    }
}

/// "Playing on Watch", pressed: the Watch's own player, on the book that is
/// sounding. Home's, as the iPhone's row is, for a wearer who has left the
/// player while it plays.
struct WatchPlayingRowButton: View {
    static let identifier = "watch.home.watchPlaying"

    @Environment(WatchAppModel.self) private var model
    let row: WatchPlayingRow

    var body: some View {
        Button { model.openWatchPlayer(bookID: row.bookID) } label: {
            PlayingRowLabel(systemImage: "applewatch", title: WatchPlayingRow.title, bookTitle: row.bookTitle)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(Self.identifier)
    }
}

/// The row, pressed: on Home and on every other first screen, since Now
/// Playing for the iPhone's audio is opened over whichever is up, and a
/// wearer who leaves it needs the way back from there.
struct PhoneNowPlayingRowButton: View {
    @Environment(WatchAppModel.self) private var model
    let row: PhoneNowPlayingRow
    let identifier: String

    var body: some View {
        Button { model.openPhoneNowPlaying() } label: {
            PhoneNowPlayingRowLabel(row: row)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// A first screen, drawn again each minute with the "Playing on iPhone" row
/// as it then stands: the iPhone's word is believed only for so long after
/// it was said (`PhoneNowPlayingRow`).
///
/// Off, it is drawn once and with no row: the same screen pushed over Home,
/// or laid over it in a sheet, where the way back is Home's own.
struct PhoneNowPlayingTimeline<Content: View>: View {
    @Environment(WatchAppModel.self) private var model
    var isOn = true
    @ViewBuilder let content: (PhoneNowPlayingRow?) -> Content

    var body: some View {
        if isOn {
            TimelineView(.everyMinute) { _ in
                content(model.phoneNowPlayingRow)
            }
        } else {
            content(nil)
        }
    }
}

extension WatchAppModel {
    /// Now Playing for the iPhone's audio, from a press: the first screen's
    /// row, or "Now Playing" after Play on iPhone. Lower in the stack
    /// already, the stack is cut back to it rather than a second pushed.
    func openPhoneNowPlaying() {
        if let next = WatchListeningRoute.path(
            path, to: .phoneNowPlaying, screen: WatchRoute.destination(of:), make: WatchRoute.init(destination:))
        {
            path = next
        }
        player.player?.phoneNowPlayingOpened()
    }

    /// The Watch's player, from Home's "Playing on Watch": its own screen
    /// if one is in the stack, and never a second for the same book. Opened
    /// without playing, so a press never stops or starts the book.
    func openWatchPlayer(bookID: String) {
        if let next = WatchListeningRoute.path(
            path, to: .watchPlayer(bookID: bookID), screen: WatchRoute.destination(of:),
            make: WatchRoute.init(destination:))
        {
            path = next
        }
    }
}
