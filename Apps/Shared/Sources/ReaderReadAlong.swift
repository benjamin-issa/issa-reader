#if !os(tvOS)
import IssaCore
import IssaRender
import IssaUI
import SwiftUI

// The read-along, offered from inside an ebook: the menu's row, the ring
// around the menu button while it downloads, and the tip.
//
// Everything here that reads `ReaderModel.readAlongOffer` is a view of its
// own. The offer changes with every chunk of a download that arrives, and
// under Observation only the body that reads a property is redrawn for it:
// read by `ReaderView`, it would recompute the whole reader several times a
// second for a ring 31 points across (`StopNarrationMenuItem` is the same
// arrangement, for the same reason).

extension ReadAlongOffer {
    /// The glyph beside the row, and on the Mac's toolbar item.
    var systemImage: String {
        switch intent {
        case .download, nil: "arrow.down.circle"
        case .cancel: "xmark.circle"
        case .switchToReadAlong: "headphones"
        }
    }
}

// MARK: - The ring

/// The determinate ring drawn around the menu button while the read-along
/// downloads: from twelve o'clock, clockwise, with round ends.
///
/// The phone's measurements are the defaults. A 40-point box, the stroke's
/// centre 15.5 points out, 2.5 points wide.
struct ReadAlongRing: View {
    let fraction: Double
    let theme: ReaderTheme
    var box: CGFloat = 40
    var radius: CGFloat = 15.5
    var lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle()
                .stroke(theme.text.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(theme.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: radius * 2, height: radius * 2)
        .frame(width: box, height: box)
        .animation(.linear(duration: 0.2), value: fraction)
        // A picture. The button it is drawn around says the same in words.
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

// MARK: - The menu row

/// The read-along's row in the reader's menu: "Download Read-Along" and its
/// size, "Cancel Download" and how far it has got, or "Switch to Read-Along".
///
/// Its words are the offer's as the menu opened. A system menu does not
/// redraw while it is open, so the row hands the model what it said it would
/// do rather than whatever the offer has since become
/// (`ReaderModel.performReadAlong`).
struct ReadAlongMenuRow: View {
    let model: ReaderModel

    var body: some View {
        let offer = model.readAlongOffer
        if let title = offer.menuTitle, let intent = offer.intent {
            Button {
                Task { await model.performReadAlong(intent) }
            } label: {
                Label(title, systemImage: offer.systemImage)
                // A second line of text in a menu button's label is its
                // subtitle.
                if let subtitle = offer.menuSubtitle { Text(subtitle) }
            }
            .accessibilityIdentifier("reader.readAlong")
        }
    }
}

#if os(iOS)
/// Where the menu button stands, for the tip that hangs from it.
struct ReaderMoreAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// The reader's ellipsis menu, with the ring around its button while the
/// read-along downloads.
///
/// The rows are the caller's; this is the button. Its own view so that the
/// ring, and what VoiceOver calls the button while the ring is drawn, are
/// redrawn for the download's progress without the bar they stand in.
struct ReaderMoreMenu<Rows: View>: View {
    let model: ReaderModel
    let rows: Rows

    init(model: ReaderModel, @ViewBuilder rows: () -> Rows) {
        self.model = model
        self.rows = rows()
    }

    var body: some View {
        let offer = model.readAlongOffer
        Menu {
            rows
        } label: {
            ReaderMoreLabel(model: model)
        }
        // The glyph's own name, and the ring's in words while it is drawn.
        .accessibilityLabel(offer.spokenProgress.map { "More. \($0)" } ?? "More")
        .accessibilityIdentifier("reader.more")
        .anchorPreference(key: ReaderMoreAnchorKey.self, value: .bounds) { $0 }
    }
}

/// The ellipsis menu's face: the glyph, and the ring while the read-along
/// downloads.
///
/// `ReaderMoreMenu` puts the menu behind it. The page curl draws it alone,
/// on the still copy of the top bar that turns with the page, where a live
/// menu, or a second anchor for the read-along tip, would be wrong.
struct ReaderMoreLabel: View {
    let model: ReaderModel

    var body: some View {
        Image(systemName: "ellipsis.circle")
            .frame(width: ReaderChrome.barHeight, height: ReaderChrome.barHeight)
            .contentShape(Rectangle())
            .overlay {
                if let fraction = model.readAlongOffer.ringFraction {
                    ReadAlongRing(fraction: fraction, theme: model.style.theme)
                }
            }
    }
}
#endif

// MARK: - The tip

/// The colours the tip is drawn in.
///
/// Over the page it follows the page's theme, as everything the reader draws
/// there does: the design's own values on the two light pages, and the page's
/// surface and inks on the two dark ones. In the Mac's popover it follows the
/// system, which is what draws the popover.
struct ReadAlongTipInk {
    /// The card's own fill; nil where the system draws the surface.
    var surface: Color?
    var title: Color
    var body: Color
    var iconFill: Color
    var iconGlyph: Color
    var hairline: Color
    var shadow: Color
    var isDark: Bool

    /// The Download button: the same fill and white label on every ground.
    let button = Palette.tangerineButton.color
    var closeFill: Color { title.opacity(0.08) }

    init(theme: ReaderTheme) {
        isDark = theme.isDark
        if theme.isDark {
            surface = theme.background.opacity(0.95)
            title = theme.text
            body = theme.textSecondary
            iconFill = theme.accent.opacity(0.18)
            iconGlyph = theme.accent
            hairline = theme.text.opacity(0.16)
            shadow = .black.opacity(0.4)
        } else {
            surface = Color(.sRGB, red: 252 / 255, green: 250 / 255, blue: 245 / 255, opacity: 0.95)
            title = Color(hex: 0x221F1A)
            body = Color(hex: 0x5F584C)
            iconFill = Color(hex: 0xF8E6D3)
            iconGlyph = Color(hex: 0x9A4E14)
            hairline = Color(hex: 0x221F1A, opacity: 0.16)
            shadow = Color(hex: 0x221F1A, opacity: 0.24)
        }
    }

    /// In a popover the system draws.
    static var system: ReadAlongTipInk {
        var ink = ReadAlongTipInk(theme: .paper)
        ink.surface = nil
        ink.title = Palette.ink
        ink.body = Palette.inkSecondary
        ink.iconFill = Color(light: 0xF8E6D3, dark: 0x3A2A1A)
        ink.iconGlyph = Palette.tangerineText.color
        return ink
    }
}

/// What the tip says and offers: the headphones, two sentences, Download and
/// a way to close it.
///
/// The words are the design's, and the same on every platform; "this device"
/// is a Mac too. Type grows with the reader's text size, and the caller lets
/// the card scroll when it outgrows the window.
struct ReadAlongTipCard: View {
    let model: ReaderModel
    let ink: ReadAlongTipInk
    let onDownload: () -> Void
    let onClose: () -> Void

    static let title = "Listen with the read-along"
    static let message =
        "Only the ebook is on this device. Download the read-along to hear this book read aloud."

    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var messageSize: CGFloat = 14
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "headphones")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ink.iconGlyph)
                    .frame(width: 36, height: 36)
                    .background(ink.iconFill, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.title)
                        .font(.system(size: titleSize, weight: .semibold))
                        .lineSpacing(1)
                        .foregroundStyle(ink.title)
                        // Clear of the close button, which stands in the
                        // card's corner beside the first line.
                        .padding(.trailing, 24)
                    Text(Self.message)
                        .font(.system(size: messageSize))
                        .lineSpacing(2)
                        .foregroundStyle(ink.body)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityFocused($focused)
            }
            // A view of its own for the size on it, which is the offer's.
            ReadAlongTipButton(model: model, ink: ink, action: onDownload)
        }
        .padding(16)
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ink.body)
                    .frame(width: 28, height: 28)
                    .background(ink.closeFill, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("reader.readAlongTip.close")
        }
        // Where VoiceOver goes when the tip comes up, so that it is heard
        // rather than found.
        .task { focused = true }
    }
}

