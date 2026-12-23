import IssaCore
import IssaRender
import IssaUI
import SwiftUI

/// One page of paper: the glyphs, and everything tinted underneath them.
///
/// Every input is passed in rather than read from a model, which buys two
/// things. Nothing here can change under the renderer — the television
/// crossfades an outgoing page while the model has already moved on to the
/// next, and a surface that re-read the model mid-fade would draw the wrong
/// sentence — and the view redraws only when one of these values actually
/// differs, since they are all `Equatable` or a class reference.
///
/// Nothing platform-specific, either: the phone, the Mac and the television
/// draw a page with this same view.
struct PageSurface: View {
    /// One stored highlight's rows on this page, grouped by line and kept
    /// together rather than flattened in with every other mark's.
    ///
    /// A flat list of rectangles cannot say where one highlight ends and the
    /// next begins, and filling them one at a time is what put a doubly
    /// composited band across every seam. Nor can it say where one *line* ends:
    /// flattened, a tall inline run merged with the line beneath it and the
    /// mark was painted over words the highlight does not cover.
    struct AnnotationBlock: Equatable {
        let lines: [[CGRect]]
        let tint: Annotation.Tint
    }

    let layout: ChapterLayout
    /// Which pagination of `layout`; see `PageSnapshot.revision`.
    let revision: Int
    let page: RenderedPage
    let activeFragment: String?
    let annotations: [AnnotationBlock]
    let selection: NSRange?
    let theme: ReaderTheme
    /// The fill behind the sentence being narrated, which is the reader's
    /// choice of highlighter rather than a property of the paper.
    let highlight: Color
    let highlightStyle: HighlightBlock.Style
    let size: CGSize

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, _ in
            // Everything tinted is drawn beneath the glyphs so it reads as
            // paper tint rather than a wash over the type — and each mark is
            // filled exactly once, as one block. Filling a rounded rectangle
            // per line composited a translucent colour over itself along the
            // 2 pt the two pads shared at each seam, which is the dark band
            // that used to run through every wrapped sentence.
            for block in annotations {
                context.fill(
                    Path(HighlightBlock.path(lines: block.lines, style: highlightStyle)),
                    with: .color(ReaderPalette.color(for: block.tint).opacity(0.30)),
                )
            }
            if let activeFragment {
                context.fill(
                    Path(HighlightBlock.path(
                        lines: layout.highlightLines(forFragment: activeFragment, on: page),
                        style: highlightStyle,
                    )),
                    with: .color(highlight),
                )
            }
            if let selection {
                context.fill(
                    Path(HighlightBlock.path(
                        lines: layout.lines(forRange: selection, on: page),
                        style: highlightStyle,
                    )),
                    with: .color(theme.selection),
                )
            }

            context.withCGContext { cgContext in
                layout.draw(page: page, in: cgContext)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

extension PageSurface: Equatable {
    init(_ snapshot: PageSnapshot, size: CGSize) {
        self.init(
            layout: snapshot.layout,
            revision: snapshot.revision,
            page: snapshot.page,
            activeFragment: snapshot.activeFragment,
            annotations: snapshot.annotations,
            selection: snapshot.selection,
            theme: snapshot.theme,
            highlight: snapshot.highlight,
            highlightStyle: snapshot.highlightStyle,
            size: size,
        )
    }

    /// Equal when it would draw the same thing, the layout by identity, so a
    /// page that has not changed is not redrawn for every frame of a turn that
    /// only moves it.
    nonisolated static func == (lhs: PageSurface, rhs: PageSurface) -> Bool {
        lhs.layout === rhs.layout && lhs.revision == rhs.revision && lhs.page == rhs.page
            && lhs.activeFragment == rhs.activeFragment
            && lhs.annotations == rhs.annotations && lhs.selection == rhs.selection
            && lhs.theme == rhs.theme && lhs.highlight == rhs.highlight
            && lhs.highlightStyle == rhs.highlightStyle && lhs.size == rhs.size
    }
}
