#if !os(tvOS)
import Foundation
import ImageIO
import IssaCore
import IssaEPUB
import Observation
import os
import SwiftUI
import Synchronization

/// The reader's OPDS catalogs: the list, what is being downloaded from them,
/// and the one client that talks to them.
///
/// One per process, owned by the local library (`LocalLibrary.catalogs`),
/// because a book downloaded here is a book on that list from the moment its
/// bytes arrive: the download is handed to the library's own importer and
/// goes through every check a file from the picker does.
///
/// What it keeps is deliberately little. The list is `CatalogStore`'s: a name,
/// an address and a username in a file, a password in the Keychain. Nothing a
/// catalog serves is kept — no feed, no cover — beyond the process's memory,
/// and nothing is sent to a catalog but the requests the reader's own taps
/// make: a page to browse, a cover to draw, a book to download.
@Observable
@MainActor
public final class CatalogLibrary {
    /// Every catalog, in the order added.
    public private(set) var catalogs: [OPDSCatalog]
    /// Downloads under way, and the ones that failed and have not been tried
    /// again, by the entry they are for.
    public private(set) var downloads: [CatalogEntryKey: CatalogDownload] = [:]
    /// Entries found to be on this device already when they were downloaded:
    /// the same book, added from Files or from another catalog. For this run
    /// only; the book itself remembers nothing of this catalog.
    public private(set) var alreadyHere: [CatalogEntryKey: String] = [:]

    let store: CatalogStore
    let client: OPDSClient
    @ObservationIgnored private weak var local: LocalLibrary?
    /// The download running for each entry, with a name of its own: a
    /// download stopped and started again must not have its new state
    /// cleared by the old one's last words.
    @ObservationIgnored private var tasks: [CatalogEntryKey: (run: UUID, task: Task<Void, Never>)] = [:]
    /// Passwords already read this run, so a page of covers is not a page of
    /// Keychain queries.
    @ObservationIgnored private var passwords: [String: String] = [:]
    @ObservationIgnored private var covers = CoverMemory()
    /// Where a download waits between arriving and being imported.
    let scratch: URL

    /// - Parameters:
    ///   - store: the list and its passwords.
    ///   - protocolClasses: stands in for the network, under the UI tests'
    ///     fixture and in a unit test; empty in the app.
    ///   - scratch: where downloads wait; a test passes its own folder.
    public init(
        store: CatalogStore, protocolClasses: [AnyClass] = [],
        scratch: URL = FileManager.default.temporaryDirectory
            .appending(path: "CatalogDownloads", directoryHint: .isDirectory),
    ) {
        self.store = store
        self.scratch = scratch
        client = OPDSClient(decoder: OPDSDocuments(), protocolClasses: protocolClasses)
        catalogs = store.catalogs
    }

    /// The app's own list: its file under the storage root, its passwords in
    /// the Keychain under a service of their own.
    public static func appStore() -> CatalogStore {
        CatalogStore(secrets: KeychainStorage(service: InstallMarker.catalogPasswordService))
    }

    /// Passwords in memory, for a library that must not touch the Keychain:
    /// a test's, and the UI tests' fixture.
    public final class MemorySecrets: TokenPersisting, @unchecked Sendable {
        private let stored = Mutex<[String: String]>([:])

        public init() {}

        public func read(account: String) -> String? { stored.withLock { $0[account] } }

        @discardableResult
        public func write(_ token: String, account: String) -> Bool {
            stored.withLock { $0[account] = token }
            return true
        }

        @discardableResult
        public func delete(account: String) -> Bool {
            stored.withLock { _ = $0.removeValue(forKey: account) }
            return true
        }
    }

    func attach(to library: LocalLibrary) { local = library }

