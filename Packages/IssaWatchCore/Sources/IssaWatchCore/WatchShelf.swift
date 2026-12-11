import Foundation
import IssaCore
import IssaPlayback
import Observation

/// What the Watch knows about its own books: which are on it, how large they
/// are, when each was last opened, where the wearer left off, and which are
/// finished and waiting to be cleared.
///
/// Its own record, not the catalogue's. A downloaded book plays with no
/// sign-in and no network, so its title and its place cannot depend on a
/// library the Watch may have been signed out of; and the catalogue has
/// nowhere to say when a book was last opened on this wrist.
///
/// A book taken off the Watch keeps its entry, with `isOnWatch` false: only
/// the files go. That is what lets the Library say "Place saved · 4h 12m
/// left" beside it.
///
/// A value, changed by methods that are told the time, so every rule about
/// order and removal can be tested without a file or a clock. `WatchShelfStore`
/// is what keeps one on disk.
public struct WatchShelf: Equatable, Sendable, Codable {
    /// Where the wearer left off in a book.
    public struct Place: Equatable, Sendable, Codable {
        /// Seconds into the book, on the book's own clock.
        public var bookTime: TimeInterval
        /// The book's length on that clock.
        public var total: TimeInterval
        public var chapterTitle: String?
        /// The chapter's number, counted from 1, where the player knows it.
        public var chapterNumber: Int?
        /// When, in milliseconds since 1970: the same number a position
        /// written to the server carries.
        public var timestamp: Double

        public init(
            bookTime: TimeInterval, total: TimeInterval, chapterTitle: String? = nil,
            chapterNumber: Int? = nil, timestamp: Double,
        ) {
            self.bookTime = bookTime.isFinite ? max(0, bookTime) : 0
            self.total = total.isFinite ? max(0, total) : 0
            self.chapterTitle = chapterTitle
            self.chapterNumber = chapterNumber
            self.timestamp = timestamp
        }

        /// What is left to hear.
        public var remaining: TimeInterval { max(0, total - bookTime) }
    }

    public struct Entry: Equatable, Sendable, Codable, Identifiable {
        public var id: String
        public var title: String
        public var author: String?
        /// The narration's length in seconds, as the catalogue gave it.
        public var duration: Double?
        /// What the book takes on the Watch, or took when it was last there.
        public var bytes: Int64
        public var isOnWatch: Bool
        /// When it arrived on the Watch.
        public var addedAt: Date?
        public var lastOpenedAt: Date?
        public var finishedAt: Date?
        /// "Keep it": finished, and not to be cleared for that.
        public var keepAfterFinish: Bool
        public var place: Place?

        public init(
            id: String, title: String, author: String? = nil, duration: Double? = nil, bytes: Int64,
            isOnWatch: Bool = true, addedAt: Date? = nil, lastOpenedAt: Date? = nil, finishedAt: Date? = nil,
            keepAfterFinish: Bool = false, place: Place? = nil,
        ) {
            self.id = id
            self.title = title
            self.author = author
            self.duration = duration
            self.bytes = max(0, bytes)
            self.isOnWatch = isOnWatch
            self.addedAt = addedAt
            self.lastOpenedAt = lastOpenedAt
            self.finishedAt = finishedAt
            self.keepAfterFinish = keepAfterFinish
            self.place = place
        }

