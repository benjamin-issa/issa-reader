#if os(macOS)
import IssaAsk
import IssaUI
import SwiftUI

/// The Mac's Ask popover: the sheet's contents, in a box the reader can drag
/// bigger.
///
/// A popover is sized by what is inside it, so "resizable" here means resizing
/// the content — there is no window frame to take hold of, and `NSPopover` will
/// not be dragged. The bare sheet was pinned at 420 points wide with a minimum
/// height and no maximum it could reach, no scroller anywhere in `Ask/`, and an
/// answer that insists on its full height: anything longer than a short
/// paragraph was cut off mid-sentence with nothing to say so and no way to
/// reach the rest of it.
///
/// The size is remembered rather than reset per question. A reader who has just
/// dragged the panel open to finish one answer is usually about to ask another.
struct AskPanel: View {
    let model: ReaderModel
    let sheetID: UUID
    @Binding var highlight: AskHighlight?

    @AppStorage("issa.ask.panel.width") private var width = AskPanel.defaultWidth
    @AppStorage("issa.ask.panel.height") private var height = AskPanel.defaultHeight

    /// The size the drag began from.
    ///
    /// `DragGesture.translation` is measured from where the press landed, so
    /// adding it to the live size on every change compounds and the corner runs
    /// away from the pointer.
    @State private var sizeAtDragStart: CGSize?

    /// Room for a paragraph and its sources without a scroll, while leaving
    /// most of the page the question is about on screen.
    private static let defaultWidth: Double = 460
    private static let defaultHeight: Double = 560
    /// Narrower than this and the header's title, its Beta pill and its Done
    /// button stop fitting on one line.
    private static let minWidth: Double = 360
    /// The header, the field and a turn of conversation between them; below
    /// this the pinned field leaves the conversation no room.
    private static let minHeight: Double = 380
    /// Wider or taller than this and the popover is bigger than the reading
    /// window it is pointing at on the smallest Mac laptop.
    private static let maxWidth: Double = 720
    private static let maxHeight: Double = 820

    var body: some View {
        // The sheet scrolls its own conversation and pins the field at the
        // foot (1.10.0), so it fills the frame rather than being wrapped in a
        // scroller of its own.
        AskSheet(model: model, layout: .panel, sheetID: sheetID, highlight: $highlight)
            // Clamped here too: a height saved before 1.10.0 raised the
            // minimum may be below it.
            .frame(
                width: Self.clamped(width, from: Self.minWidth, to: Self.maxWidth),
                height: Self.clamped(height, from: Self.minHeight, to: Self.maxHeight),
            )
            .background(Palette.paper)
            .overlay(alignment: .bottomTrailing) { grabber }
    }

    /// Three strokes across the corner, which is what a box that can be dragged
    /// bigger has looked like since long before this one — with the pointer to
    /// match, because in a popover with no window frame this grip is the only
    /// thing that says the panel can be resized at all.
    private var grabber: some View {
        ResizeGrip()
            .stroke(Palette.inkTertiary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: 11, height: 11)
            // A hit area wider than the strokes, and a shape to make the gaps
            // between them count: a grip you have to hit exactly is a grip
            // nobody finds.
            .padding(5)
            .contentShape(Rectangle())
            // `.pointerStyle`, not `.onHover` pushing an `NSCursor`. The cursor
            // stack is a stack: a push has to be matched by a pop, and a popover
            // dismissed with the pointer still over the grip — which is what
            // happens at the end of every resize drag, because the drag ends
            // here and the click that dismisses lands outside — never sends the
            // hover-out that would pop it. The resize cursor was then left on
            // the stack with the view that pushed it gone, so nothing could pop
            // it and the pointer read as a resize arrow over the whole app
            // until it was quit. `.pointerStyle` is declared rather than
            // pushed: the style belongs to the view, and goes when it does.
            .pointerStyle(.frameResize(position: .bottomTrailing))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // From the size drawn, not the size stored: a height
                        // saved below the minimum would otherwise leave the grip
                        // lagging the pointer until the two met.
                        let start = sizeAtDragStart ?? CGSize(
                            width: Self.clamped(width, from: Self.minWidth, to: Self.maxWidth),
                            height: Self.clamped(height, from: Self.minHeight, to: Self.maxHeight),
                        )
                        sizeAtDragStart = start
                        width = Self.clamped(
                            Double(start.width + value.translation.width),
                            from: Self.minWidth, to: Self.maxWidth)
                        height = Self.clamped(
                            Double(start.height + value.translation.height),
                            from: Self.minHeight, to: Self.maxHeight)
                    }
                    .onEnded { _ in sizeAtDragStart = nil },
            )
            .accessibilityLabel("Resize the Ask panel")
    }

    private static func clamped(_ value: Double, from lower: Double, to upper: Double) -> Double {
        min(max(value, lower), upper)
    }
}

/// The corner grip's three diagonals, longest nearest the corner.
private struct ResizeGrip: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for fraction in [0.35, 0.65, 0.95] {
            let inset = rect.width * fraction
            path.move(to: CGPoint(x: rect.maxX - inset, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - inset))
        }
        return path
    }
}
#endif
