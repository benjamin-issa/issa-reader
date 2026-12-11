import IssaCore
import IssaWatchCore
import SwiftUI
import WatchKit

/// The library's read-along books, to fetch onto the Watch: the ones being
/// read first, under "Currently reading", then the rest under "All books".
struct LibraryView: View {
    @Environment(WatchAppModel.self) private var model

    private var screenWidth: CGFloat { WKInterfaceDevice.current().screenBounds.width }

    var body: some View {
        let rows = model.libraryRows
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if rows.all.isEmpty {
                    emptyState
                } else {
                    if !rows.reading.isEmpty {
                        LibraryCaption(title: "CURRENTLY READING", identifier: "watch.library.reading")
                        ForEach(rows.reading) { row in
                            LibraryRowView(row: row, coverSize: WatchCoverSize.row(screenWidth: screenWidth))
                        }
                    }
                    if !rows.rest.isEmpty {
                        LibraryCaption(title: "ALL BOOKS", identifier: "watch.library.all")
                            .padding(.top, rows.reading.isEmpty ? 0 : 4)
                        ForEach(rows.rest) { row in
                            LibraryRowView(row: row, coverSize: WatchCoverSize.row(screenWidth: screenWidth))
                        }
                    }
                }
            }
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.refreshLibrary(.libraryOpened) }
    }

    @ViewBuilder
    private var emptyState: some View {
        switch model.libraryState {
        case .idle, .loading:
            ProgressView()
                .tint(WatchColors.accent.color)
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
        case let .failed(reason):
            // Often the truth is simply that the library is at home and the
            // Watch is not, so the server's own sentence is shown as it is.
            Text("Couldn't load your library")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(reason)
                .font(.footnote)
                .foregroundStyle(WatchColors.secondaryText.color)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again") { Task { await model.refreshLibrary(.tryAgain) } }
                .buttonStyle(WatchPrimaryButtonStyle())
                .padding(.top, 6)
        case .loaded:
            Text("No read-along books")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("watch.library.empty")
            Text("The Watch plays books that have a read-along. Your library has none yet.")
                .font(.footnote)
                .foregroundStyle(WatchColors.secondaryText.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A small caption over a group of rows, as "ON THIS WATCH" is on Home.
private struct LibraryCaption: View {
    let title: String
    let identifier: String

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .tracking(1)
            .foregroundStyle(WatchColors.secondaryText.color)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }
}

private struct LibraryRowView: View {
    @Environment(WatchAppModel.self) private var model
    let row: WatchLibraryRow
    let coverSize: CGFloat

    var body: some View {
        Button {
            switch row.accessory {
            case .onWatch:
                model.path.append(.player(bookID: row.id, autoplay: true))
            case .download, .inFlight, .attention:
                model.path.append(.download(bookID: row.id))
            case .unavailable:
                break
            }
        } label: {
            BookRowLabel(bookID: row.id, title: row.title, detail: row.detail, coverSize: coverSize) {
                accessory
            }
        }
        .buttonStyle(.plain)
        .disabled(row.accessory == .unavailable)
        .accessibilityIdentifier("watch.library.book.\(row.id)")
        .accessibilityValue(accessibilityValue)
    }

    @ViewBuilder
    private var accessory: some View {
        switch row.accessory {
        case .download:
            Image(systemName: "icloud.and.arrow.down")
                .foregroundStyle(WatchColors.accent.color)
                .accessibilityHidden(true)
        case .onWatch:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(WatchColors.accent.color)
                .accessibilityHidden(true)
        case let .inFlight(fraction):
            WatchProgressRing(fraction: fraction, lineWidth: 3) { EmptyView() }
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
        case .attention:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(WatchColors.destructiveText.color)
                .accessibilityHidden(true)
        case .unavailable:
            EmptyView()
        }
    }

    /// What the glyph at the end of the row says, for VoiceOver.
    private var accessibilityValue: String {
        switch row.accessory {
        case .download: "Not on this Watch"
        case .onWatch: "On this Watch"
        case let .inFlight(fraction): "Downloading, \(WatchText.percent(fraction))"
        case .attention: "Needs attention"
        case .unavailable: ""
        }
    }
}