/// The tip's Download button, which names the read-along's size.
private struct ReadAlongTipButton: View {
    let model: ReaderModel
    let ink: ReadAlongTipInk
    let action: () -> Void

    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 16

    var body: some View {
        Button(action: action) {
            Text(model.readAlongOffer.tipButtonTitle)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(ink.button, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("reader.readAlongTip.download")
    }
}

#if os(iOS)
/// The tip's outline: a card with round corners and, where the menu button is
/// above it, an arrow rising from its top edge. One contour, so the hairline
/// around it does not cross where the arrow joins.
struct ReadAlongTipBubble: Shape {
    /// The arrow's centre from the leading edge, or nil for a plain card.
    var arrowX: CGFloat?

    /// How much of the shape's height the arrow takes.
    var arrowRise: CGFloat { arrowX == nil ? 0 : ReadAlongTipPlacement.arrowHeight }

    func path(in rect: CGRect) -> Path {
        let top = rect.minY + arrowRise
        let radius = min(ReadAlongTipPlacement.cornerRadius, rect.width / 2, (rect.maxY - top) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radius, y: top))
        if let arrowX {
            let x = rect.minX + arrowX
            let half = ReadAlongTipPlacement.arrowWidth / 2
            path.addLine(to: CGPoint(x: x - half, y: top))
            path.addLine(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x + half, y: top))
        }
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: top),
            tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: radius)
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: radius)
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX, y: top), radius: radius)
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: top),
            tangent2End: CGPoint(x: rect.maxX, y: top), radius: radius)
        path.closeSubpath()
        return path
    }
}

