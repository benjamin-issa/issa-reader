import Foundation
import IssaCore

// MARK: - Transfers, as the reader sees them

extension AppModel {
    /// The download manager's two endings, both routed through the model: a
    /// finish refreshes what is on the disk, and either may be a series'
    /// hidden fetch, which has its own way to go on.
    ///
    /// Internal, so a test with a manager of its own can hand it the same
    /// hooks `connect` installs.
    func installDownloadHooks() {
        downloads?.onFinished = { [weak self] job in self?.downloadDidFinish(job) }
        downloads?.onFailed = { [weak self] job in self?.downloadDidFail(job) }
        #if !os(tvOS)
        // What an earlier launch left waiting, before any event this launch
        // delivers can plan more on top of it (and write the list over it).
        if let kept = seriesEbookStore?.stringArray(forKey: Self.seriesEbookQueueKey), !kept.isEmpty {
            seriesEbookQueue = kept + seriesEbookQueue.filter { !kept.contains($0) }
        }
        // And the landings it was handed before its session was identified.
        if let kept = seriesEbookStore?.stringArray(forKey: Self.seriesLandingsAwaitingIdentityKey),
           !kept.isEmpty
        {
            seriesLandingsAwaitingIdentity = kept + seriesLandingsAwaitingIdentity.filter { !kept.contains($0) }
        }
        // And how often each queued book's fetch has failed.
        if let kept = seriesEbookStore?.dictionary(forKey: Self.seriesEbookFailuresKey) as? [String: Int],
           !kept.isEmpty
        {
            seriesEbookFailures = kept.merging(seriesEbookFailures, uniquingKeysWith: max)
                .filter { seriesEbookQueue.contains($0.key) }
        }
        #endif
    }

    /// A transfer landed, whenever the manager says so: in this launch, or in
    /// the next one for a transfer that finished while the app was away.
    func downloadDidFinish(_ job: DownloadManager.Job) {
        #if os(tvOS)
        refreshDownloadedSet()
        #else
        // Asked of the disk, before the refresh: a launch can be handed a
        // finished transfer before it has read the marks into memory.
        let hidden = job.format == .ebook && BookContentService.isSeriesHidden(bookUUID: job.bookUUID)
        refreshDownloadedSet()
        seriesDownloadDidFinish(job, hidden: hidden)
        #endif
    }

    /// A transfer under way failed. Only a series' hidden fetch has anything
    /// to undo; the reader's own failures are drawn where they asked.
    func downloadDidFail(_ job: DownloadManager.Job) {
        #if !os(tvOS)
        guard job.format == .ebook, BookContentService.isSeriesHidden(bookUUID: job.bookUUID) else { return }
        seriesFetchFailed(job.bookUUID)
        #endif
    }

    /// The system has handed back the transfers it carried on with. Only now
    /// can a mark with no file be told from one whose fetch is still on its
    /// way, and only now may the queue start anything.
    func downloadsDidReattach() {
        downloadsReattached = true
        refreshDownloadedSet()
        resumeSeriesEbooks()
    }

    /// Whether this job is a series' hidden fetch, by its mark.
    func isSeriesHiddenJob(_ job: DownloadManager.Job) -> Bool {
        job.format == .ebook && seriesHiddenMarks.contains(job.bookUUID)
    }

    /// A transfer's state as every screen but the Downloads screen may show
    /// it: none at all for a series' hidden fetch, which the reader did not
    /// start and is not told about.
    ///
    /// What the book screen, the book menu and the Ask sheet read, in place of
    /// `downloads.state(for:)`. Observed through `seriesHiddenMarks` as well
    /// as the manager, so a fetch the reader adopts shows as theirs at once.
    public func transferState(for job: DownloadManager.Job) -> DownloadManager.State? {
        isSeriesHiddenJob(job) ? nil : downloads?.state(for: job)
    }

