#if os(macOS)
import AppKit
import IssaRender
import IssaUI
import SwiftUI

/// The chapter as one long page, on the Mac.
///
/// It goes from chapter to chapter by the button at the end of each, and by the
/// menu. There is no pulling past the end here: that asks where a finger went
/// down and when it lifted, which a trackpad says and a wheel does not, and a
/// gesture that works with one and not the other is not one to teach.
struct ReaderScrollView: View {
    let model: ReaderModel
    let touches: PageTouches
    let column: ScrollColumn
    let placement: PagePlacement
    let scroll: ScrollSetting
    let topExtension: CGFloat
    let readsAloud: Bool
    let onMiddle: (CGPoint) -> Void

    @State private var window = ScrollWindow()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MacScrollingChapter(
            reader: self, landing: model.landing, revision: model.layoutRevision,
            reduceMotion: reduceMotion, window: window)
            .accessibilityHidden(true)
            .overlay(alignment: .top) {
                if let place = window.footerFrame, model.hasChapter(forward: true) {
                    let words = ChapterEnd.Words(
                        edge: .bottom, past: model.pastEnd(forward: true), phase: .idle)
                    Color.clear
                        .frame(height: place.upperBound - place.lowerBound)
                        .frame(maxWidth: .infinity)
                        .accessibilityElement()
                        .accessibilityLabel([words.line, words.title].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { window.goPast?(true) }
                        .offset(y: place.lowerBound)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct MacScrollingChapter: NSViewRepresentable {
    let reader: ReaderScrollView
    let landing: PageLanding?
    let revision: Int
    let reduceMotion: Bool
    let window: ScrollWindow

    func makeCoordinator() -> MacChapterScroller { MacChapterScroller(reader, window: window) }

    func makeNSView(context: Context) -> MacChapterScroller.Holder {
        let holder = MacChapterScroller.Holder()
        context.coordinator.attach(to: holder)
        return holder
    }

    func updateNSView(_ holder: MacChapterScroller.Holder, context: Context) {
        context.coordinator.update(reader, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ holder: MacChapterScroller.Holder, coordinator: MacChapterScroller) {
        coordinator.detach()
    }
}

/// Runs the Mac's scroll view: `ChapterScroller` for a wheel and a trackpad.
@MainActor
final class MacChapterScroller: NSObject {
    final class Holder: NSView {
        let scrollView = NSScrollView()
        var onLayout: (() -> Void)?

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            onLayout?()
        }
    }

    private struct Shape: Equatable {
        var extent: ScrollExtent
        var setting: ScrollSetting
        var size: CGSize
        var column: ScrollColumn
        var revision: Int
    }

    private var reader: ReaderScrollView
    private let window: ScrollWindow
    private var reduceMotion = false
    private weak var holder: Holder?
    private var hosting: NSHostingView<MacColumn>?
    private var appliedShape: Shape?
    private var appliedLanding: Int?
    /// Set while the page is being put somewhere. The clip view says where it is
    /// within the call that moves it, so this is all it takes to tell the app's
    /// moves from the reader's.
    private var isPlacing = false
    private var settling: Task<Void, Never>?
    private var turning: Task<Void, Never>?

    private var model: ReaderModel { reader.model }

    init(_ reader: ReaderScrollView, window: ScrollWindow) {
        self.reader = reader
        self.window = window
    }

    func attach(to holder: Holder) {
        self.holder = holder
        let scrollView = holder.scrollView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        let hosting = NSHostingView(rootView: column)
        hosting.safeAreaRegions = []
        hosting.sizingOptions = []
        scrollView.documentView = hosting
        self.hosting = hosting
        holder.addSubview(scrollView)
        holder.onLayout = { [weak self] in self?.apply() }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(moved), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        window.goPast = { [weak self] in self?.goPast(forward: $0) }
    }

    func detach() {
        NotificationCenter.default.removeObserver(self)
        settling?.cancel()
        turning?.cancel()
        settle()
        window.goPast = nil
        holder?.onLayout = nil
    }

    func update(_ reader: ReaderScrollView, reduceMotion: Bool) {
        self.reader = reader
        self.reduceMotion = reduceMotion
        holder?.scrollView.scrollerKnobStyle = model.style.theme.isDark ? .light : .dark
        apply()
    }

    private var column: MacColumn {
        MacColumn(
            reader: reader, window: window, width: holder?.bounds.width ?? 0,
            onNext: { [weak self] in self?.goPast(forward: true) })
    }

    /// The height of the chapter and the place in it, in one pass.
    private func apply() {
        guard let holder, let hosting, holder.bounds.width > 0, holder.bounds.height > 0,
              model.scrolled != nil else { return }
        let shape = Shape(
            extent: model.scrollExtent, setting: reader.scroll, size: holder.bounds.size,
            column: reader.column, revision: model.layoutRevision)
        let landing = model.landing
        guard shape != appliedShape || landing?.serial != appliedLanding else { return }
        let reshaped = shape != appliedShape
        settling?.cancel()
        // The same place on a window of another shape: where the reader had got
        // to is theirs, and is said before the page is laid out again.
        if landing?.serial == appliedLanding { settle() }
        appliedShape = shape
        appliedLanding = landing?.serial

        isPlacing = true
        defer { isPlacing = false }
        let scrollView = holder.scrollView
        if reshaped {
            scrollView.frame = holder.bounds
            scrollView.contentInsets = NSEdgeInsets(
                top: reader.scroll.above, left: 0, bottom: reader.scroll.below, right: 0)
            hosting.rootView = column
            hosting.frame = CGRect(x: 0, y: 0, width: holder.bounds.width, height: shape.extent.height)
            scrollView.tile()
        }
        draw(at: model.scrollTop)
        hosting.layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: model.scrollTop - reader.scroll.above))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        findFooter()
    }

    private func draw(at top: CGFloat) {
        guard let layout = model.layout, let holder else { return }
        let height = holder.bounds.height
        let pages = layout.pageIndices(from: top - height / 2, to: top + height * 1.5)
        if pages != window.pages { window.pages = pages }
    }

    private func findFooter() {
        guard let holder else { return }
        let extent = model.scrollExtent
        let start = reader.scroll.above + extent.content - model.scrollTop
        let frame = start + 44 <= holder.bounds.height ? start ... (start + max(extent.tail, 44)) : nil
        if frame != window.footerFrame { window.footerFrame = frame }
    }

    @objc private func moved() {
        guard !isPlacing, let scrollView = holder?.scrollView else { return }
        let top = scrollView.contentView.bounds.minY + reader.scroll.above
        draw(at: top)
        model.readerScrolled(to: top)
        if window.footerFrame != nil { window.footerFrame = nil }
        // A trackpad says when it has finished and a wheel does not, so both go
        // by the page having stopped.
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.settle()
        }
    }

    private func settle() {
        model.readerScrollSettled()
        findFooter()
    }

    private func goPast(forward: Bool) {
        guard turning == nil else { return }
        settling?.cancel()
        settle()
        let source = model.pullSource
        turning = Task { [weak self] in
            await self?.turn(forward: forward, from: source)
            self?.turning = nil
        }
    }

    private func turn(forward: Bool, from source: ChapterPull.Source) async {
        if case .chapter(_, isReady: false) = model.pastEnd(forward: forward) {
            window.waiting = forward ? .bottom : .top
            model.prefetchNeighbours()
            await model.neighbourSettled(forward: forward)
        }
        defer { window.waiting = nil }
        guard !Task.isCancelled, model.pullSource == source else { return }
        await model.turnChapter(forward: forward)
    }
}

/// The column, and what a click on it does. The pointer is on the column itself
/// here, so its place is the column's and `PagePlacement` is told where that is
/// at the moment of the click.
private struct MacColumn: View {
    let reader: ReaderScrollView
    let window: ScrollWindow
    let width: CGFloat
    let onNext: () -> Void

