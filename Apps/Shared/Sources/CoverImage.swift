import IssaCore
import IssaUI
import SwiftUI

/// Loads and caches book covers.
///
/// Covers need the bearer token, so `AsyncImage` cannot fetch them. Images are
/// downsampled with ImageIO on a background task before they ever become a
/// `CGImage`, which is what keeps a grid of hundreds of covers scrolling
/// smoothly — decoding full-size JPEGs on the main thread is the usual cause of
/// jank in a library grid.
@MainActor
@Observable
public final class CoverCache {
    public static let shared = CoverCache()

    /// Decoded bitmaps for instant reuse — bounded, in LRU order.
    ///
    /// Each entry is a fully materialised bitmap, roughly 1 MB at the 600px
    /// default, and the cache — not the view — owns it, so an unbounded
    /// dictionary pinned every cover a long scroll ever decoded. NSCache
    /// cannot hold a SwiftUI `Image` without boxing it in a class, so the
    /// bound and the eviction order are kept by hand.
    private var memory: [String: Image] = [:]
    /// `memory`'s keys, least recently used first.
    private var recency: [String] = []
    /// A few screenfuls of grid plus the player — roughly 80 MB of decoded
    /// covers at worst, well clear of an older phone's jetsam limit.
    private let memoryCap = 80
    private var inFlight: [String: Task<Image?, Never>] = [:]
    private let diskDirectory: URL
    private let memoryPressure: DispatchSourceMemoryPressure

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskDirectory = caches.appending(path: "Covers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)

        // Under memory pressure the decoded bitmaps go first: the JPEGs stay
        // on disk, so covers come back for the cost of a decode, not a fetch.
        memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        memoryPressure.setEventHandler { [weak self] in
            // Synchronous rather than a Task: the handler already runs on the
            // main queue, and a release scheduled for later is a release the
            // jetsam may not wait for.
            MainActor.assumeIsolated { self?.releaseDecodedCovers() }
        }
        memoryPressure.activate()
    }

    /// Drops the decoded bitmaps but leaves the disk files.
    private func releaseDecodedCovers() {
        memory.removeAll()
        recency.removeAll()
    }

    private func markUsed(_ key: String) {
        if let index = recency.firstIndex(of: key) { recency.remove(at: index) }
        recency.append(key)
    }

    private func store(_ image: Image, at key: String) {
        memory[key] = image
        markUsed(key)
        while memory.count > memoryCap, let oldest = recency.first {
            recency.removeFirst()
            memory[oldest] = nil
        }
    }

    /// The cover the widget should draw, and which shape it turned out to be.
    ///
    /// The widget cannot reach the app's Caches directory, and a cover fetched
    /// inside the extension would spend its 30 MB budget on a network decode.
    /// So the app fetches it and returns the bytes rather than writing them,
    /// so the publisher decides where they go and can record which shape
    /// actually landed — a square request 404s for a book with no audiobook
    /// edition, and the widget crops by a third if it frames square art at the
    /// portrait aspect. The service's own portrait-to-square fallback is
    /// turned off for the same reason: it answered a portrait request with
    /// square bytes, which were then labelled portrait and cached as such.
    public func widgetCover(
        for book: Book, session: Session,
        preferring shape: LibraryService.CoverShape,
    ) async -> (data: Data, isSquare: Bool)? {
        let fileURL = diskDirectory.appending(path: Self.widgetFileName(for: book, shape: shape))
        if let cached = await Task.detached(priority: .utility, operation: {
            try? Data(contentsOf: fileURL)
        }).value {
            return (cached, shape == .square)
        }

        let service = LibraryService(client: session.client)
        // Try what the book wants, then the other one. A square request 404s
        // for a book with no audiobook edition, and portrait can be missing
        // too — either way the previous book's art must not be left in place.
        // A book that names any art is answered for the other shape from the
        // book itself, without a request. The publisher hands over the book it
        // was given when the reading or listening began, which may predate the
        // refresh; the service decides from that book alone, so one that names
        // nothing yet is asked for by uuid.
        for candidate in [shape, shape == .square ? .portrait : .square] {
            guard let data = try? await service.coverData(
                for: book, shape: candidate, pixelWidth: Self.widgetPixels, fallback: false)
            else { continue }
            let url = diskDirectory.appending(path: Self.widgetFileName(for: book, shape: candidate))
            await Task.detached(priority: .utility) {
                try? data.write(to: url, options: .atomic)
            }.value
            return (data, candidate == .square)
        }
        return nil
    }

    /// The width the widget's cover is asked for. Named once because the
    /// request and the file name must agree on it.
    private nonisolated static let widgetPixels = 320