    /// Takes the directory's marks into the observed sets, and sweeps a mark
    /// with nothing behind it: no ebook, no transfer, and no place in the
    /// queue. Such a mark would hide the next ebook of that book the reader
    /// downloads. Not until the system's transfers are back, when a fetch on
    /// its way looks exactly like that.
    func applySeriesMarks(_ reading: BookContentService.DirectoryReading) {
        var marks = reading.seriesHidden
        if downloadsReattached {
            for uuid in reading.seriesHidden where reading.editions[uuid]?.contains(.ebook) != true {
                let job = DownloadManager.Job(bookUUID: uuid, format: .ebook)
                guard !seriesEbookQueue.contains(uuid), downloads?.state(for: job)?.isActive != true
                else { continue }
                BookContentService.unmarkSeriesHidden(bookUUID: uuid)
                marks.remove(uuid)
                IssaLog.info("swept a series ebook's mark with nothing behind it", ["book": uuid])
            }
        }
        if seriesHiddenMarks != marks { seriesHiddenMarks = marks }
        let copies = reading.seriesHiddenEbooks
        if seriesHiddenEbooks != copies { seriesHiddenEbooks = copies }
    }

    /// The reader wants this book's ebook: a hidden copy, or the hidden fetch
    /// still bringing it, becomes theirs.
    ///
    /// The mark goes and nothing else does: the file on the disk, or the
    /// transfer on its way, is the same one either way. A removal of the copy
    /// still in its undo window is taken back with it. Off the queue, too, so
    /// a fetch held or failed is not tried again under a mark.
    ///
    /// - Returns: whether the ebook is now the reader's with no transfer of
    ///   its own to start: on the device, or arriving.
    func adoptSeriesEbook(_ book: Book) -> Bool {
        seriesEbookQueue.removeAll { $0 == book.uuid }
        guard BookContentService.isSeriesHidden(bookUUID: book.uuid) else { return false }
        let job = DownloadManager.Job(bookUUID: book.uuid, format: .ebook)
        cancelPendingRemoval(matching: job)
        BookContentService.unmarkSeriesHidden(bookUUID: book.uuid)
        seriesHiddenMarks.remove(book.uuid)
        let whole = BookContentService.downloadedFormats(bookUUID: book.uuid).contains(.ebook)
        let arriving = downloads?.state(for: job)?.isActive == true
        refreshDownloadedSet()
        IssaLog.info("series ebook taken on by the reader", [
            "book": book.uuid, "onDevice": String(whole), "arriving": String(arriving),
        ])
        // The fetch the queue was waiting on is the reader's now.
        #if !os(tvOS)
        if !seriesEbookQueue.isEmpty { Task { [weak self] in await self?.advanceSeriesEbooks() } }
        #endif
        return whole || arriving
    }

    /// Starts the queue again: the app is in front, the connection may have
    /// changed, or Wi-Fi only was lifted. A held or failed fetch waits for
    /// one of these, and `advanceSeriesEbooks` asks the rules again.
    func resumeSeriesEbooks() {
        #if !os(tvOS)
        guard !seriesEbookQueue.isEmpty else { return }
        seriesEbookPaused = false
        Task { [weak self] in await self?.advanceSeriesEbooks() }
        #endif
    }
}

#if !os(tvOS)

/// What "Ask across a series" needs from outside the model: the settings, the
/// Ask machinery, and the reader's own books. Closures, so the model holds no
/// reference to objects it does not own, and a test can say what each answers.
@MainActor
struct SeriesEbookContext {
    /// Ask AI is on.
    var askOn: () -> Bool
    /// "Ask across a series" is on.
    var seriesOn: () -> Bool
    /// Apple's servers or one of the reader's accounts is on: somewhere a
    /// question can be asked across books.
    var answererOn: () -> Bool
    /// The books whose copy the reader removed by hand.
    var removedByHand: () -> Set<String>
    /// Records one.
    var rememberRemoval: (String) -> Void
    /// The reader's own books whose file is on the device, which a series can
    /// count among its earlier books as Ask does.
    var localBooks: () -> [Book] = { [] }
}

// MARK: - Fetching the series' earlier ebooks