    @State private var isDown = false
    @State private var isSelecting = false
    @State private var pointer = CGPoint.zero

    var body: some View {
        ScrollColumnView(
            model: reader.model, window: window, column: reader.column, width: width, onNext: onNext)
            .contentShape(Rectangle())
            .modifier(DoubleClick(enabled: reader.readsAloud) { reader.touches.doubleTapped(at: $0, in: placement) })
            .onTapGesture { location in
                reader.touches.tapped(in: .middle) {
                    reader.onMiddle(CGPoint(
                        x: location.x, y: location.y - reader.model.scrollTop + reader.scroll.above))
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDown {
                            isDown = true
                            reader.touches.began()
                        }
                        pointer = value.location
                        if isSelecting { reader.touches.select(to: value.location, in: placement) }
                    }
                    .onEnded { _ in
                        isDown = false
                        isSelecting = false
                    })
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                    reader.touches.held(at: pointer, in: placement)
                    isSelecting = reader.touches.selecting
                })
    }

    private var placement: PagePlacement {
        PagePlacement(column: reader.column, above: reader.scroll.above - reader.model.scrollTop)
    }
}

private struct DoubleClick: ViewModifier {
    let enabled: Bool
    let action: (CGPoint) -> Void

    func body(content: Content) -> some View {
        if enabled { content.onTapGesture(count: 2) { action($0) } } else { content }
    }
}
#endif
