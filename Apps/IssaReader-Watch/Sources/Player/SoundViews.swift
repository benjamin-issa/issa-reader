import IssaWatchCore
import SwiftUI

/// A screen shown in place of playing: the speaker question, and the three
/// ways of saying there is nothing to play through.
struct SoundPromptView: View {
    let prompt: SoundPrompt
    /// Whether the Watch is being asked for the audio again.
    var isBusy = false
    var playOnSpeaker: () -> Void = {}
    var chooseHeadphones: () -> Void = {}
    var tryAgain: () -> Void = {}

    var body: some View {
        Group {
            switch prompt {
            case .speakerQuestion:
                ScrollView { question }
            case .connectHeadphones:
                notice(
                    glyph: "headphones",
                    heading: WatchPlayerText.connectHeadphones,
                    body: WatchPlayerText.connectHeadphonesBody,
                    button: WatchPlayerText.chooseHeadphones, action: chooseHeadphones)
            case .connectInControlCentre:
                notice(
                    glyph: "headphones",
                    heading: WatchPlayerText.connectHeadphones,
                    body: WatchPlayerText.connectInControlCentre,
                    button: WatchPlayerText.tryAgain, action: tryAgain)
            case .noSpeakerWhileCharging:
                notice(
                    glyph: "battery.100.bolt",
                    heading: WatchPlayerText.noSpeakerWhileCharging,
                    body: WatchPlayerText.noSpeakerWhileChargingBody,
                    button: WatchPlayerText.chooseHeadphones, action: chooseHeadphones)
            case .busy:
                notice(
                    glyph: "speaker.slash",
                    heading: WatchPlayerText.soundBusy,
                    body: WatchPlayerText.soundBusyBody,
                    button: WatchPlayerText.tryAgain, action: tryAgain)
            }
        }
        .disabled(isBusy)
    }

    /// The question has no picture: it is words and two answers.
    private var question: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlayerHeading(text: WatchPlayerText.speakerQuestion)
                .accessibilityIdentifier(Identifier.heading)
            PlayerCaption(text: WatchPlayerText.speakerQuestionBody)
                .accessibilityIdentifier(Identifier.body)
            Button(WatchPlayerText.playOnSpeaker, action: playOnSpeaker)
                .buttonStyle(PlayerPrimaryButtonStyle())
                .padding(.top, 3)
                .accessibilityIdentifier(Identifier.primary)
            Button(WatchPlayerText.chooseHeadphones, action: chooseHeadphones)
                .buttonStyle(PlayerGreyButtonStyle())
                .accessibilityIdentifier(Identifier.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, WatchMetrics.edgePadding)
    }

    /// A picture, a heading, a line under it and the one thing to do.
    ///
    /// All of it on one screen where there is room: the button is the way
    /// out, and must not be under the bottom of the glass. On the smallest
    /// Watch the words alone fill the screen, so the picture is what goes;
    /// and if the words are too many even so, they scroll.
    private func notice(
        glyph: String, heading: String, body: String, button: String, action: @escaping () -> Void,
    ) -> some View {
        ViewThatFits(in: .vertical) {
            words(glyph: glyph, heading: heading, body: body, button: button, action: action)
            words(glyph: nil, heading: heading, body: body, button: button, action: action)
            ScrollView {
                words(glyph: nil, heading: heading, body: body, button: button, action: action)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The button may sit lower than the system keeps a page, as a
        // list's last row does when it is scrolled to.
        .padding(.bottom, WatchPlayerMetrics.bottomMargin)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func words(
        glyph: String?, heading: String, body: String, button: String, action: @escaping () -> Void,
    ) -> some View {
        VStack(spacing: 5) {
            if let glyph {
                Image(systemName: glyph)
                    .font(.system(size: WatchPlayerMetrics.promptGlyph * 0.8))
                    .foregroundStyle(WatchColors.accent.color)
                    .frame(height: WatchPlayerMetrics.promptGlyph)
                    .accessibilityHidden(true)
            }
            PlayerHeading(text: heading)
                .accessibilityIdentifier(Identifier.heading)
            PlayerCaption(text: body)
                .accessibilityIdentifier(Identifier.body)
            Button(button, action: action)
                .buttonStyle(PlayerPrimaryButtonStyle())
                .padding(.top, 3)
                .accessibilityIdentifier(Identifier.primary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, WatchMetrics.edgePadding)
    }

    /// The title bar over each: the question is the app's, asked before the
    /// player; the rest stand where the player would.
    static func title(for prompt: SoundPrompt) -> String {
        prompt == .speakerQuestion ? WatchPlayerText.appTitle : WatchPlayerText.nowPlayingTitle
    }

    enum Identifier {
        static let heading = "sound.heading"
        static let body = "sound.body"
        static let primary = "sound.primary"
        static let secondary = "sound.secondary"
    }
}

/// The Sound list: where the sound is going, ticked, and a way to headphones.
struct SoundListView: View {
    let rows: [SoundList.Row]
    let chooseHeadphones: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: WatchPlayerMetrics.rowGap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    switch row {
                    case let .speaker(isCurrent):
                        // To read, not to choose: nothing a Watch app can
                        // call sends the sound to the speaker.
                        PlayerRow(
                            systemImage: "speaker.wave.2", title: WatchPlayerText.watchSpeaker,
                            isSelected: isCurrent, isTicked: isCurrent,
                            identifier: Identifier.speaker, action: {})
                            .allowsHitTesting(false)
                    case let .headphones(name):
                        PlayerRow(
                            systemImage: "headphones", title: name, isSelected: true, isTicked: true,
                            identifier: Identifier.headphones, action: {})
                            .allowsHitTesting(false)
                    case .chooseHeadphones:
                        PlayerRow(
                            systemImage: "headphones", title: WatchPlayerText.chooseHeadphones,
                            identifier: Identifier.choose, action: chooseHeadphones)
                    }
                }
            }
            .padding(.horizontal, WatchMetrics.edgePadding - 4)
        }
        .background(WatchColors.screen.color)
        .playerTitle(WatchPlayerText.soundTitle)
    }

    enum Identifier {
        static let speaker = "soundList.speaker"
        static let headphones = "soundList.headphones"
        static let choose = "soundList.choose"
    }
}

