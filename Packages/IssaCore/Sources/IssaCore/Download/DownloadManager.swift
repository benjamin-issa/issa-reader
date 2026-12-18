import Foundation
import Observation
import os

/// How much room is left, asked the way each platform allows.
///
/// `volumeAvailableCapacityForImportantUsage` — which reports space the system
/// would free by purging caches, and is the honest number for a download the
/// user asked for — does not exist on tvOS or watchOS, where the plain
/// capacity is all there is.
public enum DiskSpace {
    public static func available(
        at url: URL = StorageRoot.url,
    ) -> Int64? {
        #if os(watchOS)
        // Not `volumeAvailableCapacity`, which is an `Int`: on an older Watch
        // (arm64_32) that is 32 bits, and cannot hold the 2 GiB or more a
        // Watch often has free. The file system's own number, read whole.
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
              let free = attributes[.systemFreeSize] as? NSNumber else { return nil }
        return free.int64Value
        #elseif os(tvOS)
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
              let capacity = values.volumeAvailableCapacity else { return nil }
        return Int64(capacity)
        #else
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        else { return nil }
        return values.volumeAvailableCapacityForImportantUsage
        #endif
    }
}

/// Downloads books, and keeps downloading them when the app is not running.
///
/// The previous implementation buffered a whole file through `Data` — a 79 MB
/// readaloud edition entirely resident in memory, with no progress, no cancel
/// and no way to start one deliberately. This streams to disk through a
/// background `URLSession`, so a download survives the app being suspended or
/// killed, and a five-hour audiobook costs no more memory than a page of text.
@Observable
@MainActor
public final class DownloadManager: NSObject {
    public enum State: Equatable, Sendable {
        case queued
        case downloading(fractionCompleted: Double, bytesWritten: Int64, totalBytes: Int64)
        case paused(fractionCompleted: Double)
        case finished
        case failed(String)

        public var fraction: Double {
            switch self {
            case .queued: 0
            case let .downloading(fraction, _, _): fraction
            case let .paused(fraction): fraction
            case .finished: 1
            case .failed: 0
            }
        }

        public var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }

        /// True when the total size is unknown, so a bar should be
        /// indeterminate rather than sitting at zero — which is indisputably
        /// what a stalled download also looks like.
        public var isIndeterminate: Bool {
            if case let .downloading(_, _, total) = self { return total <= 0 }
            return false
        }

