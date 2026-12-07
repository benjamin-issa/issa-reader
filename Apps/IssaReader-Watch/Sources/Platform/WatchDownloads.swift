import Foundation
import IssaCore
import IssaWatchCore

/// The Watch's downloads, as the app model sees them: by book, whoever asked.
///
/// Behind it in the app are two download managers. A fixture puts a table of
/// states behind it instead, so every download screen can be drawn without a
/// server.
@MainActor
protocol WatchDownloading: AnyObject {
    /// Called when a book's archive has been moved into place.
    var onFinished: ((String) -> Void)? { get set }
    /// Called once the transfers the system carried on with while the app
    /// was not running have been taken back on: from then, what is in
    /// flight is known.
    var onReattached: (() -> Void)? { get set }

    func state(for bookID: String) -> DownloadManager.State?
    /// Who asked for the book's download, where one is in hand or has failed.
    func origin(of bookID: String) -> StalledDownloads.Origin?
    /// The books with a download that is neither finished nor failed.
    var inFlight: Set<String> { get }
    /// The books whose download failed and has not been dealt with.
    var failed: [String: String] { get }

    func start(_ bookID: String, origin: StalledDownloads.Origin) async
    func pause(_ bookID: String)
    /// Stops a download and forgets it, with whatever part had arrived.
    func cancel(_ bookID: String)
    /// Stops everything: the account the transfers belonged to has gone.
    func stopAll()
    /// Points the downloads at a library.
    func use(server: URL)
    /// Waits for a background session to hand over what finished while the
    /// app was not running.
    func finishBackgroundEvents(for identifier: String) async
}

/// The two download managers.
///
/// **The wearer's**, for a book asked for on the Watch: started at once and
/// carried on while the Watch is locked. **The iPhone's**, for a book
/// switched on from the iPhone: discretionary, so the system fetches it when
/// it judges the moment is right, which in practice is on the charger. Both
/// are Wi-Fi only, by the request and not merely by this app's manners.
///
/// Each is a background session of its own, with its own identifier and its
/// own record of which transfers it has let go of, so neither can mistake the
/// other's transfer for a stale one of its own. Both are built when the app
/// is, signed in or not: a transfer can finish while the app is not running,
/// and the session has to exist before the system can hand it back.
@MainActor
final class WatchDownloadManagers: WatchDownloading {
    static let wearerIdentifier = "com.benjaminissa.issareader.watch.downloads"
    static let phoneIdentifier = "com.benjaminissa.issareader.watch.downloads.queued"

    var onFinished: ((String) -> Void)?
    var onReattached: (() -> Void)?

    private let wearer: DownloadManager
    private let phone: DownloadManager
    private let tokens: any TokenProviding

    /// - Parameters:
    ///   - server: the library last signed in to, or any address where there
    ///     is none: nothing is asked of it until a sign-in names the real one.
    ///   - tokens: the gate, which hands out the session's token while there
    ///     is a session and nothing once there is not.
    ///   - booksDirectory: where an archive is moved to when it lands.
    init(server: URL, tokens: any TokenProviding, booksDirectory: URL) {
        self.tokens = tokens
        let destination: @Sendable (DownloadManager.Job) -> URL = { job in
            BookContentService.localURL(in: booksDirectory, bookUUID: job.bookUUID, format: job.format)
        }
        wearer = DownloadManager(
            baseURL: server, tokens: tokens, identifier: Self.wearerIdentifier,
            fenceStore: UserDefaults(suiteName: "issa.watch.downloads.wearer"),
            destinationFor: destination)

        let configuration = URLSessionConfiguration.background(withIdentifier: Self.phoneIdentifier)
        configuration.sessionSendsLaunchEvents = true
        // The whole difference between the two: this one waits for the
        // system's own idea of a good moment.
        configuration.isDiscretionary = true
        phone = DownloadManager(
            baseURL: server, tokens: tokens, identifier: Self.phoneIdentifier,
            fenceStore: UserDefaults(suiteName: "issa.watch.downloads.phone"),
            sessionConfiguration: configuration, destinationFor: destination)

        for manager in [wearer, phone] {
            manager.wifiOnly = true
            manager.onFinished = { [weak self] job in self?.onFinished?(job.bookUUID) }
        }
        Task { [weak self, wearer, phone] in
            await wearer.reattach()
            await phone.reattach()
            self?.onReattached?()
        }
    }

    private static func job(_ bookID: String) -> DownloadManager.Job {
        DownloadManager.Job(bookUUID: bookID, format: .readaloud)
    }

    /// The manager holding a book's download, the wearer's first.
    private func manager(holding bookID: String) -> DownloadManager? {
        let job = Self.job(bookID)
        return [wearer, phone].first { $0.state(for: job) != nil }
    }

    func state(for bookID: String) -> DownloadManager.State? {
        manager(holding: bookID)?.state(for: Self.job(bookID))
    }

    func origin(of bookID: String) -> StalledDownloads.Origin? {
        guard let manager = manager(holding: bookID) else { return nil }
        return manager === wearer ? .wearer : .phone
    }

    var inFlight: Set<String> {
        var books = Set<String>()
        for manager in [wearer, phone] {
            for (job, state) in manager.states where job.format == .readaloud {
                switch state {
                case .queued, .downloading, .paused: books.insert(job.bookUUID)
                case .finished, .failed: break
                }
            }
        }
        return books
    }

    var failed: [String: String] {
        var books: [String: String] = [:]
        for manager in [phone, wearer] {
            for (job, state) in manager.states where job.format == .readaloud {
                if case let .failed(reason) = state { books[job.bookUUID] = reason }
            }
        }
        return books
    }

    func start(_ bookID: String, origin: StalledDownloads.Origin) async {
        let job = Self.job(bookID)
        let chosen = origin == .wearer ? wearer : phone
        let other = origin == .wearer ? phone : wearer
        // One transfer a book. The wearer asking for a book the iPhone had
        // queued means "now": the queued transfer is let go, and the book is
        // fetched by the manager that does not wait. The iPhone asking for a
        // book the wearer is already fetching changes nothing.
        if other.state(for: job) != nil {
            guard origin == .wearer else { return }
            other.cancel(job)
        }
        // No expected size: whether the book fits was decided before this
        // was called, by the Watch's own room check, with its own rules.
        await chosen.start(job)
    }

    func pause(_ bookID: String) {
        manager(holding: bookID)?.pause(Self.job(bookID))
    }

    func cancel(_ bookID: String) {
        let job = Self.job(bookID)
        for manager in [wearer, phone] where manager.state(for: job) != nil {
            manager.cancel(job)
        }
    }

    func stopAll() {
        wearer.stop()
        phone.stop()
    }

    func use(server: URL) {
        // The token stays the gate's, whoever is signed in.
        wearer.reconfigure(baseURL: server, tokens: tokens)
        phone.reconfigure(baseURL: server, tokens: tokens)
    }

    func finishBackgroundEvents(for identifier: String) async {
        switch identifier {
        case Self.wearerIdentifier: await wearer.finishBackgroundEvents()
        case Self.phoneIdentifier: await phone.finishBackgroundEvents()
        default: break
        }
    }
}