    /// The file `widgetCover` keeps one shape of a book's art in.
    ///
    /// Its own name, never `imageKey`'s. The widget asks for 320px and the app
    /// asks for 600px through the same directory, so sharing a key let
    /// whichever landed first serve the other — an upscaled 320px cover in the
    /// library grid for the life of the cache. A content key carries the size
    /// for the same reason; the older name carries `-widget-`.
    ///
    /// Versioned like `imageKey` (and for the same reason): an unversioned
    /// filename let a cached file shadow the versioned request, so a replaced
    /// cover never reached the widget. `updatedAt` or the content hash in the
    /// name means a new cover lands under a new file.
    ///
    /// No portrait-to-square fallback in the key, because `widgetCover` turns
    /// the service's off: a name that promised portrait art must hold it.
    nonisolated static func widgetFileName(
        for book: Book, shape: LibraryService.CoverShape,
    ) -> String {
        let key = contentKey(for: book, shape: shape, pixels: widgetPixels, fallback: false)
            ?? "\(book.uuid)-widget-v\(version(of: book))-\(shape == .square ? "square" : "portrait")"
        return key + ".jpg"
    }

    /// The key `image(for:session:shape:maxPixel:)` files a cover under, in
    /// memory and on disk — and so what `CoverImage` reloads on, which is how
    /// a refresh that brings a book's cover reference fetches the cover it
    /// names instead of keeping whatever the old key found.
    ///
    /// A content key where the book says which image the fetch will bring
    /// back (see `contentKey`). Otherwise the uuid and `updatedAt`: the
    /// network request is versioned precisely so a replaced cover is
    /// re-fetched, but the disk file and this session's memory entry shadow
    /// that request, so an unversioned key meant a cover, once cached, was
    /// never asked for again for the life of the install.
    nonisolated static func imageKey(
        for book: Book, shape: LibraryService.CoverShape, maxPixel: CGFloat = 600,
    ) -> String {
        contentKey(for: book, shape: shape, pixels: Int(maxPixel), fallback: true)
            ?? "\(book.uuid)-v\(version(of: book))" + (shape == .square ? "-square" : "")
    }

    /// The name of the image a fetch for this shape will bring back, when the
    /// book says which one that is: the content hash `/api/v2/images` serves
    /// it under, and the size asked for.
    ///
    /// Chosen by `Book.coverReference(for:fallback:)`, the function
    /// `LibraryService.coverData(for:shape:…)` fetches by, and never by an
    /// order written out here. A key naming one image while the fetch brings
    /// back another would file the wrong art under a name that looks right
    /// for as long as the cache lasts.
    ///
    /// Keyed by content rather than by book, so a portrait that falls back
    /// and the square asked for outright share one file, and a replaced cover
    /// arrives under a new hash with nothing to invalidate.
    ///
    /// nil on 2.x, and for a row cached by 1.2.0 until the refresh that brings
    /// its reference. A cover first fetched under the older key is fetched
    /// once more under this one after that refresh, and the older file stays
    /// in `Caches/Covers` until sign-out clears the directory — nothing else
    /// evicts from it, and the Downloads screen counts it in the total.
    nonisolated static func contentKey(
        for book: Book, shape: LibraryService.CoverShape, pixels: Int, fallback: Bool,
    ) -> String? {
        book.coverReference(for: shape, fallback: fallback).map { "sha-\($0.sha256)-\(pixels)" }
    }

    /// `updatedAt` in epoch milliseconds, the same number the uuid route is
    /// versioned by.
    private nonisolated static func version(of book: Book) -> String {
        book.updatedAt.map { String(Int($0.value.timeIntervalSince1970 * 1000)) } ?? "0"
    }

