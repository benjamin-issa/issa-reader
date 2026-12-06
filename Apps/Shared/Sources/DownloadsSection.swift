import IssaCore
import IssaUI
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// What is on this device, and the one way to take it off again.
///
/// One component drawn by three platforms and two screens, so that a redesign
/// of the downloads list is an edit to this file and to nothing else. The
/// Reading tab shows four rows and a link to the rest; the Downloads screen
/// shows every row plus the transfers still arriving. Both get the same row,
/// the same menu — the book's own (`.bookMenu`), with this row's removal last —
/// and the same removal.
///
/// **Nothing here starts a download.** This is a management surface: it lists
/// what a reader has already chosen to keep and lets them stop keeping it. A
/// book is fetched from its own screen, where the edition being fetched is
/// visible and the size is stated before the tap.
///
/// The Reading tab is a `ScrollView` over a `LazyVStack`, not a `List`, so
/// `swipeActions` is unavailable — it works only in the shape `BookSearchView`
/// has. The swipe below is written out by hand for that reason, and the hold
/// menu exists on every platform because a gesture nobody can see is not an
/// affordance and VoiceOver cannot perform one at all.
///
/// The phone's Downloads screen is the same shape, and must stay it. Each card
/// carries its own `.bookMenu`, and that only opens the right book's menu when
/// the card is a view of its own: put them in a `List` — as that screen did,
/// all of them inside one row — and UIKit attaches the menu to the collection
/// view's cell instead, so every press opens the first card's menu (and, as
/// reported, iOS 27 adds an "Ask Siri" item to such a menu). The Mac's
/// Downloads list is a `List` and so cannot avoid the equivalent; see
/// `listRows` for what it does instead.
struct DownloadsSection: View {
    /// Which surface is drawing it.
    enum Placement {
        /// The Reading tab: a few rows, a total, and a link to the full screen.
        case reading
        /// The Downloads screen itself: every row, the transfers still
        /// arriving, and no link back to where you already are.
        case manage
    }

    @Environment(AppModel.self) private var app
    #if os(macOS)
    @Environment(MacBookSelection.self) private var selection: MacBookSelection?
    @Environment(\.openWindow) private var openWindow
    #endif

    var placement: Placement = .reading
    /// Supplied by the Downloads screen, which needs the same scan for its
    /// storage bar and must not run a second one. Nil in the Reading tab,
    /// which scans for itself — cheaply; see `Scope.booksOnly`.
    var inventory: DownloadsInventory?
    /// Where "Show all" goes. The Reading tab points it at the `.downloaded`
    /// shelf the library already has, so this is not a second list of the same
    /// books with its own rules.
    var showAll: (() -> Void)?
    /// The Mac Downloads list's selected row, by item id, when that list
    /// draws this section as its own rows (`DownloadsView`).
    var selectedRow: String?

    @State private var scanned: DownloadsInventory = .empty
    /// Which row has its Delete button revealed. One at a time: two open rows
    /// is two red buttons and no way to tell which a tap means.
    @State private var openRow: String?

    /// The mockup's four. Enough to be useful in a tab that is mostly about
    /// something else, and short enough that "Show all" is the honest route to
    /// the rest.
    private static let readingRowLimit = 4

    private var current: DownloadsInventory { inventory ?? scanned }

    /// The rows, with any removal still inside its undo window taken out —
    /// the bytes are still on disk, deliberately, but the reader has said they
    /// should not be.
    private var items: [DownloadsInventory.DownloadedItem] {
        let pending = app.pendingRemoval?.id
        return current.items.filter { $0.id != pending }
    }

    private var visibleItems: [DownloadsInventory.DownloadedItem] {
        placement == .reading ? Array(items.prefix(Self.readingRowLimit)) : items
    }

