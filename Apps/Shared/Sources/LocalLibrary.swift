import Foundation
import IssaCore
import IssaPlayback
import IssaUI
import Observation
import SQLite3

/// The books the reader added from their own files, and everything they write.
///
/// One per process, like `AskCoordinator`, held by the app's services and
/// handed to every scene. It owns `Local/` — a folder per book holding the copy,
/// its cover, the narration extracted from it and the publisher's face — and
/// the device store (`LibraryStore.deviceBooksKey`), which keeps each book's
/// row, place, highlights and narration anchor. Neither is anything an
/// account's reset reaches: they are the device's, and nothing in them is ever
/// sent to a server.
///
/// It is also the books' `ReaderPersistence`: `AppModel.reader(for:persistence:)`
/// points a local reader's writes here, through a position guard of this
/// library's own that applies the server writer's rules.
@Observable
@MainActor
public final class LocalLibrary: ReaderPersistence {
    /// Every book, most recently opened first — then most recently added.
    public private(set) var books: [Book] = []
    /// Whether `load()` has run, so a window restored before it can wait
    /// rather than say a book is not here.
    public private(set) var isLoaded = false
    /// Books whose copy is missing: a backup restored the row and not the file.
    /// They keep their place and highlights, and read "Not on iPhone" until the
    /// reader adds the file again.
    public private(set) var missingFiles: Set<String> = []
    /// Files on their way in, and the ones that could not be added, in the
    /// order chosen.
    public private(set) var imports: [LocalImport] = []
    /// A removal the reader can still take back.
    public private(set) var pendingRemoval: PendingRemoval?
    /// Set by File › Add Book…, and taken by the list window, which opens
    /// the picker: the request can arrive before the window does, and is
    /// waiting for it when it opens.
    public var addRequested = false
    /// Whether the list has been shown this session, which is when the Mac's
    /// File menu gains Add Book… — never for a reader who has not looked.
    public private(set) var wasShown = false

    public func requestAdd() { addRequested = true }
    public func noteShown() { if !wasShown { wasShown = true } }
    /// The book an import found already here, for the "already on this
    /// iPhone" toast and the outline on its row. Cleared by `clearDuplicate`.
    public private(set) var duplicate: Book?

    /// A removal waiting out its undo window. Several books at once on the Mac.
    public struct PendingRemoval: Equatable, Sendable {
        public let books: [Book]
        public var titles: [String] { books.map(\.title) }
        /// Whether every book in it was added from the reader's files, and so
        /// has an original still there. One downloaded from a catalog has not.
        public var originalsKept: Bool { books.allSatisfy { $0.localCopy?.catalog == nil } }
        /// The toast's words.
        @MainActor public var message: String { LocalBooksCopy.removed(titles, originalsKept: originalsKept) }
        /// And what VoiceOver says for it.
        @MainActor public var spoken: String { LocalBooksCopy.removedSpoken(titles, originalsKept: originalsKept) }
    }

    /// What removing these books would delete that the reader made in them,
    /// for the question asked first. There is one only where there is
    /// something to lose besides the book: the file itself can be added again.
    public struct RemovalWarning: Equatable, Sendable {
        public let uuids: [String]
        public let titles: [String]
        public let highlights: Int
        public let bookmarks: Int
        public var hasHistory = false
        @MainActor public var title: String { LocalBooksCopy.removalTitle(titles) }
        @MainActor public var detail: String {
            LocalBooksCopy.removalDetail(highlights: highlights, bookmarks: bookmarks, history: hasHistory)
        }
    }

    /// How long a removal can be taken back. Longer than a download's
    /// (`AppModel.removalUndoWindow`): that can be fetched again, and what the
    /// reader made in a book of their own cannot.
    public static let removalUndoWindow: Duration = .seconds(15)

    /// How the import of a book downloaded from a catalog ended.
    public enum DownloadedImport: Equatable, Sendable {
        /// Added, as this book.
        case added(bookUUID: String)
        /// The same book was here already, from Files or from a catalog.
        case alreadyHere(bookUUID: String)
        /// Refused, and why. Its row stays on the list until dismissed.
        case failed(LocalImportError)
        /// Stopped by the reader before it finished.
        case cancelled
    }

