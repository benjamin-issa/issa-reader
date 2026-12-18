import IssaWatchCore
import SwiftUI
import WatchKit

/// "On Watch": the books on the Watch with what each takes, and under them
/// how much that is and how much is left.
///
/// A row is removed by swiping it left, which reveals the red button, or by
/// VoiceOver's "Remove" action. Either asks first: the sheet says the place
/// is kept.
struct OnWatchView: View {
    @Environment(WatchAppModel.self) private var model
    /// The book whose removal is being asked about.
    @State private var removing: WatchShelf.Entry?

    private var screenWidth: CGFloat { WKInterfaceDevice.current().screenBounds.width }

    var body: some View {
        let books = model.shelf.shelf.onWatch
        let stopped = model.stalled.items
        List {
            ForEach(books) { book in
                OnWatchRow(book: book, coverSize: WatchCoverSize.row(screenWidth: screenWidth))
                    .watchListRow()
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            removing = book
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                        .tint(WatchColors.destructiveSwipe.color)
                        .accessibilityIdentifier("watch.onWatch.remove.\(book.id)")
                    }
                    // The same thing for someone who cannot swipe.
                    .accessibilityAction(named: "Remove") { removing = book }
                    .accessibilityIdentifier("watch.onWatch.book.\(book.id)")
            }

            // Wanted, and stopped: listed here too, where the room is
            // managed, each saying why and opening the screen that explains.
            ForEach(stopped) { item in
                Button {
                    model.path.append(.download(bookID: item.id))
                } label: {
                    StoppedRow(item: item)
                }
                .buttonStyle(.plain)
                .watchListRow()
                .accessibilityIdentifier("watch.onWatch.stopped.\(item.id)")
            }

            if books.isEmpty, stopped.isEmpty {
                Text("No books on this Watch")
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("watch.onWatch.empty")
            }

            Text(WatchText.storageFooter(used: model.shelf.shelf.usedBytes, free: model.freeBytes))
                .font(.footnote)
                .foregroundStyle(WatchColors.secondaryText.color)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("watch.onWatch.footer")
        }
        .navigationTitle("On Watch")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $removing) { book in
            RemoveSheet(book: book) { removing = nil }
                .watchCoverShown("onWatch.remove.sheet")
        }
        // Closed, with nothing removed, when the app goes to what is playing.
        .watchCover("onWatch.remove", item: $removing)
    }
}

private struct OnWatchRow: View {
    let book: WatchShelf.Entry
    let coverSize: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            WatchCoverView(bookID: book.id, title: book.title, size: coverSize)
            VStack(alignment: .leading, spacing: 1) {
                Text(book.title)
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(WatchText.size(book.bytes))
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A book that is wanted and has stopped, with the reason in place of a size.
private struct StoppedRow: View {
    let item: StalledDownloads.Item

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(WatchColors.destructiveText.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(StalledDownloads.rowText(for: item.reason))
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// "Remove The Salt Road?"
struct RemoveSheet: View {
    @Environment(WatchAppModel.self) private var model
    let book: WatchShelf.Entry
    let done: () -> Void

    var body: some View {
        WatchMessageScreen(
            heading: WatchText.removeHeading(title: book.title),
            message: "Your place is kept. You can download it again.",
        ) {
            Button("Remove") {
                model.remove(book.id)
                done()
            }
            .buttonStyle(WatchDestructiveButtonStyle())
            .accessibilityIdentifier("watch.remove.confirm")
            Button("Cancel", action: done)
                .buttonStyle(WatchSecondaryButtonStyle())
                .accessibilityIdentifier("watch.remove.cancel")
        }
    }
}

/// "You finished The Salt Road": shown when a book ends.
struct FinishedSheet: View {
    @Environment(WatchAppModel.self) private var model
    let bookID: String

    var body: some View {
        let book = model.shelf.shelf.entry(bookID)
        let clears = model.settings.settings.clearFinished.value
        NavigationStack {
            WatchMessageScreen(
                heading: WatchText.finishedHeading(title: book?.title ?? ""),
                // Only a promise the Watch will keep: with "Clear finished
                // books" off, nothing is going to be removed.
                message: clears ? WatchText.finishedBody(bytes: book?.bytes ?? 0) : nil,
            ) {
                WatchBadge(systemName: "checkmark", size: 40)
            } actions: {
                Button("OK") { model.finishedBookID = nil }
                    .buttonStyle(WatchPrimaryButtonStyle())
                    .accessibilityIdentifier("watch.finished.ok")
                if clears {
                    Button("Keep it") { model.keepFinished(bookID) }
                        .buttonStyle(WatchSecondaryButtonStyle())
                        .accessibilityIdentifier("watch.finished.keep")
                }
            }
            .navigationTitle("Finished")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