/// The tip over the page: the card hanging from the menu button, and the rest
/// of the window, which takes the tap that closes it.
///
/// Drawn by the reader rather than as a system popover, which on a phone is a
/// sheet. It reads the offer for one thing, to go when there is no longer a
/// download to ask for: one started from another window, or the read-along
/// arriving by itself.
struct ReadAlongTipOverlay: View {
    let model: ReaderModel
    /// The menu button's frame, when the bar or the rail has published it.
    let button: Anchor<CGRect>?
    /// Where the top bar ends, for a button not yet published.
    let barBottom: CGFloat
    let rail: (side: ReaderLayout.Side, width: CGFloat)?
    let onDownload: () -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        GeometryReader { proxy in
            let placement = ReadAlongTipPlacement.resolve(
                window: proxy.size, button: button.map { proxy[$0] },
                barBottom: barBottom, rail: rail)
            let bubble = ReadAlongTipBubble(arrowX: placement.arrowX)
            let ink = ReadAlongTipInk(theme: model.style.theme)
            ZStack(alignment: .topLeading) {
                // The tap outside. Under the card, over everything else: the
                // bar's own buttons do not also act on the way out.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)
                    .accessibilityHidden(true)

                card(ink: ink)
                    .padding(.top, bubble.arrowRise)
                    .background {
                        // The blur of what is behind, then the tint over it.
                        // The material in the page's scheme, not the device's:
                        // a system material goes dark over a light page in
                        // Dark Mode.
                        bubble.fill(.ultraThinMaterial)
                            .environment(\.colorScheme, ink.isDark ? .dark : .light)
                        if let surface = ink.surface { bubble.fill(surface) }
                    }
                    .overlay { bubble.stroke(ink.hairline, lineWidth: 0.5) }
                    .compositingGroup()
                    .shadow(color: ink.shadow, radius: 24, x: 0, y: 18)
                    .frame(width: placement.width)
                    .frame(maxHeight: placement.maxHeight + bubble.arrowRise, alignment: .top)
                    .offset(x: placement.x, y: placement.top - bubble.arrowRise)
                    .opacity(shown ? 1 : 0)
                    .scaleEffect(shown ? 1 : 0.96, anchor: .topTrailing)
            }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.readAlongTip")
        // Modal, so VoiceOver stays on the tip and does not reach the bar and
        // the page it covers, none of which would close it.
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .onAppear {
            guard !reduceMotion else { shown = true; return }
            withAnimation(.easeOut(duration: 0.2)) { shown = true }
        }
        .onChange(of: model.readAlongOffer.intent == .download) { _, offered in
            if !offered { onClose() }
        }
    }

    /// The card, scrolling only if it has outgrown the window: at the largest
    /// text sizes on the smallest phone.
    private func card(ink: ReadAlongTipInk) -> some View {
        let content = ReadAlongTipCard(model: model, ink: ink, onDownload: onDownload, onClose: onClose)
        return ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
    }
}
#endif

#if os(macOS)
/// The Mac's toolbar item for the read-along, in place of the phone's menu
/// row: one button that does what the offer is, with the ring while it
/// downloads, and the tip as its popover.
///
/// A button and not a pull-down. The toolbar's other items are buttons, and
/// macOS draws a `Menu`'s label itself, as a plain image, with nowhere for a
/// ring. The Playback menu has the same command in words.
struct ReadAlongToolbarItem: View {
    let model: ReaderModel
    @Binding var showsTip: Bool
    let onTipDownload: () -> Void

    var body: some View {
        let offer = model.readAlongOffer
        if let title = offer.menuTitle, let intent = offer.intent {
            Button {
                Task { await model.performReadAlong(intent) }
            } label: {
                if let fraction = offer.ringFraction {
                    // A stop square in the ring, as the system's own
                    // downloads draw the control that cancels them.
                    Image(systemName: "stop.fill")
                        .font(.system(size: 7))
                        .frame(width: 20, height: 20)
                        .overlay {
                            ReadAlongRing(
                                fraction: fraction, theme: model.style.theme,
                                box: 20, radius: 8.5, lineWidth: 2)
                        }
                } else {
                    Image(systemName: offer.systemImage)
                }
            }
            .help(offer.menuSubtitle.map { "\(title) · \($0)" } ?? title)
            .accessibilityLabel(offer.spokenProgress.map { "\(title). \($0)" } ?? title)
            .popover(isPresented: $showsTip, arrowEdge: .top) {
                ReadAlongTipCard(
                    model: model, ink: .system, onDownload: onTipDownload,
                    onClose: { showsTip = false })
                    .frame(width: ReadAlongTipPlacement.width)
                    .onChange(of: model.readAlongOffer.intent == .download) { _, offered in
                        if !offered { showsTip = false }
                    }
            }
        }
    }
}

/// Tells the Playback menu what this window's book offers about its
/// read-along, as the words of the menu's item change.
///
/// Its own view for the reason `NarrationMarkerReporter` is: the offer changes
/// with every chunk of a download, and an `onChange` on it in `ReaderView`
/// would make that body read it. Drawn as nothing, behind the page.
struct ReadAlongOfferReporter: View {
    let model: ReaderModel
    let report: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: model.readAlongOffer.menuTitle) { report() }
    }
}
#endif
#endif
