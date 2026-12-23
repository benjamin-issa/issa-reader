#if !os(tvOS)
import IssaRender
import IssaUI
import SwiftUI

/// What the scroll view tells what is drawn in it, and beside it.
@Observable
@MainActor
final class ScrollWindow {
    /// The pages of the chapter that are drawn.
    var pages: Range<Int> = 0 ..< 0
    var phase = ChapterPull.Phase.idle
    /// How much of the way the pull has gone.
    var progress: CGFloat = 0
    /// Which end is waiting for its chapter to be ready.
    var waiting: ChapterPull.Edge?
    /// Counts the times a pull has gone far enough: one tap of the haptic each.
    var armings = 0
    /// Where the footer is in the view at rest, when any of it is.
    var footerFrame: ClosedRange<CGFloat>?
    /// Where the footer's words are, in the chapter's own coordinates.
    var footerWords: CGRect?
    /// What is pressed to go on: those words, with a finger's room round them.
    /// The blank beside them is the page like any other.
    var footerButton: CGRect? {
        footerWords.map { $0.insetBy(dx: -Metrics.spacing16, dy: min(($0.height - 44) / 2, 0)) }
    }
    /// Goes past an end of the chapter, as letting go of a pull does.
    @ObservationIgnored var goPast: ((Bool) -> Void)?
}

/// Everything drawn on the scrolling page: the chapter's pages one under
/// another, and the words at its ends.
struct ScrollColumnView: View {
    fileprivate nonisolated static let space = "reader.chapter"

    let model: ReaderModel
    let window: ScrollWindow
    let column: ScrollColumn
    let width: CGFloat
    /// Goes on to the next chapter, where a press on the footer is this view's
    /// to hear: on the Mac. On iPhone and iPad it is the scroll view's.
    var onNext: (() -> Void)?

    var body: some View {
        let extent = model.scrollExtent
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(model.scrollTiles(window.pages), id: \.tile.index) { tile, snapshot in
                ScrollTileView(tile: tile, snapshot: snapshot, width: column.width)
                    .offset(x: column.x, y: tile.top)
            }
            ChapterEnds(model: model, window: window, onNext: onNext)
        }
        .frame(width: width, height: extent.height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        // Text is laid out left to right by the chapter itself, whatever the
        // app's language does with its own screens.
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// One page of the chapter, as the scrolling page draws it: a few lines more
/// than it shows, cut to its own. See `ScrollTile`.
struct ScrollTileView: View {
    let tile: ScrollTile
    let snapshot: PageSnapshot
    let width: CGFloat

    var body: some View {
        PageSurface(snapshot, size: CGSize(width: width, height: tile.page.height))
            .equatable()
            .offset(y: -tile.overlap)
            .frame(width: width, height: tile.height, alignment: .top)
            .clipped()
    }
}

/// Apart from the pages, because it changes with every frame of a pull and they
/// do not.
private struct ChapterEnds: View {
    let model: ReaderModel
    let window: ScrollWindow
    let onNext: (() -> Void)?

    var body: some View {
        let extent = model.scrollExtent
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            footer
                .frame(maxWidth: .infinity)
                .frame(height: extent.tail)
                .offset(y: extent.content)
            if window.phase == .pulling(.top) || window.phase == .armed(.top) || window.waiting == .top {
                end(.top)
                    .frame(maxWidth: .infinity)
                    .frame(height: extent.tail, alignment: .bottom)
                    .offset(y: -extent.tail)
                    .opacity(window.waiting == .top ? 1 : min(window.progress * 1.5, 1))
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let onNext, model.hasChapter(forward: true) {
            Button(action: onNext) {
                end(.bottom).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            end(.bottom)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(ScrollColumnView.space))
                } action: { window.footerWords = $0 }
        }
    }

    private func end(_ edge: ChapterPull.Edge) -> some View {
        ChapterEnd(
            words: ChapterEnd.Words(
                edge: edge, past: model.pastEnd(forward: edge.isForward), phase: window.phase),
            theme: model.style.theme,
            progress: window.phase == .pulling(edge) || window.phase == .armed(edge) ? window.progress : nil,
            isArmed: window.phase == .armed(edge), isWaiting: window.waiting == edge)
    }
}
#endif