    /// What the scan below depends on, spelled so that any change to it is a
    /// change to the key.
    ///
    /// Counts, and only counts, until now — and a count is exactly the wrong
    /// shape for this. Removing one edition of a two-edition book changes no
    /// count at all: `downloadedUUIDs` is keyed by book and still contains it,
    /// and the transfer list never held it. So the row stayed on screen with
    /// its old size and the header's total stayed wrong, until something else
    /// happened to move a number. On the Apple TV, which has no undo window and
    /// so no `removing` to change either, there was nothing else.
    ///
    /// `downloadsRevision` is the fix: the model bumps it whenever it has
    /// reason to think the directory changed, which is the only thing that can
    /// see a removal a count cannot. The transfer list is keyed on its jobs
    /// rather than its length for the same reason — one transfer finishing as
    /// another starts is a change of no length at all.
    private struct RefreshKey: Equatable {
        let revision: Int
        let downloaded: Int
        let books: Int
        let jobs: [DownloadManager.Job]
        let removing: String?
    }

    /// Whether any transfer is on screen above the rows. Both the heading and
    /// the empty state below depend on it, and they must agree.
    private var showsTransfers: Bool {
        placement == .manage && !app.downloadsPending.isEmpty
    }

    var body: some View {
        #if os(macOS)
        if placement == .manage {
            listRows
        } else {
            stacked
        }
        #else
        stacked
        #endif
    }

    #if os(macOS)
    /// The Mac's Downloads screen: the same parts, each its own row of the
    /// screen's `List` rather than all of them stacked inside one.
    ///
    /// Inside one row they were one row to AppKit, which attaches a context
    /// menu to a table row — so a right-click on any card showed the first
    /// card's `.bookMenu`, and its "Remove download" removed the first book
    /// (F1). As rows, each card is tagged with its item's id, selectable, and
    /// the list's own menu, double-click and ⌫ act on the row they name
    /// (`DownloadsView`, `DownloadsRowCommands`).
    ///
    /// The phone had the same bug (a long press opened the first card's menu)
    /// and leaves the `List` rather than taking this fix: every row of a touch
    /// `List` is a collection-view cell, which is what UIKit hangs a menu from
    /// (and, as reported, iOS 27 gives such a menu an "Ask Siri" item that
    /// nothing can remove). Its Downloads screen is not a `List` any more, so
    /// the cards are views of their own and `stacked` is right for it.
    @ViewBuilder
    private var listRows: some View {
        if showsTransfers {
            Text("Downloading").overlineStyle()
            ForEach(app.downloadsPending, id: \.job) { item in
                transferRow(item.job, state: item.state)
            }
        }
        header
        if items.isEmpty {
            if !showsTransfers { emptyState }
        } else {
            hint
            ForEach(visibleItems) { item in
                row(item)
                    .tag(item.id)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(accessibilityLabel(item))
                    .accessibilityIdentifier(Self.rowIdentifier(item))
                    .bookDetailsAccessibilityAction(item.book)
                    .accessibilityAction(named: "Remove download") { remove(item) }
            }
        }
    }
    #endif