        public var isActive: Bool {
            switch self {
            case .queued, .downloading: true
            default: false
            }
        }
    }

    /// Identifies one download: a book in one edition.
    public struct Job: Hashable, Sendable {
        public let bookUUID: String
        public let format: BookContentService.Format

        public init(bookUUID: String, format: BookContentService.Format) {
            self.bookUUID = bookUUID
            self.format = format
        }
    }

    public private(set) var states: [Job: State] = [:]
    /// Only download over Wi-Fi, but for a small book the reader asked for
    /// (`holdsForWiFi`). Honoured by the session, not merely by us.
    /// Set per request rather than on the session: a background session's
    /// configuration is copied at creation, so toggling it later would do
    /// nothing until the next launch.
    public var wifiOnly = false {
        didSet { UserDefaults.standard.set(wifiOnly, forKey: Self.wifiOnlyKey) }
    }

    /// The largest download of the reader's own that "Download over Wi-Fi
    /// only" still lets onto a metered connection: a plain ebook, or a short
    /// read-along. Holding back a multi-gigabyte read-along on cellular is
    /// the whole point of the switch; a small book is not worth blocking.
    public nonisolated static let meteredAllowance: Int64 = 20_000_000

    /// Whether "Download over Wi-Fi only" holds a download back from a
    /// metered connection. The one rule: the app's refusal and the
    /// transfer's own `allowsCellularAccess` both ask it, so a book the
    /// refusal lets through is never then left waiting by the transfer.
    ///
    /// Only what the reader asked for is let through, and only at a size the
    /// server stated and at `meteredAllowance` or under. Whatever is fetched
    /// for them — the hidden copies for Ask across a series, a book sent to
    /// the Watch — waits for Wi-Fi whatever its size: a reader who asked to
    /// spare their data did not ask for anything to be fetched for them on
    /// it. An unknown size is not a known-small one, and nor is a size of
    /// zero: either may be a read-along of hundreds of megabytes the server
    /// did not measure, so both count as large.
    public nonisolated static func holdsForWiFi(wifiOnly: Bool, expectedBytes: Int64?, readersOwn: Bool) -> Bool {
        guard wifiOnly else { return false }
        guard readersOwn, let expectedBytes, expectedBytes > 0 else { return true }
        return expectedBytes > meteredAllowance
    }

    /// `holdsForWiFi(wifiOnly:expectedBytes:readersOwn:)`, under this
    /// manager's own switch.
    public func holdsForWiFi(expectedBytes: Int64?, readersOwn: Bool) -> Bool {
        Self.holdsForWiFi(wifiOnly: wifiOnly, expectedBytes: expectedBytes, readersOwn: readersOwn)
    }

    public var onFinished: ((Job) -> Void)?
    /// Told when a transfer under way ends in failure: the server's answer,
    /// a refused file, an interruption the app did not ask for, or a session
    /// the daemon took away. Not for a pause or a cancel the app asked for,
    /// and not for a start refused before a transfer existed, which its
    /// caller sees in `state(for:)` when `start` returns.
    ///
    /// For a caller with something of its own to undo when a transfer does
    /// not arrive: the series' ebooks fetched on their own carry a mark that
    /// has to go with the transfer, or the next ebook of that book the reader
    /// asks for would land hidden.
    public var onFailed: ((Job) -> Void)?

    private static let wifiOnlyKey = "issa.downloads.wifiOnly"
    private var baseURL: URL
    private var tokens: any TokenProviding
    private let identifier: String
    /// How many times the session has been rebuilt after the daemon
    /// invalidated it unasked. Once: a repeat means the identifier is being
    /// fought over, and rebuilding again would only feed the fight.
    private var rebuilds = 0
    /// Nonisolated so the delegate can resolve a destination on its own queue:
    /// the temporary file is deleted the instant the callback returns, so the
    /// move cannot wait for a hop to the main actor.
    private nonisolated let destinationFor: @Sendable (Job) -> URL
    private let sessionConfiguration: URLSessionConfiguration?
    private var session: URLSession!
    private var tasks: [Job: URLSessionDownloadTask] = [:]
    private var resumeData: [Job: Data] = [:]
    /// Jobs the app itself paused.
    ///
    /// A pause cancels the task, and a cancellation is otherwise
    /// indistinguishable from the system killing a transfer — so without this
    /// the delegate had to ignore every cancellation, which left a killed
    /// download showing "downloading" forever with every button dead.
    private var pausing: Set<Job> = []
    /// How many pauses' own callbacks — the resume data a paused task hands
    /// back — have reached the main actor, fenced or not. Internal, for the
    /// tests that have to know a callback has come and gone before they can
    /// say what it left behind.
    private(set) var pauseCallbacksDelivered = 0
    /// Set when the session has been torn down, so late delegate callbacks from
    /// a superseded session cannot write state the app is no longer showing.
    ///
    /// Lock-backed rather than actor state because `didFinishDownloadingTo`
    /// must consult it synchronously on the session's own queue, before a file
    /// move that cannot wait for a hop to the main actor.
    private nonisolated let shutDownFlag = OSAllocatedUnfairLock(initialState: false)
    private nonisolated var isShutDown: Bool { shutDownFlag.withLock { $0 } }
    /// Which `stop()` a task belongs after. Stamped into every task's
    /// description; a callback whose stamp is older than the current value is
    /// from a transfer sign-out cancelled, and is ignored.
    ///
    /// Lock-backed for the same reason as `shutDownFlag`, and separate from it
    /// because `stop()` keeps the session. Sign-out deletes the Books folder
    /// right after `stop()` returns, and a transfer that finished as the
    /// cancel landed used to re-create it and move the signed-out account's
    /// book back in: the finished-file callback moves the file *before* it
    /// hops to the actor, and the only synchronous guard it had was the
    /// shut-down flag, which nothing in the app ever raised. The same late
    /// callbacks wrote `.failed` rows and resume data into the state `stop()`
    /// had just emptied, so the next account saw Retry rows for books it
    /// never asked for.
    ///
    /// A generation rather than a set of discarded jobs: the next account may
    /// start the very same job before the old transfer's cancellation has
    /// reported back, and a per-job marker cannot tell the two apart.
    ///
    /// `perJob` is the same idea at the scale of one download, and it is why
    /// this is a counter per job rather than a set of cancelled ones. `cancel`
    /// left the global generation alone — correctly, since every *other* live
    /// transfer is stamped with it and bumping it would strand them all — so a
    /// completion callback already in flight when a cancel landed still passed
    /// the fence, moved its file into the place the removal had just emptied,
    /// and fired `onFinished`, which put the book back on the shelf. This is
    /// the residual half of that fix: cancelling one job invalidates that job's
    /// stamp and nobody else's, and a restart of the same job takes the new
    /// number, so the old transfer and the new one are still told apart.
    ///
    /// Kept across launches, in `fenceStore`. The daemon keeps a task's stamp
    /// for as long as it keeps the task, and a transfer stamped in one process
    /// can finish — and be reported — in the next. Every launch used to begin
    /// again at nothing, so a transfer stamped after a sign-out, or after a
    /// cancel and a restart, that finished while the app was away was thrown
    /// out the moment the next launch heard of it: the system deleted the
    /// file, no row appeared, and the book offered "Download" again.
    private nonisolated let generation = OSAllocatedUnfairLock(initialState: Fence())

    /// Which `stop()` and which `cancel(_:)` a task belongs after.
    struct Fence: Sendable, Equatable {
        var global = 0
        var perJob: [Job: Int] = [:]
        /// Whether a stamp is judged at all.
        ///
        /// Armed once the numbers are known: loaded from `fenceStore`, or
        /// after this process's first `stop()` or `cancel(_:)`. Before that —
        /// the first launch after upgrading from a build that kept no fence —
        /// the last process's numbers are unknown, so no stamp can be shown
        /// stale, and any that decodes is taken. A transfer 1.3.0 stamped after
        /// a sign-out and finished while the app was away is the reader's book,
        /// and throwing it away is the worse of the two mistakes.
        var armed = false

        func epoch(for job: Job) -> Int { perJob[job] ?? 0 }

        /// Whether a task stamped this way is one this manager still wants.
        func admits(_ job: Job, generation: Int, epoch: Int) -> Bool {
            !armed || (global == generation && self.epoch(for: job) == epoch)
        }
    }

    /// Where the fence is kept between launches: `.standard` in the app, nil
    /// to keep it in memory only.
    private let fenceStore: UserDefaults?
    static let fenceKey = "issa.downloads.fence"

    /// The fence as it is kept: its two counters, each job named by the
    /// description a task for it carries before any stamp is added.
    private struct StoredFence: Codable {
        var global: Int
        var perJob: [String: Int]
    }

    /// The fence a previous launch left, armed; nil when none was kept.
    static func loadFence(from store: UserDefaults?) -> Fence? {
        guard let data = store?.data(forKey: fenceKey),
              let stored = try? JSONDecoder().decode(StoredFence.self, from: data)
        else { return nil }
        var perJob: [Job: Int] = [:]
        for (description, epoch) in stored.perJob {
            guard let job = decode(description) else { continue }
            perJob[job] = epoch
        }
        return Fence(global: stored.global, perJob: perJob, armed: true)
    }

    static func saveFence(_ fence: Fence, to store: UserDefaults?) {
        guard let store else { return }
        let stored = StoredFence(
            global: fence.global,
            perJob: Dictionary(uniqueKeysWithValues: fence.perJob.map { (encode($0.key), $0.value) }))
        guard let data = try? JSONEncoder().encode(stored) else { return }
        store.set(data, forKey: fenceKey)
    }

    /// Writes the fence down, so a transfer stamped from here on is judged by
    /// the same numbers in the next launch.
    private func keepFence() {
        Self.saveFence(generation.withLock { $0 }, to: fenceStore)
    }

    /// The stamp a task started now should carry.
    private nonisolated func currentStamp(for job: Job) -> (generation: Int, epoch: Int) {
        generation.withLock { ($0.global, $0.epoch(for: job)) }
    }

    /// The job a callback is for, or nil when the transfer was discarded.
    private nonisolated func liveJob(in task: URLSessionTask) -> Job? {
        guard let description = task.taskDescription,
              let (job, stamped, epoch) = Self.decodeStamped(description)
        else { return nil }
        let live = generation.withLock { $0.admits(job, generation: stamped, epoch: epoch) }
        return live ? job : nil
    }
    /// A job cancelled while `start(_:)` was still awaiting a token, before its
    /// task existed to be cancelled.
    ///
    /// `cancel(_:)` has nothing to act on in that window — `tasks[job]` is nil
    /// — so without this, cancelling did nothing at all: the task was created
    /// and resumed regardless once the await returned, and the transfer
    /// completed, moved its file into place and fired `onFinished` as though
    /// nobody had touched it. `states[job]` being cleared to nil hid it from
    /// the Downloads screen, but the download itself kept going.
    private var cancelledBeforeStart: Set<Job> = []
    /// Jobs `remake(_:)` is making again, from the moment it stops the old
    /// transfer until the new one is made.
    private var remaking: Set<Job> = []

    /// - Parameter fenceStore: where the fence is kept between launches. The
    ///   app's own defaults unless a caller — a test — wants it kept in
    ///   memory (nil) or somewhere of its own.
    public init(
        baseURL: URL,
        tokens: any TokenProviding,
        identifier: String = "com.benjaminissa.issareader.downloads",
        fenceStore: UserDefaults? = .standard,
        sessionConfiguration: URLSessionConfiguration? = nil,
        destinationFor: @escaping @Sendable (Job) -> URL,
    ) {
        self.baseURL = baseURL
        self.tokens = tokens
        self.identifier = identifier
        self.fenceStore = fenceStore
        self.sessionConfiguration = sessionConfiguration
        self.destinationFor = destinationFor
        super.init()

        wifiOnly = UserDefaults.standard.bool(forKey: Self.wifiOnlyKey)
        // Before the session exists: building it is what has the daemon
        // replay whatever finished while the app was away, and each of those
        // callbacks is judged by this.
        if let kept = Self.loadFence(from: fenceStore) {
            generation.withLock { $0 = kept }
        }
        session = makeSession()
    }

    private func makeSession() -> URLSession {
        if let sessionConfiguration {
            return URLSession(configuration: sessionConfiguration, delegate: self, delegateQueue: nil)
        }
        return URLSession(
            configuration: Self.backgroundConfiguration(identifier: identifier), delegate: self, delegateQueue: nil)
    }

    /// The background session's configuration, apart for its test.
    ///
    /// No cookie jar and no cache. A file is fetched with the bearer, and the
    /// server's answer refreshes the sign-in cookie as every authenticated
    /// answer does; with the system's jar it was written to disk outside the
    /// Keychain and outlived a sign-out. The files route streams without a
    /// redirect, so no transfer needs a cookie, and a book's bytes are never
    /// worth a second copy in the cache. As `ServerTransport` does for every
    /// other request, with what a background configuration allows.
    nonisolated static func backgroundConfiguration(identifier: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        // A book is worth finishing even if the reader locks the phone.
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        // Nor the shared credential store: a download signs itself with the
        // reader's token in its own header and never answers a challenge.
        configuration.urlCredentialStorage = nil
        return configuration
    }

    /// Points a live manager at a different server or credential.
    ///
    /// One background session per process, kept for the whole process. The
    /// daemon keys the session on its identifier, so invalidating one instance
    /// while another is built on the same identifier — which reconnecting did:
    /// the sign-in form's `connect` right after the launch's — invalidated the
    /// new one as well, and its first `downloadTask(with:)` raised
    /// `NSGenericException` and took the app down. Reconnecting now keeps the
    /// session and changes only what it is for. Requests read these at the
    /// moment they are built, so a transfer already in flight is unaffected.
    public func reconfigure(baseURL: URL, tokens: any TokenProviding) {
        self.baseURL = baseURL
        self.tokens = tokens
    }

    public func state(for job: Job) -> State? { states[job] }

    /// Whether a live task is currently tracked for this job. Internal, not
    /// public: nothing outside the module has a legitimate reason to ask, but
    /// it is what makes the cancel-during-start race actually verifiable —
    /// `states[job]` alone does not distinguish "the task was never created"
    /// from "it was, and is running unobserved".
    func hasTask(for job: Job) -> Bool { tasks[job] != nil }

    /// Whether resume data is held for this job. Internal, for tests.
    func hasResumeData(for job: Job) -> Bool { resumeData[job] != nil }

    /// The request a live task was built with. Internal, for the test that
    /// reconfigures a manager and needs to see which server it now asks.
    func request(for job: Job) -> URLRequest? { tasks[job]?.originalRequest }

    /// Whether this job's transfer is one Wi-Fi only barred from cellular
    /// that has not yet received a byte.
    ///
    /// What a build before 1.12.1 made of every download under the switch,
    /// a small book's included: on mobile data it waits for Wi-Fi however
    /// long the reader looks at "Starting…", and asking again only finds it
    /// under way. The app restarts one of these when the reader asks for a
    /// book `holdsForWiFi` now lets through. False when the system no longer
    /// says what the transfer was made with: left alone, it still finishes
    /// on the next Wi-Fi, as it always would have.
    public func isHeldOffCellular(_ job: Job) -> Bool {
        guard let task = tasks[job], task.countOfBytesReceived == 0,
              let request = task.originalRequest
        else { return false }
        return !request.allowsCellularAccess
    }

    /// The description a task started right now would carry. Internal, for
    /// tests that stand in for the session's own delegate callbacks: a stub
    /// task stamped by hand is a stub whose staleness is decided by the test
    /// rather than by the manager, which is how a fence can be proved by a test
    /// that never exercises it.
    func liveTaskDescription(for job: Job) -> String {
        let stamp = currentStamp(for: job)
        return Self.encode(job, generation: stamp.generation, epoch: stamp.epoch)
    }

    /// Everything not yet finished, for the Downloads screen.
    public var pending: [(job: Job, state: State)] {
        states.filter { $0.value != .finished }
            .map { (job: $0.key, state: $0.value) }
            .sorted { $0.job.bookUUID < $1.job.bookUUID }
    }

    /// Forgets a finished or failed download so its row leaves the screen.
    public func clear(_ job: Job) { states[job] = nil }

    /// Starts, or resumes, a download.
    ///
    /// - Parameters:
    ///   - expectedBytes: the size the server states, for the free-space
    ///     check and for Wi-Fi only's allowance.
    ///   - readersOwn: whether the reader asked for this download. Only
    ///     `AppModel.download` says so; everything fetched for them keeps
    ///     the default and, under Wi-Fi only, stays off cellular whatever
    ///     its size (`holdsForWiFi`).
    public func start(_ job: Job, expectedBytes: Int64? = nil, readersOwn: Bool = false) async {
        guard states[job]?.isActive != true else { return }

        if let expectedBytes,
           !Self.hasRoom(for: Self.bytesStillNeeded(expected: expectedBytes, resumeData: resumeData[job])) {
            states[job] = .failed("Not enough space on this device.")
            return
        }

        // Claim the job before the first await. Two callers arriving together —
        // the reader re-entering after a layout pass is the ordinary case —
        // would otherwise both pass the guard above while the token was being
        // fetched, and start two transfers for one file.
        states[job] = .queued
        cancelledBeforeStart.remove(job)

        // The fence as this call began, taken before the await below: a
        // `stop()` or `cancel(_:)` that lands while the token is fetched moves
        // it, and stamping afterwards would hand the transfer the *new*
        // numbers and admit it as live for an account that has gone.
        let stamp = currentStamp(for: job)

        var request = URLRequest(url: baseURL.appending(path: Endpoint.files(job.bookUUID)))
        request.url?.append(queryItems: [URLQueryItem(name: "format", value: job.format.rawValue)])
        if let token = await tokens.currentToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
        // The rule the app's refusal asks, so the two never disagree: a small
        // book the refusal let through, held off cellular here, sat at
        // "Starting…" on mobile data until the next Wi-Fi.
        request.allowsCellularAccess = !holdsForWiFi(expectedBytes: expectedBytes, readersOwn: readersOwn)

        // A cancel that arrived during the await above had no task to act on.
        // Honour it here, before a task is created and resumed for a transfer
        // the caller already asked to stop.
        if cancelledBeforeStart.remove(job) != nil { return }

        // A `stop()` clears `cancelledBeforeStart` along with everything else,
        // so it leaves no marker to find above. The fence is what it moved.
        guard currentStamp(for: job) == stamp else { return }

        // The session may have gone while the token was fetched — a sign-out,
        // or the daemon. Creating a task on an invalid session is not an
        // error but an `NSGenericException`, which no Swift code can catch.
        guard !isShutDown else {
            states[job] = .failed("Downloads are stopped. Tap to try again.")
            return
        }

        // Resuming from a partial transfer beats starting a 79 MB file again.
        let task = if let data = resumeData.removeValue(forKey: job) {
            session.downloadTask(withResumeData: data)
        } else {
            session.downloadTask(with: request)
        }
        task.taskDescription = Self.encode(job, generation: stamp.generation, epoch: stamp.epoch)
        tasks[job] = task
        task.resume()
    }

    /// A sentence worth showing someone.
    ///
    /// `localizedDescription` for `NSURLErrorUnknown` is literally "unknown
    /// error", which now that the reason is drawn beneath the button is a
    /// dead end printed on screen rather than a hint.
    nonisolated static func readableReason(for error: any Error) -> String {
        let error = error as NSError
        let described = error.localizedDescription
        guard error.code == NSURLErrorUnknown || described.isEmpty else { return described }
        return "The download could not start. Tap to try again."
    }

    public func pause(_ job: Job) {
        // `remake(_:)` is already stopping the transfer, for its resume data.
        // Moving the fence tells it not to start the new one, and to keep
        // the data for Resume.
        if remaking.contains(job) {
            generation.withLock {
                $0.perJob[job, default: 0] += 1
                $0.armed = true
            }
            keepFence()
            pausing.remove(job)
            if let state = states[job], state.isActive { states[job] = .paused(fractionCompleted: state.fraction) }
            return
        }
        guard let task = tasks[job] else {
            // A job is `.queued` from the moment it is asked for until its
            // first byte arrives — which for a request that 404s is never. With
            // no task handle to cancel this returned silently, so the button
            // offering to pause a waiting download did nothing at all.
            if states[job]?.isActive == true { states[job] = .paused(fractionCompleted: 0) }
            return
        }
        pausing.insert(job)
        let fraction = states[job]?.fraction ?? 0
        // The callback below arrives whenever the daemon gets to it. A cancel
        // (or a sign-out's stop) in the meantime advances this stamp, and what
        // the callback would write — `.paused` and the resume data — is then
        // for a download the reader has already thrown away: written anyway,
        // a cancelled row came back as "Paused", offering to resume it.
        let stamp = currentStamp(for: job)
        task.cancel { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                self.pauseCallbacksDelivered += 1
                guard self.currentStamp(for: job) == stamp else { return }
                if let data { self.resumeData[job] = data }
                self.states[job] = .paused(fractionCompleted: fraction)
                self.tasks[job] = nil
            }
        }
    }

    public func cancel(_ job: Job) {
        // Advanced before the cancel, on the lock the delegate reads, so a
        // completion callback already in flight finds itself stale however soon
        // it comes. `didFinishDownloadingTo` moves the file *before* it hops to
        // the actor — it has to, the temporary file is gone the moment it
        // returns — so this synchronous fence is the only thing standing
        // between a cancelled transfer and its file landing in the place a
        // removal has just emptied, with `onFinished` putting the book straight
        // back on the shelf. `stop()` does the same thing for every job at once.
        //
        // Per job, not global: every other live transfer carries the global
        // number, and bumping that here would strand all of them — their files
        // never moved into place and their rows never finished.
        generation.withLock {
            $0.perJob[job, default: 0] += 1
            $0.armed = true
        }
        keepFence()
        // No pause marker, and none left by a pause this cancel overtakes.
        // The epoch advanced above fences out the task's own cancellation, so
        // nothing would ever consume one — and a marker left behind made the
        // next download of the same job take a cancellation it did not ask
        // for, the system reclaiming the transfer, for a pause: its row froze
        // at "downloading" with no task ever coming to finish it. A pause's
        // own resume-data callback is fenced by the same epoch (see `pause`).
        pausing.remove(job)
        if let task = tasks[job] {
            task.cancel()
            tasks[job] = nil
        } else {
            // `start(_:)` may be mid-flight, still awaiting a token, with no
            // task yet to cancel. Mark the intent so it aborts when the await
            // returns, instead of resuming a task for a job the caller has
            // already asked to stop.
            cancelledBeforeStart.insert(job)
        }
        resumeData[job] = nil
        states[job] = nil
    }

    /// Ends this manager's session for good.
    ///
    /// A background session owns its identifier for the whole process, so a
    /// second one built on the same identifier makes the daemon hand the
    /// transfers to one owner and kill the other's — which is what cancelled
    /// downloads mid-flight. Nothing invalidated the old session, and the
    /// URLSession/delegate pair retains itself, so old managers leaked and went
    /// on mutating state nothing was reading.
    ///
    /// Cancels what is in flight rather than letting it finish: the callers
    /// are sign-out, where a transfer belongs to the account that just left,
    /// and a session kept alive by a transfer would still be attached to the
    /// identifier when the next sign-in builds a fresh one on it.
    public func shutDown() async {
        shutDownFlag.withLock { $0 = true }
        session.invalidateAndCancel()
    }

    /// Stops everything in flight and forgets it, keeping the session.
    ///
    /// Sign-out's teardown: the transfers belong to the account that just left,
    /// so they are cancelled and their rows cleared. What it deliberately does
    /// not do is invalidate the session — the daemon owns the identifier for
    /// the whole process, and a session invalidated here made the *next*
    /// sign-in's session invalid from birth, whose first `downloadTask(with:)`
    /// raised an uncatchable `NSGenericException`. The manager is kept and
    /// pointed at the new account by `reconfigure`.
    public func stop() {
        // Advanced before the cancel, on the lock the delegate reads, so the
        // callbacks the cancel provokes find themselves stale however soon
        // they come.
        // The per-job epochs go with it: every stamp is stale now on the global
        // number alone, and carrying them forward would leave the next account
        // starting each job at whatever count the last one happened to reach.
        generation.withLock { $0 = Fence(global: $0.global + 1, perJob: [:], armed: true) }
        keepFence()
        for task in tasks.values { task.cancel() }
        tasks = [:]
        resumeData = [:]
        pausing = []
        cancelledBeforeStart = []
        states = [:]
    }

    /// The daemon invalidated the session unasked.
    ///
    /// Everything it was carrying died with it. Rebuilt once, so the next tap
    /// on a row works; a second invalidation means the identifier is being
    /// contested and this manager stays down rather than joining in.
    private func sessionDidBecomeInvalid(_ error: (any Error)?) {
        let interrupted = Array(tasks.keys)
        for job in interrupted {
            states[job] = .failed("The download was interrupted. Tap to try again.")
        }
        tasks = [:]
        for job in interrupted { onFailed?(job) }
        guard rebuilds == 0 else {
            IssaLog.warning("download session invalidated again; staying down",
                            ["error": error.map { String(describing: $0) } ?? "none"])
            return
        }
        rebuilds += 1
        IssaLog.warning("download session invalidated; rebuilt",
                        ["error": error.map { String(describing: $0) } ?? "none"])
        session = makeSession()
        shutDownFlag.withLock { $0 = false }
    }

    /// Reattaches to whatever the system carried on with while the app was away.
    public func reattach() async {
        adopt(await session.tasks.2)
    }

    /// Makes a job's transfer again, in this session as it is now, from
    /// what it had received.
    ///
    /// A background transfer made while the app is in the background is
    /// made at the system's discretion, whatever the session says, and one
    /// made in a session that was discretionary stays so for as long as it
    /// lives; in practice either waits for the charger. Made again while the
    /// app is in front, it does not. The transfer is paused with its resume
    /// data, as the wearer's Pause does, and that data is what the new one
    /// starts from, as Resume does: nothing that had arrived is fetched
    /// again.
    ///
    /// The job is this call's while the old transfer lets go. A cancel or a
    /// stop meanwhile moves the job's fence and wins: nothing is started. A
    /// pause meanwhile does the same, and the resume data is kept for its
    /// Resume. A start meanwhile finds the job under way and leaves it here.
    ///
    /// - Returns: whether a new transfer was made. False for a job with no
    ///   transfer, or with one that is not under way.
    public func remake(_ job: Job) async -> Bool {
        guard let task = tasks[job], states[job]?.isActive == true, !remaking.contains(job) else { return false }
        remaking.insert(job)
        defer { remaking.remove(job) }
        let stamp = currentStamp(for: job)
        // Its own cancellation, reported before the fence below moves, is a
        // pause's and not a failure.
        pausing.insert(job)
        let data = await pauseForResumeData(task)
        guard currentStamp(for: job) == stamp else {
            // A cancel, a stop or a pause came first, and the old transfer is
            // gone. A pause keeps what had arrived, for its Resume.
            if tasks[job] === task { tasks[job] = nil }
            if let data, case .paused = states[job], tasks[job] == nil, resumeData[job] == nil {
                resumeData[job] = data
            }
            return false
        }
        // It finished, or failed, as it was stopped, and may have been asked
        // for again since: there is nothing here to make again.
        guard tasks[job] == nil || tasks[job] === task, let shown = states[job], shown.isActive else {
            pausing.remove(job)
            return false
        }
        // The old transfer's late callbacks are nobody's from here, as after
        // a cancel: its cancellation, reported once the new transfer exists,
        // would otherwise take the new one's handle away.
        generation.withLock {
            $0.perJob[job, default: 0] += 1
            $0.armed = true
        }
        keepFence()
        pausing.remove(job)
        tasks[job] = nil
        if let data { resumeData[job] = data }
        states[job] = nil
        await start(job)
        // Carried on from where it was, and drawn so until its first byte
        // says how far that is, rather than from nothing.
        if data != nil, tasks[job] != nil, states[job] == .queued { states[job] = shown }
        return tasks[job] != nil
    }

    /// How `remake(_:)` stops a transfer and has what it received. A
    /// variable so a test can stand in for the system's answer, and hold
    /// it back.
    var pauseForResumeData: (URLSessionDownloadTask) async -> Data? = { task in
        await withCheckedContinuation { continuation in
            task.cancel { data in continuation.resume(returning: data) }
        }
    }

    // MARK: - Woken for the session's events

    /// When the session last said it had no more events to deliver, with
    /// nobody yet waiting to hear it.
    ///
    /// Kept, because the two can come in either order. A launch for a
    /// finished transfer builds this manager first, and the session may have
    /// replayed everything and reported itself done before the code that was
    /// woken gets as far as waiting.
    private var backgroundEventsDeliveredAt: ContinuousClock.Instant?
    /// How long such a report stands. It is one launch's: the wait it is
    /// kept for begins moments after it, in the same wake. A report nobody
    /// waited on, from a launch hours back, must not end the wait of a later
    /// one before that launch's own transfers have been handed over. A
    /// variable so a test can make one old.
    var backgroundEventsReportLifetime: Duration = .seconds(30)
    /// The clock that lifetime is read on: one that keeps counting while the
    /// app is suspended, which is where a stale report's hours go. A
    /// variable so a test can move it.
    var backgroundEventsClock: () -> ContinuousClock.Instant = { ContinuousClock.now }
    /// Whoever is waiting to hear it, by a number of their own so that a wait
    /// cancelled early removes only itself.
    private var backgroundEventsWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var backgroundEventsWaiterID = 0

    /// Returns once the session has delivered everything it had for this
    /// launch: every finished transfer moved into place, every state written.
    ///
    /// For an app woken in the background because a transfer finished. On
    /// watchOS that is `.backgroundTask(.urlSession(identifier))`, and the
    /// system takes the closure's return to mean the app is done and may be
    /// suspended again; returning before the session has handed over its
    /// events leaves a finished book sitting in the system's staging folder
    /// until the next launch. So that closure awaits this.
    ///
    /// Returns at once if the session reported itself done moments ago, with
    /// nobody yet waiting. Returns, too, when the waiting task is cancelled,
    /// which is how the system says the time it allowed has run out.
    public func finishBackgroundEvents() async {
        if let reported = backgroundEventsDeliveredAt {
            // Spent either way: fresh, it ends this wait; stale, it is
            // nobody's.
            backgroundEventsDeliveredAt = nil
            if backgroundEventsClock() - reported <= backgroundEventsReportLifetime { return }
        }
        backgroundEventsWaiterID &+= 1
        let id = backgroundEventsWaiterID
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Cancelled before it could wait: there is nobody to resume it.
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    backgroundEventsWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.backgroundEventsWaiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    /// The session has delivered every event it was holding.
    ///
    /// Internal rather than private, so a test can say what the session
    /// would: it reports this only to a process the system woke for it.
    func backgroundEventsDidFinish() {
        guard !backgroundEventsWaiters.isEmpty else {
            backgroundEventsDeliveredAt = backgroundEventsClock()
            return
        }
        let waiters = backgroundEventsWaiters
        backgroundEventsWaiters = [:]
        for waiter in waiters.values { waiter.resume() }
    }

    /// How many are waiting on `finishBackgroundEvents()`. Internal, for the
    /// tests that have to know a wait has begun before they end it.
    var backgroundEventsWaiterCount: Int { backgroundEventsWaiters.count }

    /// Takes on the transfers the system carried on with, and stops the ones
    /// this manager has let go of since they started.
    ///
    /// Armed, a task's stamp is judged like any callback's: one stamped before
    /// a `stop()` or a `cancel(_:)` this manager knows of — in this launch or,
    /// through `fenceStore`, an earlier one — is cancelled, not adopted. Every
    /// task used to be re-stamped with the current numbers and adopted, which
    /// brought a job cancelled before this ran back to life: tracked, shown as
    /// downloading, and moved into the place its removal had just emptied.
    ///
    /// Unarmed, no stamp can be judged, so every task is re-stamped as this
    /// launch's own, as before; arming later then leaves it live.
    ///
    /// Internal rather than private for the tests, which hand it tasks
    /// carrying the stamps they mean to have judged.
    func adopt(_ running: [URLSessionDownloadTask]) {
        let fence = generation.withLock { $0 }
        for task in running {
            guard let description = task.taskDescription,
                  let (job, stamped, epoch) = Self.decodeStamped(description)
            else { continue }
            if fence.armed {
                guard fence.admits(job, generation: stamped, epoch: epoch) else {
                    // Its callbacks are stale already; this stops the transfer.
                    task.cancel()
                    continue
                }
            } else {
                task.taskDescription = Self.encode(
                    job, generation: fence.global, epoch: fence.epoch(for: job))
            }
            tasks[job] = task
            states[job] = .downloading(fractionCompleted: task.progress.fractionCompleted,
                                       bytesWritten: task.countOfBytesReceived,
                                       totalBytes: task.countOfBytesExpectedToReceive)
        }
    }

    /// What a transfer still has to write: the whole file less what the resume
    /// data says has arrived.
    ///
    /// The partial sits in the session's own staging folder on the same volume,
    /// so those bytes are already used. Asking for room for the whole file made
    /// a download that failed at 900 MB of 1 GB need 1.2 GB free to continue.
    /// Resume data that cannot be read counts for nothing held, which is the
    /// whole file, as before.
    nonisolated static func bytesStillNeeded(expected: Int64, resumeData: Data?) -> Int64 {
        guard let resumeData, let held = bytesReceived(inResumeData: resumeData) else { return expected }
        return max(0, expected - held)
    }

    /// `NSURLSessionResumeBytesReceived` from resume data, which is a property
    /// list or, from iOS 12, a keyed archive of one.
    nonisolated static func bytesReceived(inResumeData data: Data) -> Int64? {
        let key = "NSURLSessionResumeBytesReceived"
        var dictionary: [String: Any]?
        if let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) {
            unarchiver.requiresSecureCoding = false
            dictionary = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? [String: Any]
            unarchiver.finishDecoding()
        }
        if dictionary == nil {
            dictionary = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        }
        return (dictionary?[key] as? NSNumber)?.int64Value
    }

    /// Refuses a download that plainly will not fit, with a real number rather
    /// than a failure part-way through.
    nonisolated static func hasRoom(for bytes: Int64) -> Bool {
        guard let available = DiskSpace.available() else { return true }
        // Leave headroom: filling the disk exactly is its own failure.
        return available > bytes + 200_000_000
    }

    /// The task description, with the `stop()` generation and the `cancel(_:)`
    /// epoch it was started in.
    ///
    /// Both trailing fields are omitted when they are zero, which is where every
    /// process starts — so a task stamped by a build that knew nothing of either
    /// still decodes, which is what `reattach` depends on across an upgrade.
    nonisolated static func encode(_ job: Job, generation: Int = 0, epoch: Int = 0) -> String {
        let base = "\(job.bookUUID)|\(job.format.rawValue)"
        if epoch != 0 { return base + "|\(generation)|\(epoch)" }
        return generation == 0 ? base : base + "|\(generation)"
    }

    /// Nonisolated because the URLSession delegate callbacks arrive on the
    /// session's own queue and need to identify the job before hopping.
    nonisolated static func decode(_ description: String) -> Job? {
        decodeStamped(description)?.job
    }

    nonisolated static func decodeStamped(
        _ description: String,
    ) -> (job: Job, generation: Int, epoch: Int)? {
        let parts = description.split(separator: "|")
        guard (2 ... 4).contains(parts.count),
              let format = BookContentService.Format(rawValue: String(parts[1]))
        else { return nil }
        var generation = 0
        var epoch = 0
        if parts.count >= 3 {
            guard let stamped = Int(parts[2]) else { return nil }
            generation = stamped
        }
        if parts.count == 4 {
            guard let stamped = Int(parts[3]) else { return nil }
            epoch = stamped
        }
        return (Job(bookUUID: String(parts[0]), format: format), generation, epoch)
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    public nonisolated func urlSession(_ session: URLSession, didBecomeInvalidWithError error: (any Error)?) {
        // Flagged first, on this queue: from here on no task may be created on
        // the session, whoever invalidated it. `shutDown` set the flag
        // already; an invalidation it did not ask for is handled on the actor.
        let deliberate = shutDownFlag.withLock { flag -> Bool in
            let was = flag
            flag = true
            return was
        }
        guard !deliberate else { return }
        Task { @MainActor [weak self] in self?.sessionDidBecomeInvalid(error) }
    }

    /// Every event the session held for a background launch has been handed
    /// to the callbacks below.
    ///
    /// Hopped to the actor like each of them, and after them: this is called
    /// last, on the same serial queue, and a task made for the main actor is
    /// enqueued there as it is made. So by the time a waiter is resumed the
    /// finished transfers before it have written their states and called
    /// `onFinished`.
    public nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor [weak self] in self?.backgroundEventsDidFinish() }
    }

    public nonisolated func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64,
    ) {
        guard let job = liveJob(in: downloadTask) else { return }
        let fraction = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0
        Task { @MainActor [weak self] in
            // Judged again on arriving: a cancel, a stop, or a pause or
            // remake of the transfer can land between the report and here,
            // and a row written then would be for a transfer let go.
            guard let self, !self.isShutDown, self.liveJob(in: downloadTask) == job else { return }
            self.states[job] = DownloadManager.State.downloading(
                fractionCompleted: fraction,
                bytesWritten: totalBytesWritten,
                totalBytes: totalBytesExpectedToWrite,
            )
        }
    }

    public nonisolated func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL,
    ) {
        // Checked here, synchronously, not only in the main-actor hop below:
        // "sign out and delete downloads" removes the Books folder right after
        // stop() returns, and a transfer that outlived it would otherwise
        // re-create the folder and move the signed-out account's book into it.
        guard let job = liveJob(in: downloadTask), !isShutDown else { return }
        finishDownload(job: job, location: location, response: downloadTask.response)
    }

    /// Moves a finished transfer into place, or records why it was not.
    ///
    /// The temporary file is deleted the moment the delegate callback returns,
    /// so it has to be judged and moved here and now, synchronously, before
    /// hopping to the actor.
    ///
    /// A 2xx used to be enough. A proxy whose session lapsed, or a captive
    /// portal, answers the file route with a page and a 200, and that page was
    /// moved into place as the book — downloaded as far as every screen could
    /// tell, refused by the reader on every open, and never removed.
    /// `BookContentService.validateDownloadedFile` now has the last word; a
    /// file it refuses is left where it arrived, for the system to delete.
    ///
    /// Internal rather than private, so a test can hand it the response a
    /// transfer would have carried.
    nonisolated func finishDownload(job: Job, location: URL, response: URLResponse?) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var moveError: String?
        if !(200 ..< 300).contains(status) {
            moveError = "The server returned \(status)."
        } else if let refusal = BookContentService.validateDownloadedFile(
            at: location, format: job.format, mimeType: response?.mimeType)
        {
            IssaLog.warning("downloaded file refused", [
                "book": job.bookUUID, "format": job.format.rawValue,
                "type": response?.mimeType ?? "none",
            ])
            moveError = refusal
        } else {
            let destination = destinationFor(job)
            do {
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
            } catch {
                IssaLog.failure("move downloaded file", error,
                                ["to": destination.lastPathComponent])
                moveError = error.localizedDescription
            }
        }

        let failure = moveError
        Task { @MainActor [weak self] in
            guard let self, !self.isShutDown else { return }
            self.tasks[job] = nil
            self.pausing.remove(job)
            if let failure {
                self.states[job] = .failed(failure)
                self.onFailed?(job)
            } else {
                self.states[job] = .finished
                self.onFinished?(job)
            }
        }
    }

    public nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?,
    ) {
        guard let error, let job = liveJob(in: task) else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let message = Self.readableReason(for: error)
        let cancelled = (error as NSError).code == NSURLErrorCancelled

        Task { @MainActor [weak self] in
            // Judged again on arriving, as progress is. A remake's old
            // transfer reporting its cancellation once the new one exists
            // took the new one's handle away, and wrote it off as failed.
            guard let self, !self.isShutDown, self.liveJob(in: task) == job else { return }
            self.tasks[job] = nil
            if cancelled {
                // Only a cancellation we asked for is not a failure. Anything
                // else — the system reclaiming the transfer, a second session
                // taking the identifier — has to be reported, or the row sits
                // at "downloading" forever and every control on it is dead.
                //
                // Nothing is kept for our own cancellations: `pause` takes its
                // resume data from the cancel's own callback, and `cancel`
                // had just cleared it — this used to put it straight back.
                if self.pausing.remove(job) != nil { return }
                if let resume { self.resumeData[job] = resume }
                self.states[job] = .failed("The download was interrupted. Tap to try again.")
                self.onFailed?(job)
                return
            }
            if let resume { self.resumeData[job] = resume }
            self.states[job] = .failed(message)
            self.onFailed?(job)
        }
    }
}
