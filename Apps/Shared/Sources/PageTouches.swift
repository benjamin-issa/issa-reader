#if !os(tvOS)
import IssaRender
import Observation
import SwiftUI

/// What a touch on the page does: a tap, a double tap, a press and hold, and a
/// finger or a pointer moving.
///
/// Apart from the view that hears them, because the page is not always held in
/// the same thing, and what a touch means does not change with it. Each has a
/// method here that takes plain points, so a container that recognises touches
/// some other way than SwiftUI calls the same ones; the SwiftUI recognisers are
/// the extensions of `View` below, and a container attaches the ones it wants.
///
/// Points are in the page view's own coordinates, as the recognisers report
/// them. `PagePlacement` says where the page is in it.
@Observable
@MainActor
final class PageTouches {
    private let model: ReaderModel
    private let turner: PageTurner

    /// Whether this touch has made a selection, and so moves its end rather
    /// than the page.
    ///
    /// The one thing here a view draws from: a page UIKit curls lets go of the
    /// touch while it is true.
    private(set) var selecting = false
    /// The last place a finger was, so a long press that never moves still
    /// knows where it happened.
    @ObservationIgnored private(set) var point = CGPoint.zero
    /// Whether a finger is currently down, so `selecting` can be cleared at the
    /// start of a touch rather than the end of one.
    @ObservationIgnored private var touching = false
    /// Whether this touch moved the page. A quick, slightly sloppy tap can
    /// travel the ten points that make it a drag and lift fast enough to be a
    /// throw; it has turned the page already, and must not turn it again as a
    /// tap.
    @ObservationIgnored private var movedPage = false
    /// When a hold was recognised before anything had said where the finger is;
    /// see `held(in:)`.
    @ObservationIgnored private var heldSomewhere: ContinuousClock.Instant?

    init(model: ReaderModel, turner: PageTurner) {
        self.model = model
        self.turner = turner
    }

    /// A finger went down on a page that scrolls, where no drag comes through
    /// here to say so. What the touch before it did is over: a page swiped just
    /// before the reader chose Scroll would otherwise have every tap after it
    /// taken for the end of that swipe.
    func began() {
        selecting = false
        movedPage = false
    }

    // MARK: - Taps

    /// Two taps: reads aloud from the sentence under them.
    func doubleTapped(at location: CGPoint, in placement: PagePlacement) {
        guard model.openNote == nil else { return model.closeNote() }
        // The sentence under the finger, on a page at rest.
        turner.finish()
        model.clearSelection()
        let placed = placement.pagePoint(location)
        Task { await model.playSentence(at: placed.point, facing: placed.facing) }
    }

    /// One tap: lets go of a selection, follows a link, or turns the page from
    /// its edges.
    ///
    /// A link comes before the edges, because a note's number can stand at the
    /// end of any line; `ReaderModel.linkReach` gives it less room there.
    ///
    /// - Parameters:
    ///   - zone: the part of the page it landed in. A page with no edges to
    ///     turn it by says `.middle` wherever it was.
    ///   - location: where that was, to find a link by; nil where there are
    ///     none to find.
    ///   - onLink: follows one. Nil while something is up over the page: it is
    ///     not the page the reader is touching then.
    ///   - onMiddle: a tap in the middle, with nothing selected.
    func tapped(
        in zone: ReaderTapZone, at location: CGPoint? = nil, placement: PagePlacement? = nil,
        onLink: ((ChapterLink) -> Void)? = nil, onMiddle: () -> Void,
    ) {
        guard !movedPage else { return }
        // Beside an open note a tap is how it is put away.
        guard model.openNote == nil else { return model.closeNote() }
        // A tap with something selected dismisses it, the way it does
        // everywhere else, and does nothing more.
        if model.selection != nil {
            model.clearSelection()
            return
        }
        if let onLink, let location, let placement,
           let link = model.link(at: placement.pagePoint(location), reach: ReaderModel.linkReach(in: zone)) {
            // On a page at rest: what the link leads to is about to cover it.
            turner.finish()
            onLink(link)
            return
        }
        switch zone {
        case .back: turner.requestTurn(forward: false)
        case .forward: turner.requestTurn(forward: true)
        case .middle: onMiddle()
        }
    }

