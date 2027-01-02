import Foundation
import IssaCore
// For `SMILTimeline`: the listening resolver takes an overlay by name, so the
// type has to be spelled out here rather than inferred from a reader's.
import IssaEPUB
import IssaPlayback
// For `ReaderStyle`: a reader's stored type goes into its model at birth.
import IssaRender
// For `CustomFonts`: a removal has to take the publisher face the reader model
// extracted with it, and that directory is IssaUI's to name.
import IssaUI
import Observation
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Top-level app state: which server we are talking to, whether we are signed
/// in, and the catalogue once we are.
@Observable
@MainActor
public final class AppModel {
    public enum Phase: Equatable {
        /// Before anything has been decided. Distinct from `chooseServer`,
        /// which means "this reader has no server" — conflating the two forced
        /// the initial value to claim there was no server before anyone had
        /// looked, so the sign-in form was committed to the very first frame of
        /// every launch and flashed before the library replaced it.
        case launching
        case chooseServer
        case signingIn
        case ready
        /// The token expired mid-use. The server is remembered, so signing in
        /// again is one tap rather than retyping an address.
        case expired
    }

    public var phase: Phase = .launching
    public var serverAddress: String = ""
    public var session: Session?
    /// Rebuilt explicitly by whatever changes the catalogue, not from a
    /// `didSet`: a position write mutates one element, and the observer
    /// re-faceted and re-sorted the whole library on every debounced save —
    /// every two seconds while narrating. `recordPosition` recomputes only
    /// what a position can move.
    public var books: [Book] = []
    /// Books with at least one file on disk *and* not on their way off it.
    ///
    /// The download shelf and its count both need this for the whole library,
    /// and asking `isDownloaded` per book per format is a `stat` per format per
    /// book — thousands of syscalls in a scrolled frame.
    ///
    /// A removal waiting out its undo window is subtracted, because for those
    /// six seconds this set was the app's only answer to "is this on the
    /// device" and it was the wrong one. `DownloadsSection` filtered its own
    /// rows and nothing else did — so the shelf, the offline filter, CarPlay's
    /// catalogue and the reader all went on offering a file that was about to
    /// be deleted underneath them. In a car, in a tunnel, that is silence.
    ///
    /// Only when the pending removal is the book's *last* edition: it is keyed
    /// by book, and a book that has lost one of two has not left the device.
    ///
    /// Assigned the disk's answer every time the app comes forward, a car
    /// connects or a download ends, and nearly always to the set it already
    /// was; only a change is worth the rebuild, which regroups and re-sorts the
    /// whole catalogue on the main actor.
    public private(set) var downloadedUUIDs: Set<String> = [] {
        didSet {
            guard downloadedUUIDs != oldValue else { return }
            rebuildDerived()
        }
    }
    /// What the last directory read actually found, before the undo window is
    /// applied. The disk's own answer, kept so the window can be taken back
    /// without another read.
    private var downloadedOnDisk: Set<String> = []
    /// Books whose read-along or audiobook is on the device and staying there.
    ///
    /// The car's set. `downloadedUUIDs` holds a book as soon as any edition is
    /// here, and an ebook plays nothing: since the Ask sheet began fetching a
    /// series' ebooks in one tap, CarPlay's Downloaded shelf listed books it
    /// could only stream. From the same directory read as the set above, with
    /// the undo window applied per edition: a book whose read-along is inside
    /// the window leaves this set even while its ebook keeps it in that one.
    public private(set) var downloadedAudioUUIDs: Set<String> = []
    /// The disk's own answer behind `downloadedAudioUUIDs`, as
    /// `downloadedOnDisk` is behind `downloadedUUIDs`.
    private var downloadedAudioOnDisk: Set<String> = []
    /// Books whose ebook carries the mark of a copy fetched on its own for
    /// "Ask across a series" (`BookContentService.seriesHiddenMarkerURL`): on
    /// its way, or on the device.
    ///
    /// Observed, and what every per-job question asks (`transferState(for:)`,
    /// `downloadsPending`): a hidden fetch is no transfer the reader started,
    /// and is drawn nowhere but the Downloads screen. A mark taken away — the
    /// reader wanting the ebook — makes the same transfer theirs at once.
    public internal(set) var seriesHiddenMarks: Set<String> = []
    /// Of those, the books whose ebook is on the device: the hidden copies.
    public internal(set) var seriesHiddenEbooks: Set<String> = []
    /// Books whose only file is such a copy. In `downloadedOnDisk`, because
    /// the file is on the disk and what is derived from it goes with it, and
    /// out of `downloadedUUIDs`, because the reader did not download it.
    private var hiddenOnlyOnDisk: Set<String> = []
    /// Books with an edition carrying text on the disk, hidden copies
    /// included: what the series' rules count as already on the device.
    private(set) var textOnDisk: Set<String> = []
    /// Bumped every time the app has reason to think the Books directory has
    /// changed, for the screens that walk it themselves.
    ///
    /// Those screens keyed their scans on collection *counts*, and a count
    /// cannot see the change that matters most here: removing one edition of a
    /// two-edition book leaves `downloadedUUIDs` — which is keyed by book —
    /// exactly equal, and the transfer list never held it. So the row kept its
    /// old size, the header kept its old total, and nothing re-ran until some
    /// unrelated number happened to move. On the Apple TV, which has no undo
    /// window either, nothing ever did.
    ///
    /// A counter rather than a richer key because the question is "has the disk
    /// changed", and the only honest answer to that is from the code that
    /// changed it. `refreshDownloadedSet` is called on exactly those occasions
    /// — a finish, a removal, a cancel, a sign-in, the app coming forward, a car
    /// connecting — and on no render path, so bumping it there is bounded.
    public private(set) var downloadsRevision = 0
    /// The shelves this server defines. Fetched once per sign-in; an admin can
    /// add their own beyond the default To read / Reading / Read.
    public var statuses: [Status] = []
    /// What this user thinks of each book — stars, category scores, review —
    /// keyed by book, kept alongside the catalogue so the library and detail
    /// screens agree without extra requests.
    public var ratings: [String: PersonalRating] = [:]
    /// The categories this user scores books in, on a server that has them.
    /// They are chosen on Storyteller's website.
    public internal(set) var ratingDimensions: [RatingDimension]?
    /// This user's shelves, on a server that has them.
    public let shelves = ShelfModel()
    /// The parts of a rating changed and not yet in the queue, by book. See
    /// `setPersonalRating`.
    @ObservationIgnored private var ratingChanges: [String: Set<PersonalRating.Field>] = [:]
    public var loadError: String?
    /// The last catalogue to arrive: whose it was, by its account's generation,
    /// and how many of the rows it listed could not be read. Nil until one has
    /// this launch, and again after a refresh that failed. By generation so
    /// that leaving an account withdraws it with no reset to forget.
    private var lastCatalogue: (generation: Int, unreadable: Int)?

    /// How many books the server listed that this client could not read.
    /// The shelf says so (`UnreadableBooksNotice`): a kept copy looks like any
    /// other book, and on a first sync there is no copy to show.
    public var unreadableBookCount: Int {
        guard let lastCatalogue, lastCatalogue.generation == catalogueGeneration else { return 0 }
        return lastCatalogue.unreadable
    }

    /// Whether this device can say what is *not* in the library.
    ///
    /// Absent from `books` is not the same claim as gone from the server: a
    /// launch shows what was cached, a failed refresh goes on showing it, and
    /// a catalogue with a row it could not read may have left out a book the
    /// reader still owns, with no copy here to stand in for it. So this asks
    /// for a whole catalogue, this launch, for this account. Nothing that
    /// offers to delete a file for having no book behind it may run on less.
    public var knowsWholeLibrary: Bool {
        !books.isEmpty && loadError == nil && lastCatalogue?.generation == catalogueGeneration
            && lastCatalogue?.unreadable == 0
    }

    /// What a shelf with no books to show has to say about why.
    public enum LibraryLoad: Equatable {
        case loading
        case failed(String)
        /// Nothing is on its way and nothing went wrong, so an empty shelf is
        /// really empty, or there are books to show.
        case settled
    }

    /// One answer for every shelf (`LibraryLoadOverlay`). Each used to work it
    /// out for itself, and two of them forgot the spinner.
    public var libraryLoad: LibraryLoad {
        guard books.isEmpty else { return .settled }
        if isLoadingLibrary { return .loading }
        if let loadError { return .failed(loadError) }
        return .settled
    }
    /// Whether a library refresh is in flight for the account signed in now.
    ///
    /// A count rather than a flag. The flag was set by every refresh and
    /// cleared by whichever finished first, so with two in flight — a pull to
    /// refresh during the launch's own, or a departed account's slow request
    /// still out when the arriving account's refresh began — the first to
    /// come back took the spinner down while the other was still fetching,
    /// and the arriving account was shown "No books yet" over a library on
    /// its way.
    public var isLoadingLibrary: Bool { libraryRefreshesInFlight > 0 }
    /// The refreshes `isLoadingLibrary` counts: each is counted in for the
    /// account it fetches for, and out only while that account is still the
    /// one signed in. An account's exit starts the count again from nothing
    /// (`leaveAccount`), so a departed account's refresh coming back later
    /// takes nothing off the arriving account's.
    private(set) var libraryRefreshesInFlight = 0

    /// Derived rails, computed from the single catalogue fetch.
    ///
    /// Still a computed property for its remaining callers (CarPlay, the tvOS
    /// library); the library screen reads the memoised values below instead,
    /// because it used to allocate one of these twice per body.
    public var derivation: LibraryDerivation { LibraryDerivation(books: books) }

    /// Shelf and tag counts for the library header. Rebuilt when the catalogue
    /// or the downloaded set changes, never in a view body.
    public private(set) var facets: LibraryFacets = .empty
    /// The Browse screen's rails. Rebuilt with the facets: a series, a tag
    /// or an arrival date cannot change with a page turn.
    public private(set) var rails: LibraryRails = .empty
    /// The Reading tab. Rebuilt whenever a position moves, because the
    /// Continue book and the order beneath it are what a position moves.
    public private(set) var readingHome: ReadingHome = .empty

    private let keychain: any TokenPersisting
    /// Where sign-out's broadcast goes. `.default` in the app; a test's own, so
    /// one suite's sign-out cannot clear another suite's state.
    private let notificationCentre: NotificationCenter
    /// The on-device catalogue. Present as soon as a server is chosen, so the
    /// shelf is populated before any request is made.
    public private(set) var store: LibraryStore?
    private var mutations: MutationQueue?
    public let reachability = Reachability()
    /// Where the reader has been in each book, and the way back.
    @ObservationIgnored private(set) lazy var history = BookHistory(app: self)
    private var listeningProgressTask: Task<Void, Never>?
    /// Whether the fifteen-second position writer is armed.
    ///
    /// Internal rather than private for the same reason as `keepsScreenAwake`:
    /// a writer nothing re-arms is an hour of listening written nowhere, and
    /// the paths that drop one — a hand-off that failed, a stop, a start — are
    /// indistinguishable from outside unless the model can be asked.
    var isWritingListeningPosition: Bool { listeningProgressTask != nil }
    /// Whether a connect, or the taking of a cleartext offer, is under way.
    /// Readable so the sign-in forms can show it and hold their buttons off:
    /// a second press meanwhile reached `connect`, which returned at once, and
    /// went on to start a sign-in against whatever address was there.
    public private(set) var isConnecting = false
    /// The session `connect` built whose stored token the server has not yet
    /// been asked about. Nothing queued goes out with it until it has been
    /// (`drainPendingWrites`); an identity route that hears `.signedIn` and
    /// has made the hand-over lets it go (`identified`).
    private weak var unidentifiedSession: Session?
    /// The session of the server `connect` is leaving, for the window between
    /// that exit and the new session being installed (`refreshLibrary`).
    private weak var departingSession: Session?
    /// Streams books to disk in the background. Created with the session, since
    /// it needs the server URL and the bearer token.
    public private(set) var downloads: DownloadManager?
    /// Whether the transfers the system carried on with while the app was
    /// away have been taken back (`DownloadManager.reattach`). Until then a
    /// hidden fetch on its way looks like a mark with nothing behind it, and
    /// is neither swept nor started a second time.
    @ObservationIgnored var downloadsReattached = false
    /// The earlier books waiting to be fetched, hidden, for "Ask across a
    /// series", oldest plan first and nearest book first within one. A book
    /// stays here from the plan until its copy lands or is given up: held
    /// for Wi-Fi, failed and waiting to be tried again, or on its way.
    ///
    /// Kept between launches (`seriesEbookStore`), so a fetch held for Wi-Fi
    /// or interrupted is tried again after a relaunch. Observed, for the Ask
    /// sheet's card, which does not offer a book waiting here, and for the
    /// Downloads screen, which lists it.
    public internal(set) var seriesEbookQueue: [String] = [] {
        didSet {
            guard seriesEbookQueue != oldValue else { return }
            seriesEbookStore?.set(seriesEbookQueue, forKey: Self.seriesEbookQueueKey)
            // A book that leaves the queue, whatever for, takes its count of
            // failed tries with it: planned again, it starts afresh.
            if seriesEbookFailures.keys.contains(where: { !seriesEbookQueue.contains($0) }) {
                seriesEbookFailures = seriesEbookFailures.filter { seriesEbookQueue.contains($0.key) }
            }
        }
    }
    /// Where the queue is kept: `.standard` in the app, a suite of a test's
    /// own or nil in a test.
    @ObservationIgnored var seriesEbookStore: UserDefaults? = .standard
    nonisolated static let seriesEbookQueueKey = "issa.ask.seriesHiddenPending"
    /// How many times each queued book's hidden fetch has failed, kept with
    /// the queue so a relaunch does not start the count again
    /// (`seriesFetchFailed`). A hold for Wi-Fi is not a failure.
    @ObservationIgnored var seriesEbookFailures: [String: Int] = [:] {
        didSet {
            guard seriesEbookFailures != oldValue else { return }
            seriesEbookStore?.set(seriesEbookFailures, forKey: Self.seriesEbookFailuresKey)
        }
    }
    nonisolated static let seriesEbookFailuresKey = "issa.ask.seriesHiddenFailures"
    /// The tries a hidden fetch has before its book leaves the queue. A server
    /// that answers 404 or 500 for one ebook, or serves a file that will not
    /// open, would otherwise be asked again on every return to the app.
    nonisolated static let seriesEbookAttempts = 3
    /// Books that landed, visibly, while the server had not yet said whose
    /// session this is, so the series' gate could not open for them.
    ///
    /// A launch is handed the transfers that finished while the app was away
    /// as soon as the download manager exists, which is before the stored
    /// session has been identified; those landings are planned once it has
    /// been (`seriesSessionIdentified`), after any hand-over to another
    /// account has emptied this. Kept where the queue is, in case this launch
    /// ends before then; gone with the account (`leaveAccount`).
    @ObservationIgnored var seriesLandingsAwaitingIdentity: [String] = [] {
        didSet {
            guard seriesLandingsAwaitingIdentity != oldValue else { return }
            seriesEbookStore?.set(seriesLandingsAwaitingIdentity, forKey: Self.seriesLandingsAwaitingIdentityKey)
        }
    }
    nonisolated static let seriesLandingsAwaitingIdentityKey = "issa.ask.seriesLandingsAwaitingSignIn"
    /// Whether a step of the queue is under way, so two triggers cannot start
    /// two fetches.
    @ObservationIgnored var seriesEbookAdvancing = false
    /// Set when a fetch fails, so the queue waits for the next time the app is
    /// in front on an allowed network rather than trying the rest at once.
    @ObservationIgnored var seriesEbookPaused = false
    /// Whether this much more fits with the headroom `DownloadManager` keeps.
    /// A seam: nothing else can make a simulator's disk full.
    @ObservationIgnored var hasRoomForSeriesEbook: (Int64) -> Bool = { bytes in
        DiskSpace.available().map { $0 > bytes + 200_000_000 } ?? true
    }
    #if !os(tvOS)
    /// What "Ask across a series" needs from outside the model — the
    /// settings, the Ask machinery, the reader's own books — handed over at
    /// launch (`SeriesEbookWiring`). Nil in a test that does not set it, and
    /// then nothing is ever fetched on its own.
    @ObservationIgnored var seriesEbooks: SeriesEbookContext?
    /// Stands in for "signed in, and allowed to download" when set. A test
    /// seam, as `meteredNetworkOverride` is: nothing short of a server's
    /// identity answer puts a session in `.signedIn`.
    @ObservationIgnored var seriesMayDownloadOverride: Bool?
    #endif
    /// Queued writes still waiting for a connection, for the sync row.
    public private(set) var pendingWrites = 0

    /// `notificationCentre` is injectable for one reason: sign-out broadcasts a
    /// process-wide notification, and `PlaybackSettings` and `AskCoordinator`
    /// both observe it on the default centre with `object: nil` — neither is
    /// owned by an `AppModel`, which is why the message is a notification at
    /// all. swift-testing runs suites in parallel, so a test that signs out
    /// reached into unrelated suites and cleared their per-book styles, their
    /// volume trims and their whole question index mid-run. That is a plausible
    /// cause of `swift test` failing once with a single issue and passing on an
    /// identical re-run. A test hands over a centre of its own, and the message
    /// is then scoped to the instance under test without being weakened: it is
    /// still posted, and still assertable.
    public init(
        keychain: any TokenPersisting = KeychainStorage(),
        notificationCentre: NotificationCenter = .default,
    ) {
        self.keychain = keychain
        self.notificationCentre = notificationCentre
        InstallMarker.settle(keychain)
        // What a Storyteller 3 server is told saved a place: an iPad runs the
        // iPhone's app, and is not one.
        ProgressDevice.named(LocalDevice.noun)
        serverAddress = UserDefaults.standard.string(forKey: Self.lastServerKey) ?? ""
        reachability.onBecameOnline = { [weak self] in
            Task { await self?.cameBackOnline() }
        }
        // A property initialiser does not fire `didSet`, so without this the
        // first frame renders empty facets and an unarranged shelf.
        rebuildDerived()
        watchMetering()
    }

    nonisolated static let lastServerKey = InstallMarker.lastServerKey

    /// A sentence a person can act on, with the recovery hint appended.
    static func message(for error: any Error) -> String {
        guard let described = (error as? LocalizedError)?.errorDescription else {
            return "Something went wrong."
        }
        let hint = (error as? LocalizedError)?.recoverySuggestion
        return [described, hint].compactMap { $0 }.joined(separator: " ")
    }

    /// Accepts what a person would actually type — "storyteller.home.arpa",
    /// "192.168.1.10:8001", or a full URL — and produces a usable base URL.
    /// Which candidate actually has a Storyteller behind it.
    ///
    /// A short, unauthenticated probe rather than a full connect: building a
    /// session, a background download session and a store for an address that
    /// turns out to be wrong is expensive and leaves debris. `server/public` is
    /// the one endpoint that answers without a token.
    ///
    /// The timeout is the point. Connecting to a port with nothing listening
    /// does not fail fast — it hangs — and the sign-in screen has nothing to
    /// say while it does.
    ///
    /// - Parameter probesAlone: whether a lone candidate is probed too. An
    ///   address with its scheme typed has only one, and handing it back
    ///   unprobed is right for the address already stored — it opens offline —
    ///   and wrong for a new one, which a typo would otherwise replace the
    ///   working server with.
    static func firstReachable(
        of candidates: [URL], timeout: TimeInterval = 6, probesAlone: Bool = false,
        through transport: URLSession? = nil,
    ) async -> Reached? {
        guard candidates.count > 1 || probesAlone else {
            return candidates.first.map { Reached(asked: $0, url: $0) }
        }
        for candidate in candidates {
            // Any answer from 200 to 499 means something is listening and
            // speaking HTTP; an unauthenticated probe may legitimately be
            // refused.
            let heard = await probeOutcome(candidate, timeout: timeout, through: transport)
            if heard.isReachable { return Reached(asked: candidate, url: heard.movedTo ?? candidate) }
        }
        // Nothing answered, so no candidate is known to be the server: none is
        // handed back to be stored as though it were.
        return nil
    }

    /// The candidate that answered, and the address to use for it: itself, or
    /// the HTTPS one it leads to (`ServerAddress.movedToHTTPS`).
    struct Reached: Equatable {
        let asked: URL
        let url: URL
    }

    /// One unauthenticated `server/public` probe, and what it heard.
    ///
    /// No token and no cookie go with it: an ephemeral session of its own,
    /// with no cookie store and no credential store. The cleartext rescue
    /// sends this, and only this, to a plain-HTTP address before the reader
    /// has said yes to it.
    nonisolated static func probeOutcome(
        _ url: URL, timeout: TimeInterval, followsRedirects: Bool = true, through transport: URLSession? = nil,
    ) async -> ServerProbe {
        await ServerProbe.probe(url, timeout: timeout, followsRedirects: followsRedirects, through: transport)
    }

    /// What `connect` says when no candidate answered, naming every address
    /// it tried: a bare host is tried over HTTPS and then over HTTP.
    static func unreachableMessage(for candidates: [URL]) -> String {
        let tried = candidates.map(\.absoluteString).joined(separator: " or ")
        return "Couldn't reach a Storyteller server at \(tried). Check the address, and that you're on the same network as the server."
    }

    /// Every address worth trying for what someone typed. See `ServerAddress`.
    static func candidateServerURLs(for input: String) -> [URL] {
        ServerAddress.candidates(for: input)
    }

    public static func normalizeServerURL(_ input: String) -> URL? {
        ServerAddress.normalize(input)
    }

    /// The launch restore, started rather than awaited.
    ///
    /// Deliberately not bound to any view's lifetime, and that is the whole
    /// point. `restoreIfPossible` moves `phase` — `connect` sets `.signingIn`
    /// — and on the Mac and the television that phase change swaps the branch
    /// of the root `switch` the calling `.task` was attached to. SwiftUI tears
    /// the old branch down, the `.task` is cancelled, and the restore is
    /// killed by the very state change it just made. The reader then saw three
    /// `/api/v2/user` requests fail with `-999 cancelled` inside 153ms — both
    /// backoffs skipped, because a cancelled `Task.sleep` returns at once — and
    /// was told "Couldn't reach your server", a network diagnosis for an app
    /// that had hung up on itself.
    ///
    /// The phone never had this: `AppServices` already starts the restore in an
    /// unstructured `Task`. This gives the other two platforms the same thing.
    ///
    /// Once per launch. The guard also retires the accidental second attempt —
    /// the sign-in branch's own `.task` re-firing — that had been quietly
    /// papering over the first one being killed.
    public func startRestore() {
        guard restoreTask == nil else { return }
        restoreTask = Task { [weak self] in await self?.restoreIfPossible() }
    }

    /// Held so `startRestore` can tell "already ran" from "never ran". Never
    /// cancelled: nothing should ever cancel the launch restore, which is the
    /// bug this exists to close.
    private var restoreTask: Task<Void, Never>?


    /// Reconnects to the last server on launch when a token is already stored,
    /// so a returning reader lands in their library rather than on a form.
    public func restoreIfPossible() async {
        guard !serverAddress.isEmpty, phase == .launching || phase == .chooseServer else {
            // Nothing stored: this really is a first run, so stop holding the
            // launch state and show the form.
            if phase == .launching { phase = .chooseServer }
            return
        }
        await connect(to: serverAddress)
    }

    /// A plain-HTTP address the reader may choose to sign in at, because the
    /// stored `https` one gave no answer and a sign-in is saved under the HTTP
    /// one (`CleartextRescue.offer`). The sign-in form shows it with a button
    /// of its own, and nothing carrying a credential goes to that address
    /// until the button is pressed (`acceptCleartextOffer`).
    public private(set) var cleartextOffer: CleartextRescue?

    /// Test seams, nil in the app. `serverProbe` stands in for the rescue's
    /// two probes, which `connect` sends through a session of their own that
    /// no stub can reach; `sessionTransport` for the transport of the session
    /// `connect` builds, which is otherwise `ServerTransport.shared`, and of
    /// the probes that ask which address to build it for.
    var serverProbe: (@Sendable (URL) async -> ServerProbe)?
    var sessionTransport: URLSession?

    public func connect(to address: String) async {
        // Re-entrancy guard. Two overlapping connects each built a Session and
        // a DownloadManager, and two background sessions cannot share one
        // identifier: the daemon hands the transfers to one and kills the
        // other's copies, which is what stalled downloads.
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }

