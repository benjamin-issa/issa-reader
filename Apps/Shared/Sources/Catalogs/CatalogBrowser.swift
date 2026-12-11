#if !os(tvOS)
import IssaCore
import IssaUI
import Observation
import SwiftUI

/// One page of a catalog as a list is built from it: the first page, then
/// each next one as the reader nears the end.
@Observable
@MainActor
final class CatalogFeedModel {
    enum Phase: Equatable {
        case loading
        case loaded
        case failed(OPDSError)
        /// The catalog wants a username and password it has not been given,
        /// or no longer takes the ones it was.
        case needsSignIn
    }

    private(set) var phase: Phase = .loading
    /// The feed's own title, once it has said it.
    private(set) var title = ""
    private(set) var entries: [OPDSEntry] = []
    private(set) var search: OPDSSearchLink?
    private(set) var isLoadingMore = false
    /// The next page did not arrive; the foot of the list offers it again.
    private(set) var moreFailed = false

    @ObservationIgnored private let catalogs: CatalogLibrary
    @ObservationIgnored private let catalogID: String
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var next: URL?
    @ObservationIgnored private var visited: Set<URL> = []
    @ObservationIgnored private var hasLoaded = false
    /// Bumped by every reload: a next page asked for before it belongs to a
    /// list that is no longer on screen.
    @ObservationIgnored private var generation = 0

    init(catalogs: CatalogLibrary, catalogID: String, url: URL) {
        self.catalogs = catalogs
        self.catalogID = catalogID
        self.url = url
    }

    var hasMore: Bool { next != nil }

    /// The first page, the first time the screen appears.
    func load() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        await reload()
    }

    /// The first page again: pull to refresh, Try Again, and a fresh sign-in.
    /// What is on screen stays until the new page has arrived.
    func reload() async {
        generation += 1
        // The catalog as it is now, not as it was when the screen opened: a
        // sign-in entered a moment ago is on this one.
        guard let catalog = catalogs.catalog(catalogID) else {
            phase = .failed(.notACatalog)
            return
        }
        let before = phase
        // Not over a page already shown, even an empty one: its scroll view
        // owns the pull to refresh, and the spinner taking its place would
        // cancel the refresh it is waiting on.
        if entries.isEmpty, phase != .loaded { phase = .loading }
        do throws(OPDSError) {
            let feed = try await catalogs.feed(at: url, in: catalog)
            title = feed.title
            search = feed.search
            entries = CatalogPaging.appending(feed.entries, to: [])
            visited = [url]
            next = CatalogPaging.next(feed.next, visited: visited)
            moreFailed = false
            phase = .loaded
        } catch {
            switch error {
            case .cancelled:
                // The screen went, or the refresh did: what it showed is
                // shown again, and a page that never arrived is asked for
                // again when the screen comes back.
                phase = before
                if visited.isEmpty { hasLoaded = false }
            case .signInRequired: phase = .needsSignIn
            default: phase = .failed(error)
            }
        }
    }

    /// A row has come on screen: near enough the end, the next page is fetched.
    func appeared(_ entry: OPDSEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }),
              CatalogPaging.shouldLoadMore(
                  appearing: index, count: entries.count, hasNext: hasMore, isLoading: isLoadingMore),
              !moreFailed
        else { return }
        Task { await loadMore() }
    }

    func loadMore() async {
        guard let page = next, !isLoadingMore, let catalog = catalogs.catalog(catalogID) else { return }
        isLoadingMore = true
        moreFailed = false
        defer { isLoadingMore = false }
        let started = generation
        do throws(OPDSError) {
            let feed = try await catalogs.feed(at: page, in: catalog)
            // Refreshed while this page was on its way: it follows a list
            // that is gone, and the refresh has queued its own next page.
            guard generation == started else { return }
            visited.insert(page)
            let before = entries.count
            entries = CatalogPaging.appending(feed.entries, to: entries)
            // A page that adds nothing the list does not already have ends
            // it: a catalog that never runs out of pages of the same books
            // would otherwise be read for as long as the screen is open.
            next = entries.count > before ? CatalogPaging.next(feed.next, visited: visited) : nil
        } catch {
            if error != .cancelled, generation == started { moreFailed = true }
        }
    }
}