        /// When the wearer last had to do with this book: opened it, or
        /// failing that put it on the Watch. What "opened least recently"
        /// is measured by, so that a book just downloaded and not yet opened
        /// is not the first to go.
        public var lastUsedAt: Date {
            max(lastOpenedAt ?? .distantPast, addedAt ?? .distantPast)
        }
    }

    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries
    }

    // MARK: - Reading

    public func entry(_ id: String) -> Entry? {
        entries.first { $0.id == id }
    }

    /// The books on the Watch, the one last used first. Ties fall in title
    /// order, so the list never shuffles on its own.
    public var onWatch: [Entry] {
        entries.filter(\.isOnWatch).sorted { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt > rhs.lastUsedAt }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    /// The book the wearer was last in, of those on the Watch: what Resume
    /// plays.
    public var currentBookID: String? { onWatch.first?.id }

    /// What the books on the Watch take up.
    public var usedBytes: Int64 {
        entries.lazy.filter(\.isOnWatch).reduce(0) { $0 + $1.bytes }
    }

    // MARK: - Changing

    /// A download has arrived.
    ///
    /// A book downloaded again starts over as a book just added: no longer
    /// finished, or it would be cleared the moment it landed. Its place is
    /// kept, which is the point of keeping the entry.
    public mutating func add(
        id: String, title: String, author: String?, duration: Double?, bytes: Int64, at now: Date,
    ) {
        var entry = entry(id) ?? Entry(id: id, title: title, bytes: bytes)
        entry.title = title
        entry.author = author
        entry.duration = duration ?? entry.duration
        entry.bytes = max(0, bytes)
        entry.isOnWatch = true
        entry.addedAt = now
        entry.finishedAt = nil
        entry.keepAfterFinish = false
        put(entry)
    }

    /// The wearer opened the book.
    ///
    /// A finished book opened again is being listened to again, and is no
    /// longer waiting to be cleared: it is finished, and cleared a day on,
    /// when it ends again.
    public mutating func opened(_ id: String, at now: Date) {
        change(id) { entry in
            entry.lastOpenedAt = now
            entry.finishedAt = nil
        }
    }

    /// The wearer's place in the book moved.
    public mutating func setPlace(_ place: Place, for id: String) {
        change(id) { $0.place = place }
    }

    /// The book ended. It is cleared a day later unless kept.
    public mutating func finished(_ id: String, at now: Date) {
        change(id) { entry in
            guard entry.isOnWatch else { return }
            entry.finishedAt = now
        }
    }

    /// "Keep it".
    public mutating func keep(_ id: String) {
        change(id) { $0.keepAfterFinish = true }
    }

    /// Another reader has signed in: where the last one left each book is
    /// not this one's. The books stay, in the order they were in.
    public mutating func forgetPlaces() {
        for index in entries.indices { entries[index].place = nil }
    }

    /// The book's files have gone from the Watch. Its place stays.
    public mutating func removed(_ id: String) {
        change(id) { entry in
            entry.isOnWatch = false
            entry.finishedAt = nil
            entry.keepAfterFinish = false
        }
    }

    /// Brings the record into line with the files that are really there.
    ///
    /// A book whose file has gone is no longer on the Watch. A file with no
    /// entry is a download that finished while the app could not be told,
    /// and is taken on if anything can say what book it is.
    ///
    /// - Parameters:
    ///   - files: the read-along archives in the books folder, by book, with
    ///     their sizes.
    ///   - describe: the title, author and length of a book the catalogue
    ///     knows, or nil.
    public mutating func reconcile(
        files: [String: Int64], at now: Date,
        describe: (String) -> (title: String, author: String?, duration: Double?)?,
    ) {
        for entry in entries where entry.isOnWatch {
            if let bytes = files[entry.id] {
                change(entry.id) { $0.bytes = bytes }
            } else {
                removed(entry.id)
            }
        }
        for (id, bytes) in files.sorted(by: { $0.key < $1.key }) where entry(id)?.isOnWatch != true {
            guard let book = describe(id) else { continue }
            add(id: id, title: book.title, author: book.author, duration: book.duration, bytes: bytes, at: now)
        }
    }

    private mutating func change(_ id: String, _ body: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        body(&entries[index])
    }

    private mutating func put(_ entry: Entry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }
}

/// The Watch's shelf, kept on disk, and the files it stands for.
///
/// One per app. It is what the player asks where a book's archive is and
/// tells where the wearer has got to, what the home screen and the storage
/// list draw from, and what removal goes through, so that a book's files and
/// its record cannot come apart.
@Observable
@MainActor
public final class WatchShelfStore {
    public private(set) var shelf: WatchShelf
    /// The book that is playing, if one is: the one book cleanup never
    /// removes. Set by the player.
    public var playingBookID: String?
    /// Called when a book is marked finished, with its identifier: the
    /// Finished screen.
    public var onFinished: ((String) -> Void)?
    /// Called after anything changed, for whoever publishes the Watch's
    /// status.
    public var onChange: (() -> Void)?

    /// `Books/`: one `<uuid>-readaloud.epub` per book, the single copy.
    public let booksDirectory: URL
    /// `Audio/`: one folder per book, for the chunks unpacked around the
    /// place being played.
    public let audioRoot: URL
    private let file: URL
    private let now: () -> Date

    /// - Parameters:
    ///   - root: the directory everything is kept under. `StorageRoot.url`
    ///     in the app; a temporary one in a test or a fixture.
    ///   - now: the clock "opened now" and "finished now" are stamped from.
    public init(root: URL = StorageRoot.url, now: @escaping () -> Date = { Date() }) {
        booksDirectory = root.appending(path: "Books", directoryHint: .isDirectory)
        audioRoot = root.appending(path: "Audio", directoryHint: .isDirectory)
        file = root.appending(path: "Watch", directoryHint: .isDirectory).appending(path: "shelf.json")
        self.now = now
        if let data = try? Data(contentsOf: file),
           let shelf = try? Self.decoder.decode(WatchShelf.self, from: data) {
            self.shelf = shelf
        } else {
            shelf = WatchShelf()
        }
    }

    // MARK: - What the player needs