    /// Told as a book leaves the list, before anything is deleted: whatever is
    /// reading or narrating it has to stop now, undo or not. The app releases
    /// the reader here (`AppModel.releaseLocalBook`).
    @ObservationIgnored public var onRemove: ((String) -> Void)?
    /// Told once a removal can no longer be taken back, as its files go: the
    /// state other objects keep per book — a question index, a reader style —
    /// goes with it.
    @ObservationIgnored public var onForget: ((String) -> Void)?

    #if !os(tvOS)
    /// The reader's OPDS catalogs: the other way a book reaches this list.
    /// Owned here so that every scene handed the library has them too, and a
    /// test's library has a catalog list of its own.
    public let catalogs: CatalogLibrary
    #endif

    /// `Local/`.
    public let root: URL
    let store: LibraryStore?
    var importer: LocalBookImporter
    /// How long a removal waits before it is carried out.
    @ObservationIgnored var undoWindow: Duration = LocalLibrary.removalUndoWindow
    /// How long an added row stays before it goes.
    @ObservationIgnored var addedHold: Duration = .milliseconds(1500)
    /// Mints each new book's uuid. Injectable so a test knows the next one.
    @ObservationIgnored var makeUUID: () -> String = { UUID().uuidString.lowercased() }

    /// One high-water mark per book and clock, as `AppModel.positionGuards`.
    var positionGuards: [String: PositionGuard] = [:]

    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var running: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var removalTask: Task<Void, Never>?
    /// Who is waiting to hear how a downloaded book's import ended, by row.
    @ObservationIgnored private var downloadWaiters: [UUID: CheckedContinuation<DownloadedImport, Never>] = [:]
    /// The undo manager the pending removal registered with, so its entry is
    /// withdrawn once the removal is undone or carried out.
    @ObservationIgnored private weak var removalUndoManager: UndoManager?
    /// Books whose folders `load()` kept without a row it could read: the
    /// store would not answer, or the row is a shape a later build wrote.
    @ObservationIgnored private var unreadable: Set<String> = []

    #if os(tvOS)
    /// - Parameters:
    ///   - root: the `Local` folder; a test passes a temporary one.
    ///   - storeDirectory: where the device store's file goes; the app's
    ///     `Store/` by default, beside every server's, and backed up like them.
    public init(root: URL = LocalBookFiles.defaultRoot, storeDirectory: URL? = nil) {
        self.root = root
        store = try? LibraryStore(serverKey: LibraryStore.deviceBooksKey, directory: storeDirectory)
        importer = LocalBookImporter(root: root)
        if store == nil {
            IssaLog.warning("local library store could not be opened", [:])
        }
    }
    #else
    /// - Parameters:
    ///   - root: the `Local` folder; a test passes a temporary one.
    ///   - storeDirectory: where the device store's file goes; the app's
    ///     `Store/` by default, beside every server's, and backed up like them.
    ///
    /// The catalog list is the app's own — its file under the storage root,
    /// its passwords in the Keychain — unless the library was given a
    /// `storeDirectory`, as a test's is: then the list is kept there and its
    /// passwords in memory, so no test reads or writes the reader's.
    public convenience init(root: URL = LocalBookFiles.defaultRoot, storeDirectory: URL? = nil) {
        let store = storeDirectory.map {
            CatalogStore(directory: $0.appending(path: "Catalogs"), secrets: CatalogLibrary.MemorySecrets())
        } ?? CatalogLibrary.appStore()
        self.init(root: root, storeDirectory: storeDirectory, catalogs: CatalogLibrary(store: store))
    }

    /// - Parameter catalogs: the catalog list this library's books may come
    ///   from, for a caller that has built one of its own.
    public init(root: URL, storeDirectory: URL?, catalogs: CatalogLibrary) {
        self.root = root
        self.catalogs = catalogs
        store = try? LibraryStore(serverKey: LibraryStore.deviceBooksKey, directory: storeDirectory)
        importer = LocalBookImporter(root: root)
        if store == nil {
            IssaLog.warning("local library store could not be opened", [:])
        }
        catalogs.attach(to: self)
    }
    #endif

    // MARK: - Loading