/// A catalog, browsed: folders that lead further in, books that download.
///
/// Not drawn in 1.11.0's design, so built from what it does draw: the list's
/// own cards and covers, the ring from the reader's read-along download.
struct CatalogBrowserScreen: View {
    /// Somewhere a row or a search leads.
    struct Destination: Hashable {
        let url: URL
        let title: String
        var isSearch = false
    }

    let catalogID: String
    let url: URL
    /// What to call the page until its feed has said: the catalog's name, the
    /// folder's, or the words searched for.
    let fallbackTitle: String
    /// Reached by a search, whose empty page found nothing rather than
    /// holding nothing.
    var isSearch = false

    @Environment(LocalLibrary.self) private var library
    @State private var model: CatalogFeedModel?
    @State private var destination: Destination?
    @State private var detail: OPDSEntry?
    @State private var query = ""
    @State private var searchFailed = false

    private var catalog: OPDSCatalog? { library.catalogs.catalog(catalogID) }

    var body: some View {
        content
            .background(Palette.paper.ignoresSafeArea())
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(when: model?.search != nil, text: $query)
            .onSubmit(of: .search) { search() }
            .navigationDestination(item: $destination) { place in
                CatalogBrowserScreen(
                    catalogID: catalogID, url: place.url, fallbackTitle: place.title, isSearch: place.isSearch)
            }
            .sheet(item: $detail) { entry in
                if let catalog { CatalogEntryDetail(entry: entry, catalog: catalog) }
            }
            .alert("This catalog couldn't be searched", isPresented: $searchFailed) {
                Button("OK", role: .cancel) {}
            }
            .task {
                if model == nil {
                    model = CatalogFeedModel(catalogs: library.catalogs, catalogID: catalogID, url: url)
                }
                await model?.load()
            }
            .accessibilityIdentifier("screen.catalogBrowser")
    }

    private var title: String {
        if let feed = model?.title, !feed.isEmpty { return feed }
        return fallbackTitle
    }

    @ViewBuilder
    private var content: some View {
        if let model, let catalog {
            switch model.phase {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded:
                list(model, catalog)
            case let .failed(error):
                failure(error, model)
            case .needsSignIn:
                ScrollView {
                    CatalogSignInAgain(catalog: catalog) { await model.reload() }
                        .frame(maxWidth: 460)
                        .padding(Metrics.spacing32)
                        .frame(maxWidth: .infinity)
                }
            }
        } else if model != nil {
            // The catalog was removed while this page was open.
            failure(.notACatalog, nil)
        } else {
            Color.clear
        }
    }

