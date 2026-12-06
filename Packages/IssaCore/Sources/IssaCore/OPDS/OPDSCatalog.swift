import Foundation

/// A catalog the reader added: its name, its address, and whether it wants a
/// sign-in.
///
/// Everything about it that is kept on the device except the password, which
/// is in the Keychain under the catalog's `id` and nowhere else
/// (`CatalogStore`).
public struct OPDSCatalog: Codable, Identifiable, Hashable, Sendable {
    /// How the username and password reach a catalog that wants them.
    public enum SignInScheme: String, Codable, Hashable, Sendable {
        /// The server challenges (`WWW-Authenticate: Basic` or `Digest`) and
        /// the challenge is answered. Nearly every catalog.
        case challenge
        /// The server's 401 carries an OPDS Authentication Document offering
        /// Basic and no challenge header to answer, so the header is sent
        /// with each request to the catalog's own origin.
        case basicHeader
    }

    /// A fresh lowercase uuid per catalog: the Keychain account its password
    /// is under, and what a downloaded book remembers it came from.
    public let id: String
    /// What the list calls it. Filled in from the catalog's own title, and
    /// the reader's to change.
    public var name: String
    /// The catalog's first page, as it answered when it was added.
    public var url: URL
    public var addedAt: Date
    public var needsSignIn: Bool
    public var username: String?
    /// Nil for a catalog with no sign-in, and read as `.challenge` for one
    /// saved without it.
    public var signInScheme: SignInScheme?

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        url: URL,
        addedAt: Date = Date(),
        needsSignIn: Bool = false,
        username: String? = nil,
        signInScheme: SignInScheme? = nil,
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.addedAt = addedAt
        self.needsSignIn = needsSignIn
        self.username = username
        self.signInScheme = signInScheme
    }

    /// Where this catalog's sign-in may be sent, and nowhere else.
    public var origin: OPDSOrigin? { OPDSOrigin(url) }

    /// Whether the catalog is spoken to over plain `http://`.
    public var isCleartext: Bool { url.scheme?.lowercased() == "http" }

    /// The address a row shows, so two catalogs with one name can be told
    /// apart: the host and path, without the scheme or a query that may hold
    /// a key.
    public var displayAddress: String {
        guard let origin else { return url.absoluteString }
        let isDefault = origin.port == (origin.isEncrypted ? 443 : 80)
        let host = origin.host.contains(":") ? "[\(origin.host)]" : origin.host
        var path = url.path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        return host + (isDefault ? "" : ":\(origin.port)") + path
    }
}

/// The reader's catalogs, kept on this device.
///
/// A small JSON file under the app's storage root, and the passwords apart
/// from it, in the Keychain: through `TokenPersisting`, the same seam the
/// server's token goes through, so a test uses memory and the file never
/// holds a secret. Removing a catalog removes its password.
///
/// Synchronous, behind a lock: the list is a handful of rows, read once at
/// launch and written when the reader adds, renames or removes one.
public final class CatalogStore: @unchecked Sendable {
    /// `StorageRoot/Catalogs`.
    public static var defaultDirectory: URL { StorageRoot.directory("Catalogs") }

    /// More than any reader keeps, and a bound on what a damaged file can
    /// make the list draw.
    static let maximumCatalogs = 200

    private let file: URL
    private let secrets: any TokenPersisting
    private let lock = NSLock()
    private var cached: [OPDSCatalog]?

    /// - Parameters:
    ///   - directory: where `catalogs.json` goes; a test passes a temporary one.
    ///   - secrets: where passwords go: the Keychain in the apps.
    public init(directory: URL = CatalogStore.defaultDirectory, secrets: any TokenPersisting) {
        file = directory.appending(path: "catalogs.json")
        self.secrets = secrets
    }

    /// Every catalog, in the order added.
    public var catalogs: [OPDSCatalog] {
        lock.withLock { load() }
    }

    public func catalog(_ id: String) -> OPDSCatalog? {
        catalogs.first { $0.id == id }
    }

    /// Adds a catalog, with its password when it has one.
    ///
    /// The password first: a catalog listed as signed in with no password
    /// behind it would ask the reader for one they have just typed. A
    /// Keychain that refuses the write fails the add.
    ///
    /// - Returns: false when the password or the list could not be kept.
    @discardableResult
    public func add(_ catalog: OPDSCatalog, password: String? = nil) -> Bool {
        lock.withLock {
            if let password, !secrets.write(password, account: catalog.id) { return false }
            var all = load().filter { $0.id != catalog.id }
            all.append(catalog)
            guard save(all) else {
                if password != nil { secrets.delete(account: catalog.id) }
                return false
            }
            return true
        }
    }

    /// Replaces a catalog's record: a new name, or a sign-in that changed.
    @discardableResult
    public func update(_ catalog: OPDSCatalog) -> Bool {
        lock.withLock {
            var all = load()
            guard let index = all.firstIndex(where: { $0.id == catalog.id }) else { return false }
            all[index] = catalog
            return save(all)
        }
    }

    /// Takes a catalog off the list, and its password out of the Keychain.
    ///
    /// The password goes whether or not the list could be written: a
    /// catalog still listed without one asks for it again, which is right; a
    /// password kept for a catalog that is gone is a credential nothing shows
    /// and nothing would ever remove.
    @discardableResult
    public func remove(_ id: String) -> Bool {
        lock.withLock {
            let forgotten = secrets.delete(account: id)
            let all = load()
            guard all.contains(where: { $0.id == id }) else { return forgotten }
            return save(all.filter { $0.id != id }) && forgotten
        }
    }

    public func password(for id: String) -> String? {
        secrets.read(account: id)
    }

    /// Keeps a new password for a catalog already on the list.
    @discardableResult
    public func setPassword(_ password: String, for id: String) -> Bool {
        secrets.write(password, account: id)
    }

    // MARK: - The file

    /// Rows this build could not read, kept as they were and written back.
    /// A row a later build wrote in another shape must not be dropped by an
    /// older one saving the list: its password would stay in the Keychain
    /// with nothing left to show or remove it.
    private var unreadable: [[String: Any]] = []

    private func load() -> [OPDSCatalog] {
        if let cached { return cached }
        var found: [OPDSCatalog] = []
        var kept: [[String: Any]] = []
        if let data = try? Data(contentsOf: file),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rows = object["catalogs"] as? [Any] {
            var seen: Set<String> = []
            for case let row as [String: Any] in rows.prefix(Self.maximumCatalogs) {
                guard let rowData = try? JSONSerialization.data(withJSONObject: row),
                      let catalog = try? Self.decoder.decode(OPDSCatalog.self, from: rowData),
                      catalog.url.isWebLink
                else {
                    kept.append(row)
                    continue
                }
                if seen.insert(catalog.id).inserted { found.append(catalog) }
            }
        }
        unreadable = kept
        cached = found
        return found
    }

    private func save(_ catalogs: [OPDSCatalog]) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let rows: [Any] = try catalogs.map {
                try JSONSerialization.jsonObject(with: Self.encoder.encode($0))
            } + unreadable
            let data = try JSONSerialization.data(
                withJSONObject: ["version": 1, "catalogs": rows], options: [.sortedKeys])
            try data.write(to: file, options: .atomic)
            cached = catalogs
            return true
        } catch {
            IssaLog.failure("save catalogs", error)
            return false
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