    // MARK: - Holding, and selecting

    /// Held in one place, by a recogniser that does not say where.
    ///
    /// The drag does, and on an iPad a finger kept quite still has been held
    /// for some time before the drag speaks at all. `point` is then where the
    /// touch before this one was, and going by it selected a sentence somewhere
    /// else on the page. So the hold waits to be told.
    func held(in placement: PagePlacement) {
        guard touching else {
            heldSomewhere = .now
            return
        }
        held(at: point, in: placement)
    }

    /// Whether this touch, only now placed, has been held already. A hold whose
    /// drag never came is not the next touch's.
    private func wasHeldAlready() -> Bool {
        defer { heldSomewhere = nil }
        return heldSomewhere.map { $0.duration(to: .now) < .seconds(1) } ?? false
    }

    /// Held in one place: selects the sentence there, for the finger to adjust.
    func held(at location: CGPoint, in placement: PagePlacement) {
        guard !movedPage, model.openNote == nil else { return }
        // Selecting on a page still sliding would select what is under the
        // finger now, which is not where the words will be.
        turner.finish()
        let placed = placement.pagePoint(location)
        model.beginSelection(at: placed.point, facing: placed.facing)
        // Claim the touch only if there was text under it. A long press on an
        // illustration or a margin selects nothing, and the finger should still
        // be free to turn the page — otherwise a slow swipe over a plate is
        // silently swallowed.
        selecting = model.selection != nil
        // This touch is a selection now, not a drag.
        if selecting { turner.dragCancelled() }
    }

    /// Moves the end of the selection this touch made.
    func select(to location: CGPoint, in placement: PagePlacement) {
        let placed = placement.pagePoint(location)
        model.extendSelection(to: placed.point, facing: placed.facing)
    }

    // MARK: - A finger moving

    /// The finger went down, or moved.
    func dragged(
        from start: CGPoint, to location: CGPoint, translation: CGSize, in placement: PagePlacement,
    ) {
        // Cleared at the START of a touch rather than on lift-off, because
        // `lifted` below has to be able to tell whether THIS finger made a
        // selection — and it cannot do that if the flag is reset by the same
        // lift it wants to read.
        if !touching {
            touching = true
            selecting = false
            movedPage = false
            if wasHeldAlready() {
                point = start
                held(at: start, in: placement)
                // Not moved yet, so there is no end to move either.
                if location == start { return }
            }
        }
        point = location
        guard !selecting else {
            select(to: location, in: placement)
            return
        }
        if turner.style == .curl {
            if abs(translation.width) > abs(translation.height),
               PageTurn.beginsTracking(startX: start.x, translation: translation.width) {
                movedPage = true
            }
            return
        }
        // The page follows the finger, once it has moved far enough to be a
        // drag. Starting to move it lets go of a selection, as a swipe always
        // has.
        if turner.dragChanged(startX: start.x, translation: translation.width) {
            movedPage = true
            if model.selection != nil { model.clearSelection() }
        }
    }

    /// The finger lifted.
    ///
    /// - Parameter velocity: points per second, negative moving left.
    func lifted(from start: CGPoint, translation: CGSize, velocity: CGFloat) {
        touching = false
        guard turner.style != .curl else { return }
        // A press-and-drag that was adjusting a selection is not a page turn.
        if selecting {
            turner.dragCancelled()
            return
        }
        // Slide and Cover: the page was following the finger, and where it
        // lands is the turner's.
        guard turner.style == .instant else {
            turner.dragEnded(velocity: velocity)
            return
        }
        // The leading edge belongs to the system's own dismiss gesture — the
        // reader is presented as a full-screen cover — so a back-swipe starting
        // there shuts the book. Unguarded it did that AND turned the page on
        // the way out.
        guard let direction = PageTurn.liftOffSwipe(startX: start.x, translation: translation.width)
        else { return }
        // Clear a selection and turn the page in one motion. Guarding on
        // `selection == nil` meant that once anything was selected, swiping
        // silently did nothing at all and nothing said why.
        if model.selection != nil { model.clearSelection() }
        turner.requestTurn(forward: direction == .forward)
    }