    /// Reads the library from the device store and squares it with the disk.
    ///
    /// Copies still in `.incoming/` are from a run that never finished, and
    /// go. A folder with no row is an import that crashed before its row was
    /// written — the row is written last for exactly this — and goes too. A row
    /// whose copy is gone is a book restored from a backup, and is kept, marked
    /// missing.
    ///
    /// The folder sweep runs only on a complete read: the store opened, its
    /// books were read, and every row's uuid was read straight from the file,
    /// whether or not this build can decode the row. A store that will not
    /// open or answer, read as an empty library, deleted every book's only
    /// copy as a crash leftover; a row a newer build wrote, dropped by the
    /// decoder, lost its folder the same way (R-02). Those folders are kept,
    /// and counted among the device's books for an account's exit.
    public func load() async {
        LocalBookImporter.excludeFromBackup(root)
        try? FileManager.default.removeItem(at: LocalBookFiles.incoming(in: root))
        var read: [Book]?
        var rows: Set<String>?
        if let store {
            read = try? await store.allBooks()
            if read != nil { rows = await Self.storedRowUUIDs(at: store.url) }
        }
        let stored = (read ?? []).filter(\.isLocal)
        let shown = Set(stored.map { files(for: $0.uuid).folder.lastPathComponent })
        let folders = ((try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        if let rows {
            let known = shown.union(rows.map { files(for: $0).folder.lastPathComponent })
            for folder in folders where !known.contains(folder.lastPathComponent) {
                IssaLog.info("local folder with no book removed", ["folder": folder.lastPathComponent])
                try? FileManager.default.removeItem(at: folder)
            }
            unreadable = rows.subtracting(stored.map(\.uuid))
        } else {
            unreadable = Set(folders.map(\.lastPathComponent)).subtracting(shown)
            IssaLog.warning("local library store unreadable: folders kept", [
                "opened": String(store != nil), "folders": String(unreadable.count),
            ])
        }
        if !unreadable.isEmpty {
            IssaLog.warning("local books kept unread", ["books": String(unreadable.count)])
        }
        missingFiles = Set(stored.filter {
            !FileManager.default.fileExists(atPath: files(for: $0.uuid).epub.path)
        }.map(\.uuid))
        books = Self.ordered(stored)
        isLoaded = true
        IssaLog.info("local library loaded", [
            "books": String(books.count), "missing": String(missingFiles.count),
        ])
    }

    /// The order the list shows: most recently opened, then most recently
    /// added, then by title so the order is stable.
    static func ordered(_ books: [Book]) -> [Book] {
        books.sorted { a, b in
            let left = a.localCopy.map { $0.lastOpenedAt ?? $0.importedAt } ?? .distantPast
            let right = b.localCopy.map { $0.lastOpenedAt ?? $0.importedAt } ?? .distantPast
            if left != right { return left > right }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    /// Every book's uuid, for the account reset's kept set — the books in the
    /// list, the ones a removal is still holding, and the ones whose rows
    /// could not be read this launch but whose folders were kept.
    public var uuids: Set<String> {
        Set(books.map(\.uuid)).union(pendingRemoval?.books.map(\.uuid) ?? []).union(unreadable)
    }

    /// Every row's uuid in the device store's file, read with SQLite itself
    /// rather than through `LibraryStore`, which drops a row it cannot decode
    /// without a word. Nil when the file cannot be read.
    nonisolated static func storedRowUUIDs(at url: URL) async -> Set<String>? {
        await Task.detached(priority: .userInitiated) { () -> Set<String>? in
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
            sqlite3_busy_timeout(db, 5000)
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT uuid FROM book", -1, &statement, nil) == SQLITE_OK
            else { return nil }
            var uuids: Set<String> = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    if let text = sqlite3_column_text(statement, 0) { uuids.insert(String(cString: text)) }
                case SQLITE_DONE:
                    return uuids
                default:
                    return nil
                }
            }
        }.value
    }

    public func book(_ uuid: String) -> Book? { books.first { $0.uuid == uuid } }

    /// Puts books on the list without the disk, for a test that has to see the
    /// app's own library holding something without writing to its folders.
    func setBooksForTesting(_ books: [Book]) { self.books = books }

    /// Whether the list has anything on it at all: a book, a book waiting for
    /// its file, a file on its way in, or a catalog to get one from. A
    /// catalog counts the way a book does: with either, this list is where
    /// the app opens when no server is connected.
    public var hasAnything: Bool {
        #if os(tvOS)
        hasBooks
        #else
        hasBooks || !catalogs.catalogs.isEmpty
        #endif
    }

    /// The same, of books alone: one here, one waiting for its file, or one
    /// on its way in.
    public var hasBooks: Bool { !books.isEmpty || !missingFiles.isEmpty || !imports.isEmpty }

    /// The book a catalog's entry was downloaded as, if it is still here.
    ///
    /// Not one whose file a restored backup left behind (`Local/` is not
    /// backed up): its entry offers the download again, and the book that
    /// arrives is matched to that record and put back under it, with its
    /// place and highlights.
    public func book(fromCatalog catalogID: String, entry entryID: String) -> Book? {
        books.first {
            $0.localCopy?.catalog?.catalogID == catalogID && $0.localCopy?.catalog?.entryID == entryID
                && !missingFiles.contains($0.uuid)
        }
    }

    /// What each book takes on this device, by uuid: its copy, its cover, and
    /// the narration and face extracted from it, which are this library's to
    /// remove. A walk of the disk, so the list asks off the main actor.
    public nonisolated static func sizes(of uuids: [String], root: URL) -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: uuids.map {
            ($0, size(of: LocalBookFiles(bookUUID: $0, root: root).folder))
        })
    }