extension AppModel {
    /// The rules' gate, as it stands now.
    func seriesGate() -> SeriesEbookPlan.Gate {
        guard let context = seriesEbooks else { return .closed }
        let mayDownload: Bool = if let seriesMayDownloadOverride {
            seriesMayDownloadOverride
        } else if case let .signedIn(user)? = session?.state {
            user.permissions?.bookDownload != false
        } else {
            false
        }
        return SeriesEbookPlan.Gate(
            askOn: context.askOn(), seriesOn: context.seriesOn(), answererOn: context.answererOn(),
            mayDownload: mayDownload)
    }

    /// Whether `gate` is shut for one reason only: the server has not yet said
    /// whose this session is. A launch, or an offline one, before its identity
    /// call has been answered; not a sign-out, which lets the session go.
    private func seriesGateAwaitsIdentity(_ gate: SeriesEbookPlan.Gate) -> Bool {
        guard gate.askOn, gate.seriesOn, gate.answererOn, seriesMayDownloadOverride == nil,
              let session
        else { return false }
        if case .signedIn = session.state { return false }
        return true
    }

    /// The session has been identified, and any hand-over to another account
    /// made: the landings that waited for this are planned, as their finish
    /// events would have been, and the queue a launch restored goes on.
    func seriesSessionIdentified() {
        let landings = seriesLandingsAwaitingIdentity
        seriesLandingsAwaitingIdentity = []
        if !landings.isEmpty {
            IssaLog.info("series landings planned once signed in", ["count": String(landings.count)])
        }
        for uuid in landings { planSeriesEbooks(afterLanding: uuid) }
        resumeSeriesEbooks()
    }

    /// Books whose ebook the reader asked for themselves and does not have
    /// yet: a transfer in any state but finished (on its way, paused, failed
    /// and waiting for a tap), or one the Wi-Fi rule held back.
    ///
    /// The series leaves these alone. A fetch of its own would start the
    /// reader's transfer, resume data and all, under a mark: their row gone
    /// from Downloads, the file hidden when it lands, and deleted by a later
    /// clean-up. A book with a mark is the series' own fetch, not one of these.
    private var ebooksTheReaderAskedFor: Set<String> {
        let jobs = (downloads?.pending ?? []).map(\.job) + downloadRefusals.keys
        return Set(jobs.filter { $0.format == .ebook }.map(\.bookUUID)).subtracting(seriesHiddenMarks)
    }

    /// Books whose text is on the device, the reader's own files included.
    private func seriesTextOnDevice() -> Set<String> {
        textOnDisk.union((seriesEbooks?.localBooks() ?? []).map(\.uuid))
    }

    private var seriesCatalogue: [Book] { books + (seriesEbooks?.localBooks() ?? []) }

    /// A transfer the download manager finished. The only trigger there is:
    /// no scan at launch, so nothing is fetched for books downloaded before
    /// this build.
    func seriesDownloadDidFinish(_ job: DownloadManager.Job, hidden: Bool) {
        if hidden {
            // A copy arrived, hidden: the queue goes on to the next. Never a
            // trigger of its own, or the series would fetch itself backwards.
            seriesEbookQueue.removeAll { $0 == job.bookUUID }
            IssaLog.info("series ebook arrived", ["book": job.bookUUID])
            Task { [weak self] in await self?.advanceSeriesEbooks() }
            return
        }
        // The read-along carries the text the copy was fetched for.
        if job.format == .readaloud {
            discardSeriesEbook(of: job.bookUUID, reason: "its read-along arrived")
        }
        planSeriesEbooks(afterLanding: job.bookUUID)
    }

