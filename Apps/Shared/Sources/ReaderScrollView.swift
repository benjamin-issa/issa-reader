#if os(iOS)
import IssaRender
import IssaUI
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The chapter as one long page, on iPhone and iPad.
///
/// UIKit's scroll view, because three things here need to know what the finger
/// did and not only where the page went. The chapter changes only for a finger
/// that went down on a page already at rest at its end (`ChapterPull`); a tap
/// that stops a throw does nothing else; and a place is put back in the same
/// layout pass as the height of the chapter, so that no frame shows another.
struct ReaderScrollView: View {
    let model: ReaderModel
    let touches: PageTouches
    let column: ScrollColumn
    let placement: PagePlacement
    let scroll: ScrollSetting
    /// How far this view reaches above the page's own box, which is what the
    /// placement and everything else measure from.
    let topExtension: CGFloat
    /// Whether two taps read aloud, and so whether one has to wait to see.
    let readsAloud: Bool
    /// Follows a link in the text; nil while none are to be followed.
    let onLink: ((ChapterLink) -> Void)?
    let onMiddle: (CGPoint) -> Void

    @State private var window = ScrollWindow()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollingChapter(
            reader: self, landing: model.landing, revision: model.layoutRevision,
            theme: model.style.theme, reduceMotion: reduceMotion, window: window)
            // Said by the page's own element, which is the size of the screen
            // and not of the chapter.
            .accessibilityHidden(true)
            .overlay(alignment: .top) {
                if let place = window.footerFrame, let button = window.footerButton, model.hasChapter(forward: true) {
                    // The way on, for a reader who cannot see it or pull it: an
                    // element beside the page and not one hidden in it. The
                    // touch is the scroll view's, which knows a tap from a
                    // finger stopping a throw; and it is where that hears one.
                    Color.clear
                        .frame(width: button.width, height: button.height)
                        .accessibilityElement()
                        .accessibilityLabel(footerLabel)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("reader.nextChapter")
                        .accessibilityAction { window.goPast?(true) }
                        .offset(y: place.lowerBound + button.minY - model.scrollExtent.content)
                        .allowsHitTesting(false)
                }
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: window.armings)
    }

    private var footerLabel: String {
        let words = ChapterEnd.Words(edge: .bottom, past: model.pastEnd(forward: true), phase: .idle)
        return [words.line, words.title].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The scroll view itself.
private struct ScrollingChapter: UIViewRepresentable {
    let reader: ReaderScrollView
    /// Read here so that this is updated when any of them changes.
    let landing: PageLanding?
    let revision: Int
    let theme: ReaderTheme
    let reduceMotion: Bool
    let window: ScrollWindow

    func makeCoordinator() -> ChapterScroller { ChapterScroller(self.reader, window: window) }

    func makeUIView(context: Context) -> ChapterScroller.Holder {
        let holder = ChapterScroller.Holder()
        context.coordinator.attach(to: holder)
        return holder
    }

    func updateUIView(_ holder: ChapterScroller.Holder, context: Context) {
        context.coordinator.update(reader, reduceMotion: reduceMotion)
    }

    static func dismantleUIView(_ holder: ChapterScroller.Holder, coordinator: ChapterScroller) {
        coordinator.detach()
    }
}

/// Runs the scroll view: puts it where the model has landed, tells the model
/// where the reader has taken it, and hears the touches.
@MainActor
final class ChapterScroller: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// Holds the scroll view, and the picture of the one a chapter was left by.
    final class Holder: UIView {
        let scrollView = UIScrollView()
        var onLayout: (() -> Void)?
        /// A screen on or back, for a keyboard.
        var onStep: ((Bool) -> Void)?
        /// Whether the space bar is a key for the page. With a voice it plays.
        var takesSpace: () -> Bool = { false }

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }

        override var canBecomeFirstResponder: Bool { true }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { becomeFirstResponder() }
        }

        override var keyCommands: [UIKeyCommand]? {
            var keys: [(input: String, held: UIKeyModifierFlags)] = [
                (UIKeyCommand.inputPageDown, []), (UIKeyCommand.inputPageUp, []),
            ]
            if takesSpace() { keys += [(" ", []), (" ", .shift)] }
            return keys.map { key in
                let command = UIKeyCommand(input: key.input, modifierFlags: key.held, action: #selector(step))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        @objc private func step(_ command: UIKeyCommand) {
            onStep?(command.input != UIKeyCommand.inputPageUp && !command.modifierFlags.contains(.shift))
        }
    }

    /// Sees each finger go down, and stands in nothing's way.
    private final class FingerDown: UIGestureRecognizer {
        var onDown: ((Int) -> Void)?
        var onUp: (() -> Void)?
        private var down = 0

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            down += touches.count
            onDown?(down)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches.count) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches.count) }

        private func lift(_ count: Int) {
            down = max(down - count, 0)
            guard down == 0 else { return }
            onUp?()
            state = .failed
        }

        override func reset() {
            super.reset()
            down = 0
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }

    /// What the height and the place of the content are worked out from.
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
    private var hosting: UIHostingController<ScrollColumnView>?

    private var appliedShape: Shape?
    private var appliedLanding: Int?
    /// Whether what moves the page is the reader's hand, or was.
    private var isReaders = false
    /// Set while the page is being put somewhere, which it hears of as it does
    /// of the reader.
    private var isPlacing = false
    /// Whether it is moving to where it was put, which takes a moment.
    private var isGliding = false
    private var pull = ChapterPull()
    /// When the page last moved, on the clock touches are timed by.
    private var lastMoved: TimeInterval = 0
    /// Whether the finger down now stopped a page that was still running.
    private var stoppedPage = false
    private var turning: Task<Void, Never>?

    private let tap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let hold = UILongPressGestureRecognizer()

    private var model: ReaderModel { reader.model }
    private var scrollView: UIScrollView? { holder?.scrollView }

    init(_ reader: ReaderScrollView, window: ScrollWindow) {
        self.reader = reader
        self.window = window
    }

    // MARK: - Setting up

    func attach(to holder: Holder) {
        self.holder = holder
        let scrollView = holder.scrollView
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        // So that a chapter shorter than the screen can be pulled as well.
        scrollView.alwaysBounceVertical = true
        // The reader's place is not something a tap on the clock takes away.
        scrollView.scrollsToTop = false
        // A keyboard's screen is ours: less a line, and never past the end.
        scrollView.allowsKeyboardScrolling = false
        scrollView.delegate = self
        holder.onStep = { [weak self] in self?.model.scrollAScreen(forward: $0) }
        holder.takesSpace = { [weak self] in self?.model.hasNarration == false }
        holder.addSubview(scrollView)
        holder.onLayout = { [weak self] in self?.apply() }

        let hosting = UIHostingController(rootView: column)
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = .clear
        // Nothing in it is touched: a tap belongs to the scroll view, which
        // knows whether it stopped a throw, and is given what it was on.
        hosting.view.isUserInteractionEnabled = false
        scrollView.addSubview(hosting.view)
        self.hosting = hosting

        let finger = FingerDown()
        finger.cancelsTouchesInView = false
        finger.delaysTouchesEnded = false
        finger.delegate = self
        finger.onDown = { [weak self] in self?.fingerDown($0) }
        finger.onUp = { [weak self] in self?.fingerUp() }
        scrollView.addGestureRecognizer(finger)
        doubleTap.numberOfTapsRequired = 2
        doubleTap.addTarget(self, action: #selector(doubleTapped))
        tap.addTarget(self, action: #selector(tapRecognised))
        hold.minimumPressDuration = 0.35
        hold.addTarget(self, action: #selector(held))
        for recognizer in [doubleTap, tap, hold] {
            recognizer.delegate = self
            scrollView.addGestureRecognizer(recognizer)
        }
        window.goPast = { [weak self] in self?.goPast($0 ? .bottom : .top) }
    }

    func detach() {
        turning?.cancel()
        settle()
        window.goPast = nil
        holder?.onLayout = nil
        scrollView?.delegate = nil
    }

    func update(_ reader: ReaderScrollView, reduceMotion: Bool) {
        self.reader = reader
        self.reduceMotion = reduceMotion
        doubleTap.isEnabled = reader.readsAloud
        scrollView?.indicatorStyle = model.style.theme.isDark ? .white : .black
        apply()
    }

    private var column: ScrollColumnView {
        ScrollColumnView(
            model: model, window: window, column: reader.column, width: holder?.bounds.width ?? 0)
    }

    // MARK: - Putting the page where the model is

    /// The height of the chapter and the place in it, in one pass.
    private func apply() {
        guard let holder, let scrollView, let hosting, holder.bounds.width > 0, holder.bounds.height > 0,
              model.scrolled != nil else { return }
        // A chapter on its way in is put in place by `goPast`, when it has the
        // picture of the one it is replacing.
        let shape = Shape(
            extent: model.scrollExtent, setting: reader.scroll, size: holder.bounds.size,
            column: reader.column, revision: model.layoutRevision)
        let landing = model.landing
        guard shape != appliedShape || landing?.serial != appliedLanding else { return }
        let reshaped = shape != appliedShape
        // The same place on a screen of another shape: where the reader had got
        // to is theirs, and is said before the page is taken from under them.
        if landing?.serial == appliedLanding { settle() }
        appliedShape = shape
        appliedLanding = landing?.serial
        // Whatever they had hold of is not there any more.
        letGo()

        isPlacing = true
        defer { isPlacing = false }
        if reshaped {
            scrollView.transform = .identity
            scrollView.frame = holder.bounds
            scrollView.contentInset = UIEdgeInsets(
                top: reader.scroll.above, left: 0, bottom: reader.scroll.below, right: 0)
            scrollView.verticalScrollIndicatorInsets = scrollView.contentInset
            scrollView.contentSize = CGSize(width: holder.bounds.width, height: shape.extent.height)
            hosting.view.frame = CGRect(origin: .zero, size: scrollView.contentSize)
            hosting.rootView = column
        }
        let top = model.scrollTop
        let from = scrollView.contentOffset.y + reader.scroll.above
        // A short way within the chapter is shown on the way. Anything else is
        // somewhere else, and the reader is simply there.
        let glides = !reshaped && !reduceMotion && landing.map { Self.glides($0.reason) } ?? false
            && abs(top - from) <= shape.extent.viewport * 1.5
        draw(from: min(top, glides ? from : top), to: max(top, glides ? from : top))
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        isGliding = glides && abs(top - from) > ScrollExtent.edgeTolerance
        scrollView.setContentOffset(CGPoint(x: 0, y: top - reader.scroll.above), animated: isGliding)
        findFooter()
    }

    /// Puts a page that is on its way somewhere there at once, for a finger that
    /// has come down on it: UIKit would stop it short, at a place that is
    /// neither the one it was sent to nor one the reader chose.
    private func finishGliding() {
        guard isGliding, let scrollView else { return }
        isGliding = false
        isPlacing = true
        defer { isPlacing = false }
        draw(from: model.scrollTop, to: model.scrollTop)
        scrollView.setContentOffset(CGPoint(x: 0, y: model.scrollTop - reader.scroll.above), animated: false)
    }

    private static func glides(_ reason: PageMove) -> Bool {
        switch reason {
        case .pageTurn, .narration, .returnToVoice: true
        default: false
        }
    }

    /// Draws the pages between two tops of the view, and half a screen more
    /// each way, so that a page is there before it is scrolled to.
    private func draw(from first: CGFloat, to last: CGFloat) {
        guard let layout = model.layout, let holder else { return }
        let spare = holder.bounds.height / 2
        let pages = layout.pageIndices(
            from: first - reader.scroll.above - spare,
            to: last - reader.scroll.above + holder.bounds.height + spare)
        if pages != window.pages { window.pages = pages }
    }

    /// Where the footer is, for the element that stands for it.
    private func findFooter() {
        guard let holder else { return }
        let extent = model.scrollExtent
        let start = reader.scroll.above + extent.content - model.scrollTop
        let frame = start + 44 <= holder.bounds.height - reader.scroll.below
            ? start ... (start + max(extent.tail, 44)) : nil
        if frame != window.footerFrame { window.footerFrame = frame }
    }

    /// Ends whatever the reader's hand was doing, because the page is going
    /// somewhere else.
    private func letGo() {
        pull.cancelled()
        show(pull)
        isReaders = false
        guard let pan = scrollView?.panGestureRecognizer, pan.state == .began || pan.state == .changed
        else { return }
        pan.isEnabled = false
        pan.isEnabled = true
    }

    // MARK: - The reader scrolling

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isReaders = true
        withdrawTurn()
        // As starting to turn a page always has.
        if model.selection != nil { model.clearSelection() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let top = scrollView.contentOffset.y + reader.scroll.above
        lastMoved = CACurrentMediaTime()
        guard !isPlacing else { return }
        draw(from: top, to: top)
        guard isReaders else { return }
        model.readerScrolled(to: top)
        if window.footerFrame != nil { window.footerFrame = nil }
        guard scrollView.isTracking else { return }
        let extent = model.scrollExtent
        let overscroll = extent.overscroll(top)
        if pull.moved(overscroll: overscroll, viewport: extent.viewport, at: lastMoved) {
            window.armings += 1
        }
        show(pull, progress: abs(overscroll) / ChapterPull.threshold(viewport: extent.viewport))
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>,
    ) {
        let cancelled = scrollView.panGestureRecognizer.state == .cancelled
        let edge = cancelled ? nil : pull.ended(at: CACurrentMediaTime(), source: model.pullSource)
        pull.cancelled()
        show(pull)
        if let edge { goPast(edge) }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isGliding = false
        findFooter()
    }

    /// The page has come to rest, and that is the reader's place.
    private func settle() {
        guard isReaders else { return }
        isReaders = false
        model.readerScrollSettled()
        findFooter()
    }

    private func show(_ pull: ChapterPull, progress: CGFloat = 0) {
        if window.phase != pull.phase { window.phase = pull.phase }
        let progress = pull.phase == .idle ? 0 : progress
        if window.progress != progress { window.progress = progress }
    }

    // MARK: - Fingers

    private func fingerDown(_ count: Int) {
        if holder?.isFirstResponder == false { holder?.becomeFirstResponder() }
        guard count == 1 else {
            pull.cancelled()
            show(pull)
            return
        }
        reader.touches.began()
        let now = CACurrentMediaTime()
        let moving = scrollView?.isDecelerating == true || now - lastMoved < 0.05
        stoppedPage = moving
        finishGliding()
        pull.began(
            at: now, stillSince: moving ? nil : lastMoved, ends: turning == nil ? model.endsToPull : [],
            source: model.pullSource)
    }

    /// A finger that stopped the page and lifted without moving it: nothing
    /// says so but this.
    private func fingerUp() {
        Task { [weak self] in
            guard let self, let scrollView = self.scrollView, !scrollView.isTracking, !scrollView.isDragging,
                  !scrollView.isDecelerating else { return }
            settle()
        }
    }

    /// A touch, in the page view's coordinates.
    private func point(_ recognizer: UIGestureRecognizer) -> CGPoint {
        pagePoint(recognizer.location(in: holder))
    }

    private func pagePoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: point.y - reader.topExtension)
    }

    @objc private func tapRecognised() { tapped(at: tap.location(in: holder)) }

    /// One tap, in this view's own coordinates.
    ///
    /// The footer comes after what a tap does anywhere: putting a note away,
    /// letting go of a selection, and a link in the last line, which has its
    /// full reach into the blank above the footer's words.
    func tapped(at place: CGPoint) {
        guard !stoppedPage else { return }
        let point = pagePoint(place)
        reader.touches.tapped(in: .middle, at: point, placement: reader.placement, onLink: reader.onLink) {
            if isOnFooterWords(place), model.hasChapter(forward: true) {
                goPast(.bottom)
            } else {
                reader.onMiddle(point)
            }
        }
    }

    /// Whether a tap is on the words at the chapter's end. The band they stand
    /// in is as wide as the screen, and under a short chapter it is most of the
    /// page.
    private func isOnFooterWords(_ place: CGPoint) -> Bool {
        guard window.footerFrame != nil, let button = window.footerButton, let scrollView else { return false }
        return button.contains(CGPoint(x: place.x, y: place.y + scrollView.contentOffset.y))
    }

    @objc private func doubleTapped() {
        guard !stoppedPage else { return }
        reader.touches.doubleTapped(at: point(doubleTap), in: reader.placement)
    }

    @objc private func held() {
        guard hold.state == .changed else { return }
        reader.touches.select(to: point(hold), in: reader.placement)
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === hold else { return true }
        // Taken from the scroll view only when there were words under it: a
        // slow finger on a picture is still a finger scrolling.
        guard !stoppedPage else { return false }
        reader.touches.held(at: point(hold), in: reader.placement)
        return reader.touches.selecting
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer,
    ) -> Bool {
        recognizer === tap && other === doubleTap && reader.readsAloud
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer,
    ) -> Bool {
        recognizer is FingerDown || other is FingerDown
    }

    // MARK: - Another chapter

    /// Goes past an end of the chapter: a pull let go of, or the footer.
    ///
    /// The next comes up from below and the one before down from above, as if
    /// the book were one length of paper. With Reduce Motion one fades into the
    /// other.
    private func goPast(_ edge: ChapterPull.Edge) {
        guard turning == nil else { return }
        settle()
        let source = model.pullSource
        turning = Task { [weak self] in
            await self?.turn(edge, from: source)
            // Withdrawn, it is not this one's to clear.
            if !Task.isCancelled { self?.turning = nil }
        }
    }

    /// Gives up going to a chapter that is still being got ready: the reader has
    /// gone back to scrolling this one.
    private func withdrawTurn() {
        guard window.waiting != nil else { return }
        turning?.cancel()
        turning = nil
        window.waiting = nil
    }

    private func turn(_ edge: ChapterPull.Edge, from source: ChapterPull.Source) async {
        if case .chapter(_, isReady: false) = model.pastEnd(forward: edge.isForward) {
            window.waiting = edge
            model.prefetchNeighbours()
            await model.neighbourSettled(forward: edge.isForward)
            guard !Task.isCancelled else { return }
            window.waiting = nil
        }
        // Something else moved the book while this waited.
        guard !Task.isCancelled, model.pullSource == source, let holder, let scrollView else { return }
        let picture = scrollView.snapshotView(afterScreenUpdates: false)
        guard await model.turnChapter(forward: edge.isForward) else { return }
        apply()
        guard let picture else { return }
        await slide(picture, out: edge, in: holder, scrollView)
    }

    private func slide(
        _ picture: UIView, out edge: ChapterPull.Edge, in holder: Holder, _ scrollView: UIScrollView,
    ) async {
        picture.frame = holder.bounds
        holder.addSubview(picture)
        let distance = holder.bounds.height * (edge.isForward ? 1 : -1)
        let fades = reduceMotion
        if fades {
            scrollView.alpha = 0
        } else {
            scrollView.transform = CGAffineTransform(translationX: 0, y: distance)
        }
        // A finger that comes down on the way finds the page where it is going.
        await withCheckedContinuation { done in
            UIView.animate(
                springDuration: fades ? 0.25 : 0.42, bounce: 0, options: .allowUserInteraction,
            ) {
                if fades {
                    picture.alpha = 0
                    scrollView.alpha = 1
                } else {
                    picture.transform = CGAffineTransform(translationX: 0, y: -distance)
                    scrollView.transform = .identity
                }
            } completion: { _ in done.resume() }
        }
        picture.removeFromSuperview()
    }
}
#endif