    nonisolated static func size(of folder: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }

    // MARK: - Importing

    /// Queues files the reader chose. Each gets its row at once, as Waiting;
    /// they are added one at a time.
    ///
    /// - Parameter reattaching: the book whose missing file these are meant to
    ///   put back ("Add Again…"), when that is the reason.
    public func importBooks(_ urls: [URL], reattaching: String? = nil) {
        for url in urls { imports.append(LocalImport(source: url, reattaching: reattaching)) }
        IssaLog.info("local import queued", ["files": String(urls.count)])
        startRunner()
    }

    /// Queues a book a catalog download has left in a file of the app's own,
    /// and says how it ended.
    ///
    /// The same queue, the same checks and the same row on the list as a file
    /// from the picker: a downloaded book is a book like any other from the
    /// moment its bytes are here. What differs is whose the file is. The
    /// reader's original is never touched; this one is the app's, and its
    /// folder is deleted once its row has left the list.
    ///
    /// - Parameters:
    ///   - file: the download, named as the book should be: `Dracula.epub`.
    ///   - origin: the catalog entry it is, kept on the book.
    ///   - scratch: the folder holding `file`, deleted with the row.
    public func importDownload(
        _ file: URL, from origin: LocalCopy.CatalogOrigin, scratch: URL,
    ) async -> DownloadedImport {
        let item = LocalImport(source: file, origin: origin, scratch: scratch)
        imports.append(item)
        IssaLog.info("catalog download queued for import", [:])
        return await withCheckedContinuation { continuation in
            downloadWaiters[item.id] = continuation
            startRunner()
        }
    }

    /// Tells whoever is waiting on a downloaded book how it ended. Once: a
    /// row that failed and is tried again later has nobody waiting.
    private func settle(_ id: UUID, _ outcome: DownloadedImport) {
        downloadWaiters.removeValue(forKey: id)?.resume(returning: outcome)
    }