    private func list(_ model: CatalogFeedModel, _ catalog: OPDSCatalog) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.spacing8) {
                if model.entries.isEmpty {
                    Text(CatalogCopy.empty(searched: isSearch))
                        .font(BoardType.detail)
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Metrics.spacing48)
                }
                ForEach(Array(CatalogPaging.sections(model.entries).enumerated()), id: \.offset) { _, section in
                    if let heading = section.title {
                        Text(heading)
                            .boardLabel()
                            .padding(.top, Metrics.spacing12)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(section.entries) { entry in
                        row(entry, catalog)
                            .onAppear { model.appeared(entry) }
                    }
                }
                foot(model)
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, Metrics.screenMargin)
            .padding(.vertical, Metrics.spacing16)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .refreshable { await model.reload() }
    }

    @ViewBuilder
    private func row(_ entry: OPDSEntry, _ catalog: OPDSCatalog) -> some View {
        switch entry.content {
        case let .navigation(target):
            Button {
                destination = Destination(url: target, title: entry.title)
            } label: {
                CatalogFolderRow(entry: entry, catalog: catalog)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("catalog.folder")
        case .publication:
            CatalogBookRow(entry: entry, catalog: catalog) { detail = entry }
        }
    }

    /// The end of the list: the next page arriving, or a way to ask for it
    /// again when it did not.
    @ViewBuilder
    private func foot(_ model: CatalogFeedModel) -> some View {
        if model.moreFailed {
            Button("Couldn't load more. \(CatalogCopy.tryAgain)") {
                Task { await model.loadMore() }
            }
            .buttonStyle(.plain)
            .font(BoardType.link)
            .foregroundStyle(Palette.tangerineText.color)
            .frame(maxWidth: .infinity, minHeight: 44)
        } else if model.hasMore {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 44)
                // A page shorter than the screen brings no row on to ask.
                .onAppear { Task { await model.loadMore() } }
        }
    }

    private func failure(_ error: OPDSError, _ model: CatalogFeedModel?) -> some View {
        let words = CatalogCopy.browseFailure(error)
        return VStack(spacing: Metrics.spacing12) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 34))
                .foregroundStyle(Palette.inkCaption.color)
                .accessibilityHidden(true)
            Text(words.title)
                .font(BoardType.emphasis)
                .foregroundStyle(Palette.ink)
            Text(words.detail)
                .boardCaption(Palette.inkSecondary)
                .multilineTextAlignment(.center)
            if let model {
                Button(CatalogCopy.tryAgain) {
                    Task { await model.reload() }
                }
                .buttonStyle(.plain)
                .font(BoardType.link)
                .foregroundStyle(Palette.tangerineText.color)
                .frame(minHeight: 44)
                .accessibilityIdentifier("catalog.tryAgain")
            }
        }
        .multilineTextAlignment(.center)
        .padding(Metrics.spacing32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("catalog.failure")
    }

    private func search() {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let link = model?.search, let catalog else { return }
        Task {
            do throws(OPDSError) {
                let url = try await library.catalogs.searchURL(for: link, query: words, in: catalog)
                destination = Destination(url: url, title: words, isSearch: true)
            } catch {
                searchFailed = true
            }
        }
    }
}

private extension View {
    /// A search field, for a catalog that says how it is searched and no
    /// other: an empty field over a catalog that cannot answer it is worse
    /// than none.
    @ViewBuilder
    func searchable(when offered: Bool, text: Binding<String>) -> some View {
        if offered {
            searchable(text: text, prompt: "Search this catalog")
            #if os(iOS)
                .textInputAutocapitalization(.never)
            #endif
        } else {
            self
        }
    }
}

/// A folder: a tile, its name, a line about it when the catalog gave one.
///
/// The tile is the folder's own picture where it has one. Some catalogs list
/// their books as places to go, each leading to a page of its own, and the
/// picture is then the book's cover.
struct CatalogFolderRow: View {
    let entry: OPDSEntry
    let catalog: OPDSCatalog