    private var stacked: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            if showsTransfers {
                // The heading the rewire onto this shared component dropped.
                // Without it the transfer rows sat directly under "Downloaded",
                // labelled as the thing they are on their way to becoming.
                Text("Downloading").overlineStyle()
                transfers
            }
            header
            if items.isEmpty {
                // Not while transfers are listed above. "Nothing on this
                // device" under three moving progress bars is the screen
                // contradicting itself, and it is the state a reader is most
                // likely to be looking at — they have just started a download.
                if !showsTransfers { emptyState }
            } else {
                hint
                rows
                showAllLink
            }
        }
        // Only when this view owns the scan. Keyed rather than a bare `.task`
        // plus an `.onChange` starting its own: two walks of the disk in flight
        // at once finish in whichever order they finish, and the loser writes
        // its stale totals last.
        .task(id: refreshKey) {
            guard inventory == nil else { return }
            scanned = await DownloadsInventory.scan(
                books: app.books, downloaded: app.downloadedUUIDs, scope: .booksOnly)
        }
    }

    private var refreshKey: RefreshKey {
        RefreshKey(
            revision: app.downloadsRevision,
            downloaded: app.downloadedUUIDs.count,
            books: app.books.count,
            jobs: app.downloadsPending.map(\.job),
            removing: app.pendingRemoval?.id,
        )
    }

    // MARK: - Header

    /// The same shape as `BookRail`'s: an overline, and a link on the right
    /// whose label is short of 44 points but whose target is not.
    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Downloaded").overlineStyle()
            Spacer(minLength: Metrics.spacing8)
            Text(summary)
                .font(Typography.caption)
                .foregroundStyle(Palette.inkTertiary)
                .monospacedDigit()
                .lineLimit(1)
            if placement == .reading {
                NavigationLink {
                    DownloadsView()
                } label: {
                    Text("Manage")
                        .font(Typography.caption.weight(.semibold))
                        .foregroundStyle(Palette.tangerinePressed)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Manage downloads")
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// "4 books · 1.4 GB". Books, not rows: one book with a read-along and an
    /// ebook on the device is two rows and two sizes, but it is one book and a
    /// reader counts books.
    ///
    /// Counted over the visible rows rather than over the scan, so a removal
    /// inside its undo window is out of the total as well as off the list. The
    /// bytes really are still on disk for those six seconds — that is the whole
    /// point of the window — but a header that says five while four are listed
    /// reads as a bug rather than as a grace period.
    private var summary: String {
        let count = DownloadsInventory.bookCount(of: items)
        let bytes = DownloadsInventory.bytes(of: items)
        return "\(count) book\(count == 1 ? "" : "s") · \(ByteCountText.text(bytes))"
    }

    @ViewBuilder
    private var hint: some View {
        #if os(tvOS)
        // The poster's own caption says it, under each one.
        EmptyView()
        #else
        Text(Self.hintText)
            .font(Typography.caption)
            .foregroundStyle(Palette.inkQuaternary)
            .fixedSize(horizontal: false, vertical: true)
        #endif
    }

    #if !os(tvOS)
    /// Names the gesture the platform actually has. A phone hint about
    /// right-clicking, or a Mac hint about swiping, is worse than no hint: it
    /// teaches the reader that the app does not know what it is running on.
    static var hintText: String {
        #if os(macOS)
        "Right-click a book to remove it from this device. It stays in your library."
        #else
        "Swipe a book left to remove it from this device. It stays in your library."
        #endif
    }
    #endif

    // MARK: - Rows

    @ViewBuilder
    private var rows: some View {
        #if os(tvOS)
        posterRail
        #else
        VStack(spacing: Metrics.spacing8) {
            ForEach(visibleItems) { item in
                removableRow(item)
            }
        }
        #endif
    }

    #if os(tvOS)
    /// A shelf of posters, like every other shelf on the television. Hold
    /// Select for the book's menu, whose last item removes this edition; a
    /// press opens the book, which is what a press does everywhere else here
    /// and is why the menu does not repeat it.
    private var posterRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: Metrics.spacing12) {
                ForEach(visibleItems) { item in
                    BookLink(
                        book: item.book, session: app.session,
                        focusEdition: item.format, onRemoveFocused: { remove(item) },
                    ) {
                        VStack(alignment: .leading, spacing: Metrics.spacing4) {
                            CoverImage(book: item.book, session: app.session)
                                .frame(width: 220)
                            Text(item.book.title)
                                .font(Typography.caption)
                                .foregroundStyle(Palette.ink)
                                .lineLimit(2)
                                .frame(width: 220, alignment: .leading)
                            Text("\(ByteCountText.text(item.bytes)) · stays in your library")
                                .font(Typography.caption)
                                .foregroundStyle(Palette.inkTertiary)
                                .lineLimit(2)
                                .frame(width: 220, alignment: .leading)
                        }
                    }
                }
            }
        }
        // Edge to edge with the margin put back as a content inset, exactly as
        // `BookRail` does it, and declared as a deliberate bleed for the same
        // reason: the layout sweep cannot tell a shelf that continues off
        // screen from one that has been cut off.
        .scrollClipDisabled()
        .padding(.horizontal, -Metrics.screenMargin)
        .contentMargins(.horizontal, Metrics.screenMargin, for: .scrollContent)
        .accessibilityIdentifier("rail.downloaded")
    }
    #endif

    #if !os(tvOS)
    @ViewBuilder
    private func removableRow(_ item: DownloadsInventory.DownloadedItem) -> some View {
        #if os(iOS)
        SwipeToRemove(
            id: item.id, openRow: $openRow,
            onRemove: { remove(item) },
            onTap: { open(item.book) },
        ) {
            row(item)
        }
        .bookMenu(item.book, focusEdition: item.format, onRemoveFocused: { remove(item) })
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(item))
        .accessibilityIdentifier(Self.rowIdentifier(item))
        .accessibilityAction(named: "Open") { open(item.book) }
        .bookDetailsAccessibilityAction(item.book)
        .accessibilityAction(named: "Remove download") { remove(item) }
        #else
        row(item)
            .contentShape(Rectangle())
            .onTapGesture { select(item.book) }
            .bookMenu(item.book, focusEdition: item.format, onRemoveFocused: { remove(item) })
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel(item))
            .accessibilityIdentifier(Self.rowIdentifier(item))
            .bookDetailsAccessibilityAction(item.book)
            .accessibilityAction(named: "Remove download") { remove(item) }
        #endif
    }

    /// Cover, title in the reading face, edition and author, size on the right.
    private func row(_ item: DownloadsInventory.DownloadedItem) -> some View {
        HStack(spacing: Metrics.spacing12) {
            CoverImage(book: item.book, session: app.session)
                .frame(width: Metrics.scaled(38))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.book.title)
                    .font(Typography.bookTitle)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Text(metaLine(item))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: Metrics.spacing8)
            // Tabular, so a column of sizes lines up instead of dancing.
            Text(ByteCountText.text(item.bytes))
                .font(Typography.caption.monospacedDigit())
                .foregroundStyle(Palette.inkSecondary)
        }
        // `ResumeRow`'s card, so the two blocks in this tab are the same object
        // drawn twice rather than two ideas of what a row looks like.
        .padding(Metrics.spacing12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.radiusMedium)
                .strokeBorder(isSelected(item) ? Palette.tangerine : Palette.border, lineWidth: 1),
        )
        .contentShape(Rectangle())
    }

    /// "Read-along · Bram Stoker". `displayName`, never the server's
    /// "Readaloud" — one definition, on the format itself.
    private func metaLine(_ item: DownloadsInventory.DownloadedItem) -> String {
        let byline = item.book.byline
        return byline.isEmpty
            ? item.format.displayName
            : "\(item.format.displayName) · \(byline)"
    }

    private func accessibilityLabel(_ item: DownloadsInventory.DownloadedItem) -> String {
        "\(item.book.title), \(metaLine(item)), \(ByteCountText.text(item.bytes))"
    }

    /// What a UI test finds a row by. Book *and* edition, as the row is: a book
    /// with a read-along and an ebook on the device is two rows with one title,
    /// and a test that pressed "the Peter and Wendy row" would be choosing
    /// between them by luck. A label match ("Title, ") cannot say which row it
    /// pressed; this can.
    static func rowIdentifier(_ item: DownloadsInventory.DownloadedItem) -> String {
        "downloads.row.\(item.id)"
    }

    private func isSelected(_ item: DownloadsInventory.DownloadedItem) -> Bool {
        #if os(macOS)
        // The list's own row on the Downloads screen; the inspector's book in
        // the Reading screen's stack, which has no list to select in.
        placement == .manage ? selectedRow == item.id : selection?.bookID == item.book.uuid
        #else
        false
        #endif
    }
    #endif

    // MARK: - Transfers

    /// Books on their way onto the device.
    ///
    /// Only on the Downloads screen: the Reading tab's section is the mockup's,
    /// which lists what is *on* the device. Same rows, same removal — and
    /// removal here is the one that used to bring the file back, because it
    /// forgot the state row without cancelling the transfer behind it.
    @ViewBuilder
    private var transfers: some View {
        VStack(spacing: Metrics.spacing8) {
            ForEach(app.downloadsPending, id: \.job) { item in
                transferRow(item.job, state: item.state)
            }
        }
    }

    @ViewBuilder
    private func transferRow(_ job: DownloadManager.Job, state: DownloadManager.State) -> some View {
        let book = app.books.first { $0.uuid == job.bookUUID }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book?.title ?? "Book")
                        .font(Typography.bookTitle)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(Self.statusText(job, state))
                        .font(Typography.caption)
                        .foregroundStyle(state.isFailure ? Palette.alert : Palette.inkTertiary)
                        .monospacedDigit()
                }
                Spacer(minLength: Metrics.spacing8)
                transferButtons(job, state: state)
            }
            if state.isActive || state.fraction > 0 {
                ProgressView(value: state.fraction)
                    .tint(Palette.tangerine)
            }
        }
        .padding(Metrics.spacing12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.radiusMedium)
                .strokeBorder(Palette.border, lineWidth: 1),
        )
    }

    @ViewBuilder
    private func transferButtons(_ job: DownloadManager.Job, state: DownloadManager.State) -> some View {
        HStack(spacing: Metrics.spacing12) {
            if state.isActive {
                Button { app.downloads?.pause(job) } label: {
                    Image(systemName: "pause.circle").font(.system(size: 20))
                }
                .accessibilityLabel("Pause")
            } else {
                Button {
                    Task { await app.resumeDownload(job) }
                } label: {
                    Image(systemName: "arrow.down.circle").font(.system(size: 20))
                }
                .accessibilityLabel("Resume")
            }
            Button {
                // `cancelDownload`, not `removeDownload`: this button is
                // labelled Cancel and drawn on a progress bar, and it was
                // running a whole book's removal — releasing the publisher face
                // and the question index of a *different* edition of the same
                // book already on the device. Cancelling a download started by
                // mistake is not a decision about anything the reader has.
                app.cancelDownload(job)
            } label: {
                Image(systemName: "xmark.circle").font(.system(size: 20))
            }
            .accessibilityLabel("Cancel")
            .foregroundStyle(Palette.inkTertiary)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.tangerine)
    }

    static func statusText(_ job: DownloadManager.Job, _ state: DownloadManager.State) -> String {
        let format = job.format.displayName
        switch state {
        case .queued:
            return "\(format) · Waiting"
        case let .downloading(fraction, written, total):
            guard total > 0 else { return "\(format) · \(ByteCountText.text(written))" }
            return "\(format) · \(ByteCountText.text(written)) of \(ByteCountText.text(total)) · \(Int(fraction * 100))%"
        case let .paused(fraction):
            return "\(format) · Paused at \(Int(fraction * 100))%"
        case .finished:
            return "\(format) · Done"
        case let .failed(reason):
            return reason
        }
    }

    // MARK: - Show all, and nothing at all

    @ViewBuilder
    private var showAllLink: some View {
        if placement == .reading, let showAll, items.count > Self.readingRowLimit {
            Button("Show all \(items.count)", action: showAll)
                .buttonStyle(.plain)
                .font(Typography.caption.weight(.semibold))
                .foregroundStyle(Palette.tangerinePressed)
                // The label is short of the 44pt floor; the target is not.
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
    }

    /// The dashed box. Dashed rather than solid because there is nothing in it
    /// — a filled card with a sentence in it reads as content.
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing4) {
            Text("Nothing on this device")
                .font(Typography.callout)
                .foregroundStyle(Palette.inkSecondary)
            Text("Download a book from its own screen and it will be listed here.")
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Metrics.spacing16)
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.radiusMedium)
                .strokeBorder(
                    Palette.borderStrong,
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4]),
                ),
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    /// Hides the row now, deletes when the toast expires. Nothing is fetched to
    /// undo it — see `AppModel.removeDownload(bookUUID:format:title:)`.
    private func remove(_ item: DownloadsInventory.DownloadedItem) {
        openRow = nil
        #if os(tvOS)
        // No toast on a television: a transient overlay with a button in it
        // takes the focus off the row the viewer is on, and losing your place
        // in a shelf is worse than not being offered an undo.
        app.removeDownload(item.book, format: item.format)
        #else
        withAnimation(.snappy) {
            app.removeDownload(
                bookUUID: item.book.uuid, format: item.format, title: item.book.title)
        }
        #endif
    }

    /// Opens the book where the platform opens books. The same three routes
    /// `ResumeLink` takes, spelled imperatively because a menu item cannot be
    /// a `NavigationLink`.
    private func open(_ book: Book) {
        #if os(macOS)
        // Keyed by uuid, so a second route to a book already open brings its
        // window forward rather than opening a duplicate.
        openWindow(id: "Reader", value: book.uuid)
        #elseif os(iOS)
        app.requestBook(book.uuid, .read)
        #endif
    }

    #if os(macOS)
    private func select(_ book: Book) {
        if let selection { selection.bookID = book.uuid } else { open(book) }
    }
    #endif
}

