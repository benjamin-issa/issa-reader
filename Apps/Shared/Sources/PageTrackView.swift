import IssaRender
import IssaUI
import SwiftUI

/// One page, as plain values: everything `PageSurface` draws it from.
///
/// What lets a page keep drawing after the model has moved on. A turn commits
/// first and animates after, so the page sliding away is no longer the model's
/// page by the time it moves — it is this, taken just before.
struct PageSnapshot: Equatable {
    let layout: ChapterLayout
    /// Which pagination of `layout` this is (`ChapterLayout.pagination`). It is
    /// re-paginated in place, so nothing about the class says it changed, and a
    /// page drawn from the last pagination was blank on iPhone Duo's outer
    /// display, and on its spread stopped short of lines the next page did not
    /// start with.
    let revision: Int
    let page: RenderedPage
    let activeFragment: String?
    let annotations: [PageSurface.AnnotationBlock]
    let selection: NSRange?
    let theme: ReaderTheme
    let highlight: Color
    let highlightStyle: HighlightBlock.Style

    /// The layout by identity: it is a class, re-paginated in place, and two
    /// snapshots of different layouts are different pages whatever their
    /// numbers say.
    static func == (lhs: PageSnapshot, rhs: PageSnapshot) -> Bool {
        lhs.layout === rhs.layout && lhs.revision == rhs.revision && lhs.page == rhs.page
            && lhs.activeFragment == rhs.activeFragment && lhs.annotations == rhs.annotations
            && lhs.selection == rhs.selection && lhs.theme == rhs.theme
            && lhs.highlight == rhs.highlight && lhs.highlightStyle == rhs.highlightStyle
    }
}

/// What turning one page that way would show.
enum NeighbourPreview: Equatable {
    case page(PageSnapshot)
    /// The next chapter is still being read: a blank page in the paper's
    /// colour follows the finger until it arrives.
    case pending
    /// Nothing that way — the first or last page of the book.
    case none
}

/// The page, and the page it is turning to.
///
/// The outer view reads the model, which is how the live page follows the
/// narration as it always has; the layer inside reads only the turner, so a
/// finger moving the page re-evaluates offsets and nothing else.
///
/// The caller makes it one accessibility element with `PageAccessibility`,
/// outside the motion, saying what the model says: the page being turned to is
/// the page the moment the turn is made, and the one sliding away is not there
/// at all. Outside rather than in here so the television can put it where it
/// always was, around the focusable page.
struct PageTrackView: View {
    let model: ReaderModel
    let turner: PageTurner
    /// The page's own size, inside its margins.
    let pageSize: CGSize
    /// The margins each page is drawn inside. A page slides with its margins,
    /// so the whole width of the reader travels and no text is ever cut by a
    /// stationary edge.
    let insets: EdgeInsets
    var allowsCurlGestures = true
    var curlTopExtension: CGFloat = 0
    var curlBottomExtension: CGFloat = 0
    var curlToolbar: AnyView? = nil
    var curlFooter: AnyView? = nil

    var body: some View {
        // Read in the body, not inside the renderer closure — observation tracks
        // what a body touches.
        let page = PageTrackPage(snapshot: model.currentSnapshot(), paper: model.style.theme.background,
                                 pageSize: pageSize, insets: insets)
        #if os(iOS)
        if turner.style == .curl {
            // Include the chrome in the sheet without changing the frame
            // used for pagination, selection coordinates or accessibility.
            let sheet = PageTrackPage(
                snapshot: page.snapshot, paper: page.paper, pageSize: page.pageSize,
                insets: EdgeInsets(top: insets.top + curlTopExtension, leading: insets.leading,
                                   bottom: insets.bottom + curlBottomExtension, trailing: insets.trailing))
            PageCurlView(model: model, turner: turner, page: sheet, key: model.pageKey,
                         allowsGestures: allowsCurlGestures, toolbar: curlToolbar, footer: curlFooter)
                .frame(width: sheet.width, height: sheet.height)
                .offset(y: -curlTopExtension)
                .frame(width: page.width, height: page.height, alignment: .top)
        } else {
            PageTrackLayer(turner: turner, page: page)
        }
        #else
        PageTrackLayer(turner: turner, page: page)
        #endif
    }
}

/// The same page artwork is hosted by SwiftUI for slides and UIKit for curls.
struct PageTrackPage: View, Equatable {
    var snapshot: PageSnapshot?
    let paper: Color
    let pageSize: CGSize
    let insets: EdgeInsets

    var width: CGFloat { pageSize.width + insets.leading + insets.trailing }
    var height: CGFloat { pageSize.height + insets.top + insets.bottom }

    var body: some View {
        if let snapshot {
            PageSurface(snapshot, size: pageSize)
                .equatable()
                .padding(insets)
                .background(paper)
                .environment(\.layoutDirection, .leftToRight)
        } else {
            paper.frame(width: width, height: height)
        }
    }

    func replacingSnapshot(with snapshot: PageSnapshot?) -> Self {
        PageTrackPage(snapshot: snapshot, paper: paper, pageSize: pageSize, insets: insets)
    }
}

private struct PageTrackLayer: View {
    let turner: PageTurner
    let page: PageTrackPage

    private var width: CGFloat { page.width }
    private var height: CGFloat { page.height }

    var body: some View {
        TimelineView(.animation(paused: turner.motion == nil)) { context in
            let scene = turner.scene
            let placement = scene.map {
                PageTurn.placement(
                    style: turner.style, direction: $0.direction,
                    progress: turner.progress(at: context.date.timeIntervalSinceReferenceDate),
                    width: width)
            }
            let liveArrives = scene?.liveIsArriving ?? false
            let liveX = placement.map { liveArrives ? $0.arrivingX : $0.leavingX } ?? 0
            let otherX = placement.map { liveArrives ? $0.leavingX : $0.arrivingX } ?? 0
            let liveOnTop = placement.map { liveArrives == $0.arrivingOnTop } ?? true

            ZStack(alignment: .topLeading) {
                // Always here, and always first: the page on screen keeps one
                // identity from rest, through the turn, to rest again, so its
                // canvas is never torn down and redrawn when a turn ends.
                page
                    .offset(x: liveX)
                    .zIndex(liveOnTop ? 2 : 0)
                if let scene {
                    switch scene.other {
                    case let .page(snapshot): page.replacingSnapshot(with: snapshot).offset(x: otherX).zIndex(liveOnTop ? 0 : 2)
                    case .blank: page.replacingSnapshot(with: nil).offset(x: otherX).zIndex(liveOnTop ? 0 : 2)
                    }
                }
                if let placement, placement.shadowOpacity > 0 {
                    LinearGradient(
                        colors: [.black.opacity(placement.shadowOpacity), .black.opacity(0)],
                        startPoint: .leading, endPoint: .trailing,
                    )
                    .frame(width: PageTurn.shadowWidth, height: height)
                    .offset(x: placement.shadowX)
                    .zIndex(1)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            // Turns are physical: forward is the page moving left whatever the
            // language of the interface around it.
            .environment(\.layoutDirection, .leftToRight)
            .clipped()
        }
        // The turner moves the page by its own clock. Nothing above — the
        // chrome's fade, the chapter notice — may animate it as well.
        .transaction { $0.animation = nil }
    }
}
