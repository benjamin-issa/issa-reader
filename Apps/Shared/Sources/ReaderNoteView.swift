#if !os(tvOS)
import IssaRender
import IssaUI
import SwiftUI

/// How a note is shown over the page.
enum NotePresentation: Equatable {
    /// Up from the bottom edge, and swiped back down.
    case panel
    /// Beside its mark.
    case popover

    /// The narrowest window with room for a popover beside the text it is
    /// about. Asked of the window and not of the device: an iPad's in a narrow
    /// split is a phone's width, and a phone on its side is not.
    static let popoverWidth: CGFloat = 600

    static func of(windowWidth: CGFloat) -> NotePresentation {
        #if os(macOS)
        // A sheet on the Mac is a window that stops the one it belongs to.
        .popover
        #else
        windowWidth < popoverWidth ? .panel : .popover
        #endif
    }
}

/// A footnote, over the page it is a note to.
///
/// In the reader's own face, size and page colours, because it is more of the
/// same book and not a message about it.
struct ReaderNoteView: View {
    let model: ReaderModel
    let open: ReaderModel.OpenNote
    let presentation: NotePresentation
    /// The window it is over.
    let window: CGSize
    /// How much of the window's width the system keeps clear at its sides: the
    /// cameras' side of an iPhone Duo held closed. A panel is as wide as the
    /// window and what is in it is not.
    let sides: CGFloat
    let onFollow: (ChapterLink) -> Void

    /// The buttons' height, once drawn: it is part of how tall the panel
    /// starts.
    @State private var headerHeight: CGFloat = 52

    /// A popover's width, or the window's where that is less.
    private static let popoverWidth: CGFloat = 400
    /// How much of the window's height a note may cover to begin with. A
    /// popover stands above its mark or below it, so less than half always
    /// fits on one side or the other.
    private var share: CGFloat { presentation == .panel ? 0.5 : 0.4 }

    private var width: CGFloat {
        switch presentation {
        case .panel: max(window.width - sides, 1)
        case .popover: min(Self.popoverWidth, window.width - 2 * Metrics.screenMargin)
        }
    }

    private var column: CGFloat { max(width - 2 * Metrics.spacing24, 1) }

    private func naturalHeight(_ layout: ChapterLayout) -> CGFloat {
        headerHeight + layout.contentHeight + Metrics.spacing24
            + (open.note.isCut ? Metrics.spacing32 : 0)
    }

    var body: some View {
        let layout = model.layout(of: open, width: column)
        let natural = naturalHeight(layout)
        let start = max(min(natural, window.height * share), 1)
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            ScrollView {
                text(layout)
                    .padding(.horizontal, Metrics.spacing24)
                    .padding(.bottom, Metrics.spacing24)
            }
            .scrollBounceBehavior(.basedOnSize)
            // From the top again for the next note.
            .id(open.content)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(model.style.theme.background)
        .modifier(NotePanelStyle(
            presentation: presentation, width: width, start: start,
            grows: natural > start, background: model.style.theme.background))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.note")
    }

    /// Close, the note's number, and the way to its page.
    ///
    /// At the largest text sizes the three do not fit across a phone: the
    /// number goes first, and then the buttons stand one above the other.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.spacing12) {
                close.frame(maxWidth: .infinity, alignment: .leading)
                title
                goToNote.frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(spacing: Metrics.spacing12) {
                close
                Spacer(minLength: 0)
                goToNote
            }
            VStack(alignment: .leading, spacing: 0) {
                close
                goToNote
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Typography.callout.weight(.semibold))
        .foregroundStyle(model.style.theme.link)
        .buttonStyle(.plain)
        .padding(.horizontal, Metrics.spacing24)
        .padding(.top, Metrics.spacing12)
        .padding(.bottom, Metrics.spacing4)
    }

    private var title: some View {
        Text(open.title)
            .foregroundStyle(model.style.theme.text)
            .lineLimit(1)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }

    private var close: some View {
        Button { model.closeNote() } label: {
            Text("Close").lineLimit(1).fixedSize().noteButtonTarget(.leading)
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("reader.note.close")
    }

    @ViewBuilder
    private var goToNote: some View {
        if open.hasPage {
            Button { Task { await model.goToOpenNote() } } label: {
                Text("Go to note").lineLimit(1).fixedSize().noteButtonTarget(.trailing)
            }
            .accessibilityIdentifier("reader.note.go")
        }
    }

    private func text(_ layout: ChapterLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(layout.pages, id: \.index) { page in
                NoteSlice(model: model, layout: layout, page: page, width: column, onFollow: onFollow)
            }
            if open.note.isCut {
                Text("There is more of this note in the book.")
                    .font(Typography.footnote)
                    .foregroundStyle(model.style.theme.textSecondary)
                    .padding(.top, Metrics.spacing12)
            }
        }
    }
}

private extension View {
    /// Room for a finger round a word.
    func noteButtonTarget(_ edge: HorizontalAlignment) -> some View {
        frame(minWidth: 44, minHeight: 44, alignment: Alignment(horizontal: edge, vertical: .center))
            .contentShape(Rectangle())
    }
}