    /// The book's read-along archive, if the book is on the Watch.
    public func archiveURL(for bookID: String) -> URL? {
        guard shelf.entry(bookID)?.isOnWatch == true else { return nil }
        let url = Self.archiveURL(for: bookID, in: booksDirectory)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Where the book's audio is unpacked, a few chunks at a time. Not
    /// created here.
    public func audioDirectory(for bookID: String) -> URL {
        AudioExtraction.defaultDirectory(for: bookID, in: audioRoot)
    }

    /// The wearer opened the book: it is now the one Resume plays, and the
    /// last to be cleared for room.
    ///
    /// - Parameter date: when, where the caller knows; now otherwise.
    public func recordOpened(_ bookID: String, at date: Date? = nil) {
        mutate { $0.opened(bookID, at: date ?? now()) }
    }

    /// The wearer's place in the book.
    public func recordPlace(_ place: WatchShelf.Place, for bookID: String) {
        mutate { $0.setPlace(place, for: bookID) }
    }

    /// The book ended. Shows the Finished screen, and starts the day after
    /// which it is cleared.
    ///
    /// - Parameter date: when it ended, where the caller knows; now
    ///   otherwise.
    public func markFinished(_ bookID: String, at date: Date? = nil) {
        guard shelf.entry(bookID)?.isOnWatch == true else { return }
        mutate { $0.finished(bookID, at: date ?? now()) }
        onFinished?(bookID)
    }

    /// The book the wearer was last in.
    public var currentBookID: String? { shelf.currentBookID }

    // MARK: - What the app needs

    /// "Keep it".
    public func keep(_ bookID: String) {
        mutate { $0.keep(bookID) }
    }

    /// Another reader has signed in (`WatchListeningOwner`).
    public func forgetPlaces() {
        mutate { $0.forgetPlaces() }
    }

    /// A download has arrived in the books folder.
    public func add(id: String, title: String, author: String?, duration: Double?) {
        let bytes = Self.fileSize(Self.archiveURL(for: id, in: booksDirectory)) ?? 0
        mutate { $0.add(id: id, title: title, author: author, duration: duration, bytes: bytes, at: now()) }
    }

    /// Takes a book off the Watch: its archive and whatever audio was
    /// unpacked from it. The entry and its place stay.
    public func remove(_ bookID: String) {
        try? FileManager.default.removeItem(at: Self.archiveURL(for: bookID, in: booksDirectory))
        AudioExtraction.removeExtractedAudio(for: bookID, in: audioRoot)
        if playingBookID == bookID { playingBookID = nil }
        mutate { $0.removed(bookID) }
    }

    /// Brings the record into line with the books folder. Run at launch.
    public func reconcileWithDisk(
        describe: (String) -> (title: String, author: String?, duration: Double?)?,
    ) {
        let files = Self.archives(in: booksDirectory)
        mutate { $0.reconcile(files: files, at: now(), describe: describe) }
    }

    // MARK: - Files

    /// The one place a book's archive on the Watch is named, and it is the
    /// name the rest of the app gives a downloaded read-along.
    public nonisolated static func archiveURL(for bookID: String, in booksDirectory: URL) -> URL {
        BookContentService.localURL(in: booksDirectory, bookUUID: bookID, format: .readaloud)
    }

    /// The read-along archives in a folder, by book, with their sizes.
    nonisolated static func archives(in directory: URL) -> [String: Int64] {
        let suffix = "-\(BookContentService.Format.readaloud.rawValue).epub"
        var found: [String: Int64] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(suffix) {
            let id = String(name.dropLast(suffix.count))
            // Only a name this app would have written. A file that got here
            // some other way is not a book to list.
            guard id.isBareUUID else { continue }
            found[id] = fileSize(directory.appending(path: name)) ?? 0
        }
        return found
    }

    /// A file's length, by seeking to its end: at its full width on a Watch
    /// whose `Int` is 32 bits, and without the `stat` family, which an app
    /// has to declare a reason for calling.
    private nonisolated static func fileSize(_ url: URL) -> Int64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.seekToEnd()).map { Int64(clamping: $0) }
    }

    // MARK: - Keeping

    /// Writes a shelf where a store opened on `root` will find it: for a
    /// test or a fixture that wants a Watch with books already on it.
    public nonisolated static func seed(_ shelf: WatchShelf, in root: URL) throws {
        let file = root.appending(path: "Watch", directoryHint: .isDirectory).appending(path: "shelf.json")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(shelf).write(to: file, options: .atomic)
    }

    private func mutate(_ body: (inout WatchShelf) -> Void) {
        var changed = shelf
        body(&changed)
        guard changed != shelf else { return }
        shelf = changed
        save()
        onChange?()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.encoder.encode(shelf).write(to: file, options: .atomic)
        } catch {
            // Said, because a shelf that cannot be kept is a Watch that
            // forgets its place at every launch.
            IssaLog.failure("save watch shelf", error)
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}
