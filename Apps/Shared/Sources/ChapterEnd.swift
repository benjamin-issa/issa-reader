import IssaRender
import IssaUI
import SwiftUI

extension ReaderModel {
    /// What stands past one end of the chapter on screen, for the words there.
    enum PastEnd: Equatable {
        /// The book ends here.
        case nothing
        /// A chapter, by its title: nil while it is being got ready, when it
        /// has none, and when its title is the one the reader is already under.
        case chapter(title: String?, isReady: Bool)
    }

    func pastEnd(forward: Bool) -> PastEnd {
        // The chapters either side are not observed. This is, and changes as
        // each is ready.
        _ = neighboursReady
        guard hasChapter(forward: forward) else { return .nothing }
        guard let neighbour = usableNeighbour(forward: forward) else {
            return .chapter(title: nil, isReady: false)
        }
        switch neighbour.state {
        case .pending: return .chapter(title: nil, isReady: false)
        case .nowhere: return .chapter(title: nil, isReady: true)
        case let .ready(prepared, _):
            let title = title(inSpineItem: prepared.index, atOffset: 0)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isNews = title.map { !$0.isEmpty && $0 != chapterTitle } ?? false
            return .chapter(title: isNews ? title : nil, isReady: true)
        }
    }

    /// The chapter on screen, for a pull that has to end on the one it began.
    var pullSource: ChapterPull.Source {
        ChapterPull.Source(chapter: chapterIndex, revision: layoutRevision)
    }
}

/// The words at one end of a chapter that scrolls: which chapter is past it,
/// and what a pull will do.
struct ChapterEnd: View {
    /// What the words say. Apart from the view, so a test can read them.
    struct Words: Equatable {
        var line: String
        var title: String?

        /// - Parameters:
        ///   - edge: which end of the chapter.
        ///   - past: what is past it.
        ///   - phase: how far it has been pulled.
        init(edge: ChapterPull.Edge, past: ReaderModel.PastEnd, phase: ChapterPull.Phase) {
            guard case let .chapter(title, isReady) = past else {
                line = edge.isForward ? "End of book" : ""
                return
            }
            self.title = title
            switch phase {
            case .armed(edge):
                line = edge.isForward ? "Let go to continue" : "Let go to go back"
            case .pulling(edge) where edge.isForward:
                line = "Keep pulling"
            default:
                line = if !edge.isForward { "Previous chapter" }
                    else if title == nil, isReady { "Keep reading" }
                    else { "Next chapter" }
            }
        }
    }

    let words: Words
    let theme: ReaderTheme
    /// How much of the way a pull has gone, or nil when there is none.
    let progress: CGFloat?
    let isArmed: Bool
    let isWaiting: Bool

    var body: some View {
        VStack(spacing: Metrics.spacing4) {
            Text(words.line)
                .font(Typography.subhead.weight(.semibold))
                .foregroundStyle(theme.text.opacity(0.75))
                .contentTransition(.opacity)
            if let title = words.title {
                Text(title)
                    .font(Typography.bookTitle)
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            // The room is held whether or not anything is in it, so the words
            // do not move as a pull begins.
            ZStack {
                if isWaiting {
                    ProgressView()
                        #if !os(tvOS)
                        .controlSize(.small)
                        #endif
                        .tint(theme.accent)
                } else if let progress {
                    Capsule().fill(isArmed ? theme.accent : theme.text.opacity(0.3))
                        .frame(width: Metrics.spacing48 * min(max(progress, 0), 1), height: Metrics.spacing4)
                }
            }
            .frame(height: Metrics.spacing16)
        }
        .padding(.horizontal, Metrics.spacing24)
    }

    /// How tall the end of a chapter stands, at a size of type: two lines of a
    /// title and one over it, with room round them for a finger.
    ///
    /// Worked out and not measured, because how far the chapter scrolls is
    /// settled before any of it is drawn.
    static func height(at size: DynamicTypeSize) -> CGFloat {
        let scale: CGFloat = switch size {
        case .xSmall, .small, .medium, .large: 1
        case .xLarge: 1.1
        case .xxLarge: 1.25
        case .xxxLarge: 1.4
        case .accessibility1: 1.7
        case .accessibility2: 2
        case .accessibility3: 2.4
        case .accessibility4: 2.8
        case .accessibility5: 3.2
        @unknown default: 1.4
        }
        return (132 * scale).rounded()
    }
}
