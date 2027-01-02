import IssaCore
import IssaUI
import SwiftUI

/// Everything the server knows about a book.
///
/// The brief asks for views as data-rich as the server allows, and a single
/// `GET /api/v2/books` already carries all of this — description, both cover
/// editions, creators by role, series position, collections, tags, identifiers,
/// per-user status and position. None of it costs an extra request.
public struct BookDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(NowPlayingController.self) private var nowPlaying
    @Environment(PlaybackSettings.self) private var settings
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Which editions are on disk, recomputed on appear and whenever a download
    /// finishes or is deleted anywhere in the app.
    @State private var downloaded: Set<BookContentService.Format> = []
    /// What this screen's own Listen tap reported, if anything.
    ///
    /// `app.listeningError` is one app-wide string, cleared only inside the
    /// *next* attempt — rendered directly, book A's failure showed under book
    /// B's perfectly working Listen button. Copied here when the attempt this
    /// screen started returns, it can only describe this book.
    @State private var listenError: String?
    #if os(iOS)
    @State private var showsReader = false
    /// Whether this page is the one showing, for taking a reader request made
    /// after it appeared.
    @State private var isOnScreen = false
    #endif
    /// Whether the expanded player is up, opened by tapping "Now playing" once
    /// this book's audio is already running (item 08). Reuses `NowPlayingSheet`,
    /// the same full player the mini-bar expands into.
    @State private var showsPlayer = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    #if !os(tvOS)
    @State private var ratingSheet: RatingSheet?
    @State private var isWritingReview = false
    #endif
    /// The book as it was when this screen opened. Identity only — everything
    /// drawn comes from `book` below.
    private let initialBook: Book

    /// The live book from the model.
    ///
    /// Navigating here hands over a value, and a value does not change when the
    /// library does: setting a status updated the model and left this screen
    /// showing the old one. Looking it up each time keeps the screen honest
    /// about status, rating and progress, all of which change from here.
    /// Looked up by key, not scanned for. This property is read on 52 separate
    /// lines of this file, each of which was a linear pass over the whole
    /// library — and the body they sit in re-runs on every debounced position
    /// save. `bookByUUID` is rebuilt on exactly the paths that can change what
    /// this screen shows, so the answer is as live as the scan was.
    private var book: Book {
        app.bookByUUID[initialBook.uuid] ?? initialBook
    }

    /// How much width this screen has to work with.
    ///
    /// `.full` is the phone's screen and the tvOS layout. `.inspector` is the
    /// Mac's third column, where a 130pt cover beside a text column leaves
    /// neither enough room, so the hero stacks instead.
    public enum Layout: Sendable {
        case full
        case inspector
    }

    private let layout: Layout
    @Environment(\.adaptiveSignals) private var adaptiveSignals

    /// Where the system runs its bars down a side (iPhone Duo), whose unsafe
    /// band the container's width counts; see `pinnedToContainerWidth`.
    private var barsRunDownTheSide: Bool { adaptiveSignals.bars != .top }

    public init(book: Book, layout: Layout = .full) {
        initialBook = book
        self.layout = layout
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacing32) {
                // The hero and the action row read as one block, but the row is
                // full width rather than trapped in the ~212pt column beside a
                // 130pt cover, where its labels broke mid-word.
                VStack(alignment: .leading, spacing: Metrics.spacing16) {
                    hero
                    // Full width, like the action row and for the same reason.
                    // Five stars grown to the 44pt tap floor are a rigid 236pt,
                    // and the column beside a 130pt cover on a 402pt phone is
                    // 224pt — so the hero could not fit, the scroll view
                    // centred content 28pt wider than the screen, and every
                    // margin on the screen collapsed from 16pt to 2pt. It fit
                    // on a 440pt phone, which is why this only showed up on the
                    // smaller one.
                    ratingControl
                    actionRow
                }
                if let description = book.description, !description.isEmpty {
                    // Server descriptions carry markup. Rendered as a raw
                    // string, <p> and &amp; showed up on screen verbatim.
                    Text(HTMLText.cached(description))
                        #if !os(tvOS)
                        .textSelection(.enabled)
                        #endif
                }
                #if !os(tvOS)
                review
                #endif
                if !book.distinctTags.isEmpty { tags }
                #if !os(tvOS)
                if app.hasShelves { ShelvesSection(book: book, isInspector: layout == .inspector) }
                ReadAlongSection(book: book)
                #endif
                facts
                // Editions are a fetch-a-file detail, not a reading choice, so
                // they sit one disclosure down (item 03) rather than competing
                // with Read and Listen above the fold.
                manageDownloads
                externalRatings
                relatedRails
            }
            // Before the padding: this container's frame is what the sweep
            // measures the margin against, and it has to be the content rect.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("content.bookDetail")
            .padding(Metrics.screenMargin)
            // The scroll view centres content that overflows its cross axis,
            // which turns one over-wide subview into wrong margins for the
            // whole screen. Pinning the width makes that failure visible as
            // clipping inside one row instead — but where the width comes from
            // depends on whether this view is the screen or a column beside
            // one, so the two cases ask differently. See `pinnedToContainerWidth`.
            .pinnedToContainerWidth(layout, offered: barsRunDownTheSide)
        }
        .accessibilityIdentifier("screen.bookDetail")
        .background(Palette.paper)
        // A menu on one of this page's rail covers pushes on top of this
        // page, and does not offer the way back to it.
        .bookRoutes(place: .book(initialBook.uuid))
        // Omitted in the inspector, not emptied. There the detail is a sibling
        // of the library's navigation stack rather than a screen inside it, so
        // this preference reached the split view's detail column and won the
        // window title from the shelf — clicking a cover under "Downloads"
        // retitled the window "Dracula". An empty title would have won it just
        // as surely and left the window with no name at all. The phone and the
        // reader window are unaffected: there this view *is* the screen.
        .navigationTitle(book.title, when: layout != .inspector)
        // Writing a position moves the status server-side, so the shelf shown
        // here is stale after a reading session unless it is re-read.
        .task { await app.refresh(book: book) }
        #if !os(tvOS)
        // Here, and not on the section: one that only smart shelves would fill is
        // not there until they have been asked.
        .task(id: [app.hasShelves ? 1 : 0, app.shelves.revision]) {
            if app.hasShelves { await app.shelves.findSmartShelves(holding: book) }
        }
        #endif
        #if os(iOS)
        // A widget tap, a Handoff or a link meant "carry on with this book", so
        // this screen is a waypoint rather than the destination. One-shot, so
        // reaching the same book through the library later does not reopen it.
        //
        // Taken as the page appears, and again whenever a request is made
        // while it is the page showing: a link for the book whose page is
        // already on the stack, its reader closed, keeps that page, so nothing
        // appears to take it. Only the page on screen takes it, so the other
        // tab's page for the same book does not open a reader nobody can see.
        .onAppear {
            isOnScreen = true
            if app.consumeReaderRequest(for: book) { showsReader = true }
        }
        .onDisappear { isOnScreen = false }
        .onChange(of: app.readerRequestSerial) {
            if isOnScreen, app.consumeReaderRequest(for: book) { showsReader = true }
        }
        #endif
        #if os(iOS)
        .fullScreenCover(isPresented: $showsReader) {
            if let session = app.session {
                ReaderScreen(book: book, session: session)
            }
        }
        #endif
        // The full player, reached by tapping "Now playing" while this book's
        // audio runs (item 08). Reuses `NowPlayingSheet` — the mini-bar's own
        // expansion — so there is one full player, not a second one here.
        // The Mac's player is a window, opened by `presentPlayer` below.
        #if !os(macOS)
        .sheet(isPresented: $showsPlayer) { NowPlayingSheet().macSheetSize() }
        #endif
        // Nothing to expand into once playback has stopped.
        .onChange(of: app.playback == nil) { _, stopped in
            if stopped { showsPlayer = false }
        }
        // A link for another book takes down what this page has up, so the
        // reader closes the way Back closes it and the new page is not left
        // underneath it.
        .onChange(of: app.coverCloseRequests) {
            guard app.coverCloseConcerns(book.uuid) else { return }
            #if os(iOS)
            showsReader = false
            // Not the editor: what is being written in it is not lost to a link.
            if ratingSheet == .details, !isWritingReview { ratingSheet = nil }
            #endif
            showsPlayer = false
        }
        .onChange(of: app.downloadedUUIDs, initial: true) { refreshDownloaded() }
        // `downloadedUUIDs` is keyed by book with the format discarded, so a
        // second edition arriving or leaving while the first is still on disk
        // produces an equal set and the line above stays silent. The
        // per-edition download states do move — a finish writes `.finished`,
        // a removal clears the job — so they are watched as well.
        .onChange(of: editionDownloadStates) { refreshDownloaded() }
        // And on the undo window opening or closing, for the same reason: a
        // removal of one of this book's two editions leaves `downloadedUUIDs`
        // equal, so without this the row for the edition being removed stays
        // lit as "Downloaded" for the whole six seconds.
        .onChange(of: app.pendingRemoval) { refreshDownloaded() }
        // And re-read on the way back from another screen: removing an edition
        // that was fetched in an earlier session from the downloads list moves
        // neither observed value, because its job has no state to clear.
        .onAppear { refreshDownloaded() }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder
    private var hero: some View {
        if layout == .inspector {
            VStack(alignment: .leading, spacing: Metrics.spacing16) {
                CoverImage(book: book, session: app.session)
                    .frame(maxWidth: 200)
                    .frame(maxWidth: .infinity, alignment: .leading)
                heroText
            }
        } else {
            wideHero
        }
    }

    private var wideHero: some View {
        HStack(alignment: .top, spacing: Metrics.spacing16) {
            CoverImage(book: book, session: app.session)
                .frame(width: 130)

            heroText
            Spacer(minLength: 0)
        }
    }

    private var heroText: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
                // The title and its subtitle as one block, set tighter than the
                // 8pt the rest of the column uses, so the subtitle reads as
                // part of the title rather than as the first of the facts under
                // it. Safe when there is no subtitle: a stack with one child
                // has no gap to add, so a book without one lays out exactly as
                // it did before.
                VStack(alignment: .leading, spacing: Metrics.spacing4) {
                    Text(book.title)
                        .font(Typography.title)
                        .foregroundStyle(Palette.ink)
                    // The server has sent this all along and no screen drew it.
                    // Under the title and above the author, which is where a
                    // subtitle sits on a jacket.
                    //
                    // The title's own face one step down the ramp — serif 17
                    // against the title's serif 22 — rather than the sans the
                    // byline is set in: a subtitle is part of the title, and
                    // `inkSecondary` is what makes it the quieter half rather
                    // than a second heading. That also keeps it distinct from
                    // the description further down, which is body text in the
                    // system face.
                    //
                    // No line limit. Subtitles are sentences, and the hero
                    // column beside a 130pt cover on a 402pt phone is about
                    // 212pt wide, so anything truncated here would lose most of
                    // itself; it wraps instead, as the title above it does.
                    //
                    // Nothing is done to the accessibility tree on purpose. The
                    // screen's container is `children: .contain`, so each `Text`
                    // stays its own element and VoiceOver reads title, subtitle,
                    // author in that order. Welding the subtitle onto the title
                    // as one label — the pattern used where a row is a single
                    // control — would make a sentence-long subtitle impossible
                    // to swipe past, and `navigationTitle` already announces the
                    // title on its own.
                    if let subtitle = book.displaySubtitle {
                        Text(subtitle)
                            .font(Typography.bookTitle)
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                seriesLines
                Text(book.byline)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.inkSecondary)
                if !book.narrators.isEmpty {
                    Text("Narrated by " + book.narrators.map(\.name).joined(separator: ", "))
                        .font(Typography.footnote)
                        .foregroundStyle(Palette.inkTertiary)
                }
                // Wrapping, not a fixed row: "Readaloud · 5h 4m" beside a
                // status pill overflows a phone column and breaks mid-word.
                FlowRow(spacing: Metrics.spacing8) {
                    statusControl
                    formatBadges
                }
                if let progress = book.progress, progress > 0 {
                    ProgressBar(value: progress).frame(maxWidth: 200)
                    Text("\(ReadingProgress.percent(progress))% complete")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.inkTertiary)
                }
                #if os(iOS)
                // "Listened on Apple Watch · 12 min ago", where the Watch
                // wrote this book's place last.
                WatchListenedLine(book: book)
                #endif
        }
    }

    /// Which series the book belongs to, and where in it.
    ///
    /// In the hero rather than among the Details below the description: a
    /// reader deciding whether this is the one to start with should not have
    /// to scroll past a synopsis to learn it is the third. The related rail
    /// further down shows the rest of the series; this is the sentence that
    /// says there is one.
    ///
    /// One line per membership, because a book can be in two and naming only
    /// the first is silently wrong for it. Each is its own element rather than
    /// a phrase welded onto the title, for the reason the subtitle above gives:
    /// the screen's container is `children: .contain`, so VoiceOver reads
    /// title, subtitle, series, author in that order.
    ///
    /// The count comes from the library rather than the book — the server
    /// numbers a book within a series but never says how long the series is —
    /// so a book alone in its series has no group, no count, and reads
    /// "Gothic Horror · Book 1".
    ///
    /// The count is the group's `statedCount` — said only when the books held
    /// are exactly the series' first N — rather than how many it holds, which
    /// put "Book 2 of 2" beside a "Book 3" in the same library.
    @ViewBuilder
    private var seriesLines: some View {
        let groups = app.rails.series
        let firstLinked = Self.firstLinkedSeriesID(book.series, groups: groups)
        ForEach(book.series) { membership in
            let group = groups.first { $0.name == membership.name }
            let text = SeriesText.label(for: membership, in: group)
            if group != nil {
                // A series with more than one book has a screen; a book alone
                // in its series has nowhere to go.
                pageLink(.series(membership.name)) { seriesLine(text, showsLink: true) }
                    .buttonStyle(.plain)
                    // On the first link only. A subscript query resolves to
                    // exactly one element, so a book in two grouped series used
                    // to raise "multiple matching elements" in the sweep
                    // instead of tapping.
                    .accessibilityIdentifier(membership.id == firstLinked ? "bookDetail.series" : "")
            } else {
                seriesLine(text, showsLink: false)
            }
        }
    }

    /// The membership whose line is the first *link*, which is the one the
    /// identifier goes on.
    ///
    /// Not simply the first membership: when that one is a series of one —
    /// plain text, no screen — the identifier sat on no link at all, and a
    /// book whose second series did have a screen had no element to find.
    static func firstLinkedSeriesID(
        _ memberships: [SeriesMembership], groups: [SeriesGroup],
    ) -> SeriesMembership.ID? {
        memberships.first { membership in
            groups.contains { $0.name == membership.name }
        }?.id
    }

    /// The control that opens a series or tag screen from this page.
    ///
    /// A link into the enclosing stack everywhere but the Mac's inspector,
    /// which has no stack: there it asks the window to push instead, for the
    /// reason `MacBookSelection.pushed` gives. One helper for both, building
    /// the page through `BookRouter.destination(for:)`, where the series line
    /// and the tag chips each had a copy.
    private func pageLink(_ route: BookRouter.Route, @ViewBuilder label: () -> some View) -> some View {
        PageLink(route: route, isInspector: layout == .inspector, label: label)
    }

    /// The line itself, in the hero's own secondary voice so it reads as one
    /// of the facts about the book rather than as a second heading.
    ///
    /// A chevron rather than the `arrow.up.right` the Details rows use for an
    /// identifier: that one leaves the app for a web page, this one pushes a
    /// screen inside it, and a reader should be able to tell those apart before
    /// tapping. The affordance is the mark alone, with no tint on the value.
    private func seriesLine(_ text: String, showsLink: Bool) -> some View {
        HStack(spacing: Metrics.spacing4) {
            Text(text)
                .font(Typography.callout)
                .foregroundStyle(Palette.inkSecondary)
            if showsLink {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.tangerine)
            }
        }
    }

    /// What the book screen offers, and why it is not a fixed pair of buttons.
    ///
    /// `FlowRow` rather than an `HStack`: it proposes an unspecified width to
    /// each child, so a capsule renders at its natural size and wraps to the
    /// next line when there is no room — which is what has to happen at an
    /// accessibility text size, where a fixed row would simply clip.
    private var actionRow: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            FlowRow(spacing: Metrics.spacing12) {
                primaryControl
                    .accessibilityIdentifier("action.read")
                listenButton
            }
            // On an aligned book Read opens the read-along edition, so the
            // reader gets synced narration without choosing a separate file
            // (item 03). Said here so "Read" never has to be guessed at — but
            // only when the read-along is actually ALIGNED, and only when it is
            // what Read opens: see `BookPrimaryAction.includesNarration(of:)`.
            if primaryAction?.includesNarration(of: book) == true {
                Label {
                    Text("Narration included — tap any line to hear it")
                } icon: {
                    Image(systemName: "waveform")
                }
                .font(Typography.caption)
                .foregroundStyle(Palette.inkSecondary)
            }
            // A failed Listen tap used to be completely silent. The outcome
            // is rendered from this screen's own copy, not `app.listeningError`
            // itself, which is app-wide and would resurface one book's failure
            // under every other book's button.
            if let error = listenError {
                Text(error).font(Typography.caption).foregroundStyle(Palette.alert)
            }
        }
    }

    /// The primary control: always Read / Resume (item 02, Option A).
    ///
    /// It no longer follows the download state — a book that is not on disk
    /// still leads with Read, and the file is fetched inside the reader on open
    /// (`ReaderScreen`'s own `downloadingView`, real bytes + Cancel). Explicit
    /// prefetching lives in Manage downloads below.
    ///
    /// With the edition Read opens on this device, as the reader decides it:
    /// an ebook here is opened ahead of a read-along the server would send,
    /// and the caption under the button must not promise that read-along's
    /// narration. From `downloaded`, which is taken through the same
    /// `isDownloaded` the reader's rule is.
    private var primaryAction: BookPrimaryAction? {
        BookPrimaryAction.reading(book: book, opening: AppModel.readingFormat(for: book, onDevice: downloaded))
    }

    /// Which editions are on disk.
    ///
    /// Held rather than asked per render: `isDownloaded` is a `fileExists` and
    /// is not observable, so a delete performed on the downloads screen would
    /// otherwise never reach an already-open book screen — and asking inside
    /// the body meant a syscall per edition per frame.
    /// Through `app`, not `BookContentService`: an edition inside its undo
    /// window is still on disk and this screen went on offering Read and Listen
    /// on it for the whole six seconds, then failed when the file went.
    private func refreshDownloaded() {
        guard app.session != nil else { downloaded = []; return }
        downloaded = Set(BookContentService.Format.allCases.filter {
            app.isDownloaded(book, format: $0)
        })
    }

    /// The download states for this book's editions, one slot per format.
    ///
    /// Observed because `app.downloadedUUIDs` cannot carry a second edition of
    /// the same book — see the `onChange` in `body`.
    private var editionDownloadStates: [DownloadManager.State?] {
        BookContentService.Format.allCases.map {
            app.transferState(for: .init(bookUUID: book.uuid, format: $0))
        }
    }

    /// Shows the full player: a window on the Mac, a sheet everywhere else.
    private func presentPlayer() {
        #if os(macOS)
        openWindow(id: "NowPlaying")
        #else
        showsPlayer = true
        #endif
    }

    @ViewBuilder
    private var primaryControl: some View {
        // Always opens the reader now (item 02): the control's only intent is
        // `.openReader`, and the reader downloads on open when the file is
        // absent. There is no download branch here any more — Manage downloads
        // owns explicit fetching.
        if let action = primaryAction, let session = app.session {
            #if os(iOS)
            // Presented, not pushed. Inside the tab's NavigationStack the
            // reader inherits the tab bar and its accessory slot, whose
            // glass capsule draws over the page's own footer — and the
            // navigation stack's edge-swipe pops the book shut mid-page.
            // Outside it, the page owns the whole screen.
            Button {
                showsReader = true
            } label: {
                PrimaryCapsule(action: action)
            }
            .buttonStyle(.plain)
            #elseif os(macOS)
            // Into the book's own window, which is how every other route into
            // a book on this Mac works. Pushed inline, this screen would put a
            // reader inside the inspector column — 320pt wide, beside the grid
            // it was opened from.
            Button {
                openWindow(id: "Reader", value: book.uuid)
            } label: {
                PrimaryCapsule(action: action)
            }
            .buttonStyle(.plain)
            #else
            NavigationLink {
                ReaderScreen(book: book, session: session)
            } label: {
                PrimaryCapsule(action: action)
            }
            .buttonStyle(.plain)
            #endif
        }
    }

    /// Plays the audiobook without opening the reader — or, once it is playing,
    /// opens the player (item 08).
    ///
    /// Offered for readaloud books too: wanting to hear a book while driving or
    /// walking is not the same as wanting the text on screen, and it is the
    /// only mode CarPlay can offer at all.
    @ViewBuilder
    private var listenButton: some View {
        // Readaloud counts: the doc comment above has always claimed it did,
        // but the gate only ever looked at `audiobook`, so a readaloud-only
        // book got no Listen button at all.
        if book.servableFormats.contains(.audiobook) || book.servableFormats.contains(.readaloud) {
            // Whichever kind is playing. Reading it off the audiobook alone
            // offered "Listen" for a book already narrating in the reader.
            let isPlaying = app.playbackBook?.uuid == book.uuid
            Button {
                if isPlaying {
                    // Already this book's audio — expand the player rather than
                    // calling `startListening` again, which is at best a silent
                    // resume and, when it is the reader's narration that is
                    // running, a swap to the audiobook that cuts the current
                    // audio. This just surfaces what is already playing.
                    presentPlayer()
                } else {
                    Task {
                        await app.startListening(to: book, nowPlaying: nowPlaying, settings: settings)
                        listenError = app.listeningError
                        // Starting playback from a screen with no transport of
                        // its own should show the transport.
                        if listenError == nil { presentPlayer() }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isPlaying ? "waveform" : "headphones")
                        .font(.system(size: 14, weight: .semibold))
                    // "Now playing ▸" reads as a route into the player, not a
                    // status the reader cannot act on.
                    Text(isPlaying ? "Now playing" : "Listen")
                    if isPlaying {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                }
                .font(Typography.headline)
                .padding(.horizontal, Metrics.spacing16)
                .padding(.vertical, Metrics.spacing8)
                .background(Palette.surface, in: Capsule())
                .overlay(Capsule().stroke(Palette.borderStrong, lineWidth: 1))
                .foregroundStyle(Palette.ink)
            }
            .buttonStyle(.plain)
            // The label alone reads "Now playing"; the action is to open the
            // player, so say so.
            .accessibilityLabel(isPlaying ? "Now playing. Open the player" : "Listen")
        }
    }

    /// The primary control's face. One definition, used by both the
    /// `NavigationLink` that opens the reader and the `Button` that does
    /// everything else.
    private struct PrimaryCapsule: View {
        let action: BookPrimaryAction
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            HStack(spacing: Metrics.spacing8) {
                if let fraction = action.fraction, action.isDeterminate {
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.35), lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(.white, style: .init(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 16, height: 16)
                } else if !action.isDeterminate {
                    ProgressView().controlSize(.mini).tint(.white)
                }
                // At an accessibility size "Download · 312 MB" is wider than the
                // screen. Dropping the suffix is honest; shrinking the type of a
                // primary action is not.
                Text(action.title(compact: dynamicTypeSize.isAccessibilitySize))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(Typography.headline)
            .padding(.horizontal, Metrics.spacing24)
            .padding(.vertical, Metrics.spacing8)
            .background(Palette.tangerine, in: Capsule())
            .foregroundStyle(.white)
            .accessibilityLabel(action.accessibilityLabel)
        }
    }

    /// This user's own rating, tappable. Tapping the current score clears it,
    /// which is the only way to un-rate something without a separate control.
    ///
    /// Unrated, the row wore only five outline stars beside a muted average —
    /// indistinguishable from a static score readout — so it gets a faint
    /// "Rate" chip (item 06) that marks it as an input. A set rating fills in
    /// tangerine, a colour the muted average text never uses, so the reader's
    /// own stars and the community number never read as the same thing.
    ///
    /// Five 44pt star targets are 236pt on their own, which is the whole text
    /// column beside the cover on a phone, so a single row squeezed the "Rate"
    /// chip to nothing: an empty capsule the height of four wrapped lines. The
    /// row is tried first and the chip drops above the stars when it does not
    /// fit; the stars never shrink, and the chip never wraps.
    private var ratingControl: some View {
        let rating = app.ratings[book.uuid], mine = rating?.rating
        return HStack(spacing: Metrics.spacing8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Metrics.spacing8) {
                    rateCue(mine)
                    stars(rating)
                    average(mine)
                }
                VStack(alignment: .leading, spacing: Metrics.spacing4) {
                    HStack(spacing: Metrics.spacing8) {
                        rateCue(mine)
                        average(mine)
                    }
                    stars(rating)
                }
            }
            Spacer(minLength: 0)
            #if !os(tvOS)
            if app.canChangeThings {
                Button { ratingSheet = .editor } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Palette.tangerineText.color)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(rating?.words == nil ? "Write a review" : "Edit your review")
                .accessibilityIdentifier("bookDetail.editRating")
            }
            #endif
        }
        // The score goes in the container LABEL, not its value/hint: a
        // `.contain` element is a container VoiceOver steps into rather than a
        // focusable leaf, so a value or hint set on it is never spoken — only
        // the label is, as focus enters the row. Folding the state into the
        // label makes "Your rating, 3 stars" (or "not rated, rate from one to
        // five stars") audible on entry, while the individual star buttons stay
        // separately focusable so the rating can still be changed.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.ratingLabel(mine))
        #if !os(tvOS)
        .sheet(item: $ratingSheet) { sheet in
            switch sheet {
            case .editor: RatingEditor(book: book, rating: rating)
            case .details: RatingDetails(book: book, isEditing: $isWritingReview)
            }
        }
        #endif
    }

    #if !os(tvOS)
    private enum RatingSheet: Identifiable {
        case editor, details
        var id: Self { self }
    }

    /// What the reader wrote, and the scores they gave: nothing when they did
    /// neither, whose stars are in the row above.
    @ViewBuilder
    private var review: some View {
        if let rating = app.ratings[book.uuid], rating.words != nil || !rating.scores.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                SectionHeading(title: rating.words == nil ? "Your scores" : "Your review") {
                    if app.canChangeThings { HeadingButton(title: "Edit") { ratingSheet = .editor } }
                }
                ReviewCard(rating: rating, categories: app.scoreCategories(for: rating)) { ratingSheet = .details }
            }
        }
    }
    #endif

    /// What VoiceOver says on entering the rating row.
    ///
    /// The figure is the one drawn beside the stars, "4.5", on the scale of five
    /// whatever `Double` the server sent.
    static func ratingLabel(_ mine: Double?) -> String {
        guard let mine else { return "Your rating, not rated. Rate this book from one to five stars." }
        let stars = StarRating.clamped(mine) ?? 0
        return "Your rating, \(PersonalRating.text(stars)) star\(stars == 1 ? "" : "s")"
    }

    /// Not a control of its own — the stars are — just the cue that makes the
    /// outline stars read as "tap to rate" rather than an average already
    /// earned. Hidden from VoiceOver, which reads the star buttons and the
    /// row's own hint instead.
    ///
    /// Rated, it is the number: an average of scores is 4.2, which the stars can
    /// only hint at.
    @ViewBuilder
    private func rateCue(_ mine: Double?) -> some View {
        if let mine {
            Text(PersonalRating.text(mine))
                .font(Typography.headline)
                .monospacedDigit()
                .foregroundStyle(Palette.tangerineText.color)
                .fixedSize()
                .accessibilityHidden(true)
        } else if app.canChangeThings {
            Text("Rate")
                .font(Typography.caption.weight(.semibold))
                .foregroundStyle(Palette.inkTertiary)
                .padding(.horizontal, Metrics.spacing8)
                .padding(.vertical, 3)
                .overlay(Capsule().strokeBorder(Palette.borderStrong, lineWidth: 1))
                .fixedSize()
                .accessibilityHidden(true)
        }
    }

    /// The community's number, muted and named, so it never reads as the
    /// reader's own tangerine stars.
    @ViewBuilder
    private func average(_ mine: Double?) -> some View {
        if let serverAverage = book.rating, mine == nil {
            Text(String(format: "%.1f average", serverAverage))
                .font(Typography.caption)
                .foregroundStyle(Palette.inkTertiary)
                .fixedSize()
        }
    }

    private func stars(_ rating: PersonalRating?) -> some View {
        let mine = rating?.rating
        // With category scores a second tap takes the rating back to their
        // average, as Storyteller's own page does.
        let tap: (Int) -> Void = { star in
            var draft = RatingDraft(rating)
            draft.tapStar(star)
            let value = draft.value
            Task { await app.setPersonalRating(value, for: book) }
        }
        return StarRow(
            rating: mine, clearing: rating?.scores.isEmpty == false ? "" : "Removes your rating.",
            tap: app.canChangeThings ? tap : nil)
    }

    /// The shelf this book sits on, changeable in place.
    ///
    /// Every word a reader sees or hears here is `displayName`, the server's
    /// label: a 3.x admin who renamed "Read" to "Finished" sees "Finished" in
    /// the web app, and the same book saying "Read" here would look like a
    /// different shelf. On the phone the pill's glyph stays on `name`; see
    /// `symbol(for:)`. The Mac's pop-up has no glyph and shows the label alone.
    private var statusControl: some View {
        #if os(macOS)
        // A pop-up button, not the pill. A Mac `Menu` draws its own bezel and
        // indicator around its label, so the pill's capsule and chevrons came
        // out as a second control inside the first. A book has one status, so
        // this is a one-of choice, and a pop-up is the Mac's control for that:
        // its title is the current status and its menu checks it.
        //
        // The first row is there only while the selection matches no status,
        // because a pop-up whose selection matches none of its items shows a
        // blank title. Storyteller 3 lets a book have no status, and a status
        // the list has not loaded yet is the same case. Tagged with
        // `book.status?.uuid` — the value `statusSelection` reads, nil when
        // the book has no status — so it matches in both. Choosing it does
        // nothing (see `statusSelection`), and there is deliberately no item
        // that clears a status: the phone has none either.
        // The title is the spoken label. `.labelsHidden()` keeps it off the
        // screen but not out of VoiceOver, and a separate `accessibilityLabel`
        // is appended to it rather than replacing it: the pop-up read out as
        // "Reading status, Change reading status".
        Picker(book.status == nil ? "Set reading status" : "Change reading status",
               selection: statusSelection) {
            if !app.statuses.contains(where: { $0.uuid == book.status?.uuid }) {
                Text(book.status?.displayName ?? "Set status").tag(book.status?.uuid)
            }
            ForEach(app.statuses) { status in
                Text(status.displayName).tag(Optional(status.uuid))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        // On the control rather than inside a label: `FlowRow` measures what
        // it is given, and a pop-up left flexible would take the whole row.
        .fixedSize()
        .disabled(app.statuses.isEmpty)
        .accessibilityValue(book.status?.displayName ?? "None")
        #else
        Menu {
            ForEach(app.statuses) { status in
                Button {
                    Task { await app.setStatus(status, for: book) }
                } label: {
                    if status.uuid == book.status?.uuid {
                        Label(status.displayName, systemImage: "checkmark")
                    } else {
                        Text(status.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: Metrics.spacing4) {
                Image(systemName: Self.symbol(for: book.status?.name))
                    .font(.system(size: 11))
                Text(book.status?.displayName ?? "Set status")
                    .font(Typography.caption)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8))
            }
            .fixedSize()
            .padding(.horizontal, Metrics.spacing8)
            .padding(.vertical, 4)
            .background(Palette.surfaceRaised, in: Capsule())
            .foregroundStyle(Palette.inkSecondary)
        }
        .disabled(app.statuses.isEmpty)
        // The pill's own text is a bare shelf name; VoiceOver needs the verb.
        // The current shelf is the value, so it is not repeated in the label.
        .accessibilityLabel(book.status == nil ? "Set reading status" : "Change reading status")
        .accessibilityValue(book.status?.displayName ?? "None")
        #endif
    }

    #if os(macOS)
    /// The Mac pop-up's selection: the uuid of the book's status.
    ///
    /// Setting it files the book through the same call the phone's menu
    /// makes. A uuid that names no loaded status — the placeholder row — is
    /// ignored rather than written, so choosing "Set status" changes nothing.
    private var statusSelection: Binding<String?> {
        Binding(
            get: { book.status?.uuid },
            set: { uuid in
                guard let status = app.statuses.first(where: { $0.uuid == uuid }) else { return }
                Task { await app.setStatus(status, for: book) }
            },
        )
    }
    #endif

    /// Takes the status's `name`, never its label. 3.x keeps the built-in
    /// names fixed and puts any rewording in the label, so the name is what
    /// still says which built-in a status is — "Finished" is still `Read`.
    static func symbol(for status: String?) -> String {
        switch status {
        case Status.readingName: "book"
        case Status.readName: "checkmark.circle"
        default: "bookmark"
        }
    }

    /// Reads from `servableFormats`, so a badge cannot promise a "Readaloud ·
    /// 5h 4m" two inches above an Editions row saying "Missing on server".
    @ViewBuilder
    private var formatBadges: some View {
        let formats = book.servableFormats
        if formats.contains(.readaloud) {
            // "Read-along", never the server's "Readaloud" (item 03) — from
            // `Format.displayName`, which is the one place that says so.
            badge(BookContentService.Format.readaloud.displayName,
                  duration: book.readaloud?.duration)
        } else if formats.contains(.audiobook) {
            badge(BookContentService.Format.audiobook.displayName,
                  duration: book.audiobook?.duration)
        }
        if formats.contains(.ebook) {
            badge(BookContentService.Format.ebook.displayName, pages: book.ebook?.pageCount)
        }
    }

    private func badge(_ title: String, duration: Double? = nil, pages: Int? = nil) -> some View {
        var text = title
        if let duration { text += " · " + DurationText.text(duration) }
        if let pages { text += " · \(pages) pages" }
        return Text(text)
            .font(Typography.caption)
            .fixedSize()
            .padding(.horizontal, Metrics.spacing8)
            .padding(.vertical, 3)
            .background(Palette.surfaceRaised, in: Capsule())
            .foregroundStyle(Palette.inkSecondary)
    }

    /// The book's tags, each once, the ones shared with another book leading
    /// to that tag's page.
    ///
    /// A tag on this book alone stays a plain label: its page would hold this
    /// book and nothing else. A linked chip is the same quiet capsule with the
    /// series line's tangerine chevron after the name — the mark that already
    /// means "goes somewhere in the app" two inches up — so it reads as
    /// tappable without shouting.
    ///
    /// On a touch screen every chip sits in a 44-point frame with no gap
    /// between rows, so the rows pitch at the tap floor and the capsules keep
    /// their size; the Mac's inspector is clicked, not tapped, and keeps the
    /// capsules 8 points apart.
    private var tags: some View {
        let tags = book.distinctTags
        let byTag = app.booksByTag
        let firstLinked = Self.firstLinkedTagID(tags, booksByTag: byTag)
        return VStack(alignment: .leading, spacing: Self.tagRowSpacing) {
            Text("Tags").overlineStyle()
            FlowRow(spacing: Metrics.spacing8, lineSpacing: Self.tagRowSpacing) {
                ForEach(tags) { tag in
                    if Self.isLinked(tag.name, booksByTag: byTag) {
                        tagLink(to: tag.name)
                            .accessibilityIdentifier(tag.id == firstLinked ? "bookDetail.tag" : "")
                    } else {
                        TagChip(name: tag.name, isLinked: false, isPressed: false)
                    }
                }
            }
        }
    }

    #if os(macOS)
    private static let tagRowSpacing: CGFloat = Metrics.spacing8
    #else
    private static let tagRowSpacing: CGFloat = 0
    #endif

    /// Whether a tag is shared widely enough to have a page: the floor the
    /// Browse screen's tag rails use. Never on a television, which has no tag
    /// page to go to.
    static func isLinked(_ name: String, booksByTag: [String: [Book]]) -> Bool {
        #if os(tvOS)
        false
        #else
        (booksByTag[name]?.count ?? 0) >= LibraryRails.minimumBooksPerTag
        #endif
    }

    /// The first linked chip, which carries the identifier — the trick the
    /// series line plays, for the same reason: a query for it must find one
    /// element.
    static func firstLinkedTagID(_ tags: [Tag], booksByTag: [String: [Book]]) -> Tag.ID? {
        tags.first { isLinked($0.name, booksByTag: booksByTag) }?.id
    }

    /// Opens a tag's page: pushed on the phone, and on the Mac asked of the
    /// window, as the series line is.
    @ViewBuilder
    private func tagLink(to name: String) -> some View {
        pageLink(.tag(name)) { Text(name) }
            .buttonStyle(TagChipStyle(name: name))
        .accessibilityLabel(name)
        .accessibilityHint("Shows all books with this tag.")
    }

    /// Editions and their download state, one disclosure down (items 02 & 03).
    ///
    /// Under Option A a book downloads when you open it, so this is no longer a
    /// prerequisite to reading — it is where you *keep* an edition for offline
    /// use, and where the per-edition ⋯ menu (save, pause, resume, remove)
    /// lives. Collapsed by default so raw edition rows never compete with Read
    /// and Listen above the fold.
    private var manageDownloads: some View {
        // tvOS has no `DisclosureGroup` and no route to this screen anyway, so
        // it shows the same content expanded under a plain heading; iOS and the
        // Mac collapse it so raw edition rows never compete above the fold.
        #if os(tvOS)
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            Text("Manage downloads").overlineStyle()
            manageDownloadsContent
        }
        #else
        DisclosureGroup {
            manageDownloadsContent
                .padding(.top, Metrics.spacing8)
        } label: {
            Text("Manage downloads").overlineStyle()
        }
        .tint(Palette.inkSecondary)
        #endif
    }

    private var manageDownloadsContent: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            Text("Books download automatically when you open them. Save an edition here to keep it for offline reading.")
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
            editionsCard
        }
    }

    /// The edition rows. Storyteller keeps up to three editions of a book;
    /// showing which exist answers "can I listen to this" without opening it.
    private var editionsCard: some View {
        VStack(spacing: 1) {
            if book.availableFormats.isEmpty {
                // Was a header over a blank rounded rectangle.
                editionNote("This book has no editions on the server yet.")
            } else if book.servableFormats.isEmpty {
                editionNote("Every edition is missing on the server.")
            }
            if let ebook = book.ebook {
                editionRow(BookContentService.Format.ebook.displayName, format: .ebook,
                           detail: ebook.isEpub2 == true ? "EPUB 2" : "EPUB 3",
                           size: ebook.fileSize, missing: ebook.missing == true)
            }
            if let audiobook = book.audiobook {
                editionRow(BookContentService.Format.audiobook.displayName, format: .audiobook,
                           detail: DurationText.text(audiobook.duration ?? 0),
                           size: audiobook.fileSize, missing: audiobook.missing == true)
            }
            if let readaloud = book.readaloud {
                editionRow(
                    BookContentService.Format.readaloud.displayName, format: .readaloud,
                    detail: book.hasFinishedReadalong
                        ? DurationText.text(readaloud.duration ?? 0)
                        : (readaloud.status ?? "processing").capitalized,
                    size: readaloud.fileSize, missing: readaloud.missing == true,
                )
            }
            #if os(iOS)
            // "Keep on Apple Watch", for a book with a read-along, on an
            // iPhone whose Watch has Issa Reader on it. Nothing otherwise.
            WatchKeepRow(book: book)
            #endif
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
    }

    private func editionRow(
        _ title: String, format: BookContentService.Format,
        detail: String, size: Int?, missing: Bool,
    ) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing4) {
            editionLine(title, format: format, detail: detail, size: size, missing: missing)
            // Why "Save for offline" did nothing. The Wi-Fi-only rule refuses
            // before any transfer exists, so the status beside the edition
            // never moved and the tap looked ignored.
            if !missing, let refusal = Self.refusal(for: book, format: format, in: app.downloadRefusals) {
                Text(refusal)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.alert)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Metrics.spacing12)
    }

    /// What the app said when this edition's download was refused, if it was.
    static func refusal(
        for book: Book, format: BookContentService.Format,
        in refusals: [DownloadManager.Job: String],
    ) -> String? {
        refusals[DownloadManager.Job(bookUUID: book.uuid, format: format)]
    }

    private func editionLine(
        _ title: String, format: BookContentService.Format,
        detail: String, size: Int?, missing: Bool,
    ) -> some View {
        HStack(spacing: Metrics.spacing8) {
            Text(title).font(Typography.callout).foregroundStyle(Palette.ink)
            Spacer()
            if missing {
                // The server tracks files that vanished from disk; saying so
                // beats a download that fails for no visible reason.
                Text("Missing on server")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.alert)
            } else {
                Text(detail).font(Typography.caption).foregroundStyle(Palette.inkSecondary)
                if let size {
                    Text(ByteCountText.text(Int64(size))).font(Typography.caption).foregroundStyle(Palette.inkQuaternary)
                }
                // State, not a control. The 17pt glyph that used to sit here
                // was the only way to fetch a book and had a tap target under
                // 44pt — which is what testers were describing.
                Text(DownloadStatusText.short(
                    app.transferState(for: .init(bookUUID: book.uuid, format: format)),
                    isDownloaded: downloaded.contains(format)))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.inkTertiary)
                editionMenu(for: format)
            }
        }
    }

    private func editionNote(_ text: String) -> some View {
        Text(text)
            .font(Typography.footnote)
            .foregroundStyle(Palette.inkSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Metrics.spacing12)
    }

    /// Per-edition control, behind a visible affordance.
    ///
    /// A context menu alone would have been the only route anywhere in the app
    /// to fetch the audiobook edition for offline listening — the downloads
    /// screen only lists and removes — and the primary always acts on the
    /// reading edition. An invisible gesture is not an answer to a complaint
    /// that the control was impossible to find.
    @ViewBuilder
    private func editionMenu(for format: BookContentService.Format) -> some View {
        #if !os(tvOS)
        let job = DownloadManager.Job(bookUUID: book.uuid, format: format)
        let state = app.transferState(for: job)
        let onDisk = downloaded.contains(format)

        Menu {
            if let state, state.isActive {
                Button("Pause download", systemImage: "pause.circle") { app.downloads?.pause(job) }
            } else if case .paused = state {
                Button("Resume download", systemImage: "play.circle") {
                    Task { await app.resumeDownload(job) }
                }
            } else if !onDisk {
                // "Save for offline", not "Download": under Option A opening the
                // book already fetches it, so this button is specifically about
                // keeping the edition on the device (item 02).
                Button("Save for offline", systemImage: "arrow.down.circle") {
                    Task { await app.download(book, format: format) }
                }
            }
            if state?.isFailure == true {
                Button("Try again", systemImage: "arrow.clockwise") {
                    Task { await app.download(book, format: format) }
                }
            }
            if onDisk {
                Button("Remove download", systemImage: "trash", role: .destructive) {
                    app.removeDownload(book, format: format)
                    // The model refreshes a set keyed by book UUID, which does
                    // not change while the other edition is still on disk — so
                    // re-read locally rather than waiting on an observer that
                    // cannot fire.
                    refreshDownloaded()
                }
            }
        } label: {
            #if os(macOS)
            // The bare glyph. The Mac's pull-down draws its own bezel and
            // indicator around the label and is clicked, not tapped, so the
            // 44pt touch frame and the tint below only built a second button
            // inside the first. The tooltip names the edition the icon doesn't.
            Image(systemName: "ellipsis.circle")
            #else
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17))
                .foregroundStyle(Palette.tangerine)
                // The row's own padding sits outside the control, so without
                // this the tap target was the glyph's 17pt bounds.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            #endif
        }
        #if os(macOS)
        .controlSize(.small)
        .help("\(format.displayName) options")
        #endif
        .accessibilityLabel("\(format.displayName) options")
        #endif
    }

    /// The year a book was published, read in UTC.
    ///
    /// Formatted in the device's own zone, a reader west of Greenwich saw
    /// "Published 1993" here over "1994" in the More by page's caption. Both
    /// now ask `PublishedYearText`, so the two cannot drift apart again.
    nonisolated static func publishedYear(_ date: Date) -> String {
        PublishedYearText.text(date)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            Text("Details").overlineStyle()
            VStack(spacing: 1) {
                if let published = book.publicationDate?.value {
                    factRow("Published", Self.publishedYear(published))
                }
                if let language = book.language { factRow("Language", language.uppercased()) }
                if !book.collections.isEmpty {
                    factRow("Collections", book.collections.map(\.name).joined(separator: ", "))
                }
                if let alignedWith = book.alignedWith { factRow("Aligned with", alignedWith) }
                ForEach(namedIdentifiers) { identifier in
                    if let url = identifier.url, url.isWebLink {
                        // The server configures the URL template per identifier
                        // type, so a link only appears where it actually leads
                        // somewhere — and only somewhere on the web.
                        Link(destination: url) {
                            factRow(identifier.label, identifier.value ?? "", showsLink: true)
                        }
                        .buttonStyle(.plain)
                    } else {
                        factRow(identifier.label, identifier.value ?? "")
                    }
                }
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
        }
    }

    /// Identifiers the server holds (ISBN, ASIN, Audible), ready for display.
    private var namedIdentifiers: [Identifier] {
        book.identifiers.filter { !($0.value ?? "").isEmpty }
    }

    /// Ratings gathered from elsewhere, shown in the source's own terms.
    ///
    /// A source states its own scale, so nothing is rescaled to five stars: a
    /// reader who knows Hardcover expects Hardcover's number.
    @ViewBuilder
    private var externalRatings: some View {
        let ratings = book.externalData ?? []
        if !ratings.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text("ELSEWHERE").font(Typography.overline).foregroundStyle(Palette.inkTertiary)
                HStack(spacing: Metrics.spacing8) {
                    ForEach(ratings) { rating in
                        let chip = HStack(spacing: 5) {
                            Image(systemName: rating.sourceRatingIcon == "star" ? "star.fill" : "circle.fill")
                                .font(.system(size: 10))
                            Text(rating.sourceName ?? "Rating").font(Typography.caption)
                            Text(rating.ratingText).font(Typography.caption.weight(.semibold))
                        }
                        .padding(.horizontal, Metrics.spacing12)
                        .padding(.vertical, 6)
                        .foregroundStyle(Color(hex: rating.sourceColor) ?? Palette.inkSecondary)
                        .background(
                            Capsule().fill((Color(hex: rating.sourceColor) ?? Palette.moss).opacity(0.12)),
                        )

                        if let source = rating.sourceUrl, let url = URL(string: source),
                           url.isWebLink {
                            Link(destination: url) { chip }.buttonStyle(.plain)
                        } else {
                            chip
                        }
                    }
                    Spacer()
                }
            }
        }
    }

    private func factRow(_ label: String, _ value: String, showsLink: Bool = false) -> some View {
        HStack(alignment: .top) {
            Text(label).font(Typography.footnote).foregroundStyle(Palette.inkTertiary)
            Spacer(minLength: Metrics.spacing16)
            Text(value)
                .font(Typography.footnote)
                .foregroundStyle(showsLink ? Palette.tangerine : Palette.ink)
                .multilineTextAlignment(.trailing)
            if showsLink {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9))
                    .foregroundStyle(Palette.tangerine)
            }
        }
        .padding(Metrics.spacing12)
    }

    /// The design's Explore rails, all derived from the one catalogue fetch.
    private var relatedRails: some View {
        // The memoised groupings, not `app.derivation`, whose `byAuthor` and
        // `byNarrator` each group the entire library on every access — twice
        // per evaluation of this view.
        let byAuthor = app.booksByAuthor
        let byNarrator = app.booksByNarrator
        return VStack(alignment: .leading, spacing: Metrics.spacing24) {
            // `primarySeries`, like the badge, the caption, the sort and the
            // hero. On `series.first` an omnibus filed first under an unnumbered
            // publisher's shelf showed a "2" on its cover, "Gothic Horror · Book
            // 2" beneath it, a hero linking Gothic Horror — and then a rail of
            // the publisher's shelf, or no rail at all when that shelf held one
            // book.
            if let series = book.primarySeries,
               let siblings = app.rails.series.first(where: { $0.name == series.name })?
                   .books.filter({ $0.uuid != book.uuid }),
               !siblings.isEmpty {
                // Named, so these covers carry their number in this series.
                rail("The \(series.name)", books: siblings, series: series.name)
            }
            if let author = book.authors.first,
               let others = byAuthor[author.name]?.filter({ $0.uuid != book.uuid }),
               !others.isEmpty {
                rail("More by \(author.name)", books: others)
            }
            if let narrator = book.narrators.first,
               let others = byNarrator[narrator.name]?.filter({ $0.uuid != book.uuid }),
               !others.isEmpty {
                rail("Narrated by \(narrator.name)", books: others)
            }
        }
    }

    private func rail(_ title: String, books: [Book], series: String? = nil) -> some View {
        BookRail(title: title, books: books, series: series)
    }
}