    /// A row has left the list for good: what the app fetched for it goes.
    private func left(_ item: LocalImport) {
        settle(item.id, .cancelled)
        if let scratch = item.scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// Runs the same file again, after a problem whose action is Try Again.
    public func retry(_ id: UUID) {
        guard let index = imports.firstIndex(where: { $0.id == id }) else { return }
        imports[index].stage = .waiting
        startRunner()
    }

    /// Stops one file. A cancelled file leaves no trace and no message.
    public func cancelImport(_ id: UUID) {
        guard let index = imports.firstIndex(where: { $0.id == id }), imports[index].isUnfinished
        else { return }
        let item = imports.remove(at: index)
        if running?.id == id { running?.task.cancel() }
        left(item)
    }

    /// Stops every file still to finish.
    public func cancelAllImports() {
        for item in imports where item.isUnfinished { cancelImport(item.id) }
    }

    /// Takes a problem row away.
    public func dismissImport(_ id: UUID) {
        guard let index = imports.firstIndex(where: { $0.id == id && !$0.isUnfinished }) else { return }
        left(imports.remove(at: index))
    }

    /// The toast about a duplicate has been seen.
    public func clearDuplicate() { duplicate = nil }

    /// Waits for every queued file to finish, for tests.
    func importsSettled() async {
        await runner?.value
    }

    private func startRunner() {
        guard runner == nil else { return }
        runner = Task { [weak self] in
            while let self, let next = self.imports.first(where: { $0.stage == .waiting }) {
                await self.run(next)
            }
            self?.runner = nil
        }
    }

    /// Runs one file through the importer and, if it passes, adds it.
    private func run(_ item: LocalImport) async {
        let id = item.id
        let importer = importer
        // Holds the library for the length of one import, which it outlives
        // anyway: it is the process's.
        let stage: @Sendable (LocalImport.Stage) -> Void = { stage in
            Task { @MainActor in self.advance(id, to: stage) }
        }
        let task = Task<Void, Never> { [weak self] in
            let result: Result<LocalBookImporter.Prepared, LocalImportError>
            do throws(LocalImportError) {
                result = .success(try await importer.run(item.source, id: id, stage: stage))
            } catch {
                result = .failure(error)
            }
            await self?.finish(item, with: result)
        }
        running = (id, task)
        await task.value
        running = nil
    }

    /// A progress report from the importer, which runs elsewhere. Ignored for a
    /// row that has finished or gone, so a late report cannot bring it back.
    private func advance(_ id: UUID, to stage: LocalImport.Stage) {
        guard let index = imports.firstIndex(where: { $0.id == id }), imports[index].isUnfinished
        else { return }
        imports[index].stage = stage
    }

    private func finish(
        _ item: LocalImport, with result: Result<LocalBookImporter.Prepared, LocalImportError>,
    ) async {
        // Cancelled: the row is already gone, and so must the copy be.
        guard let index = imports.firstIndex(where: { $0.id == item.id }) else {
            if case let .success(prepared) = result { prepared.discard() }
            return
        }
        switch result {
        case let .failure(error):
            imports[index].stage = .failed(error)
            settle(item.id, .failed(error))
            IssaLog.info("local import refused", ["reason": String(describing: error)])
        case let .success(prepared):
            do {
                let book = try await add(prepared, reattaching: item.reattaching, origin: item.origin)
                // Told before the row is looked for again: the book is on the
                // list whether or not its row was cancelled in the meantime.
                if let book {
                    settle(item.id, .added(bookUUID: book.uuid))
                } else if let duplicate {
                    settle(item.id, .alreadyHere(bookUUID: duplicate.uuid))
                }
                guard let row = imports.firstIndex(where: { $0.id == item.id }) else { return }
                if let book {
                    imports[row].stage = .added(bookUUID: book.uuid)
                    holdAddedRow(item.id)
                } else {
                    // A duplicate: nothing added, and the toast says which.
                    left(imports.remove(at: row))
                }
            } catch {
                prepared.discard()
                settle(item.id, .failed(error))
                if let row = imports.firstIndex(where: { $0.id == item.id }) {
                    imports[row].stage = .failed(error)
                }
            }
        }
    }

    private func holdAddedRow(_ id: UUID) {
        let hold = addedHold
        Task { [weak self] in
            try? await Task.sleep(for: hold)
            guard let self, let index = imports.firstIndex(where: { $0.id == id }) else { return }
            left(imports.remove(at: index))
        }
    }

    /// Adds a checked copy to the library, or finds it already here.
    ///
    /// Matched first by the package's unique identifier and then by the file's
    /// hash, as the design asks. A match whose copy is present is a duplicate:
    /// nothing is added and `duplicate` names it. A match whose copy is missing
    /// is a book restored from a backup: the file goes back under its record,
    /// with its place and highlights. Anything else is a new book, under a
    /// fresh uuid, with its row written last.
    ///
    /// - Returns: the book added or restored, or nil for a duplicate.
    private func add(
        _ prepared: LocalBookImporter.Prepared, reattaching: String?, origin: LocalCopy.CatalogOrigin? = nil,
    ) async throws(LocalImportError) -> Book? {
        let match = books.first {
            guard let id = prepared.packageIdentifier, !id.isEmpty else { return false }
            return $0.localCopy?.packageIdentifier == id
        } ?? books.first { $0.localCopy?.fingerprint == prepared.fingerprint }

        if let reattaching {
            guard let target = book(reattaching) else { throw .copyFailed }
            guard match?.uuid == reattaching else {
                throw .notTheSameBook(expectedFileName: target.localCopy?.fileName ?? "the same file")
            }
        }

        if let match {
            if missingFiles.contains(match.uuid) {
                return try await reattach(prepared, to: match, origin: origin)
            }
            prepared.discard()
            duplicate = match
            IssaLog.info("local import already here", ["book": match.uuid])
            return nil
        }

        let uuid = makeUUID()
        let files = files(for: uuid)
        do {
            try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: prepared.copy, to: files.epub)
            if let cover = prepared.cover { try? FileManager.default.moveItem(at: cover, to: files.cover) }
            // The narration measured as the book was checked, and its
            // lengths: the reader's first open extracts into this folder and
            // finds them there.
            if let narration = prepared.narration {
                try? FileManager.default.moveItem(at: narration, to: files.narration)
                try? FileManager.default.removeItem(at: narration)
            }
        } catch {
            try? FileManager.default.removeItem(at: files.folder)
            throw .copyFailed
        }
        let copy = LocalCopy(
            fileName: prepared.fileName,
            fingerprint: prepared.fingerprint,
            byteCount: prepared.byteCount,
            importedAt: Date(),
            hasCover: FileManager.default.fileExists(atPath: files.cover.path),
            packageIdentifier: prepared.packageIdentifier,
            epubVersion: prepared.epubVersion,
            isFixedLayout: prepared.isFixedLayout,
            notices: prepared.notices,
            catalog: origin)
        let book = Book.local(
            uuid: uuid, metadata: prepared.metadata,
            narrationDuration: prepared.narrationDuration, copy: copy)
        // Last, so a crash before it leaves a folder `load()` removes, never a
        // row with nothing behind it.
        do {
            guard let store else { throw LocalImportError.copyFailed }
            try await store.upsert(book)
        } catch {
            try? FileManager.default.removeItem(at: files.folder)
            throw .copyFailed
        }
        books = Self.ordered(books + [book])
        IssaLog.info("local book added", [
            "book": uuid,
            "narration": String(book.hasReadalong),
            "notices": prepared.notices.map(\.rawValue).joined(separator: ","),
        ])
        return book
    }