    /// Deletes what an earlier run's downloads left behind: a download cut
    /// short by the app being closed is never resumed, so its file is only
    /// taking room. Called once at launch, before anything is downloaded.
    public func removeLeftovers() {
        guard tasks.isEmpty else { return }
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: - The list

    public func catalog(_ id: String) -> OPDSCatalog? { catalogs.first { $0.id == id } }

    /// Whether a catalog at this address is on the list already.
    public func isListed(_ url: URL) -> Bool { catalogs.contains { $0.url == url } }

    /// Adds the catalog a probe found, under the name the reader settled on.
    ///
    /// - Parameter credentials: the username and password the reader typed
    ///   and pressed the button for, when the catalog asks for them. They
    ///   have been tried against it by the time this is called.
    /// - Returns: the catalog, or nil when it could not be kept (a Keychain
    ///   that refused the password, a disk that refused the file).
    @discardableResult
    public func add(
        name: String, found probe: OPDSProbe, credentials: (username: String, password: String)? = nil,
    ) -> OPDSCatalog? {
        let catalog = OPDSCatalog(
            name: CatalogCopy.tidied(name: name, fallback: probe.url),
            url: probe.url,
            needsSignIn: probe.signIn != nil,
            username: credentials?.username,
            signInScheme: probe.signIn)
        guard store.add(catalog, password: credentials?.password) else {
            IssaLog.error("catalog could not be saved", [:])
            return nil
        }
        if let credentials { passwords[catalog.id] = credentials.password }
        catalogs = store.catalogs
        IssaLog.info("catalog added", [
            "signIn": String(catalog.needsSignIn), "encrypted": String(!catalog.isCleartext),
        ])
        return catalog
    }

    /// Gives a catalog the name the reader typed. An empty one is ignored.
    public func rename(_ id: String, to name: String) {
        guard var catalog = catalog(id) else { return }
        let tidy = OPDSText.line(name, limit: CatalogCopy.nameLimit)
        guard !tidy.isEmpty, tidy != catalog.name else { return }
        catalog.name = tidy
        if store.update(catalog) { catalogs = store.catalogs }
    }

    /// Takes a catalog off the list. Its password leaves the Keychain; the
    /// books downloaded from it stay, and whatever it was still downloading
    /// stops.
    public func remove(_ id: String) {
        for key in tasks.keys where key.catalogID == id { tasks[key]?.task.cancel() }
        downloads = downloads.filter { $0.key.catalogID != id }
        store.remove(id)
        passwords[id] = nil
        catalogs = store.catalogs
        IssaLog.info("catalog removed", [:])
    }

    // MARK: - Signing in

    /// The sign-in a saved catalog's requests may carry: what the reader
    /// typed and pressed the button for when they added it, to that
    /// catalog's own origin. Nil for a catalog with none, and for one whose
    /// password is not on this device (a restore from a backup leaves the
    /// list and not the Keychain): its first page then asks again.
    public func signIn(for catalog: OPDSCatalog) -> OPDSSignIn? {
        guard catalog.needsSignIn, let origin = catalog.origin, let username = catalog.username,
              let password = passwords[catalog.id] ?? store.password(for: catalog.id)
        else { return nil }
        passwords[catalog.id] = password
        return OPDSSignIn(
            confirmedFor: origin, username: username, password: password,
            scheme: catalog.signInScheme ?? .challenge)
    }

    /// Tries a username and password the reader has just pressed the button
    /// for, against the address a probe found, before anything is saved.
    ///
    /// - Returns: the catalog's first page, for its title.
    /// - Throws: `.signInRequired` when the catalog refused them.
    public func verify(
        _ probe: OPDSProbe, username: String, password: String,
    ) async throws(OPDSError) -> OPDSFeed {
        guard let origin = OPDSOrigin(probe.url) else { throw .notACatalog }
        let signIn = OPDSSignIn(
            confirmedFor: origin, username: username, password: password, scheme: probe.signIn ?? .challenge)
        return try await client.feed(at: probe.url, signIn: signIn)
    }

    /// Signs in again to a catalog already on the list, whose saved sign-in
    /// has stopped working or was never on this device.
    ///
    /// The catalog is asked afresh what it wants first, with nothing sent,
    /// since a catalog added without a sign-in may have gained one. Then the
    /// new username and password are tried, and kept only if they work.
    public func signInAgain(
        to catalog: OPDSCatalog, username: String, password: String,
    ) async throws(OPDSError) {
        guard let origin = catalog.origin else { throw .notACatalog }
        let asked = try? await client.probe(catalog.url.absoluteString)
        let scheme = asked?.signIn ?? catalog.signInScheme ?? .challenge
        let signIn = OPDSSignIn(confirmedFor: origin, username: username, password: password, scheme: scheme)
        _ = try await client.feed(at: catalog.url, signIn: signIn)
        var updated = catalog
        updated.needsSignIn = true
        updated.username = username
        updated.signInScheme = scheme
        guard store.setPassword(password, for: catalog.id), store.update(updated) else { throw .notACatalog }
        passwords[catalog.id] = password
        catalogs = store.catalogs
    }

    // MARK: - Reading

    public func probe(_ typed: String) async throws(OPDSError) -> OPDSProbe {
        try await client.probe(typed)
    }

    public func feed(at url: URL, in catalog: OPDSCatalog) async throws(OPDSError) -> OPDSFeed {
        try await client.feed(at: url, signIn: signIn(for: catalog))
    }

    public func searchURL(
        for link: OPDSSearchLink, query: String, in catalog: OPDSCatalog,
    ) async throws(OPDSError) -> URL {
        try await client.searchURL(for: link, query: query, signIn: signIn(for: catalog))
    }

    /// A cover, decoded to the size it is drawn at. From memory when it has
    /// been drawn this run; never from disk, and never kept there.
    public func cover(at url: URL, in catalog: OPDSCatalog, maxPixel: CGFloat) async -> Image? {
        let key = "\(Int(maxPixel))|\(url.absoluteString)"
        if let hit = covers.image(key) { return hit }
        guard let data = try? await client.image(at: url, signIn: signIn(for: catalog)),
              let image = await Self.downsample(data, maxPixel: maxPixel)
        else { return nil }
        covers.store(image, at: key)
        return image
    }

    private nonisolated static func downsample(_ data: Data, maxPixel: CGFloat) async -> Image? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options).map { Image(decorative: $0, scale: 1) }
        }.value
    }

    // MARK: - Books

    /// What an entry's trailing control shows right now.
    public func control(for entry: OPDSEntry, in catalog: OPDSCatalog) -> CatalogEntryControl {
        let key = CatalogEntryKey(catalogID: catalog.id, entryID: entry.id)
        let here = local?.book(fromCatalog: catalog.id, entry: entry.id)?.uuid
            ?? alreadyHere[key].flatMap { local?.book($0)?.uuid }
        return CatalogEntryControl.decide(entry: entry, onDevice: here, download: downloads[key])
    }

    /// Downloads an entry's EPUB and hands it to the local library.
    ///
    /// Nothing happens for an entry with no EPUB to offer, or one already on
    /// its way. The file arrives in a folder of the app's own, named as the
    /// book, and is the importer's from there: checked, copied into `Local/`
    /// and listed, or refused with the importer's own reason.
    public func download(_ entry: OPDSEntry, from catalog: OPDSCatalog) {
        let key = CatalogEntryKey(catalogID: catalog.id, entryID: entry.id)
        guard let link = entry.download, let local, downloads[key]?.isActive != true else { return }
        let folder = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = folder.appending(path: CatalogCopy.fileName(for: entry.title))
        let origin = LocalCopy.CatalogOrigin(catalogID: catalog.id, entryID: entry.id, catalogName: catalog.name)
        let signIn = signIn(for: catalog)
        downloads[key] = CatalogDownload(title: entry.title, stage: .downloading(nil))
        IssaLog.info("catalog download started", [:])

        let run = UUID()
        let reported = OSAllocatedUnfairLock(initialState: -1)
        let task = Task { [client, weak self] in
            do throws(OPDSError) {
                try await client.download(link.url, signIn: signIn, to: file) { fraction in
                    // Only when the whole percent the ring shows has moved:
                    // each report is a hop to the main actor and a redraw.
                    let percent = Int(fraction * 100)
                    let moved = reported.withLock { last in
                        defer { last = max(last, percent) }
                        return percent > last
                    }
                    if moved { Task { @MainActor in self?.progressed(key, run, to: fraction) } }
                }
            } catch {
                try? FileManager.default.removeItem(at: folder)
                self?.finished(key, run, failure: error)
                return
            }
            guard let self, isCurrent(key, run), !Task.isCancelled else {
                try? FileManager.default.removeItem(at: folder)
                self?.finished(key, run, failure: .cancelled)
                return
            }
            downloads[key]?.stage = .adding
            let outcome = await local.importDownload(file, from: origin, scratch: folder)
            imported(key, run, outcome)
        }
        tasks[key] = (run, task)
    }

    /// Stops a download, or clears one that failed.
    public func cancelDownload(of entry: OPDSEntry, in catalog: OPDSCatalog) {
        let key = CatalogEntryKey(catalogID: catalog.id, entryID: entry.id)
        tasks[key]?.task.cancel()
        tasks[key] = nil
        downloads[key] = nil
    }

    /// Whether `run` is still the download this entry has: not once it has
    /// been stopped, or stopped and started again.
    private func isCurrent(_ key: CatalogEntryKey, _ run: UUID) -> Bool { tasks[key]?.run == run }

    private func progressed(_ key: CatalogEntryKey, _ run: UUID, to fraction: Double) {
        guard isCurrent(key, run), case .downloading = downloads[key]?.stage else { return }
        downloads[key]?.stage = .downloading(fraction)
    }

    private func finished(_ key: CatalogEntryKey, _ run: UUID, failure: OPDSError) {
        guard isCurrent(key, run) else { return }
        tasks[key] = nil
        if failure == .cancelled {
            downloads[key] = nil
        } else {
            downloads[key]?.stage = .failed(CatalogCopy.downloadFailure(failure))
            IssaLog.info("catalog download failed", ["reason": String(describing: failure)])
        }
    }

    private func imported(_ key: CatalogEntryKey, _ run: UUID, _ outcome: LocalLibrary.DownloadedImport) {
        // A book found to be here already is worth knowing whoever asked.
        if case let .alreadyHere(uuid) = outcome { alreadyHere[key] = uuid }
        guard isCurrent(key, run) else { return }
        tasks[key] = nil
        switch outcome {
        case .added:
            // The book says where it came from; the list reads it from there.
            downloads[key] = nil
        case .alreadyHere:
            downloads[key] = nil
        case let .failed(error):
            downloads[key]?.stage = .failed(error.title)
        case .cancelled:
            downloads[key] = nil
        }
    }

    /// Waits for every download and its import to finish, for tests.
    func downloadsSettled() async {
        while let running = tasks.values.first {
            await running.task.value
            // One that was stopped has said nothing since; it is done all the same.
            if let key = tasks.first(where: { $0.value.run == running.run })?.key { tasks[key] = nil }
        }
    }
}

