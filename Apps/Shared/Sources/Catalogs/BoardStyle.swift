#if !os(tvOS)
import IssaUI
import SwiftUI

/// The type of the sign-in screen and the screens a reader without
/// Storyteller goes on to, as 1.11.0's design draws them.
///
/// The system's face at the system's text styles, as the Ask AI pages are.
/// The design is drawn at exactly those sizes — 34, 17, 16, 15, 13, 12 — and
/// a text style follows the reader's text size, which the design counts on
/// ("at larger text sizes the button label wraps to a second line and the
/// button grows"). The Mac has no text size to follow and its styles are a
/// size smaller throughout, so there the design's points are used as drawn.
enum BoardType {
    /// "Welcome.", "Add your books.": 34 semibold.
    static var title: Font { font(.largeTitle, 34, .semibold) }
    /// "On this iPhone": 34 bold.
    static var listTitle: Font { font(.largeTitle, 34, .bold) }
    /// The line under a title, a field's text: 17.
    static var body: Font { font(.body, 17) }
    /// A filled button's label, a card's title, a page's title: 17 semibold.
    static var emphasis: Font { font(.body, 17, .semibold) }
    /// An outlined button's label, a row's title: 16 semibold.
    static var row: Font { font(.callout, 16, .semibold) }
    /// A card's description, the list's own lead: 15.
    static var detail: Font { font(.subheadline, 15) }
    /// A found chip's title: 15 semibold.
    static var detailEmphasis: Font { font(.subheadline, 15, .semibold) }
    /// A quiet link: 15 medium.
    static var link: Font { font(.subheadline, 15, .medium) }
    /// Helpers, captions, a row's second line: 13.
    static var caption: Font { font(.footnote, 13) }
    /// The small-caps label over a field or a section: 12 medium.
    static var label: Font { font(.caption, 12, .medium) }

    /// The label's letter-spacing: .14 em of 12 points.
    static let labelTracking: CGFloat = 1.68
    /// A title's: −.01 em of 34 points.
    static let titleTracking: CGFloat = -0.34

    private static func font(_ style: Font.TextStyle, _ points: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        #if os(macOS)
        .system(size: points, weight: weight)
        #else
        .system(style, weight: weight)
        #endif
    }
}

extension View {
    /// The small-caps label: "ISSA READER", "SERVER", "CATALOGS".
    func boardLabel(_ color: Color = Palette.inkCaption.color) -> some View {
        font(BoardType.label)
            .textCase(.uppercase)
            .tracking(BoardType.labelTracking)
            .foregroundStyle(color)
    }

    /// A helper or caption: 13 points in the caption ink.
    func boardCaption(_ color: Color = Palette.inkCaption.color) -> some View {
        font(BoardType.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A text field as the design draws one: at least 48 points tall, a
    /// 12-point radius, a 1-point border, the surface behind it.
    func boardField() -> some View {
        textFieldStyle(.plain)
            .font(BoardType.body)
            // Explicit: a field that sets no colour takes the system label,
            // which is white in Dark Mode.
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.borderStrong, lineWidth: 1))
    }

    /// A card: a 1-point border on the surface.
    func boardCard(radius: CGFloat = 16) -> some View {
        background(Palette.surface, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Palette.borderStrong, lineWidth: 1))
    }
}

/// The screen's one filled button: deep tangerine under a white label, 50
/// points tall, darker while it is held.
///
/// The fill used to be the lighter tangerine, which white text reads poorly
/// on (2.7:1); this one is 6:1.
struct BoardFilledButtonStyle: ButtonStyle {
    /// Whether the button fades while it cannot be pressed. Not on the
    /// sign-in form, whose button waits on an address in full colour, as it
    /// always has and as the design draws it.
    var dimsWhenDisabled = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BoardType.emphasis)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                Palette.tangerineButton.color.opacity(configuration.isPressed ? 0.82 : 1),
                in: RoundedRectangle(cornerRadius: 12))
            .opacity(isEnabled || !dimsWhenDisabled ? 1 : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// An outlined button: at least 52 points tall, growing with a label that
/// wraps, on the surface.
struct BoardOutlinedButtonStyle: ButtonStyle {
    /// The ordinary one, or the one that warns: a red edge and red words, for
    /// the sign-in that would cross the network in the clear.
    enum Tone {
        case plain
        case warning
    }

    var tone: Tone = .plain
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let ink = tone == .warning ? Palette.alert : Palette.ink
        let edge = tone == .warning ? Palette.alert : Palette.outline.color
        configuration.label
            .font(BoardType.row)
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12).strokeBorder(edge, lineWidth: tone == .warning ? 1.5 : 1))
            .opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// A quiet link: a full-width target with one underlined line in it.
///
/// 44 points tall on touch. On the Mac a 28-point row, where the link takes
/// Tab focus and the system draws the ring.
struct BoardLink: View {
    let title: String
    let action: () -> Void

    static var height: CGFloat {
        #if os(macOS)
        28
        #else
        44
        #endif
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(BoardType.link)
                .foregroundStyle(Palette.inkCaption.color)
                .multilineTextAlignment(.center)
                // The design's underline sits 3 points under the baseline, in
                // the border's colour; the system's own cannot be moved.
                .padding(.bottom, 3)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Palette.borderStrong).frame(height: 1)
                }
                .frame(maxWidth: .infinity, minHeight: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(Style())
        .accessibilityAddTraits(.isLink)
    }

    /// Fainter while it is held, and not while it waits: the sign-in form's
    /// device-code link waits on an address beside a button that waits in
    /// full colour, and the plain style would wash it out.
    private struct Style: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

/// A cover with a book's spine drawn down its leading edge: the design's row
/// thumbnail, 44 by 62 with a 4-point radius.
///
/// The spine is 5 points of shading: ink at 18% on a light cover, white at
/// 14% on a dark one. Which a cover is cannot be known without reading its
/// pixels, so both are laid on, each in the blend that only shows on its own
/// kind: multiply does nothing to a dark cover, screen nothing to a light one.
struct SpineCover<Content: View>: View {
    var width: CGFloat = 44
    var height: CGFloat = 62
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(width: width, height: height)
            .overlay(alignment: .leading) {
                ZStack {
                    Color(hex: 0x221F1A, opacity: 0.18).blendMode(.multiply)
                    Color.white.opacity(0.14).blendMode(.screen)
                }
                .frame(width: 5)
            }
            .compositingGroup()
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Palette.ink.opacity(0.10), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// An icon on a rounded tile of the paper's colour: a card's 44-point tile,
/// a catalog row's 36-point one.
struct BoardIconTile: View {
    let symbol: String
    var size: CGFloat = 44
    var radius: CGFloat = 12

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(Palette.ink)
            .frame(width: size, height: size)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: radius))
            .accessibilityHidden(true)
    }
}
#endif