#if os(iOS)
/// Swipe-left-to-delete for a row that is not in a `List`.
///
/// `swipeActions` needs a `List` and the Reading tab is a `ScrollView` over a
/// `LazyVStack`, so the gesture is written out: the row slides left over a red
/// Delete, snaps open at 88 points, and a swipe past 200 removes outright
/// without waiting for the button to be tapped.
///
/// The gesture only takes over once the drag is more horizontal than vertical.
/// Claiming every drag would break scrolling in the tab this row lives in,
/// which is a far worse bug than a swipe that occasionally has to be repeated.
/// That is what `HorizontalPan` is for: a SwiftUI `DragGesture` on the row
/// claimed every drag that began on it, even as a `simultaneousGesture` that
/// ignored the vertical ones, so a finger that landed on a row could not
/// scroll the screen. It went unnoticed while the rows were a few inches of the
/// Reading tab and a `List` had them on the Downloads screen; once those rows
/// are most of a `ScrollView`, it is most of the screen.
///
/// Shared with the list of books from the reader's files, whose button says
/// Remove — its book's original stays in Files — rather than Delete.
struct SwipeToRemove<Content: View>: View {
    let id: String
    @Binding var openRow: String?
    /// The revealed button's word.
    let label: String
    /// The row's own corners, which the button behind it is clipped to: a
    /// card rounder than the clip shows the button's colour at its corners.
    let cornerRadius: CGFloat
    let onRemove: () -> Void
    let onTap: () -> Void
    @ViewBuilder let content: () -> Content

