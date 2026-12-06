import IssaCore
import IssaWatchCore
import SwiftUI
import WidgetKit

@main
struct IssaWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        OpenReaderWidget()
    }
}

/// A complication that opens the app: the book glyph, in a circle.
///
/// It reads nothing and never changes, so its timeline is one entry that is
/// never replaced. Its kind is `CurrentBookSnapshotStore.widgetKind`, the
/// name the iPhone's widget goes by and the one the app asks WidgetKit to
/// reload when the book being read moves.
struct OpenReaderWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CurrentBookSnapshotStore.widgetKind, provider: OpenReaderProvider()) { _ in
            OpenReaderView()
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Issa Reader")
        .description("Opens Issa Reader.")
        .supportedFamilies([.accessoryCircular])
    }
}

struct OpenReaderEntry: TimelineEntry {
    let date: Date
}

struct OpenReaderProvider: TimelineProvider {
    func placeholder(in context: Context) -> OpenReaderEntry {
        OpenReaderEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (OpenReaderEntry) -> Void) {
        completion(OpenReaderEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OpenReaderEntry>) -> Void) {
        completion(Timeline(entries: [OpenReaderEntry(date: .now)], policy: .never))
    }
}

struct OpenReaderView: View {
    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: "book.fill")
                .font(.title3)
                // The accent where the face draws in full colour; where it
                // tints its complications, the face's own colour.
                .foregroundStyle(WatchColors.accent.color)
                .widgetAccentable()
        }
        .accessibilityLabel("Issa Reader")
    }
}