    /// Puts a file back under the record a backup restored without it.
    private func reattach(
        _ prepared: LocalBookImporter.Prepared, to existing: Book, origin: LocalCopy.CatalogOrigin? = nil,
    ) async throws(LocalImportError) -> Book {
        let files = files(for: existing.uuid)
        do {
            try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: files.epub)
            try FileManager.default.moveItem(at: prepared.copy, to: files.epub)
            if let cover = prepared.cover {
                try? FileManager.default.removeItem(at: files.cover)
                try? FileManager.default.moveItem(at: cover, to: files.cover)
            }
            // Only into a book with no narration on disk: one already there
            // is the reader's own extraction, perhaps open right now. What is
            // not moved goes.
            if let narration = prepared.narration {
                if !FileManager.default.fileExists(atPath: files.narration.path) {
                    try? FileManager.default.moveItem(at: narration, to: files.narration)
                }
                try? FileManager.default.removeItem(at: narration)
            }
        } catch {
            throw .copyFailed
        }
        var copy = existing.localCopy ?? LocalCopy(
            fileName: prepared.fileName, fingerprint: prepared.fingerprint,
            byteCount: prepared.byteCount, importedAt: Date())
        copy.fileName = prepared.fileName
        copy.fingerprint = prepared.fingerprint
        copy.byteCount = prepared.byteCount
        copy.hasCover = FileManager.default.fileExists(atPath: files.cover.path)
        copy.epubVersion = prepared.epubVersion
        copy.isFixedLayout = prepared.isFixedLayout
        // What this file and this device make of it, like everything else
        // above: a record restored with no notices, given a file whose
        // narration does not play here, has to say why it reads as text
        // (R-28) — and one that plays now must not keep saying it cannot.
        copy.notices = prepared.notices
        // Put back by downloading it again: that entry is where it is from
        // now. Put back from Files, it keeps whatever it remembered.
        if let origin { copy.catalog = origin }
        // The same book, perhaps a fresher copy: what it says about itself and
        // whether it narrates are read again, and the reader's place kept.
        var restored = Book.local(
            uuid: existing.uuid, metadata: prepared.metadata,
            narrationDuration: prepared.narrationDuration, copy: copy)
        restored.position = existing.position
        try? await store?.upsert(restored)
        missingFiles.remove(existing.uuid)
        replace(restored)
        IssaLog.info("local book reattached", ["book": existing.uuid])
        return restored
    }

    private func replace(_ book: Book) {
        guard let index = books.firstIndex(where: { $0.uuid == book.uuid }) else { return }
        books[index] = book
        books = Self.ordered(books)
    }

    // MARK: - Notices

    /// The reader has read a notice on a book's row: it goes for good.
    public func dismissNotice(_ notice: LocalNotice, for uuid: String) {
        guard let index = books.firstIndex(where: { $0.uuid == uuid }),
              books[index].localCopy?.notices.contains(notice) == true
        else { return }
        books[index].localCopy?.notices.removeAll { $0 == notice }
        persist(uuid)
    }

    // MARK: - Removing

    /// What to ask before removing these books, or nil when nothing the reader
    /// made goes with them. A note is a highlight with words of the reader's
    /// own, and is counted as one.
    public func removalWarning(for uuids: [String]) async -> RemovalWarning? {
        let leaving = books.filter { uuids.contains($0.uuid) }
        var marks: [Annotation] = []
        for book in leaving { marks += await annotations(for: book.uuid) }
        guard !marks.isEmpty else { return nil }
        let bookmarks = marks.count { $0.kind == .bookmark }
        var hasHistory = false
        for book in leaving where !hasHistory {
            hasHistory = (try? await store?.history(of: book.uuid))?.isEmpty == false
        }
        return RemovalWarning(
            uuids: leaving.map(\.uuid), titles: leaving.map(\.title),
            highlights: marks.count - bookmarks, bookmarks: bookmarks, hasHistory: hasHistory)
    }

    /// Takes books off the list at once, and off the device once the undo
    /// window closes. Whatever is reading or narrating them stops now.
    /// - Parameter undoManager: the window's, so Edit › Undo (⌘Z) takes the
    ///   removal back while its toast is up, as the toast's Undo does (5 Spec,
    ///   §7 and 3c: "Edit › Undo ⌘Z also restores it").
    public func remove(_ uuids: [String], undoManager: UndoManager? = nil) {
        let leaving = books.filter { uuids.contains($0.uuid) }
        guard !leaving.isEmpty else { return }
        // One at a time, like the server's downloads: a second removal carries
        // out the first.
        commitPendingRemoval()
        for book in leaving { onRemove?(book.uuid) }
        books.removeAll { uuids.contains($0.uuid) }
        pendingRemoval = PendingRemoval(books: leaving)
        IssaLog.info("local book removal pending", ["books": String(leaving.count)])
        if let undoManager {
            let removed = leaving.map(\.uuid)
            undoManager.registerUndo(withTarget: self) { library in
                MainActor.assumeIsolated { library.undoRemoval(of: removed) }
            }
            undoManager.setActionName(
                leaving.count == 1 ? "Remove \(leaving[0].title)" : "Remove \(leaving.count) Books")
            removalUndoManager = undoManager
        }
        let window = undoWindow
        removalTask = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else { return }
            self?.commitPendingRemoval()
        }
    }

    /// Puts the books back, with their place, highlights and bookmarks.
    /// Playback that stopped stays stopped.
    /// Takes back this removal and no other: an undo registered for a removal
    /// a later one has since carried out finds nothing to do.
    public func undoRemoval(of uuids: [String]) {
        guard pendingRemoval?.books.map(\.uuid) == uuids else { return }
        undoRemoval()
    }

    public func undoRemoval() {
        guard let pending = pendingRemoval else { return }
        removalTask?.cancel()
        removalTask = nil
        pendingRemoval = nil
        withdrawUndo()
        books = Self.ordered(books + pending.books)
    }

    /// Takes the pending removal's entry off its window's undo stack, once
    /// the toast's Undo or the closing window has settled it: left there,
    /// Edit › Undo kept offering "Undo Remove Dracula" and did nothing (R-27).
    /// Not from inside the manager's own undo, which takes the entry itself.
    private func withdrawUndo() {
        guard let manager = removalUndoManager else { return }
        removalUndoManager = nil
        if !manager.isUndoing { manager.removeAllActions(withTarget: self) }
    }

    /// Carries out the removal still waiting: the folder, the row, the
    /// highlights, the anchor and the guard — and tells the rest of the app.
    /// The original, wherever it was chosen from, is never touched.
    public func commitPendingRemoval() {
        guard let pending = pendingRemoval else { return }
        removalTask?.cancel()
        removalTask = nil
        pendingRemoval = nil
        withdrawUndo()
        for book in pending.books {
            let files = files(for: book.uuid)
            // Under the locks an extraction into these folders holds, so one
            // still running neither tears them nor puts them back.
            AudioExtraction.removeExtractedAudio(at: files.narration)
            CustomFonts.removeExtracted(at: files.fonts)
            try? FileManager.default.removeItem(at: files.folder)
            missingFiles.remove(book.uuid)
            positionGuards = positionGuards.filter { !$0.key.hasPrefix(book.uuid + "#") }
            onForget?(book.uuid)
            let uuid = book.uuid
            Task { [store] in
                try? await store?.deleteBook(uuid)
                try? await store?.deleteAnnotations(forBook: uuid)
                try? await store?.deleteAudioAnchor(forBook: uuid)
                try? await store?.clearHistory(of: uuid)
            }
        }
        IssaLog.info("local books removed", ["books": String(pending.books.count)])
    }

    // MARK: - ReaderPersistence

    public func files(for bookUUID: String) -> LocalBookFiles {
        LocalBookFiles(bookUUID: bookUUID, root: root)
    }

    public func storedPosition(for bookUUID: String) async -> StoredPosition? {
        if let held = book(bookUUID)?.position { return held }
        return try? await store?.book(bookUUID)?.position
    }

    /// The local twin of `AppModel.writePosition`: the same guard, seeded and
    /// keyed the same way, so a derived move below the mark is refused here as
    /// it would be for a server book. An accepted position is adopted and
    /// written to the device store; nothing is queued, because nothing is sent.
    public func writePosition(
        _ locator: ReadiumLocator, timestamp: Double,
        origin: PositionOrigin, for bookUUID: String,
    ) async -> Bool {
        // A book that is not in the list — removed, or waiting out its undo
        // window — takes no writes: its reader was let go of as it left.
        guard let index = books.firstIndex(where: { $0.uuid == bookUUID }) else {
            IssaLog.info("local position dropped: book not here", ["book": bookUUID])
            return false
        }
        let key = AppModel.positionGuardKey(bookUUID, isAudioScaled: locator.isAudioScaled)
        var state = positionGuards[key]
            ?? AppModel.seededGuard(for: books[index], isAudioScaled: locator.isAudioScaled)
        let decision = state.decide(locator.locations?.totalProgression, origin: origin)
        positionGuards[key] = state
        guard decision.isAllowed else {
            IssaLog.info("local position refused", [
                "book": bookUUID, "origin": origin.rawValue,
                "held": String(format: "%.4f", state.highWater),
            ])
            return false
        }
        books[index].adopt(position: locator, timestamp: timestamp)
        // Checked and submitted with nothing suspending between, as
        // `AppModel.persist` is: the book was in the list a moment ago, so a
        // removal carried out after this has its DELETE queued behind this
        // upsert, never in front of it.
        do {
            try await store?.upsert(books[index])
        } catch {
            return false
        }
        return true
    }

    /// Writes a book's row, unless it has left the list by the time the write
    /// would be submitted — the check and the submission with nothing
    /// suspending between, so a removal cannot be undone by a late write.
    private func persist(_ uuid: String) {
        Task { @MainActor [weak self] in
            guard let self, let book = book(uuid) else { return }
            try? await store?.upsert(book)
        }
    }

    public func recordAudioAnchor(_ anchor: AudioAnchor, for bookUUID: String) async {
        guard book(bookUUID) != nil else { return }
        try? await store?.setAudioAnchor(anchor, forBook: bookUUID)
    }

    public func audioAnchor(for bookUUID: String) async -> AudioAnchor? {
        try? await store?.audioAnchor(forBook: bookUUID)
    }

    public func annotations(for bookUUID: String) async -> [Annotation] {
        (try? await store?.annotations(for: bookUUID)) ?? []
    }

    public func save(_ annotation: Annotation) {
        Task { [store] in try? await store?.save(annotation) }
    }

    public func delete(_ annotation: Annotation) {
        Task { [store] in try? await store?.deleteAnnotation(id: annotation.id) }
    }

    public func didOpen(_ bookUUID: String) {
        guard let index = books.firstIndex(where: { $0.uuid == bookUUID }) else { return }
        books[index].localCopy?.lastOpenedAt = Date()
        books = Self.ordered(books)
        persist(bookUUID)
    }
}