/// "Bookmark added".
struct BookmarkAddedView: View {
    let bookTime: TimeInterval
    let chapterNumber: Int?

    var body: some View {
        ScrollView {
            VStack(spacing: 5) {
                PlayerBadge(systemImage: "bookmark.fill")
                PlayerHeading(text: WatchPlayerText.bookmarkAdded)
                    .accessibilityIdentifier(Identifier.heading)
                PlayerCaption(
                    text: WatchPlayerText.bookmarkAddedBody(place: bookTime, chapterNumber: chapterNumber))
                    .accessibilityIdentifier(Identifier.body)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, WatchMetrics.edgePadding)
            .padding(.top, 4)
        }
    }

    enum Identifier {
        static let heading = "bookmark.heading"
        static let body = "bookmark.body"
    }
}

/// "Playing on iPhone", or "Ready on iPhone".
struct HandoffView: View {
    let outcome: WatchHandoff.Outcome
    let bookTime: TimeInterval
    let backToWatch: () -> Void
    /// "Now Playing": the iPhone's own controls. Nil where there is no app
    /// around the player to open them in.
    var nowPlaying: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(spacing: 5) {
                PlayerBadge(systemImage: "iphone")
                PlayerHeading(text: WatchHandoff.heading(for: outcome))
                    .accessibilityIdentifier(Identifier.heading)
                PlayerCaption(text: WatchPlayerText.handedOff(from: bookTime))
                    .accessibilityIdentifier(Identifier.body)
                // Once the iPhone has the book playing, its controls are what
                // a wearer who handed it over most likely wants next.
                if outcome == .playing, let nowPlaying {
                    Button(WatchPlayerText.nowPlayingTitle, action: nowPlaying)
                        .buttonStyle(PlayerPrimaryButtonStyle(height: 31))
                        .padding(.top, 3)
                        .accessibilityIdentifier(Identifier.nowPlaying)
                }
                Button(WatchPlayerText.backToWatch, action: backToWatch)
                    .buttonStyle(PlayerGreyButtonStyle(height: 31))
                    .padding(.top, 3)
                    .accessibilityIdentifier(Identifier.back)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, WatchMetrics.edgePadding)
            .padding(.top, 4)
        }
    }

    enum Identifier {
        static let heading = "handoff.heading"
        static let body = "handoff.body"
        static let back = "handoff.back"
        static let nowPlaying = "handoff.nowPlaying"
    }
}

/// "Play on iPhone", while the iPhone has yet to say what it did.
///
/// The Watch has stopped and the iPhone has been told; its answer comes once
/// it has tried to play, which can be a good ten seconds after a cold start.
/// Nothing is claimed until then.
struct HandoffWaitingView: View {
    var body: some View {
        // Laid out as the answer will be, so that the badge stays where it
        // is when the words arrive under it.
        ScrollView {
            VStack(spacing: 5) {
                PlayerBadge(systemImage: "iphone")
                ProgressView()
                    .tint(WatchColors.accent.color)
                    .frame(height: 44)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, WatchMetrics.edgePadding)
            .padding(.top, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WatchPlayerText.playOnPhone)
            .accessibilityIdentifier("handoff.waiting")
        }
    }
}

/// A book that is not on the Watch, or would not open.
struct WontPlayView: View {
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: WatchPlayerMetrics.promptGlyph * 0.8))
                .foregroundStyle(WatchColors.accent.color)
                .accessibilityHidden(true)
            PlayerHeading(text: WatchPlayerText.wontPlay)
                .accessibilityIdentifier("wontPlay.heading")
            PlayerCaption(text: WatchPlayerText.wontPlayBody)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, WatchMetrics.edgePadding)
    }
}