        // Cleared up front. Without this a failed connect to a *new* address
        // left the previous attempt's sentence on screen beside the previous
        // server's name, so the chooser described a server the reader had just
        // moved away from. An offer belongs to the attempt that made it.
        loadError = nil
        cleartextOffer = nil
        let candidates = Self.candidateServerURLs(for: address)
        guard !candidates.isEmpty else {
            loadError = "That doesn't look like a server address."
            // `.chooseServer`, not left at `.launching`. Both of these returns
            // used to leave the phase where it started, and the launch path
            // renders that as a bare `Palette.paper` with no content and no
            // controls — so a stored address this cannot parse gave a blank app
            // on every launch, with the reason written to a `loadError` only
            // the library screen displays. Uninstalling was the way out.
            if phase == .launching { phase = .chooseServer }
            return
        }
        // An address different from the stored one is adopted only after
        // something answered at it, even when it is the only candidate.
        let sameAsStored = address.trimmingCharacters(in: .whitespacesAndNewlines)
            == serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        // A device an earlier build locked out: the stored address was turned
        // from a bare host into `https://host` while the server was off, and
        // the sign-in is under the plain-HTTP address it really answers at.
        // That is offered, never taken: the reader is shown both addresses and
        // a button that says "not encrypted", and nothing is signed in, sent
        // with a token or stored until it is pressed. A healthy device stops
        // at the first of the offer's checks that need no network.
        // Not following redirects: a redirect from the HTTPS address is an
        // answer, and followed to somewhere unreachable it read as silence.
        let probe: @Sendable (URL) async -> ServerProbe = serverProbe
            ?? { await AppModel.probeOutcome($0, timeout: 6, followsRedirects: false) }
        // The account record every sign-in leaves under its server's URL, and
        // which a sign-out keeps: a device that has one for the HTTPS address
        // has been signed in there, so it is not the locked-out device.
        let signedInBefore: @Sendable (URL) -> Bool = {
            UserDefaults.standard.string(forKey: AppModel.accountKey(for: $0)) != nil
        }
        if let offer = await CleartextRescue.offer(
            connecting: address, stored: serverAddress, keychain: keychain,
            signedInBefore: signedInBefore, probe: probe)
        {
            IssaLog.warning("stored https address gave no answer; offering the saved sign-in over cleartext HTTP", [
                "tried": offer.tried.absoluteString, "offered": offer.offered.absoluteString,
            ])
            cleartextOffer = offer
            // As an error too, so every form's "only when the connect
            // succeeded" check stops here rather than starting a sign-in
            // against the address that did not answer.
            loadError = offer.message(device: LocalDevice.noun)
            // The form, which is where the offer is: not the launch's blank
            // paper, nor the expired notice, which has no room for it.
            if phase != .ready { phase = .chooseServer }
            return
        }
        let answered = await Self.firstReachable(
            of: candidates, probesAlone: !sameAsStored, through: sessionTransport)
        // With no answer, the server the stored sign-in belongs to is still the
        // one to show the shelf of: a launch away from the network, or with the
        // server off, opens the library kept for it. Which candidate that is,
        // the keychain knows — its token is filed under the address it was
        // connected at, which for a bare host that answered only over HTTP is
        // not the first candidate. Only for the stored address: one typed
        // afresh that cannot be reached has nothing to show.
        let url: URL
        if let answered {
            // Where the plain-HTTP address leads, rather than that address:
            // what this device keeps for the one is the other's from here on.
            let moves = answered.url != answered.asked
                && carryOver(from: answered.asked, to: answered.url, inUse: sameAsStored)
            url = moves ? answered.url : answered.asked
        } else if sameAsStored,
                  let kept = candidates.first(where: { keychain.read(account: $0.absoluteString) != nil }) {
            url = kept
            IssaLog.warning("server did not answer; opening the stored sign-in offline", [
                "server": kept.absoluteString,
            ])
        } else {
            loadError = Self.unreachableMessage(for: candidates)
            if phase == .launching { phase = .chooseServer }
            return
        }
        // A lone stored address was taken at its word above, so where it leads
        // is asked once its shelf is on screen.
        await open(
            url, storing: answered != nil ? address : nil,
            asksWhereItLeads: sameAsStored && candidates.count == 1)
    }

    /// The rest of a connect, once it knows which URL to talk to: the session,
    /// the store, the cached shelf, the downloads, and the stored sign-in.
    ///
    /// - Parameter typed: what to store as the server address, through
    ///   `ServerAddress.addressToStore`, or nil to leave the stored address as
    ///   it is.
    /// - Parameter asksWhereItLeads: when nothing has yet asked whether `url`
    ///   leads to HTTPS.
    private func open(_ url: URL, storing typed: String?, asksWhereItLeads: Bool) async {
        // Before anything below is replaced, while `session` still says which
        // server the state in memory came from.
        await prepareForServer(url)
        // The RESOLVED address, not the raw text. Everything downstream —
        // the device flow, audiobook streaming, the expired notice — re-derives
        // a URL from `serverAddress`, and re-deriving from a bare hostname
        // undoes the probe above and lands back on the wrong port. Storing the
        // absolute URL means every later call is taken at its word.
        //
        // The one exception is a bare host that only answered over cleartext
        // HTTP after HTTPS failed: persisting `http://…` there would pin the
        // downgrade forever. `addressToStore` keeps the typed text in that one
        // case — where re-deriving lands on the same URL anyway — so the next
        // launch tries HTTPS first, and logs the fallback rather than baking
        // it in silently.
        //
        // Only for an address that answered. One that did not is left as it
        // was: storing the candidate tried first pinned a bare HTTP host to
        // HTTPS from the next launch on.
        if let typed {
            let resolved = ServerAddress.addressToStore(for: typed, connectedTo: url)
            UserDefaults.standard.set(resolved, forKey: Self.lastServerKey)
            // Also in memory. Only UserDefaults was written, so `serverAddress`
            // stayed empty for the whole first launch — which silently broke
            // audiobook playback (startListening guards on it) and left the
            // expired notice showing a blank server name.
            serverAddress = resolved
        }
        let session = Session(serverURL: url, keychain: keychain, session: sessionTransport ?? ServerTransport.shared)
        self.session = session
        departingSession = nil
        // Its token is the keychain's, and nobody has asked the server whose
        // it is yet: nothing queued goes out with it until somebody has.
        unidentifiedSession = session

        // Open the local store first and show what is already known. A reader
        // opening the app on a train should see their shelf, not a spinner that
        // resolves to an error.
        store = try? LibraryStore(serverKey: Self.libraryKey(for: url))
        // Whose annotations to show, before the identity call answers — which
        // offline it never does. Cached per server by `enterLibrary`.
        // Ratings come back with the cached shelf, so a rating set offline is
        // on screen at launch rather than only after a refresh succeeds.
        if let stored = try? await store?.ratings(), !stored.isEmpty { ratings = stored }
        if let account = UserDefaults.standard.string(forKey: Self.accountKey(for: url)) {
            try? await store?.setAccount(account)
        }
        // What the libraries of other servers kept goes in time too, whether
        // or not they are ever opened again.
        Task { [store] in
            await store?.clearHistoryElsewhere(before: ProgressService.now() - HistoryRecorder.keptMilliseconds)
        }
        // A session again means the widget may be written again.
        currentBookPublisher.resume()
        await reopenMutationQueue()
        // Only for someone who is actually signed in. Showing the cached shelf
        // on the strength of the database alone meant signing out left the
        // entire library readable: the token went, the rows did not, and the
        // next launch walked straight past the sign-in screen into the grid.
        let hasCredential = await session.hasStoredCredential
        if let store, hasCredential {
            if let cached = try? await store.allBooks(), !cached.isEmpty {
                books = cached
                catalogueApplied = true
                rebuildDerived()
                phase = .ready
            }
        }

        // After the shelf is on screen, not before it. Building a background
        // URLSession is an XPC handshake and `reattach()` is a second round trip
        // to a daemon that may need waking — both used to run ahead of the few
        // milliseconds of SQLite that could have shown the library immediately.
        //
        // The manager already alive is kept and re-pointed. Not every route
        // here follows a sign-out — the sign-in form's connect follows the
        // launch's, and an expired token's "Sign in again" and a corrected
        // address both arrive with the old manager alive — and a background
        // session is owned by its identifier for the whole process: tearing
        // one down while building the next on the same identifier left the
        // new one invalid too, and its first download raised and crashed
        // (see `DownloadManager.reconfigure`).
        if let downloads {
            downloads.reconfigure(baseURL: url, tokens: session.tokenProvider)
        } else {
            downloads = DownloadManager(baseURL: url, tokens: session.tokenProvider) { job in
                // The same funnel `BookContentService.localURL(for:format:)`
                // uses. This was a second copy of the filename rule, which is
                // how a validated read path and an unvalidated write path came
                // to disagree about where a book lives.
                BookContentService.localURL(
                    in: BookContentService.defaultDirectory(),
                    bookUUID: job.bookUUID, format: job.format)
            }
        }
        // Declared on DownloadManager and never assigned until now, which is
        // why a finished download did not refresh anything that reads the disk.
        installDownloadHooks()
        refreshDownloadedSet()
        Task { [weak self] in
            await self?.downloads?.reattach()
            self?.downloadsDidReattach()
        }
        // Not between the shelf and the downloads. A widget or a link opens its
        // book as soon as the shelf is there, and a book that is not on the
        // device needs `downloads`: an `await` in between let it ask too soon,
        // and the reader was told that the session had ended.
        if let store, hasCredential { await openPersonal(session: session, store: store) }

        if asksWhereItLeads { await followToHTTPS() }
        await resumeStoredSession()
    }

    /// Moves the session to HTTPS where the server's plain-HTTP address now
    /// leads there, before anything is sent with the sign-in: a redirect would
    /// drop it (`ServerAddress.movedToHTTPS`). The library stays as it is, on
    /// screen and on disk.
    private func followToHTTPS() async {
        guard let old = session, old.serverURL.scheme?.lowercased() == "http" else { return }
        if phase != .ready { phase = .signingIn }
        guard let url = await Self.probeOutcome(old.serverURL, timeout: 6, through: sessionTransport).movedTo,
              // A sign-out, or a connect elsewhere, while it was being asked.
              session === old,
              carryOver(from: old.serverURL, to: url, inUse: true)
        else { return }
        UserDefaults.standard.set(url.absoluteString, forKey: Self.lastServerKey)
        serverAddress = url.absoluteString
        let session = Session(serverURL: url, keychain: keychain, session: sessionTransport ?? ServerTransport.shared)
        self.session = session
        unidentifiedSession = session
        await reopenMutationQueue()
        downloads?.reconfigure(baseURL: url, tokens: session.tokenProvider)
    }

    /// Files what this device keeps for a server's plain-HTTP address under
    /// the HTTPS one it leads to: the sign-in, whose it is, and the library,
    /// with its highlights and unsent places. The library's file is not moved,
    /// only named for both.
    ///
    /// - Parameter inUse: whether `old` is the server in use, whose sign-in and
    ///   library then stand over any kept for `new`.
    /// - Returns: false when the sign-in could not be saved, and nothing
    ///   changed.
    private func carryOver(from old: URL, to new: URL, inUse: Bool) -> Bool {
        let token = keychain.read(account: old.absoluteString)
        if let token, inUse || keychain.read(account: new.absoluteString) == nil,
           !keychain.write(token, account: new.absoluteString)
        {
            IssaLog.error("could not save the sign-in under the https address", ["server": new.absoluteString])
            return false
        }
        let defaults = UserDefaults.standard
        if let account = defaults.string(forKey: Self.accountKey(for: old)),
           inUse || defaults.string(forKey: Self.accountKey(for: new)) == nil
        {
            defaults.set(Self.libraryKey(for: old), forKey: Self.libraryNameKey(for: new))
            defaults.set(account, forKey: Self.accountKey(for: new))
        }
        if token != nil { _ = keychain.delete(account: old.absoluteString) }
        IssaLog.info("the http address leads to https; using that", [
            "from": old.absoluteString, "to": new.absoluteString,
        ])
        return true
    }

    /// What the library kept for a server is filed under: the address itself,
    /// unless it was first another (see `carryOver`).
    nonisolated static func libraryKey(for url: URL) -> String {
        UserDefaults.standard.string(forKey: libraryNameKey(for: url)) ?? url.absoluteString
    }

    /// Where the name of the library kept for a server is remembered, when it
    /// is not the server's address.
    private nonisolated static func libraryNameKey(for url: URL) -> String {
        "issa.library.\(url.absoluteString)"
    }

    /// The reader pressed "Use http://… (not encrypted)".
    ///
    /// That press is the reader's choice of this server, so the address is
    /// stored at once, before anything else: the bare form, which tries HTTPS
    /// first and falls back to HTTP with the form's "Not encrypted" line, as
    /// the device would be had it never been locked out. Stored only after a
    /// sign-in, a saved token that had lapsed left the device on the dead
    /// HTTPS address with no offer left, and an identity call that failed
    /// once left the audiobook paths building their URLs from it.
    ///
    /// Then the saved sign-in is opened the way any stored one is, with
    /// `isConnecting` held so the form shows it is busy. A sign-in the server
    /// refuses leaves the reader on the form with the bare address in it and
    /// a sentence saying to sign in again; a server that has stopped answering
    /// says so, naming the address.
    public func acceptCleartextOffer() async {
        guard let offer = cleartextOffer, !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        cleartextOffer = nil
        loadError = nil
        let resolved = ServerAddress.addressToStore(for: offer.bare, connectedTo: offer.offered)
        UserDefaults.standard.set(resolved, forKey: Self.lastServerKey)
        serverAddress = resolved
        IssaLog.warning("reader chose the saved sign-in over cleartext HTTP; address stored", [
            "tried": offer.tried.absoluteString, "offered": offer.offered.absoluteString, "stored": resolved,
        ])
        await open(offer.offered, storing: nil, asksWhereItLeads: true)
        guard let session, Self.libraryKey(for: session.serverURL) == Self.libraryKey(for: offer.offered),
              case .signedIn = session.state
        else {
            IssaLog.warning("saved sign-in over cleartext HTTP was not accepted", [
                "offered": offer.offered.absoluteString,
                "state": String(describing: session?.state),
            ])
            // A transport failure has said so already, naming the address. A
            // refused sign-in says nothing of its own, and the expired notice
            // it would otherwise land on has no way to sign in afresh here.
            if loadError == nil {
                loadError = CleartextRescue.refusedMessage(for: offer.offered)
            }
            if phase == .expired { phase = .chooseServer }
            return
        }
        IssaLog.info("signed in over cleartext HTTP at the reader's choice", [
            "server": offer.offered.absoluteString,
        ])
    }

    /// Leaves the previous server's account behind, when `connect` is moving
    /// to a different server.
    ///
    /// The head of `connect`, and internal for the reason `resumeStoredSession`
    /// is. A connect to another server replaced the session, the store and the
    /// queue, and kept everything else: the catalogue, the statuses, the
    /// ratings (unless the new store had some of its own), the high-water
    /// marks and the record of unsent writes all stayed, and nothing moved the
    /// fence. The first sign-in there found no account recorded for the new
    /// server, so the hand-over had nothing to compare, and the library opened
    /// on the old server's catalogue — Continue card, ratings and all — until
    /// a refresh answered; one that failed left it standing with no error. And
    /// on a copy of the old server, which hands out the same uuids, the
    /// refresh kept the old server's newer positions and saved them into the
    /// new server's store.
    ///
    /// Only when there was a server before and this is a different one, by
    /// the key its store and its account are filed under. A first connect has
    /// nothing to leave — and clearing the widget and Spotlight at every
    /// launch would be a fault of its own — and a connect to the same server,
    /// signing in again after an expiry, is the same library.
    func prepareForServer(_ url: URL) async {
        guard let current = session,
              Self.libraryKey(for: current.serverURL) != Self.libraryKey(for: url)
        else { return }
        IssaLog.info("leaving server", [
            "from": current.serverURL.absoluteString, "to": url.absoluteString,
        ])
        // Before the exit moves the fence. The exit suspends — the queue, the
        // Spotlight index — before `connect` replaces the session and the
        // store, and a refresh started in that window (⌘R is never disabled)
        // took this session and the fence as it already stood: every check
        // passed, and the server being left had its catalogue shown as the
        // next server's library and written into the next server's store.
        departingSession = current
        await leaveAccount(.serverSwitch, nowPlaying: nowPlayingController)
    }

    /// Restores the token stored for this server, and decides where that
    /// leaves the reader.
    ///
    /// The tail of `connect`, and internal so `IssaSharedTests` can reach it:
    /// `connect` itself builds its `Session` on `ServerTransport.shared`, a
    /// background download session besides, and writes the last server into
    /// the host app's defaults (see `useStore`).
    ///
    /// A stored token is no better known than one the browser has just handed
    /// over. The keychain holds whichever token was installed last, and the
    /// one an adopt installs is installed before the identity call says whose
    /// it is — so an adopt whose identity call failed left the arriving
    /// account's token under the departed account's name, and so did a kill
    /// between the two. This path then walked straight into the library: the
    /// departed account's cached shelf, ratings and statuses were shown and
    /// persisted as the arriving one's, and its undrained writes were posted
    /// with the arriving one's bearer. The hand-over `adopt` makes was never
    /// asked here at all. Now both ask it, the same way.
    func resumeStoredSession() async {
        guard let session else { return }
        if phase != .ready { phase = .signingIn }
        // Paused across the identity call for `adopt`'s reason: until the
        // server has said whose token this is, nothing queued may go out with
        // it. A drain the reachability hook or a position write would start
        // meanwhile declines rather than sending the departed account's rows,
        // and the hand-over below retires the queue that holds them.
        let paused = mutations
        await paused?.pauseDraining()
        await session.restore()
        // Read once, as in `adopt`: the hand-over suspends, and the branch
        // taken below has to be the one it acted on.
        let state = session.state
        // Only for the session still in use, as `reidentify` asks. A sign-out
        // that lands while the identity call is out — a slow server, the
        // cached shelf already up — has let go of this session, and the late
        // answer walked the signed-out reader back into an empty library,
        // with `isConnecting` stuck until it did.
        if self.session === session, case let .signedIn(user) = state {
            await accountResolved(user, on: session.serverURL)
            identified(session)
        }
        await paused?.resumeDraining()
        guard self.session === session else { return }
        // The same handling as adopt(). Fixing only that one left this path —
        // the one that runs on every cold launch — dropping the reason on the
        // floor and stranding phase at .signingIn, which renders as the blank
        // sign-in form: exactly the bug adopt() was fixed for.
        switch state {
        case .signedIn:
            await enterLibrary()
        case let .failed(reason):
            // A cached shelf is still worth showing; say why it may be stale
            // rather than replacing it with a form.
            loadError = reason
            if phase != .ready { phase = .chooseServer }
        case .signedOut, .signingIn, .expired:
            // With the cached shelf already up, restore() just rejected the
            // stored token — a revoked device grant, most often. Staying
            // `.ready` presented a signed-in library over a dead session:
            // every request 401'd silently and nothing offered a way back in.
            // `.expired` keeps the server and makes signing in again one tap.
            phase = phase == .ready ? .expired : .chooseServer
        }
    }

    public func adopt(token: String) async {
        guard let session else {
            // Not reachable through either route as they stand — both resolve a
            // server before offering a way in — but a token adopted with no
            // session went nowhere and said nothing, which is the same
            // "sign-in did nothing" the branches below were fixed for.
            IssaLog.error("adopted a token with no session")
            loadError = "Connect to your server before signing in."
            phase = .chooseServer
            return
        }
        // No drain may be running while the bearer changes hands. A drain
        // reads the token afresh for every request, and `session.adopt`
        // installs the new one before the identity call can say whose it is —
        // so the rows a running drain had left, or a drain that started during
        // the identity call's retries, went out as the departed account's
        // writes with the arriving account's bearer, and the account switch
        // below cleared the table only after they had been sent. Paused here,
        // nothing is sent until the hand-over has decided whose rows these are
        // and, if they are the departed account's, retired the queue that
        // holds them.
        //
        // The pause waits for the one request a drain may have on the wire,
        // which cannot be recalled — URLSession's sixty seconds at the very
        // worst — and never for the backlog behind it, since a drain yields
        // before its next row. It is taken on every sign-in, the same
        // account's included: whose token this is is known only once the
        // identity call has been answered, and by then it has been installed.
        // With no queue there is nothing to pause.
        let paused = mutations
        await paused?.pauseDraining()
        await session.adopt(token: token)
        // Read once: the hand-over suspends, and the branch taken below has to
        // be the one it acted on.
        let state = session.state
        // Only for the session still in use: a sign-out, or a connect to
        // another server, can land while the identity call is out (see
        // `resumeStoredSession`).
        if self.session === session, case let .signedIn(user) = state {
            await accountResolved(user, on: session.serverURL)
            identified(session)
            forgetCleartextSignIn(replacedBy: session.serverURL)
        }
        // Before `enterLibrary`, whose refresh drains what the same account
        // left queued. The queue the pause was taken on, whichever it is now:
        // a retired one passes the lock on and sends nothing, and the failure
        // branches keep the queue they had, as they always have.
        await paused?.resumeDraining()
        guard self.session === session else { return }
        switch state {
        case .signedIn:
            await enterLibrary()
        case let .failed(reason):
            // The grant worked and the token is in the keychain — only the
            // identity call failed. Saying so is the whole fix: this used to
            // leave `phase` at .signingIn, which renders as the blank server
            // form, so a successful sign-in looked like a silent failure.
            loadError = reason
            phase = .chooseServer
        default:
            // The same fault as `.failed` above, in the branch next door, left
            // there when that one was fixed. `.signedOut` is the state
            // `loadIdentity` sets when the server *refuses* a token — a real
            // outcome, and the one a browser callback carrying somebody else's
            // or a stale token produces — and it arrived here as a bare
            // `phase = .chooseServer`: no message, no log line, the chooser
            // simply reappearing. Indistinguishable from the app doing nothing.
            IssaLog.error("adopted token was not accepted", [
                "state": String(describing: session.state),
            ])
            loadError = "Your server didn't accept that sign-in. Try again, or use a device code."
            phase = .chooseServer
        }
    }

    /// A sign-in just adopted over `https` retires the one saved under the
    /// same host's plain-HTTP address, so a reader who has moved to HTTPS
    /// leaves no cleartext-era token behind for a later connect to fall back
    /// on. Only here: a stored sign-in being resumed, or one adopted over
    /// HTTP, leaves every other one alone.
    func forgetCleartextSignIn(replacedBy url: URL) {
        guard let cleartext = ServerAddress.cleartextCounterpart(of: url),
              keychain.read(account: cleartext.absoluteString) != nil
        else { return }
        let deleted = keychain.delete(account: cleartext.absoluteString)
        IssaLog.info("removed the sign-in saved for this server over cleartext HTTP", [
            "server": url.absoluteString, "removed": cleartext.absoluteString, "deleted": String(deleted),
        ])
    }

    /// What happens once the server has said whose token this is: is the
    /// identity it resolves to the identity this server was last signed in
    /// as?
    ///
    /// Every route that learns an identity asks it here, before anything of
    /// the account's is shown or sent: `adopt`, for a token just handed over;
    /// `resumeStoredSession`, for one read back from the keychain; and a
    /// refresh that re-identifies a session whose identity call had failed
    /// (`reidentifyIfFailed`). A route that skipped it walked the arriving
    /// account into the departed one's library, which is what the restore
    /// path did until it asked as well.
    ///
    /// For a token that arrives through the browser route it is also the only
    /// binding there is. The callback carries no `state` and no nonce, and
    /// cannot — the server echoes nothing back, so there is nothing to bind at
    /// the moment it arrives. `ASWebAuthenticationSession` intercepts its
    /// callback scheme only from navigations inside its own web view, so over
    /// https there is no way in; over http, which this app still permits by
    /// decision, an on-path attacker can inject
    /// `302 Location: storyteller://x?token=…` into the login chain. This
    /// check does not prevent that. It bounds it.
    ///
    /// A mismatch is **not** refused. A second reader on a household iPad is
    /// entirely legitimate, and from here it is indistinguishable from an
    /// injected token. What a mismatch *is* is a fact about the state already
    /// in memory: the catalogue, the ratings, the download set, the high-water
    /// marks, the queued position writes and any pending deep link all belong
    /// to the previous account — and `enterLibrary` walked straight into them,
    /// so the arriving reader was shown the departing one's shelf until the
    /// first refresh returned, and the departing one's undrained writes were
    /// posted under the arriving one's token.
    private func accountResolved(_ user: User, on server: URL) async {
        let previous = UserDefaults.standard.string(forKey: Self.accountKey(for: server))
        guard let previous, previous != user.id else { return }
        // Ids and the server, never the token. Worth a warning rather than an
        // info: on a shared device this is an ordinary hand-over, and on an
        // unencrypted network it is the only trace an injected token leaves.
        IssaLog.warning("token resolves to a different account", [
            "server": server.absoluteString,
            "from": previous,
            "to": user.id,
        ])
        await leaveAccount(.accountSwitch, nowPlaying: nowPlayingController)
    }

    /// The server has said whose token `session` holds, and the hand-over
    /// that answer called for has been made: what is queued may go out with
    /// it from here on (`drainPendingWrites`).
    private func identified(_ session: Session) {
        if unidentifiedSession === session { unidentifiedSession = nil }
        #if !os(tvOS)
        // The series' landings that arrived before anyone knew whose session
        // this was, and the queue a launch restored: both waited for this.
        seriesSessionIdentified()
        #endif
    }

    /// How long a sign-out tries to send what is queued before it goes on
    /// without it. A seam for tests, and internal for that reason alone.
    @ObservationIgnored var signOutDrainWait: Duration = .seconds(5)

    /// Signs out and leaves nothing behind.
    ///
    /// - Parameter keepDownloads: books already on the device are expensive to
    ///   fetch again, so the choice is offered rather than assumed.
    public func signOut(keepDownloads: Bool = false, nowPlaying: NowPlayingController? = nil) async {
        // Before anything else, and before the state it acts on is torn down.
        // A removal still inside its undo window is a decision the reader has
        // already made; leaving it to a timer that fires after the account has
        // gone would delete a file belonging to whoever signs in next.
        commitPendingRemoval()
        // Whatever has not reached the server goes first, for a few seconds: the
        // account's queue is emptied below, and a status, a rating or the page
        // last turned that is still in it would go with it. Bounded, and the
        // sign-out goes on either way — offline, or against a server that does
        // not answer, it only costs the wait; the send is not cancelled.
        let drain = signOutDrainWait
        await BoundedWait.run(for: drain) { [self] in await flushOpenReaders() }
        await session?.signOut()
        await leaveAccount(.signOut, nowPlaying: nowPlaying)

        // What only a sign-out lets go of. A switch between accounts on this
        // same server keeps all three: the store file is per server, the
        // session is about to be reused, and the reader is going to a library
        // rather than back to the form.
        store = nil
        session = nil
        if !keepDownloads {
            // Through StorageRoot, or "delete my downloads" would look at
            // Application Support on an Apple TV and delete nothing.
            //
            // By name, these two and nothing else: `Local/`, where the books
            // the reader added from their own files keep their copies, their
            // narration and their faces, is the device's and stays.
            for folder in ["Books", "Audio"] {
                try? FileManager.default.removeItem(
                    at: storageRoot.appending(path: folder, directoryHint: .isDirectory))
            }
            // The publisher faces those downloads left behind. Not `Fonts/`
            // itself: a face the reader imported lives at its root, this is
            // the only copy of it, and it belongs to them the way their
            // annotations do rather than to the account that is leaving.
            CustomFonts.removeAllExtracted(
                in: storageRoot.appending(path: "Fonts", directoryHint: .isDirectory))
            // The exit read the set back from the disk a moment ago. The
            // directories have gone since, and everything a sweep would
            // release went with them — the extracted narration, the
            // publisher faces, and the question indexes the sign-out
            // broadcast purged — so the set is emptied to match rather than
            // re-read into a sweep with nothing left to do.
            downloadedOnDisk = []
            downloadedAudioOnDisk = []
            downloadedUUIDs = []
            downloadedAudioUUIDs = []
            seriesHiddenMarks = []
            seriesHiddenEbooks = []
            hiddenOnlyOnDisk = []
            textOnDisk = []
        }
        phase = .chooseServer
    }

    /// Why an account's state is being let go of, for `leaveAccount`.
    ///
    /// The three agree on almost everything and differ only in what outlives
    /// the exit. A sign-out and a switch between accounts on one server both
    /// empty the account's rows from the store and tell the objects keeping
    /// per-book state of their own — reader styles, volume trims, question
    /// indexes — to forget it. A server switch does neither: the store file
    /// is that server's, and its account has not signed out — its token is
    /// still in the keychain, so going back to that server opens its library
    /// from the store, as any launch does.
    private enum AccountExit {
        /// The reader signed out.
        case signOut
        /// A token resolved to an account other than the one this server was
        /// last signed in as.
        case accountSwitch
        /// `connect` is moving to a different server.
        case serverSwitch
    }

    /// Lets go of everything held in memory, on the lock screen or on the
    /// device that belongs to the account being left — and to no other.
    ///
    /// One method for every way out, because the ways out differ only in what
    /// they keep and agree completely on what has to go. A second list written
    /// later would be missing fields, and every field missing from it is one
    /// account's data shown to another. What an exit keeps is said in the
    /// step it is kept from (`AccountExit`).
    ///
    /// The steps run in order, and the order is part of the contract: the
    /// fence first, before anything suspends; then whatever could still make a
    /// sound; then memory, all of it before the first await; and only then the
    /// queue, the store and the rest of the device. Anything belonging to the
    /// device rather than to an account, and so meant to survive this, is
    /// exempted inside the step that would otherwise take it — not by a
    /// caller working around the whole.
    ///
    /// The books the reader added from their own files are the device's. Each
    /// step that would take one says so: their readers, their narration and the
    /// lock screen it holds, the reader on screen, and — through the
    /// notification's kept set — their styles, levels and question indexes.
    /// Their store, folders and positions were never the account's to reach.
    private func leaveAccount(_ exit: AccountExit, nowPlaying: NowPlayingController?) async {
        // 1. The fence. First, before anything suspends: this is what every
        // detached catalogue write checks, and it sat after two awaits — the
        // server sign-out and the store's DELETE — so a refresh resuming in
        // that window captured the old generation, passed every guard, and
        // wrote the departed account's catalogue back over the DELETE.
        catalogueGeneration += 1

        // 2. A removal still inside its undo window, carried out now. It is a
        // decision the reader has already made, and the timer holding it knows
        // nothing of accounts: `signOut` committed it first thing, and a switch
        // never did, so it fired six seconds into the arriving account's
        // session — deleting the file and stopping whatever was playing it —
        // while the toast offering to undo it, with the departed account's
        // title, stood over the arriving account's library.
        commitPendingRemoval()

        // 3. A listening start that has claimed a book but not yet attached it.
        // For the manifest fetch, the chunk extraction and the duration
        // measurement — seconds on a long book — such a start owns nothing the
        // steps below can stop, and it woke up afterwards with its claim
        // intact: the departed account's book attached and playing under the
        // arriving account, on its lock screen and its widget, with the
        // fifteen-second writer filing positions into its library. A dropped
        // claim is what the start stands down on (`startStillClaimed`), and
        // the extraction is cancelled for the reason a removal cancels it:
        // `Task.detached` does not inherit cancellation.
        startingListening = nil
        listeningExtraction?.cancel()
        // And the hand-off's claim, for the same reason. A hand-off suspended
        // in `resumeNarration` owns nothing below either, and woke with its
        // claim intact: its guard passed, and the departed account's
        // read-along was left playing with nothing tracking it.
        handingOffBook = nil

        // 4. Anything audible. Stop the audio, and stop anything listening for
        // it, before the stopping itself is announced.
        //
        // Order matters twice over. `pause()` notifies its rate observers
        // synchronously, so pausing first republished the ex-account's book to
        // the App Group and to the lock screen — using a session whose token
        // had just been revoked. And detaching Now Playing is not optional:
        // it holds the coordinator strongly, so without this its refresh loop
        // kept the signed-out account's book on the lock screen and its Play
        // button resumed it.
        //
        // Not a book from the reader's own files that is narrating: it is the
        // device's, it goes on playing, and the lock screen is its. Listening
        // and narration are exclusive (`narrationDidStart` stops the one for the
        // other), so the slot `stopListening` empties is empty then, and only
        // its unconditional detach of Now Playing would orphan the local book's
        // lock-screen controls — so that is the part held back.
        let narratingLocal = narratingBookUUID.flatMap { readers[$0] }?.isLocal == true
        stopListening(nowPlaying: narratingLocal ? nil : nowPlaying)
        // And the open book, which since it outlives its screen would otherwise
        // keep narrating the departed account's library out loud. Only the
        // account's books: see `releaseServerReaders`.
        releaseServerReaders()

        // 5. Memory, all of it before anything below suspends, so nothing
        // that runs in those suspensions finds half an account. Every write
        // that could resume into it is behind the fence above.
        //
        // The high-water marks. They are keyed by book uuid, and the same
        // server hands the same uuids to a different account — so without
        // this, account A's finished book refuses every derived write account
        // B makes against it.
        positionGuards = [:]
        // And what has already been said about them, or the first refusal the
        // next account meets would be swallowed as a repeat of a departed one.
        refusalsLogged = [:]
        books = []
        // The empty library goes to the publisher first, while the gate is
        // still open: shut before it, the publisher kept the departed
        // catalogue and session until `clear()`, and a position save in that
        // window listed others from it and fetched their covers.
        rebuildDerived()
        catalogueApplied = false
        statuses = []
        // Book uuids as well, standing for status writes the `mutation` table
        // held — and it is cleared below.
        autoFiledBookUUIDs = []
        // And the record of this device's status and rating writes, keyed by
        // the same uuids: left in place, the next account's first refresh kept
        // the departed account's status over the server's for any book it had
        // just changed, and the rule took its writes for the arriving
        // account's. Only the records go; the serial runs on (`LocalWrites`).
        localWrites.removeAll()
        ratings = [:]
        ratingChanges = [:]
        ratingDimensions = nil
        shelves.close()
        loadError = nil
        // The departing account's refreshes, still counted towards the
        // spinner. Each counts itself out only while its own account is
        // signed in, so one coming back after this takes nothing off the
        // arriving account's.
        libraryRefreshesInFlight = 0
        // And the downloads the Wi-Fi rule held back. A job is a book uuid
        // and an edition, which the next account shares, and a refusal is a
        // reason given to the reader who asked.
        downloadRefusals = [:]
        // And the series' ebooks waiting to be fetched: the arriving account's
        // library has its own books, and its own landings to plan from.
        seriesEbookQueue = []
        seriesEbookPaused = false
        seriesLandingsAwaitingIdentity = []
        // Everything else keyed by a value the next account shares. The server
        // hands the same book uuids to a different reader, which is why
        // positionGuards is cleared above — and `pendingBook` is a book uuid,
        // so a widget tap left unconsumed would open in the next account's
        // library.
        pendingBook = nil
        readerRequest = nil
        // And Siri's: "continue reading" asked while this account's token had
        // lapsed leaves its book in the inbox, with no library mounted to
        // collect it, and the next account's library delivered it the moment
        // it appeared.
        #if os(iOS)
        intentInbox.bookID = nil
        #endif
        // A re-identify still out for a session this exit lets go of. Keyed
        // by session, so nothing would wait on it; dropped so nothing holds
        // it either. Not on an account switch, which is the session staying —
        // and which a re-identify may itself be making.
        if exit != .accountSwitch { reidentifying = nil }
        // Unless the reader on screen is a book from the reader's own files,
        // which is still on screen and still the device's after this.
        if let visible = visibleReaderUUID, readers[visible]?.isLocal != true {
            visibleReaderUUID = nil
        }
        listeningError = nil

        // 6. The write queue, retired and put out of reach before its table is
        // emptied. Emptying the `mutation` table was said to be what kept the
        // departed account's undrained writes from going out under the
        // arriving account's token, and alone it was not: a write already on
        // its way into the queue could insert its row after the DELETE, for
        // the next drain to find and send with the new bearer, and a drain
        // caught mid-backlog went on sending rows it had read before the
        // DELETE. A retired queue refuses the one and stops the other before
        // its next row (`MutationQueue.retire`), and with `mutations` nil
        // nothing written while this suspends is queued at all. A request
        // already on the wire when a sign-in began was waited for by the
        // pause the identity call is made under; `signOut` has invalidated the
        // token before this runs, so a drain there gets a 401 and stops.
        let retiring = mutations
        mutations = nil
        await retiring?.retire()

        // 7. The store's copy of the account. The catalogue belongs to the
        // account, so it goes with it. Annotations do not: they are
        // device-local and this is their only copy.
        //
        // Not on a server switch. That file is the server's being left, and
        // its rows are its account's — queued writes included, which go with
        // the first drain when the reader comes back to it.
        await history.accountIsLeaving()
        if exit != .serverSwitch {
            try? await store?.clearAccountData()
        }

        // 8. What the rest of the app keeps per book. Reader styles, volume
        // trims and question indexes are keyed by book uuid like everything
        // above, and the objects holding them are not this model's to reach
        // into — hence a notification rather than a call.
        //
        // Not on a server switch, for the reason the store is kept: that
        // account has not gone anywhere.
        //
        // Carrying the device's own books, which the observers keep: those in
        // the reader's local library, and any local reader still open.
        //
        // And the books whose folders are on the disk. The library's own list
        // is filled by its `load()`, which an exit early in a launch can
        // overtake; an empty set then purged every local book's style, level
        // and question index — the index store, told to keep nothing, deletes
        // its whole directory.
        //
        // And only once that list is in. The disk does not know every book:
        // one whose folder a backup did not bring back is a row in the
        // library's store and nothing else, until `load()` has read it.
        if exit != .serverSwitch {
            await localBooksLoaded()
            let kept = localBookUUIDs()
                .union(readers.values.filter(\.isLocal).map(\.book.uuid))
                .union(localBookFolders())
            notificationCentre.post(
                name: PlaybackSettings.signOutNotification, object: nil,
                userInfo: [PlaybackSettings.keptBookUUIDsKey: kept])
        }

        // 9. Transfers, covers, the widget and Spotlight.
        //
        // The account's transfers go with it. The manager itself stays: its
        // background session owns its identifier for the life of the process,
        // and tearing it down here made the session the next sign-in built
        // invalid from birth — its first task raised an uncatchable
        // `NSGenericException`. `connect` points this one at the new account,
        // and on a switch it needs no re-pointing: same server, and the token
        // provider reads the keychain, which now holds the arriving account's.
        downloads?.stop()
        CoverCache.shared.clear()
        ServerTransport.purgeLeftovers()
        // The widget keeps showing the last book on a signed-out device unless
        // its snapshot is cleared and its timeline reloaded.
        // Through the publisher, so the cover latch is forgotten too — leaving
        // it set meant signing back in and reopening the same book skipped the
        // cover fetch and left the widget with no art at all.
        // Reloads the CurrentBook timeline itself; the accessory families
        // share it, so a second reloadAllTimelines here was redundant.
        currentBookPublisher.clear()
        // And the device-wide Spotlight index, which otherwise keeps this
        // account's titles, bylines and blurbs answering Home Screen searches
        // for up to 30 days after it stopped being the account signed in.
        await SpotlightIndex.clear()

        // 10. The downloaded set, read again from the disk rather than emptied.
        // The Books directory has no account in it — the files are the
        // device's — and an emptied set had nothing to fill it again on the
        // way into the next account's library: on the Mac and the Apple TV,
        // which have no foreground hook, the arriving account's Downloaded
        // shelf, its count and the storage screens said nothing was on the
        // device for the rest of the session, while every book screen, which
        // asks the disk, said Downloaded. A sign-out that deletes the
        // downloads empties the set itself, once they have gone (`signOut`).
        refreshDownloadedSet()
    }

    /// The books the reader added from their own files, by the folders they
    /// keep under `Local/` — the disk's answer, which needs no store read.
    /// Hidden entries are imports in progress, not books.
    private func localBookFolders() -> Set<String> {
        let root = storageRoot.appending(path: "Local", directoryHint: .isDirectory)
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil)) ?? []
        return Set(entries.map(\.lastPathComponent).filter { !$0.hasPrefix(".") })
    }

    /// Builds the write queue over the store `connect` has just opened, and
    /// retires the one it replaces.
    ///
    /// Internal so `IssaSharedTests` can reach it: it is `connect`'s, which
    /// the tests cannot run (see `resumeStoredSession`).
    func reopenMutationQueue() async {
        // The store was just reassigned, and the queue wraps the store's
        // database file — captured at construction, never re-read. Keeping the
        // old queue across a reconnect meant a corrected address wrote every
        // position into the previous server's file while the catalogue lived
        // in the new one — and rows left behind there could later drain into
        // the wrong account. Rebuilding over the same file is cheap.
        let replaced = mutations
        mutations = nil
        // The queue belongs with the store, not with the credential. It used to
        // sit inside `connect`'s `hasCredential` branch, which meant a
        // first-time sign-in — where `connect` runs *before* the device flow
        // hands over a token — spent its whole session with `mutations` nil,
        // and `enqueue` silently dropped every position, status and rating
        // write. It looked fine, because the in-memory book still moved; only
        // the server knew.
        ensureMutationQueue()
        // And the old one retired, once the new one is in place so no write
        // finds neither. A drain it was running kept sending from a table the
        // new queue now drains too, under a lock the new queue does not share;
        // retired, it stops before its next row. Its rows stay where they are.
        await replaced?.retire()
    }

    /// The write queue in use, for `IssaSharedTests`: whether the queue a
    /// switch or a reconnect replaced was retired is a fact about that queue,
    /// and nothing outside the model holds one to ask.
    var currentMutationQueue: MutationQueue? { mutations }

    /// Opens the durable write queue, if it is not open already.
    ///
    /// Idempotent, and called from both `connect` and `enterLibrary` on purpose:
    /// `connect` runs before a first sign-in has a token, and `adopt` is the
    /// only other way into a signed-in library. Between them they are every
    /// route, and a route that arrives without a queue loses writes in silence.
    private func ensureMutationQueue() {
        guard mutations == nil, let store else { return }
        mutations = try? MutationQueue(store: store)
        if mutations == nil {
            IssaLog.warning("mutation queue unavailable", ["server": serverAddress])
        }
    }

    /// Takes `store` as the catalogue and opens its write queue, as `connect`
    /// does once it has chosen a server.
    ///
    /// For `StatusParityTests`, and internal for that reason alone. What they
    /// assert is what reached the queue — a status written after a position,
    /// a refresh that kept a queued status — and `connect` is the only other
    /// way to get one, which builds its `Session` on `ServerTransport.shared`, a
    /// background download session besides, and writes the last server into
    /// the host app's defaults. Nothing in the app calls this; `connect`
    /// keeps its own sequence, which interleaves the store with the account.
    func useStore(_ store: LibraryStore) {
        self.store = store
        mutations = nil
        ensureMutationQueue()
    }

    private func enterLibrary() async {
        // Belt and braces: whichever way we got here, writes must be durable
        // before the library — and therefore the reader — is reachable.
        ensureMutationQueue()
        await recordSignedInAccount()
        // From here on the sign-in form says "Welcome back."
        SignInHistory.noteSignedIn()
        phase = .ready
        await refreshLibrary()
    }

    /// Names the signed-in account to the store, and remembers it as the
    /// account this server was last signed in as.
    ///
    /// Annotations are kept per account. The store is per server, and a
    /// second reader signing into the same server on a shared device used to
    /// be shown the first one's highlights and quoted excerpts. And the
    /// remembered account is what the next identity is compared with
    /// (`accountResolved`), so it has to be recorded wherever one is learnt:
    /// on the way into the library, and by a refresh that re-identified.
    private func recordSignedInAccount() async {
        if let session, case let .signedIn(user) = session.state {
            // The widget's writer, which every account exit suspends. `connect`
            // lifts it too, but a same-server switch — `adopt`, the launch's
            // restore, a refresh that re-identified — runs after `connect`, so
            // the arriving account's widget and Siri's "continue reading" were
            // dead until the next cold launch. Here, because this is every
            // route that ends with an account signed in; before the await, so
            // nothing of the account's can be published ahead of it.
            currentBookPublisher.resume()
            try? await store?.setAccount(user.id)
            UserDefaults.standard.set(user.id, forKey: Self.accountKey(for: session.serverURL))
        }
    }

    /// Bumped whenever the catalogue stops belonging to this account.
    ///
    /// A detached write that outlives its account is not a hypothetical: the
    /// one below took a full merged catalogue and could put it back after
    /// sign-out had deleted it.
    private(set) var catalogueGeneration = 0

    /// Re-seeds the write guards when the server's position moved backwards.
    ///
    /// `PositionGuard.decide` does re-baseline, but only for a `.chosen` write;
    /// nothing re-seeded the guard when `reconciled(with:)` legitimately adopted
    /// a *lower* server position. So after restarting a finished book on another
    /// device, pressing Play here — which produces `.derived` writes — failed
    /// the high-water test on every tick and returned before both the queue and
    /// the store, for the rest of the process. The widget went on advertising
    /// progress that was persisted nowhere, and only an explicit scrub could
    /// clear it.
    func reseedGuards(against catalogue: [Book]) {
        for book in catalogue {
            // Only the guard on the same clock as the stored position. The
            // guards are keyed by book *and* scale now (see writePosition), and
            // reseeding by book alone silently matched nothing at all -- which
            // would have looked exactly like reseeding working.
            guard let locator = book.position?.locator, let progress = locator.totalProgression
            else { continue }
            let key = Self.positionGuardKey(book.uuid, isAudioScaled: locator.isAudioScaled)
            guard let guardState = positionGuards[key], progress < guardState.highWater
            else { continue }
            // The hold travels with the mark. A re-seed answers "where is this
            // book on the server", which is a different question from "does
            // this app know where the listener was" — dropping `awaitingChoice`
            // here would have let the next fifteen-second tick through on a
            // resume nobody had steered.
            positionGuards[key] = Self.seededGuard(
                for: book, isAudioScaled: locator.isAudioScaled,
                highWater: progress, awaitingChoice: guardState.awaitingChoice)
        }
    }

    /// Where the last signed-in account for a server is remembered, so an
    /// offline launch still knows whose annotations to show.
    nonisolated static func accountKey(for url: URL) -> String {
        "issa.account.\(url.absoluteString)"
    }

    /// Watches for the token going stale while the app is in use.
    ///
    /// The device grant's token lasts 30 days and there is nothing to refresh
    /// it with, so this happens to every install eventually. Without it the
    /// library simply stops loading and nothing explains why.
    public func watchForExpiry() async {
        // No `guard let session` here. This starts from a .task at launch, when
        // the session is still nil, so the guard returned immediately and
        // expiry was never watched in the launch where you actually signed in.
        // It also has to re-read `session` each pass, since connect() replaces it.
        while !Task.isCancelled {
            if session?.state == .expired, phase == .ready {
                phase = .expired
                loadError = nil
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    public func refreshLibrary() async {
        // Not for a server `connect` is leaving (`prepareForServer`): its
        // exit has already moved the fence, so a refresh begun now would
        // take the fence as it stands and pass every check below.
        guard let session, session !== departingSession else { return }
        // Counted in for the account this starts under, and out only if that
        // account is still the one signed in when it returns (see
        // `libraryRefreshesInFlight`).
        var countedFor = catalogueGeneration
        libraryRefreshesInFlight += 1
        defer {
            if catalogueGeneration == countedFor { libraryRefreshesInFlight -= 1 }
        }
        // Whose session this is, if the last time the server was asked it gave
        // no answer. Before the fence below, which belongs to the account the
        // answer names.
        guard await reidentifyIfFailed(session) else { return }
        // A re-identify that handed the device to another account started the
        // count again, and this refresh goes on to fetch for that account: it
        // is counted again, for the account it now belongs to.
        if catalogueGeneration != countedFor {
            countedFor = catalogueGeneration
            libraryRefreshesInFlight += 1
        }
        // Whose catalogue this is, and what this device has written that the
        // answer may not include — both taken before the request is sent.
        //
        // The fence used to be read after the fetch, and a status the reader
        // set while the request was in flight was on its way to the server
        // by then: not in the queue, so not kept, and the response — captured
        // before the server had it — put the old status back. On 3.x that
        // was an empty one, and the next page turned filed the book over the
        // reader's choice. Taken first, the fence holds every write that
        // could still be unsent when the server answered, and the ledger's
        // mark catches every write begun after it (`UnsentFence`).
        let generation = catalogueGeneration
        let fence = await unsentFence()
        let askedAt = ProgressService.now()
        do {
            let service = LibraryService(client: session.client)
            // Everything fetched into locals and published in ONE assignment at
            // the end. Publishing `books` first and then continuing for two more
            // round trips rebuilt the scroll content — including whether the
            // Continue card exists, which is the first item and therefore
            // exactly where the refresh control's inset lives — while that
            // control was still expanded. The scroll view then re-measured and
            // adopted the inflated inset as its resting layout, leaving the
            // words permanently pushed down.
            let catalogue = try await service.catalogue()
            let fetched = catalogue.books
            let fetchedStatuses = (try? await service.statuses()) ?? statuses
            let fetchedRatings = (try? await service.myRatings()) ?? ratings
            // The in-memory half of the fence the detached write below checks.
            // Only that half was ever fenced, so a refresh in flight across an
            // account switch published the departed account's catalogue on
            // the arriving account's screen, over the one its own refresh had
            // just put there. And for the session it was asked with: the
            // fence is an account's, and a connect to another server replaces
            // the session and the store under one.
            guard catalogueGeneration == generation, self.session === session else { return }

            // Reconciled, not assigned: a refetch that predates a write still in
            // the queue carries a stale position, and `replaceCatalogue` below
            // would then persist it for the next cold launch to read back.
            //
            // A status this device wrote and the server may not hold yet is
            // kept the same way, for the reason ratings are below. The
            // catalogue is fetched before the queue drains, so a status set
            // offline — by the reader, or after a position write on a book 3.x
            // left with none — came back as the server's old one, the book
            // changed shelves, and the drain then moved it back. Nothing from
            // here to the assignment suspends, so a position recorded while
            // this runs cannot fall between reading `books` and replacing it.
            let known = Dictionary(books.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
            // A book the server listed and this client could not read stays as
            // it was. Left out, it would leave the shelf as if deleted, and
            // `recordPosition` drops a write for a book not in `books`, so a
            // chapter finished while its read-along was being redone would be
            // lost. Its server state goes stale until it can be read again,
            // which is the smaller loss.
            let fresh = fetched.map { fresh in
                guard let mine = known[fresh.uuid] else { return fresh }
                return mine.reconciled(
                    with: fresh, keepingStatus: keepsLocal(.status, fresh.uuid, given: fence))
            }
            let merged = catalogue.shelf(fresh: fresh, previous: books)
            let before = books
            books = merged
            heedServersPlaces(before: before, after: merged)
            history.serverAnswered(before: before, answer: fetched, after: merged, askedAt: askedAt)
            catalogueApplied = true
            lastCatalogue = (generation, catalogue.failures.count)
            reseedGuards(against: merged)
            rebuildDerived()
            statuses = fetchedStatuses
            // Reconciled against the queue, not assigned verbatim. A rating
            // changed offline is still pending, so taking the server's answer
            // wholesale put the old value back on screen — and the drain
            // kicked off below then removed it again a moment later. From the
            // same fence as the statuses, and so with no second read of the
            // queue after the fetch.
            var mergedRatings = fetchedRatings
            for uuid in fence.ratings.union(localWrites.books(.rating, writtenAfter: fence.mark)) {
                if let local = ratings[uuid] { mergedRatings[uuid] = local }
                else { mergedRatings[uuid] = nil }
            }
            ratings = mergedRatings
            loadError = nil
            IssaLog.info("library refreshed", ["books": String(fetched.count)])
            Task { [weak self] in
                await self?.backfillAudiobookManifests(session: session, generation: generation)
            }
            Task { [weak self] in
                await self?.refreshPersonal(session: session, generation: generation)
            }

            // Off the refresh gesture entirely: a full catalogue rewrite and a
            // serial drain of queued writes have no business holding the
            // spinner open.
            //
            // `weak self` for the store as well as the model. `store` used to
            // be captured by value, so `store = nil` in signOut did not stop
            // this — sign-out suspends on its network POST, this Task
            // interleaved, `clearAccountData()` ran its DELETE, and then a full
            // catalogue was written back. The next launch read it with only a
            // `hasCredential` gate in front, which is the leak that gate exists
            // to prevent. The generation is the one taken before the fetch,
            // which the guard above has just confirmed.
            let ratingsToPersist = mergedRatings
            Task { [weak self] in
                guard let self, self.catalogueGeneration == generation, self.session === session
                else { return }
                // What was read. A kept book's row is left as it is: it may hold
                // a position newer than this copy, and with its own row
                // unreadable no later refresh would put that right.
                try? await self.store?.replaceCatalogue(
                    fresh, keeping: catalogue.unreadable, prunes: !catalogue.hasUnnamedRows)
                // Behind the same fence as the catalogue. This write sat in
                // the body above, outside every generation check, and the
                // `rating` table has no account column — so a refresh racing
                // a sign-out persisted the departed account's ratings for the
                // next one to read back at launch.
                guard self.catalogueGeneration == generation else { return }
                try? await self.store?.replaceRatings(ratingsToPersist)
                guard self.catalogueGeneration == generation else { return }
                await self.sendSettledPlaces(before: before, after: merged)
                guard self.catalogueGeneration == generation else { return }
                await self.drainPendingWrites()
            }
        } catch {
            IssaLog.failure("library refresh", error, ["server": serverAddress])
            // A failed refresh is not an empty library when something is cached.
            let cached = books.isEmpty ? ((try? await store?.allBooks()) ?? []) : []
            // Nothing for an account that has since arrived, as the answer
            // above publishes nothing to it. Only the answer was fenced: a
            // departing account's refresh that timed out after the switch
            // reported its failure on the arriving account's screen, so an
            // empty library there read as one that could not be loaded, with
            // the departed account's error, until the reader tried again.
            // After the cache read, the one suspension here, so a switch
            // during it cannot have the departing account's cache published.
            guard catalogueGeneration == generation, self.session === session else { return }
            if !cached.isEmpty {
                books = cached
                catalogueApplied = true
                rebuildDerived()
            }
            lastCatalogue = nil
            loadError = books.isEmpty ? Self.message(for: error) : nil
        }
    }

    /// The re-identify in flight, and the session it is asking about, which a
    /// refresh of that same session arriving meanwhile waits for rather than
    /// asking again.
    ///
    /// Keyed by the session. It was one slot for whatever was in flight, and
    /// nothing cleared it when the session it asked about was let go — so
    /// after leaving a server whose identity call hung, the next account's
    /// refreshes, its first load included, waited out that call (minutes, on
    /// an address that answers nothing), and a session of its own that was
    /// `.failed` was then let through without ever being asked.
    private var reidentifying: (session: Session, task: Task<Void, Never>)?

    /// Asks the server again whose token this is, when the last time it was
    /// asked got no answer — and says whether the refresh should go on.
    ///
    /// A `.failed` session is one whose identity call never came back: a cold
    /// launch offline, a server briefly down. Nothing asked again. The
    /// capabilities are probed only once an identity answers, so the session
    /// spent the rest of its life on the baseline — Settings hid its server
    /// version and its account, and the rule's permission guard failed open —
    /// however well its refreshes went once the network was back. And whose
    /// library a refresh fetched into and drained from was never confirmed: a
    /// token left by an adopt whose identity call failed is the arriving
    /// account's, and the refresh merged its catalogue into the departed
    /// account's and posted that account's queued writes with it.
    ///
    /// Asked as the restore asks it, draining paused around the identity call
    /// and the hand-over after it. In a task of its own rather than the
    /// refresh's, so a refresh cancelled part-way — a pull to refresh whose
    /// screen went away — cannot strand the session half signed in: an
    /// identity call that sees its task cancelled leaves the state where it
    /// was, which here would be `.signingIn` for good.
    ///
    /// Only `GET /api/v2/user`, which every server generation this app talks
    /// to serves, and the probes `Session` already makes on an identity that
    /// answers.
    ///
    /// - Returns: false when there is nothing to fetch for — the server, just
    ///   asked, refused the token, which `phase` now says, or the session was
    ///   replaced while it was being asked about. A session that was not asked
    ///   about, whatever its state, and one still without an answer refresh as
    ///   they always have.
    private func reidentifyIfFailed(_ session: Session) async -> Bool {
        if let reidentifying, reidentifying.session === session {
            await reidentifying.task.value
        } else if case .failed = session.state {
            let asking = Task { await reidentify(session) }
            reidentifying = (session, asking)
            await asking.value
            // Only its own: another session's may have taken the slot since.
            if reidentifying?.task == asking { reidentifying = nil }
        } else {
            return true
        }
        guard self.session === session else { return false }
        switch session.state {
        case .expired, .signedOut: return false
        case .signedIn, .signingIn, .failed: return true
        }
    }

    /// The identity call, the hand-over and what follows from the answer.
    private func reidentify(_ session: Session) async {
        let paused = mutations
        await paused?.pauseDraining()
        await session.restore()
        let state = session.state
        // Only for the session still in use. One replaced while this was
        // asked — signed out, or left for another server — has already been
        // handed over from, and has nothing here to hand over to.
        if self.session === session, case let .signedIn(user) = state {
            await accountResolved(user, on: session.serverURL)
            identified(session)
        }
        await paused?.resumeDraining()
        guard self.session === session else { return }
        switch state {
        case .signedIn:
            // What `enterLibrary` does for a session that signs in, which this
            // one never had done: a hand-over above retired the queue, and the
            // account the server has now named is the one to remember.
            ensureMutationQueue()
            await recordSignedInAccount()
        case .expired, .signedOut:
            // The server refused the token, or there was none left to ask
            // with. Fetching with it would fail the same way, and the notice
            // that keeps the server and makes signing in again one tap is the
            // honest screen.
            phase = .expired
            loadError = nil
        case .failed, .signingIn:
            // Still no answer: nothing is known that was not known before.
            break
        }
    }

    /// Sends anything written while there was no connection.
    ///
    /// - Parameter waitingForInFlight: wait for a drain already running rather
    ///   than declining. `true` only from `flushOpenReaders`, the exit path,
    ///   where declining meant sending nothing and there is no next enqueue to
    ///   try again.
    ///
    /// Not while nobody knows whose token the session holds. The keychain
    /// holds whichever token was installed last, and one an adopt installed
    /// can be another account's than the rows queued under it: a launch whose
    /// identity call failed kept the cached shelf up and the queue running,
    /// and the next page turn or the network coming back posted the departed
    /// account's positions, statuses and ratings with the arriving account's
    /// bearer. The rows wait, durable, for an identity — which the network
    /// coming back asks for (`cameBackOnline`), as does any refresh, and as
    /// a drain refused here does (`retryIdentityIfFailed`).
    public func drainPendingWrites(waitingForInFlight: Bool = false) async {
        guard let session, let mutations else { return }
        guard identityIsKnown(for: session) else {
            // Every queued page turn, status and rating ends in a drain, so
            // this is where a session that could not be identified is seen
            // to be holding writes back. Asked again from here, not sent.
            retryIdentityIfFailed()
            return
        }
        _ = await MutationDrain(queue: mutations, client: session.client)
            .drain(waitingForInFlight: waitingForInFlight)
        pendingWrites = (try? await mutations.count) ?? 0
    }

    /// Whether the server has said whose token `session` holds — or, for a
    /// session no identity route has been through, at least not said that it
    /// could not tell. `.failed` is an identity call that never came back,
    /// and `.signingIn` one still out.
    private func identityIsKnown(for session: Session) -> Bool {
        guard unidentifiedSession !== session else { return false }
        switch session.state {
        case .failed, .signingIn: return false
        case .signedIn, .signedOut, .expired: return true
        }
    }

    /// The network is back: send what waited for it.
    ///
    /// Unless nobody has asked whose token the session holds — a launch that
    /// came up offline, its shelf on screen. Then the refresh goes first: it
    /// asks (`reidentifyIfFailed`), hands over if the token is another
    /// account's, and drains behind its own fence. A bare drain here was what
    /// sent the departed account's rows with the arriving account's bearer.
    func cameBackOnline() async {
        resumeSeriesEbooks()
        if let session, phase == .ready, case .failed = session.state {
            await refreshLibrary()
        } else {
            await drainPendingWrites()
            await checkKeptPlaces()
        }
    }

    /// The least time between two of `retryIdentityIfFailed`'s questions, in
    /// seconds. A property so a test can shorten it.
    @ObservationIgnored var identityRetryCooldown: TimeInterval = 60
    /// When `retryIdentityIfFailed` last asked; set as it starts.
    @ObservationIgnored var lastIdentityRetry: Date?

    /// Asks the server again whose token this is, when the last time it was
    /// asked got no answer and the network has not gone away to come back.
    ///
    /// `cameBackOnline` asks on the network's return, and nothing else asked
    /// on its own. A launch that could not reach the server on a device that
    /// never lost its network — a home server seen from mobile data, a
    /// server restarting — kept the session `.failed` with the library open,
    /// and every page turn, status and rating waited behind the gate in
    /// `drainPendingWrites` until the reader happened to pull to refresh. So
    /// a drain the gate refuses asks from here, as does the app coming to the
    /// front, and a listening session in a pocket recovers within a minute.
    ///
    /// The gate is not loosened, and this never drains on its own. The
    /// identity call and the hand-over after it run with draining paused
    /// (`reidentify`), and an answer naming another account retires the
    /// departed account's queue before the identity is known. What is sent
    /// afterwards goes through `refreshLibrary`'s fenced drain, or a later
    /// one that passes the gate again. An identity that still fails stops
    /// there, with no catalogue fetch, so a server out of reach is asked
    /// `GET /api/v2/user` at most once a minute.
    ///
    /// Only for a `.failed` session in a ready library. One still being asked
    /// about, or one no identity route has asked about yet, has a path of its
    /// own; and a session `connect` is leaving is not asked about at all.
    func retryIdentityIfFailed() {
        guard let session, case .failed = session.state, phase == .ready,
              session !== departingSession
        else { return }
        let now = Date()
        if let last = lastIdentityRetry, now.timeIntervalSince(last) < identityRetryCooldown { return }
        lastIdentityRetry = now
        IssaLog.info("asking again whose session this is")
        Task { [weak self] in
            guard let self else { return }
            _ = await self.reidentifyIfFailed(session)
            // What `cameBackOnline` does for a session that is now known: a
            // refresh, whose own re-identify passes at once, and whose drain
            // runs behind its fence.
            guard self.session === session, case .signedIn = session.state else { return }
            await self.refreshLibrary()
        }
    }

    /// The status and rating writes a server's answer may not include yet, as
    /// they stood just before the request for it was sent.
    ///
    /// A refresh that took the server's status or rating as given put back
    /// whatever the queue had not drained yet: the old value flashed on
    /// screen and the drain then removed it again, and a status is written
    /// for the reader often now — after the first position on a book 3.x left
    /// with none — so the flicker followed every offline start of a new book.
    private struct UnsentFence {
        /// Where `LocalWrites` stood. A write begun after this is not in the
        /// sets below, and may not be in the answer either.
        let mark: LocalWrites.Mark
        /// Books with a status write in the queue or on its way into it.
        let statuses: Set<String>
        /// The same for ratings.
        let ratings: Set<String>
    }

    /// Takes the fence, before the fetch it guards.
    ///
    /// The mark and the writes in flight first, with nothing suspending
    /// between them, then one read of the queue for both kinds. That covers
    /// every write that could be missing from the answer. One begun after the
    /// mark is caught by its stamp. One begun before it was either still on
    /// its way into the queue, and is in flight here; or in the queue, and is
    /// read here — a row leaves the queue only once the server has answered
    /// for it; or it had already been sent and answered for, before the
    /// request this fence guards was even made, so the answer includes it.
    ///
    /// One read where there were two after every catalogue fetch — statuses
    /// and ratings read the whole table separately, and the per-book refresh
    /// and the rule each asked their own way, three spellings of "not sent
    /// yet" that had already drifted apart.
    private func unsentFence() async -> UnsentFence {
        let mark = localWrites.mark
        var statuses = localWrites.inFlight(.status)
        var ratings = localWrites.inFlight(.rating)
        for row in (try? await mutations?.pending()) ?? [] {
            switch row.kind {
            case .status: statuses.insert(row.bookUUID)
            case .rating: ratings.insert(row.bookUUID)
            case .position: continue
            }
        }
        return UnsentFence(mark: mark, statuses: statuses, ratings: ratings)
    }

    /// Whether a merge must keep this device's value over the server's: the
    /// write was unsent when the fence was taken, or has begun since.
    ///
    /// Positions are never asked: they carry a timestamp, and
    /// `reconciled(with:)` keeps the newer one on its own.
    private func keepsLocal(
        _ kind: MutationQueue.Kind, _ bookUUID: String, given fence: UnsentFence,
    ) -> Bool {
        let unsent: Set<String> = switch kind {
        case .status: fence.statuses
        case .rating: fence.ratings
        case .position: []
        }
        return unsent.contains(bookUUID)
            || localWrites.books(kind, writtenAfter: fence.mark).contains(bookUUID)
    }

    /// Records a write locally, then attempts it.
    ///
    /// The queue is written first so that losing the connection mid-request
    /// still leaves the intent recorded.
    public func enqueue(
        _ kind: MutationQueue.Kind, bookUUID: String, payload: some Encodable,
        supersedes ordering: Double? = nil,
    ) async {
        // Both halves logged. A write that vanishes here leaves no other trace:
        // the in-memory book has already moved, `pendingWrites` stays at zero,
        // and the next refresh re-persists the position the server never took —
        // so nothing downstream can ever notice. That is how a whole build
        // shipped with no queue at all.
        guard let mutations else {
            IssaLog.warning("write dropped: no queue", [
                "book": bookUUID, "kind": String(describing: kind),
            ])
            return
        }
        guard let data = try? JSONEncoder().encode(payload) else {
            IssaLog.warning("write dropped: not encodable", [
                "book": bookUUID, "kind": String(describing: kind),
            ])
            return
        }
        do {
            // A rating by its own way in, which keeps what an earlier one still
            // waiting had to say.
            let recorded = if let rating = payload as? MutationDrain.RatingPayload {
                try await mutations.enqueueRating(rating, bookUUID: bookUUID)
            } else {
                try await mutations.enqueue(kind, bookUUID: bookUUID, payload: data, supersedes: ordering)
            }
            if !recorded {
                // Not a loss — a newer write for this book is already queued and
                // is the only remaining copy of where the reader is. Rare enough
                // (it takes a clock going backwards) to be worth a line when it
                // does happen.
                IssaLog.info("write superseded by a queued newer one", [
                    "book": bookUUID, "kind": String(describing: kind),
                ])
            }
        } catch {
            IssaLog.failure("write dropped: queue refused it", error, [
                "book": bookUUID, "kind": String(describing: kind),
            ])
            return
        }
        pendingWrites = (try? await mutations.count) ?? 0
        await drainPendingWrites()
    }

    // MARK: - Arranging the library

    /// How the shelf is sorted and filtered. Persisted, because a reader who
    /// prefers to sort by author means it next launch too.
    public var arrangement = LibraryArrangement.restored() {
        didSet {
            arrangement.store()
            rebuildArranged()
        }
    }

    /// The library as arranged, which is what every shelf view should show.
    ///
    /// Stored rather than computed: it was rebuilding a `BookContentService`
    /// and, for the downloaded shelf, stat-ing every book on every access — and
    /// a SwiftUI body reads it more than once per frame.
    public private(set) var arrangedBooks: [Book] = []

    /// Author name to their books, for the book screen's "More by…" rail.
    ///
    /// `LibraryDerivation.byAuthor` builds this by grouping the whole library,
    /// and it is a computed property — so reading it from a view body grouped
    /// the whole library, and `relatedRails` read two of them. That body
    /// re-runs on every debounced position save, which while narrating is
    /// every two seconds. Authors do not change with a page turn.
    public private(set) var booksByAuthor: [String: [Book]] = [:]
    public private(set) var booksByNarrator: [String: [Book]] = [:]
    /// Tag name to its books, each once, for the tag page and for deciding
    /// which of a book page's tag chips lead anywhere. Memoised for the reason
    /// `booksByAuthor` is: both are read from view bodies.
    ///
    /// Grouped like the other two, so these copies keep the positions they
    /// had when the catalogue last changed. A screen that draws progress from
    /// them resolves each book through `bookByUUID`, which a position does
    /// move.
    public private(set) var booksByTag: [String: [Book]] = [:]

    /// The catalogue by uuid.
    ///
    /// `BookDetailView` re-resolves its book from `app.books` on every line it
    /// draws — deliberately, so status, rating and progress stay honest — and
    /// that was a linear scan of the library, fifty-two times per body. Rebuilt
    /// with the position-dependent state rather than with the facets, because
    /// the whole point of re-resolving is that a position change must show.
    public private(set) var bookByUUID: [String: Book] = [:]

    /// How many times everything derived from the catalogue was rebuilt, for
    /// the tests that pin when it is not.
    @ObservationIgnored private(set) var derivedRebuilds = 0

    /// Whether `books` is a catalogue yet: a cached one or a server's has been
    /// applied since this account arrived. `init` rebuilds before either, with
    /// nothing in `books`, and the widget's list is not to be reconciled
    /// against that — a launch offline would lose the list and its art.
    /// A loaded catalogue that is genuinely empty still counts.
    @ObservationIgnored var catalogueApplied = false

    /// Recomputes everything derived from the catalogue.
    func rebuildDerived() {
        derivedRebuilds += 1
        facets = LibraryFacets(books: books, downloadedUUIDs: downloadedUUIDs)
        rails = LibraryRails(books: books)
        let derivation = LibraryDerivation(books: books)
        booksByAuthor = derivation.byAuthor
        booksByNarrator = derivation.byNarrator
        // From the rails' own pass: grouping the library by tag is theirs.
        booksByTag = rails.byTag
        rebuildAfterPositionChange()
    }

    /// The part of the above a position can move: the Continue card, the
    /// Reading tab's order, and the arrangement when it sorts by recency or
    /// progress. The facets and the rails — shelves, tags, series, what is
    /// downloaded — change with a page turn only when it moves a book with no
    /// status to another shelf, which `recordPosition` checks for; this path
    /// runs on every debounced save while narrating.
    private func rebuildAfterPositionChange() {
        // The widget's "also reading" list follows the catalogue and every
        // position in it; the publisher decides whether anything it draws
        // moved before it writes or reloads anything.
        if catalogueApplied {
            currentBookPublisher.updateLibrary(books, session: session)
        }
        readingHome = ReadingHome(books: books, rails: rails)
        bookByUUID = Dictionary(books.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        rebuildArranged()
    }

    /// Whether the Library shows its browse rails or the flat, sortable grid.
    ///
    /// On the model rather than in the view, because the Reading tab's "See
    /// all" and every rail's "See all" have to set it and the Library has to
    /// notice. Deliberately not a field of `LibraryArrangement`: a mode flip
    /// must not persist and re-sort the grid.
    public enum LibraryMode: String, Sendable { case browse, all }

    public var libraryMode: LibraryMode = AppModel.restoredLibraryMode() {
        didSet { UserDefaults.standard.set(libraryMode.rawValue, forKey: AppModel.libraryModeKey) }
    }

    private static let libraryModeKey = "issa.library.mode"

    private static func restoredLibraryMode() -> LibraryMode {
        UserDefaults.standard.string(forKey: libraryModeKey).flatMap(LibraryMode.init) ?? .browse
    }

    /// Opens the flat grid on one shelf — what every "See all" does.
    ///
    /// One assignment to `arrangement`, so its observer stores and re-sorts
    /// once rather than once per field. Fields not named keep their values,
    /// except the tags: a shelf asked for by name is that shelf, not that
    /// shelf narrowed by whatever tags were last picked.
    public func showAllBooks(
        shelf: LibraryArrangement.Shelf, tags: Set<String> = [], sort: LibraryArrangement.Sort? = nil,
    ) {
        arrangement = LibraryArrangement(
            sort: sort ?? arrangement.sort, ascending: sort == nil ? arrangement.ascending : false,
            shelf: shelf, tags: tags,
        )
        libraryMode = .all
    }

    private func rebuildArranged() {
        arrangedBooks = arrangement.apply(to: books) { downloadedUUIDs.contains($0.uuid) }
    }

    /// Deletes one downloaded edition, everything that came with it, and the
    /// record that it was ever downloading.
    ///
    /// Shared, because readaloud audio is extracted alongside the file and
    /// forgetting it silently orphans hundreds of megabytes — a second copy of
    /// this in another screen is a second chance to forget.
    public func removeDownload(_ book: Book, format: BookContentService.Format) {
        removeDownload(bookUUID: book.uuid, format: format)
    }

    /// The same, named by uuid, for a file whose book is no longer in the
    /// catalogue.
    ///
    /// Those files are precisely the ones with no row on any screen: the
    /// storage headline counts the whole Books directory while every band sums
    /// books still in the library, so a download whose book has left was in the
    /// total, absent from the bar, and impossible to delete from the interface
    /// at all. Nothing in a removal ever needed the `Book`.
    public func removeDownload(bookUUID: String, format: BookContentService.Format) {
        #if !os(tvOS)
        // Asked before the mark goes with the file below.
        let wasSeriesCopy = format == .ebook && BookContentService.isSeriesHidden(bookUUID: bookUUID)
        #endif
        // Before a byte is touched, and before `BookContentService.removeDownload`
        // in particular: the EPUB a reader is narrating from goes in that call,
        // not only the derived files below it.
        stopPlayback(of: bookUUID, format: format)
        let job = DownloadManager.Job(bookUUID: bookUUID, format: format)
        // Cancel, then clear — and both before the file is touched.
        //
        // `clear` only forgets the state row; the transfer carries on, and when
        // it lands `didFinishDownloadingTo` moves the file into place. So
        // removing a download that was still arriving deleted nothing and the
        // book reappeared a minute later. The Downloads section lists in-flight
        // and on-disk items together, which puts that one tap away.
        downloads?.cancel(job)
        downloads?.clear(job)
        downloadRefusals[job] = nil
        // No session needed: this is a file being deleted, and requiring an
        // `APIClient` for it is why a reader who had signed out keeping their
        // downloads could not remove one.
        BookContentService.removeDownload(bookUUID: bookUUID, format: format)
        releaseDerivedFiles(for: bookUUID, format: format)
        refreshDownloadedSet(after: job)
        #if !os(tvOS)
        // A download the reader removed, now that it has really gone: the
        // undo window, if there was one, has closed. The series' ebooks
        // fetched for it go if no other later book needs them. A hidden copy
        // removed is no reason to look; it is one of them.
        if wasSeriesCopy {
            seriesEbookQueue.removeAll { $0 == bookUUID }
        } else {
            cleanUpSeriesEbooks()
        }
        #endif
    }

    /// Stops a transfer that has not finished, and takes nothing else with it.
    ///
    /// The X on a transfer row called `removeDownload`, which is a *book*
    /// removal: it released the publisher face and the question index as well.
    /// So cancelling a download started by mistake destroyed derived data
    /// belonging to a different edition of that book already on the device —
    /// the reader tapped a cross on a progress bar and lost the index of the
    /// copy they were reading.
    ///
    /// What a cancel legitimately touches is this job: the transfer, its row,
    /// and its own file if one somehow landed. `DownloadManager.cancel` fences
    /// the job's in-flight completion, so a file that arrives immediately after
    /// this is discarded rather than moved into place.
    ///
    /// The file is removed rather than assumed absent because a transfer can
    /// complete between the tap and this line, and a download the reader
    /// stopped must not be left on the device unmentioned.
    public func cancelDownload(_ job: DownloadManager.Job) {
        downloads?.cancel(job)
        downloads?.clear(job)
        // A refusal is listed as a transfer row, and this is that row's X.
        downloadRefusals[job] = nil
        // A transfer that landed before the tap has a file, and something may
        // already be reading it; only what reads this edition is stopped,
        // as a removal stops it.
        stopPlayback(of: job.bookUUID, format: job.format)
        BookContentService.removeDownload(bookUUID: job.bookUUID, format: job.format)
        // Named, as `removeDownload` names its edition: when that file was
        // the book's last, the sweep otherwise took it for one that left
        // behind the app's back and stopped everything playing the book — a
        // stream of it included, which reads nothing on this device.
        refreshDownloadedSet(after: job)
    }

    /// Everything a download leaves behind on disk once its file has gone.
    ///
    /// Idempotent — every step is "remove it if it is there" — because it runs
    /// from `removeDownload` and again from the reconciliation sweep below,
    /// and on the ordinary path it runs from both.
    ///
    /// Called *after* the file has been deleted, which is what lets the check
    /// below be a question about the disk rather than about intent.
    private func releaseDerivedFiles(for bookUUID: String, format: BookContentService.Format?) {
        // Narration extracted from the read-along for playback. Keyed on the
        // format when one is named, because it is derived from that file
        // specifically; the sweep names none, because by then it cannot tell
        // which file went.
        if format == nil || format == .readaloud {
            // Revoked before the removal, never after. `removeExtractedAudio`
            // takes the same lock the extraction holds, so on this actor the
            // removal would otherwise *wait* for a cold open of a long
            // read-along to finish writing all hundred and seventy-six files —
            // and then delete them, having frozen the app throughout. See
            // `ReaderModel.cancelNarrationExtraction`.
            readers[bookUUID]?.cancelNarrationExtraction()
            AudioExtraction.removeExtractedAudio(for: bookUUID)
        }

        // The remaining two belong to the book, not to the edition that just
        // went, and this method deleted them unconditionally. A book with a
        // read-along *and* an ebook on the device therefore lost its publisher
        // face and its whole question index when either one was removed — data
        // derived from the copy still sitting on disk, and discovered only on
        // the next open, when the book was set in the fallback face and the
        // questions it had been indexed for started again from nothing.
        //
        // `DownloadsInventory.departed` states the rule this has to honour: "a
        // book that lost one of two editions has not departed". So the disk is
        // asked, and these go only when the last edition carrying the book's
        // text has gone. The sweep reaches here for books with no file left at
        // all, so it is unaffected.
        guard !BookContentService.hasDownloadedText(bookUUID: bookUUID) else { return }

        // The publisher's own face, extracted on every open of a book that
        // ships one. Nothing removed these: `Fonts/<uuid>/` accumulated one
        // directory per book for the life of the install, uncounted by the
        // storage screen and unreachable from the interface. Only the
        // subdirectory — faces at the root of `Fonts/` were imported by the
        // reader and are theirs.
        CustomFonts.removeExtracted(bookUUID: bookUUID)
        #if !os(tvOS)
        // The question index is derived from the file that has just gone, so it
        // is orphaned the moment this returns — and it is text out of the
        // reader's book sitting in a database nothing will ever open again.
        ask?.remove(bookUUID: bookUUID)
        #endif
    }

    /// Silences whatever is playing a book whose files are about to be deleted.
    ///
    /// The extracted narration is played straight out of the directory
    /// `releaseDerivedFiles` removes, through a `.files` source, and nothing
    /// asked whether anything was reading from it. The current item played on
    /// and the next `advance()` found the file gone: mid-drive the book stopped
    /// dead, leaving a log line, a Now Playing tile for a book that would not
    /// resume, and no transport control anywhere that could put it right.
    ///
    /// The same two lines sign-out uses, for the same reason — see
    /// `leaveAccount` — and both are needed: an audiobook plays
    /// through `listening`, a read-along through the reader's own coordinator,
    /// and a removal cannot know which the listener chose.
    ///
    /// It does know which *file* is going, though, and that used to be thrown
    /// away: this keyed on the book uuid alone while `releaseDerivedFiles`
    /// beside it is format-aware. So deleting the ebook of a book whose
    /// audiobook was streaming out of the car silenced the drive, having
    /// deleted nothing the engine was reading.
    ///
    /// - Parameter format: the edition being removed, or nil for the
    ///   reconciliation sweep — which cannot tell which file went, so
    ///   everything playing this book goes.
    private func stopPlayback(of bookUUID: String, format: BookContentService.Format?) {
        if listeningBook?.uuid == bookUUID,
           Self.removalSilencesListening(reading: listeningFormat, removing: format) {
            stopListening(nowPlaying: nowPlayingController)
        }
        if narratingBookUUID == bookUUID, Self.removalSilencesNarration(removing: format) {
            stopNarration()
        }
        // And the hand-off in flight, which owns neither of the two above yet.
        // A hand-off suspended at `resumeNarration` has already paused the car
        // engine and is about to start the read-along; left alone it would then
        // claim the book through `narrationDidStart` and attach Now Playing to
        // an extraction that is on its way off the disk. Dropping the claim is
        // what makes it stand down — see `handingOffBook`.
        //
        // On the same terms as narration, because that is what a hand-off
        // starts: out of the read-along's own text and its extracted chunks.
        if handingOffBook == bookUUID, Self.removalSilencesNarration(removing: format) {
            handingOffBook = nil
        }
        // And a start that has claimed the book but not yet reached
        // `attachListening`. For the whole manifest fetch, chunk extraction and
        // duration measurement — seconds on a long book — `listeningBook` was
        // still nil, so a removal saw nothing playing and did nothing; the start
        // then woke up and installed a coordinator over files that had just been
        // deleted. On the same terms as the engine, because the claim carries
        // which download the start expects to read.
        if startingListening?.bookUUID == bookUUID,
           Self.removalSilencesListening(reading: startingListening?.format, removing: format) {
            startingListening = nil
            // Dropping the claim stops the *start*. It does not stop the work:
            // `Task.detached` does not inherit cancellation, so without this the
            // extraction carried on inflating several hundred megabytes back
            // into the directory this removal is about to delete — which is how
            // a removal came to free nothing at all.
            listeningExtraction?.cancel()
        }
    }

    /// Whether deleting one edition takes the audiobook engine with it.
    ///
    /// Three answers, and the two nils are the interesting ones. No format at
    /// all is the sweep, which knows only that the book's files have gone —
    /// everything stops. No `reading` is a *stream*, and no removal can silence
    /// a book the device never held: stopping a stream because a download was
    /// deleted would be a fresh bug in place of the fixed one. Otherwise the
    /// engine stops exactly when the file it is reading is the file going away.
    static func removalSilencesListening(
        reading: BookContentService.Format?, removing removed: BookContentService.Format?,
    ) -> Bool {
        guard let removed else { return true }
        guard let reading else { return false }
        return reading == removed
    }

    /// And whether it takes the read-along with it.
    ///
    /// Narration is only ever built from the `.readaloud` package —
    /// `ReaderModel.prepareNarration` hands `AudioExtraction` that file and no
    /// other — so a reader opened on an `.ebook` has an empty timeline, a nil
    /// `readalong`, and cannot be the thing making a sound. Removing the ebook
    /// therefore stops nothing. What it *does* still take is the publisher face
    /// and the question index, and only when it was the last text on the
    /// device: that is `releaseDerivedFiles`' rule, and neither of those is
    /// playback.
    static func removalSilencesNarration(removing removed: BookContentService.Format?) -> Bool {
        removed == nil || removed == .readaloud
    }

    /// Re-reads which books have files on disk, and cleans up after any that
    /// went without being removed.
    ///
    /// Called when a download finishes, when one is deleted, on sign-out, when
    /// the app comes forward — a transfer can complete while backgrounded — and
    /// when a car connects.
    /// A directory this cannot read leaves both the set and the sweep alone.
    /// The read used to be coalesced to an empty set, and every caller below
    /// then agreed that the reader had deleted their entire library: the shelf
    /// emptied, and `reconcileDownloads` deleted every book's question index,
    /// extracted narration and publisher font, none of which comes back. An
    /// unreadable directory is a fact about this moment, not about the disk —
    /// the last set it did read is a better answer than a wrong one, and the
    /// next refresh is a few seconds away.
    public func refreshDownloadedSet() {
        refreshDownloadedSet(after: nil)
    }

    /// The same, after a removal of the reader's.
    ///
    /// - Parameter removal: the edition `removeDownload` has just deleted, if
    ///   that is why the set is being read. The sweep finds the book gone when
    ///   it was the last edition, and would stop everything playing it as if
    ///   the file had left behind the app's back — a stream included, which
    ///   no removal may silence (`removalSilencesListening`). The removal has
    ///   already stopped what was reading that edition, knowing which it was,
    ///   so the sweep leaves that book's playback to it.
    private func refreshDownloadedSet(after removal: DownloadManager.Job?) {
        let previous = downloadedOnDisk
        // By edition, so the one read answers both "which books are here" and
        // "which of them can be played with no signal".
        guard let reading = try? BookContentService.readDirectory() else {
            IssaLog.warning("could not read the downloads directory; keeping the last set",
                            ["kept": String(previous.count)])
            return
        }
        let editions = reading.editions
        downloadedOnDisk = Set(editions.keys)
        downloadedAudioOnDisk = DownloadsInventory.booksWithAudio(in: editions)
        textOnDisk = Set(editions.lazy.filter { $0.value.contains(where: \.carriesText) }.map(\.key))
        hiddenOnlyOnDisk = downloadedOnDisk.subtracting(reading.visibleEditions.keys)
        applySeriesMarks(reading)
        applyPendingRemovalToDownloadedSet()
        // After a successful read, so a screen does not re-scan a directory
        // this call could not read either.
        downloadsRevision &+= 1
        // Against the disk's own reading, both times. The sweep asks which
        // books lost their last *file*, and a removal inside its undo window has
        // deliberately lost none yet — reconciling against the set the window
        // has already been subtracted from would delete the very derived files
        // the deferral exists to keep recoverable.
        reconcileDownloads(previouslyDownloaded: previous, after: removal)
    }

    /// Recomputes `downloadedUUIDs` and `downloadedAudioUUIDs` from the disk's
    /// answer and the open window.
    ///
    /// Called whenever either changes. The pending removal costs at most three
    /// `stat`s and only while a toast is up, which is the price of the shelf and
    /// the car agreeing with the screen the reader is looking at.
    ///
    /// The same three answer for both sets. The book leaves the first when the
    /// window holds its last edition, and the second when it holds its last
    /// edition with audio: a read-along on its way out is off the car's shelf
    /// at once, whether or not the ebook beside it is staying.
    private func applyPendingRemovalToDownloadedSet() {
        let visibleOnDisk = visibleDownloadsOnDisk
        guard let pending = pendingRemoval else {
            downloadedUUIDs = visibleOnDisk
            setDownloadedAudio(downloadedAudioOnDisk)
            return
        }
        var remaining = BookContentService
            .downloadedFormats(bookUUID: pending.bookUUID)
            .subtracting([pending.format])
        if seriesHiddenEbooks.contains(pending.bookUUID) { remaining.remove(.ebook) }
        downloadedUUIDs = remaining.isEmpty
            ? visibleOnDisk.subtracting([pending.bookUUID])
            : visibleOnDisk
        setDownloadedAudio(remaining.contains(where: \.carriesAudio)
            ? downloadedAudioOnDisk
            : downloadedAudioOnDisk.subtracting([pending.bookUUID]))
    }

    /// The books the reader downloaded, as the disk has them: `downloadedUUIDs`
    /// before the undo window is applied.
    ///
    /// A book whose only file is a series' hidden copy is not one the reader
    /// downloaded: not on the shelf, not counted, not offered. A book whose
    /// removal is still in its window is: Undo brings it back, so what the
    /// series' copies are kept for (`cleanUpSeriesEbooks`) counts it until the
    /// removal is carried out, which asks again.
    var visibleDownloadsOnDisk: Set<String> { downloadedOnDisk.subtracting(hiddenOnlyOnDisk) }

    /// Only a change is assigned. Nothing but the car watches this set, every
    /// refresh arrives here, and nearly all of them find what was already
    /// there: an assignment of the same set would still tell the car's lists
    /// to reload, mid-drive, for nothing.
    private func setDownloadedAudio(_ current: Set<String>) {
        guard downloadedAudioUUIDs != current else { return }
        downloadedAudioUUIDs = current
    }

    /// Whether this edition is on the device and staying there.
    ///
    /// The per-edition question, which `downloadedUUIDs` cannot answer: it is
    /// keyed by book, and a book with a read-along and an ebook on the device is
    /// one entry. Everything in the app that asks about a *format* should ask
    /// here rather than `BookContentService.isDownloaded`, which knows only
    /// about the filesystem and so cannot see a removal that has been decided
    /// but not yet carried out.
    public func isDownloaded(_ book: Book, format: BookContentService.Format) -> Bool {
        isDownloaded(bookUUID: book.uuid, format: format)
    }

    public func isDownloaded(bookUUID: String, format: BookContentService.Format) -> Bool {
        guard pendingRemoval?.bookUUID != bookUUID || pendingRemoval?.format != format
        else { return false }
        // An ebook fetched on its own for "Ask across a series" is not one the
        // reader downloaded: Read, the book screen and the menus go on as if
        // it were not here, and the reader wanting it takes its mark away
        // (`adoptSeriesEbook`). One more `stat`, and only for the ebook.
        if format == .ebook, BookContentService.isSeriesHidden(bookUUID: bookUUID) { return false }
        return BookContentService.downloadedFormats(bookUUID: bookUUID).contains(format)
    }

    /// Runs the rest of a removal for every book whose files went behind the
    /// app's back.
    ///
    /// `downloadedUUIDs` is read from the disk rather than maintained, because
    /// a download can leave without this app deleting it. On an Apple TV every
    /// download lives in Caches, which the system may reclaim under storage
    /// pressure — that is the platform's contract, not a choice (see
    /// `StorageRoot`). A restore, a failed move, a file removed underneath us:
    /// same shape. In each case the extracted narration, the publisher's font
    /// and the question index stay behind, and the index in particular is the
    /// text of the reader's book — which PRIVACY.md promises is "deleted when
    /// you delete the download or sign out".
    ///
    /// It is also what keeps a car honest. CarPlay is its own scene and can be
    /// alive while the phone app never goes active, and the offline shelf
    /// filters on nothing but `downloadedAudioUUIDs`, which the same read
    /// fills: the car offered a book whose file had gone, playback fell back
    /// to streaming, and in a tunnel that is silence.
    ///
    /// Takes the previous set rather than keeping one of its own, so there is
    /// exactly one definition of "what is downloaded" and it is the disk.
    /// - Parameter removal: the edition a removal of the reader's has just
    ///   deleted, whose book's playback that removal has already settled.
    func reconcileDownloads(
        previouslyDownloaded previous: Set<String>, after removal: DownloadManager.Job? = nil,
    ) {
        // Against the disk's reading, not `downloadedUUIDs`. That set has a
        // removal still inside its undo window subtracted from it, and a book
        // whose only edition is in the window has lost no file: diffed against
        // it, any refresh in those six seconds — another download finishing,
        // the app coming forward, a car connecting — took the book for one
        // that had left, stopped its playback and deleted its extracted
        // narration while the file sat on disk. Undo then put back a book
        // whose narration had to be extracted again from the start.
        let departed = DownloadsInventory.departed(from: previous, to: downloadedOnDisk)
        guard !departed.isEmpty else { return }
        for bookUUID in departed {
            // The sweep deletes the same narration directory a removal does, so
            // it needs the same courtesy: a book whose file left behind the
            // app's back can still be the one playing. See `stopPlayback`.
            // No format, for the same reason `releaseDerivedFiles` gets none:
            // by here the files have already gone and there is nothing left to
            // ask which of them it was. Except for the book a removal has just
            // taken its last edition from: that removal knew the edition, and
            // stopped exactly what was reading it.
            if removal?.bookUUID != bookUUID {
                stopPlayback(of: bookUUID, format: nil)
            }
            releaseDerivedFiles(for: bookUUID, format: nil)
        }
        IssaLog.info("reconciled downloads", ["gone": String(departed.count)])
    }

    // MARK: - Removing a download the reader can take back

    /// A removal waiting out its undo window.
    public struct PendingRemoval: Identifiable, Sendable, Equatable {
        public let bookUUID: String
        public let format: BookContentService.Format
        /// For the toast — "Removed Dracula" — because the row it came from is
        /// off the screen by the time the toast is drawn.
        public let title: String
        public var id: String { "\(bookUUID)-\(format.rawValue)" }
    }

    /// The one removal that can still be taken back, if any.
    ///
    /// One at a time, like Mail's undo send: a second removal commits the first
    /// rather than queueing, because a toast that could mean any of three rows
    /// is not an undo.
    ///
    /// The `didSet` rather than a call at each of the four sites that assign
    /// this. Missing one is precisely the bug being fixed here: `pendingRemoval`
    /// was honoured by the rows of one section and by nothing else, so every
    /// other surface in the app spent the window offering a file that was about
    /// to be deleted.
    public private(set) var pendingRemoval: PendingRemoval? {
        didSet { applyPendingRemovalToDownloadedSet() }
    }
    private var pendingRemovalTask: Task<Void, Never>?

    /// How long the toast stands.
    public static let removalUndoWindow: Duration = .seconds(6)

    /// Hides an edition now and deletes it when the undo window closes.
    ///
    /// Deferred rather than undone, and that is the whole point. The section
    /// this serves must offer an undo *and* must never start a download —
    /// re-fetching 612 MB of read-along over cellular because a thumb brushed a
    /// row is not an undo — so the only honest way to have both is for the
    /// bytes to still be there while the toast is up.
    ///
    /// The timer lives here rather than in the view because the view is a row
    /// in a `LazyVStack`: scroll it off screen, or leave the tab, and a task
    /// owned by it is cancelled with it — leaving the file on disk and the
    /// reader believing it gone.
    ///
    /// If the app is killed inside the window the removal simply does not
    /// happen and the row is back next launch. That is the safe direction: a
    /// book still there costs storage, a book deleted by a crash costs a
    /// download.
    public func removeDownload(
        bookUUID: String, format: BookContentService.Format, title: String,
        undoWindow: Duration = AppModel.removalUndoWindow,
    ) {
        commitPendingRemoval()
        pendingRemoval = PendingRemoval(bookUUID: bookUUID, format: format, title: title)
        // Said out loud, because the row simply vanishes and nothing else
        // announces why. Here, once per removal, rather than by the toast: a
        // removal can now come from a book's menu on any screen, so there is a
        // toast on every tab's stack, and each one announcing it read the same
        // line once per tab.
        AccessibilityNotification.Announcement("Removed \(title). Undo is available.").post()
        pendingRemovalTask = Task { [weak self] in
            try? await Task.sleep(for: undoWindow)
            guard !Task.isCancelled else { return }
            self?.commitPendingRemoval()
        }
    }

    /// Takes back a pending removal when the very edition it is holding starts
    /// downloading again.
    ///
    /// Nothing cleared `pendingRemoval` when a transfer began, so a download
    /// restarted inside the six-second window was cancelled and deleted the
    /// moment the window closed — by a timer armed before the reader changed
    /// their mind. On screen it looked like a download that simply stopped:
    /// the row appeared, the bar moved, and then both were gone with no error
    /// anywhere, because from the app's point of view nothing had failed.
    ///
    /// Starting a download of an edition is the clearest possible statement
    /// that it should be on the device, so it wins over a removal that has not
    /// happened yet. Only for the same job: a removal of one book has nothing
    /// to say about a download of another.
    /// - Returns: whether there was one to take back.
    @discardableResult
    func cancelPendingRemoval(matching job: DownloadManager.Job) -> Bool {
        guard pendingRemoval?.bookUUID == job.bookUUID,
              pendingRemoval?.format == job.format else { return false }
        undoPendingRemoval()
        return true
    }

    /// Puts the row back. Nothing was deleted, so there is nothing to fetch.
    public func undoPendingRemoval() {
        pendingRemovalTask?.cancel()
        pendingRemovalTask = nil
        pendingRemoval = nil
    }

    /// Deletes what the window was holding, now.
    ///
    /// Called when the window closes, when a second removal displaces this one,
    /// and by anything that must not leave a half-done removal behind.
    public func commitPendingRemoval() {
        pendingRemovalTask?.cancel()
        pendingRemovalTask = nil
        guard let pending = pendingRemoval else { return }
        pendingRemoval = nil
        // Only the Downloads screen's series rows put a hidden copy in the
        // window, so one there is the reader's own removal: remembered, and
        // never fetched on its own again. Undo remembers nothing.
        #if os(tvOS)
        removeDownload(bookUUID: pending.bookUUID, format: pending.format)
        #else
        let seriesCopy = pending.format == .ebook
            && BookContentService.isSeriesHidden(bookUUID: pending.bookUUID)
        removeDownload(bookUUID: pending.bookUUID, format: pending.format)
        if seriesCopy { seriesEbooks?.rememberRemoval(pending.bookUUID) }
        #endif
    }

    // MARK: - Deep links

    /// A book the app was asked to open — from a widget, Spotlight or Handoff.
    ///
    /// Held rather than acted on directly, because the link can arrive before
    /// the library has loaded, or before anyone is even signed in.
    /// A book something outside the app asked for, and what it asked for.
    ///
    /// The destination matters because the routes in do not mean the same
    /// thing. A widget tap, a Handoff from another device and an
    /// `issareader://` link all mean "carry on with this book"; a Spotlight
    /// result means "here is a book you searched for", where the description,
    /// the editions and the Listen button are the point.
    public struct PendingBook: Equatable, Sendable {
        public enum Destination: Sendable, Equatable { case read, details }
        public let uuid: String
        public let destination: Destination
        /// Which request this is. Two links for the same book are two
        /// requests: the second has to be seen as a change, and has to
        /// replace whatever the first left half done.
        public var serial = 0

        public init(uuid: String, destination: Destination, serial: Int = 0) {
            self.uuid = uuid
            self.destination = destination
            self.serial = serial
        }
    }

    public private(set) var pendingBook: PendingBook?
    private var pendingBookSerial = 0

    /// The window that is handling `pendingBook`, and the request it claimed.
    ///
    /// `pendingBook` and `visibleReaderUUID` are the app's, and every window
    /// of an iPad app watches them, so each would act on one link: close its
    /// own sheets, route, and race the others. The first window that is not
    /// in the background to ask owns the request until it is spent or
    /// replaced; the other windows leave it alone. A closed window gives its
    /// claim back, and the others are told by this changing.
    public private(set) var bookLinkOwner: (request: PendingBook, window: UUID)?

    /// The windows whose scenes are not in the background.
    private var foregroundWindows: Set<UUID> = []

    /// Said by each window as its scene changes phase.
    public func window(_ window: UUID, isInForeground foreground: Bool) {
        if foreground { foregroundWindows.insert(window) } else { foregroundWindows.remove(window) }
    }

    /// Whether `window` is the one to handle `request`, claiming it when no
    /// window has yet. A window in the background does not claim while any
    /// other is in the foreground: the link is for what the reader can see.
    public func claimBookLink(_ request: PendingBook, for window: UUID) -> Bool {
        if let owner = bookLinkOwner, owner.request == request { return owner.window == window }
        guard foregroundWindows.contains(window) || foregroundWindows.isEmpty else { return false }
        bookLinkOwner = (request, window)
        return true
    }

    /// A window going away takes its claim with it.
    public func releaseBookLinks(of window: UUID) {
        foregroundWindows.remove(window)
        if bookLinkOwner?.window == window { bookLinkOwner = nil }
    }

    /// Set when a `.read` request resolves to a book that has text, and
    /// consumed by that book's screen so it opens the reader straight away.
    private var readerRequest: String?
    /// Counts the requests made to open a reader, so a book's screen that is
    /// already showing can tell a new one arrived: the request itself is a
    /// uuid that may not have changed.
    public private(set) var readerRequestSerial = 0

    public func requestBook(_ uuid: String, _ destination: PendingBook.Destination) {
        pendingBookSerial &+= 1
        pendingBook = PendingBook(uuid: uuid, destination: destination, serial: pendingBookSerial)
    }

    /// Accepts `issareader://book/{uuid}`.
    @discardableResult
    public func open(_ url: URL) -> Bool {
        guard url.scheme == "issareader" else { return false }
        let components = url.pathComponents.filter { $0 != "/" }
        switch url.host() {
        case "book":
            guard let uuid = components.first else { return false }
            // A link naming a book is a request to get on with it.
            requestBook(uuid, .read)
            return true
        default:
            return false
        }
    }

    /// The book a pending link refers to, once the library can answer.
    ///
    /// Asking to read a book with no text — an audiobook — falls back to its
    /// page rather than starting audio unasked.
    public func consumePendingBook() -> (book: Book, destination: PendingBook.Destination)? {
        guard let pendingBook else { return nil }
        guard let book = books.first(where: { $0.uuid == pendingBook.uuid }) else { return nil }
        self.pendingBook = nil
        let destination: PendingBook.Destination =
            pendingBook.destination == .read && book.isReadable ? .read : .details
        if destination == .read {
            readerRequest = book.uuid
            readerRequestSerial &+= 1
        }
        return (book, destination)
    }

    /// Drops a pending request without acting on it.
    ///
    /// For a link to the book whose reader is already on screen: there is
    /// nothing to open, and `consumePendingBook` would arm the one-shot reader
    /// request on the way past, so the next visit to that book's screen —
    /// Back out of the reader and in again — reopened the reader unasked.
    public func discardPendingBook() {
        pendingBook = nil
    }

    /// What a request for a book does, given the reader on screen.
    public enum PendingBookAction: Sendable, Equatable {
        /// The reader showing is this very book's: nothing to open.
        case leave
        /// Another book's reader is up: take it down, then route.
        case closeReaderFirst
        /// No reader is up: push the page.
        case route
    }

    /// Decided before the request is consumed. A reader is a cover owned by
    /// the page (or the player sheet) it was opened from, which nothing at the
    /// root can see through the path, so a link for another book asks it to
    /// close and waits for it to report itself gone.
    public nonisolated static func pendingBookAction(
        for pending: String, visibleReader: String?,
    ) -> PendingBookAction {
        guard let visibleReader else { return .route }
        return visibleReader == pending ? .leave : .closeReaderFirst
    }

    /// Bumped to ask every screen that presents a reader, or a player sheet
    /// that can present one, to take it down through its normal path, so
    /// the reader's own disappearance saves the position and releases
    /// `visibleReaderUUID`.
    ///
    /// Edge-triggered: owners react to the counter changing, so a reader that
    /// opens after the request is not closed by it.
    public private(set) var coverCloseRequests = 0

    /// The book whose reader the last request is for. Only a reader for this
    /// book is taken down, so another window's reader of a different book is
    /// left alone.
    public private(set) var coverCloseTarget: String?

    public func requestCoversClosed(reader: String?) {
        coverCloseTarget = reader
        coverCloseRequests &+= 1
    }

    /// Whether a screen presenting a reader for `uuid` should close it for the
    /// last request.
    public func coverCloseConcerns(_ uuid: String?) -> Bool {
        coverCloseTarget == nil || coverCloseTarget == uuid
    }

    /// Arms the one-shot reader request for a book whose page is about to be
    /// pushed, as `consumePendingBook` does for a deep link — for a book's
    /// menu, whose Read pushes the page on top of the screen it came from
    /// instead of through the deep-link inbox, whose path reset would throw
    /// that screen away. The page then opens the reader as it appears, and
    /// Back from the reader lands on the book and then where the menu was.
    ///
    /// - Returns: whether it armed. A book with no text has no reader to
    ///   open, and its page is where Read takes it.
    @discardableResult
    public func requestReader(for book: Book) -> Bool {
        guard book.isReadable else { return false }
        readerRequest = book.uuid
        readerRequestSerial &+= 1
        return true
    }

    /// Whether this book's screen should open the reader as it appears.
    ///
    /// One-shot: a later visit to the same book, arrived at by tapping through
    /// the library, must not reopen the reader on its own.
    public func consumeReaderRequest(for book: Book) -> Bool {
        guard readerRequest == book.uuid else { return false }
        readerRequest = nil
        return true
    }

    // MARK: - Annotations

    /// Saves a mark. Local only: the server has no annotations endpoint in any
    /// version, so this database is the only copy there is.
    public func save(_ annotation: Annotation) {
        // Fire and forget: the reader already holds the mark in memory, and
        // blocking a highlight on a disk write would be felt.
        Task { [store] in try? await store?.save(annotation) }
    }

    public func delete(_ annotation: Annotation) {
        Task { [store] in try? await store?.deleteAnnotation(id: annotation.id) }
    }

    public func annotations(for bookUUID: String) async -> [Annotation] {
        (try? await store?.annotations(for: bookUUID)) ?? []
    }

    public func allAnnotations() async -> [Annotation] {
        (try? await store?.allAnnotations()) ?? []
    }

    /// The audiobook currently playing, if any.
    ///
    /// Held here rather than in a view, because playback has to outlive the
    /// screen that started it — that is the whole point of an audiobook.
    public private(set) var listening: AudiobookCoordinator?
    public private(set) var listeningBook: Book?
    /// Which downloaded edition the engine in the slot is reading out of, or
    /// nil when it is reading nothing on this device at all.
    ///
    /// Remembered rather than asked of the coordinator, which cannot answer.
    /// `AudiobookCoordinator.source` is a `private let`, and `manifestKind`
    /// cannot stand in for it either: `.original` covers both the downloaded
    /// single upload and a stream, and stopping a stream because a *download*
    /// was deleted would be a new bug of its own. So the one place that knows —
    /// `attachListening`, which is handed the source — writes it down.
    private(set) var listeningFormat: BookContentService.Format?
    public private(set) var listeningError: String?

    /// Which surface is driving playback right now.
    ///
    /// Platform-neutral on purpose: only the iOS target has a CarPlay scene, so
    /// only it ever pushes `.carPlay` in, and every other target keeps the
    /// `.phone` default and gets the ordinary behaviour rather than a `#if`
    /// around the decision that reads it.
    public private(set) var controlSurface: ControlSurface = .phone

    /// Pushed in by the CarPlay bridge as the car comes and goes.
    ///
    /// The car going away is itself a reason to reconsider the hand-off: the
    /// driver has parked, and if the reader is already on screen the book
    /// should move to the page rather than carry on through the phone's
    /// speaker.
    public func setControlSurface(_ surface: ControlSurface) {
        guard controlSurface != surface else { return }
        controlSurface = surface
        if surface == .phone { considerListeningHandoff(trigger: .carDisconnected) }
    }

    /// Re-entrancy guard. The four triggers overlap — waking a phone onto an
    /// open reader fires three of them within a frame — and a second pass while
    /// the first is awaiting an audio load would stop the engine out from under
    /// it.
    private var isHandingOff = false

    /// The book a hand-off is in the middle of moving, held across the one
    /// suspension that makes this hard.
    ///
    /// Identity on the listening slot answers almost everything, and cannot
    /// answer this: a removal calls `stopPlayback` *before* it deletes, and on
    /// the playing path our own `play(from:)` then completes and
    /// `narrationDidStart` re-claims the book — attaching Now Playing to files
    /// that are on their way off the device. From the slot's point of view
    /// nothing is wrong: it is empty, which is exactly what a successful
    /// playing hand-off leaves behind. The claim is what tells the two apart,
    /// because a removal clears it and a hand-off's own transfer does not.
    private var handingOffBook: String?

    /// Whether this book is in the middle of changing engines.
    ///
    /// For the reader's own play button, which reads and drives `listening`
    /// directly — and during this window `listening` is a coordinator that has
    /// already been paused and is about to be discarded. A tap on it made the
    /// outgoing engine audible for the rest of the load and, on the path where
    /// the driver had parked and pressed pause, the hand-off then silenced it
    /// again: the reader pressed play and the room stayed quiet.
    ///
    /// Driving the read-along instead is worse, not better. It has no entry yet
    /// — `resumeNarration` sets one only once its audio has loaded — so
    /// `togglePlayback` would take the `startNarration()` branch and run a
    /// second `load` into the same `AVQueuePlayer` the hand-off is already
    /// using, and the highlight could land anywhere.
    ///
    /// So the tap waits, for as long as one chapter's audio takes to load. At
    /// the end of it the book is playing or paused exactly as the driver left
    /// it, which is what the hand-off promises, and the next tap acts on the
    /// engine that owns the book.
    func isHandingOffToReader(_ bookUUID: String) -> Bool {
        handingOffBook == bookUUID
    }

    /// Cheap enough to call from anywhere a trigger fires, which is the point:
    /// the decision itself is a ladder in `ListeningHandoff`, and the call
    /// sites should not each carry a copy of "is anything even playing".
    /// - Parameter duringStart: whether the caller *is* the start, at the point
    ///   where it has finished. Named rather than dodged: what the
    ///   `isStartingListening` veto protects is stated above it — a hand-off
    ///   must not overrun `attachListening`'s two suspensions — and at the
    ///   `.started` return both are behind us, the coordinator is positioned,
    ///   the snapshot is published and the writer is armed. There is nothing
    ///   left for a hand-off to overrun.
    private func considerListeningHandoff(
        trigger: ListeningHandoff.Trigger, duringStart: Bool = false,
    ) {
        // `isStartingListening` as well as `isHandingOff`, because the two move
        // the same slot from opposite ends. `attachListening` publishes
        // `listening` and then suspends twice — a resume to resolve, an
        // AVFoundation item to load — and a hand-off firing in that window
        // stops a coordinator the start is still holding. The start re-checks
        // the slot after every await; this is the other half, so the two cannot
        // interleave in the first place.
        guard listening != nil, !isHandingOff, duringStart || !isStartingListening
        else { return }
        Task { await handOffListeningToReader(trigger: trigger) }
    }

    /// Moves a book playing through the audiobook engine onto the reader that
    /// is looking at it.
    ///
    /// The end of a drive. `AudiobookCoordinator` is what CarPlay and the lock
    /// screen start, and for a downloaded read-along it plays the EPUB's own
    /// narration chunks — so it knows exactly where it is, and the page knows
    /// nothing. Picking the phone up used to leave the reader sitting an hour
    /// behind the voice coming out of it. See `ListeningHandoff` for the ladder
    /// and for why every rung of it is somebody's ordinary Tuesday.
    ///
    /// - Returns: what was decided, so a test can name it. Callers that just
    ///   want the behaviour ignore it.
    @discardableResult
    func handOffListeningToReader(
        trigger: ListeningHandoff.Trigger,
    ) async -> ListeningHandoff.Decision {
        guard !isHandingOff else { return .skip(.alreadyHandingOff) }
        isHandingOff = true
        defer {
            isHandingOff = false
            handingOffBook = nil
        }

        let coordinator = listening
        let model = visibleReaderUUID.flatMap { readers[$0] }
        // The audio clock's own guard, asked rather than re-derived: it is
        // `prepareListeningGuard` that decided this book started from nowhere,
        // and a second copy of that judgement here is a second thing to keep in
        // step. Held means the car is playing from zero because nothing could be
        // resolved, so its anchor says nothing about the novel — see
        // `ListeningHandoff.Skip.resumeUnresolved`.
        let held = listeningBook.map {
            positionGuards[Self.positionGuardKey($0.uuid, isAudioScaled: true)]?
                .awaitingChoice ?? false
        } ?? false
        let decision = ListeningHandoff.decide(
            listeningBookUUID: listeningBook?.uuid,
            visibleBookUUID: visibleReaderUUID,
            surface: controlSurface,
            isForeground: isForeground,
            resumeWasUnresolved: held,
            anchor: coordinator?.currentAnchor,
            isPlaying: coordinator?.player.isPlaying ?? false,
            package: model?.package,
            timeline: model?.timeline,
            hasReadalong: model?.readalong != nil,
        )
        guard case let .handOff(target) = decision else {
            if case let .skip(reason) = decision, reason != .notListening {
                // `notListening` is the resting state — three of the four
                // triggers fire on every wake — so logging it would bury the
                // eight reasons worth reading.
                IssaLog.info("listening hand-off skipped", [
                    "book": listeningBook?.title ?? "none",
                    "trigger": trigger.rawValue, "reason": reason.rawValue,
                ])
            }
            return decision
        }
        // Unreachable: `.handOff` needs an anchor, which needs a coordinator,
        // and a package, which needs a model. Spelled out rather than forced.
        guard let coordinator, let model, let book = listeningBook else { return decision }

        // Before anything moves. The fifteen-second writer is bound to the
        // audiobook's clock, and leaving it running while the read-along takes
        // the book over means two engines writing positions for one novel.
        listeningProgressTask?.cancel()
        listeningProgressTask = nil
        coordinator.player.pause()

        // The claim, before the one suspension in this method. See
        // `handingOffBook`: it is the half identity cannot see, because a
        // removal empties the slot and so does this method's own transfer.
        handingOffBook = book.uuid
        // Taken before the suspension: the fall-back below is a start's tail,
        // and an interruption that begins while the file is looked for is the
        // system's word on whether it may play.
        let token = coordinator.player.beginStart()
        let took = await model.resumeNarration(at: target.entry, playing: target.wasPlaying)
        afterHandOffResume?()
        guard took else {
            // But only to an engine that still owns the book. `play(from:)`
            // returns false *before* `player.play()`, so on this branch no rate
            // ever changed and `narrationDidStart` cannot have run — nothing of
            // ours has touched the slot, and strict identity is therefore
            // exactly right here. A slot that moved anyway was moved by
            // somebody else: a removal, a sign-out, another book's start.
            //
            // Giving the book back to a coordinator `stopListening` has already
            // stripped would be bad enough on its own; re-arming the writer for
            // the evicted pair is worse, because `watchListeningProgress` opens
            // by cancelling `listeningProgressTask` — which is the task the
            // *new* book has just armed.
            guard listening === coordinator, handingOffBook == book.uuid else {
                slotChangedHands(book, coordinator, at: "handOffFailed")
                return .skip(.slotChangedHands)
            }
            // The sentence's audio is not on disk. Nothing moved, and the car
            // engine still knows exactly where it is — so give the book back to
            // it rather than leaving a listener in silence with a page that did
            // not turn either.
            IssaLog.warning("listening hand-off failed", [
                "book": book.title, "trigger": trigger.rawValue,
                "reason": "audioFileMissing", "fragment": target.entry.fragmentID,
                "audioHref": target.entry.audioHref,
            ])
            if target.wasPlaying {
                coordinator.player.playAfterStart(token, because: .handOff)
            }
            // The writer, whatever the car was doing — and this used to be
            // inside the branch above. A *paused* car whose hand-off failed was
            // left with `listening` still installed, Now Playing still attached
            // and nothing writing positions at all: neither `startListening`'s
            // same-book fast path nor a lock-screen play re-arms it, so an hour
            // of listening from that pause onwards was written nowhere. It
            // costs nothing to arm on a paused book, because the loop only
            // writes when the progress actually moved.
            watchListeningProgress(book: book, coordinator: coordinator)
            return .skip(.audioFileMissing)
        }

        // And the same question on the branch that worked, where it cannot be
        // asked the same way.
        //
        // A bare `listening === coordinator` would be wrong here, every single
        // time, on the playing path: `play(from:)` sets the rate, the observer
        // fires `narrationDidStart`, and that calls `stopListening(nowPlaying: nil)`
        // — so the slot legitimately empties as part of this method's own
        // transfer. `target.wasPlaying` is the only thing that tells the two
        // apart, and it does so exactly. On the paused path `prepare(at:)`
        // changes no rate and nothing of ours goes near the slot, so an empty
        // slot there is unambiguously somebody else's work.
        //
        // The claim covers what identity still cannot: an empty slot left by a
        // removal that ran `stopPlayback` on its way to deleting the files.
        let slotIsOurs = target.wasPlaying
            ? (listening == nil || listening === coordinator)
            : listening === coordinator
        guard slotIsOurs, handingOffBook == book.uuid else {
            // The read-along this method just started is now a second voice
            // over whatever took the book, so it has to be put down. Both
            // lines, because only one of them applies on each path and each is
            // a no-op in the other's case: on the playing path
            // `narrationDidStart` has already claimed the book, so
            // `stopNarration` is what stops it; on the paused path nothing ever
            // claimed it, so the player is all there is to pause.
            model.readalong?.player.pause()
            if narratingBookUUID == book.uuid { stopNarration() }
            slotChangedHands(book, coordinator, at: "handedOff")
            return .skip(.slotChangedHands)
        }

        // Explicitly, and not only on the playing path. On that path
        // `play(from:)` has already driven the rate observer through
        // `narrationDidStart`; on the paused path `prepare(at:)` changes no
        // rate, so nothing had run at all.
        //
        // This used to be a bare `stopListening(nowPlaying: nowPlayingController)`,
        // which does take the paused audiobook off Now Playing — and takes the
        // book off everything else with it. `narratingBookUUID` was still nil,
        // so `playback` and `playbackBook` both went nil too: no mini bar, no
        // player sheet, no sleep timer, and a car whose `playingBookUUID`,
        // chapters and current chapter had all gone empty. The driver who
        // parked and paused got the right page and not one transport control
        // anywhere.
        //
        // `narrationDidStart` is exactly the transfer that was missing: it
        // pauses any other narrating book, calls `stopListening(nowPlaying: nil)`
        // — deliberately *without* the controller, so Now Playing is handed
        // over rather than stripped — claims `narratingBookUUID`, attaches Now
        // Playing to the reader's own coordinator and recomputes the display
        // hold. Every one of its guards passes here, and on the playing path it
        // has already run, where its first guard makes this a no-op.
        narrationDidStart(for: book.uuid)
        // Defensive only, now: `narrationDidStart` has emptied the slot on both
        // paths. Kept because a coordinator left in it would own the lock
        // screen for a book the reader is now narrating.
        //
        // Identity rather than `!= nil`. The guard above admits an empty slot
        // on the playing path, which is the ordinary outcome — but it cannot
        // rule out a slot refilled in that same window by a start of our own
        // book that got there first, and stopping *that* would silence a
        // coordinator this hand-off has no claim on at all.
        if listening === coordinator { stopListening(nowPlaying: nowPlayingController) }

        IssaLog.info("listening handed off to reader", [
            "book": book.title, "trigger": trigger.rawValue,
            "fragment": target.entry.fragmentID,
            "chapter": String(target.spineIndex),
            "atOffset": String(format: "%.1f", target.anchor.offset),
            "wasPlaying": String(target.wasPlaying),
        ])
        // The read-along may now be narrating a visible page, which is what
        // holds the television's display awake.
        updateScreenAwake()
        return decision
    }

    /// Puts a coordinator in the listening slot and nothing else.
    ///
    /// A test seam. `startListening` fetches a manifest, resolves a resume
    /// point and claims Now Playing before it gets here, none of which a test
    /// about the hand-off has any use for — and the alternative is a suite that
    /// needs a server to assert what happens when a car is unplugged.
    /// - Parameter format: which download the engine is reading, as
    ///   `attachListening` would have derived it from the source. Defaulted to
    ///   the read-along's own chunks, which is what every suite that predates
    ///   the question was implicitly staging, so those keep meaning what they
    ///   meant.
    func installListening(
        _ coordinator: AudiobookCoordinator, book: Book,
        reading format: BookContentService.Format? = .readaloud,
        standIn: StandIn? = nil,
        timeline: SMILTimeline? = nil,
    ) {
        listeningTimeline = timeline
        listening = coordinator
        listeningBook = book
        listeningFormat = format
        listeningStandIn = standIn
    }

    /// Every open book's reader model, one per book, keyed by uuid.
    ///
    /// Narration used to be owned by `ReaderModel`, which was `@State` inside a
    /// view presented as a full-screen cover — so the back chevron destroyed the
    /// model, the coordinator and the player with it. What made that worse than
    /// a clean stop is that it did not actually stop: `NowPlayingController`
    /// holds its coordinator strongly, so the audio carried on while every
    /// callback into the model early-returned through a dead `weak self`. The
    /// book advanced and not one position was written for it.
    ///
    /// Keeping the whole model rather than writing a second, leaner off-screen
    /// writer is deliberate. The alternative means re-deriving the
    /// chosen/derived classification that `PositionGuard` depends on, in a
    /// second place, for the same book — and a position written with the wrong
    /// provenance is exactly what lost a place in a part-read novel once
    /// already. This way there is one classified path, one high-water mark, and
    /// the cost is a chapter's layout held per open book while the reader browses.
    ///
    /// Keyed by book rather than a single slot: macOS can have several reader
    /// windows open at once ("closing one does not disturb the library"), and a
    /// single slot evicted the wrong window's model the moment a second one was
    /// opened — pausing its narration out from under it, and if the reader
    /// swung back to the first window, recreating its model from scratch,
    /// discarding whatever position and layout it held. Each book keeps its own
    /// model until its own window closes; only which one is narrating is
    /// exclusive, tracked separately below.
    private var readers: [String: ReaderModel] = [:]

    /// The book whose reader is on screen right now, or nil. Set as the reader
    /// view appears and cleared as it goes away, so a deep link that arrives for
    /// the book already being read can avoid resetting the navigation stack out
    /// from under the open reader.
    ///
    /// A book on screen is what holds the display awake, so every write
    /// recomputes — including the two that clear it without going through
    /// `setReaderVisible`: an account exit, and a local book being removed
    /// with its page up. Either would otherwise leave the phone unable to
    /// sleep with no reader anywhere.
    public private(set) var visibleReaderUUID: String? {
        didSet { if visibleReaderUUID != oldValue { updateScreenAwake() } }
    }

    /// An appearing reader claims the slot; a disappearing one releases it only
    /// if it still holds it, so an appear-before-disappear crossover during a
    /// book-to-book switch cannot leave the slot pointing at the book that left.
    public func setReaderVisible(_ uuid: String, _ visible: Bool) {
        if visible {
            visibleReaderUUID = uuid
            // The screen is back; the model no longer leaves with narration.
            // Done here rather than in `reader(for:)`, which is asked for the
            // model as the screen appears and must have no side effects on
            // observed state — see `ReaderScreen`.
            closedWhileNarrating.remove(uuid)
            // A book opened after the sleep timer ran out is the reader awake
            // again, not the end of the night carrying on.
            sleepTimerRanOut = false
        } else if visibleReaderUUID == uuid {
            visibleReaderUUID = nil
        }
        // Both directions: a reader appearing is what takes the hold, and one
        // being dismissed is what gives it back.
        updateScreenAwake()
        // A reader arriving on the book the car is playing is the commonest way
        // a drive ends.
        if visible { considerListeningHandoff(trigger: .readerVisible) }
        // Then whether another device has read on since. A reader kept while
        // its read-along was paused comes back ready, on the page it was left
        // at, and nothing asked the server again: its next page turn saved
        // that older place over the newer one. After the hand-off, which owns
        // the place when the car's engine has this book; the check stands
        // aside for that book (`checkLatestPlace(of:)`). A model still opening
        // is passed over, as its open asks the server itself.
        if visible, let model = readers[uuid] { checkLatestPlace(of: model) }
    }

    /// Whether the app is frontmost, pushed in by each target's scene-phase
    /// handler.
    ///
    /// Not derivable here: `AppModel` is not a view and has no `scenePhase`,
    /// and this is the one input to `ScreenAwake` it cannot see for itself. It
    /// starts true because the model is built while a scene is coming up, and a
    /// launch that never reported would otherwise be treated as backgrounded
    /// for the life of the process.
    private var isForeground = true

    /// The single holder of the display assertion. See `ScreenAwakeAssertion`
    /// for why there is exactly one, and `ScreenAwake` for the decision it
    /// applies.
    private let screenAwake = ScreenAwakeAssertion()

    /// Whether the display is being held awake for an open book right now.
    ///
    /// Internal rather than private so `IssaSharedTests` can assert the release
    /// paths — a keep-awake nothing releases is a flat battery, which is the
    /// worse of the two bugs on offer here.
    var keepsScreenAwake: Bool { screenAwake.isHeld }

    /// Whether the sleep timer has run out since the reader last opened a
    /// book, pressed play or picked the phone up.
    ///
    /// Storyteller's one exception to keeping an open book's screen awake, and
    /// the answer to a book left open on the nightstand: a reader who set a
    /// timer has said they want the device to stop, so its running out lets the
    /// phone lock with the page still up. Cleared by any sign of the reader
    /// being back — the equivalent of Storyteller's "Sleep timer ended" prompt
    /// being answered.
    private var sleepTimerRanOut = false

    /// Told by `NowPlayingController` when its sleep timer runs out.
    ///
    /// Internal rather than private so `IssaSharedTests` can step through the
    /// release without a timer's worth of audio.
    func sleepTimerDidExpire() {
        sleepTimerRanOut = true
        updateScreenAwake()
    }

    /// Told when the app goes to and comes back from the background.
    ///
    /// The reader is a full-screen cover on iOS and being backgrounded does not
    /// dismiss it — the same fact `flushOpenReaders()` exists for — so without
    /// this a phone pocketed with a book open would go on holding its own
    /// display awake until the book was closed.
    public func setForeground(_ foreground: Bool) {
        guard isForeground != foreground else { return }
        isForeground = foreground
        // Picked up again after the timer ran out: the night is over.
        if foreground { sleepTimerRanOut = false }
        updateScreenAwake()
        guard foreground else { return }
        // The phone being picked up, with the reader already where it was left.
        // First, so that a hand-off of the car's book owns that reader and the
        // check below passes it over.
        considerListeningHandoff(trigger: .foreground)
        // A session whose identity call got no answer at launch, on a network
        // that never went away to come back (`retryIdentityIfFailed`).
        retryIdentityIfFailed()
        // Every reader on screen asks whether another device has read on
        // while the app was away. A reader left open is not dismissed by the
        // app going to the background, so it came back to the page it was
        // left at and its next turn saved that place over the newer one.
        for model in readers.values where model.isOnScreen {
            checkLatestPlace(of: model)
        }
        // And the series' ebooks held for Wi-Fi or a failed fetch, which wait
        // for the app to be in front.
        resumeSeriesEbooks()
    }

    /// How long a reader's check for a newer place waits for the server
    /// (`fetchLatestPosition`, installed in `reader(for:session:)`) before
    /// the reader carries on with the place it has. A property so a test can
    /// shorten it.
    @ObservationIgnored var latestPlaceWait: Duration = .seconds(3)

    /// What a trigger below does to a reader that passes it: the reader's own
    /// check. A test seam, as `logFlush` is: which readers the app asks, and
    /// when, is the app's half, and the reader's answer is tested on its own.
    @ObservationIgnored var latestPlaceCheck: @MainActor (ReaderModel) -> Void = {
        $0.checkLatestPlace()
    }

    /// Has a ready reader on screen ask the server whether another device has
    /// saved a newer place, unless the answer is already somebody else's.
    ///
    /// Passed over: no session or a book the catalogue does not hold, since
    /// `refresh(book:)` would fetch nothing; no network; a reader the account
    /// has left; a book from the reader's own files, which no other device
    /// writes; and a book the audiobook engine has, is starting or is handing
    /// over, since the engine's place is the live one and the hand-off moves
    /// the page itself. The reader declines for its own reasons as well
    /// (`ReaderModel.checkLatestPlace`).
    private func checkLatestPlace(of model: ReaderModel) {
        let uuid = model.book.uuid
        // Not while nobody knows whose sign-in this is (`identityIsKnown`): a
        // token adopted after a failed identity call can be another account's,
        // and its answer would be offered as this reader's place.
        guard let session, identityIsKnown(for: session), !model.isLocal, model.isOnScreen,
              model.phase == .ready,
              reachability.isOnline, !hasLeft(model),
              books.contains(where: { $0.uuid == uuid }),
              listeningBook?.uuid != uuid, startingListening?.bookUUID != uuid,
              !isHandingOffToReader(uuid)
        else { return }
        latestPlaceCheck(model)
    }

    /// Recomputes whether the display should be held awake, and holds or
    /// releases it.
    ///
    /// Called from every place any of the inputs can move:
    /// `setReaderVisible`, `setForeground`, `sleepTimerDidExpire`,
    /// `stopNarration`, `narrationDidStart`, and the rate observer installed in
    /// `reader(for:session:)` — which is the one that catches a pause,
    /// whichever surface asked for it, the sleep timer included.
    private func updateScreenAwake() {
        // `listening` is checked rather than assumed away: an audiobook and a
        // read-along cannot both be audible (`startListening` stops narration
        // first), but the decision must not rest on that invariant holding
        // somewhere else in the file.
        let narrated = listening == nil ? narratingBookUUID : nil
        screenAwake.apply(ScreenAwake.shouldKeepAwake(
            policy: ScreenAwake.platformPolicy,
            isPlaying: playback?.player.isPlaying ?? false,
            isReaderVisible: visibleReaderUUID != nil,
            followsText: narrated != nil && narrated == visibleReaderUUID,
            isForeground: isForeground,
            sleepTimerRanOut: sleepTimerRanOut,
        ))
    }

    /// Which open book, if any, owns the active narration and Now Playing.
    ///
    /// Distinct from a model merely existing in `readers`, which is true of
    /// every narrated book anyone has opened a window on. Only the one that has
    /// actually started belongs on the mini bar, and only it may claim the lock
    /// screen.
    private var narratingBookUUID: String?

    /// Books whose reader screen closed while they were still narrating.
    ///
    /// `readerDidClose` must keep such a model — audio outliving its screen is
    /// the point — but that refusal used to be final: once another book took
    /// over narration nothing revisited the eviction, so the model, its
    /// chapter layout, decoded plates and player were pinned for the life of
    /// the process, and `flushOpenReaders` kept re-stamping their stale
    /// positions. Remembered here so each model is let go the moment its
    /// narration actually ends.
    private var closedWhileNarrating: Set<String> = []

    /// The model backing whichever book is currently narrating, if any.
    ///
    /// Not `private`: CarPlay's chapter list (`AppServices.connectCarPlay`)
    /// reads this to offer chapters for a book playing via the reader's
    /// `ReadalongCoordinator` rather than a CarPlay-started audiobook — the
    /// same information `playbackBook`/`playback` already expose, just at the
    /// model level those two don't reach. `AppServices.swift` compiles into
    /// this same module, so `internal` is enough; nothing outside the app
    /// target has a reason to see it.
    var reader: ReaderModel? {
        narratingBookUUID.flatMap { readers[$0] }
    }

    /// The Now Playing surface, handed over at launch.
    ///
    /// Weak, and a property rather than a parameter, because playback now
    /// starts and stops from places that have no view context to thread it
    /// through — a CarPlay list item, the end of a book, the reader closing.
    public weak var nowPlayingController: NowPlayingController? {
        // Here rather than in each target's services, so no platform can be
        // wired without it: the sleep timer running out is what lets an open
        // book's screen lock.
        didSet {
            nowPlayingController?.onSleepTimerExpired = { [weak self] in self?.sleepTimerDidExpire() }
            nowPlayingController?.history = history
        }
    }

    #if !os(tvOS)
    /// The question machinery, handed over at launch for the same reason and on
    /// the same terms: deleting a download has to take that book's index with
    /// it, and this object is not the owner of either.
    weak var ask: AskCoordinator?
    #endif

    /// The books the reader added from their own files, by uuid.
    ///
    /// Handed over at launch by whoever owns the `LocalLibrary`, as `ask` is,
    /// and asked only when an account leaves: those books are the device's, and
    /// the per-book state the rest of the app keeps for them — styles, volume
    /// trims, question indexes — is told to keep theirs. Empty until then.
    @ObservationIgnored var localBookUUIDs: () -> Set<String> = { [] }

    /// Returns once the local library has read its store, which is when
    /// `localBookUUIDs` names every one of those books. Handed over with it;
    /// an account's exit waits for it before it says which books to keep.
    @ObservationIgnored var localBooksLoaded: () async -> Void = {}

    /// The folder "Sign out and delete downloads" deletes from: `StorageRoot`.
    ///
    /// A seam for the one test that has to run that sign-out for real — that a
    /// book from the reader's files survives it — without deleting the host
    /// app's own downloads under every suite running beside it.
    @ObservationIgnored var storageRoot: URL = StorageRoot.url

    /// The widget's one writer: `CurrentBookPublisher.shared`.
    ///
    /// A seam, and internal for that reason alone, as `storageRoot` is: whether
    /// an account's exit and the next account's arrival leave the publisher
    /// suspended is a fact about the one instance every suite shares, and a
    /// test asserting it there would be reading the last sign-out of whichever
    /// suite ran beside it.
    @ObservationIgnored var currentBookPublisher: CurrentBookPublisher = .shared

    #if os(iOS)
    /// Where Siri's "continue reading" leaves its book: `AppIntentInbox.shared`.
    /// A seam for the same reason as the publisher above.
    @ObservationIgnored var intentInbox: AppIntentInbox = .shared
    #endif

    /// Whatever is playing, of either kind. Nil when nothing is.
    public var playback: (any PlaybackDriving)? {
        if let listening { return listening }
        if let readalong = reader?.readalong { return readalong }
        return nil
    }

    /// The chapter playing now, named the way the book names it.
    ///
    /// The read-along coordinator only knows which text document the sentence
    /// lives in, so asking it gives an archive path. The reader has the book's
    /// own table of contents, and while narration is what is playing the reader
    /// is alive — that is the whole point of holding it. The chapter it is
    /// reading in, not one the page has been taken to by a link.
    public var playbackChapterTitle: String? {
        if let title = reader?.placeTitle, ChapterNaming.isDisplayable(title) {
            return title
        }
        return playback?.displayChapterTitle
    }

    public var playbackBook: Book? {
        if listening != nil { return listeningBook }
        return reader?.book
    }

    /// The model for an open book, created once per book and kept.
    ///
    /// Idempotent, so re-presenting a book's reader hands back the same
    /// instance rather than a fresh one that would replace the coordinator and
    /// cut the audio off mid-sentence. Opening a *different* book's window does
    /// not touch this one's model at all — the two are independent entries in
    /// `readers`, which is the whole fix for the eviction bug above. This is
    /// also where the model's closures are installed — permanently, rather than
    /// in the view's `onAppear`, which had a matching `onDisappear` that broke
    /// them and left `saveProgress` writing straight to the network with no
    /// queue and no guard.
    ///
    /// The `style` is the reader's stored one for this book, and it goes into
    /// the model at birth: `open` restores the saved place on whatever layout
    /// the model holds, so a style that arrived afterwards found the place
    /// already set in the default type and reflowed from the start of the page
    /// that merely contained it.
    public func reader(
        for book: Book, session: Session, style: ReaderStyle = ReaderStyle()
    ) -> ReaderModel {
        if let existing = readers[book.uuid] { return existing }

        let model = ReaderModel(book: book, session: session, style: style)
        model.downloadHost = self
        // The uuid by value, never `model` itself: reaching back through a
        // closure the model stores would retain it for the life of the process,
        // pinning the chapter layout, the decoded plates and the coordinator.
        let bookUUID = book.uuid
        // Whose reader this is, and every hook asks at the moment it fires.
        //
        // An account's exit unregisters its readers and nothing more: the
        // iPhone's reader is a full-screen cover holding its model, and a
        // same-server switch keeps the library and the cover on screen. Its
        // hooks wrote through whichever account was signed in when they
        // fired — the departed reader's page turns as the arriving account's
        // place in its own copy of the same book (filed by the rule as well),
        // its narration anchors and its highlights into the arriving
        // account's store. The fence moves only when an account is left, and
        // every reader of the account left goes with it, so a model from
        // before it is one nobody signed in now opened.
        let generation = catalogueGeneration
        model.enqueuePosition = { [weak self] locator, timestamp, origin in
            guard let self, self.catalogueGeneration == generation else { return false }
            return await self.writePosition(
                locator, timestamp: timestamp, for: bookUUID, origin: origin)
        }
        model.recordAudioAnchor = { [weak self] anchor in
            guard let self, self.catalogueGeneration == generation else { return }
            try? await self.store?.setAudioAnchor(anchor, forBook: bookUUID)
        }
        model.loadAudioAnchor = { [weak self] in
            guard let self, self.catalogueGeneration == generation else { return nil }
            return try? await self.store?.audioAnchor(forBook: bookUUID)
        }
        model.loadStoredAnnotations = { [weak self] in
            guard let self, self.catalogueGeneration == generation else { return [] }
            return await self.annotations(for: bookUUID)
        }
        model.onSaveAnnotation = { [weak self] in
            guard let self, self.catalogueGeneration == generation else { return }
            self.save($0)
        }
        model.onDeleteAnnotation = { [weak self] in
            guard let self, self.catalogueGeneration == generation else { return }
            self.delete($0)
        }
        // And the widget, which the exit clears and the arriving account's
        // arrival opens again: a re-open of the departed reader published its
        // book there, deep link and all, as the arriving account's. The book
        // and the session by value, for the reason the uuid is.
        model.publishReading = { [weak self, book, session] snapshot in
            guard let self, self.catalogueGeneration == generation else { return }
            snapshot.publish(book: book, session: session, to: self.currentBookPublisher)
        }
        // What the server says it holds as the book opens. Taken in at once,
        // so the app's copy has the answer before the reader can turn a page:
        // after one, it would overrule a page turned by someone who had
        // already been shown it. What follows from it, the page need not wait
        // for.
        model.onServerPlace = { [weak self] theirs in
            guard let self, self.catalogueGeneration == generation else { return }
            self.history.serverPlaced(bookUUID, theirs: theirs)
            guard let settled = self.takeInPlace(theirs, for: bookUUID) else { return }
            Task { await self.finishSettling(settled, generation: generation) }
        }
        model.placeIsUnchecked = { [weak self] in
            guard let self, self.catalogueGeneration == generation else { return false }
            return self.placeIsUnchecked(bookUUID)
        }
        // Where the server says the reader is now, for the reader's check for
        // a newer place on another device (`ReaderModel.checkLatestPlace`).
        //
        // Through this app's own refresh of the book, as the Watch's Continue
        // asks (`WatchCompanion.keepPlace`), so the shelf and the position
        // guards learn the same answer the reader does. A request that fails
        // leaves this app's copy as it was, which is no newer than the place
        // the reader knows, so a server out of reach lets the reader carry
        // on. Nil when the wait runs out, or once the account it was opened
        // under has gone.
        model.fetchLatestPosition = { [weak self, book] in
            guard let self, self.catalogueGeneration == generation else { return nil }
            let answered = await BoundedWait.run(for: self.latestPlaceWait) { [weak self] in
                await self?.refresh(book: book)
            }
            guard answered, self.catalogueGeneration == generation else { return nil }
            return self.books.first { $0.uuid == bookUUID }?.position
        }
        model.accountGeneration = generation
        installSharedHooks(on: model, generation: generation)
        readers[bookUUID] = model
        return model
    }

    /// The model for a book the reader added from their own files.
    ///
    /// The twin of `reader(for:session:)`, and kept in the same `readers` so
    /// everything that walks open books — the quit flush, narration's
    /// exclusivity, the lock screen, the screen-awake hold — treats the two
    /// kinds alike. What differs is where the book's writes go: to
    /// `persistence`, the device's own store, through its own position guard,
    /// and never to the server's queue, store or catalogue. There is no
    /// download host, because there is nothing to download.
    ///
    /// The hooks capture `persistence` weakly, as the server's capture `self`.
    /// The `style` goes in at birth, for the reason the server's twin says.
    public func reader(
        for book: Book, persistence: any ReaderPersistence, style: ReaderStyle = ReaderStyle()
    ) -> ReaderModel {
        if let existing = readers[book.uuid] { return existing }

        let model = ReaderModel(
            book: book, source: .local(persistence.files(for: book.uuid)), style: style)
        let bookUUID = book.uuid
        model.enqueuePosition = { [weak persistence] locator, timestamp, origin in
            await persistence?.writePosition(
                locator, timestamp: timestamp, origin: origin, for: bookUUID) ?? false
        }
        model.recordAudioAnchor = { [weak persistence] anchor in
            await persistence?.recordAudioAnchor(anchor, for: bookUUID)
        }
        model.loadAudioAnchor = { [weak persistence] in
            await persistence?.audioAnchor(for: bookUUID)
        }
        model.loadStoredPosition = { [weak persistence] in
            await persistence?.storedPosition(for: bookUUID)
        }
        model.loadStoredAnnotations = { [weak persistence] in
            await persistence?.annotations(for: bookUUID) ?? []
        }
        model.onSaveAnnotation = { [weak persistence] in persistence?.save($0) }
        model.onDeleteAnnotation = { [weak persistence] in persistence?.delete($0) }
        // No account's fence: the book is the device's, and outlives them all.
        installSharedHooks(on: model, generation: nil)
        readers[bookUUID] = model
        persistence.didOpen(bookUUID)
        return model
    }

    /// Lets go of a book from the reader's own files that is being removed.
    ///
    /// Before its folder goes: narration is stopped if this book is the one
    /// playing — the lock screen with it — its extraction revoked so it cannot
    /// put the folder back, its pending save dropped so it cannot write the
    /// place back, and the model released whatever its screen is doing. A
    /// screen still showing it finds the model no longer registered and the
    /// file gone, which is the state removal leaves.
    public func releaseLocalBook(_ bookUUID: String) {
        // Forgotten first: `stopNarration` lets go of a model whose screen
        // closed while it narrated with one last save, and a save is the one
        // thing a book being removed must not do.
        closedWhileNarrating.remove(bookUUID)
        if narratingBookUUID == bookUUID { stopNarration() }
        guard let model = readers.removeValue(forKey: bookUUID) else { return }
        model.cancelNarrationExtraction()
        model.cancelPendingSave()
        model.readalong?.player.pause()
        if visibleReaderUUID == bookUUID { visibleReaderUUID = nil }
    }

    /// The hooks every open book gets whatever it came from: which reader is
    /// on screen, and the narration it may start.
    ///
    /// - Parameter generation: the account fence a server book's reader was
    ///   opened under, or nil for a book from the reader's own files. A
    ///   reader the account has left cannot narrate: its play button is still
    ///   on the cover, and what it started played the departed account's
    ///   book with nothing tracking it — `narrationDidStart` no longer knows
    ///   the model — so no mini player, lock screen or sleep timer.
    private func installSharedHooks(on model: ReaderModel, generation: Int?) {
        let bookUUID = model.book.uuid
        // Fenced to the account, as the saves are. A book of the reader's own
        // has no fence.
        model.history = history.ofReader(bookUUID) { [weak self] in
            generation == nil || self?.catalogueGeneration == generation
        }
        model.onVisibilityChanged = { [weak self] visible in
            self?.setReaderVisible(bookUUID, visible)
        }
        // Every route into playback — the reader's own button, a tapped
        // sentence, the player sheet, a remote command — ends at the player's
        // rate, so watching that is what catches all of them. A callback on the
        // one method that happens to be named `startNarration` would not.
        //
        // Keyed by the coordinator, and carrying its own book uuid, rather than
        // by `self`: with one model per book there can be several coordinators
        // alive at once, and `narrationDidStart` has to know *which* book just
        // started rather than reading whatever the old single `reader` slot
        // happened to hold — which, with several windows open, was not
        // necessarily the one whose rate actually changed.
        model.onNarrationReady = { [weak self] coordinator in
            coordinator.player.setRateObserver(for: coordinator) { [weak self, weak coordinator] rate in
                guard let self else { return }
                if rate > 0, let generation, catalogueGeneration != generation {
                    // Synchronously, from inside `play()`'s own notification:
                    // `pause()` notifies again with zero, which lands below.
                    coordinator?.player.pause()
                    return
                }
                if rate > 0 {
                    // Play pressed after the sleep timer ran out: the reader
                    // is back, and so is their open book's screen.
                    sleepTimerRanOut = false
                    // The voice playing here is the live place. A check for a
                    // newer one elsewhere, or the question it put up, no
                    // longer applies, and the saves it was holding go out: an
                    // hour of listening must not go unsaved behind an alert
                    // nobody answered.
                    readers[bookUUID]?.voiceStarted()
                    narrationDidStart(for: bookUUID)
                }
                // Not inside the `rate > 0` branch, which is what this observer
                // used to be entirely: a rate of zero is the *release* signal,
                // and it is the only one that reaches every way a read-along
                // stops — the reader's own button, the player sheet, a headphone
                // click, a phone call, a lost route, and the sleep timer's
                // `pause()`, which is the case a reader who set one most cares
                // about. `AudioPlayer.pause()` writes `isPlaying` before it
                // notifies, so the value read here is already the new one.
                updateScreenAwake()
                if rate <= 0 { readers[bookUUID]?.voiceStopped() }
            }
            // On a cold open the extraction finishes long after the screen
            // appeared, so the reader was not yet somewhere the car could hand
            // a book to when `readerVisible` fired.
            self?.considerListeningHandoff(trigger: .readerReady)
        }
    }

    /// Whether `model` is a reader an account has left: opened under an
    /// account that is no longer the one signed in.
    ///
    /// What a reader's screen closes on. An account's exit fences such a
    /// reader's hooks, so it writes and publishes nothing, but the iPhone's
    /// cover held the model in `@State` and a same-server switch kept the
    /// library — and the cover — on screen: the departed account's book stood
    /// open over the arriving account's library, turning pages that went
    /// nowhere. Read from `catalogueGeneration`, which the exit moves and the
    /// screen observes. Never true of a book from the reader's own files,
    /// which is the device's and outlives every account.
    func hasLeft(_ model: ReaderModel) -> Bool {
        guard let opened = model.accountGeneration else { return false }
        return opened != catalogueGeneration
    }

    /// Lets one book's reader go once its own screen has left it and it is not
    /// the one narrating.
    ///
    /// A book that is merely read should not pin its chapter layout for the
    /// rest of the session; one that is still being listened to must — but only
    /// until that narration ends, which `releaseIfScreenClosed` picks up.
    /// Identity is checked because the Mac can have several reader windows
    /// open: closing one must not evict a model a still-open window is using,
    /// and must not evict a later model already created for the same book uuid.
    public func readerDidClose(_ model: ReaderModel) {
        guard readers[model.book.uuid] === model else { return }
        if narratingBookUUID == model.book.uuid {
            closedWhileNarrating.insert(model.book.uuid)
            return
        }
        readers.removeValue(forKey: model.book.uuid)
    }

    /// Writes out every open book's position, then sends whatever is queued.
    ///
    /// For suspension. `ReaderView` flushes on `onDisappear`, but the reader is
    /// a full-screen cover and being backgrounded does not dismiss it — so the
    /// last two seconds of the debounce, and any queued write that had not yet
    /// reached the network, simply waited for a relaunch that might be days
    /// away. The caller is responsible for holding the app awake long enough;
    /// see the scene-phase handler.
    public func flushOpenReaders() async {
        // The log first, before anything here can wait on the network. Every
        // save below queues its write and drains, and the drain at the end
        // waits for one too: a POST to an unreachable server waits out
        // URLSession's sixty seconds, the Mac answers its quit after three
        // and iOS's background time runs out after about thirty, so on
        // exactly the quit that needs it most the flush at the end never ran.
        // Flushed again at the end, for what the saves and the drain logged.
        await logFlush()
        // Together rather than one after another. Each save records its place
        // and then waits on a drain, so with a server that does not answer the
        // first reader's wait held back every later reader's record, and the
        // audiobook's, until the platform's time was gone.
        var saves = readers.values.map { model in Task { await model.saveProgress() } }
        // And the audiobook, which has no reader model. Its position was
        // written only by the fifteen-second writer, and ⌘Q ends the process
        // with that task in it — so quitting while listening lost everything
        // since the last accepted tick, up to most of a minute on a long book.
        saves.append(Task { await writeListeningPositionNow() })
        for save in saves { await save.value }
        await drainPendingWrites(waitingForInFlight: true)
        // The log too, and here rather than in each scene-phase handler,
        // because all three platforms already route their exit through this
        // one method — which is the arrangement `TerminationDelegate` exists to
        // guarantee. `IssaLog.append` buffers and flushes on a utility-priority
        // detached task, so the entries immediately before a suspension the
        // system then kills are exactly the ones that never reached the file:
        // the entries the log exists to capture. Awaited off the main actor:
        // the flush is lock-held file I/O, and this runs inside the background
        // assertion and the terminate deadline.
        await logFlush()
    }

    /// How `flushOpenReaders` flushes the log: `IssaLog.flush`.
    ///
    /// A test seam, and internal for that reason alone, as `useStore` is:
    /// what matters is when the flush runs relative to the drain's first
    /// request, and the log's own file says nothing about when it was
    /// written.
    @ObservationIgnored var logFlush: @Sendable () async -> Void = { await IssaLog.flush() }

    /// Releases every open reader of the account being left, and stops
    /// narration if one of them is narrating — unlike the per-window release
    /// above, which only ever concerns the one book that closed.
    ///
    /// Not a book from the reader's own files. It belongs to the device, not to
    /// the account, and goes on as it was: still registered, still narrating,
    /// its pending save still to run into the device's store.
    private func releaseServerReaders() {
        let departing = Set(readers.filter { !$0.value.isLocal }.keys)
        // Dropped before narration stops: sign-out must not schedule one last
        // position save for the account being left.
        closedWhileNarrating.subtract(departing)
        if let narrating = narratingBookUUID, departing.contains(narrating) {
            stopNarration()
        }
        // Nor run one already scheduled. The screen holds the model beyond
        // this, so a debounced save two seconds out still fired — with no
        // queue to take it, and until recently straight into the widget.
        //
        // And silenced, narrating or not. Only the narrating book was stopped,
        // and a read-along a hand-off was starting had not claimed the book
        // yet, so it played on for the account that had left.
        for uuid in departing {
            guard let model = readers.removeValue(forKey: uuid) else { continue }
            model.cancelPendingSave()
            // And a check for a newer place, whose answer would be the
            // departed account's. Its hold is kept: the screen closes on
            // `hasLeft`, and nothing of this account's is to be saved now.
            model.withdrawLatestPlaceCheck(releasingHold: false)
            model.readalong?.player.pause()
        }
    }

    /// Silences narration and gives up the lock screen, if it held it.
    public func stopNarration() {
        guard let uuid = narratingBookUUID else { return }
        narratingBookUUID = nil
        readers[uuid]?.readalong?.player.pause()
        nowPlayingController?.attach(coordinator: nil, book: nil)
        releaseIfScreenClosed(uuid)
        // The pause above already fired the rate observer, but this runs after
        // `narratingBookUUID` was cleared, and that is the field the decision
        // reads. Idempotent, so the second call costs nothing.
        updateScreenAwake()
    }

    /// Lets go of a model whose screen already closed, now that the narration
    /// it was kept alive for has ended.
    private func releaseIfScreenClosed(_ uuid: String) {
        guard closedWhileNarrating.remove(uuid) != nil,
              let model = readers.removeValue(forKey: uuid) else { return }
        // Its screen flushed when it closed, but narration has moved the book
        // since; one last save so the tail of the debounce does not go with it.
        Task { await model.saveProgress() }
    }

    /// Called when one open book's narration actually begins.
    ///
    /// Playback is exclusive: each coordinator owns its own `AVQueuePlayer`, so
    /// letting a second one run would put two voices in the room. With one
    /// reader model per book there can be several coordinators alive — a
    /// listener can have two windows open on macOS — so exclusivity is enforced
    /// here, at the moment a *different* book actually starts, rather than by
    /// evicting other books' models just for being open.
    private func narrationDidStart(for bookUUID: String) {
        // Fires on every play, and most of them change nothing: re-attaching
        // would cancel the refresh loop and refetch the cover each time.
        guard narratingBookUUID != bookUUID else { return }
        guard let model = readers[bookUUID], let coordinator = model.readalong else { return }
        // Silence whatever else was audible — another book's narration, which
        // this book's window being open must never have paused on its own, or
        // the plain audiobook path.
        if let previous = narratingBookUUID, previous != bookUUID {
            readers[previous]?.readalong?.player.pause()
            releaseIfScreenClosed(previous)
        }
        if listening != nil { stopListening(nowPlaying: nil) }
        narratingBookUUID = bookUUID
        // A local book's art is the cover cut at import, read off the disk: it
        // has no session, and no server would know it.
        let artworkFile: URL? = if case let .local(files) = model.source,
                                   model.book.localCopy?.hasCover == true { files.cover } else { nil }
        nowPlayingController?.attach(
            coordinator: coordinator,
            book: model.book,
            session: model.readerSession,
            artworkFile: artworkFile,
            // Weak: the controller outlives the screen deliberately, and holding
            // the reader through it would keep a whole book alive after the app
            // had let go of it.
            chapterTitle: { [weak model] in model?.placeTitle },
        )
        // `narratingBookUUID` has just moved, and it is half of `followsText`.
        // The other half — a reader on screen for this same book — is normally
        // already true, because this is reached by a reader pressing play.
        updateScreenAwake()
    }

    /// Re-entrancy guard for `startListening`, which suspends at the manifest
    /// fetch and again at `start(atProgress:)` while the Listen button has no
    /// in-flight state of its own. A double tap — or a tap racing CarPlay's
    /// `onPlay` — used to run the whole method twice: two coordinators, two
    /// audible AVQueuePlayers, and the fifteen-second position writer bound to
    /// whichever coordinator was about to be discarded.
    private var isStartingListening = false

    /// Whether a start is in flight, for a screen that was told "not now" by
    /// `startListening` and wants to try again once it has settled. Observed
    /// through this, so the change reaches the view.
    var isListeningStarting: Bool { isStartingListening }

    /// The book a start has claimed but not yet attached, and which download it
    /// expects to be reading by the time it does.
    ///
    /// `listeningBook` is first written inside `attachListening`, which is the
    /// far end of a manifest fetch, a chunk extraction and a duration
    /// measurement — seconds on a long book, and on a cold launch into CarPlay
    /// every one of them. For that whole stretch `stopPlayback` saw an empty
    /// slot and a removal was a no-op, so the start woke up afterwards and
    /// installed a coordinator over files that had just been deleted.
    ///
    /// Worse than a no-op, in fact: `AudioExtraction.extract` re-created the
    /// directory the removal had deleted and filled it again, so the removal
    /// had freed nothing at all. That half is fixed in `AudioExtraction`; this
    /// is the half that stops the start.
    ///
    /// The format narrows as the start learns what it is doing — `.readaloud`
    /// while it is extracting chunks, `.audiobook` or nil once the server's
    /// manifest has said whether there is a single file to play — so a removal
    /// of the *other* edition leaves it alone.
    private var startingListening: (bookUUID: String, format: BookContentService.Format?)?

    /// The chunk extraction a start is waiting on.
    ///
    /// Held because `Task.detached` does not inherit cancellation: dropping the
    /// claim stops the start, but the extraction would carry on inflating
    /// several hundred megabytes into a directory the reader has just emptied.
    /// The task is the only handle there is on it.
    private var listeningExtraction: Task<
        (result: ChunkManifest.Result, timeline: SMILTimeline)?, Never
    >?

    /// Which book a start has claimed, for `IssaSharedTests`.
    ///
    /// Internal on the same terms as `installListening`: the claim is what a
    /// removal has to be able to see, and reaching it through `startListening`
    /// needs a signed-in session and a server holding a manifest.
    var startingListeningBook: String? { startingListening?.bookUUID }

    /// Stages a claim without the start behind it, likewise.
    func claimListeningStart(_ book: Book, reading format: BookContentService.Format?) {
        startingListening = (book.uuid, format)
    }

    /// Whether the start that claimed this book still holds it, under the
    /// account it began for.
    ///
    /// Asked after every suspension in `startListening`. A cleared claim means a
    /// removal, an account exit or another book's start landed while this one
    /// was waiting, and a moved generation means the account it began under
    /// has gone even if something has claimed the same book since. Either way
    /// the honest answer is to return without attaching anything — the caller
    /// has nothing to tidy up, because a start that has not attached owns
    /// nothing yet.
    private func startStillClaimed(_ book: Book, since generation: Int) -> Bool {
        guard startingListening?.bookUUID == book.uuid, catalogueGeneration == generation else {
            IssaLog.info("listening start stood down", ["book": book.title])
            return false
        }
        return true
    }

    /// Starts a plain audiobook: fetch the manifest, resume where the server
    /// says we were, and hand it to the Now Playing centre.
    /// Whether Listen plays this book from the read-along on the device.
    ///
    /// By the file, not the server's status: a re-alignment says PROCESSING for
    /// as long as it runs, while the finished read-along here plays as well as
    /// it did, and the server's manifest would lose the reader's place.
    func playsOwnChunks(of book: Book) -> Bool {
        book.readaloud != nil && isDownloaded(book, format: .readaloud)
    }

    /// The edition Read opens, and so the one a cancel has to stop.
    ///
    /// Through `isDownloaded`, not the disk: a read-along inside its undo
    /// window is on its way out, and choosing it would send the open down the
    /// download path, which takes the removal back. The ebook the same: one
    /// being removed is not a reason to pass over the read-along the server
    /// would otherwise be asked for.
    public func readingFormat(for book: Book) -> BookContentService.Format? {
        Self.readingFormat(
            for: book,
            onDevice: Set([BookContentService.Format.readaloud, .ebook].filter { isDownloaded(book, format: $0) }))
    }

    /// The same, from a caller's own record of the editions on the device,
    /// taken through `isDownloaded`: the book screen keeps one, so that
    /// saying what Read opens is not a disk read on every redraw.
    ///
    /// With the book's stored place, the one the reader lands on: a place on
    /// the audio's clock is put on a sentence only by a read-along
    /// (`BookContentService.preferredReadingFormat`).
    static func readingFormat(
        for book: Book, onDevice: Set<BookContentService.Format>,
    ) -> BookContentService.Format? {
        BookContentService.preferredReadingFormat(
            for: book,
            readaloudOnDevice: onDevice.contains(.readaloud),
            ebookOnDevice: BookContentService.opensDownloadedEbookFirst && onDevice.contains(.ebook),
            placeIsAudioScaled: book.position?.locator.isAudioScaled ?? false)
    }

    public func startListening(
        to book: Book, nowPlaying: NowPlayingController, settings: PlaybackSettings,
    ) async {
        // A concurrent duplicate is dropped, not queued: the first call is
        // already starting this same playback. `listeningError` is nil while
        // it is in flight, so CarPlay's success signal stays honest.
        guard !isStartingListening else { return }
        isStartingListening = true
        // Claimed here, where the start begins, rather than in `attachListening`
        // where `listeningBook` is first written — which is a manifest fetch, an
        // extraction and a duration measurement further on. Until this existed a
        // removal arriving in that window found nothing playing and did nothing.
        // The format is unknown yet: which download this will read is what the
        // next hundred lines decide.
        startingListening = (book.uuid, nil)
        defer {
            isStartingListening = false
            startingListening = nil
        }
        // And under which account. An account exit drops the claim
        // (`leaveAccount`), but a claim is only a book uuid, and the same
        // server hands the same uuids to the next account: a claim on this
        // book made after the exit would let this start through again. The
        // generation cannot be taken back.
        let generation = catalogueGeneration
        // Clear last time's error at the top of every genuine attempt, so no
        // later `return` — the resume fast-path below included — can leave a
        // stale message that CarPlay's `onPlay` would read back as this
        // attempt's outcome. Each attempt now speaks only for itself.
        listeningError = nil
        // This guard used to return with `listeningError` untouched — so a
        // failure here read as whatever the *previous* attempt happened to
        // leave behind, nil included. CarPlay's `onPlay` reports this value
        // back verbatim as its success signal, so a stale nil made this
        // attempt's early return look identical to nothing having gone wrong:
        // the row pushed straight to Now Playing with no audio behind it.
        guard let session, let url = Self.normalizeServerURL(serverAddress) else {
            listeningError = "Not signed in yet."
            return
        }
        // One player at a time. Each coordinator owns its own AVQueuePlayer, so
        // starting an audiobook over running narration is two voices at once —
        // and whichever attached to Now Playing second silently released the
        // other, which is the second way audio "disappeared".
        stopNarration()
        // The caller's copy, until the server is found to hold a newer place.
        var book = book
        // Whether this start has already asked the server where the book is.
        var askedServer = false
        if listeningBook?.uuid == book.uuid, let coordinator = listening {
            var movedOn = false
            // A pause long enough for the book to have been read or listened
            // to elsewhere asks first. A shorter one is a listener picking up
            // where they paused, and the engine already knows where that is.
            if !coordinator.player.isPlaying, let pausedAt = listeningPausedAt,
               Date().timeIntervalSince(pausedAt) >= listeningPauseWorthChecking {
                askedServer = true
                let refreshed = await refreshedForListening(book)
                guard startStillClaimed(book, since: generation) else { return }
                // A hand-off or a stop took the engine while the server was
                // asked; it is theirs now.
                guard listening === coordinator else {
                    IssaLog.info("listening start stood down", ["book": book.title])
                    return
                }
                if let refreshed, refreshed.movedOn {
                    // A place this device never wrote. The stop below lets go
                    // of this engine without writing, and the start rebuilds
                    // from the newer place.
                    IssaLog.info("listening resume moved to a newer place", ["book": book.title])
                    book = refreshed.book
                    movedOn = true
                }
            }
            if !movedOn {
                // The coordinator's resume, which reopens a file that failed.
                await coordinator.resume()
                // The reader may have taken the snapshot and the cover while this
                // book sat paused, and nothing else republishes on a resume.
                publishListeningSnapshot(book: book, coordinator: coordinator)
                return
            }
        }
        // A *different* audiobook already playing has to be stopped too — the
        // guard above only catches resuming the same one. Without this,
        // switching books mid-listen built a second AudiobookCoordinator with
        // its own AVQueuePlayer and left the first one playing, retained by its
        // own rate observer, with no control anywhere in the UI still pointing
        // at it.
        if listening != nil {
            stopListening(nowPlaying: nowPlaying)
        }
        // Where the server says the book is now, before anything resolves a
        // place from it. Every caller hands over the copy it had — the car's
        // list, the book screen, the Watch — and a place read or listened to
        // on another device since that copy was taken was played over: the
        // engine started from the old place and its writer saved it fifteen
        // seconds later. Through the catalogue's own refresh, so the resume,
        // the audio clock's guard and the shelf all see the same answer
        // (`attachListening`, `prepareListeningGuard`). Not waited on for
        // long: with no answer the start goes on from the copy it has.
        if !askedServer, let refreshed = await refreshedForListening(book) {
            guard startStillClaimed(book, since: generation) else { return }
            book = refreshed.book
        }
        listeningError = nil
        let content = BookContentService(client: session.client)
        // An aligned read-along already on the device plays from its *own*
        // narration chunks, through a manifest synthesised over them.
        //
        // This is the whole fix for the car. The server's manifest for the same
        // book lists the original upload — one file named after the book —
        // while everything this app has ever stored about it names the EPUB's
        // chunks, so `AudioAnchor` matched nothing, the resume ladder ran out,
        // and the drive started at chapter one. Playing the chunks the anchor
        // already names means there is nothing left to match: the two engines
        // share a track list by construction.
        //
        // Downloaded only. Streaming a book chunk by chunk is a different
        // feature, and this path is exactly as offline as the read-along it
        // borrows the audio from.
        if playsOwnChunks(of: book) {
            // The claim narrows. From here to the attach this start is reading
            // the read-along's own extracted chunks, so a removal of *that*
            // edition must stop it and a removal of the audiobook beside it must
            // not.
            startingListening = (book.uuid, .readaloud)
            if let built = await synthesisedListening(for: book, content: content) {
                // The extraction is the longest suspension in this method —
                // hundreds of megabytes through the deflater, and a duration
                // measured per chunk — so it is the likeliest place for a
                // removal to land. A cleared claim means one did.
                //
                // And the disk is asked again, because `isDownloaded` answers
                // for the undo window too: the bytes are still there for six
                // seconds after the reader taps Remove, and starting a book out
                // of files that are already on their way off the device is what
                // this whole guard exists to stop.
                guard startStillClaimed(book, since: generation),
                      isDownloaded(book, format: .readaloud)
                else { return }
                let attached = await attachListening(
                    manifest: built.manifest, source: .files(built.files),
                    chapters: built.chapters, timeline: built.timeline,
                    manifestKind: .synthesised,
                    book: book, nowPlaying: nowPlaying, settings: settings)
                // `.wouldNotPlay` is the only outcome with anywhere left to go.
                // A start that worked is finished, and a slot that changed hands
                // belongs to whatever took it — trying the server's manifest
                // there would stop the read-along a hand-off has just begun.
                guard attached == .wouldNotPlay else { return }
                // The chunks are on disk and the manifest built over them, and
                // they still would not load — a half-deleted extraction is the
                // ordinary way. The server has the original upload, so the book
                // is not out of options: falling back is what this path already
                // does when the manifest cannot be *built*, and a manifest that
                // builds and then will not play is the same outcome arriving one
                // step later.
                IssaLog.warning("chunk playback would not start; trying the server's manifest", [
                    "book": book.title,
                ])
                // The coordinator that would not play still holds Now Playing
                // and its own rate observer, and the fall-back is about to
                // install another. The same call the "different book already
                // playing" branch above makes, for the same reason.
                stopListening(nowPlaying: nowPlaying)
                // Cleared because this is a second genuine attempt and CarPlay
                // reads `listeningError` back as the outcome of the whole call.
                // Whatever happens below will speak for itself.
                listeningError = nil
            }
        }
        // An account exit while the extraction ran cancelled it, and what
        // comes next is a request for the departed account's book made with
        // the arriving account's token. Only the account is asked here: a
        // removal that dropped the claim is answered after the fetch, as it
        // always has been.
        guard catalogueGeneration == generation else {
            IssaLog.info("listening start stood down", ["book": book.title])
            return
        }
        let service = AudiobookService(client: session.client, baseURL: url, tokens: session.tokenProvider)
        do {
            // A downloaded single-file audiobook plays without the server: the
            // track list was kept beside the file when it was fetched, and a
            // fetch that has to cross a tunnel or an airplane-mode flight
            // before the file is so much as looked at is the bug this order
            // replaces.
            let manifest: AudiobookManifest
            // Set only for a stand-in, which plays the whole file as one track
            // and has to say how a place in it reads in the server's terms.
            var standIn: StandIn?
            // Read once for the whole start: it is a decode, and both the
            // single-file shortcut and the stand-in want it.
            let keptManifest = isDownloaded(book, format: .audiobook)
                ? content.savedManifest(for: book) : nil
            if let kept = keptManifest, kept.playableTracks.count == 1 {
                manifest = kept
            } else {
                do {
                    manifest = try await service.manifest(for: book.uuid)
                    // A download from before the track list was kept gets its
                    // copy the first time the server answers.
                    keepManifest(manifest, for: book, content: content)
                } catch {
                    // The server did not answer, and the file is here: it is
                    // the whole book as one file, so a track list over it
                    // stands in for the one that could not be fetched.
                    guard let stood = await manifestOverDownload(
                        for: book, content: content, kept: keptManifest)
                    else { throw error }
                    let named = StandIn(kept: keptManifest, fileLength: stood.fileLength)
                    IssaLog.info("playing the download without the server's manifest", [
                        "book": book.title,
                        "writesPositions": String(named.writesPositions),
                    ])
                    manifest = stood.manifest
                    standIn = named
                }
            }
            // The network round trip is a suspension like any other, and on a
            // slow connection a long one.
            guard startStillClaimed(book, since: generation) else { return }
            guard !manifest.playableTracks.isEmpty else {
                listeningError = "This audiobook has no playable tracks on the server."
                return
            }
            // Play the downloaded file when it can stand in for the manifest;
            // otherwise stream, with the token travelling as a cookie because
            // AVFoundation makes its own requests and never sees our headers.
            //
            // "Stand in" means the manifest has exactly one playable track:
            // the download is the whole book as a single file, while the
            // coordinator drives playback track by track against the manifest.
            // Handing it one file for a 17-track book applied every per-track
            // offset to that same file — a resume at 50% seeked minutes in
            // instead of hours, and then persisted the double-counted clock.
            //
            // Through the model, so an audiobook inside its undo window is
            // streamed rather than played from a file about to be deleted.
            let playableAsOneFile = manifest.playableTracks.count == 1
                && isDownloaded(book, format: .audiobook)
            // And the claim narrows for the last time: either this start is
            // about to read the `.audiobook` download, or it is streaming and no
            // removal can touch it.
            startingListening = (book.uuid, playableAsOneFile ? .audiobook : nil)
            let source: AudiobookCoordinator.Source = playableAsOneFile
                ? .local(content.localURL(for: book, format: .audiobook))
                : .streaming(
                    base: service.trackBase(for: book.uuid),
                    cookies: await service.playbackCookies(for: book.uuid),
                )
            // The cookies are a second round trip on the streaming branch.
            guard startStillClaimed(book, since: generation) else { return }
            let attached = await attachListening(
                manifest: manifest, source: source, chapters: [], timeline: nil,
                manifestKind: .original, standIn: standIn,
                book: book, nowPlaying: nowPlaying, settings: settings)
            // A start that produced no audio must not leave the book sitting in
            // the listening slot. `declined` has already set `listeningError`,
            // which is what CarPlay reads back — but `playingBookUUID`, the
            // mini bar and the lock screen all read `listeningBook`, and a
            // coordinator holding nothing would keep claiming the book until
            // the next start. There is nowhere left to fall back to here: this
            // *is* the fall-back.
            if attached == .wouldNotPlay { stopListening(nowPlaying: nowPlaying) }
        } catch {
            IssaLog.failure("start listening", error, ["book": book.title])
            // A request that failed after the account it was made for had
            // gone is not news for the account that has arrived.
            guard catalogueGeneration == generation else { return }
            listeningError = Self.message(for: error)
        }
    }

    /// How long an audiobook's start waits for the server's place
    /// (`refreshedForListening`). A property so a test can shorten it.
    @ObservationIgnored var listeningPlaceWait: Duration = .seconds(1)
    /// How long the engine in the slot has to have been paused before a
    /// resume asks the server whether the book moved on elsewhere, in
    /// seconds.
    @ObservationIgnored var listeningPauseWorthChecking: TimeInterval = 5 * 60
    /// When the engine in the slot was paused, or nil while it plays. The
    /// first pause is kept, not the latest notification of one.
    @ObservationIgnored var listeningPausedAt: Date?

    /// The catalogue's copy of `book` after asking the server for it, within
    /// `listeningPlaceWait`, for an audiobook about to start.
    ///
    /// Books that play their own read-along chunks are asked about too: their
    /// place is the server's as well, and the resume's anchor-age and
    /// reading-position rungs are only right against the newest one. Not
    /// asked offline, or for a book the catalogue does not hold, which
    /// includes every book from the reader's own files. A late answer still
    /// lands in the catalogue (`BoundedWait` never cancels the request), and
    /// the start goes on from the copy it had.
    ///
    /// When the answer moves the place on, the other clock's mark is cleared,
    /// as a chosen write clears it in `admitPosition`. The same clock's guard
    /// is lowered by the refresh (`reseedGuards`); the other one knew only
    /// where this device last was, and a newer place on the text read on
    /// another device would otherwise leave every listening write after it
    /// refused until the listener scrubbed.
    ///
    /// - Returns: nil when the server was not asked; otherwise the copy to
    ///   start from, and whether its place is newer than the one held before.
    private func refreshedForListening(_ book: Book) async -> (book: Book, movedOn: Bool)? {
        // Not while nobody knows whose sign-in this is: see `checkLatestPlace(of:)`.
        guard reachability.isOnline, book.localCopy == nil,
              let session, identityIsKnown(for: session),
              let before = books.first(where: { $0.uuid == book.uuid })
        else { return nil }
        let answered = await BoundedWait.run(for: listeningPlaceWait) { [weak self] in
            await self?.refresh(book: before)
        }
        guard let after = books.first(where: { $0.uuid == book.uuid }) else { return nil }
        let movedOn = (after.position?.timestamp ?? -.infinity)
            > (before.position?.timestamp ?? -.infinity)
        if movedOn, let locator = after.position?.locator {
            let other = Self.positionGuardKey(book.uuid, isAudioScaled: !locator.isAudioScaled)
            if let sibling = positionGuards[other] {
                positionGuards[other] = sibling.forgettingItsMark()
            }
            IssaLog.info("listening starts from a newer place", [
                "book": book.title,
                "scale": locator.isAudioScaled ? "audio" : "text",
            ])
        } else if !answered {
            IssaLog.info("listening start did not hear from the server in time", ["book": book.title])
        }
        return (after, movedOn)
    }

    /// Keeps the server's manifest beside a downloaded audiobook, whatever its
    /// track count. Best effort: without a copy the book still plays, from the
    /// server.
    ///
    /// A manifest with several tracks is kept as knowledge, not as a way to
    /// play: a start plays from a kept one-track manifest only, and a kept
    /// multi-track one is what a stand-in names a place by.
    private func keepManifest(
        _ manifest: AudiobookManifest, for book: Book, content: BookContentService,
    ) {
        guard isDownloaded(book, format: .audiobook) else { return }
        do {
            try content.saveManifest(manifest, for: book)
        } catch {
            IssaLog.failure("keep audiobook manifest", error, ["book": book.title])
        }
    }

    /// A one-track manifest measured from the downloaded file, for an audiobook
    /// played while the server's manifest cannot be fetched. Nil when the file
    /// is not here or has no length.
    ///
    /// The track is the whole file, named by the file's own name, and its clock
    /// is seconds into the file. Which track and offset of the server's that is
    /// is `OfflineStandIn`'s to say, from the kept manifest this was given: a
    /// kept one-track manifest never reaches here, since a start plays from it.
    private func manifestOverDownload(
        for book: Book, content: BookContentService, kept: AudiobookManifest?,
    ) async -> (manifest: AudiobookManifest, fileLength: TimeInterval)? {
        guard isDownloaded(book, format: .audiobook) else { return nil }
        let url = content.localURL(for: book, format: .audiobook)
        let name = url.lastPathComponent
        let lengths = await ChunkDurations.measure([name: url], cached: [:])
        guard let length = lengths[name], length > 0 else { return nil }
        return (
            AudiobookManifest(
                metadata: .init(title: ["und": book.title], duration: length),
                readingOrder: [.init(
                    href: name, type: kept?.playableTracks.first?.type,
                    title: book.title, duration: length)]),
            length)
    }

    /// What a stand-in session needs to name a place the server understands.
    struct StandIn {
        /// The server's manifest kept beside the download, when it is.
        let kept: AudiobookManifest?
        /// The downloaded file's measured length.
        let fileLength: TimeInterval

        /// Whether a place in the file can be written to the server.
        var writesPositions: Bool {
            kept.map { OfflineStandIn.matches($0, fileLength: fileLength) } ?? false
        }
    }

    /// Set for the engine in the slot when it is a stand-in, nil for every
    /// other session.
    private(set) var listeningStandIn: StandIn?

    /// The book's media overlay, where the start of its audio had one: what
    /// turns a place that was read into a place in the audio.
    private var listeningTimeline: SMILTimeline?

    /// Whether the listening writer may record a place on the server for the
    /// engine in the slot. False only for a stand-in with no kept manifest of
    /// the file's length: it writes nothing, and resumes from the stored place.
    var listeningWritesPositions: Bool { listeningStandIn?.writesPositions ?? true }

    /// Which downloaded audiobooks were asked about, and under which account.
    private var manifestBackfillAsked: [String: Int] = [:]
    /// Books whose request failed on the transport, the most recent failure
    /// last: asked after every other book in the next pass, in this order, so
    /// one that always times out cannot hold up the rest.
    private var manifestBackfillTimedOut: [String] = []
    private var manifestBackfillRunning = false

    /// Keeps the server's manifest for every downloaded audiobook that has
    /// none, the first time the server is reachable.
    ///
    /// A download from before the track list was kept got its copy only when
    /// Listen was pressed with the server answering, so a book played
    /// offline from the start never had the real track names. A refresh that
    /// worked is the proof the server is there. One pass runs at a time. A book
    /// the server refused, or answered with something unreadable, or with a
    /// status that will not change, is marked asked and the pass goes on; a
    /// status that may pass (5xx, 429, 408, 425) leaves it unmarked and the
    /// pass goes on. A request that never got an answer ends the pass, since
    /// the rest would only wait out the same timeout, and that book goes last
    /// the next time.
    func backfillAudiobookManifests(session: Session, generation: Int) async {
        guard !manifestBackfillRunning,
              let url = Self.normalizeServerURL(serverAddress) else { return }
        manifestBackfillRunning = true
        defer { manifestBackfillRunning = false }
        let content = BookContentService(client: session.client)
        let service = AudiobookService(
            client: session.client, baseURL: url, tokens: session.tokenProvider)
        let candidates = books.filter {
            isDownloaded($0, format: .audiobook) && manifestBackfillAsked[$0.uuid] != generation
        }
        // Whether a usable manifest is kept is read off the main thread: a
        // file that will not decode is as good as none.
        let books = candidates
        let wanting = await Task.detached {
            Set(books.filter { content.savedManifest(for: $0) == nil }.map(\.uuid))
        }.value
        let ordered = candidates.filter { wanting.contains($0.uuid) }
        let slow = manifestBackfillTimedOut.compactMap { uuid in ordered.first { $0.uuid == uuid } }
        let queue = ordered.filter { !manifestBackfillTimedOut.contains($0.uuid) } + slow
        for book in queue {
            guard catalogueGeneration == generation, self.session === session else { return }
            let manifest: AudiobookManifest
            do {
                manifest = try await service.manifest(for: book.uuid)
            } catch {
                guard catalogueGeneration == generation, self.session === session else { return }
                switch Self.backfillOutcome(of: error) {
                case .refused: manifestBackfillAsked[book.uuid] = generation
                case .retryLater: break
                case .timedOut:
                    manifestBackfillTimedOut.removeAll { $0 == book.uuid }
                    manifestBackfillTimedOut.append(book.uuid)
                    return
                case .stop: return
                }
                continue
            }
            guard catalogueGeneration == generation, self.session === session else { return }
            manifestBackfillAsked[book.uuid] = generation
            manifestBackfillTimedOut.removeAll { $0 == book.uuid }
            keepManifest(manifest, for: book, content: content)
        }
    }

    /// What a failed manifest request means for the backfill.
    enum BackfillOutcome { case refused, retryLater, timedOut, stop }

    /// Answered with a refusal, something unreadable or a permanent status:
    /// asked, for this account. A status that may pass: not marked. Not
    /// reaching the server: the pass ends. Turned away for the account's sake
    /// or cancelled: the pass ends too.
    static func backfillOutcome(of error: Error) -> BackfillOutcome {
        switch error as? StorytellerError {
        case .notFound, .forbidden, .decoding: .refused
        case let .server(status, message):
            StorytellerError.server(status: status, message: message).isRetryable
                ? .retryLater : .refused
        case .transport: .timedOut
        default: .stop
        }
    }

    /// Builds a manifest over this book's own narration chunks, off the main
    /// actor.
    ///
    /// Returns nil for every way this can honestly fail — a read-along with no
    /// narration in it, an archive that will not open, an extraction that ran
    /// out of disk — and the caller falls back to the server's manifest, which
    /// is today's behaviour. Falling back is always safe: the chunk path is an
    /// improvement on the resume, not a requirement for playing at all.
    private func synthesisedListening(
        for book: Book, content: BookContentService,
    ) async -> (
        manifest: AudiobookManifest, chapters: [AudiobookChapter],
        files: [String: URL], timeline: SMILTimeline
    )? {
        let epubURL = content.localURL(for: book, format: .readaloud)
        let bookID = book.uuid
        let title = book.title
        // The reader's, when a reader is open — the archive is already inflated
        // and the overlay already parsed, and doing both again for a book on
        // screen is seconds of work for an answer in memory. Both are `Sendable`.
        let openPackage = readers[book.uuid]?.package
        let openTimeline = readers[book.uuid]?.timeline
        let started = Date()

        // Held, not merely awaited. `Task.detached` does not inherit
        // cancellation, so the only handle a removal has on this work is the
        // task itself — and without one the extraction inside it went on
        // inflating several hundred megabytes into a directory the reader had
        // just emptied, putting the whole book back. See
        // `AudioExtraction.extractAudio`, which is where the cancellation is
        // actually noticed.
        let extraction = Task.detached(priority: .userInitiated) {
            () -> (result: ChunkManifest.Result, timeline: SMILTimeline)? in
            do {
                let source = try ReadaloudSource.load(
                    epubURL: epubURL, bookID: bookID,
                    package: openPackage, timeline: openTimeline)
                guard !source.timeline.isEmpty, !source.audioFiles.isEmpty else {
                    // A read-along whose alignment the server claims but whose
                    // EPUB carries no overlay. The server's own manifest is
                    // then the only track list there is.
                    IssaLog.warning("read-along has no narration; playing original", [
                        "book": title,
                    ])
                    return nil
                }
                let cached = ChunkDurations.load(bookID: bookID)
                let measured = await ChunkDurations.measure(source.audioFiles, cached: cached)
                // Only when it grew. A book whose lengths are all known already
                // must not rewrite the file on every play.
                if measured.count > cached.count {
                    try? ChunkDurations.save(measured, bookID: bookID)
                }
                return (
                    ChunkManifest.make(
                        timeline: source.timeline, package: source.package,
                        audioFiles: source.audioFiles, durations: measured, title: title),
                    source.timeline
                )
            } catch is CancellationError {
                // Ordinary, and named as such. A removal revoking an extraction
                // is a thing the reader asked for, and logging it as a failure
                // would send the next person reading these lines looking for a
                // broken archive.
                IssaLog.info("chunk extraction revoked", ["book": title])
                return nil
            } catch {
                IssaLog.failure("chunk manifest", error, ["book": title])
                return nil
            }
        }
        listeningExtraction = extraction
        defer { listeningExtraction = nil }
        let built = await extraction.value

        guard let built, !built.result.manifest.playableTracks.isEmpty else { return nil }
        IssaLog.info("chunk manifest built", [
            "book": title,
            "tracks": String(built.result.manifest.playableTracks.count),
            "chapters": String(built.result.chapters.count),
            "ms": String(format: "%.1f", Date().timeIntervalSince(started) * 1_000),
        ])
        return (built.result.manifest, built.result.chapters, built.result.files, built.timeline)
    }

    /// How an attach ended, for the one caller that has somewhere else to go.
    enum ListeningAttachment: Equatable {
        /// Positioned, owned by this call, and playing unless the resume said
        /// otherwise.
        case started
        /// The audio this manifest names would not load. The book is silent and
        /// `listeningError` says so; another manifest for the same book is
        /// worth trying.
        case wouldNotPlay
        /// The listening slot changed hands while this call was suspended — a
        /// hand-off took the book. Nothing to retry and nothing to tidy: what
        /// is in the slot now owns it, and it is not ours.
        case slotTaken
    }

    /// Hands a manifest to a coordinator, the Now Playing centre and the
    /// position writer, and starts it where the resume ladder says.
    ///
    /// One tail for both track lists. The two paths above differ only in what
    /// they are playing and how they name it, and the moment the second one
    /// existed, every fix to the order of these lines — the guard before the
    /// seek, the publish after it — would otherwise have had to be made twice.
    ///
    /// Internal rather than private so `IssaSharedTests` can reach it, on the
    /// same terms as `installListening`: reaching it through `startListening`
    /// needs a signed-in session and a server holding a manifest, and the two
    /// things worth asserting here — that a book which will not load says so,
    /// and that a hand-off mid-flight is not overrun — are about this method
    /// alone.
    ///
    /// - Returns: what became of it. See `ListeningAttachment`.
    @discardableResult
    func attachListening(
        manifest: AudiobookManifest,
        source: AudiobookCoordinator.Source,
        chapters: [AudiobookChapter],
        timeline: SMILTimeline?,
        manifestKind: ListeningResume.ManifestKind,
        standIn: StandIn? = nil,
        book: Book,
        nowPlaying: NowPlayingController,
        settings: PlaybackSettings,
    ) async -> ListeningAttachment {
        // The `stopNarration()` in `startListening` ran before a network round
        // trip and an extraction; a read-along the reader tapped *during* either
        // would otherwise still be playing when the audiobook starts, two voices
        // at once. Stop again now that the suspensions are over, just before
        // this coordinator takes over Now Playing.
        stopNarration()
        let coordinator = AudiobookCoordinator(
            manifest: manifest, source: source, chapters: chapters)
        coordinator.player.rate = Float(settings.playbackRate)
        // The level belongs to the book, not to the surface it is played
        // from: Listening, CarPlay and the lock screen all arrive here, and
        // a trim set in the reader has to survive the move.
        coordinator.player.gain = VolumeTrim.gain(settings.volumeTrim(for: book.uuid))
        listening = coordinator
        listeningBook = book
        listeningStandIn = standIn
        listeningTimeline = timeline ?? readers[book.uuid]?.timeline
        // Which file this engine will actually be reading, taken from the
        // source rather than guessed later: `.files` is the read-along's own
        // extracted chunks, `.local` is the single downloaded upload, and a
        // stream is on nobody's disk. It is the only thing that lets a removal
        // stop the engine that was reading what went and leave the other alone.
        listeningFormat = Self.formatRead(by: source)
        // A new engine has not been paused yet; the observer below notes it.
        listeningPausedAt = nil
        // Play and pause both have to reach the widget, and the only
        // recurring publish is behind a "progress moved" guard that a
        // paused book never passes — so isPlaying could be set true and
        // never set false again.
        coordinator.player.setRateObserver(for: self) { [weak self, weak coordinator] rate in
            guard let self, let coordinator else { return }
            // When this engine was paused, for a resume that has to ask
            // whether the book moved on elsewhere meanwhile (`startListening`).
            if self.listening === coordinator {
                if rate > 0 {
                    self.listeningPausedAt = nil
                } else if self.listeningPausedAt == nil {
                    self.listeningPausedAt = Date()
                }
            }
            // The rate the player just reported, not `effectiveRate`.
            // `play()` notifies before AVPlayer's timeControlStatus leaves
            // `waitingToPlayAtSpecifiedRate`, so re-reading it here would
            // publish "not playing" the instant someone pressed play.
            self.publishListeningSnapshot(
                book: book, coordinator: coordinator, isPlaying: rate > 0)
        }
        nowPlaying.attach(
            coordinator: coordinator, book: book, session: session,
            chapterTitle: { [weak coordinator] in coordinator?.chapterTitle },
        )
        let resume = await resolveListeningStart(
            for: book, coordinator: coordinator,
            timeline: timeline, manifestKind: manifestKind, standIn: standIn)
        // The slot, after every suspension. `listening` was published before
        // the two awaits in this method — a resume to resolve, then an
        // AVFoundation item to load, which is seconds — and a hand-off firing
        // in that window pauses this coordinator, starts the read-along and
        // calls `stopListening`. Without this the start woke up and played the
        // orphan anyway: two voices on one book and two position writers
        // arguing over it. Identity, not the book's uuid, because starting the
        // same book twice is exactly the case that has to lose. The precedent
        // is `watchListeningProgress`'s own check on resume, and `load`'s
        // generation counter one layer down.
        guard listening === coordinator else {
            return slotChangedHands(book, coordinator, at: "resolvedStart")
        }
        IssaLog.info("listening started", [
            "book": book.title,
            "from": resume.reason.rawValue,
            "atBookTime": String(format: "%.1f", resume.bookTime ?? -1),
            "storedProgress": String(format: "%.4f", book.progress ?? -1),
            "manifestKind": manifestKind.rawValue,
            "trackCount": String(coordinator.tracks.count),
            "source": manifestKind == .synthesised ? "chunks" : "original",
        ])
        // Before a note of audio plays: an unresolved start plays from zero,
        // and the fifteen-second writer must not be allowed to persist that
        // zero over a place this app simply could not find.
        prepareListeningGuard(for: book, trusted: resume.isTrusted)
        if let time = resume.bookTime {
            // Only if the seek actually landed. `start(atProgress:)` below
            // already refuses to play a player holding nothing; a resolved
            // start whose chunk is missing deserves the same silence, logged
            // by `load`, rather than a book that claims to be playing.
            let token = coordinator.player.beginStart()
            let outcome = await coordinator.seek(toBookTime: time)
            guard listening === coordinator else {
                return slotChangedHands(book, coordinator, at: "seeked")
            }
            switch outcome {
            case .landed:
                // Not over a pause that landed while the file opened.
                coordinator.player.playAfterStart(token)
            case .unplayable:
                return declined(book, reason: "seekDeclined")
            case .superseded:
                // A newer load inside this same coordinator overtook the resume
                // seek — a CarPlay chapter tap while the book was opening is the
                // ordinary way. The identity check above passes, because it is
                // the *same* coordinator, so this used to read as "that book's
                // audio would not play": the error banner went up and the return
                // tore down a coordinator the car was already playing out loud.
                //
                // Nothing to do and nothing to say, so fall through to the
                // publish and the position writer rather than returning. Those
                // two are the reason: the writer has to be armed whatever landed
                // this book on the lock screen, or an hour of listening is
                // written nowhere. No `play()` either — the newer load decides
                // whether this book is playing, and it has already decided.
                IssaLog.info("listening resume was overtaken by a newer load", [
                    "book": book.title,
                ])
            }
        } else {
            let outcome = await coordinator.start(atProgress: 0)
            guard listening === coordinator else {
                return slotChangedHands(book, coordinator, at: "started")
            }
            // Its outcome, as the resolved branch above takes the seek's. The
            // player's href was asked instead, and a first track that exists
            // and will not open had already set it before failing — so a
            // start from nowhere over a broken track was reported as started:
            // CarPlay pushed Now Playing for a silent book, the writer was
            // armed, and a synthesised manifest never fell back to the
            // server's original upload.
            switch outcome {
            case .landed:
                break
            case .unplayable:
                return declined(book, reason: "nothingLoaded")
            case .superseded:
                // As above: a newer load in this same coordinator owns the
                // player — a chapter tap while the book was opening — so the
                // book is fine and playing from there. Nothing to say, and the
                // publish and the writer below are still owed.
                IssaLog.info("listening start was overtaken by a newer load", [
                    "book": book.title,
                ])
            }
        }
        // After the seek, never before: a coordinator one line old still
        // reads bookTime 0, so publishing here would have announced every
        // resumed audiobook at 0% and left that on disk if the listener
        // paused inside the next fifteen seconds.
        publishListeningSnapshot(book: book, coordinator: coordinator)
        watchListeningProgress(book: book, coordinator: coordinator)
        // A start finishing over a reader already open on this book. Every other
        // trigger fires before the engine exists, so the decision they woke
        // found nothing playing; this is the only one that can catch a listener
        // who pressed Listen from the page they were reading.
        considerListeningHandoff(trigger: .listeningStarted, duringStart: true)
        return .started
    }

    /// Says out loud that a start produced no audio, and stops before it can
    /// look like one that did.
    ///
    /// The publish and the position writer both used to run here regardless, on
    /// a player holding nothing — and `listeningError` was left at the nil
    /// `startListening` set on the way in. CarPlay reads that value back
    /// verbatim as its success signal, so a silent failure pushed the row
    /// straight to Now Playing with no audio behind it: the exact outcome
    /// `startListening`'s own note says must never happen again.
    private func declined(_ book: Book, reason: String) -> ListeningAttachment {
        IssaLog.warning("listening produced no audio", [
            "book": book.title, "reason": reason,
        ])
        listeningError = "That book's audio would not play. Try downloading it again."
        return .wouldNotPlay
    }

    /// Silences a start that woke up to find the book already somewhere else.
    ///
    /// Silenced, not merely abandoned: `start(atProgress:)` plays as part of
    /// starting, so by the time this is reached the orphan can already be
    /// audible — which is the second voice the re-check exists to prevent. Its
    /// rate observers go too, or they would keep republishing this book to the
    /// widget and the lock screen over whatever took the slot.
    ///
    /// Now Playing is deliberately left alone. Whatever took the book has
    /// claimed it — a hand-off attaches the reader's own coordinator — and
    /// detaching here would take it straight back off the lock screen, which is
    /// the same trap `narrationDidStart` avoids by passing no controller.
    ///
    /// - Returns: the outcome, for `attachListening`, which has a caller that
    ///   needs it. The hand-off calls this for the `removeRateObservers()` —
    ///   without it the orphan goes on republishing its book to the widget and
    ///   the lock screen over whatever took the slot — and has an answer of its
    ///   own to give.
    @discardableResult
    private func slotChangedHands(
        _ book: Book, _ coordinator: AudiobookCoordinator, at stage: String,
    ) -> ListeningAttachment {
        coordinator.player.removeRateObservers()
        coordinator.player.pause()
        IssaLog.info("listening slot changed hands while starting", [
            "book": book.title, "stage": stage,
        ])
        return .slotTaken
    }

    /// Stops playback and lets go of everything holding onto it.
    ///
    /// Order matters twice over. `pause()` notifies its rate observers
    /// synchronously, so pausing before dropping them republished the book —
    /// to the App Group and to the lock screen — which on sign-out meant doing
    /// so with a token that had just been revoked. And detaching Now Playing is
    /// not optional: it holds the coordinator strongly, so without it the
    /// refresh loop kept the book on the lock screen and its Play button
    /// resumed it.
    public func stopListening(nowPlaying: NowPlayingController?) {
        listeningProgressTask?.cancel()
        listeningProgressTask = nil
        // Told here, since the observer that would have told it is about to go.
        if let listening, let listeningBook {
            history.rateChanged(listening, book: listeningBook, isPlaying: false)
        }
        listening?.player.removeRateObservers()
        nowPlaying?.attach(coordinator: nil, book: nil)
        listening?.player.pause()
        listening = nil
        listeningBook = nil
        listeningTimeline = nil
        listeningFormat = nil
        listeningPausedAt = nil
    }

    /// The reader's own stop of the audiobook engine holding a book: the
    /// position first, then `stopListening`.
    ///
    /// `stopListening` cancels the writer without writing, and has to: a
    /// sign-out must not send a position with a token it has just revoked, a
    /// hand-off to the read-along must not write the audio clock over a
    /// position that is now on the reader's, and a removal is taking the files
    /// the position was read from. A reader pressing Stop is none of those, and
    /// the up to fifteen seconds since the writer's last tick were otherwise
    /// lost from the server, and from the car's next resume.
    ///
    /// Paused first, so the sound ends when the reader asked and not when the
    /// write has drained a slow network; the position is then the one they
    /// stopped at. And for the engine that was asked about: the write
    /// suspends, for as long as a slow network takes, and a hand-off or
    /// another book that took the slot meanwhile is not this call's to stop.
    ///
    /// That is the same coordinator, not only the same book. Switching to
    /// another book and back installs a new coordinator under the same uuid,
    /// and a uuid check let this old Stop cancel its writer, pause it and
    /// detach its Now Playing. Nor is a coordinator the reader pressed Play on
    /// while the write was out: Stop paused it, so playing again is a later
    /// choice than this one.
    ///
    /// - Parameter bookUUID: the book the reader stopped.
    public func stopListeningWritingPosition(
        of bookUUID: String, nowPlaying: NowPlayingController?,
    ) async {
        guard listeningBook?.uuid == bookUUID, let coordinator = listening else { return }
        coordinator.player.pause()
        await beforeWritingListeningPosition?()
        await writeListeningPositionNow()
        guard listening === coordinator, !coordinator.player.isPlaying else { return }
        stopListening(nowPlaying: nowPlaying)
    }

    /// Awaited by `stopListeningWritingPosition` between its pause and its
    /// write. A test seam, nil in production, as `beforeQueueingStatus` is:
    /// the write's only suspensions are the store and the network, and
    /// nothing outside the model can hold either open to put a second
    /// coordinator in the slot meanwhile.
    @ObservationIgnored var beforeWritingListeningPosition: (@MainActor () async -> Void)?

    /// Called when a hand-off's `resumeNarration` has returned, before it is
    /// acted on. A test seam, nil in production, synchronous.
    @ObservationIgnored var afterHandOffResume: (@MainActor () -> Void)?

    /// Which downloaded edition a source reads, if any.
    ///
    /// `.files` is a manifest synthesised over a read-along's own narration
    /// chunks, which are extracted from — and deleted with — the `.readaloud`
    /// package. `.local` is the server's single upload, the `.audiobook`
    /// download played whole. A stream reads nothing on this device, so no
    /// removal can silence it.
    private static func formatRead(
        by source: AudiobookCoordinator.Source,
    ) -> BookContentService.Format? {
        switch source {
        case .files: .readaloud
        case .local: .audiobook
        case .streaming: nil
        }
    }

    /// Writes the listening position back periodically.
    ///
    /// An hour of listening is as much progress as an hour of reading, and
    /// losing it on a crash or a battery death is just as annoying.
    ///
    /// Internal, and with the interval in the signature, for the reason
    /// `installListening` is internal: the only way to see what a cancelled
    /// tick does is to cancel one mid-sleep, and a suite that had to wait
    /// fifteen real seconds per assertion is a suite nobody runs.
    /// - Parameter interval: how long between writes. Production passes
    ///   nothing; a test drives it in milliseconds.
    func watchListeningProgress(
        book: Book, coordinator: AudiobookCoordinator, every interval: Duration = .seconds(15),
    ) {
        listeningProgressTask?.cancel()
        listeningLastWritten = -1
        listeningProgressTask = Task { [weak self, weak coordinator] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                // `try?` swallows the `CancellationError`, and the loop test
                // above only runs at the top — so a cancel landing inside the
                // sleep used to run this whole body regardless. That matters
                // because the body *spends* things: `consumeSteering()` below
                // is read-and-clear, so the stray tick could label its write
                // `.chosen`, which re-baselines the high-water mark and clears
                // any hold. The hand-off cancels this task and then suspends at
                // `resumeNarration`, which is exactly the window the stray tick
                // lands in — and its write is audio-scaled, so it also flips the
                // stored locator's clock out from under the reader.
                guard !Task.isCancelled else { return }
                guard let self, let coordinator else { return }
                let progress = coordinator.bookProgress
                // Only when it actually moved: a paused book must not generate
                // a write every fifteen seconds forever.
                guard abs(progress - self.listeningLastWritten) > 0.0005 else { continue }
                self.listeningLastWritten = progress
                // A stand-in that cannot name a place on the server writes
                // nothing, and leaves steering unspent so a held start stays
                // held. Only the server write is skipped: the widget goes on
                // reading the clock.
                guard let place = self.listeningPlace(of: coordinator, book: book) else {
                    self.publishListeningSnapshot(book: book, coordinator: coordinator)
                    continue
                }
                self.history.passing(coordinator, book: book)
                // A scrub is the listener naming a place; the clock arriving
                // somewhere is not. The coordinator owns every seek entry point,
                // so it is the only thing that can tell them apart.
                let origin: PositionOrigin = coordinator.consumeSteering() ? .chosen : .derived
                let accepted = await writePosition(
                    place.locator,
                    timestamp: ProgressService.now(),
                    for: book.uuid,
                    origin: origin,
                )
                // And the anchor, which is the half the *other* engine can
                // act on. The locator above is a fraction of this engine's
                // clock and means nothing to the read-along; a file and an
                // offset mean the same thing to both. See `AudioAnchor`.
                //
                // Only when the position was accepted. A refused write must not
                // leave its anchor behind: the anchor is the *more* durable
                // half — the reader opens the book from it — so writing one for
                // a position the guard has just rejected replaces the last good
                // place with a track and an offset from a playback that started
                // at zero. That overwrite is what sent the reader to chapter
                // one on the phone after a drive.
                //
                // And asked again first. `writePosition` records locally and
                // then drains the queue, which is one POST per row at
                // URLSession's sixty-second default — seconds, by its own
                // comment — so a cancel arriving during the write must not
                // still land the anchor afterwards.
                guard !Task.isCancelled else { return }
                if accepted, let anchor = place.anchor {
                    try? await store?.setAudioAnchor(anchor, forBook: book.uuid)
                }
                // `enqueue` suspends, and can drain the network for seconds.
                // Without this a tick belonging to a book the reader has since
                // left resumes and republishes it over whatever replaced it.
                guard !Task.isCancelled, self.listeningBook?.uuid == book.uuid else { return }
                self.publishListeningSnapshot(book: book, coordinator: coordinator)
            }
        }
    }

    /// The book progress the listening writer last wrote, or -1 when it has
    /// written nothing since it was armed. On the model rather than in the
    /// writer's task so `writeListeningPositionNow` asks the same question the
    /// writer does — whether the book has moved since.
    private var listeningLastWritten: Double = -1

    /// Writes where the audiobook is, now, as the writer's next tick would.
    ///
    /// For `flushOpenReaders`, the exit path, which saved every reader model
    /// and nothing else: an audiobook has none, so ⌘Q while listening lost
    /// everything since the writer's last tick.
    ///
    /// On the writer's terms exactly. Only while it is armed: a hand-off
    /// cancels it before handing the book to the read-along, whose clock the
    /// position is then on, and a start that has not attached, or a stopped
    /// book, has nothing playing to write. Only when the book has moved since
    /// the writer last wrote: a paused book written again on every trip to
    /// the background would stamp an old place with a new time, and the
    /// server would take it over a later place read on another device. The
    /// same steering rule, the same guard, and the anchor only for a position
    /// the guard accepted.
    private func writeListeningPositionNow() async {
        guard listeningProgressTask != nil,
              let coordinator = listening, let book = listeningBook
        else { return }
        let progress = coordinator.bookProgress
        guard abs(progress - listeningLastWritten) > 0.0005 else { return }
        listeningLastWritten = progress
        guard let place = listeningPlace(of: coordinator, book: book) else {
            publishListeningSnapshot(book: book, coordinator: coordinator)
            return
        }
        history.passing(coordinator, book: book)
        let origin: PositionOrigin = coordinator.consumeSteering() ? .chosen : .derived
        let accepted = await writePosition(
            place.locator,
            timestamp: ProgressService.now(),
            for: book.uuid,
            origin: origin,
        )
        if accepted, let anchor = place.anchor {
            try? await store?.setAudioAnchor(anchor, forBook: book.uuid)
        }
    }

    /// The place to write to the server for the engine in the slot: its own
    /// locator and anchor, or for a stand-in the track and offset of the kept
    /// manifest the file's clock maps to. Nil for a stand-in that cannot say.
    func listeningPlace(
        of coordinator: AudiobookCoordinator, book: Book,
    ) -> (locator: ReadiumLocator, anchor: AudioAnchor?)? {
        guard let standIn = listeningStandIn else {
            return (Self.audioLocator(for: coordinator, book: book), coordinator.currentAnchor)
        }
        guard let kept = standIn.kept,
              let named = OfflineStandIn.place(
                atFileTime: coordinator.bookTime, kept: kept, fileLength: standIn.fileLength)
        else { return nil }
        let anchor = coordinator.currentAnchor == nil ? nil : AudioAnchor(
            audioHref: named.track.href, offset: named.offset,
            writtenAt: Date().timeIntervalSince1970)
        return (Self.locator(for: named, in: kept), anchor)
    }

    /// Takes the audiobook in the slot back to a place in its history: found as
    /// a start finds one, and playing on if it was.
    ///
    /// - Returns: false when the place is nowhere in this audio.
    func returnListening(to place: HistoryPlace) async -> Bool {
        guard let coordinator = listening, let book = listeningBook else { return false }
        let now = ProgressService.now()
        // A second later than the place beside it: the two are one place, and
        // the anchor is the exact half.
        let anchor = place.anchor(now: now / 1000 + 1)
        let stored = StoredPosition(locator: place.locator, timestamp: now)
        let timeline = listeningTimeline ?? readers[book.uuid]?.timeline
        var resolution = ListeningResume.resolve(
            anchor: anchor, stored: stored, timeline: timeline, manifest: coordinator.manifest)
        if let standIn = listeningStandIn {
            resolution = Self.standInResolution(
                standIn, anchor: anchor, stored: stored, timeline: timeline, playing: resolution)
        }
        let total = coordinator.totalDuration
        guard let time = resolution.bookTime, total.isFinite, total > 0,
              let progress = (time / total).asProgression
        else { return false }
        await coordinator.seek(toBookProgress: progress)
        guard listening === coordinator else { return false }
        // Not waited for: the write ends on the network.
        Task { await writeListeningPositionNow() }
        return true
    }

    /// An open book's model, for its history.
    func openReader(_ bookUUID: String) -> ReaderModel? { readers[bookUUID] }

    /// Whether a book's page is in front of the reader now.
    func isReading(_ bookUUID: String) -> Bool {
        isForeground && readers[bookUUID]?.isOnScreen == true
    }

    /// Whether a place in this book has yet to reach the server.
    func hasUnsentPlace(_ bookUUID: String) async -> Bool {
        ((try? await mutations?.pending()) ?? []).contains { $0.bookUUID == bookUUID && $0.kind == .position }
    }

    /// The server's locator for a place named in a manifest's terms, as a
    /// streamed session writes it.
    static func locator(
        for place: OfflineStandIn.Place, in manifest: AudiobookManifest,
    ) -> ReadiumLocator {
        ReadiumLocator(
            href: place.track.href,
            type: place.track.type ?? "audio/mpeg",
            title: manifest.title(of: place.track, at: place.trackIndex),
            locations: .init(
                fragments: ReadiumLocator.fragment(atSeconds: place.offset).map { [$0] },
                progression: place.progression, totalProgression: place.totalProgression),
        )
    }

    /// Keeps the widget honest while an audiobook plays.
    ///
    /// Only the reader ever wrote a snapshot, so a pure audiobook left the
    /// widget showing whatever was read last — and `isPlaying` came from the
    /// read-along player, which for an audiobook is always false. That is
    /// precisely the case the square cover exists for.
    /// - Parameter isPlaying: what the player just reported, when this is
    ///   driven by a rate change. Left nil on the periodic tick, where the
    ///   player's real state is the honest answer — a stall should stop the
    ///   widget claiming to play.
    ///
    /// Only for the engine in the listening slot. An account's exit empties
    /// the slot (`stopListening`), so an engine it took away — its rate
    /// observer, a tick waking late — publishes nothing over the arriving
    /// account's widget once its publisher has been resumed. Internal for
    /// `DepartedReaderTests`.
    func publishListeningSnapshot(
        book: Book, coordinator: AudiobookCoordinator, isPlaying: Bool? = nil,
    ) {
        guard listening === coordinator, listeningBook?.uuid == book.uuid else { return }
        let progress = coordinator.bookProgress
        let total = coordinator.totalDuration
        currentBookPublisher.publish(
            book: book,
            session: session,
            progress: progress,
            chapter: coordinator.chapterTitle,
            remaining: total.isFinite && total > 0 ? total * (1 - progress) : nil,
            // The player's real rate, not a hand-kept flag: a stall, a route
            // change or an interruption all stop playback without asking us.
            isPlaying: isPlaying ?? (coordinator.player.effectiveRate > 0),
            as: .listening(book.uuid),
        )
    }

    /// Where a stand-in resumes. The one clock it plays on is the file's, so
    /// what is stored is read in the kept manifest's terms, which name the
    /// tracks it names, and brought onto the file.
    ///
    /// `playing` is the ladder run over the stand-in's own single track, kept
    /// for when there is nothing better to go by.
    static func standInResolution(
        _ standIn: StandIn,
        anchor: AudioAnchor?,
        stored: StoredPosition?,
        timeline: SMILTimeline?,
        playing: ListeningResume.Resolution,
    ) -> ListeningResume.Resolution {
        if let kept = standIn.kept, OfflineStandIn.matches(kept, fileLength: standIn.fileLength) {
            let resolved = ListeningResume.resolve(
                anchor: anchor, stored: stored, timeline: timeline, manifest: kept)
            return .init(
                bookTime: resolved.bookTime.map { min(max($0, 0), standIn.fileLength) },
                reason: resolved.reason)
        }
        return playing
    }

    /// Where an audiobook should resume, and why.
    ///
    /// The ladder itself lives in `ListeningResume`, which is a pure function
    /// and testable against the manifests that break it. This is the part that
    /// has to reach the store and the open readers, and the part that has to
    /// leave a log line good enough to diagnose the next one of these without
    /// the phone in hand.
    /// - Parameter timeline: an overlay the caller already has, for a manifest
    ///   synthesised from one. Falls back to an open reader's, which a cold
    ///   launch straight into CarPlay does not have.
    private func resolveListeningStart(
        for book: Book,
        coordinator: AudiobookCoordinator,
        timeline: SMILTimeline?,
        manifestKind: ListeningResume.ManifestKind,
        standIn: StandIn? = nil,
    ) async -> ListeningResume.Resolution {
        let anchor = try? await store?.audioAnchor(forBook: book.uuid)
        // The whole position, not just its locator: the ladder compares the
        // anchor's age against when this was written, and a bare locator cannot
        // say when that was.
        let stored = book.position?.locator
        let overlay = timeline ?? readers[book.uuid]?.timeline
        var resolution = ListeningResume.resolve(
            anchor: anchor, stored: book.position, timeline: overlay,
            manifest: coordinator.manifest)
        if let standIn {
            resolution = Self.standInResolution(
                standIn, anchor: anchor, stored: book.position, timeline: overlay,
                playing: resolution)
        }

        // The fields that say *why*, rather than only that it failed. The old
        // line said "no audio anchor for this book yet" in the one case where
        // there certainly was one — it named a file this manifest has never
        // heard of — which is how a report about resuming at chapter one read
        // as a book that had simply never been played.
        var fields: [String: String] = [
            "book": book.title,
            "manifestKind": manifestKind.rawValue,
            "trackCount": String(coordinator.tracks.count),
            "firstTrack": coordinator.manifest.playableTracks.first?.href ?? "none",
            "storedScale": stored.map { $0.isAudioScaled ? "audio" : "text" } ?? "none",
            "storedHrefMatchesTrack": stored.map { locator in
                locator.isAudioScaled
                    ? String(coordinator.manifest.trackIndex(matching: locator.href) != nil)
                    : "n/a"
            } ?? "n/a",
            "timeline": overlay == nil ? "absent" : "present",
        ]
        switch resolution.reason {
        case .anchorNamesUnknownFile:
            if let anchor {
                fields["anchorHref"] = anchor.audioHref
                fields["anchorOffset"] = String(format: "%.1f", anchor.offset)
            }
            IssaLog.warning("audio anchor names no track in this manifest", fields)
        case .noAnchorStored:
            IssaLog.warning("no audio anchor stored for this book", fields)
        case .anchorOlderThanPosition:
            // Somebody read on past the narration in silence. The anchor is
            // still a real place in this track list, so it plays — and the
            // clock stays held, because it is not where they got to.
            if let anchor {
                fields["anchorHref"] = anchor.audioHref
                fields["anchorOffset"] = String(format: "%.1f", anchor.offset)
            }
            fields["positionWrittenAt"] = book.position.map { "\($0.writtenAt)" } ?? "none"
            IssaLog.warning("audio anchor is older than the stored position", fields)
        case .audioPositionFromAnotherManifest:
            // Not a failure: the car starts in roughly the right chapter
            // instead of at the title page. Logged all the same, because it is
            // also the state in which the audio clock stays held — so the next
            // report of "it played for an hour and saved nothing" has the line
            // that explains itself.
            fields["bookTime"] = String(format: "%.1f", resolution.bookTime ?? -1)
            IssaLog.warning("stored audio position scaled from another track list", fields)
        case .anchor, .audioPosition, .readingPositionViaOverlay, .noStoredPosition:
            break
        }
        return resolution
    }

    /// A locator for a position inside an audiobook.
    ///
    /// The href is the track, since that is the only resource an audiobook has,
    /// and `totalProgression` is what every other client reads to show percent
    /// complete — including Storyteller's own web player.
    static func audioLocator(for coordinator: AudiobookCoordinator, book: Book) -> ReadiumLocator {
        let tracks = coordinator.tracks
        let index = min(coordinator.trackIndex, max(tracks.count - 1, 0))
        let track = tracks.indices.contains(index) ? tracks[index] : nil
        let trackStart = coordinator.manifest.startTime(ofTrackAt: index)
        let seconds = coordinator.bookProgress * coordinator.totalDuration - trackStart
        let within = (track?.duration ?? 0) > 0 ? seconds / (track?.duration ?? 1) : 0
        // The chapter the listener is in, which on a manifest synthesised over
        // narration chunks is not the same as the track: `title(of:at:)` would
        // hand back "Track 87" for a place the reader knows as chapter twelve,
        // and this locator is what every other client — Storyteller's own web
        // player included — reads to say where the book was left.
        let chapter = coordinator.chapterTitle
        return ReadiumLocator(
            href: track?.href ?? "",
            type: track?.type ?? "audio/mpeg",
            title: track.map { chapter.isEmpty ? coordinator.manifest.title(of: $0, at: index) : chapter },
            locations: .init(
                fragments: ReadiumLocator.fragment(atSeconds: max(seconds, 0)).map { [$0] },
                progression: (within.asProgression ?? 0),
                totalProgression: coordinator.bookProgress,
            ),
        )
    }

    /// Downloads a book and waits for it, reporting progress as it goes.
    ///
    /// The reader used to run its own foreground transfer on URLSession.shared
    /// with a sixty-second ceiling — fine for a small ebook, hopeless for a
    /// readaloud of several hundred megabytes, and it reported the timeout as
    /// "couldn't reach your server". Going through the same manager as every
    /// other download means progress, cancellation, resume-after-interruption,
    /// the Wi-Fi-only preference and the free-space check all apply here too.
    public func downloadAndWait(
        _ book: Book, format: BookContentService.Format,
        onProgress: @escaping (Int64, Int64) -> Void,
    ) async throws -> URL {
        guard let session, let downloads else { throw StorytellerError.notAuthenticated }
        let content = BookContentService(client: session.client)
        let destination = content.localURL(for: book, format: format)
        // Through the model: the bytes of an edition inside its undo window are
        // still on disk, and returning them here would hand the reader a book
        // that is deleted from under them six seconds later. Falling through
        // takes the download path, which cancels that removal first.
        if isDownloaded(book, format: format) { return destination }

        let job = DownloadManager.Job(bookUUID: book.uuid, format: format)
        // `download` can refuse to start at all — the Wi-Fi-only guard, most
        // often — in which case `states[job]` is never populated and the loop
        // below would wait on a state that can never arrive. It used to: this
        // is what left the reader stuck on "Downloading…" forever, with the
        // real reason sitting unseen in `loadError`. The reason is the job's
        // own now (`downloadRefusals`).
        guard await download(book, format: format) else {
            throw StorytellerError.download(downloadRefusals[job] ?? "Couldn't start the download.")
        }
        // The removal `download` took back left the file where it was, and
        // no transfer was started to wait on.
        if isDownloaded(book, format: format) { return destination }

        // The last real byte counts seen, for a pause to keep showing.
        var lastReported: (written: Int64, total: Int64) = (0, 0)
        while !Task.isCancelled {
            switch downloads.state(for: job) {
            case .finished:
                return destination
            case let .failed(reason):
                throw StorytellerError.download(reason)
            case let .downloading(_, written, total):
                lastReported = (written, total)
                onProgress(written, total)
            case .paused:
                // Not a failure. Pausing from the Downloads screen used to
                // throw here, and the reader's .failed phase was a dead end —
                // resuming completed the file but never revived the screen.
                // Keep waiting; resuming picks straight back up. Reported in
                // the bytes the callback is defined in: a percentage pushed
                // through it rendered as "44 bytes of 100 bytes".
                onProgress(lastReported.written, lastReported.total)
            case .queued:
                break
            case .none:
                // `start` claims the job before its first await, so once
                // `download` has returned true there is only one way to no
                // state at all: the reader's Cancel, which clears it. This used
                // to wait on it forever, four times a second, and a Try Again
                // then ran a second open alongside the first.
                throw StorytellerError.download("Download cancelled.")
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        throw CancellationError()
    }

    /// Pending transfers, in a form the Downloads screen can list — and the
    /// downloads the Wi-Fi-only preference held back, as failed rows saying
    /// why, so the screen that lists transfers lists the one that was asked
    /// for and did not start. A refusal is newer than any state the manager
    /// still holds for the same job (a paused transfer resumed on cellular),
    /// so it is the row shown.
    public var downloadsPending: [(job: DownloadManager.Job, state: DownloadManager.State)] {
        // Never a series' hidden fetch: those are listed under their own
        // heading on the Downloads screen and nowhere else.
        let transfers = (downloads?.pending ?? []).filter {
            downloadRefusals[$0.job] == nil && !isSeriesHiddenJob($0.job)
        }
        let refused = downloadRefusals.map { (job: $0.key, state: DownloadManager.State.failed($0.value)) }
        return (transfers + refused).sorted {
            ($0.job.bookUUID, $0.job.format.rawValue) < ($1.job.bookUUID, $1.job.format.rawValue)
        }
    }

    /// Downloads the reader asked for that the Wi-Fi-only preference held
    /// back, and the sentence saying so, by job.
    ///
    /// For the book screen and the Downloads screen to show beside the
    /// edition that was asked for. A refusal starts nothing, so the transfer
    /// manager has no state for the job and the screen showing that edition
    /// has nothing of its own to say; this is the only record that the tap
    /// was heard.
    ///
    /// It used to be written to `loadError`, the library-load error. The book
    /// screen never reads that, the library shows it only over an empty
    /// library, and the Downloads screen hides its "No longer in your library"
    /// band and its orphan sweep while it is set — so on cellular "Save for
    /// offline" did nothing visible, and took two parts of the Downloads
    /// screen away until the next successful refresh.
    ///
    /// A job leaves when it starts, when it is cancelled or removed, and with
    /// the account (`leaveAccount`).
    public private(set) var downloadRefusals: [DownloadManager.Job: String] = [:]

    /// Stands in for `reachability.isExpensive` when set.
    ///
    /// A test seam, nil in production, and internal for that reason alone, as
    /// `useStore` is: whether the connection is metered is the network's to
    /// say, and nothing else can make a simulator's connection metered.
    @ObservationIgnored var meteredNetworkOverride: Bool? {
        didSet { meteringMayHaveChanged() }
    }

    /// Whether the connection is one the Wi-Fi-only preference holds downloads
    /// back on: cellular, or a Low Data Mode network. What it holds back there
    /// is `DownloadManager.holdsForWiFi`'s to say: everything but a small book
    /// the reader asked for.
    var isOnMeteredNetwork: Bool { meteredNetworkOverride ?? reachability.isExpensive }

    /// Takes `manager` as the download manager, as `connect` builds one.
    ///
    /// For `IssaSharedTests`, and internal for that reason alone, as
    /// `useStore` is: `connect` is the only other way to get one.
    func useDownloads(_ manager: DownloadManager) {
        downloads = manager
    }

    public var wifiOnlyDownloads: Bool {
        get { downloads?.wifiOnly ?? false }
        set {
            downloads?.wifiOnly = newValue
            // The reader lifting the rule is the wait every refusal names
            // ending.
            if !newValue {
                retryRefusedDownloads()
                resumeSeriesEbooks()
            }
        }
    }

    /// Starts the downloads the Wi-Fi rule held back, once it no longer
    /// holds them: the connection stopped being metered, or Wi-Fi only was
    /// turned off.
    ///
    /// A refusal says "Waiting for Wi-Fi to download this.", and nothing was
    /// waiting: joining Wi-Fi or lifting the rule started nothing, and the
    /// note went on saying it, on Wi-Fi, until the reader tapped again or
    /// relaunched. Each goes back through `resumeDownload` — the path the
    /// row's Resume takes — so the rule and the free-space check are asked
    /// again rather than assumed.
    private func retryRefusedDownloads() {
        let refused = Array(downloadRefusals.keys)
        guard !refused.isEmpty else { return }
        IssaLog.info("retrying held-back downloads", ["count": String(refused.count)])
        Task { [weak self] in
            for job in refused {
                // Only what is still refused: a cancel or a removal since
                // has taken the row away.
                guard let self, self.downloadRefusals[job] != nil else { continue }
                await self.resumeDownload(job)
            }
        }
    }

    /// Asked whenever the connection may have changed kind.
    private func meteringMayHaveChanged() {
        if !isOnMeteredNetwork {
            retryRefusedDownloads()
            resumeSeriesEbooks()
        }
    }

    /// Follows `reachability.isExpensive`, which `Reachability` changes on
    /// every path update, so a move from cellular to Wi-Fi — which is not a
    /// return from offline, and so fires no `onBecameOnline` — is heard.
    private func watchMetering() {
        withObservationTracking {
            _ = reachability.isExpensive
        } onChange: { [weak self] in
            // `onChange` runs before the value is set; the hop reads it after.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.meteringMayHaveChanged()
                self.watchMetering()
            }
        }
    }

    /// Restarts a paused or failed transfer, looking the book back up so the
    /// free-space check still has an expected size to work with.
    public func resumeDownload(_ job: DownloadManager.Job) async {
        guard let book = books.first(where: { $0.uuid == job.bookUUID }) else {
            cancelPendingRemoval(matching: job)
            downloadRefusals[job] = nil
            await downloads?.start(job)
            return
        }
        await download(book, format: job.format)
    }

    /// Starts a download, refusing early if it plainly will not fit.
    ///
    /// - Returns: whether a transfer was actually started. `false` means
    ///   `downloads.start` was never called at all — the Wi-Fi-only guard
    ///   refused first — so no `DownloadManager.State` will ever exist for this
    ///   job. A caller waiting on that state, like `downloadAndWait`, has to
    ///   know the difference between "not yet" and "never coming".
    @discardableResult
    public func download(_ book: Book, format: BookContentService.Format) async -> Bool {
        guard let downloads else { return false }
        let expected: Int64? = switch format {
        case .readaloud: book.readaloud?.fileSize.map(Int64.init)
        case .audiobook: book.audiobook?.fileSize.map(Int64.init)
        case .ebook: book.ebook?.fileSize.map(Int64.init)
        }
        // Which downloads Wi-Fi only holds back on a metered connection is
        // `DownloadManager.holdsForWiFi`'s to say, and nobody else's: the
        // refusal below and the transfer's own cellular flag both ask it, as
        // the reader's own (`readersOwn`). Two rules once disagreed: the
        // refusal let a small book through and the transfer, barred from
        // cellular, then waited for Wi-Fi at "Starting…".
        //
        // An unknown size is not a known-small one. The server omits fileSize
        // occasionally, and `expected ?? 0` treated that exactly like a file of
        // zero bytes — letting the one case the preference exists for (a
        // multi-hundred-MB readaloud with no reported size) straight through on
        // cellular. Unknown fails safe, and so does zero: assumed large until
        // proven otherwise.
        let job = DownloadManager.Job(bookUUID: book.uuid, format: format)
        // The reader wanting an ebook a series fetched on its own: the copy,
        // or the transfer still bringing it, becomes theirs with no transfer
        // of its own. Ahead of the Wi-Fi rule, which has nothing to hold back.
        // A refusal the Wi-Fi rule left for this ebook is answered too: its
        // row would otherwise go on saying "Waiting for Wi-Fi" over a file
        // that is here.
        if format == .ebook, adoptSeriesEbook(book) {
            downloadRefusals[job] = nil
            return true
        }
        if isOnMeteredNetwork, downloads.holdsForWiFi(expectedBytes: expected, readersOwn: true) {
            // On a Mac this fires *while on Wi-Fi* — a Low Data Mode network is
            // constrained, and constrained counts as expensive — so naming
            // Wi-Fi there describes the connection the reader already has.
            //
            // Against the job, not in `loadError`: see `downloadRefusals`.
            #if os(macOS)
            downloadRefusals[job] = "Waiting for an unmetered connection to download this."
            #else
            downloadRefusals[job] = "Waiting for Wi-Fi to download this."
            #endif
            return false
        }
        downloadRefusals[job] = nil
        // After the guard above, so a download the Wi-Fi rule refused does not
        // quietly take back a removal it is not going to replace — but before
        // the transfer starts, so the timer cannot fire between the two.
        let tookBack = cancelPendingRemoval(matching: job)
        // A removal taken back deleted nothing, so the edition is still here
        // and there is nothing to fetch. Opening a book inside its undo window
        // started a whole new transfer of the file on disk — hundreds of
        // megabytes for a read-along, and with too little room "Not enough
        // space" about a book that was on the device.
        if tookBack, isDownloaded(book, format: format) { return true }
        // A transfer an earlier build barred from cellular, for a book the rule
        // now lets through: on mobile data it waits for Wi-Fi however long the
        // reader looks at "Starting…", and `start` would only find it under
        // way and leave it. Made again, the new one may use cellular. Only one
        // that has received nothing, so restarting costs at most the
        // allowance. Nothing runs between the cancel and `start` claiming the
        // job again — both are on the main actor, with no await between — so
        // a reader waiting on the job never sees it gone.
        if isOnMeteredNetwork, downloads.isHeldOffCellular(job),
           !downloads.holdsForWiFi(expectedBytes: expected, readersOwn: true)
        {
            IssaLog.info("restarting a download held off cellular", ["format": format.rawValue])
            downloads.cancel(job)
        }
        // The audiobook's track list is kept with the file, so it can be played
        // with no server. Asked for beside the transfer, not before it: the
        // job is claimed first, so its row appears at once, a second tap finds
        // it active, and a slow or silent server costs only the track list.
        // For the account that asked: one that has left by the time the
        // answer arrives has no business writing it.
        if format == .audiobook, downloads.states[job]?.isActive != true, let session,
           let url = Self.normalizeServerURL(serverAddress)
        {
            let generation = catalogueGeneration
            Task { [weak self] in
                let service = AudiobookService(
                    client: session.client, baseURL: url, tokens: session.tokenProvider)
                guard let manifest = try? await service.manifest(for: book.uuid),
                      let self, self.catalogueGeneration == generation, self.session === session,
                      // Not for a download cancelled or removed in the meantime.
                      self.downloads?.states[job]?.isActive == true
                        || self.isDownloaded(book, format: .audiobook)
                else { return }
                try? BookContentService(client: session.client).saveManifest(manifest, for: book)
            }
        }
        await downloads.start(job, expectedBytes: expected, readersOwn: true)
        return true
    }

    /// Search, using the store's full-text index when there is one.
    public func search(_ query: String) async -> [Book] {
        guard let store, let hits = try? await store.search(query) else {
            return LibraryDerivation(books: books).search(query)
        }
        return hits
    }

    // MARK: - Per-user state

    /// Moves a book to a shelf the reader chose.
    ///
    /// Takes the book out of `autoFiledBookUUIDs` before anything suspends, so
    /// the rule in `advanceStatusIfUnset` never overrides a choice made by
    /// hand. That includes one still waiting to drain: it replaces the rule's
    /// own status in the queue, and the rule would otherwise go on asking as
    /// if the server had none. A filing of the rule's that had already set
    /// the book here but not yet queued its status gives way as well: this
    /// is the newer write, and `applyStatus` queues only the newest.
    public func setStatus(_ status: Status, for book: Book) async {
        autoFiledBookUUIDs.remove(book.uuid)
        await applyStatus(status, to: book)
    }

    /// Moves a book to a shelf, whoever chose it.
    ///
    /// The local copy is updated first so the shelf changes under the finger,
    /// and rolled back if the server refuses — a status that silently reverts on
    /// the next refresh is worse than one that never appeared to change.
    ///
    /// Counted in `localWrites` from before it first suspends until its row
    /// is in the queue, whoever chose it. Only the rule's filings used to be
    /// counted, so a refresh landing while the reader's own choice was being
    /// saved found no row and nothing in flight, and put the server's status
    /// back over the choice — on 3.x an empty one, for the next page turned
    /// to file over.
    ///
    /// Queued only while it is still the newest write for the book. The rule
    /// can set a book and suspend here, and the reader choose a status in
    /// that gap; the choice queued first and the rule's status then replaced
    /// it, since the queue keeps the newest row per book and that was the
    /// rule's. A superseded write queues nothing, and saves the book again:
    /// its own save, made before it suspended, can reach the store after the
    /// newer write's.
    ///
    /// And only while the catalogue is still the account's that set it. The
    /// rule runs at the end of a position write, which can outlive its
    /// account on a slow request; resuming into the next account's library,
    /// it queued a status for that account's copy of the same book.
    private func applyStatus(_ status: Status, to book: Book) async {
        guard session != nil, let index = books.firstIndex(where: { $0.uuid == book.uuid }) else { return }
        let generation = catalogueGeneration
        let mark = localWrites.begin(.status, book.uuid)
        // Not after a switch: the records were cleared with the account, and
        // this write's count is not the arriving account's to take down.
        defer {
            if catalogueGeneration == generation { localWrites.end(.status, book.uuid) }
        }
        books[index].status = status
        rebuildDerived()
        await persist(books[index], generation: generation)
        await beforeQueueingStatus?(book.uuid)
        guard catalogueGeneration == generation else { return }
        guard localWrites.isNewest(mark, .status, book.uuid) else {
            if let current = books.first(where: { $0.uuid == book.uuid }) {
                await persist(current, generation: generation)
            }
            return
        }
        // Queued, not sent directly: a shelf change made offline must survive,
        // and rolling it back under the reader's finger was the old behaviour.
        // Nothing suspends between the check above and the INSERT being
        // submitted, so a newer write, which has yet to begin, queues after it.
        await enqueue(.status, bookUUID: book.uuid,
                      payload: MutationDrain.StatusPayload(status: status.uuid))
        shelves.forgetSmartShelves(holding: book.uuid)
    }

    /// Runs between a status's local save and the queueing of its row, when
    /// set.
    ///
    /// A test seam, nil in production, and internal for that reason alone,
    /// as `useStore` is. That gap is where a refresh, a status chosen by hand
    /// and an account switch each met a status write half done, and nothing
    /// outside the model can otherwise stop a write inside it: the only
    /// suspension there is the store's upsert, and holding the database to
    /// stall it stalls the queue's INSERT and the switch's DELETE as well, so
    /// the order under test would be left to chance.
    @ObservationIgnored var beforeQueueingStatus: (@MainActor (String) async -> Void)?

    /// Gives a book its stars, or takes them away. Only the stars: what else the
    /// reader has said about it stays.
    public func setRating(_ value: Double?, for book: Book) async {
        await setPersonalRating((ratings[book.uuid] ?? .init()).settingStars(value), for: book)
    }

    /// Saves what a reader thinks of a book: stars, category scores, review.
    ///
    /// Counted in `localWrites` the way `applyStatus` counts a status, so a
    /// refresh keeps a rating set while its request was in flight, and queued
    /// only while the catalogue is still the account's that rated it.
    ///
    /// And queued only while it is still the newest rating for the book, as
    /// a status is. Two ratings in quick succession — four stars, then five —
    /// each save and then queue, suspending between, and the queue keeps the
    /// newest row per book, which is whichever was queued last. Had the four
    /// resumed after the five, it queued after it: the server ended at four
    /// while the screen said five, and the next refresh after the drain put
    /// four back. A superseded rating queues nothing and saves the newer one
    /// again, since its own save may have reached the store after it.
    ///
    /// Only what changed is sent, so a superseded one still has something to
    /// say: a review saved and then a star tapped are changes to two parts.
    /// Each adds its parts to `ratingChanges`, and the one that queues takes
    /// them all, with the values there are now.
    public func setPersonalRating(_ new: PersonalRating, for book: Book) async {
        guard session != nil else { return }
        let changed = new.changes(from: ratings[book.uuid] ?? .init())
        guard !changed.isEmpty else { return }
        ratingChanges[book.uuid, default: []].formUnion(changed)
        let generation = catalogueGeneration
        let mark = localWrites.begin(.rating, book.uuid)
        defer {
            if catalogueGeneration == generation { localWrites.end(.rating, book.uuid) }
        }
        let value = new.isEmpty ? nil : new
        ratings[book.uuid] = value
        // Persisted the way `setStatus` persists a shelf change. Without this
        // the map lived only in memory and was repopulated solely from
        // `myRatings()`, so a rating set offline vanished on the next cold
        // launch — the queued write still reached the server eventually, but
        // the reader had every reason to think it was lost and enter it again.
        try? await store?.setRating(value, forBook: book.uuid)
        await beforeQueueingRating?(book.uuid)
        guard catalogueGeneration == generation else { return }
        guard localWrites.isNewest(mark, .rating, book.uuid) else {
            try? await store?.setRating(ratings[book.uuid], forBook: book.uuid)
            return
        }
        // Nothing suspends between the check above and the INSERT being
        // submitted, so a newer rating, which has yet to begin, queues after.
        let fields = ratingChanges.removeValue(forKey: book.uuid) ?? changed
        await enqueue(.rating, bookUUID: book.uuid,
                      payload: MutationDrain.RatingPayload(new, changing: fields))
        shelves.forgetSmartShelves(holding: book.uuid)
    }

    /// Runs between a rating's local save and the queueing of its row, when
    /// set. A test seam, nil in production, for the reason
    /// `beforeQueueingStatus` is one.
    @ObservationIgnored var beforeQueueingRating: (@MainActor (String) async -> Void)?

    /// Records a position the app has just written, without asking the server.
    ///
    /// The Continue card, the library row and the book screen all read
    /// `book.progress`, which comes from `position` — and that was only ever
    /// updated by fetching the book again, from `BookDetailView`'s `.task`. So
    /// a whole reading session could pass with the card still showing where the
    /// reader started.
    ///
    /// Fetching on close would not have fixed it: the write is queued, so the
    /// server can legitimately still be a session behind, and the card would
    /// visibly walk backwards. The app wrote this locator; it does not need to
    /// be told what it is.
    ///
    /// Persisted as well as held, which it was not. The `book` row's `progress`
    /// and `positionTimestamp` used to wait for the next `replaceCatalogue`, so
    /// a chapter read offline and then killed came back at the old percentage —
    /// and worse, `refreshLibrary` fetches from the server *before* draining the
    /// queue, so the stale row won the merge. With the timestamp on disk,
    /// `reconciled(with:)` defends it.
    public func recordPosition(
        _ locator: ReadiumLocator, timestamp: Double, for bookUUID: String, unchecked: Bool = false,
    ) async {
        guard let index = books.firstIndex(where: { $0.uuid == bookUUID }) else { return }
        let generation = catalogueGeneration
        let shelvedOn = LibraryArrangement.stage(of: books[index])
        books[index].adopt(position: locator, timestamp: timestamp, unchecked: unchecked)
        // A book with no status is shelved by its position, so this write can
        // move it from To read to Reading, or on to Finished — and the shelf
        // counts and the Reading tab's rails are built from the shelf. Only
        // the cheap rebuild ran, so the grid moved the book and the chips and
        // the rails did not: To read went on counting it, Up next went on
        // listing it beside the Continue card it had become. The whole
        // rebuild on the write that changes the shelf, which for a given book
        // is the first and the one at 98%, and the cheap one otherwise.
        if LibraryArrangement.stage(of: books[index]) != shelvedOn {
            rebuildDerived()
        } else {
            rebuildAfterPositionChange()
        }
        await persist(books[index], generation: generation)
    }

    /// Saves a book this account has just changed, unless the catalogue has
    /// stopped being this account's.
    ///
    /// The check is the whole point, and it sits immediately before the upsert
    /// is submitted with nothing that suspends between them. An account switch
    /// bumps `catalogueGeneration` before it first suspends and submits the
    /// store's DELETE only after that, so an upsert submitted while the
    /// generation still held is ahead of the DELETE and goes with it, and one
    /// that would come later is never submitted. Without that, a write that
    /// outlived its account put the departed account's book back into the
    /// store for the arriving account's next launch to read.
    private func persist(_ book: Book, generation: Int) async {
        guard catalogueGeneration == generation else { return }
        try? await store?.upsert(book)
    }

    /// One high-water mark per book, for the life of the session.
    /// Internal, not private, for `PositionWritingTests` — which used to build
    /// its own `PositionGuard` and assert on that, proving nothing about the
    /// re-seed it was named for. Nothing outside the tests writes this.
    var positionGuards: [String: PositionGuard] = [:]

    /// The key a position guard is filed under: the book, and which clock the
    /// position is on.
    ///
    /// Two clocks share `totalProgression` in this app — a fraction of the text
    /// from the reader, a fraction of the audio from the audiobook — so one
    /// guard per book compared the two against each other as though they were
    /// the same quantity. Named rather than spelled out at each site, because a
    /// test that builds the key by hand and a production path that changes it
    /// is exactly how `reseedGuards` would come to match nothing while still
    /// looking correct.
    static func positionGuardKey(_ bookUUID: String, isAudioScaled: Bool) -> String {
        "\(bookUUID)#\(isAudioScaled ? "audio" : "text")"
    }

    /// A guard for one of a book's two clocks, seeded from what the book itself
    /// says about that clock.
    ///
    /// Three sites spelled this out — `reseedGuards`, `admitPosition` and
    /// `prepareListeningGuard` — which is two delicate rules with three chances
    /// to drift apart.
    ///
    /// The first rule is the seed: only a stored position *on this clock* says
    /// anything about this clock, because a fraction of the text and a fraction
    /// of the audio are fractions of different timelines. Seeding the audio
    /// guard from the reader's number is how a listening position came to be
    /// measured against a reading one.
    ///
    /// The second is the duration, which looks optional and is not: the guard's
    /// absolute five-minute bound exists only for a book whose narration length
    /// it knows, and a site that omitted it left a forty-hour audiobook two
    /// hours of undetected slack under the five-per-cent rule instead.
    /// - Parameter highWater: a mark the caller already holds — a server
    ///   position it is re-seeding to, or the mark a held clock kept. Absent,
    ///   the book's own position on this clock is the seed.
    static func seededGuard(
        for book: Book?,
        isAudioScaled: Bool,
        highWater: Double? = nil,
        awaitingChoice: Bool = false,
    ) -> PositionGuard {
        let narration = book.map(LibraryArrangement.duration(of:)) ?? 0
        let seed = (book?.position?.locator).flatMap {
            $0.isAudioScaled == isAudioScaled ? $0.totalProgression : nil
        } ?? 0
        return PositionGuard(
            highWater: highWater ?? seed,
            duration: narration > 0 ? narration : nil,
            awaitingChoice: awaitingChoice)
    }

    /// Puts one candidate position to this book's guard for that clock, seeding
    /// the guard first if it has never been used.
    ///
    /// Split out of `writePosition` so a test can ask the question without a
    /// mutation queue, a store or a network behind it — the guard is the part
    /// that decides whether a reader keeps their place, and it was reachable
    /// only through a method that suspends four times before answering.
    func admitPosition(
        _ locator: ReadiumLocator, origin: PositionOrigin, for bookUUID: String,
    ) -> PositionGuard.Decision {
        let book = books.first { $0.uuid == bookUUID }
        // Keyed by book *and* by clock. `PositionGuard` is a high-water mark on
        // `totalProgression`, and this app writes that field on two different
        // scales -- a fraction of the text from the reader, a fraction of the
        // audio from the audiobook. Sharing one guard between them meant a
        // reading position and a listening position were compared against each
        // other as if they were the same quantity, so one could refuse the
        // other for going "backwards" when neither had moved at all. See
        // AudioAnchor.
        let guardKey = Self.positionGuardKey(bookUUID, isAudioScaled: locator.isAudioScaled)
        // Seeded only from a stored position on this same clock, for the same
        // reason: the book's own progress is whichever scale wrote last. See
        // `seededGuard`.
        var state = positionGuards[guardKey]
            ?? Self.seededGuard(for: book, isAudioScaled: locator.isAudioScaled)
        // Read before `decide`, which is what clears it: the hold letting go is
        // a state the hand-off waits on, and only the transition is news.
        let wasHeld = state.awaitingChoice
        let decision = state.decide(locator.locations?.totalProgression, origin: origin)
        positionGuards[guardKey] = state
        // A steer names a place in the *book*, and the book has one of those
        // however many clocks are measuring it. The other clock cannot be told
        // where that place is — there is no arithmetic between the two, which
        // is why they are keyed apart — but it can be told that whatever it was
        // holding is no longer true. Without this, hours the listener steered
        // in the car were measured against the page they left off at before the
        // drive, every write after the drive was refused, and the anchor went
        // with them. See `PositionGuard.forgettingItsMark`.
        //
        // Gated on the decision, not on the origin alone: a `.chosen` write
        // carrying a non-finite progression falls to `.refuse` and is not a
        // place named at all, so it must invalidate nothing.
        if origin == .chosen, decision.isAllowed {
            let other = Self.positionGuardKey(bookUUID, isAudioScaled: !locator.isAudioScaled)
            // Only a guard that already exists. Creating one here would invent a
            // rule about a clock this app has never written a position on, and
            // the seeding rules deliberately say nothing about such a clock.
            if let sibling = positionGuards[other] {
                positionGuards[other] = sibling.forgettingItsMark()
            }
        }
        // The hold letting go is a trigger of its own; see `.listenerSteered`.
        // The same steer that clears the sibling mark above is also the only
        // thing that releases a held audio clock, and by the time it happens
        // every other trigger has fired and gone — the reader is already
        // visible and the app already foreground.
        if wasHeld, !state.awaitingChoice, listeningBook?.uuid == bookUUID {
            considerListeningHandoff(trigger: .listenerSteered)
        }
        return decision
    }

    /// Arms — or releases — the audio clock's guard as an audiobook starts.
    ///
    /// The half of the 2026-09-09 loss that the ladder alone does not fix.
    /// When nothing could be resolved, playback begins at zero, and fifteen
    /// seconds later the periodic writer offers 0.0001 on the audio clock. That
    /// clock has no mark of its own — the stored position was the reader's, on
    /// the text clock — so the write reads as ordinary forward progress, and
    /// `recordPosition` then replaces a part-read novel's place with the front
    /// of the book. Holding the clock until the listener names somewhere is the
    /// only honest answer: the app genuinely does not know where they were.
    /// - Parameter trusted: whether `ListeningResume` found a place the app may
    ///   also *write down* — which is a stricter question than whether it found
    ///   a place to start. A fraction scaled across two cuts of one narration
    ///   starts the car in roughly the right chapter and is still a guess, so
    ///   it plays and the clock stays held. See `ListeningResume.isTrusted`.
    func prepareListeningGuard(for book: Book, trusted: Bool) {
        let key = Self.positionGuardKey(book.uuid, isAudioScaled: true)
        let stored = book.position?.locator
        // The same seed rule as `admitPosition`, through the same helper: only a
        // stored position on this clock says anything about this clock.
        let mark = positionGuards[key]?.highWater
            ?? Self.seededGuard(for: book, isAudioScaled: true).highWater

        if trusted {
            startedWithNoPlace = nil
            // Released at the mark it already held, never lowered to wherever
            // this resume landed. A stale anchor can resolve to somewhere
            // earlier than a good same-clock position — that is exactly what a
            // high-water mark is for — and re-baselining here would hand the
            // regression back through the front door.
            if positionGuards[key]?.awaitingChoice == true {
                positionGuards[key] = Self.seededGuard(
                    for: book, isAudioScaled: true, highWater: mark)
            }
            return
        }
        // A book with no stored position anywhere has nothing to lose, and
        // holding its clock would mean a pure audiobook opened for the first
        // time recorded no position at all until the listener scrubbed.
        // Unless the server turns out to hold one (`heedServersPlaces`).
        startedWithNoPlace = book.position == nil ? book.uuid : nil
        guard book.position != nil else { return }
        positionGuards[key] = Self.seededGuard(
            for: book, isAudioScaled: true, highWater: mark, awaitingChoice: true)
        // "not exact" rather than "unresolved": since the ladder grew rungs
        // that answer approximately, this also covers a start that found
        // somewhere to play and cannot vouch for it.
        IssaLog.warning("listening resume not exact, derived writes held until the listener steers", [
            "book": book.uuid,
            "storedScale": (stored?.isAudioScaled ?? false) ? "audio" : "text",
            "held": String(format: "%.4f", mark),
        ])
    }

    /// The book whose listening began at the front because no place was known
    /// for it, here or anywhere.
    @ObservationIgnored private var startedWithNoPlace: String?

    /// Why each clock's last refused write was refused, so that a refusal is a
    /// line in the log rather than a state the log keeps repeating.
    ///
    /// Keyed by guard key — the book and the clock — and holding the reason, so
    /// a clock that goes from held to below-the-mark still says so.
    private var refusalsLogged: [String: String] = [:]

    /// Logs a refusal when it starts, and notes when the clock starts taking
    /// writes again.
    ///
    /// The audiobook's writer ticks every fifteen seconds, and a held clock
    /// refuses every one of those until the listener steers — so an hour's
    /// drive wrote two hundred and forty identical warnings. That is enough to
    /// push the six-hour window out of a rotating 512 KB file on its own, and
    /// it buries the one line that explains the state under two hundred and
    /// thirty-nine copies of itself. `writePosition` already reasons this way
    /// about `position moved`, which logs only a substantial move.
    ///
    /// The clearing edge earns its line too: "this clock started accepting
    /// writes again" is the moment a report of "it played for an hour and saved
    /// nothing" stops being true, and without it the log ends on a refusal
    /// whatever happened next.
    /// - Parameter reason: nil when the write was allowed.
    private func noteRefusal(
        _ reason: String?, on guardKey: String, fields: @autoclosure () -> [String: String],
    ) {
        guard let reason else {
            if refusalsLogged.removeValue(forKey: guardKey) != nil {
                IssaLog.info("position writes accepted again", ["guard": guardKey])
            }
            return
        }
        guard refusalsLogged.updateValue(reason, forKey: guardKey) != reason else { return }
        IssaLog.warning("position write refused", fields())
    }

    /// Told each position this device has had accepted, by book and by the
    /// timestamp the server will keep it under. The iPhone's side of the
    /// Apple Watch link takes it (`WatchCompanion`): a position names no
    /// device, so the Watch says a place came from this iPhone only where
    /// its timestamp is one the iPhone published. Nil everywhere else.
    @ObservationIgnored var positionWriteObserver: ((_ bookUUID: String, _ timestamp: Double) -> Void)?

    /// The single place a reading position is written.
    ///
    /// Both writers pass through here — the reader's own saves and the
    /// audiobook's fifteen-second loop — because the loop is exactly as capable
    /// of persisting a wrong position as the reader is, and guarding only
    /// `saveProgress` would leave half the app unprotected.
    ///
    /// A refused write is dropped, not deferred. Dropping a legitimate one costs
    /// a position that stops syncing until the reader touches anything; keeping
    /// a wrong one costs their place in the book on every device, and nothing
    /// gets it back. The refusal is self-clearing: it can only ever apply to a
    /// `.derived` write, and the reader's next deliberate move re-baselines the
    /// mark unconditionally.
    ///
    /// A write can outlive its account: a POST that takes its time holds it
    /// in the queue's drain while a sign-in hands the device to someone else,
    /// who is given the same book uuids. So it stops, reporting `false`,
    /// wherever it resumes to find the catalogue has changed hands. Carrying
    /// on queued the departed account's position for the arriving account's
    /// drain, filed the arriving account's copy of the book by the departed
    /// account's place in it, and — through `true` — had the caller publish a
    /// widget snapshot and an audio anchor into the arriving account's
    /// device state.
    @discardableResult
    public func writePosition(
        _ locator: ReadiumLocator,
        timestamp: Double,
        for bookUUID: String,
        origin: PositionOrigin,
    ) async -> Bool {
        // No queue means no account: the flush a closing reader sends after a
        // sign-out lands here, and there is nothing to take it.
        guard mutations != nil else {
            IssaLog.warning("write dropped: no queue", ["book": bookUUID, "kind": "position"])
            return false
        }
        // Whose write this is, taken before anything can suspend.
        let generation = catalogueGeneration
        let guardKey = Self.positionGuardKey(bookUUID, isAudioScaled: locator.isAudioScaled)
        switch admitPosition(locator, origin: origin, for: bookUUID) {
        case .allow:
            noteRefusal(nil, on: guardKey, fields: [:])
        case let .refuse(held, candidate):
            noteRefusal("belowHighWater", on: guardKey, fields: [
                "book": bookUUID,
                "held": String(format: "%.4f", held),
                "candidate": String(format: "%.4f", candidate),
                "origin": origin.rawValue,
                "reason": "belowHighWater",
            ])
            return false
        case let .awaitChoice(candidate):
            // A held clock, not a regression: the app could not work out where
            // this listener was, so nothing a clock arrives at may be persisted
            // until they say. `held` is what the mark would have been, which is
            // the number worth having in the log.
            noteRefusal("awaitingChoice", on: guardKey, fields: [
                "book": bookUUID,
                "held": String(format: "%.4f", positionGuards[guardKey]?.highWater ?? 0),
                "candidate": candidate.map { String(format: "%.4f", $0) } ?? "none",
                "origin": origin.rawValue,
                "reason": "awaitingChoice",
            ])
            return false
        }

        // Only a substantial move earns a line. `onFragmentChange` fires once a
        // sentence, and the debounce still lets a write through every few
        // seconds, so logging each one would push the six-hour window out of a
        // rotating 512 KB file within an afternoon.
        let previous = books.first { $0.uuid == bookUUID }?.progress
        if let candidate = locator.locations?.totalProgression,
           let previous, abs(candidate - previous) > 0.02 {
            IssaLog.info("position moved", [
                "book": bookUUID,
                "from": String(format: "%.4f", previous),
                "to": String(format: "%.4f", candidate),
                "origin": origin.rawValue,
            ])
        }
        // Locally first, then the queue. `enqueue` ends in `drainPendingWrites()`
        // — one POST per queued item at URLSession's 60-second default — so with
        // this pair the other way round, a page turned offline wrote the queue
        // row, blocked on the drain, and was suspended by iOS before
        // `recordPosition` ever ran. The in-memory catalogue and the store were
        // never updated, which is exactly the failure this method's own doc
        // comment says the code was changed to prevent: "a chapter read offline
        // and then killed came back at the old percentage."
        let unchecked = placeIsUnchecked(bookUUID)
        await recordPosition(locator, timestamp: timestamp, for: bookUUID, unchecked: unchecked)
        guard catalogueGeneration == generation else { return false }
        positionWriteObserver?(bookUUID, timestamp)
        if unchecked { return await checkKeptPlace(bookUUID) }
        return await sendPosition(locator, timestamp: timestamp, for: bookUUID)
    }

    /// Queues a place for the server, and files the book as the server would
    /// have.
    private func sendPosition(
        _ locator: ReadiumLocator, timestamp: Double, for bookUUID: String,
    ) async -> Bool {
        let generation = catalogueGeneration
        await enqueue(
            .position, bookUUID: bookUUID,
            payload: MutationDrain.PositionPayload(
                locator: locator, timestamp: timestamp, format: edition(of: locator, in: bookUUID)),
            supersedes: timestamp,
        )
        guard catalogueGeneration == generation else { return false }
        await advanceStatusIfUnset(after: locator, for: bookUUID)
        guard catalogueGeneration == generation else { return false }
        return true
    }

    /// Which of a book's files a place is in, for a server that has to be told.
    ///
    /// What is open says so itself. With nothing open, a place kept here and sent
    /// later goes by what it names: a sentence is a read-along's where the book
    /// has one, which is how the server reads the older kind of position too.
    func edition(of locator: ReadiumLocator, in bookUUID: String) -> BookFormat? {
        let formats = bookByUUID[bookUUID]?.servableFormats ?? []
        if locator.isAudioScaled {
            if listeningBook?.uuid == bookUUID {
                return listeningFormat == .readaloud ? .readaloud : .audiobook
            }
            return formats.contains(.audiobook) ? .audiobook : formats.contains(.readaloud) ? .readaloud : nil
        }
        if let opened = readers[bookUUID]?.openedEdition { return opened }
        if locator.sentenceID != nil, formats.contains(.readaloud) { return .readaloud }
        return formats.contains(.ebook) ? .ebook : formats.contains(.readaloud) ? .readaloud : nil
    }

    /// The edition to ask for a book's place in: the one open, or the one it
    /// would open in.
    func edition(toAskAbout bookUUID: String) -> BookFormat? {
        if let opened = readers[bookUUID]?.openedEdition { return opened }
        let formats = bookByUUID[bookUUID]?.servableFormats ?? []
        return [BookFormat.readaloud, .ebook, .audiobook].first(where: formats.contains)
    }

    // MARK: - A place the server was never asked about

    /// Whether this book's place on the server is unknown here: nothing is
    /// held for it, or only a place written before the server could be asked.
    ///
    /// "Nothing held" reads the same whether the reader has never opened the
    /// book or read half of it on another device since the last refresh, and
    /// only the server can say which. A book opened with no signal used to
    /// have its front page saved as the newest place, and that replaced the
    /// real one on every device once the queue drained (IR-11).
    func placeIsUnchecked(_ bookUUID: String) -> Bool {
        guard session != nil, let book = books.first(where: { $0.uuid == bookUUID }) else { return false }
        guard let position = book.position else { return true }
        return position.unchecked == true
    }

    /// Asks about the place just written without knowing the server's.
    ///
    /// - Returns: whether that place still stands.
    private func checkKeptPlace(_ bookUUID: String) async -> Bool {
        let generation = catalogueGeneration
        let kept = books.first { $0.uuid == bookUUID }?.position?.timestamp
        _ = await askAboutPlace(bookUUID)
        return catalogueGeneration == generation
            && books.first { $0.uuid == bookUUID }?.position?.timestamp == kept
    }

    /// Asks again about every place kept here unsent, until one gets no answer.
    private func checkKeptPlaces() async {
        for book in books where book.position?.unchecked == true {
            guard await askAboutPlace(book.uuid) else { return }
        }
    }

    /// What the server said of one book's place, carried out of a bounded wait.
    private final class PlaceAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: StoredPosition??
        /// Nil for no answer; an answer of nil is a server that holds nothing.
        var value: StoredPosition?? { lock.withLock { answer } }
        func set(_ position: StoredPosition?) { lock.withLock { answer = .some(position) } }
    }

    /// Asks the server what place it holds for a book, and settles it with the
    /// one here. With no answer the place stays on the device, unsent, and is
    /// asked about again: at the next write, when the network comes back, and
    /// by every refresh.
    ///
    /// - Returns: whether the server answered.
    private func askAboutPlace(_ bookUUID: String) async -> Bool {
        guard let session else { return false }
        // As for a drain: nobody knows whose places this token would read.
        guard identityIsKnown(for: session) else {
            retryIdentityIfFailed()
            return false
        }
        let generation = catalogueGeneration
        let answer = PlaceAnswer()
        let client = session.client
        let edition = edition(toAskAbout: bookUUID)
        await BoundedWait.run(for: latestPlaceWait) {
            do {
                answer.set(try await ProgressService(client: client).current(for: bookUUID, format: edition))
            } catch {
                // No answer, which is what is said of it below.
            }
        }
        guard catalogueGeneration == generation else { return false }
        guard let theirs = answer.value else {
            IssaLog.info("place kept on this device: the server has not said what it holds", [
                "book": bookUUID,
            ])
            return false
        }
        history.serverPlaced(bookUUID, theirs: theirs)
        if let settled = takeInPlace(theirs, for: bookUUID) {
            await finishSettling(settled, generation: generation)
        }
        return true
    }

    /// Takes in what the server says it holds for a book, nil for nothing,
    /// where that was unknown here.
    ///
    /// Synchronous: the catalogue, and whatever is open, know of it before
    /// anything else can be written.
    ///
    /// - Returns: the book before and after, or nil when nothing changed.
    private func takeInPlace(
        _ theirs: StoredPosition?, for bookUUID: String,
    ) -> (before: Book, after: Book)? {
        guard placeIsUnchecked(bookUUID), let index = books.firstIndex(where: { $0.uuid == bookUUID })
        else { return nil }
        let before = books[index]
        let after = before.settling(theirs)
        guard after != before else { return nil }
        books[index] = after
        heedServersPlaces(before: [before], after: [after])
        rebuildDerived()
        return (before, after)
    }

    /// Saves a book whose place has been settled, and sends the place if it is
    /// this device's.
    private func finishSettling(_ settled: (before: Book, after: Book), generation: Int) async {
        // As it is now: the reader may have read on since.
        if let book = books.first(where: { $0.uuid == settled.after.uuid }) {
            await persist(book, generation: generation)
        }
        guard catalogueGeneration == generation else { return }
        await sendSettledPlaces(before: [settled.before], after: [settled.after])
    }

    /// Where the server's place has taken over from none here, or from one
    /// written without knowing it, whatever is open is somewhere else in the
    /// book. The page asks its reader, holding its saves until they answer;
    /// the audiobook writes nothing more until its listener chooses a place.
    ///
    /// Synchronous, and called with the catalogue's change: a page turned in
    /// between would be saved over the place its reader has not been told of.
    private func heedServersPlaces(before: [Book], after: [Book]) {
        let now = Dictionary(after.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        for old in before where old.position == nil || old.position?.unchecked == true {
            guard let book = now[old.uuid], let place = book.position,
                  place.timestamp != old.position?.timestamp
            else { continue }
            if old.position != nil {
                IssaLog.info("the server's place taken over one written without it", [
                    "book": old.uuid,
                    "here": old.progress.map { String(format: "%.4f", $0) } ?? "none",
                    "server": place.locator.totalProgression.map { String(format: "%.4f", $0) } ?? "none",
                ])
                // The marks were set by the place that gave way, and so was
                // the audio anchor: newer than the server's place, it would
                // start the next listen from where this one was.
                for isAudioScaled in [false, true] {
                    positionGuards[Self.positionGuardKey(old.uuid, isAudioScaled: isAudioScaled)] = nil
                }
                if let store { Task { try? await store.deleteAudioAnchor(forBook: old.uuid) } }
            }
            readers[old.uuid]?.checkLatestPlace(owing: place)
            if listeningBook?.uuid == old.uuid, old.position != nil || startedWithNoPlace == old.uuid {
                prepareListeningGuard(for: book, trusted: false)
            }
        }
    }

    /// Sends the places kept on this device that an answer from the server has
    /// let stand.
    private func sendSettledPlaces(before: [Book], after: [Book]) async {
        let generation = catalogueGeneration
        let now = Dictionary(after.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        for old in before {
            guard let kept = old.position, kept.unchecked == true,
                  let place = now[old.uuid]?.position,
                  place.unchecked != true, place.timestamp == kept.timestamp,
                  // Read on since, and that place has gone ahead of this one.
                  books.first(where: { $0.uuid == old.uuid })?.position?.timestamp == kept.timestamp
            else { continue }
            _ = await sendPosition(place.locator, timestamp: place.timestamp, for: old.uuid)
            guard catalogueGeneration == generation else { return }
        }
    }

    /// Files a book the way the server would have, where the server will not.
    ///
    /// 2.x moved a book to Reading, or to Read at 98%, whenever a position was
    /// written for it, and the shelves on every device were built on that. 3.x
    /// still means to but cannot for a book with no status at all (see
    /// `StatusAdvance`), so a book read here stayed unfiled on the server and
    /// on every other client. Writing the status the server meant to restores
    /// the rule. `applyStatus` is the path a reader's own choice takes too, so
    /// the change shows at once, is persisted, and is queued behind the
    /// position it follows — which is the order the server applied them in.
    ///
    /// Here rather than in the reader, because every position passes through
    /// `writePosition`: the reader's page turns and read-along, and the
    /// audiobook's fifteen-second writer, which is also what a car drives.
    /// The server's rule applied to all of them. A refused write never gets
    /// this far, as it never reached the server either.
    ///
    /// Until the server holds it, not just once. A book the rule filed is in
    /// `autoFiledBookUUIDs`, and while its status is still unsent the rule is
    /// asked again as if the book had none, because on the server it has none
    /// (see `autoFiledBookUUIDs`). Once that status has drained the book is
    /// left to the server, which advances a book with a status itself.
    /// "Unsent" is the question a refresh asks, answered the same way: queued,
    /// on its way into the queue (`localWrites`, which `applyStatus` joins
    /// before it first suspends), or begun while the queue was being read. So
    /// a write that arrives while this one's status is still being saved
    /// re-evaluates rather than taking the new status as the server's. Nothing
    /// here writes a position, so it cannot come back through `writePosition`.
    ///
    /// Forward only, and so only on a change: no status, then Reading, then
    /// Read. Asked as if the book had no status, a write at 50% after one at
    /// 99% — a reader turning back to the opening — would ask for Reading, and
    /// 2.x's rule never took a book back from Read. Nor is a status queued
    /// again when it is the one the book already has, as every page turn
    /// between 0% and 98% would otherwise do.
    ///
    /// The statuses the cached books carry stand in for `statuses` while that
    /// is empty. It is filled only by a refresh and kept only in memory, so on
    /// a cold launch without a connection — the case `StatusAdvance` allows an
    /// undetected generation for — the rule found no "Reading" to write, and a
    /// book finished offline stayed unfiled until it was next read online.
    /// The built-in statuses are the server's own rows, with fixed names, and
    /// every book filed under one names its uuid, so a cached book at
    /// "Reading" says exactly which status to write. A book with no status is
    /// only ever cached from a 3.x catalogue, so those rows are 3.x's too.
    /// Where no cached book is at the status wanted, nothing is written, as
    /// before.
    private func advanceStatusIfUnset(after locator: ReadiumLocator, for bookUUID: String) async {
        // The server's own rule needs no permission; restoring it from here
        // does. `PUT /books/{id}/status` is gated on `bookDownload` on 2.x and
        // 3.x alike, so a reader without it was refused on every position
        // write, and each refresh put the server's empty status back for the
        // next write to try again. Only an explicit refusal stops it: a server
        // that sends no permissions has not said no.
        if case .signedIn(let user)? = session?.state, user.permissions?.bookDownload == false {
            return
        }
        // Re-checked after the one await below. A switch during it hands the
        // same uuids to another reader, and what follows would file theirs.
        let generation = catalogueGeneration
        // Only a book the rule filed asks the queue, so the common case never
        // leaves the main actor.
        var unfiledOnServer = false
        if autoFiledBookUUIDs.contains(bookUUID) {
            // A filing still on its way into the queue is as unsent as one
            // waiting in it, and says so without a read of the queue.
            var queued = localWrites.inFlight(.status).contains(bookUUID)
            if !queued {
                let fence = await unsentFence()
                guard catalogueGeneration == generation else { return }
                // Including a filing begun while the queue was read.
                queued = keepsLocal(.status, bookUUID, given: fence)
            }
            if queued {
                // Asked again after the await: a status chosen by hand while
                // the queue was read takes the book out, and stays the reader's.
                unfiledOnServer = autoFiledBookUUIDs.contains(bookUUID)
            } else {
                autoFiledBookUUIDs.remove(bookUUID)
            }
        }
        // Only a book the rule could file goes further. `statusToSet` answers
        // nil for any other, but only after the statuses the shelf carries had
        // been gathered from the whole library, on every position written.
        guard let book = bookByUUID[bookUUID], book.status == nil || unfiledOnServer else { return }
        let serverGeneration = session?.capabilities.generation
        let known = statuses.isEmpty ? books.compactMap(\.status) : statuses
        guard let next = StatusAdvance.statusToSet(
                  after: locator, current: unfiledOnServer ? nil : book.status,
                  generation: serverGeneration, statuses: known),
              Self.advanceRank(of: next) > Self.advanceRank(of: book.status)
        else { return }
        IssaLog.info("status set after a position write", [
            "book": bookUUID,
            "status": next.name,
            "generation": serverGeneration?.rawValue ?? "undetermined",
        ])
        autoFiledBookUUIDs.insert(bookUUID)
        await applyStatus(next, to: book)
    }

    /// Books `advanceStatusIfUnset` filed, until their status is seen to have
    /// left the queue.
    ///
    /// While that status is queued the server still has no status row for the
    /// book, so it cannot advance it. The rule used to fire once and leave
    /// the rest to the server, which is only right once the row exists: a book
    /// started and finished before the queue drained — read offline, or while
    /// the server kept refusing positions — drained as the 99% position, which
    /// the server's UPDATE matched to nothing, and then the "Reading" PUT. It
    /// ended at Reading everywhere, and stayed there until a later position
    /// write that a finished book may never get. 2.x would have ended at Read.
    ///
    /// A second status replaces the first in the queue rather than following
    /// it (`MutationQueue` keeps one status per book, the newest, in the first
    /// one's place in the drain order), so the drain still sends the position
    /// and then the status the book finished at.
    ///
    /// A status the reader chose takes the book out: see `setStatus`.
    ///
    /// Only in memory. After a relaunch a queued status still drains, and the
    /// first position written online after that finds a row and is advanced
    /// by the server itself, as on 2.x. A book finished offline across a
    /// relaunch waits for that write, which is all this costs.
    private var autoFiledBookUUIDs: Set<String> = []

    /// Status and rating changes this device has made, for the two questions
    /// asked of a change the server may not hold yet: is it still on its way
    /// into the queue, and has a newer one for the same book begun since?
    ///
    /// Every status and rating write joins before it first suspends and
    /// leaves once its row is in the queue (`begin`, `end`). A write sets the
    /// book here, saves it, and only then queues it, suspending in between.
    /// Only the rule's filings used to be counted across that gap, so a
    /// status chosen by hand in it looked sent to anything that asked: a
    /// refresh put the server's status back over it, and the rule — which had
    /// already counted its own filings for the same reason, when a second
    /// position in the gap took the empty queue for a drained one — could
    /// queue its status after the reader's. Counted rather than flagged
    /// because two writers can each have one in flight.
    ///
    /// Each `begin` is stamped with a serial, which is what reaches the write
    /// the queue cannot show. A status set and sent while a fetch was in
    /// flight is in no read of the queue — not yet queued when one was taken
    /// before the fetch, already drained when one was taken after it — and
    /// the server's answer, captured before the write reached it, carried the
    /// old status. A refresh keeps the value of any book written after the
    /// mark it took before sending (`UnsentFence`), and `applyStatus` queues
    /// only a write no later one has superseded (`isNewest`).
    ///
    /// The serial is never reset, an account switch included, so a mark taken
    /// before one still compares correctly with a write begun after it. The
    /// records go with the account (`removeAll`), and a departed account's
    /// write still suspended skips its `end` rather than take down a count
    /// the arriving account may have started for the same uuid.
    private struct LocalWrites {
        typealias Mark = Int

        private struct Record {
            /// The serial of the newest write begun for the book.
            var serial: Int
            var inFlight: Int
        }

        private var serial = 0
        private var records: [MutationQueue.Kind: [String: Record]] = [:]

        /// Where the serial stands. Every write begun after this is stamped
        /// with a later one.
        var mark: Mark { serial }

        /// Counts a write in, stamped as the newest for its book.
        @discardableResult
        mutating func begin(_ kind: MutationQueue.Kind, _ bookUUID: String) -> Mark {
            serial += 1
            let inFlight = records[kind]?[bookUUID]?.inFlight ?? 0
            records[kind, default: [:]][bookUUID] = Record(serial: serial, inFlight: inFlight + 1)
            return serial
        }

        /// Counts a write out, once its row is in the queue or it has given up.
        mutating func end(_ kind: MutationQueue.Kind, _ bookUUID: String) {
            guard let record = records[kind]?[bookUUID] else { return }
            records[kind]?[bookUUID]?.inFlight = max(0, record.inFlight - 1)
        }

        /// Whether no write of this kind has begun for the book since the one
        /// stamped `mark`. A book with no record has had none since the
        /// records were cleared, which only an account switch does, and that
        /// is `catalogueGeneration`'s to answer.
        func isNewest(_ mark: Mark, _ kind: MutationQueue.Kind, _ bookUUID: String) -> Bool {
            (records[kind]?[bookUUID]?.serial ?? mark) <= mark
        }

        /// Books with a write of this kind between its `begin` and its `end`.
        func inFlight(_ kind: MutationQueue.Kind) -> Set<String> {
            Set((records[kind] ?? [:]).filter { $0.value.inFlight > 0 }.keys)
        }

        /// Books with a write of this kind begun after `mark`.
        func books(_ kind: MutationQueue.Kind, writtenAfter mark: Mark) -> Set<String> {
            Set((records[kind] ?? [:]).filter { $0.value.serial > mark }.keys)
        }

        /// Forgets every book, and keeps the serial.
        mutating func removeAll() {
            records = [:]
        }
    }

    private var localWrites = LocalWrites()

    /// How far along the rule's own statuses a book is: none, then Reading,
    /// then Read. Anything else ranks with none, but only a book the rule
    /// filed is ever compared here with a status of its own, and that status
    /// is one of the two the rule writes.
    private static func advanceRank(of status: Status?) -> Int {
        switch status?.name {
        case Status.readName: 2
        case Status.readingName: 1
        default: 0
        }
    }

    /// Re-reads one book after something changed it server-side.
    ///
    /// Writing a reading position moves the status on the server, so after a
    /// reading session the local copy is stale in a way the user can see.
    public func refresh(book: Book) async {
        guard let session, books.contains(where: { $0.uuid == book.uuid }) else { return }
        // An unsent status is kept, as `refreshLibrary` keeps one, and asked
        // about the same way: from a fence taken before the request is sent,
        // for the same reason. This runs on every appearance of the book
        // screen, so it is the refresh most likely to land before the queue
        // drains — and the likeliest to be in flight while the reader, on
        // that very screen, picks a status.
        let generation = catalogueGeneration
        let fence = await unsentFence()
        let askedAt = ProgressService.now()
        guard var fresh = try? await LibraryService(client: session.client).book(book.uuid) else { return }
        // The book carries its place as the older kind of position, and on a
        // server that keeps another beside it, either can be the newer.
        if let edition = edition(toAskAbout: book.uuid) {
            fresh.position = await ProgressService(client: session.client)
                .newest(for: book.uuid, format: edition, beside: fresh.position)
        }
        // Not into another account's copy of the book, which has the same uuid.
        guard catalogueGeneration == generation else { return }
        // Resolved *after* the await, not before it. The index used to be bound
        // in the same guard that then suspends on a network round trip, and
        // `books` can be replaced entirely during that suspension — signing out
        // empties it, and a refresh can return a shorter catalogue — so the
        // subscript trapped. The quieter variant was worse: a merely reordered
        // catalogue wrote this book's server data into whichever book had taken
        // its place, and then persisted that.
        guard let index = books.firstIndex(where: { $0.uuid == book.uuid }) else { return }
        let reconciledFrom = books[index]
        books[index] = reconciledFrom.reconciled(
            with: fresh, keepingStatus: keepsLocal(.status, book.uuid, given: fence))
        let refreshed = books[index]
        heedServersPlaces(before: [reconciledFrom], after: [refreshed])
        history.serverAnswered(
            before: [reconciledFrom], answer: [fresh], after: [refreshed], askedAt: askedAt)
        // And the guards re-seeded from the answer, as the library refresh
        // re-seeds them. A newer, lower position from another device is taken
        // here — restarting the book there — and the guard this process held
        // for that clock kept its old mark: every fifteen-second write from
        // the restarted place was refused, and nothing was saved anywhere
        // until the listener scrubbed. This is the refresh the book screen
        // runs on every appearance, so it is the one that sees the restart
        // first; the library refresh may not run for days.
        reseedGuards(against: [books[index]])
        // Most appearances learn nothing: the server agrees with the row. What
        // is derived from an unchanged book is unchanged, so only a changed
        // one pays for the whole rebuild (a status, a tag, a rating or a
        // position can each move a shelf, a rail or a grouping).
        if books[index] != reconciledFrom { rebuildDerived() }
        await sendSettledPlaces(before: [reconciledFrom], after: [refreshed])
    }
}