/// A link from a book's page to another page.
///
/// In the Mac's inspector, which has no stack, it asks the window to push.
struct PageLink<Label: View>: View {
    let route: BookRouter.Route
    let isInspector: Bool
    let label: Label
    #if os(macOS)
    /// Present only inside the Mac's library window, where the inspector
    /// lives; nil in a reader window and everywhere else.
    @Environment(MacBookSelection.self) private var selection: MacBookSelection?
    #endif

    init(route: BookRouter.Route, isInspector: Bool, @ViewBuilder label: () -> Label) {
        self.route = route
        self.isInspector = isInspector
        self.label = label()
    }

    var body: some View {
        #if os(macOS)
        if isInspector, let selection {
            Button { selection.pushed = route } label: { label }
        } else {
            NavigationLink { BookRouter.destination(for: route) } label: { label }
        }
        #else
        NavigationLink { BookRouter.destination(for: route) } label: { label }
        #endif
    }
}

/// A tag on a book's page: the quiet capsule, and for a tag with a page of its
/// own, the chevron after the name.
struct TagChip: View {
    let name: String
    let isLinked: Bool
    let isPressed: Bool
    /// The shelf it stands for, whose mark goes before the name.
    var shelf: Shelf?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: Metrics.spacing4) {
            #if !os(tvOS)
            if let shelf { ShelfMark(shelf: shelf, size: 16).padding(.leading, -Metrics.spacing4) }
            #endif
            Text(name)
                .font(Typography.caption)
                .foregroundStyle(Palette.inkSecondary)
                // A name longer than the row wraps at the largest sizes rather
                // than losing its end; otherwise one line, as a chip is.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
            if isLinked {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(Palette.tangerine)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Metrics.spacing8)
        .padding(.vertical, 4)
        .background(isPressed ? Palette.borderStrong.opacity(0.4) : Palette.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
        #if !os(macOS)
        // The tap floor, around the capsule rather than inside it, and the
        // whole of it the target.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        #endif
    }
}