    /// Asks the rules which earlier books to fetch for a book that has just
    /// landed, and queues them.
    func planSeriesEbooks(afterLanding uuid: String) {
        defer {
            // Whatever this plan added, and whatever was waiting behind the
            // transfer that has just finished.
            if !seriesEbookQueue.isEmpty { Task { [weak self] in await self?.advanceSeriesEbooks() } }
        }
        guard let context = seriesEbooks, let landed = bookByUUID[uuid] else { return }
        let gate = seriesGate()
        guard gate.isOpen else {
            // Not a landing to throw away: a launch is handed what finished
            // while the app was away before its session is identified.
            if seriesGateAwaitsIdentity(gate), !seriesLandingsAwaitingIdentity.contains(uuid) {
                seriesLandingsAwaitingIdentity.append(uuid)
                IssaLog.info("series landing waits for sign-in", ["book": uuid])
            }
            return
        }
        // And a book whose text the reader is downloading already, the Ask
        // sheet's card's included: that is not a book to fetch a second time.
        let arriving = Set((downloads?.pending ?? [])
            .filter { $0.job.format.carriesText && $0.state.isActive }
            .map(\.job.bookUUID))
        let items = SeriesEbookPlan.items(for: SeriesEbookPlan.Inputs(
            landed: landed, catalogue: seriesCatalogue, textOnDevice: seriesTextOnDevice(),
            underWay: Set(seriesEbookQueue).union(seriesHiddenMarks).union(arriving)
                .union(ebooksTheReaderAskedFor),
            removedByHand: context.removedByHand(), gate: gate,
            wifiOnly: downloads?.wifiOnly ?? false, metered: isOnMeteredNetwork))
        guard !items.isEmpty else { return }
        seriesEbookQueue += items.map(\.book.uuid)
        // A book has just arrived, so the connection works: a failure waiting
        // for the next try need not hold the new ones back.
        seriesEbookPaused = false
        IssaLog.info("series ebooks planned", [
            "after": uuid, "count": String(items.count),
            "held": String(items.contains { $0.action == .hold }),
        ])
    }

    /// Takes the queue one step: starts the next fetch, unless one is on its
    /// way, the gate is shut, a failure is waiting for the next try, or the
    /// connection is one Wi-Fi only spares.
    ///
    /// Every rule is asked again of each book, since time has passed since it
    /// was planned: still in the library, still small and servable, still not
    /// on the device, not removed by hand since, and still an earlier book of
    /// one the reader has. A book that no longer qualifies leaves the queue.
    func advanceSeriesEbooks() async {
        guard downloadsReattached, !seriesEbookAdvancing, !seriesEbookPaused,
              let downloads, let context = seriesEbooks
        else { return }
        seriesEbookAdvancing = true
        defer { seriesEbookAdvancing = false }
        // One at a time.
        if seriesEbookQueue.contains(where: {
            seriesHiddenMarks.contains($0)
                && downloads.state(for: .init(bookUUID: $0, format: .ebook))?.isActive == true
        }) { return }
        // Shut: nothing new is fetched. What waits, waits.
        guard seriesGate().isOpen else { return }

        let catalogue = seriesCatalogue
        let text = seriesTextOnDevice()
        let removed = context.removedByHand()
        // Counting a book whose removal is still in its undo window: Undo
        // brings it back, and its copies with it.
        let visible = visibleDownloadsOnDisk
        while let uuid = seriesEbookQueue.first {
            let job = DownloadManager.Job(bookUUID: uuid, format: .ebook)
            guard let book = bookByUUID[uuid],
                  let bytes = SeriesEbookPlan.fetchableBytes(of: book),
                  !removed.contains(uuid), !text.contains(uuid),
                  SeriesEbookPlan.needed([uuid], byVisible: visible, catalogue: catalogue,
                                         textOnDevice: text).contains(uuid)
            else {
                dropFromSeriesQueue(uuid)
                continue
            }
            // The reader's own download of it, in any state, or of its
            // read-along, which needs nothing from here.
            let readAlong = DownloadManager.Job(bookUUID: uuid, format: .readaloud)
            if ebooksTheReaderAskedFor.contains(uuid) || downloads.state(for: readAlong)?.isActive == true {
                dropFromSeriesQueue(uuid)
                continue
            }
            if SeriesEbookPlan.action(wifiOnly: downloads.wifiOnly, metered: isOnMeteredNetwork) == .hold {
                IssaLog.info("series ebooks held for Wi-Fi", ["waiting": String(seriesEbookQueue.count)])
                return
            }
            guard hasRoomForSeriesEbook(bytes) else {
                IssaLog.warning("series ebook skipped: not enough room", ["book": uuid, "bytes": String(bytes)])
                dropFromSeriesQueue(uuid)
                continue
            }
            // Asked of the disk, not only of the set last read from it: a
            // mark on an ebook the reader already has would hide it, and a
            // failed fetch would then delete it.
            if BookContentService.hasDownloadedText(bookUUID: uuid) {
                dropFromSeriesQueue(uuid)
                continue
            }
            // The mark first, so the copy is hidden from the moment it exists.
            do {
                try BookContentService.markSeriesHidden(bookUUID: uuid)
            } catch {
                IssaLog.failure("mark series ebook", error, ["book": uuid])
                dropFromSeriesQueue(uuid)
                continue
            }
            seriesHiddenMarks.insert(uuid)
            IssaLog.info("series ebook fetch started", ["book": uuid, "bytes": String(bytes)])
            await downloads.start(job, expectedBytes: bytes)
            // Refused before a transfer existed: no room after all, or the
            // session gone. The manager says so only in the state.
            if downloads.state(for: job)?.isFailure == true, seriesHiddenMarks.contains(uuid) {
                seriesFetchFailed(uuid)
            }
            return
        }
    }

