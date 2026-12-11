import IssaWatchCore
import SwiftUI
import WidgetKit

// What the Watch's complications and its Smart Stack card draw.
//
// Compiled into the widget extension, which shows them, and into the app,
// whose debug gallery shows them side by side on a simulator: a watch face
// cannot be asked for a picture of one. Each takes the place it is drawn in
// as a parameter for that reason. The widget reads it from its environment
// and passes it on.

/// Where a glance is drawn.
enum WatchGlancePlace: Hashable {
    case circular
    case corner
    /// The rectangle on a watch face.
    case rectangular
    /// The same family in the Smart Stack, where it is a card.
    case smartStack
    case inline
}

struct WatchGlanceView: View {
    let place: WatchGlancePlace
    /// The book to carry on with, or nil when there is none.
    let content: WatchGlanceContent?
    var cover: Image?

    var body: some View {
        Group {
            switch place {
            case .circular: circular
            case .corner: corner
            case .rectangular: rectangular
            case .smartStack: smartStack
            case .inline: inline
            }
        }
        .widgetURL(content?.url)
    }

    // MARK: - Circular: a ring round a book, with the percent

    private var circular: some View {
        Gauge(value: content?.progress ?? 0) {
            Image(systemName: "book.fill")
        } currentValueLabel: {
            VStack(spacing: 0) {
                Image(systemName: "book.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(WatchColors.accent.color)
                    .widgetAccentable()
                if let content {
                    Text(content.percentText)
                        .font(.system(size: 11, weight: .bold))
                        .minimumScaleFactor(0.7)
                }
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(WatchColors.accent.color)
        .accessibilityLabel(content.map { "\($0.title), \($0.percentText)" } ?? "Issa Reader")
    }

    // MARK: - Corner: a book, and a gauge along the corner of the screen

    private var corner: some View {
        Image(systemName: "book.fill")
            .font(.title3)
            .foregroundStyle(WatchColors.accent.color)
            .widgetAccentable()
            .widgetLabel {
                ProgressView(value: content?.progress ?? 0)
                    .tint(WatchColors.accent.color)
            }
            .accessibilityLabel(content.map { "\($0.title), \($0.percentText)" } ?? "Issa Reader")
    }

    // MARK: - Rectangular: cover, title, time left, a thin bar

    private var rectangular: some View {
        HStack(spacing: 7) {
            coverView(side: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(content?.title ?? "Issa Reader")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .privacySensitive()
                    .widgetAccentable()
                if let left = content?.leftText {
                    Text(left)
                        .font(.system(size: 12))
                        .foregroundStyle(WatchColors.secondaryText.color)
                }
                if let content {
                    // A thin bar of the page's own: the system's is as tall
                    // as the line of text above it.
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(WatchColors.progressTrack.color)
                            Capsule()
                                .fill(WatchColors.accent.color)
                                .frame(width: proxy.size.width * content.progress)
                                .widgetAccentable()
                        }
                    }
                    .frame(height: 4)
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - The Smart Stack card: CONTINUE, the title, the time left

    private var smartStack: some View {
        HStack(spacing: 8) {
            coverView(side: 45)
            VStack(alignment: .leading, spacing: 1) {
                if content != nil {
                    Text(WatchPlayerText.continueLabel)
                        .font(.system(size: 13))
                        .tracking(1)
                        .foregroundStyle(WatchColors.accent.color)
                }
                Text(content?.title ?? "Issa Reader")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .privacySensitive()
                if let left = content?.leftText {
                    Text(left)
                        .font(.system(size: 13))
                        .foregroundStyle(WatchColors.secondaryText.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Inline: one line above the time

    private var inline: some View {
        Label {
            Text(content?.inlineText ?? "Issa Reader").privacySensitive()
        } icon: {
            Image(systemName: "book.fill")
        }
    }

    /// The book's cover, or the book glyph where it has none. The title is
    /// what is redacted on a locked face; a cover says as much, so it goes
    /// with it.
    private func coverView(side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Group {
            if let cover, content?.hasCover == true {
                cover.resizable().scaledToFill()
            } else {
                ZStack {
                    WatchColors.control.color
                    Image(systemName: "book.closed.fill")
                        .font(.system(size: side * 0.42))
                        .foregroundStyle(WatchColors.accent.color)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .privacySensitive()
        .accessibilityHidden(true)
    }
}
