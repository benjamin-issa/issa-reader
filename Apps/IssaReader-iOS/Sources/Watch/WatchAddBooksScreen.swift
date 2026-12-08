import IssaCore
import IssaUI
import IssaWatchCore
import SwiftUI

/// "Add books": the library's read-along books, the ones being read first,
/// each with the button that adds it to the Watch or says where it stands
/// there.
///
/// The iPhone puts nothing on the Watch itself. Adding a book says it is
/// wanted there, in the iPhone's context, and the Watch fetches it from the
/// library over Wi-Fi; removed, it comes off the Watch. What each row says,
/// which button it has, and whether a book can be asked for at all, is
/// `WatchAddBooks`'s to decide.
///
/// A list, and not the cards the other Watch pages are drawn in, for the
/// swipe that removes a book; drawn in the cards' colours.
struct WatchAddBooksScreen: View {
    let watch: WatchCompanion
    @Environment(AppModel.self) private var app

    var body: some View {
        let page = watch.addBooks
        List {
            if page.sections.isEmpty {
                Text(PhoneWatchCopy.addBooksEmpty)
                    .font(.footnote)
                    .foregroundStyle(WatchPageColors.caption)
                    .listRowBackground(Color.clear)
            }
            ForEach(page.sections) { section in
                Section {
                    ForEach(section.rows) { WatchAddBookRow(watch: watch, row: $0, session: app.session) }
                } header: {
                    Text(section.title)
                        .font(.footnote)
                        .textCase(.uppercase)
                        .foregroundStyle(WatchPageColors.caption)
                        .accessibilityAddTraits(.isHeader)
                } footer: {
                    if section.id == page.sections.last?.id {
                        Text(PhoneWatchCopy.addBooksNote)
                            .font(.footnote)
                            .foregroundStyle(WatchPageColors.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, WatchPageMetrics.rowHeight)
        // No wider than 700 points, as the other Watch pages. By the list's
        // frame: margins set on its content widened the content past the
        // screen, which the sweep's scroll check caught.
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(WatchPageColors.ground)
        .navigationTitle(PhoneWatchCopy.addBooksTitle)
        .navigationBarTitleDisplayMode(.large)
        .accessibilityIdentifier("screen.watchAddBooks")
        #if ISSA_UITEST_FIXTURE
        .overlay(alignment: .topLeading) { WatchCommandProbe() }
        #endif
        // How each book on its way is getting on, for as long as the page
        // is open and one is: a page with none asks the Watch nothing.
        .task(id: page.hasBookInFlight) {
            guard page.hasBookInFlight else { return }
            await watch.followStatus()
        }
    }
}

/// One book on the Add books page: its cover, title and where it stands on
/// the Watch, and its button. Swiped, or pressed and held, it offers what
/// the button would.
struct WatchAddBookRow: View {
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
            WatchBookControl(watch: watch, row: row, identifier: "watch.control.\(row.id)")
        }
        .listRowInsets(EdgeInsets(
            top: 8, leading: WatchPageMetrics.rowInset, bottom: 8, trailing: WatchPageMetrics.rowInset))
        .listRowBackground(WatchPageColors.group)
        .listRowSeparatorTint(WatchPageColors.divider)
        // By the row's own book, taken here: a row's actions act on its row.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if row.isOn {
                Button(PhoneWatchCopy.remove, role: .destructive) { watch.keep(row.id, onWatch: false) }
            }
        }
        .contextMenu {
            // Headed by the book, as the tick's menu is, so it is never one
            // bare row floating by itself.
            Section(row.title) {
                if row.isOn {
                    Button(PhoneWatchCopy.removeFromWatch, systemImage: "trash", role: .destructive) {
                        watch.keep(row.id, onWatch: false)
                    }
                } else {
                    Button(PhoneWatchCopy.addToWatch, systemImage: "plus.circle") {
                        watch.keep(row.id, onWatch: true)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.addBook.\(row.id)")
    }
}

/// What stands at the end of a book's row: ⊕ to add it, a ring while it is
/// on its way, a tick once it is on the Watch, a warning when it cannot get
/// there (`WatchAddBooks.Row.Control`).
///
/// Borderless, so that each is a target of its own: a list makes a row with
/// a plain button in it into that button from edge to edge, and a row's
/// other actions are its swipe and its menu.
struct WatchBookControl: View {
    let watch: WatchCompanion
    let row: WatchAddBooks.Row
    let identifier: String
    /// Off on a book's own screen, which has buttons of its own: the ring
    /// and the tick are drawn, and not pressed.
    var isInteractive = true

    var body: some View {
        Group {
            switch row.control {
            case .add:
                Button { watch.keep(row.id, onWatch: true) } label: {
                    WatchControlGlyph(systemName: "plus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(PhoneWatchCopy.addToWatch), \(row.title)")
            case .waitingForWatch:
                ProgressView()
                    .controlSize(.small)
                    .frame(width: WatchPageMetrics.rowHeight, height: WatchPageMetrics.rowHeight)
                    .accessibilityElement()
                    .accessibilityLabel(PhoneWatchCopy.waitingForWatch)
            case .waiting:
                WatchDownloadRing(fraction: 0)
                    .accessibilityElement()
                    .accessibilityLabel(row.line ?? PhoneWatchCopy.waitingToDownload)
            case let .downloading(fraction):
                if isInteractive {
                    Button { watch.keep(row.id, onWatch: false) } label: {
                        WatchDownloadRing(fraction: fraction, showsStop: true)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(PhoneWatchCopy.removeFromWatch), \(row.title)")
                    .accessibilityValue(PhoneWatchCopy.downloading(fraction))
                } else {
                    WatchDownloadRing(fraction: fraction)
                        .accessibilityElement()
                        .accessibilityLabel(PhoneWatchCopy.downloading(fraction))
                }
            case let .paused(fraction):
                WatchDownloadRing(fraction: fraction)
                    .accessibilityElement()
                    .accessibilityLabel(PhoneWatchCopy.paused)
            case .onWatch:
                if isInteractive {
                    // Headed by the book, so the menu is never one bare row
                    // floating by itself.
                    Menu {
                        Section(row.title) {
                            Button(PhoneWatchCopy.removeFromWatch, systemImage: "trash", role: .destructive) {
                                watch.keep(row.id, onWatch: false)
                            }
                        }
                    } label: {
                        WatchControlGlyph(systemName: "checkmark.circle.fill")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(PhoneWatchCopy.onYourWatch), \(row.title)")
                } else {
                    WatchControlGlyph(systemName: "checkmark.circle.fill")
                        .accessibilityElement()
                        .accessibilityLabel(PhoneWatchCopy.onYourWatch)
                }
            case .attention:
                WatchControlGlyph(systemName: "exclamationmark.triangle.fill", colour: Palette.alert)
                    // The warning under the title says it.
                    .accessibilityHidden(true)
            case let .other(fraction):
                // A state this iPhone has no words for: the ring alone, and
                // nothing said.
                WatchDownloadRing(fraction: fraction)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier(identifier)
    }
}

/// One of the control's symbols, on a square a finger can hit.
struct WatchControlGlyph: View {
    let systemName: String
    var colour: Color = WatchPageColors.accent

    var body: some View {
        Image(systemName: systemName)
            .font(.title2)
            .foregroundStyle(colour)
            .frame(width: WatchPageMetrics.rowHeight, height: WatchPageMetrics.rowHeight)
            .contentShape(Rectangle())
    }
}

/// A book on its way to the Watch: a ring as far as it has got, hollow
/// before it has begun, with a stop square where a tap stops it.
struct WatchDownloadRing: View {
    let fraction: Double
    var showsStop = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(WatchPageColors.switchOff, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(WatchPageColors.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if showsStop {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(WatchPageColors.accent)
                    .frame(width: 8, height: 8)
            }
        }
        .frame(width: 26, height: 26)
        .frame(width: WatchPageMetrics.rowHeight, height: WatchPageMetrics.rowHeight)
        .contentShape(Rectangle())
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