    /// Drops everything, for sign-out.
    public func clear() {
        memory.removeAll()
        recency.removeAll()
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    public func image(
        for book: Book, session: Session,
        shape: LibraryService.CoverShape = .portrait,
        maxPixel: CGFloat = 600,
    ) async -> Image? {
        // Versioned by content or by updatedAt; see `imageKey`.
        let key = Self.imageKey(for: book, shape: shape, maxPixel: maxPixel)
        if let hit = memory[key] {
            markUsed(key)
            return hit
        }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<Image?, Never> { [diskDirectory] in
            let fileURL = diskDirectory.appending(path: "\(key).jpg")

            // Disk I/O off the main actor: a cold grid otherwise reads dozens of
            // files on the thread that is trying to scroll.
            var data = await Task.detached(priority: .utility) {
                try? Data(contentsOf: fileURL)
            }.value

            if data == nil {
                // Ask the server for the size actually drawn, by the route the
                // book wants: by content hash where it names one, else by uuid,
                // versioned on updatedAt so a replaced cover appears instead of
                // the old one. Decided from the book alone, so the book the
                // mini player and the player hold from before a refresh, which
                // no refresh replaces, still gets its art by uuid.
                data = try? await LibraryService(client: session.client).coverData(
                    for: book,
                    shape: shape,
                    pixelWidth: Int(maxPixel),
                )
                if let data {
                    let payload = data
                    await Task.detached(priority: .utility) {
                        try? payload.write(to: fileURL, options: .atomic)
                    }.value
                }
            }
            guard let data else { return nil }
            guard let image = await Self.downsample(data, maxPixel: maxPixel) else { return nil }
            return image
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result { store(result, at: key) }
        return result
    }

    /// The cover of a book from the reader's own files: the `cover.jpg` cut
    /// from it at import, decoded to the size drawn. From memory or the disk
    /// only — never a request — and nil for a book that had no cover, which
    /// draws the letter tile.
    public func localImage(
        for book: Book, maxPixel: CGFloat = 600, root: URL? = nil,
    ) async -> Image? {
        guard book.localCopy?.hasCover == true else { return nil }
        let key = "local-\(book.uuid)-\(Int(maxPixel))"
        if let hit = memory[key] {
            markUsed(key)
            return hit
        }
        let file = LocalBookFiles(bookUUID: book.uuid, root: root).cover
        let data = await Task.detached(priority: .utility) { try? Data(contentsOf: file) }.value
        guard let data, let image = await Self.downsample(data, maxPixel: maxPixel) else { return nil }
        store(image, at: key)
        return image
    }

    /// Decodes straight to the size we will draw, so a 2000px cover never
    /// occupies memory at full resolution.
    private nonisolated static func downsample(_ data: Data, maxPixel: CGFloat) async -> Image? {
        await Task.detached(priority: .utility) {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as CFDictionary
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            return Image(decorative: cgImage, scale: 1)
        }.value
    }
}

/// A book cover with the design's placeholder treatment when art is missing:
/// a tinted block carrying the author's initial, never an empty grey rectangle.
public struct CoverImage: View {
    let book: Book
    let session: Session?
    var aspect: CGFloat = Metrics.coverAspect
    var shape: LibraryService.CoverShape = .portrait
    /// The longest side a local book's cover is decoded to, in pixels: the
    /// size it is drawn at, so a list of thumbnails does not hold a 600-px
    /// decode per row.
    var localPixels: CGFloat = 600
    /// The cover's own corners. Zero for a caller that clips it to a shape of
    /// its own, as the local list's spined thumbnail does.
    var cornerRadius: CGFloat = Metrics.radiusSmall

    @State private var image: Image?

    public init(
        book: Book, session: Session?,
        aspect: CGFloat = Metrics.coverAspect,
        shape: LibraryService.CoverShape = .portrait,
        localPixels: CGFloat = 600,
        cornerRadius: CGFloat = Metrics.radiusSmall,
    ) {
        self.book = book
        self.session = session
        self.aspect = aspect
        self.shape = shape
        self.localPixels = localPixels
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        // The art is an OVERLAY on a box that sizes itself, not a child of a
        // stack that sizes to its children. `.aspectRatio(contentMode: .fill)`
        // is a request to exceed the proposal, so as a ZStack child a square
        // cover reported a square cell — which bled sideways into its
        // neighbour and inflated the whole grid row. Overlay content is sized
        // to its base and can never grow it, and `.clipShape` alone could not
        // help because it is a drawing mask, not a layout constraint.
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    placeholder
                }
            }
            .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Palette.ink.opacity(0.10), lineWidth: 0.5),
        )
        // On the cache key, not the uuid alone. A catalogue cached by 1.2.0
        // has no cover references, so its covers load under the uuid key; the
        // refresh that brings the references changes the key without changing
        // the book, and a task keyed on the uuid would never ask again. A
        // reused view handed another book still reloads, because the key names
        // the book or its art — and where the two books share the very same
        // art, what is on screen is already right.
        .task(id: CoverCache.imageKey(for: book, shape: shape)) {
            // A book from the reader's own files has its cover on the disk, cut
            // at import, and no server to ask: its uuid is not one any server
            // has, and asking would send it somewhere it must not go.
            if book.isLocal {
                let local = await CoverCache.shared.localImage(for: book, maxPixel: localPixels)
                if !Task.isCancelled { image = local }
                return
            }
            guard let session else { return }
            let fetched = await CoverCache.shared.image(for: book, session: session, shape: shape)
            // The cache's await cannot be cancelled mid-flight, so a load
            // superseded by a book change resumes here after the current
            // book's cover has already landed — a reused view (the mini
            // player, the continue card) would then show the previous book's
            // art beside this book's title.
            if !Task.isCancelled { image = fetched }
        }
    }

    private var placeholder: some View {
        // Drawn from the palette, and stable. `hashValue` is seeded per process,
        // so the "deterministic" tint this comment used to promise actually
        // changed on every launch — the same defect already fixed in
        // LibraryStore.filename.
        let tints: [Color] = [
            Palette.tangerine, Palette.moss, Palette.slate,
            Color(hex: 0xC46A6A), Color(hex: 0x8A6AA8), Palette.borderStrong,
        ]
        let index = book.uuid.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 4_096 } % tints.count
        return ZStack {
            tints[index].opacity(0.28)
            Text(initial)
                .font(Typography.serif(34, weight: .medium))
                .foregroundStyle(Palette.ink.opacity(0.55))
                // The ramp follows Dynamic Type, and at the accessibility
                // sizes a 34-point letter outgrew a small cover and was cut
                // off; it shrinks to fit instead.
                .lineLimit(1)
                .minimumScaleFactor(0.2)
                .padding(2)
        }
    }

    private var initial: String {
        let source = book.authors.first?.name ?? book.title
        return String(source.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
    }
}
