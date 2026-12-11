import Foundation
import IssaCore

/// The Watch's own record of where each book was left: one small file a
/// book.
///
/// Files, not rows in the library's database. That database is the signed-in
/// library's, opened by its server and emptied when the account goes; a
/// downloaded book plays with no account at all, and its place has to be
/// there when it does. A book's file is named by its identifier and outlives
/// the book's own files, so a book removed to make room and downloaded again
/// opens where it was.
public actor WatchPlaceStore {
    private let directory: URL

    /// - Parameter directory: where the files go. The Watch's own storage by
    ///   default; a test names a folder of its own.
    public init(directory: URL? = nil) {
        self.directory = directory ?? StorageRoot.directory("WatchPlaces")
    }

    private func url(for bookID: String) -> URL {
        // One safe path component, as everything else that names a file by a
        // book does: an identifier is whatever a server said it was.
        directory.appending(path: "\(bookID.safePathComponent).json")
    }

    /// A file's contents: the place, and the book it is the place in. The
    /// file's name is made from the identifier and cannot be read back into
    /// one, and the places waiting to be sent are found by reading the folder.
    private struct Record: Codable {
        var bookID: String
        var place: WatchPlace
    }

    public func place(for bookID: String) -> WatchPlace? {
        guard let data = try? Data(contentsOf: url(for: bookID)) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data).place
    }

    /// Every place kept that has not been handed to the queue that sends it,
    /// by book.
    public func unsent() -> [String: WatchPlace] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var places: [String: WatchPlace] = [:]
        for name in names where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: directory.appending(path: name)),
                  let record = try? JSONDecoder().decode(Record.self, from: data),
                  !record.place.wasQueued
            else { continue }
            places[record.bookID] = record.place
        }
        return places
    }

    /// Keeps a place, unless the one already kept is newer: two writes can
    /// finish out of order, and the later place is the one to open at.
    ///
    /// - Returns: whether it was kept.
    @discardableResult
    public func save(_ place: WatchPlace, for bookID: String) -> Bool {
        if let held = self.place(for: bookID), held.timestamp > place.timestamp { return false }
        guard let data = try? JSONEncoder().encode(Record(bookID: bookID, place: place)) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            // Whole or not at all: this is read at the next launch by code
            // that cannot tell half a file from no place.
            try data.write(to: url(for: bookID), options: .atomic)
            return true
        } catch {
            IssaLog.failure("keep the Watch's place", error, ["book": bookID])
            return false
        }
    }

    /// Notes that a kept place has been handed to the queue that sends it.
    public func markQueued(_ bookID: String, timestamp: Double) {
        guard var held = place(for: bookID), held.timestamp == timestamp, !held.wasQueued else { return }
        held.wasQueued = true
        save(held, for: bookID)
    }

    /// Not a `.json`: every file that is one is a book's place, named by
    /// whatever a server called the book.
    private var phoneWritesURL: URL { directory.appending(path: "phone-writes") }

    /// Takes in the timestamps the iPhone publishes now, and answers with
    /// every one it has been seen to publish: the last few for each book.
    ///
    /// Kept across launches, beside the places it is used to explain.
    public func rememberPhoneWrites(_ writes: PositionWrites) -> PhoneWritesHistory {
        var history = (try? Data(contentsOf: phoneWritesURL))
            .flatMap { try? JSONDecoder().decode(PhoneWritesHistory.self, from: $0) }
            ?? PhoneWritesHistory()
        guard history.remember(writes), let data = try? JSONEncoder().encode(history) else { return history }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: phoneWritesURL, options: .atomic)
        return history
    }

    /// Forgets a book's place: for a wearer who starts a book again from the
    /// library's own record, and for tests.
    public func remove(_ bookID: String) {
        try? FileManager.default.removeItem(at: url(for: bookID))
    }

    /// Forgets every place, and what the iPhone was seen to write: another
    /// reader has signed in (`WatchListeningOwner`).
    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Whose the places kept on the Watch are.
///
/// A place is filed by its book and by nothing else, and a library hands
/// every reader the same books. So the places belong to whoever was last
/// signed in there, and a different account arriving on the same library is
/// the one moment they have to be let go: until then they are what lets a
/// book play at its place with nobody signed in.
public enum WatchListeningOwner {
    /// - Parameters:
    ///   - previous: the account last signed in to this library on this
    ///     Watch, by the library's own identifier for it. Nil when none has
    ///     been: then what is kept was kept with nobody signed in, and is
    ///     the first reader's own.
    ///   - now: the account the library says the sign-in is.
    public static func isAnotherReader(previous: String?, now: String) -> Bool {
        guard let previous, !previous.isEmpty else { return false }
        return previous != now
    }
}
