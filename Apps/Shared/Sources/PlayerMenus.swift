import IssaPlayback
import IssaUI
import SwiftUI

// The player's two menus, each a view of its own that is handed only what it
// acts on, and no closure.
//
// They used to be part of `PlayerView`'s body, which reads the book's clock and
// so is drawn again at every tick, five times a second under a read-along. The
// system builds an open menu anew each time, and a finger on a row at that
// moment loses it: the row lights up, the menu stays open, and nothing is
// chosen. Nothing here reads the clock, and what they are handed is the same
// from one tick to the next, so SwiftUI leaves them alone while the rest of the
// player moves. `PlayerMenuTests` presses both while a book plays.

/// How fast the book is read.
struct PlaybackRateMenu: View {
    /// Nil before there is anything to play, and then the menu is disabled.
    let player: AudioPlayer?
    #if os(tvOS)
    /// The size of the controls it stands beside.
    var capsule = CGSize.zero
    #endif
    @Environment(PlaybackSettings.self) private var settings

    var body: some View {
        Menu {
            ForEach(PlaybackRate.ladder, id: \.self) { rate in
                Button(PlayerView.rateText(rate)) {
                    player?.rate = Float(rate)
                    settings.playbackRate = rate
                }
            }
        } label: {
            #if os(macOS)
            // Plain text. The Mac's pull-down draws its own bezel and
            // indicator around the label, so the capsule came out as a second
            // button inside the first. A pull-down rather than a pop-up: ⌘]
            // and ⌘[ step by a quarter and clamp without snapping to the
            // ladder, so 2.25× is a rate this can be showing, and a pop-up can
            // only title itself with one of its own items.
            Text(rateText)
            #elseif os(tvOS)
            Text(rateText)
                .font(Typography.sans(28, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(minWidth: capsule.width, minHeight: capsule.height)
                .padding(.horizontal, Metrics.spacing12)
                .background(Palette.ink.opacity(0.10), in: Capsule(style: .continuous))
            #else
            Text(rateText)
                .font(Typography.subhead)
                .padding(.horizontal, Metrics.spacing12)
                .padding(.vertical, Metrics.spacing8)
                .background(Palette.surface, in: Capsule())
                .foregroundStyle(Palette.ink)
            #endif
        }
        #if os(macOS)
        .help("Playback speed")
        #elseif os(tvOS)
        .buttonStyle(.plain)
        .accessibilityLabel("Playback speed")
        #endif
        .disabled(player == nil)
        .accessibilityIdentifier("player.rate")
    }

    private var rateText: String {
        PlayerView.rateText(Double(player?.rate ?? Float(settings.playbackRate)))
    }
}

/// When the book stops for the night.
struct SleepTimerMenu: View {
    /// Now Playing's timer, for the book it is playing. Nil for any other, and
    /// then the menu is disabled: an enabled moon over a nil timer was a menu
    /// whose every choice silently did nothing.
    let timer: SleepTimer?

    private var isOff: Bool { timer?.mode == SleepTimer.Mode.off }

    var body: some View {
        Menu {
            ForEach(SleepTimer.presets, id: \.self) { mode in
                Button(mode.title) { timer?.choose(mode) }
            }
            if !isOff {
                Divider()
                Button("Cancel timer", role: .destructive) { timer?.cancel() }
            }
        } label: {
            HStack(spacing: Metrics.spacing4) {
                Image(systemName: isOff ? "moon" : "moon.fill")
                    .font(.system(size: 16))
                    .accessibilityLabel(
                        timer?.mode == SleepTimer.Mode.endOfChapter ? "Sleep timer, end of chapter" : "Sleep timer")
                #if os(macOS)
                SleepTimerCountdown(timer: timer)
                #else
                // Room for the countdown, which is drawn over it from outside
                // the menu. It changes every second, and inside the menu it
                // would be one more thing to build an open one anew for.
                if case let .duration(seconds)? = timer?.mode {
                    Text(verbatim: "\(Int(seconds / 60)):00")
                        .font(SleepTimerCountdown.font)
                        .hidden()
                }
                #endif
            }
            .foregroundStyle(isOff ? Palette.inkTertiary : Palette.tangerine)
        }
        .disabled(timer == nil)
        .accessibilityIdentifier("player.sleepTimer")
        #if !os(macOS)
        .overlay(alignment: .leading) {
            HStack(spacing: Metrics.spacing4) {
                Image(systemName: "moon.fill")
                    .font(.system(size: 16))
                    .hidden()
                SleepTimerCountdown(timer: timer)
            }
            .fixedSize()
            // The whole of it opens the menu, as the moon does.
            .allowsHitTesting(false)
        }
        #endif
    }
}

/// The time the sleep timer has left, and the only view that reads it.
private struct SleepTimerCountdown: View {
    static let font = Typography.caption.monospacedDigit()

    let timer: SleepTimer?

    var body: some View {
        if let text = timer?.remainingText {
            Text(text)
                .font(Self.font)
                .foregroundStyle(Palette.tangerine)
        }
    }
}
