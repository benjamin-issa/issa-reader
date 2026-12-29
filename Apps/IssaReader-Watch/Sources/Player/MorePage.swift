import IssaCore
import IssaPlayback
import IssaWatchCore
import SwiftUI

/// What the More page's rows do.
struct MoreActions {
    var speed: () -> Void = {}
    var chapters: () -> Void = {}
    var sleepTimer: () -> Void = {}
    var addBookmark: () -> Void = {}
    /// Nil while no history is kept.
    var history: (() -> Void)?
    var sound: () -> Void = {}
    var playOnPhone: () -> Void = {}
}

/// The player's second page: the things worth a row each and not a place on
/// the first. A list, so the Crown scrolls it.
struct MorePage: View {
    let content: MorePresentation
    var actions = MoreActions()

    var body: some View {
        ScrollView {
            VStack(spacing: WatchPlayerMetrics.rowGap) {
                PlayerRow(
                    systemImage: "speedometer", title: WatchPlayerText.speedTitle,
                    value: content.speed, identifier: Identifier.speed, action: actions.speed)
                if let chapters = content.chapters {
                    PlayerRow(
                        systemImage: "list.bullet", title: WatchPlayerText.chaptersTitle,
                        value: chapters, identifier: Identifier.chapters, action: actions.chapters)
                }
                PlayerRow(
                    systemImage: "moon", title: WatchPlayerText.sleepTimerTitle,
                    value: content.sleepTimer, identifier: Identifier.sleepTimer, action: actions.sleepTimer)
                PlayerRow(
                    systemImage: "bookmark", title: WatchPlayerText.addBookmark,
                    identifier: Identifier.addBookmark, action: actions.addBookmark)
                if let history = actions.history {
                    PlayerRow(
                        systemImage: "clock.arrow.circlepath", title: WatchPlayerText.historyTitle,
                        identifier: Identifier.history, action: history)
                }
                PlayerRow(
                    systemImage: content.output == .speaker ? "speaker.wave.2" : "headphones",
                    title: content.output.label, identifier: Identifier.sound, action: actions.sound)
                PlayerRow(
                    systemImage: "iphone", title: WatchPlayerText.playOnPhone,
                    identifier: Identifier.playOnPhone, action: actions.playOnPhone)
            }
            .padding(.horizontal, WatchMetrics.edgePadding - 4)
        }
    }

    enum Identifier {
        static let speed = "more.speed"
        static let chapters = "more.chapters"
        static let sleepTimer = "more.sleepTimer"
        static let addBookmark = "more.addBookmark"
        static let history = "more.history"
        static let sound = "more.sound"
        static let playOnPhone = "more.playOnPhone"
    }
}

/// One row: an orange glyph, what it is, and what it is set to.
struct PlayerRow: View {
    let systemImage: String
    let title: String
    var value: String?
    var isSelected = false
    /// A tick at the trailing edge: the one of several that is in use.
    var isTicked = false
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.caption2)
                    .foregroundStyle(WatchColors.accent.color)
                    .frame(width: 20)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    Text(value)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(WatchColors.secondaryText.color)
                        .lineLimit(1)
                }
                if isTicked {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(WatchColors.accent.color)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 28)
            .playerCard(isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isTicked ? .isSelected : [])
    }
}

/// A row with no glyph, for a list of choices: the one in use is
/// highlighted and ticked.
struct PlayerChoiceRow: View {
    let title: String
    var detail: String?
    /// How many lines the detail may take.
    var detailLines = 1
    let isCurrent: Bool
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if let detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(WatchColors.secondaryText.color)
                            .lineLimit(detailLines)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(WatchColors.accent.color)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 28)
            .playerCard(isSelected: isCurrent)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// The speeds a book can play at.
struct SpeedList: View {
    let current: Double
    let choose: (Double) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: WatchPlayerMetrics.rowGap) {
                ForEach(PlaybackRate.ladder, id: \.self) { rate in
                    PlayerChoiceRow(
                        title: WatchPlayerText.speed(rate), isCurrent: abs(rate - current) < 0.001,
                        identifier: "speed.\(WatchPlayerText.speed(rate))", action: { choose(rate) })
                }
            }
            .padding(.horizontal, WatchMetrics.edgePadding - 4)
        }
        .background(WatchColors.screen.color)
        .playerTitle(WatchPlayerText.speedTitle)
    }
}

/// One chapter of the list.
struct ChapterChoice: Identifiable, Equatable {
    /// Where it is in the book's chapters, from zero.
    let id: Int
    /// Its own title, or its number where it has none worth showing.
    let title: String
    /// Its number, under a title that does not already say it.
    let detail: String?

    /// - Parameter title: the chapter's title as the book gives it.
    init(id: Int, title: String) {
        self.id = id
        let name = WatchPlayerText.chapterName(number: id + 1)
        let own = WatchPlayerText.chapterTitle(title, number: id + 1)
        self.title = own ?? name
        detail = own == nil ? nil : name
    }
}

/// A book's chapters. The one playing is highlighted, and the list opens on
/// it.
struct ChapterList: View {
    let chapters: [ChapterChoice]
    let current: Int
    let choose: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: WatchPlayerMetrics.rowGap) {
                    ForEach(chapters) { chapter in
                        PlayerChoiceRow(
                            title: chapter.title, detail: chapter.detail,
                            isCurrent: chapter.id == current,
                            identifier: "chapter.\(chapter.id)", action: { choose(chapter.id) })
                            .id(chapter.id)
                    }
                }
                .padding(.horizontal, WatchMetrics.edgePadding - 4)
            }
            .onAppear { proxy.scrollTo(current, anchor: .center) }
        }
        .background(WatchColors.screen.color)
        .playerTitle(WatchPlayerText.chaptersTitle)
    }
}

/// The sleep timer's choices.
struct SleepTimerList: View {
    let current: SleepTimer.Mode
    let choose: (SleepTimer.Mode) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: WatchPlayerMetrics.rowGap) {
                ForEach(MorePresentation.sleepChoices, id: \.self) { mode in
                    PlayerChoiceRow(
                        title: MorePresentation.title(of: mode), isCurrent: mode == current,
                        identifier: "sleep.\(MorePresentation.title(of: mode))", action: { choose(mode) })
                }
            }
            .padding(.horizontal, WatchMetrics.edgePadding - 4)
        }
        .background(WatchColors.screen.color)
        .playerTitle(WatchPlayerText.sleepTimerTitle)
    }
}

/// The book's sync history: the newest places, each a way back.
struct HistoryList: View {
    let moments: [HistoryMoment]
    let goBack: (HistoryMoment) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: WatchPlayerMetrics.rowGap) {
                Text(moments.isEmpty ? WatchPlayerText.historyIsEmpty : WatchPlayerText.historyHint)
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(moments) { moment in
                    let line = WatchHistoryLine(moment) { $0.formatted(date: .omitted, time: .shortened) }
                    PlayerChoiceRow(
                        title: line.place, detail: line.detail, detailLines: 2, isCurrent: false,
                        identifier: "history.\(line.id)", action: { goBack(moment) })
                }
            }
            .padding(.horizontal, WatchMetrics.edgePadding - 4)
        }
        .background(WatchColors.screen.color)
        .playerTitle(WatchPlayerText.historyTitle)
    }
}

extension View {
    /// A screen's title: in the title bar beside the time, in the accent.
    func playerTitle(_ title: String, isDimmed: Bool = false) -> some View {
        navigationTitle {
            Text(title)
                .foregroundStyle(
                    isDimmed ? WatchColors.Dimmed.secondaryText.color : WatchColors.accent.color)
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}