    /// Spelled out: the memberwise one is private, because `drag` is.
    init(
        id: String, openRow: Binding<String?>, label: String = "Delete",
        cornerRadius: CGFloat = Metrics.radiusMedium,
        onRemove: @escaping () -> Void, onTap: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content,
    ) {
        self.id = id
        _openRow = openRow
        self.label = label
        self.cornerRadius = cornerRadius
        self.onRemove = onRemove
        self.onTap = onTap
        self.content = content
    }

    @State private var drag: CGFloat = 0

    private var isOpen: Bool { openRow == id }
    private var offset: CGFloat { min(0, (isOpen ? -SwipeDecision.revealWidth : 0) + drag) }

    var body: some View {
        ZStack(alignment: .trailing) {
            deleteButton
            content()
                .offset(x: offset)
                .gesture(
                    HorizontalPan(
                        onChanged: { translation in
                            guard SwipeDecision.isHorizontal(translation) else { return }
                            drag = translation.width
                        },
                        onEnded: { translation in
                            drag = 0
                            switch SwipeDecision.outcome(translation: translation, isOpen: isOpen) {
                            case .ignore:
                                break
                            case .commit:
                                openRow = nil
                                onRemove()
                            case .reveal:
                                withAnimation(.snappy) { openRow = id }
                            case .close:
                                withAnimation(.snappy) { if isOpen { openRow = nil } }
                            }
                        },
                        onCancelled: { drag = 0 },
                    ),
                )
                .onTapGesture {
                    // A tap on an open row puts it away rather than opening the
                    // book: the reader is looking at a Delete button, and the
                    // tap that dismisses it must not also navigate.
                    if isOpen {
                        withAnimation(.snappy) { openRow = nil }
                    } else {
                        onTap()
                    }
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .animation(.snappy, value: isOpen)
    }

    /// Grows with the swipe, so dragging past the commit distance looks like
    /// what it does.
    private var deleteButton: some View {
        Button(role: .destructive) {
            openRow = nil
            onRemove()
        } label: {
            Text(label)
                .font(Typography.callout.weight(.semibold))
                // Paper on alert, not white. `Palette.alert` is a foreground
                // colour everywhere else in this app — a deep maroon in light
                // and a pale rose in dark — so white on it is unreadable in
                // the dark theme, where it is the *light* half of the pair.
                .foregroundStyle(Palette.paper)
                .frame(width: max(SwipeDecision.revealWidth, -offset))
                .frame(maxHeight: .infinity)
                .background(Palette.alert)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }
}

/// What a swipe on a `SwipeToRemove` row means, apart from the view.
///
/// The decision is a function of the pan's whole translation, not its
/// horizontal part. `HorizontalPan` asks only whether a pan *begins* more
/// horizontal than vertical, so a finger that starts sideways and then
/// scrolls the screen down while drifting left would, judged on x alone, have
/// travelled past the commit distance and removed a download the reader was
/// scrolling past. The old `DragGesture` checked dominance at every change and
/// at the end; the same check is made here, in one place both of them ask.
enum SwipeDecision {
    /// What the end of a swipe does to the row.
    enum Outcome: Equatable {
        /// Not a swipe: the pan turned vertical. The row is left as it was.
        case ignore
        /// Short of half the button: put the row away if it was open.
        case close
        /// Past half the button: leave it open on the Delete button.
        case reveal
        /// Past the commit distance: remove without waiting for a tap.
        case commit
    }

    /// The revealed button's width, and the distance past which the swipe
    /// means it without being tapped.
    static var revealWidth: CGFloat { 88 }
    static var commitDistance: CGFloat { 200 }

    /// Whether the pan is more sideways than down. Equal is not: a diagonal
    /// is a scroll that has not made up its mind, and the scroll view wins.
    static func isHorizontal(_ translation: CGSize) -> Bool {
        abs(translation.width) > abs(translation.height)
    }

    /// The outcome of a swipe that ended with this translation on a row that
    /// was, or was not, already open on its Delete button.
    static func outcome(translation: CGSize, isOpen: Bool) -> Outcome {
        guard isHorizontal(translation) else { return .ignore }
        let travelled = -min(0, (isOpen ? -revealWidth : 0) + translation.width)
        if travelled > commitDistance { return .commit }
        if travelled > revealWidth / 2 { return .reveal }
        return .close
    }
}

/// A pan that begins only for a horizontal one, and lets a vertical one go to
/// the scroll view the row is in.
///
/// UIKit rather than `DragGesture`, because the decision has to be made
/// before the gesture begins and SwiftUI offers no hook for it: a recognizer
/// that has begun owns the touch, and `DragGesture` begins on any movement
/// past its minimum distance. This one asks `gestureRecognizerShouldBegin`
/// and says no to a pan that starts more vertical than horizontal, so the
/// scroll view's own pan is the only one there is. It still runs beside that
/// pan when it does begin — a swipe that wanders a little downhill keeps
/// swiping — as `simultaneousGesture` did.
struct HorizontalPan: UIGestureRecognizerRepresentable {
    /// The pan's travel so far, in points, left negative. Both axes, so the
    /// receiver can tell a swipe that wandered downhill from a scroll that
    /// wandered sideways; the recognizer can only say how the pan began.
    let onChanged: (CGSize) -> Void
    /// The travel when the finger lifted.
    let onEnded: (CGSize) -> Void
    /// The system took the touch away — a call, a drag begun elsewhere.
    let onCancelled: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let point = pan.translation(in: pan.view)
        let translation = CGSize(width: point.x, height: point.y)
        switch pan.state {
        case .changed: onChanged(translation)
        case .ended: onEnded(translation)
        case .cancelled, .failed: onCancelled()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer,
        ) -> Bool {
            true
        }
    }
}
#endif

// MARK: - The Mac list's rows

/// The Downloads list's rows, as AppKit reports them.
///
/// The Mac's Downloads screen — the sidebar's and Settings' — is a `List`, and
/// its rows used to be one row: the whole `DownloadsSection` drawn inside a
/// single list row, with a `.contextMenu` on each card inside it. AppKit
/// attaches a context menu to a table row, so a right-click anywhere in that
/// one tall row showed the first card's menu, and its "Remove download"
/// removed the first book (F1). Each card is its own row now, tagged with its
/// item's id, and the list's own menu and Delete ask here which item the
/// click or the selection names.
enum DownloadsRowCommands {
    /// The item a right-click, a double-click or ⌫ is about: the one row
    /// named, if it is still listed. Several, or none, is no one row.
    static func target(
        of ids: Set<String>, in items: [DownloadsInventory.DownloadedItem],
    ) -> DownloadsInventory.DownloadedItem? {
        guard ids.count == 1, let id = ids.first else { return nil }
        return items.first { $0.id == id }
    }
}

// MARK: - The undo toast

extension View {
    /// The undo toast for a removal still inside its window.
    ///
    /// Applied once per container — each iPhone tab's stack, the Mac's detail
    /// column and its Settings window — rather than by the screens that list
    /// downloads: a book's menu can remove a download from any screen, and
    /// the toast has to be wherever the reader is. Never inside scroll
    /// content, which would scroll it away from the reader it is addressed
    /// to. It says nothing itself; `AppModel.removeDownload(bookUUID:format:
    /// title:)` announces each removal once, where a toast per tab would have
    /// announced it once per tab.
    func downloadRemovalToast() -> some View {
        modifier(DownloadRemovalToast())
    }
}

private struct DownloadRemovalToast: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            #if !os(tvOS)
            if let pending = app.pendingRemoval {
                HStack(spacing: Metrics.spacing12) {
                    Text("Removed \(pending.title)")
                        .font(Typography.callout)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Undo") { app.undoPendingRemoval() }
                        .buttonStyle(.plain)
                        .font(Typography.callout.weight(.semibold))
                        .foregroundStyle(Palette.tangerinePressed)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .padding(.horizontal, Metrics.spacing16)
                .padding(.vertical, Metrics.spacing4)
                .background(Palette.surfaceRaised, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
                .padding(Metrics.screenMargin)
                // The scroll view's frame runs under the floating tab bar and
                // the mini player's band, so an overlay pinned to its bottom
                // edge is drawn behind both. This lifts it clear of whatever
                // the platform has put there.
                .safeAreaPadding(.bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                // Emphatically **not** `.isModal`. That trait tells VoiceOver
                // that nothing outside this element exists, and it was on a
                // toast that stands for six seconds and then disappears — so a
                // VoiceOver reader could not read or reach anything else on the
                // screen for the whole window, including the list the toast is
                // reporting on. A transient overlay is an addition to a screen,
                // not a replacement for one.
                //
                // `.accessibilitySortPriority` instead: the toast is announced
                // and reachable first, which is what the trait was reaching for,
                // without any of it becoming unreachable.
                .accessibilitySortPriority(1)
                .accessibilityLabel("Removed \(pending.title)")
                .accessibilityHint("Undo is available for a few seconds")
            }
            #endif
        }
        .animation(.snappy, value: app.pendingRemoval)
    }
}
