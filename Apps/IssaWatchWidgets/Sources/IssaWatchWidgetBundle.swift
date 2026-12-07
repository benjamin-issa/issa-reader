import IssaCore
import IssaWatchCore
import SwiftUI
import UIKit
import WidgetKit

@main
struct IssaWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        CurrentBookWatchWidget()
    }
}

/// The Watch's one widget: the book to carry on with.
///
/// One widget in four shapes, so every kind of watch face has a place for
/// it, and the rectangular one doubles as the card in the Smart Stack. All of
/// them say the same thing and open the same thing: the player, at the
/// book's place, not playing.
///
/// Its kind is `CurrentBookSnapshotStore.widgetKind`, the name the app asks
/// WidgetKit to reload when the book's record changes.
struct CurrentBookWatchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CurrentBookSnapshotStore.widgetKind, provider: WatchGlanceProvider()) { entry in
            WatchGlanceEntryView(entry: entry)
        }
        .configurationDisplayName("Issa Reader")
        .description("The book you are listening to, and how much of it is left.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct WatchGlanceEntry: TimelineEntry {
    let date: Date
    /// The book on record, or nil when there is none to carry on with.
    let content: WatchGlanceContent?
    /// Its cover, cut down by the app before it was left here.
    let cover: Data?

    /// Raised while a book is unfinished, so the Smart Stack brings the card
    /// up; nothing for a finished book, or none.
    var relevance: TimelineEntryRelevance? {
        content.map { TimelineEntryRelevance(score: $0.relevance) }
    }
}

/// Reads the record the app left in the group they share.
///
/// One entry, never replaced on a schedule: nothing here changes with the
/// clock. The app asks for a reload when the record does, which is when a
/// book is opened, paused, stopped or moved on a chapter.
struct WatchGlanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> WatchGlanceEntry {
        WatchGlanceEntry(date: .now, content: nil, cover: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchGlanceEntry) -> Void) {
        completion(Self.entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchGlanceEntry>) -> Void) {
        completion(Timeline(entries: [Self.entry()], policy: .never))
    }

    static func entry() -> WatchGlanceEntry {
        guard let snapshot = CurrentBookSnapshotStore.read() else {
            return WatchGlanceEntry(date: .now, content: nil, cover: nil)
        }
        let content = WatchGlanceContent(snapshot: snapshot)
        return WatchGlanceEntry(
            date: .now, content: content,
            cover: content.hasCover ? CurrentBookSnapshotStore.readCover() : nil)
    }
}

/// Picks the drawing for the place the system is showing the widget in.
struct WatchGlanceEntryView: View {
    let entry: WatchGlanceEntry

    @Environment(\.widgetFamily) private var family
    /// True in the Smart Stack, which draws a card behind its widgets; false
    /// on a watch face, which does not.
    @Environment(\.showsWidgetContainerBackground) private var isInSmartStack

    var body: some View {
        WatchGlanceView(place: place, content: entry.content, cover: cover)
            .containerBackground(WatchColors.card.color, for: .widget)
    }

    private var place: WatchGlancePlace {
        switch family {
        case .accessoryCircular: .circular
        case .accessoryCorner: .corner
        case .accessoryInline: .inline
        case .accessoryRectangular: isInSmartStack ? .smartStack : .rectangular
        default: .circular
        }
    }

    private var cover: Image? {
        entry.cover.flatMap { UIImage(data: $0) }.map { Image(uiImage: $0) }
    }
}
