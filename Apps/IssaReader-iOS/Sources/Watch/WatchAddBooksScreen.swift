import IssaCore
import IssaUI
import IssaWatchCore
import SwiftUI

/// "Add books": the library's read-along books, each with its "Keep on Apple
/// Watch" switch.
///
/// The iPhone puts nothing on the Watch itself. A switch says the book is
/// wanted there, in the iPhone's context, and the Watch fetches it from the
/// library when it is next charging on Wi-Fi; switched off, the book comes
/// off the Watch. What each row says, and whether a book can be asked for at
/// all, is `WatchAddBooks`'s to decide.
struct WatchAddBooksScreen: View {
    let watch: WatchCompanion
    @Environment(AppModel.self) private var app

    var body: some View {
        let rows = watch.addBooks.rows
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if rows.isEmpty {
                    WatchFootnote(text: PhoneWatchCopy.addBooksEmpty)
                } else {
                    WatchGroup {
                        ForEach(rows) { WatchBookSwitchRow(watch: watch, row: $0, session: app.session) }
                    }
                    WatchFootnote(text: PhoneWatchCopy.addBooksNote)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(WatchPageColors.ground)
        .navigationTitle(PhoneWatchCopy.addBooksTitle)
        .navigationBarTitleDisplayMode(.large)
        .accessibilityIdentifier("screen.watchAddBooks")
        .task { await watch.bridge.refreshStatus() }
    }
}

/// One book on the Add books page: its cover, title and where it stands on
/// the Watch, and its switch.
struct WatchBookSwitchRow: View {
    let watch: WatchCompanion
    let row: WatchAddBooks.Row
    let session: Session?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Group {
                if let book = watch.book(row.id) {
                    CoverImage(book: book, session: session, localPixels: 120)
                } else {
                    WatchCoverPlaceholder()
                }
            }
            .frame(width: WatchPageMetrics.coverWidth)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                if !row.status.isEmpty {
                    Text(row.status)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                }
                WatchKeepNotes(row: row)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            WatchSwitch(
                label: "\(PhoneWatchCopy.keepOnWatch), \(row.title)",
                identifier: "watch.keep.\(row.id)",
                // By the row's own book, taken here: a row's switch acts on
                // its row.
                isOn: Binding(get: { row.isOn }, set: { watch.keep(row.id, onWatch: $0) }))
        }
        .watchRow()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.addBook.\(row.id)")
    }
}

/// What is said under a book that is wanted on the Watch and cannot simply
/// go there: why it will not arrive, in the warning colour, or what keeping
/// it will cost, quietly.
struct WatchKeepNotes: View {
    let row: WatchAddBooks.Row
    var font: Font = .footnote
    var quiet: Color = WatchPageColors.caption

    var body: some View {
        if let warning = row.warning {
            Text(warning)
                .font(font)
                .foregroundStyle(Palette.alert)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let note = row.note {
            Text(note)
                .font(font)
                .foregroundStyle(quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