/// A linked chip's look, pressed included: the capsule's fill goes to the
/// strong border at 40% under the finger.
private struct TagChipStyle: ButtonStyle {
    let name: String

    func makeBody(configuration: Configuration) -> some View {
        TagChip(name: name, isLinked: true, isPressed: configuration.isPressed)
    }
}

/// Wraps its children onto as many lines as needed. Used for tag chips, where
/// a fixed grid would leave ragged gaps between short and long names.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    /// Between rows, when it differs from the gap between items: the tag chips
    /// carry their own 44-point frames on a touch screen, so their rows sit
    /// flush.
    var lineSpacing: CGFloat?

    private var rowGap: CGFloat { lineSpacing ?? spacing }

    /// A child at its ideal size, or at the row's width when that is wider:
    /// one long tag name wraps inside its chip rather than running off the
    /// edge of the screen.
    private func size(of subview: LayoutSubview, within width: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        guard width.isFinite, ideal.width > width else { return ideal }
        return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = size(of: subview, within: width)
            if x + size.width > width, x > 0 {
                x = 0
                y += lineHeight + rowGap
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: width == .infinity ? x : width, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = size(of: subview, within: bounds.width)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += lineHeight + rowGap
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

private extension View {
    /// `navigationTitle` where a view is sometimes a screen and sometimes a
    /// column beside one. Applied or not at all, because the modifier has no
    /// "no title" value: an empty string is a title, and it wins the same
    /// argument.
    @ViewBuilder
    func navigationTitle(_ title: String, when condition: Bool) -> some View {
        if condition { navigationTitle(title) } else { self }
    }

    /// Fill the width, asking the right thing for the width.
    ///
    /// A screen asks its container, because that is the only honest source
    /// when the screen *is* the container's content. A column beside one must
    /// not: `containerRelativeFrame` walks past an `HStack` — which is not a
    /// container — to the `NavigationSplitView`'s detail column, and on the
    /// Mac that is the whole window minus the sidebar. Measured on macOS 27 at
    /// a 1114pt window, the detail laid out 894pt wide inside its 320pt frame
    /// and drew 287pt over the grid on one side and off the window on the
    /// other. The column takes the width it is offered instead.
    ///
    /// The screen's branch is not `maxWidth: .infinity` and must not become
    /// it: a flexible frame takes its child's size as a lower bound, so one
    /// rigid over-wide subview would move the whole screen again, which is the
    /// phone bug this pin was added to stop.
    ///
    /// - Parameter offered: take the width the scroll view offers instead.
    ///   On iPhone Duo's outer display the container's length counts the
    ///   unsafe band down the side where the system runs its bars, and the
    ///   page laid out that much wider than the space beside it, centred over
    ///   it, with its leading edge off the screen. There the flexible frame's
    ///   risk is the lesser one: its narrowest content column, 350 points, is
    ///   wider than the 343 a 375-point phone gives the same page. False, and
    ///   so 1.5.2's container frame, everywhere else.
    @ViewBuilder
    func pinnedToContainerWidth(_ layout: BookDetailView.Layout, offered: Bool = false) -> some View {
        switch layout {
        case .full:
            if offered {
                frame(maxWidth: .infinity, alignment: .leading)
            } else {
                containerRelativeFrame(.horizontal)
            }
        case .inspector: frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
