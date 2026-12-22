import CoreGraphics
import Foundation

/// How a chapter is laid out on screen: cut into pages, or as one long page
/// the reader scrolls. A choice in Settings, on every platform with a finger or
/// a pointer to scroll by.
///
/// Apart from `PageTurnStyle`, which says how one page becomes the next. Reduce
/// Motion switches that off, and a page that follows the finger is not a motion
/// it has anything to say about.
public enum PageLayout: String, CaseIterable, Sendable, Identifiable {
    case pages
    case scroll

    public var id: String { rawValue }

    /// The choices this platform has. The television's page is its scrubber: a
    /// press of the remote moves the page and the voice together, and there is
    /// nothing to scroll by.
    public static var availableLayouts: [Self] { allCases.filter { $0 == $0.availableLayout } }

    /// What this platform makes of the choice.
    public var availableLayout: Self {
        #if os(tvOS)
        .pages
        #else
        self
        #endif
    }

    public var title: String {
        switch self {
        case .pages: "Pages"
        case .scroll: "Scroll"
        }
    }

    /// What was stored, or pages for nothing, and for a word this build does
    /// not know.
    public init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? .pages
    }
}

public extension ReaderLayout {
    /// The same tools in the same places, and no spread: a chapter that scrolls
    /// is one column.
    var withOneColumn: ReaderLayout { ReaderLayout(tools: tools, spread: nil, pose: pose) }
}

/// Where the one column of a chapter that scrolls stands across the page view.
public struct ScrollColumn: Equatable, Sendable {
    /// The left edge of the text, in the page view's coordinates.
    public let x: CGFloat
    /// How wide the text is set.
    public let width: CGFloat

    public init(x: CGFloat, width: CGFloat) {
        self.x = x
        self.width = width
    }

    /// The widest a line is set, in a window with room for more.
    ///
    /// About thirty-six times the size of the type, which is some seventy
    /// characters: past that the eye loses its line on the way back. A page
    /// that turns may be as wide as the reader likes, because each one starts
    /// the eye again at the top; one that scrolls has only its lines to follow.
    /// Never under six hundred points, so no phone and no narrow window is
    /// narrowed by it.
    public static func widestLine(fontSize: CGFloat) -> CGFloat {
        max(600, (fontSize * 36).rounded())
    }

    /// - Parameters:
    ///   - layout: where the reader's tools and pages would go.
    ///   - width: the page view's own width, margins included.
    ///   - margin: the page's own margin, `ReaderStyle.pageMargin`.
    ///   - fontSize: the size the text is set at.
    ///
    /// One column always, where pages would be a spread: two columns that
    /// scroll as one are not something anybody reads. On iPhone Duo's inner
    /// display lying flat it is centred, across the fold; bent like a book, no
    /// line may cross the hinge, and it takes the page after it.
    public static func resolve(
        _ layout: ReaderLayout, width: CGFloat, margin: CGFloat, fontSize: CGFloat,
    ) -> ScrollColumn {
        if layout.pose == .book, let spread = layout.spread {
            let start = layout.railSide == .leading ? layout.railWidth : 0
            return ScrollColumn(x: spread.rightX - start, width: spread.pageWidth)
        }
        let room = max(width - margin * 2, 1)
        let set = min(room, widestLine(fontSize: fontSize))
        return ScrollColumn(x: margin + ((room - set) / 2).rounded(.down), width: set)
    }
}