    var body: some View {
        HStack(spacing: Metrics.spacing12) {
            if entry.listImage != nil {
                CatalogCover(entry: entry, catalog: catalog, pixels: 120)
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
            } else {
                BoardIconTile(symbol: "folder", size: 36, radius: 10)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(BoardType.row)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                if let summary = entry.summary {
                    Text(summary)
                        .font(BoardType.caption)
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: Metrics.spacing8)
            Image(systemName: "chevron.right")
                .font(BoardType.caption.weight(.semibold))
                .foregroundStyle(Palette.inkCaption.color)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, Metrics.spacing12)
        .padding(.vertical, Metrics.spacing8)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .boardCard(radius: 14)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A book: its cover, title and author, and at the trailing edge whatever can
/// be done about it.
struct CatalogBookRow: View {
    let entry: OPDSEntry
    let catalog: OPDSCatalog
    let onOpen: () -> Void

    @Environment(LocalLibrary.self) private var library

    var body: some View {
        let control = library.catalogs.control(for: entry, in: catalog)
        HStack(spacing: Metrics.spacing12) {
            // The row but for its control is one thing to tap, for the
            // book's own page; the control is another, for the download.
            Button(action: onOpen) {
                HStack(spacing: Metrics.spacing12) {
                    SpineCover { CatalogCover(entry: entry, catalog: catalog) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(BoardType.row)
                            .foregroundStyle(Palette.ink)
                            .lineLimit(2)
                        if !entry.authors.isEmpty {
                            Text(entry.byline)
                                .font(BoardType.caption)
                                .foregroundStyle(Palette.inkSecondary)
                                .lineLimit(1)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .opacity(control == .notSupported ? 0.55 : 1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("catalog.book")

            CatalogEntryControlView(control: control, entry: entry, catalog: catalog, style: .row)
        }
        .padding(.horizontal, Metrics.spacing12)
        .padding(.vertical, Metrics.spacing8)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
        .boardCard(radius: 14)
    }
}

/// A catalog entry's cover: fetched through the catalog's own client, so its
/// sign-in goes with the request only when the picture is on the catalog's
/// own origin; a tinted block with the title's initial until it arrives, and
/// for good when there is none.
struct CatalogCover: View {
    let entry: OPDSEntry
    let catalog: OPDSCatalog
    /// The longest side decoded, in pixels.
    var pixels: CGFloat = 200
    /// The full cover rather than the thumbnail, for the book's own page.
    var prefersFull = false

    @Environment(LocalLibrary.self) private var library
    @State private var image: Image?

    private var url: URL? { prefersFull ? (entry.cover ?? entry.thumbnail) : entry.listImage }

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    placeholder
                }
            }
            .clipped()
            .task(id: url) {
                guard let url else { return }
                let fetched = await library.catalogs.cover(at: url, in: catalog, maxPixel: pixels)
                if !Task.isCancelled { image = fetched }
            }
    }

    private var placeholder: some View {
        let tints: [Color] = [
            Palette.tangerine, Palette.moss, Palette.slate,
            Color(hex: 0xC46A6A), Color(hex: 0x8A6AA8), Palette.borderStrong,
        ]
        let index = entry.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 4096 } % tints.count
        return ZStack {
            tints[index].opacity(0.28)
            Text(String(entry.title.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                .font(Typography.serif(34, weight: .medium))
                .foregroundStyle(Palette.ink.opacity(0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.2)
                .padding(2)
        }
    }
}

/// What can be done about a catalog's book, as a control: download it, watch
/// it arrive and stop it, or read that it is here, or cannot be.
struct CatalogEntryControlView: View {
    enum Style {
        /// At the trailing edge of a row: a glyph, a ring, a few words.
        case row
        /// On the book's own page: a full-width button.
        case page
    }

    let control: CatalogEntryControl
    let entry: OPDSEntry
    let catalog: OPDSCatalog
    let style: Style

    @Environment(LocalLibrary.self) private var library

    var body: some View {
        switch style {
        case .row: row
        case .page: page
        }
    }

    private func download() { library.catalogs.download(entry, from: catalog) }
    private func cancel() { library.catalogs.cancelDownload(of: entry, in: catalog) }

    // MARK: - In a row

    @ViewBuilder
    private var row: some View {
        switch control {
        case .notSupported:
            status(CatalogCopy.notSupported)
                .accessibilityIdentifier("catalog.notSupported")
        case .download:
            Button(action: download) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 24))
                    .foregroundStyle(Palette.tangerineText.color)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Download \(entry.title)")
            .accessibilityIdentifier("catalog.download")
        case let .downloading(fraction):
            Button(action: cancel) {
                DownloadRing(fraction: fraction)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel download of \(entry.title)")
            .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "Starting")
            .accessibilityIdentifier("catalog.cancelDownload")
        case .adding:
            ProgressView()
                .controlSize(.small)
                .frame(width: 44, height: 44)
                .accessibilityLabel(CatalogCopy.adding)
        case .onDevice:
            status(CatalogCopy.onThisDevice)
                .accessibilityIdentifier("catalog.onDevice")
        case let .failed(reason):
            Button {
                cancel()
                download()
            } label: {
                VStack(alignment: .trailing, spacing: 2) {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.system(size: 22))
                        .foregroundStyle(Palette.tangerineText.color)
                    Text(reason)
                        .font(BoardType.caption)
                        .foregroundStyle(Palette.alert)
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(reason). Try downloading \(entry.title) again")
            .accessibilityIdentifier("catalog.retryDownload")
        }
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(BoardType.caption)
            .foregroundStyle(Palette.inkSecondary)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 96, alignment: .trailing)
    }

    // MARK: - On the book's page

    @ViewBuilder
    private var page: some View {
        switch control {
        case .notSupported:
            VStack(spacing: Metrics.spacing8) {
                Text(CatalogCopy.notSupported)
                    .font(BoardType.emphasis)
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .boardCard(radius: 12)
                Text("This catalog doesn't offer this book as an EPUB to download, which is the one kind Issa Reader opens.")
                    .boardCaption()
                    .multilineTextAlignment(.center)
            }
        case let .download(size):
            Button(action: download) {
                Text(size.map { "Download · \(ByteCountText.text($0))" } ?? "Download")
            }
            .buttonStyle(BoardFilledButtonStyle())
            .accessibilityIdentifier("catalogEntry.download")
        case let .downloading(fraction):
            Button(action: cancel) {
                HStack(spacing: Metrics.spacing12) {
                    DownloadRing(fraction: fraction).frame(width: 28, height: 28)
                    Text(fraction.map { "Cancel Download · \(Int($0 * 100))%" } ?? "Cancel Download")
                        .monospacedDigit()
                }
            }
            .buttonStyle(BoardOutlinedButtonStyle())
            .accessibilityIdentifier("catalogEntry.cancel")
        case .adding:
            HStack(spacing: Metrics.spacing8) {
                ProgressView().controlSize(.small)
                Text(CatalogCopy.adding).font(BoardType.emphasis).foregroundStyle(Palette.inkSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        case .onDevice:
            Label(CatalogCopy.onThisDevice, systemImage: "checkmark.circle.fill")
                .font(BoardType.emphasis)
                .foregroundStyle(Palette.foundMark.color)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Palette.foundBadge.color, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("catalogEntry.onDevice")
        case let .failed(reason):
            VStack(spacing: Metrics.spacing8) {
                Button {
                    cancel()
                    download()
                } label: {
                    Text(CatalogCopy.tryAgain)
                }
                .buttonStyle(BoardFilledButtonStyle())
                Text(reason).boardCaption(Palette.alert)
            }
        }
    }
}

/// A download's ring: the reader's read-along one, at a row's size.
///
/// A 2.5-point line: the track in ink at 14%, the progress in tangerine with
/// round caps, from twelve o'clock clockwise, round a square that says the
/// ring stops it. Before the catalog has said how much is coming, the
/// system's spinner stands in.
struct DownloadRing: View {
    let fraction: Double?

    var body: some View {
        ZStack {
            if let fraction {
                Circle().stroke(Palette.ink.opacity(0.14), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: max(0.02, min(fraction, 1)))
                    .stroke(Palette.tangerine, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: fraction)
            } else {
                ProgressView().controlSize(.small)
            }
            RoundedRectangle(cornerRadius: 2)
                .fill(Palette.ink.opacity(fraction == nil ? 0 : 0.7))
                .frame(width: 9, height: 9)
        }
        .padding(6.5)
        .accessibilityHidden(true)
    }
}

/// A catalog's book on its own: the cover, what it is, the one thing to do
/// about it, and the catalog's description.
struct CatalogEntryDetail: View {
    let entry: OPDSEntry
    let catalog: OPDSCatalog

    @Environment(LocalLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.spacing24) {
                    HStack(alignment: .top, spacing: Metrics.spacing16) {
                        SpineCover(width: 96, height: 136) {
                            CatalogCover(entry: entry, catalog: catalog, pixels: 420, prefersFull: true)
                        }
                        VStack(alignment: .leading, spacing: Metrics.spacing4) {
                            Text(entry.title)
                                .font(BoardType.emphasis)
                                .foregroundStyle(Palette.ink)
                            if !entry.authors.isEmpty {
                                Text(entry.byline)
                                    .font(BoardType.detail)
                                    .foregroundStyle(Palette.inkSecondary)
                            }
                            Text(catalog.name).boardCaption()
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }

                    CatalogEntryControlView(
                        control: library.catalogs.control(for: entry, in: catalog),
                        entry: entry, catalog: catalog, style: .page)

                    if let summary = entry.summary {
                        Text(summary)
                            .font(BoardType.detail)
                            .foregroundStyle(Palette.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(Metrics.spacing24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.paper.ignoresSafeArea())
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationBackground(Palette.paper)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
        .accessibilityIdentifier("screen.catalogEntry")
    }
}

/// The sign-in a catalog's page asks for in place, when its saved one is
/// missing or has stopped working.
///
/// The same promise as when the catalog was added: nothing is sent until the
/// button is pressed, and over plain HTTP the button is the red-edged one
/// that names the address.
struct CatalogSignInAgain: View {
    let catalog: OPDSCatalog
    /// Called once the new sign-in has been accepted and kept.
    let onSignedIn: () async -> Void

    @Environment(LocalLibrary.self) private var library
    @State private var username = ""
    @State private var password = ""
    @State private var isBusy = false
    @State private var problem: String?

    /// A username is enough: some catalogs take one with no password.
    private var canSubmit: Bool { !username.isEmpty && !isBusy }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing24) {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text(CatalogCopy.signInAgainTitle)
                    .font(BoardType.emphasis)
                    .foregroundStyle(Palette.ink)
                Text(CatalogCopy.signInAgainDetail)
                    .font(BoardType.detail)
                    .foregroundStyle(Palette.inkSecondary)
                Text(catalog.displayAddress).boardCaption()
                if catalog.isCleartext {
                    Text(CatalogCopy.notEncrypted).boardCaption(Palette.alert)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text(CatalogCopy.usernameLabel).boardLabel()
                TextField(CatalogCopy.usernameLabel, text: $username)
                    .labelsHidden()
                    .accessibilityIdentifier("field.catalogUsername")
                    .boardField()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    #endif
            }
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text(CatalogCopy.passwordLabel).boardLabel()
                SecureField(CatalogCopy.passwordLabel, text: $password)
                    .labelsHidden()
                    .accessibilityIdentifier("field.catalogPassword")
                    .boardField()
                    #if os(iOS)
                    .textContentType(.password)
                    #endif
            }

            if let problem {
                Text(problem).boardCaption(Palette.alert)
            }

            VStack(spacing: Metrics.spacing8 + 2) {
                if catalog.isCleartext, let origin = catalog.origin {
                    Button(CatalogCopy.signInOver(origin.address), action: submit)
                        .buttonStyle(BoardOutlinedButtonStyle(tone: .warning))
                        .disabled(!canSubmit)
                    Text(CatalogCopy.plainTextWarning)
                        .boardCaption()
                        .multilineTextAlignment(.center)
                } else {
                    Button(CatalogCopy.signIn, action: submit)
                        .buttonStyle(BoardFilledButtonStyle())
                        .disabled(!canSubmit)
                }
            }
        }
        .onAppear { if username.isEmpty { username = catalog.username ?? "" } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("catalog.signInAgain")
    }

    private func submit() {
        guard canSubmit else { return }
        isBusy = true
        problem = nil
        Task {
            defer { isBusy = false }
            do throws(OPDSError) {
                try await library.catalogs.signInAgain(to: catalog, username: username, password: password)
            } catch {
                problem = CatalogCopy.failure(error)
                return
            }
            await onSignedIn()
        }
    }
}
#endif
