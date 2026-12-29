import IssaWatchCore
import SwiftUI

/// What the Now Playing page's buttons do.
struct NowPlayingActions {
    var playPause: () -> Void = {}
    var back: () -> Void = {}
    var forward: () -> Void = {}
    /// The chip, and the bar's Change: opens the Sound list.
    var openSound: () -> Void = {}
    /// "Back to 4h 12m".
    var goBack: () -> Void = {}
    /// A double tap, where the wearer has set it to add a bookmark.
    var bookmark: () -> Void = {}
}

/// The words under "Picked up from…", ready to draw.
struct PickedUpNotice: Equatable {
    var source: String
    var back: String

    init(_ pickedUp: ResumeDecision.PickedUp) {
        source = PositionAttribution.text(for: pickedUp.source)
        back = WatchPlayerText.backTo(place: pickedUp.wayBack)
    }
}

/// The first page of the player: the cover with the chapter beside it, the
/// bar across the chapter, the time left in the book, and three controls.
///
/// It draws what it is handed and decides one thing, which is what there is
/// room for. Nothing on the page changes size but the cover: on a shorter
/// screen, or with a chip above or a bar below, the cover is what gives way
/// first, and only then a line of words.
struct NowPlayingPage: View {
    let content: NowPlayingPresentation
    var cover: Image?
    var arrangement = NowPlayingArrangement.controls
    var badge: SoundBadge?
    /// "AirPods Pro disconnected", while that is why the book is paused.
    var disconnected: String?
    var pickedUp: PickedUpNotice?
    /// The volume, 0...1, while its bar is on screen.
    var volume: Double?
    /// Whether a press of Play is waiting on the Watch.
    var isStarting = false
    /// Whether a double tap adds a bookmark, not plays and pauses.
    var doubleTapBookmarks = false
    var actions = NowPlayingActions()

    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        VStack(alignment: .leading, spacing: WatchPlayerMetrics.rowGap) {
            // Above the controls, all the room there is and no more. The
            // controls sit low, where a thumb is; and a page taller than
            // its screen is centred on it by the system, with its top under
            // the title.
            GeometryReader { room in
                let sides = WatchPlayerMetrics.coverSides.map { fitted($0, in: room.size.width) }
                // Everything above the controls, in the first form that
                // fits, richest first. The cover gives way before any words
                // do, and then the space between the lines: watchOS 27.3
                // sets small text further apart than 27.0 did, and on the
                // smallest Watch that alone would cost the page a line.
                // Then the words, the ones that say least first: the
                // line about the book, which the bar's own clocks half
                // answer; the book's title, which the cover beside it says
                // already; the clocks; and only then, with nothing else
                // left to give, the cover.
                ViewThatFits(in: .vertical) {
                    upper(cover: sides[0], clocks: true, bookLine: true)
                    upper(cover: sides[1], clocks: true, bookLine: true)
                    upper(cover: sides[2], clocks: true, bookLine: true)
                    upper(cover: sides[3], clocks: true, bookLine: true)
                    upper(cover: sides[1], clocks: true, bookLine: true, close: true)
                    upper(cover: sides[2], clocks: true, bookLine: true, close: true)
                    upper(cover: sides[3], clocks: true, bookLine: true, close: true)
                    upper(cover: sides[1], clocks: true, bookLine: false)
                    upper(cover: sides[2], clocks: true, bookLine: false)
                    upper(cover: sides[3], clocks: true, bookLine: false)
                    upper(cover: sides[2], clocks: true, bookLine: false, bookTitle: false)
                    upper(cover: sides[3], clocks: true, bookLine: false, bookTitle: false)
                    upper(cover: sides[2], clocks: false, bookLine: false)
                    upper(cover: sides[3], clocks: false, bookLine: false)
                    upper(cover: 0, clocks: false, bookLine: false)
                    upper(cover: sides[2], clocks: false, bookLine: false, bookTitle: false)
                    upper(cover: sides[3], clocks: false, bookLine: false, bookTitle: false)
                    upper(cover: 0, clocks: false, bookLine: false, bookTitle: false)
                }
                .frame(width: room.size.width, height: room.size.height, alignment: .top)
                .clipped()
            }
            controls
            if showsSpeakerBar { speakerBar }
        }
        .padding(.horizontal, WatchMetrics.edgePadding)
        // Up to the title bar: the system leaves a gap under it as deep as
        // a line of small text, and a page this full has a use for half.
        .padding(.top, -WatchPlayerMetrics.titleGapTaken)
        // Down to the design's own margin from the bottom of the glass. The
        // system keeps a page further from it than that, for the corners,
        // which a row of round buttons with a gap at each end clears anyway.
        .padding(.bottom, WatchPlayerMetrics.bottomMargin)
        .ignoresSafeArea(.container, edges: .bottom)
        .overlay(alignment: .trailing) { volumeBar }
        .background {
            // A double tap set to bookmark needs a button to press, and the
            // page has none to show for it.
            if doubleTapBookmarks, !isDimmed {
                Button(WatchPlayerText.addBookmark, action: actions.bookmark)
                    .handGestureShortcut(.primaryAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    private var showsSpeakerBar: Bool { badge == .speakerBar }

    /// The width the words beside the cover are owed: "CHAPTER" and its
    /// number on one line, at whatever size the wearer reads text.
    @ScaledMetric(relativeTo: .footnote) private var wordsWidth = WatchPlayerMetrics.wordsWidth

    /// The largest cover, no bigger than the one asked for, that leaves the
    /// words their width: a rung is chosen for its height, and a cover that
    /// fits the height of a narrow screen can still squeeze the chapter's
    /// number off the end of its line.
    private func fitted(_ side: Double, in width: Double) -> Double {
        WatchPlayerMetrics.coverSides.first {
            $0 <= side && width - $0 - WatchPlayerMetrics.coverGap >= wordsWidth
        } ?? 0
    }

    /// `close` brings the lines together. The app's own words and figures
    /// take a height from their size alone; a title keeps the height its
    /// script needs, with a little less between its lines.
    private func upper(
        cover side: Double, clocks: Bool, bookLine: Bool, bookTitle: Bool = true, close: Bool = false,
    ) -> some View {
        VStack(alignment: .leading, spacing: WatchPlayerMetrics.rowGap) {
            notice
            HStack(alignment: .top, spacing: WatchPlayerMetrics.coverGap) {
                if side > 0 {
                    if isDimmed {
                        // No cover on a lowered wrist. Its place is kept:
                        // nothing else on the page moves when the wrist does.
                        Color.clear
                            .frame(width: side, height: side)
                            .accessibilityHidden(true)
                    } else {
                        PlayerCover(image: cover, title: content.bookTitle, side: side)
                    }
                }
                titles(bookTitle: bookTitle, close: close)
            }
            progress(clocks: clocks, bookLine: bookLine)
                .lineHeight(close ? .multiple(factor: WatchPlayerMetrics.closeLineHeight) : nil)
        }
    }

    // MARK: - Above the cover

    @ViewBuilder private var notice: some View {
        if let disconnected {
            VStack(alignment: .leading, spacing: 0) {
                Text(WatchPlayerText.paused)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isDimmed ? WatchColors.Dimmed.title.color : .white)
                Text(disconnected)
                    .font(.footnote)
                    .foregroundStyle(secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .modifier(PlayerCard(isSelected: !isDimmed, isDimmed: isDimmed, vertical: 3))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(WatchPlayerText.paused), \(disconnected)")
            .accessibilityIdentifier(Identifier.disconnected)
        } else if let badge, badge != .speakerBar {
            Button(action: actions.openSound) {
                HStack(spacing: 6) {
                    Image(systemName: badge.isSpeaker ? "speaker.wave.2.fill" : "headphones")
                        .font(.footnote)
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                    switch badge {
                    case let .headphones(name):
                        Text(name).font(.caption2).foregroundStyle(primary).lineLimit(1)
                    case .speakerChip, .speakerBar:
                        VStack(alignment: .leading, spacing: 0) {
                            Text(WatchPlayerText.watchSpeaker).font(.caption2).foregroundStyle(primary)
                            Text(WatchPlayerText.usesMoreBattery)
                                .font(.footnote)
                                .foregroundStyle(secondary)
                        }
                    }
                }
                .modifier(PlayerCard(isDimmed: isDimmed, vertical: 3))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Self.chipLabel(for: badge))
            .accessibilityIdentifier(Identifier.chip)
        }
    }

    /// What the chip is read out as: where the sound is going, and for the
    /// speaker what that costs.
    static func chipLabel(for badge: SoundBadge) -> String {
        switch badge {
        case let .headphones(name): name
        case .speakerChip, .speakerBar: "\(WatchPlayerText.watchSpeaker), \(WatchPlayerText.usesMoreBattery)"
        }
    }

    // MARK: - Beside the cover

    private func titles(bookTitle: Bool, close: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label = content.chapterLabel {
                Text(label)
                    .font(.footnote)
                    .tracking(1)
                    .foregroundStyle(isDimmed ? WatchColors.Dimmed.progressFill.color : WatchColors.accent.color)
                    .lineLimit(1)
                    .lineHeight(close ? .multiple(factor: WatchPlayerMetrics.closeLineHeight) : nil)
                    .accessibilityIdentifier(Identifier.chapterLabel)
            }
            if let title = content.chapterTitle {
                Text(title)
                    .font(.caption2.weight(.semibold).leading(close ? .tight : .standard))
                    .foregroundStyle(isDimmed ? WatchColors.Dimmed.title.color : .white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(Identifier.chapterTitle)
            }
            if bookTitle {
                // As tall as its lines, whatever height the row is offered
                // first: a text offered less than two lines' worth settles
                // for one and an ellipsis.
                Text(content.bookTitle)
                    .font(.footnote.leading(close ? .tight : .standard))
                    .foregroundStyle(secondary)
                    .lineLimit(content.chapterTitle == nil ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 1)
                    .accessibilityIdentifier(Identifier.bookTitle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - The bar, and what is said under it

    @ViewBuilder
    private func progress(clocks: Bool, bookLine: Bool) -> some View {
        PlayerProgressBar(fraction: content.fraction, isDimmed: isDimmed)
        if let pickedUp {
            VStack(alignment: .leading, spacing: 3) {
                Text(pickedUp.source)
                    .font(.footnote)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier(Identifier.pickedUp)
                if isDimmed {
                    Button(pickedUp.back, action: actions.goBack)
                        .buttonStyle(PlayerGhostButtonStyle(height: 26, font: .footnote.weight(.semibold)))
                        .accessibilityIdentifier(Identifier.goBack)
                } else {
                    Button(pickedUp.back, action: actions.goBack)
                        .buttonStyle(PlayerGreyButtonStyle(height: 26, font: .footnote.weight(.semibold)))
                        .accessibilityIdentifier(Identifier.goBack)
                }
            }
            .modifier(PlayerCard(isSelected: !isDimmed, isDimmed: isDimmed, horizontal: 8, vertical: 4))
        } else {
            if clocks {
                HStack {
                    Text(content.elapsed).accessibilityIdentifier(Identifier.elapsed)
                    Spacer(minLength: 4)
                    Text(content.remaining).accessibilityIdentifier(Identifier.remaining)
                }
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(secondary)
                .padding(.top, -3)
            }
            if bookLine, !showsSpeakerBar {
                Text(content.leftInBook)
                    .font(.footnote)
                    .foregroundStyle(secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, -4)
                    .accessibilityIdentifier(Identifier.leftInBook)
            }
        }
    }

    // MARK: - The controls

    @ViewBuilder private var controls: some View {
        switch arrangement {
        case .playFirst where !content.isPlaying:
            Button(action: actions.playPause) {
                Label(WatchPlayerText.play, systemImage: "play.fill")
            }
            .buttonStyle(PlayerPrimaryButtonStyle(height: WatchPlayerMetrics.playFirstHeight))
            .handGestureShortcut(.primaryAction, isEnabled: !doubleTapBookmarks)
            .accessibilityIdentifier(Identifier.playFirst)
        default:
            HStack {
                skip("gobackward.15", WatchPlayerText.backFifteen, Identifier.back, actions.back)
                Spacer(minLength: 0)
                playPause
                Spacer(minLength: 0)
                skip("goforward.30", WatchPlayerText.forwardThirty, Identifier.forward, actions.forward)
            }
            .padding(.horizontal, 3)
        }
    }

    private var playPause: some View {
        let side = WatchPlayerMetrics.playButton
        return Button(action: actions.playPause) {
            ZStack {
                if isDimmed {
                    Circle().strokeBorder(WatchColors.Dimmed.ghostBorder.color, lineWidth: 1.5)
                } else {
                    Circle().fill(WatchColors.accent.color)
                }
                if isStarting {
                    ProgressView().tint(WatchColors.onAccent.color)
                } else {
                    Image(systemName: content.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: WatchPlayerMetrics.playGlyph, weight: .semibold))
                        .foregroundStyle(
                            isDimmed ? WatchColors.Dimmed.ghostText.color : WatchColors.onAccent.color)
                }
            }
            .frame(width: side, height: side)
        }
        .buttonStyle(.plain)
        .handGestureShortcut(.primaryAction, isEnabled: !doubleTapBookmarks)
        .accessibilityLabel(content.isPlaying ? WatchPlayerText.pause : WatchPlayerText.play)
        .accessibilityIdentifier(Identifier.playPause)
    }

    private func skip(
        _ systemImage: String, _ label: String, _ identifier: String, _ action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: WatchPlayerMetrics.skipGlyph, weight: .medium))
                .foregroundStyle(isDimmed ? WatchColors.Dimmed.secondaryText.color : .white)
                // Never smaller to the finger than the system's own controls.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - The speaker's bar, and the volume's

    private var speakerBar: some View {
        Button(action: actions.openSound) {
            HStack(spacing: 4) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                // Whole on the narrowest Watch: the words give a little in
                // size before they would lose their end.
                Text(WatchPlayerText.watchSpeaker)
                    .font(.footnote)
                    .foregroundStyle(primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(WatchPlayerText.change)
                    .font(.footnote)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background((isDimmed ? WatchColors.Dimmed.progressTrack : WatchColors.control).color, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(WatchPlayerText.watchSpeaker), \(WatchPlayerText.change)")
        .accessibilityIdentifier(Identifier.speakerBar)
    }

    @ViewBuilder private var volumeBar: some View {
        if let volume, !isDimmed {
            GeometryReader { proxy in
                let height = proxy.size.height * 0.5
                ZStack(alignment: .bottom) {
                    Capsule().fill(WatchColors.progressTrack.color)
                    Capsule().fill(.white).frame(height: max(4, height * volume))
                }
                .frame(width: 4, height: height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .padding(.trailing, 3)
            }
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    // On a lowered wrist the page is the same page in the dimmed colours:
    // nothing is taken off it but the cover, and nothing moves.

    private var primary: Color {
        isDimmed ? WatchColors.Dimmed.title.color : .white
    }

    private var secondary: Color {
        (isDimmed ? WatchColors.Dimmed.secondaryText : WatchColors.secondaryText).color
    }

    private var accent: Color {
        (isDimmed ? WatchColors.Dimmed.progressFill : WatchColors.accent).color
    }

    enum Identifier {
        static let chapterLabel = "player.chapterLabel"
        static let chapterTitle = "player.chapterTitle"
        static let bookTitle = "player.bookTitle"
        static let elapsed = "player.elapsed"
        static let remaining = "player.remaining"
        static let leftInBook = "player.leftInBook"
        static let playPause = "player.playPause"
        static let playFirst = "player.playFirst"
        static let back = "player.back15"
        static let forward = "player.forward30"
        static let chip = "player.soundChip"
        static let speakerBar = "player.speakerBar"
        static let disconnected = "player.disconnected"
        static let pickedUp = "player.pickedUp"
        static let goBack = "player.goBack"
    }
}

/// The bar across a chapter.
struct PlayerProgressBar: View {
    let fraction: Double
    var isDimmed = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill((isDimmed ? WatchColors.Dimmed.progressTrack : WatchColors.progressTrack).color)
                Capsule()
                    .fill((isDimmed ? WatchColors.Dimmed.progressFill : WatchColors.progressFill).color)
                    .frame(width: max(0, min(1, fraction)) * proxy.size.width)
            }
        }
        .frame(height: WatchPlayerMetrics.progressBarHeight)
        .accessibilityElement()
        .accessibilityLabel("Chapter progress")
        .accessibilityValue("\(Int((max(0, min(1, fraction)) * 100).rounded())) percent")
    }
}