    /// Lets a book go from the queue, and its mark with it when nothing has
    /// arrived under it and nothing is on its way.
    private func dropFromSeriesQueue(_ uuid: String) {
        seriesEbookQueue.removeAll { $0 == uuid }
        let job = DownloadManager.Job(bookUUID: uuid, format: .ebook)
        guard seriesHiddenMarks.contains(uuid),
              !BookContentService.downloadedFormats(bookUUID: uuid).contains(.ebook),
              downloads?.state(for: job)?.isActive != true
        else { return }
        BookContentService.unmarkSeriesHidden(bookUUID: uuid)
        seriesHiddenMarks.remove(uuid)
    }

    /// A hidden fetch did not arrive. Its mark and anything it had received
    /// go, so nothing half-fetched or marked is left behind, and the book
    /// waits at the back of the queue for the next time the app is in front
    /// on an allowed network, three tries in all. Nothing is said anywhere:
    /// the reader never asked for it.
    func seriesFetchFailed(_ uuid: String) {
        let job = DownloadManager.Job(bookUUID: uuid, format: .ebook)
        // `cancel` drops the resume data the system's partial file hangs on,
        // and the failed row with it.
        downloads?.cancel(job)
        downloads?.clear(job)
        if BookContentService.downloadedFormats(bookUUID: uuid).contains(.ebook) {
            removeDownload(bookUUID: uuid, format: .ebook)
        } else {
            BookContentService.unmarkSeriesHidden(bookUUID: uuid)
        }
        seriesHiddenMarks.remove(uuid)
        // Counted, across launches. The last of `seriesEbookAttempts` gives
        // the book up, as one with no room is: off the queue, and the Ask
        // sheet's card offers it again. One assignment, so the count is not
        // let go of with the book in between.
        let failures = (seriesEbookFailures[uuid] ?? 0) + 1
        if let index = seriesEbookQueue.firstIndex(of: uuid) {
            var queue = seriesEbookQueue
            queue.remove(at: index)
            if failures < Self.seriesEbookAttempts { queue.append(uuid) }
            seriesEbookQueue = queue
        }
        seriesEbookPaused = true
        if seriesEbookQueue.contains(uuid) {
            seriesEbookFailures[uuid] = failures
            IssaLog.warning("series ebook fetch failed; waiting to try again", [
                "book": uuid, "failures": String(failures),
            ])
        } else {
            IssaLog.warning("series ebook given up", ["book": uuid, "failures": String(failures)])
        }
    }