/// One entry of one catalog: what a download, and a book's memory of where
/// it came from, are keyed by. An entry's id alone is not enough; two
/// careless catalogs can both call their first book "1".
public struct CatalogEntryKey: Hashable, Sendable {
    public let catalogID: String
    public let entryID: String

    public init(catalogID: String, entryID: String) {
        self.catalogID = catalogID
        self.entryID = entryID
    }
}

/// A book on its way from a catalog.
public struct CatalogDownload: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        /// Arriving: 0...1, or nil until the catalog has said how much is coming.
        case downloading(Double?)
        /// Arrived, and with the importer: copied, checked, listed.
        case adding
        /// Did not arrive, or was refused, and why, in a few words.
        case failed(String)
    }

    public var title: String
    public var stage: Stage

    /// Still to finish, and so not to be started again.
    public var isActive: Bool {
        if case .failed = stage { return false }
        return true
    }
}

/// Decoded covers, a bounded number of them, least recently drawn out first.
private struct CoverMemory {
    private var images: [String: Image] = [:]
    private var recency: [String] = []
    private let limit = 150

    mutating func image(_ key: String) -> Image? {
        guard let hit = images[key] else { return nil }
        if let index = recency.firstIndex(of: key) { recency.remove(at: index) }
        recency.append(key)
        return hit
    }

    mutating func store(_ image: Image, at key: String) {
        images[key] = image
        recency.append(key)
        while images.count > limit, let oldest = recency.first {
            recency.removeFirst()
            images[oldest] = nil
        }
    }
}
#endif
