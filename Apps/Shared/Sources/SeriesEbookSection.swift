#if !os(tvOS)
import IssaCore
import IssaUI
import SwiftUI

/// The ebooks fetched on their own for "Ask across a series", on the Downloads
/// screen and nowhere else.
///
/// Manage placement only, under their own heading: the reader did not download
/// these, so they are neither in the Downloaded list nor on the shelf, the
/// book screen or any menu. Each row says what it is and what it takes, and
/// has a Remove of its own, a visible button rather than a swipe or a menu:
/// the row is not a book the reader can do anything else with here.
///
/// Remove on a copy on the device goes through the undo window as any other
/// row does, and is remembered once the window closes; Remove on one still
/// waiting or on its way stops it at once. Either way the book is not fetched
/// on its own again (`AppModel.removeSeriesEbookByHand`).
struct SeriesEbookSection: View {
    @Environment(AppModel.self) private var app

    /// The Downloads screen's scan, which lists the copies on the device.
    let inventory: DownloadsInventory

    /// One row: a copy on the device, or a fetch waiting or under way.
    struct Row: Identifiable {
        let book: Book
        /// Bytes on the device, or nil for a fetch with nothing there yet.
        let bytes: Int64?
        let detail: String
        var id: String { book.uuid }
    }

    /// The copies first, by title, then what is still to come, in the order
    /// it will be fetched. A copy inside its undo window is off the list.
    ///
    /// Static, for the Mac's list, which draws each row as its own row and
    /// asks from a view that has the model in hand.
    @MainActor
    static func rows(app: AppModel, inventory: DownloadsInventory) -> [Row] {
        let removing = app.pendingRemoval.flatMap { $0.format == .ebook ? $0.bookUUID : nil }
        var rows = inventory.seriesItems
            .filter { $0.book.uuid != removing && app.seriesHiddenEbooks.contains($0.book.uuid) }
            .map { item in
                Row(book: item.book, bytes: item.bytes, detail: Self.metaLine(item.book))
            }
        let listed = Set(rows.map(\.id))
        for transfer in app.seriesEbookTransfers where !listed.contains(transfer.bookUUID) {
            guard let book = app.bookByUUID[transfer.bookUUID] else { continue }
            rows.append(Row(book: book, bytes: nil, detail: Self.statusLine(
                transfer.state, waitingForWiFi: app.wifiOnlyDownloads && app.isOnMeteredNetwork)))
        }
        return rows
    }

    var body: some View {
        let rows = Self.rows(app: app, inventory: inventory)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text(AskAICopy.seriesHiddenHeader).overlineStyle()
                    .accessibilityAddTraits(.isHeader)
                ForEach(rows) { row in
                    SeriesEbookRow(row: row) { Self.remove(row, app: app) }
                }
                Text(AskAICopy.seriesHiddenNote).settingsFooter()
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("downloads.series")
        }
    }

    @MainActor
    static func remove(_ row: Row, app: AppModel) {
        withAnimation(.snappy) {
            app.removeSeriesEbookByHand(bookUUID: row.book.uuid, title: row.book.title)
        }
    }

    /// "Ebook · Lewis Carroll", as a downloaded row says it.
    static func metaLine(_ book: Book) -> String {
        let edition = BookContentService.Format.ebook.displayName
        return book.byline.isEmpty ? edition : "\(edition) · \(book.byline)"
    }

    /// Where a fetch with nothing on the device yet stands.
    static func statusLine(_ state: DownloadManager.State?, waitingForWiFi: Bool) -> String {
        switch state {
        case let .downloading(fraction, _, total)? where total > 0:
            AskAICopy.seriesHiddenDownloading(Int(fraction * 100))
        case .downloading?:
            AskAICopy.seriesHiddenDownloading(0)
        default:
            waitingForWiFi ? AskAICopy.seriesHiddenWaitingForWiFi : AskAICopy.seriesHiddenWaiting
        }
    }
}

/// A series row: cover, title, what it is, its size, and Remove.
///
/// Its own view, and on the Mac its own row of the Downloads list, so the
/// button is the row's and no other's. Found by a test by the book it is for
/// (`downloads.series.<uuid>` and its `.remove`), not by its place.
struct SeriesEbookRow: View {
    @Environment(AppModel.self) private var app
    let row: SeriesEbookSection.Row
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: Metrics.spacing12) {
            CoverImage(book: row.book, session: app.session)
                .frame(width: Metrics.scaled(38))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.book.title)
                    .font(Typography.bookTitle)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Text(row.detail)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            Spacer(minLength: Metrics.spacing8)
            if let bytes = row.bytes {
                Text(ByteCountText.text(bytes))
                    .font(Typography.caption.monospacedDigit())
                    .foregroundStyle(Palette.inkSecondary)
            }
            Button(role: .destructive, action: onRemove) {
                Text(AskAICopy.seriesHiddenRemove)
                    .font(Typography.caption.weight(.semibold))
                    .foregroundStyle(Palette.alert)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(AskAICopy.seriesHiddenRemove) \(row.book.title)")
            .accessibilityIdentifier("downloads.series.\(row.book.uuid).remove")
        }
        .padding(.leading, Metrics.spacing12)
        .padding(.vertical, Metrics.spacing4)
        .padding(.trailing, Metrics.spacing4)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.radiusMedium)
                .strokeBorder(Palette.border, lineWidth: 1),
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("downloads.series.\(row.book.uuid)")
    }

    private var accessibilityLabel: String {
        let size = row.bytes.map { ", \(ByteCountText.text($0))" } ?? ""
        return "\(row.book.title), \(row.detail)\(size)"
    }
}

/// The on-device search model, as the Downloads screen lists it: its size on
/// the device and a Remove behind the confirmation Ask AI's card asks.
struct SearchModelStorageRow: View {
    @Environment(AskCoordinator.self) private var coordinator
    let bytes: Int64
    /// Told once the removal has been asked for, so the screen can measure
    /// again as the files go.
    let onRemove: () -> Void
    @State private var confirming = false

    var body: some View {
        HStack(spacing: Metrics.spacing12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(AskAICopy.searchTitle)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.ink)
                Text(ByteCountText.text(bytes))
                    .font(Typography.caption.monospacedDigit())
                    .foregroundStyle(Palette.inkTertiary)
            }
            Spacer(minLength: Metrics.spacing8)
            Button(AskAICopy.searchRemove, role: .destructive) { confirming = true }
                .buttonStyle(.plain)
                .font(Typography.callout.weight(.semibold))
                .foregroundStyle(Palette.alert)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityIdentifier("downloads.searchModel.remove")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads.searchModel")
        .confirmationDialog(AskAICopy.searchRemoveTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button(AskAICopy.searchRemoveConfirm(AskSearchModelCard.formattedSize), role: .destructive) {
                coordinator.removeEmbeddingModel()
                onRemove()
            }
            .accessibilityIdentifier("downloads.searchModel.remove.confirm")
            Button(AskAICopy.cancel, role: .cancel) {}
        } message: {
            Text(AskAICopy.searchRemoveBody(AskSearchModelCard.formattedSize))
        }
    }
}
#endif