    /// Removes a book's hidden copy, or stops its hidden fetch, and forgets it
    /// was queued. Nothing of a copy the reader made theirs is touched: by
    /// then it has no mark.
    func discardSeriesEbook(of uuid: String, reason: String) {
        seriesEbookQueue.removeAll { $0 == uuid }
        guard BookContentService.isSeriesHidden(bookUUID: uuid) else { return }
        let job = DownloadManager.Job(bookUUID: uuid, format: .ebook)
        if downloads?.state(for: job) != nil {
            downloads?.cancel(job)
            downloads?.clear(job)
        }
        // A removal of this copy waiting out its window is overtaken.
        if pendingRemoval?.bookUUID == uuid, pendingRemoval?.format == .ebook { undoPendingRemoval() }
        removeDownload(bookUUID: uuid, format: .ebook)
        seriesHiddenMarks.remove(uuid)
        IssaLog.info("series ebook removed", ["book": uuid, "why": reason])
    }

    /// The clean-up rule: hidden copies, and fetches still waiting, that no
    /// book the reader has on the device still needs, go.
    ///
    /// After a removal has really happened (`removeDownload`), never while a
    /// row is merely hidden in its undo window, so Undo puts everything back.
    /// Only books still in the library: one that has left is an orphan, and
    /// goes with the orphans. With no catalogue to ask, nothing is decided,
    /// until a later removal asks again.
    ///
    /// A book whose removal is in its undo window still needs its copies:
    /// another removal carried out meanwhile (the orphan sweep, a book
    /// screen's Remove) asks here too, and Undo would bring the book back
    /// without them. Its own removal, carried out, asks again.
    func cleanUpSeriesEbooks() {
        let candidates = seriesHiddenMarks.union(seriesEbookQueue).filter { bookByUUID[$0] != nil }
        guard !candidates.isEmpty, !books.isEmpty else { return }
        let needed = SeriesEbookPlan.needed(
            candidates, byVisible: visibleDownloadsOnDisk, catalogue: seriesCatalogue,
            textOnDevice: seriesTextOnDevice())
        for uuid in candidates.subtracting(needed).sorted() {
            discardSeriesEbook(of: uuid, reason: "no later book needs it")
        }
    }

    /// "Ask across a series" went off: every copy fetched for it goes, and
    /// everything waiting to be fetched, whatever book it was for.
    func seriesSwitchTurnedOff() {
        let all = Set(seriesEbookQueue).union(seriesHiddenMarks)
        seriesEbookQueue = []
        for uuid in all.sorted() { discardSeriesEbook(of: uuid, reason: "the switch went off") }
        if !all.isEmpty { IssaLog.info("series ebooks removed with the switch", ["count": String(all.count)]) }
    }

    /// The Downloads screen's Remove, on a series row: a copy on the device
    /// goes through the undo window like any other row and is remembered when
    /// it closes; a fetch still waiting or on its way stops at once, and is
    /// remembered now. Either way it is never fetched on its own again.
    public func removeSeriesEbookByHand(bookUUID: String, title: String) {
        if seriesHiddenEbooks.contains(bookUUID) {
            removeDownload(bookUUID: bookUUID, format: .ebook, title: title)
        } else {
            discardSeriesEbook(of: bookUUID, reason: "removed by hand")
            seriesEbooks?.rememberRemoval(bookUUID)
        }
    }

    /// Whether Ask may open this book's hidden copy: on the device and not on
    /// its way off it.
    func hasSeriesEbook(_ uuid: String) -> Bool {
        seriesHiddenEbooks.contains(uuid)
            && !(pendingRemoval?.bookUUID == uuid && pendingRemoval?.format == .ebook)
    }

    /// The queue's books with nothing on the device yet, and where each
    /// stands, for the Downloads screen's series rows.
    public var seriesEbookTransfers: [(bookUUID: String, state: DownloadManager.State?)] {
        seriesEbookQueue.filter { !seriesHiddenEbooks.contains($0) }.map { uuid in
            let state = seriesHiddenMarks.contains(uuid)
                ? downloads?.state(for: .init(bookUUID: uuid, format: .ebook))
                : nil
            return (uuid, state)
        }
    }
}
#endif