/// One stretch of a note's text, drawn as the page is.
private struct NoteSlice: View {
    let model: ReaderModel
    let layout: ChapterLayout
    let page: RenderedPage
    let width: CGFloat
    let onFollow: (ChapterLink) -> Void

    #if os(macOS)
    @State private var isOverLink = false
    #endif

    var body: some View {
        PageSurface(
            layout: layout, revision: 0, page: page, activeFragment: nil, annotations: [],
            selection: nil, theme: model.style.theme, highlight: .clear,
            highlightStyle: .init(fontSize: model.style.fontSize),
            size: CGSize(width: width, height: layout.contentHeight(of: page)))
            .contentShape(Rectangle())
            .onTapGesture { location in
                if let link = layout.link(at: location, on: page, reach: ReaderModel.linkReach(in: .middle)) {
                    onFollow(link)
                }
            }
            #if os(macOS)
            .onContinuousHover { phase in
                isOverLink = if case let .active(point) = phase {
                    layout.link(at: point, on: page, reach: 0) != nil
                } else { false }
            }
            .pointerStyle(isOverLink ? .link : nil)
            #endif
            .accessibilityElement()
            .accessibilityLabel(layout.spokenText(on: page))
            .accessibilityTextContentType(.narrative)
            .accessibilityActions {
                ForEach(layout.links(on: page)) { link in
                    Button(ReaderModel.spokenName(of: link, in: layout)) { onFollow(link) }
                }
            }
    }
}

/// The panel's and the popover's own manners.
private struct NotePanelStyle: ViewModifier {
    let presentation: NotePresentation
    let width: CGFloat
    /// How tall it is to begin with.
    let start: CGFloat
    /// Whether there is more of the note than that shows.
    let grows: Bool
    let background: Color

    func body(content: Content) -> some View {
        switch presentation {
        case .panel:
            content
                #if os(iOS)
                .presentationDetents(grows ? [.height(start), .large] : [.height(start)])
                .presentationDragIndicator(.visible)
                // Neither dimmed nor out of reach: the reader is still on it.
                .presentationBackgroundInteraction(.enabled)
                // A swipe up a long note reads it, and does not grow the panel.
                .presentationContentInteraction(.scrolls)
                #endif
                .presentationBackground(background)
        case .popover:
            content
                .frame(width: width)
                // Asked for and not insisted on: in a window short of room the
                // system gives it less, and the note scrolls in that.
                .frame(idealHeight: start, maxHeight: start)
                .presentationBackground(background)
                #if os(iOS)
                // A phone on its side has the width for one and is still a
                // phone to the system, which would cover the page with it.
                .presentationCompactAdaptation(.popover)
                #endif
        }
    }
}

/// The way back from where a link led: "Back to page 41".
///
/// Over the foot of the page like the menu for a selection, and of the page's
/// own colours. There for as long as the reader is only looking; once they have
/// read on from there it keeps the other controls' hours.
struct VisitReturnButton: View {
    let model: ReaderModel
    let title: String

    var body: some View {
        Button { Task { await model.returnFromVisit() } } label: {
            Label(title, systemImage: "arrow.uturn.backward")
                .font(Typography.callout.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(model.style.theme.text)
                .padding(.horizontal, Metrics.spacing16)
                .frame(minHeight: 36)
                .background(model.style.theme.background, in: Capsule())
                .overlay(Capsule().stroke(model.style.theme.text.opacity(0.15), lineWidth: 1))
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                // 36 to look at and 44 to touch.
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Metrics.screenMargin)
        .accessibilityIdentifier("reader.visit.back")
    }
}

#if os(macOS)
/// What the pointer and the keyboard add to a page with links in it: a hand
/// over a link, a ring round the one Tab has reached, and the dictionary's
/// definition where the word stands.
struct PageLinkMarks: ViewModifier {
    let model: ReaderModel
    let placement: PagePlacement
    /// The link the keyboard is on.
    let keyed: ChapterLink?
    let definition: DefinitionOverlay.Request?

    /// Whether the pointer is over a link in the text.
    @State private var isOverLink = false

    /// A rectangle for each line the link's words are on.
    private var ring: [CGRect] {
        guard let keyed else { return [] }
        return model.viewRects(forRange: keyed.range, placedBy: placement)
    }

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    isOverLink = model.link(at: placement.pagePoint(point), reach: 0) != nil
                case .ended:
                    isOverLink = false
                }
            }
            .pointerStyle(isOverLink ? .link : nil)
            .overlay { DefinitionOverlay(definition).accessibilityHidden(true) }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(ring.enumerated()), id: \.offset) { _, rect in
                        RoundedRectangle(cornerRadius: Metrics.radiusSmall / 2)
                            .stroke(model.style.theme.link, lineWidth: 2)
                            .frame(width: rect.width + 6, height: rect.height + 2)
                            .offset(x: rect.minX - 3, y: rect.minY - 1)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}
#endif
#endif