    /// The touch was taken away — no `lifted` will come — or it ended and
    /// `lifted` has already let go, when this does nothing.
    func released() {
        touching = false
        turner.dragCancelled()
    }
}

/// The page's recognisers, one to an extension so that a container can leave
/// one out: a page that scrolls has no use for the drag, whose zero distance
/// would take the touch the scroll is waiting for.
///
/// The order they are attached in is part of what they do. A page that turns
/// has them as `ReaderView.pageContent` does: taps, then the drag, then the
/// hold.
extension View {
    /// Taps on the page: twice to read aloud, once for everything else.
    ///
    /// - Parameters:
    ///   - readsAloud: whether two taps mean anything here; see
    ///     `ReadAloudDoubleTap` for what offering them costs.
    ///   - zone: the part of the page a tap is in.
    ///   - onLink: a tap on a link, or nil while none are to be followed. In a
    ///     read-along it waits for a second tap like every other.
    ///   - onMiddle: a tap in the middle, with nothing selected.
    func pageTaps(
        _ touches: PageTouches, placement: PagePlacement, readsAloud: Bool,
        zone: @escaping (CGPoint) -> ReaderTapZone, onLink: ((ChapterLink) -> Void)? = nil,
        onMiddle: @escaping (CGPoint) -> Void,
    ) -> some View {
        // Double tap first: SwiftUI gives the higher count priority, and this
        // is the gesture that used to be a single tap — which made every tap
        // ambiguous, and because it was tested before the page zones it left
        // "tap left to go back" unreachable over any narrated text.
        modifier(ReadAloudDoubleTap(enabled: readsAloud) { touches.doubleTapped(at: $0, in: placement) })
            .onTapGesture { location in
                touches.tapped(in: zone(location), at: location, placement: placement, onLink: onLink) {
                    onMiddle(location)
                }
            }
    }

    /// The finger on the page, for turning it and for adjusting a selection.
    ///
    /// One drag recogniser for the whole page: it tracks the finger for
    /// selection, and on lift-off decides whether the movement was a page turn.
    /// A second DragGesture(minimumDistance: 24) alongside this one never fired
    /// at all — SwiftUI gave the touch to whichever drag claimed it first —
    /// which is why swiping to turn a page did nothing.
    ///
    /// - Parameter fingerDown: true while the finger is on the page. The
    ///   view's own, handed on: SwiftUI puts it back when the touch ends or is
    ///   taken away, and the view that declares it is the one that hears.
    func pageDrag(
        _ touches: PageTouches, placement: PagePlacement, fingerDown: GestureState<Bool>,
    ) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating(fingerDown) { _, down, _ in down = true }
                .onChanged { value in
                    touches.dragged(
                        from: value.startLocation, to: value.location,
                        translation: value.translation, in: placement)
                }
                .onEnded { value in
                    touches.lifted(
                        from: value.startLocation, translation: value.translation,
                        velocity: value.velocity.width)
                },
        )
    }

    /// Press and hold selects the sentence under the finger, then dragging
    /// adjusts it. Simultaneous with the drag rather than sequenced before it:
    /// a hold that never moves produces no drag value at all, so a sequenced
    /// pair would select nothing until the finger happened to slide.
    ///
    /// A hold does not say where it was, so this goes by where `pageDrag` sees
    /// the finger, and is of no use without it.
    func pageHold(_ touches: PageTouches, placement: PagePlacement) -> some View {
        simultaneousGesture(
            LongPressGesture(minimumDuration: 0.35)
                .onEnded { _ in touches.held(in: placement) },
        )
    }
}

/// Installs the read-aloud double tap only where it could actually fire.
///
/// SwiftUI resolves the higher-count gesture first, so merely having a double
/// tap on the page makes every single tap wait for the double-tap window to
/// lapse. Applied unconditionally — with the narration check inside the
/// closure, as it was — that delay was charged to every page turn and every
/// chrome toggle in every plain ebook, for a gesture that had nothing to play.
private struct ReadAloudDoubleTap: ViewModifier {
    let enabled: Bool
    let action: (CGPoint) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onTapGesture(count: 2) { action($0) }
        } else {
            content
        }
    }
}
#endif
