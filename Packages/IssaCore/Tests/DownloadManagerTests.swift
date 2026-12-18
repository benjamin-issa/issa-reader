import Foundation
import os
import Testing

@testable import IssaCore

@Suite("Downloads")
struct DownloadManagerTests {
    @Test("A job survives the round trip through a task description")
    func jobRoundTrip() {
        for format in [BookContentService.Format.ebook, .audiobook, .readaloud] {
            let job = DownloadManager.Job(bookUUID: "0198f1c2-6f5a-7000-8000-abcdef012345", format: format)
            let decoded = DownloadManager.decode(DownloadManager.encode(job))
            #expect(decoded == job)
        }
    }

    /// The task description is the only thing that identifies a transfer after a
    /// relaunch, so a malformed one must not be guessed at.
    @Test("Nonsense task descriptions decode to nothing")
    func rejectsGarbage() {
        #expect(DownloadManager.decode("") == nil)
        #expect(DownloadManager.decode("no-separator") == nil)
        #expect(DownloadManager.decode("uuid|nonsense-format") == nil)
        #expect(DownloadManager.decode("a|b|c") == nil)
    }

    @Test("A download larger than the disk is refused before it starts")
    func refusesImpossibleDownload() {
        #expect(DownloadManager.hasRoom(for: 1_000))
        // Larger than any Mac or phone this will run on.
        #expect(!DownloadManager.hasRoom(for: 500_000_000_000_000))
    }

    /// What the file needs on resuming is what is left of it: the partial is
    /// already on the disk.
    @Test("A resumed download is checked against what remains, not the whole file")
    func resumeNeedsOnlyTheRemainder() throws {
        let received = 900_000_000
        let plain = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionResumeBytesReceived": received], format: .binary, options: 0)
        let archived = try NSKeyedArchiver.archivedData(
            withRootObject: ["NSURLSessionResumeBytesReceived": received], requiringSecureCoding: false)
        for data in [plain, archived] {
            #expect(DownloadManager.bytesReceived(inResumeData: data) == Int64(received))
            #expect(DownloadManager.bytesStillNeeded(expected: 1_000_000_000, resumeData: data) == 100_000_000)
        }
        #expect(DownloadManager.bytesStillNeeded(expected: 1_000_000_000, resumeData: nil) == 1_000_000_000)
        #expect(DownloadManager.bytesStillNeeded(expected: 1_000_000_000, resumeData: Data("garbage".utf8)) == 1_000_000_000)
        #expect(DownloadManager.bytesStillNeeded(expected: 500, resumeData: plain) == 0, "never negative")
    }

    @Test("Progress reads the same whichever state it came from")
    func fractions() {
        #expect(DownloadManager.State.queued.fraction == 0)
        #expect(DownloadManager.State.finished.fraction == 1)
        #expect(DownloadManager.State.paused(fractionCompleted: 0.4).fraction == 0.4)
        #expect(DownloadManager.State.downloading(
            fractionCompleted: 0.25, bytesWritten: 25, totalBytes: 100).fraction == 0.25)
        #expect(DownloadManager.State.failed("no").isFailure)
        #expect(!DownloadManager.State.failed("no").isActive)
        #expect(DownloadManager.State.queued.isActive)
    }
}

/// The states a transfer can be left in.
///
/// The bug these cover: a cancellation the app did not ask for used to be
/// ignored, because the only cancellation the code expected was a pause. That
/// left the row reading "downloading" forever with every control on it dead —
/// `start` early-returns while `isActive`, and `pause` early-returns because
/// the task handle is already gone.
@Suite("A download that is interrupted")
@MainActor
struct DownloadInterruptionTests {
    func manager() -> DownloadManager {
        DownloadManager(
            baseURL: unreachableServer,
            tokens: StubTokens(),
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
    }

    @Test("an active download blocks a second start, which is why a stuck state is fatal")
    func activeBlocksStart() {
        let state = DownloadManager.State.downloading(
            fractionCompleted: 0.5, bytesWritten: 5, totalBytes: 10)
        #expect(state.isActive)
        // `start` guards on isActive, so anything that leaves a job in this
        // state with no live task can never be restarted by the user.
        #expect(DownloadManager.State.queued.isActive)
        #expect(!DownloadManager.State.paused(fractionCompleted: 0.5).isActive)
        #expect(!DownloadManager.State.failed("x").isActive)
        #expect(!DownloadManager.State.finished.isActive)
    }

    /// A response with no Content-Length reports -1, so a fraction of 0 is
    /// indistinguishable from a stall. It has to be flagged as indeterminate.
    @Test("an unknown total is indeterminate, not zero percent")
    func unknownTotal() {
        let unknown = DownloadManager.State.downloading(
            fractionCompleted: 0, bytesWritten: 4_096, totalBytes: -1)
        #expect(unknown.isIndeterminate)
        #expect(unknown.fraction == 0)

        let known = DownloadManager.State.downloading(
            fractionCompleted: 0.25, bytesWritten: 25, totalBytes: 100)
        #expect(!known.isIndeterminate)
        #expect(!DownloadManager.State.queued.isIndeterminate)
        #expect(!DownloadManager.State.finished.isIndeterminate)
    }

    @Test("shutting a manager down stops it writing state")
    func shutDownSilencesIt() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        // A real claim first, so there is a state for a late callback to
        // corrupt — asserting on a job that was never started passed even
        // with `shutDown()` deleted outright.
        await subject.start(job)
        #expect(subject.state(for: job) == .queued)

        await subject.shutDown()

        // Late delegate callbacks from the superseded session — progress, a
        // finished file, the daemon reporting the transfer it killed. None
        // may be published: two managers sharing a background identifier is
        // what cancelled transfers in the first place.
        let task = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        task.taskDescription = DownloadManager.encode(job)
        subject.urlSession(
            URLSession.shared, downloadTask: task,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        subject.urlSession(
            URLSession.shared, downloadTask: task,
            didFinishDownloadingTo: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        subject.urlSession(
            URLSession.shared, task: task,
            didCompleteWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost))
        // The delegate writes state through hops to the main actor; let any
        // enqueued hop land before asserting that none of them wrote.
        for _ in 0 ..< 5 { await Task.yield() }
        #expect(subject.state(for: job) == .queued,
                "a shut-down manager must not overwrite state with late callbacks")
    }

    /// The X on a failed row calls `cancel(_:)` with no live task — and no
    /// task means no delegate callback will ever come to consume whatever
    /// marker `cancel` leaves behind. A stale pause marker made the *next*
    /// download of the same job swallow a system-initiated cancellation as a
    /// pause, freezing the row at "downloading" with every control dead.
    @Test("cancelling a dead job does not eat the next download's interruption")
    func cancelOfDeadJobLeavesNoPauseMarker() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)

        // Dismiss a job with no live task, then download the same book again.
        subject.cancel(job)
        await subject.start(job)
        #expect(subject.hasTask(for: job))

        // The daemon reclaims the transfer: a cancellation nobody asked for.
        // Stamped as the manager would stamp the task it just started, or the
        // fence below would discard it as a straggler from before the cancel
        // and this test would pass without touching the marker at all.
        let task = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        task.taskDescription = subject.liveTaskDescription(for: job)
        subject.urlSession(
            URLSession.shared, task: task,
            didCompleteWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        for _ in 0 ..< 5 { await Task.yield() }

        #expect(subject.state(for: job)?.isFailure == true,
                "an unrequested cancellation must surface as a failure, not vanish into a stale pause marker")
        await subject.shutDown()
    }

    /// Sign-out calls `stop()`, not `shutDown()`, and then deletes the Books
    /// folder. The callbacks the cancel provokes arrive afterwards: a transfer
    /// that finished as the cancel landed used to re-create the folder and
    /// move the signed-out account's book back into it, and the cancellation
    /// itself wrote a `.failed` row into the state `stop()` had just emptied.
    @Test("a stopped manager ignores the callbacks its own cancel provokes")
    func stopSilencesLateCallbacks() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "issa-stop-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let books = root.appending(path: "Books", directoryHint: .isDirectory)
        let subject = DownloadManager(
            baseURL: unreachableServer,
            tokens: StubTokens(),
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { job in books.appending(path: "\(job.bookUUID).epub") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        await subject.start(job)
        #expect(subject.hasTask(for: job))

        subject.stop()
        #expect(subject.state(for: job) == nil)

        // A file that landed just as the cancel did, then the cancellation.
        let source = root.appending(path: "arrived.tmp")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("book".utf8).write(to: source)
        let task = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        task.taskDescription = DownloadManager.encode(job)
        subject.urlSession(
            URLSession.shared, downloadTask: task,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        subject.urlSession(URLSession.shared, downloadTask: task, didFinishDownloadingTo: source)
        subject.urlSession(
            URLSession.shared, task: task,
            didCompleteWithError: NSError(
                domain: NSURLErrorDomain, code: NSURLErrorCancelled,
                userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume".utf8)]))
        for _ in 0 ..< 5 { await Task.yield() }

        #expect(!FileManager.default.fileExists(atPath: books.path),
                "the deleted Books folder must not come back for the account that left")
        #expect(subject.state(for: job) == nil, "no phantom Retry row for the next account")
        #expect(subject.pending.isEmpty)

        // The same job downloaded again by the next account is a new transfer,
        // whose callbacks count — and the old transfer's, arriving late, still
        // do not: the two are told apart by the stamp, not by the job.
        await subject.start(job)
        #expect(subject.state(for: job) == .queued)
        subject.urlSession(
            URLSession.shared, task: task,
            didCompleteWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        let fresh = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        fresh.taskDescription = DownloadManager.encode(job, generation: 1)
        subject.urlSession(
            URLSession.shared, downloadTask: fresh,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        for _ in 0 ..< 5 { await Task.yield() }
        #expect(subject.state(for: job)?.isActive == true)
        await subject.shutDown()
    }

    /// The bug behind "I deleted it and it came back".
    ///
    /// `clear` forgets the state row and nothing else — the row leaves the
    /// screen, the transfer carries on, and when it lands
    /// `didFinishDownloadingTo` moves the file into place over the deletion.
    /// `AppModel.removeDownload` called `clear`, so removing a download that
    /// was still arriving deleted a file that had not finished being written
    /// and got it back a minute later. Cancel, then clear.
    @Test("clearing a transfer forgets its row; only cancelling stops it")
    func clearIsNotCancel() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        #expect(subject.hasTask(for: job))

        subject.clear(job)
        #expect(subject.state(for: job) == nil, "the row has left the screen")
        #expect(subject.hasTask(for: job), "and the transfer behind it has not")

        subject.cancel(job)
        #expect(!subject.hasTask(for: job), "this is the call that stops a download")
        #expect(subject.state(for: job) == nil)
        await subject.shutDown()
    }

    /// The residual half of "stop a deleted download coming back".
    ///
    /// `stop()` advances the fence and `cancel(_:)` did not, so a completion
    /// callback already in flight when a single cancel landed still passed it:
    /// `didFinishDownloadingTo` moves the file into place *before* it hops to
    /// the actor — it has to, the temporary file is deleted the moment it
    /// returns — so the file arrived in the directory the removal had just
    /// emptied, and `onFinished` put the book back on the shelf. The reader
    /// deleted a download and watched it reappear.
    ///
    /// Asserted on the file and on `onFinished`, because those are the two
    /// things that actually reached the reader; the state row was already
    /// cleared by `cancel` and would have looked right either way.
    @Test("a completion already in flight cannot land after its job was cancelled")
    func cancelFencesTheCompletionInFlight() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "issa-cancel-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let books = root.appending(path: "Books", directoryHint: .isDirectory)
        let subject = DownloadManager(
            baseURL: unreachableServer,
            tokens: StubTokens(),
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { job in books.appending(path: "\(job.bookUUID).epub") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        // The stamp the real task carries — taken before the cancel, which is
        // exactly the position a callback already in flight is in.
        let inFlight = subject.liveTaskDescription(for: job)

        var finished: [DownloadManager.Job] = []
        subject.onFinished = { finished.append($0) }

        subject.cancel(job)

        let arrived = root.appending(path: "arrived.tmp")
        try Data("book".utf8).write(to: arrived)
        let task = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        task.taskDescription = inFlight
        subject.urlSession(URLSession.shared, downloadTask: task, didFinishDownloadingTo: arrived)
        for _ in 0 ..< 5 { await Task.yield() }

        #expect(!FileManager.default.fileExists(atPath: books.path),
                "the cancelled transfer moved its file into place anyway")
        #expect(finished.isEmpty, "onFinished would have put the book back on the shelf")
        #expect(subject.state(for: job) == nil, "no row for a transfer the reader stopped")
        await subject.shutDown()
    }

    /// The same race a step earlier. A report is judged on the session's
    /// queue and written on the main actor, and a cancel can land between
    /// the two: judged live, progress and a failure were then written into
    /// the row the cancel had just cleared, and the cancelled download came
    /// back as "The download was interrupted". A remake meets this every
    /// time: the old transfer's cancellation is reported as the new one is
    /// made.
    @Test("a report judged before a cancel and arriving after it writes nothing")
    func aReportOvertakenByACancelWritesNothing() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        let task = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        task.taskDescription = subject.liveTaskDescription(for: job)

        subject.urlSession(
            URLSession.shared, downloadTask: task,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        subject.urlSession(
            URLSession.shared, task: task,
            didCompleteWithError: NSError(
                domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost,
                userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume".utf8)]))
        subject.cancel(job)
        for _ in 0 ..< 5 { await Task.yield() }

        #expect(subject.state(for: job) == nil, "the cancelled download came back as \(String(describing: subject.state(for: job)))")
        #expect(!subject.hasResumeData(for: job))
        await subject.shutDown()
    }

    /// One cancel must not strand every other transfer. The fence is per job
    /// precisely because the global number is what all the live tasks carry —
    /// advancing that here would leave each of them unable to finish, with its
    /// row stuck at "downloading" and its file never moved into place.
    @Test("cancelling one download leaves the others' callbacks live")
    func cancelDoesNotFenceOtherJobs() async {
        let subject = manager()
        let cancelled = DownloadManager.Job(bookUUID: "b", format: .ebook)
        let other = DownloadManager.Job(bookUUID: "c", format: .readaloud)
        await subject.start(cancelled)
        await subject.start(other)
        let othersStamp = subject.liveTaskDescription(for: other)

        subject.cancel(cancelled)

        let task = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        task.taskDescription = othersStamp
        subject.urlSession(
            URLSession.shared, downloadTask: task,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        for _ in 0 ..< 5 { await Task.yield() }

        #expect(subject.state(for: other)?.isActive == true,
                "the other transfer was fenced out by a cancel that was not its own")
        await subject.shutDown()
    }

    /// A restart of the same job takes the new number, so the transfer the
    /// reader asked for is live while the one they cancelled is not. This is
    /// why the fence is a counter rather than a set of cancelled jobs.
    @Test("restarting a cancelled job makes its own callbacks live again")
    func restartingAfterCancelIsLive() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        await subject.start(job)
        let stale = subject.liveTaskDescription(for: job)

        subject.cancel(job)
        await subject.start(job)
        let fresh = subject.liveTaskDescription(for: job)
        #expect(stale != fresh, "the two transfers have to be tellable apart")

        let old = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        old.taskDescription = stale
        subject.urlSession(
            URLSession.shared, downloadTask: old,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        for _ in 0 ..< 5 { await Task.yield() }
        #expect(subject.state(for: job) == .queued, "the cancelled transfer still reported progress")

        let new = URLSession.shared.downloadTask(with: URL(string: "http://example.test/file")!)
        new.taskDescription = fresh
        subject.urlSession(
            URLSession.shared, downloadTask: new,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        for _ in 0 ..< 5 { await Task.yield() }
        #expect(subject.state(for: job)?.isActive == true)
        await subject.shutDown()
    }

    @Test("a stamped task description still decodes to its job")
    func stampedDescriptionsDecode() {
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        let stamped = DownloadManager.encode(job, generation: 7)
        #expect(DownloadManager.decode(stamped) == job)
        #expect(DownloadManager.decodeStamped(stamped)?.generation == 7)
        #expect(DownloadManager.decodeStamped(stamped)?.epoch == 0)
        #expect(DownloadManager.decodeStamped(DownloadManager.encode(job))?.generation == 0)
        #expect(DownloadManager.decode("b|readaloud|x") == nil)

        // Both numbers, and a description from a build that knew of neither.
        let fenced = DownloadManager.encode(job, generation: 7, epoch: 3)
        #expect(DownloadManager.decode(fenced) == job)
        #expect(DownloadManager.decodeStamped(fenced)?.generation == 7)
        #expect(DownloadManager.decodeStamped(fenced)?.epoch == 3)
        #expect(DownloadManager.decodeStamped("b|readaloud")?.epoch == 0,
                "a task started by an older build still has to be reattachable")
        #expect(DownloadManager.decode("b|readaloud|1|x") == nil)
    }
}

/// What a failure says, now that it is drawn on screen rather than living in
/// an accessibility label.
@Suite("Reporting a failed download")
struct DownloadReasonTests {
    @Test("a server's own explanation is passed through")
    func realReasonSurvives() {
        let error = NSError(
            domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
            userInfo: [NSLocalizedDescriptionKey: "The request timed out."])
        #expect(DownloadManager.readableReason(for: error) == "The request timed out.")
    }

    @Test("the system's \"unknown error\" is replaced with something actionable")
    func unknownBecomesActionable() {
        let error = NSError(
            domain: NSURLErrorDomain, code: NSURLErrorUnknown,
            userInfo: [NSLocalizedDescriptionKey: "unknown error"])
        let reason = DownloadManager.readableReason(for: error)
        #expect(!reason.lowercased().contains("unknown error"))
        #expect(reason.contains("try again"))
    }
}

private struct StubTokens: TokenProviding {
    func currentToken() async -> String? { "test-token" }
    func invalidate() async {}
}


/// `cancel(_:)` arriving while `start(_:)` is still awaiting a token, with no
/// task yet in existence to cancel.
///
/// `TokenProviding.currentToken()` is the only await point between "claim the
/// job" and "create and resume the task", so a gate on it is what makes the
/// race deterministic instead of a timing guess.
private actor GatedTokens: TokenProviding {
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var didEnter = false
    private var released = false

    func currentToken() async -> String? {
        didEnter = true
        enteredContinuation?.resume()
        enteredContinuation = nil
        if !released {
            await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
                releaseContinuation = k
            }
        }
        return "test-token"
    }

    /// Suspends until `currentToken()` has been entered — i.e. until `start(_:)`
    /// is genuinely inside its one await point, so the race is real rather than
    /// assumed.
    func waitUntilEntered() async {
        guard !didEnter else { return }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            enteredContinuation = k
        }
    }

    func release() {
        released = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func invalidate() async {}
}

@Suite("Cancelling before a download's task exists")
@MainActor
struct CancelBeforeStartTests {
    /// The regression this exists for. `cancel(_:)` had nothing to act on
    /// during this window — `tasks[job]` was nil — so it silently did nothing:
    /// `start(_:)` resumed once the token arrived, created the task, and
    /// resumed it regardless. The transfer then completed, moved its file into
    /// place and fired `onFinished` for a download the caller had already
    /// asked to stop.
    @Test("a cancel that lands before the task exists is honoured once it would")
    func cancelDuringTokenFetchStopsTheTask() async {
        let tokens = GatedTokens()
        let manager = DownloadManager(
            baseURL: unreachableServer,
            tokens: tokens,
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)

        let starting = Task { await manager.start(job) }
        await tokens.waitUntilEntered()
        // `start(_:)` is now genuinely suspended inside `currentToken()` —
        // exactly the window the bug lived in.
        #expect(manager.state(for: job) == .queued)

        manager.cancel(job)
        #expect(manager.state(for: job) == nil, "cancel should clear the state immediately")

        await tokens.release()
        await starting.value

        #expect(!manager.hasTask(for: job),
                "the task must never be created for a job already cancelled")
        #expect(manager.state(for: job) == nil,
                "start resuming after the cancel must not resurrect the job")
        await manager.shutDown()
    }

    /// `stop()` is what a sign-out calls. It empties `cancelledBeforeStart`
    /// and bumps the fence, so a `start(_:)` that resumes afterwards used to
    /// find no marker, stamp its task with the *new* generation, and run a
    /// transfer for an account that had gone.
    @Test("a stop that lands during the token fetch is not undone by the start that resumes")
    func stopDuringTokenFetchStopsTheTask() async {
        let tokens = GatedTokens()
        let manager = DownloadManager(
            baseURL: unreachableServer,
            tokens: tokens,
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)

        let starting = Task { await manager.start(job) }
        await tokens.waitUntilEntered()
        #expect(manager.state(for: job) == .queued)

        manager.stop()

        await tokens.release()
        await starting.value

        #expect(!manager.hasTask(for: job), "the departed account's download must not start")
        #expect(manager.state(for: job) == nil, "and must not leave a row for the next account")

        // The manager is still usable afterwards: a later start is a new
        // call, and takes the new fence.
        manager.reconfigure(baseURL: unreachableServer, tokens: StubTokens())
        await manager.start(job)
        #expect(manager.hasTask(for: job))
        await manager.shutDown()
    }

    /// A session invalidated during the same window is worse than a cancel:
    /// `downloadTask(with:)` on an invalid session does not fail, it raises an
    /// `NSGenericException`, and nothing in Swift can catch that. Sign-out
    /// lands in this window whenever a download is starting, and a reconnect
    /// used to as well.
    @Test("a shutdown that lands before the task exists fails the job instead of raising")
    func shutDownDuringTokenFetchDoesNotCreateATask() async {
        let tokens = GatedTokens()
        let manager = DownloadManager(
            baseURL: unreachableServer,
            tokens: tokens,
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)

        let starting = Task { await manager.start(job) }
        await tokens.waitUntilEntered()
        await manager.shutDown()
        await tokens.release()
        await starting.value

        #expect(!manager.hasTask(for: job), "no task may be created on an invalidated session")
        #expect(manager.state(for: job)?.isFailure == true,
                "the row must say why, not sit at queued forever")
    }

    /// Reconnecting re-points the one manager rather than replacing it, so the
    /// server and credential a request is built with are the new ones.
    @Test("reconfiguring a manager keeps it usable")
    func reconfigureKeepsTheManager() async {
        // Two addresses from the same unrouted documentation block, so the
        // real task this starts waits rather than failing under the test.
        let manager = DownloadManager(
            baseURL: unreachableServer,
            tokens: StubTokens(),
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
        manager.reconfigure(baseURL: URL(string: "http://192.0.2.2")!, tokens: StubTokens())
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        await manager.start(job)
        #expect(manager.state(for: job) == .queued)
        #expect(manager.request(for: job)?.url?.host() == "192.0.2.2")
        await manager.shutDown()
    }

    /// Sign-out then sign-in, in one process.
    ///
    /// The account's transfers must go, but the session must not: the daemon
    /// keys a background session on its identifier for the whole process, and
    /// invalidating one here made the next one invalid from birth — its first
    /// `downloadTask(with:)` raised an `NSGenericException` no Swift code can
    /// catch, which is what took Build 16 down on launch.
    @Test("stopping for a sign-out leaves the manager able to download again")
    func stopThenReconfigureStillDownloads() async {
        let manager = DownloadManager(
            baseURL: unreachableServer,
            tokens: StubTokens(),
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        await manager.start(job)
        #expect(manager.hasTask(for: job))

        // Sign out: the transfer and its row go.
        manager.stop()
        #expect(!manager.hasTask(for: job))
        #expect(manager.state(for: job) == nil)
        #expect(manager.pending.isEmpty)

        // Sign in as someone else: same manager, same session, new server.
        manager.reconfigure(baseURL: URL(string: "http://192.0.2.2")!, tokens: StubTokens())
        await manager.start(job)
        #expect(manager.state(for: job) == .queued)
        #expect(manager.request(for: job)?.url?.host() == "192.0.2.2")
        await manager.shutDown()
    }

    /// The ordinary case, unchanged: a cancel with a real task in flight still
    /// goes through the task's own `cancel()`.
    @Test("a cancel after the task exists still cancels it directly")
    func cancelAfterTaskExistsIsUnaffected() async {
        let tokens = GatedTokens()
        let manager = DownloadManager(
            baseURL: unreachableServer,
            tokens: tokens,
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)

        await tokens.release()
        await manager.start(job)
        #expect(manager.hasTask(for: job))

        manager.cancel(job)
        #expect(!manager.hasTask(for: job))
        #expect(manager.state(for: job) == nil)
        await manager.shutDown()
    }

    /// A cancel with no `start` ever having been called must not leave a
    /// phantom marker that poisons the *next* job to start.
    @Test("cancelling a job that never started does not affect a later start of it")
    func cancelWithoutStartLeavesNoResidue() async {
        let tokens = GatedTokens()
        await tokens.release()
        let manager = DownloadManager(
            baseURL: unreachableServer,
            tokens: tokens,
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)

        manager.cancel(job)
        await manager.start(job)
        #expect(manager.hasTask(for: job), "a later, real start must not be swallowed by a stale cancel marker")
        await manager.shutDown()
    }
}

/// The fence across a relaunch.
///
/// A task's stamp is kept by the daemon, but the numbers it is checked against
/// lived only in the process: every launch began again at nothing, so a
/// transfer stamped after a sign-out or a cancel-and-restart in the last
/// process — and finished while the app was away — was thrown out the moment
/// the next launch heard of it. The file was deleted by the system, no row
/// appeared, and the book offered "Download" again.
@Suite("The download fence across a relaunch")
@MainActor
struct DownloadFenceTests {
    private func temporary() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "issa-fence-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func manager(books: URL, fenceStore: UserDefaults? = nil) -> DownloadManager {
        DownloadManager(
            baseURL: unreachableServer,
            tokens: StubTokens(),
            identifier: "test.\(UUID().uuidString)",
            fenceStore: fenceStore,
            destinationFor: { job in
                BookContentService.localURL(in: books, bookUUID: job.bookUUID, format: job.format)
            },
        )
    }

    /// Defaults of the test's own, standing for the app's across a relaunch.
    private func defaults() throws -> (UserDefaults, String) {
        let suite = "issa-fence-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    /// What the daemon replays as a session is built: a transfer that
    /// finished while the app was away, stamped as the given description.
    private func deliverFinished(
        _ description: String, to subject: DownloadManager, in root: URL,
    ) async throws {
        let task = await DownloadStubProtocol.finishedTask(.epub)
        task.taskDescription = description
        let arrived = try DownloadStubProtocol.arrivedFile(.epub, in: root)
        subject.urlSession(URLSession.shared, downloadTask: task, didFinishDownloadingTo: arrived)
    }

    /// The fix itself. The last launch signed out and cancelled a download,
    /// and its fence was kept; this launch judges that launch's transfers by
    /// the same numbers — taking the ones started afterwards, and still
    /// refusing the ones those calls stopped.
    @Test("a fence kept by the last launch lets its transfers finish, and still refuses what it stopped")
    func aKeptFenceJudgesTheLastLaunchesTransfers() async throws {
        let root = temporary()
        let (store, suite) = try defaults()
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let books = root.appending(path: "Books", directoryHint: .isDirectory)
        let restarted = DownloadManager.Job(bookUUID: "r", format: .ebook)

        // The last launch: a sign-out, then a download cancelled.
        let last = manager(books: books, fenceStore: store)
        last.stop()
        last.cancel(restarted)
        await last.shutDown()

        let subject = manager(books: books, fenceStore: store)
        var finished: [DownloadManager.Job] = []
        subject.onFinished = { finished.append($0) }
        let afterSignOut = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        let beforeSignOut = DownloadManager.Job(bookUUID: "c", format: .readaloud)

        // The stale ones first: let through, they would publish ahead of the
        // live ones, which is what the exact comparison below would catch.
        try await deliverFinished(DownloadManager.encode(beforeSignOut), to: subject, in: root)
        try await deliverFinished(
            DownloadManager.encode(restarted, generation: 1), to: subject, in: root)
        try await deliverFinished(
            DownloadManager.encode(afterSignOut, generation: 1), to: subject, in: root)
        try await deliverFinished(
            DownloadManager.encode(restarted, generation: 1, epoch: 1), to: subject, in: root)
        await settle { finished.count >= 2 }

        #expect(finished == [afterSignOut, restarted],
                "only the transfers started after the sign-out and the cancel are wanted")
        #expect(subject.state(for: afterSignOut) == .finished)
        #expect(subject.state(for: restarted) == .finished)
        #expect(subject.state(for: beforeSignOut) == nil, "the sign-out stopped this one")
        #expect(!FileManager.default.fileExists(
            atPath: BookContentService.localURL(in: books, bookUUID: "c", format: .readaloud).path))
        await subject.shutDown()
    }

    /// Written on every call that moves it, so a launch that ends without
    /// warning has already kept what the next one needs.
    @Test("every stop and cancel writes the fence down")
    func theFenceIsKeptAsItMoves() async throws {
        let (store, suite) = try defaults()
        defer { store.removePersistentDomain(forName: suite) }
        let subject = manager(books: temporary(), fenceStore: store)
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        #expect(DownloadManager.loadFence(from: store) == nil, "nothing to keep before anything moved it")

        subject.cancel(job)
        #expect(DownloadManager.loadFence(from: store)
            == DownloadManager.Fence(global: 0, perJob: [job: 1], armed: true))
        subject.stop()
        #expect(DownloadManager.loadFence(from: store)
            == DownloadManager.Fence(global: 1, perJob: [:], armed: true))
        await subject.shutDown()
    }

    /// The finding's own trigger. A download removed before the daemon's list
    /// of transfers came back had no task here to stop, so `cancel` could only
    /// advance the fence — and reattaching then re-stamped the transfer with
    /// the advanced number and adopted it: tracked, shown as downloading, and
    /// moved into the place the removal had just emptied when it finished.
    @Test("a job cancelled before the system's transfers are reattached stays cancelled")
    func aCancelledJobIsNotAdoptedBack() async {
        let subject = manager(books: temporary())
        let cancelled = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        let untouched = DownloadManager.Job(bookUUID: "c", format: .ebook)
        subject.cancel(cancelled)

        let stale = URLSession.shared.downloadTask(with: unreachableServer.appending(path: "b"))
        stale.taskDescription = DownloadManager.encode(cancelled)
        let carried = URLSession.shared.downloadTask(with: unreachableServer.appending(path: "c"))
        carried.taskDescription = DownloadManager.encode(untouched)
        subject.adopt([stale, carried])

        #expect(!subject.hasTask(for: cancelled), "the cancelled job was adopted back into life")
        #expect(subject.state(for: cancelled) == nil)
        #expect(stale.state == .canceling || stale.state == .completed, "and its transfer has to stop")
        #expect(subject.hasTask(for: untouched), "a transfer nobody cancelled is still taken on")
        #expect(subject.state(for: untouched)?.isActive == true)
        await subject.shutDown()
    }

    /// Unarmed — the first launch after upgrading — nothing can be judged, so
    /// a transfer the system carried on with is re-stamped as this launch's
    /// own and adopted, and stays live once the fence arms for another job.
    @Test("unarmed, a transfer the system carried on with is taken on as this launch's own")
    func unarmedAdoptionRestamps() async throws {
        let root = temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let books = root.appending(path: "Books", directoryHint: .isDirectory)
        let subject = manager(books: books)
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        var finished: [DownloadManager.Job] = []
        subject.onFinished = { finished.append($0) }

        let carried = await DownloadStubProtocol.finishedTask(.epub)
        carried.taskDescription = DownloadManager.encode(job, generation: 4, epoch: 2)
        subject.adopt([carried])
        #expect(subject.hasTask(for: job))
        #expect(carried.taskDescription == DownloadManager.encode(job))

        subject.cancel(DownloadManager.Job(bookUUID: "other", format: .ebook))
        let arrived = try DownloadStubProtocol.arrivedFile(.epub, in: root)
        subject.urlSession(URLSession.shared, downloadTask: carried, didFinishDownloadingTo: arrived)
        await settle { !finished.isEmpty }

        #expect(finished == [job], "arming for another job stranded an adopted transfer")
        #expect(subject.state(for: job) == .finished)
        await subject.shutDown()
    }

    /// The first launch after upgrading from a build that kept no fence. It
    /// has no record of the numbers the last process reached, so it cannot
    /// tell a stale stamp from a live one — and throwing a finished book away
    /// is the worse of the two mistakes.
    @Test(
        "a transfer finished while the app was away is kept on the first launch after upgrading",
        arguments: [(1, 0), (0, 1), (3, 2)])
    func anUpgradeKeepsWhatFinishedWhileAway(generation: Int, epoch: Int) async throws {
        let root = temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let books = root.appending(path: "Books", directoryHint: .isDirectory)
        let subject = manager(books: books)
        var finished: [DownloadManager.Job] = []
        subject.onFinished = { finished.append($0) }
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)

        // What the daemon replays as the session is built: a transfer the last
        // process stamped after a sign-out, or after a cancel and a restart.
        let task = await DownloadStubProtocol.finishedTask(.epub)
        task.taskDescription = DownloadManager.encode(job, generation: generation, epoch: epoch)
        let arrived = try DownloadStubProtocol.arrivedFile(.epub, in: root)
        subject.urlSession(URLSession.shared, downloadTask: task, didFinishDownloadingTo: arrived)
        await settle { subject.state(for: job) != nil }

        #expect(subject.state(for: job) == .finished, "the finished transfer was thrown away")
        #expect(FileManager.default.fileExists(
            atPath: BookContentService.localURL(in: books, bookUUID: "b", format: .readaloud).path))
        #expect(finished == [job])
        await subject.shutDown()
    }

    /// `cancel` marked the job as pausing so its own cancellation would not
    /// read as a failure, and then advanced the job's epoch — which fences out
    /// exactly that cancellation, so nothing ever consumed the marker. The
    /// same job downloaded again then took the next cancellation it did not
    /// ask for — the system reclaiming the transfer — for a pause, and the row
    /// sat at "downloading" with no task behind it and every control dead.
    @Test("a download cancelled and started again still reports an interruption it did not ask for")
    func aRestartAfterCancelStillReportsInterruption() async {
        let subject = manager(books: temporary())
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        await subject.start(job)
        #expect(subject.hasTask(for: job), "the cancel has to find a live task")

        subject.cancel(job)
        await subject.start(job)
        let restarted = URLSession.shared.downloadTask(with: unreachableServer.appending(path: "file"))
        restarted.taskDescription = subject.liveTaskDescription(for: job)
        subject.urlSession(
            URLSession.shared, downloadTask: restarted,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        await settle { subject.state(for: job)?.fraction == 0.5 }
        #expect(subject.state(for: job)?.fraction == 0.5, "the restarted transfer is under way")

        var failed: [DownloadManager.Job] = []
        subject.onFailed = { failed.append($0) }
        // The system reclaims it: a cancellation nobody here asked for.
        subject.urlSession(
            URLSession.shared, task: restarted,
            didCompleteWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        await settle { subject.state(for: job)?.isFailure == true }

        #expect(subject.state(for: job)?.isFailure == true,
                "swallowed as a pause, the row stays at downloading with nothing behind it")
        #expect(!subject.hasTask(for: job))
        #expect(failed == [job], "an interruption nobody asked for is a failure its caller is told of")
        await subject.shutDown()
    }

    /// The app's own cancel is not a failure: whoever cancelled already knows.
    @Test("a cancel the app asked for is not reported as a failure")
    func aCancelIsNotAFailure() async {
        let subject = manager(books: temporary())
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        var failed: [DownloadManager.Job] = []
        subject.onFailed = { failed.append($0) }
        await subject.start(job)
        let task = URLSession.shared.downloadTask(with: unreachableServer.appending(path: "file"))
        task.taskDescription = subject.liveTaskDescription(for: job)

        subject.cancel(job)
        subject.urlSession(
            URLSession.shared, task: task,
            didCompleteWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        for _ in 0 ..< 5 { await Task.yield() }

        #expect(failed.isEmpty)
        #expect(subject.state(for: job) == nil)
        await subject.shutDown()
    }

    /// R-56. Pause, then the X beside it before the daemon hands the paused
    /// task's resume data back. The cancel cleared the row; the pause's own
    /// callback, arriving after, wrote `.paused` and the resume data straight
    /// back, so the row the reader had just cancelled returned as "Paused",
    /// offering to resume it.
    @Test("a pause's late callback does not bring back a download cancelled after it")
    func aCancelAfterAPauseStaysCancelled() async {
        let subject = manager(books: temporary())
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        await subject.start(job)
        #expect(subject.hasTask(for: job), "the pause has to find a live task")

        subject.pause(job)
        subject.cancel(job)
        #expect(subject.state(for: job) == nil)

        // The real task's cancellation callback, whenever the daemon sends it.
        await settle { subject.pauseCallbacksDelivered > 0 }
        #expect(subject.pauseCallbacksDelivered == 1, "the pause's callback never came")

        #expect(subject.state(for: job) == nil, "the cancelled download came back as \(String(describing: subject.state(for: job)))")
        #expect(!subject.hasResumeData(for: job))
        await subject.shutDown()
    }

    /// R-57. The same pause-then-cancel left the pause's marker behind: the
    /// cancel advanced the epoch, which fences out the paused task's own
    /// cancellation — the only thing that consumed the marker. The next
    /// download of the job then took the system's cancellation of its transfer
    /// for that pause, and froze at "downloading" with no task behind it.
    @Test("a download paused, cancelled and started again still reports an interruption it did not ask for")
    func aRestartAfterPauseAndCancelStillReportsInterruption() async {
        let subject = manager(books: temporary())
        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        await subject.start(job)
        #expect(subject.hasTask(for: job), "the pause has to find a live task")

        subject.pause(job)
        subject.cancel(job)
        await settle { subject.pauseCallbacksDelivered > 0 }

        await subject.start(job)
        let restarted = URLSession.shared.downloadTask(with: unreachableServer.appending(path: "file"))
        restarted.taskDescription = subject.liveTaskDescription(for: job)
        subject.urlSession(
            URLSession.shared, downloadTask: restarted,
            didWriteData: 512, totalBytesWritten: 512, totalBytesExpectedToWrite: 1_024)
        await settle { subject.state(for: job)?.fraction == 0.5 }
        #expect(subject.state(for: job)?.fraction == 0.5, "the restarted transfer is under way")

        // The system reclaims it: a cancellation nobody here asked for.
        subject.urlSession(
            URLSession.shared, task: restarted,
            didCompleteWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        await settle { subject.state(for: job)?.isFailure == true }

        #expect(subject.state(for: job)?.isFailure == true,
                "swallowed as the old pause, the row stays at downloading with nothing behind it")
        await subject.shutDown()
    }
}

/// Stands in for the system's answer to a remake's pause: the test says
/// when it comes, and with what.
private actor ResumeDataGate {
    private var held: CheckedContinuation<Data?, Never>?
    private var holding: CheckedContinuation<Void, Never>?

    func hold() async -> Data? {
        await withCheckedContinuation { continuation in
            held = continuation
            holding?.resume()
            holding = nil
        }
    }

    /// Returns once `hold()` is waiting.
    func waitUntilHeld() async {
        guard held == nil else { return }
        await withCheckedContinuation { holding = $0 }
    }

    func release(_ data: Data?) {
        held?.resume(returning: data)
        held = nil
    }
}

/// A server that sends the first tenth of a 1,000-byte file and then goes
/// quiet, and answers a request for the rest from where it asks. Each test
/// asks its own host, whose requests' ranges are kept for it to read.
final class PartialStubProtocol: URLProtocol, @unchecked Sendable {
    private static let asked = OSAllocatedUnfairLock(initialState: [String: [String?]]())

    static func ranges(asked host: String) -> [String?] {
        asked.withLock { $0[host] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host() else { return }
        let range = request.value(forHTTPHeaderField: "Range")
        Self.asked.withLock { $0[host, default: []].append(range) }
        var headers = [
            "Content-Type": "application/epub+zip", "Accept-Ranges": "bytes", "ETag": "\"partial\"",
            "Last-Modified": "Wed, 02 Dec 2026 10:00:00 GMT",
        ]
        if range == nil {
            headers["Content-Length"] = "1000"
        } else {
            headers["Content-Length"] = "900"
            headers["Content-Range"] = "bytes 100-999/1000"
        }
        let response = HTTPURLResponse(
            url: url, statusCode: range == nil ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 0x2A, count: 100))
    }

    override func stopLoading() {}
}

/// `remake(_:)`: a transfer stopped with its resume data and made again from
/// it, for the Watch, whose transfers made in the background, or in the
/// iPhone's session while it was discretionary, wait for the charger. It
/// replaced a launch-time remake that threw away bytes, could lose a book in
/// its cancel-then-start window, and started again a book removed meanwhile.
@Suite("Making a transfer again")
@MainActor
struct DownloadRemakeTests {
    private func manager(tokens: any TokenProviding = StubTokens()) -> DownloadManager {
        DownloadManager(
            baseURL: unreachableServer,
            tokens: tokens,
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
    }

    /// Progress for the transfer under way, as the session would report it.
    private func arrive(_ written: Int64, of total: Int64, for job: DownloadManager.Job, in subject: DownloadManager) async {
        let task = URLSession.shared.downloadTask(with: unreachableServer.appending(path: "file"))
        task.taskDescription = subject.liveTaskDescription(for: job)
        subject.urlSession(
            URLSession.shared, downloadTask: task,
            didWriteData: written, totalBytesWritten: written, totalBytesExpectedToWrite: total)
        await settle { subject.state(for: job)?.fraction == Double(written) / Double(total) }
    }

    /// The finding's own case: a transfer with bytes, made again, starts
    /// from them. Through a real session, with a server that answers a
    /// range, so what is asserted is what the library is asked for.
    @Test("a transfer made again carries on from what it had received")
    func theBytesAreKept() async throws {
        let host = "partial-\(UUID().uuidString.lowercased()).download.test"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PartialStubProtocol.self]
        let subject = DownloadManager(
            baseURL: try #require(URL(string: "http://\(host)")),
            tokens: StubTokens(),
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            sessionConfiguration: configuration,
            destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
        )
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        await settle { subject.state(for: job)?.fraction == 0.1 }
        let received = DownloadManager.State.downloading(fractionCompleted: 0.1, bytesWritten: 100, totalBytes: 1_000)
        #expect(subject.state(for: job) == received)

        #expect(await subject.remake(job), "no new transfer was made")
        #expect(subject.hasTask(for: job))
        #expect(!subject.hasResumeData(for: job), "the new transfer was not made from the old one's data")
        #expect(subject.state(for: job) == received, "drawn as starting again from nothing")
        await settle { PartialStubProtocol.ranges(asked: host).count == 2 }
        #expect(PartialStubProtocol.ranges(asked: host) == [nil, "bytes=100-"], "the whole file was asked for again")
        await subject.shutDown()
    }

    /// The iPhone removes the book while the old transfer lets go. Started
    /// anyway, it downloaded a book nobody wanted, and in the Watch's case
    /// one the iPhone had just taken off it.
    @Test("a cancel while the old transfer lets go wins: nothing is started")
    func aCancelMeanwhileWins() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        let gate = ResumeDataGate()
        subject.pauseForResumeData = { task in
            task.cancel()
            return await gate.hold()
        }

        let remaking = Task { await subject.remake(job) }
        await gate.waitUntilHeld()
        subject.cancel(job)
        await gate.release(Data("resume".utf8))

        #expect(await remaking.value == false)
        #expect(!subject.hasTask(for: job), "a transfer was made for a book removed meanwhile")
        #expect(subject.state(for: job) == nil)
        #expect(!subject.hasResumeData(for: job))
        await subject.shutDown()
    }

    /// A stop is a sign-out: the same, for every job.
    @Test("a stop while the old transfer lets go wins as well")
    func aStopMeanwhileWins() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        let gate = ResumeDataGate()
        subject.pauseForResumeData = { task in
            task.cancel()
            return await gate.hold()
        }

        let remaking = Task { await subject.remake(job) }
        await gate.waitUntilHeld()
        subject.stop()
        await gate.release(nil)

        #expect(await remaking.value == false)
        #expect(!subject.hasTask(for: job))
        #expect(subject.state(for: job) == nil)
        await subject.shutDown()
    }

    /// Removed and added again on the iPhone while the old transfer lets go.
    /// The new start is the iPhone's word and makes the transfer; the remake
    /// is over. Taken back by the remake, the new start was stopped by its
    /// fence, and the book resumed from what the removal had thrown away.
    @Test("a book removed and asked for again while the old transfer lets go is the new start's")
    func aCancelAndAStartMeanwhileAreTheNewStarts() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        let gate = ResumeDataGate()
        subject.pauseForResumeData = { task in
            task.cancel()
            return await gate.hold()
        }

        let remaking = Task { await subject.remake(job) }
        await gate.waitUntilHeld()
        subject.cancel(job)
        let tokens = GatedTokens()
        subject.reconfigure(baseURL: unreachableServer, tokens: tokens)
        let again = Task { await subject.start(job) }
        await tokens.waitUntilEntered()
        await gate.release(nil)
        await tokens.release()
        let remade = await remaking.value
        await again.value

        #expect(remade == false, "the remake took the job back from the start that followed the removal")
        #expect(subject.hasTask(for: job))
        #expect(subject.state(for: job) == .queued)
        await subject.shutDown()
    }

    /// The wearer's Pause, pressed in the same moment: the book stays paused,
    /// with what had arrived kept for Resume.
    @Test("a pause while the old transfer lets go leaves the job paused, with its resume data")
    func aPauseMeanwhileKeepsTheData() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        await arrive(512, of: 1_024, for: job, in: subject)
        let gate = ResumeDataGate()
        subject.pauseForResumeData = { task in
            task.cancel()
            return await gate.hold()
        }

        let remaking = Task { await subject.remake(job) }
        await gate.waitUntilHeld()
        subject.pause(job)
        #expect(subject.state(for: job) == .paused(fractionCompleted: 0.5))
        await gate.release(Data("resume".utf8))

        #expect(await remaking.value == false)
        #expect(subject.state(for: job) == .paused(fractionCompleted: 0.5), "the pause was undone")
        #expect(!subject.hasTask(for: job))
        #expect(subject.hasResumeData(for: job), "Resume would start from nothing")
        await subject.shutDown()
    }

    /// Asked again meanwhile, as the Watch's own Download or the iPhone's set
    /// arriving again would: one transfer, the remake's.
    @Test("a start while the old transfer lets go is left to the remake")
    func aStartMeanwhileIsTheRemakes() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        let gate = ResumeDataGate()
        subject.pauseForResumeData = { task in
            task.cancel()
            return await gate.hold()
        }

        let remaking = Task { await subject.remake(job) }
        await gate.waitUntilHeld()
        await subject.start(job)
        await gate.release(nil)

        #expect(await remaking.value)
        #expect(subject.hasTask(for: job))
        #expect(subject.state(for: job) == .queued)
        await subject.shutDown()
    }

    /// The old transfer's own cancellation reported after the new transfer
    /// exists. Let through, it took the new transfer's handle away, and the
    /// row could no longer be paused.
    @Test("the old transfer's late cancellation does not touch the new one")
    func theOldTransferIsFencedOut() async {
        let subject = manager()
        let job = DownloadManager.Job(bookUUID: "b", format: .readaloud)
        await subject.start(job)
        let old = subject.liveTaskDescription(for: job)
        subject.pauseForResumeData = { task in
            task.cancel()
            return nil
        }

        #expect(await subject.remake(job))
        let stale = URLSession.shared.downloadTask(with: unreachableServer.appending(path: "file"))
        stale.taskDescription = old
        subject.urlSession(
            URLSession.shared, task: stale,
            didCompleteWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        for _ in 0 ..< 5 { await Task.yield() }

        #expect(subject.hasTask(for: job), "the new transfer's handle went with the old one")
        #expect(subject.state(for: job) == .queued)
        #expect(subject.liveTaskDescription(for: job) != old)
        await subject.shutDown()
    }

    /// Nothing to make again: never asked for, still waiting for its token,
    /// paused by the wearer, or failed. Each is left exactly as it was.
    @Test("a job with no transfer under way is not made again")
    func noTransferNoRemake() async {
        let tokens = GatedTokens()
        let subject = manager(tokens: tokens)
        let never = DownloadManager.Job(bookUUID: "never", format: .readaloud)
        #expect(await subject.remake(never) == false)
        #expect(subject.state(for: never) == nil)

        let starting = DownloadManager.Job(bookUUID: "starting", format: .readaloud)
        let start = Task { await subject.start(starting) }
        await tokens.waitUntilEntered()
        #expect(await subject.remake(starting) == false, "made again before it was made")
        #expect(subject.state(for: starting) == .queued)
        await tokens.release()
        await start.value
        #expect(subject.hasTask(for: starting))

        let paused = DownloadManager.Job(bookUUID: "paused", format: .readaloud)
        await subject.start(paused)
        subject.pause(paused)
        await settle { subject.pauseCallbacksDelivered > 0 }
        #expect(await subject.remake(paused) == false)
        #expect(subject.state(for: paused) == .paused(fractionCompleted: 0))
        await subject.shutDown()
    }
}

/// "Download over Wi-Fi only" on a metered connection, and the size of what
/// is downloaded.
///
/// The app's refusal let a book of 20 MB or less through on mobile data, and
/// the transfer, made with `allowsCellularAccess = !wifiOnly`, then waited
/// for Wi-Fi: the reader looked at "Starting…" for as long as they stayed on
/// cellular. The two now ask one rule, `holdsForWiFi`, and what the reader
/// did not ask for themselves — the hidden copies for Ask across a series,
/// the Watch's books — still waits whatever its size.
///
/// `.serialized`: `wifiOnly` writes the preference into
/// `UserDefaults.standard`, and each test puts it back. Real transfers on a
/// background session of the test's own, against an address no request
/// reaches, so each waits and its request can be read.
@Suite("Wi-Fi only and the size of a download", .serialized)
@MainActor
struct DownloadWiFiOnlyTests {
    static let wifiOnlyKey = "issa.downloads.wifiOnly"

    /// A manager under Wi-Fi only (or not), and the preference as it was.
    @MainActor
    struct Rig {
        let manager: DownloadManager
        let wifiOnlyWas: Any?

        init(wifiOnly: Bool) {
            wifiOnlyWas = UserDefaults.standard.object(forKey: DownloadWiFiOnlyTests.wifiOnlyKey)
            manager = DownloadManager(
                baseURL: unreachableServer,
                tokens: StubTokens(),
                identifier: "test.\(UUID().uuidString)",
                fenceStore: nil,
                destinationFor: { _ in URL(fileURLWithPath: "/dev/null") },
            )
            manager.wifiOnly = wifiOnly
        }

        func tearDown() async {
            await manager.shutDown()
            if let wifiOnlyWas {
                UserDefaults.standard.set(wifiOnlyWas, forKey: DownloadWiFiOnlyTests.wifiOnlyKey)
            } else {
                UserDefaults.standard.removeObject(forKey: DownloadWiFiOnlyTests.wifiOnlyKey)
            }
        }

        /// Whether the transfer `start` made for `job` may use cellular.
        func allowsCellular(_ job: DownloadManager.Job) -> Bool? {
            manager.request(for: job)?.allowsCellularAccess
        }
    }

    static func job(_ name: String) -> DownloadManager.Job {
        DownloadManager.Job(bookUUID: name, format: .readaloud)
    }

    /// Each size, and whether the reader's own download of it goes onto a
    /// metered connection under Wi-Fi only. 20,000,000 bytes exactly goes, as
    /// it did under the refusal's `> 20_000_000`; zero and unknown do not.
    static let sizes: [(bytes: Int64?, goes: Bool)] = [
        (nil, false), (-1, false), (0, false), (1, true), (4_000_000, true),
        (20_000_000, true), (20_000_001, false), (25_000_000, false),
    ]

    @Test("the rule: under Wi-Fi only, the reader's own book of 20 MB or less goes, and nothing else")
    func theRule() {
        #expect(DownloadManager.meteredAllowance == 20_000_000)
        for (bytes, goes) in Self.sizes {
            let size = bytes.map(String.init) ?? "unknown"
            #expect(DownloadManager.holdsForWiFi(wifiOnly: true, expectedBytes: bytes, readersOwn: true) == !goes,
                    "the reader's own, \(size) bytes")
            #expect(DownloadManager.holdsForWiFi(wifiOnly: true, expectedBytes: bytes, readersOwn: false),
                    "fetched for the reader, \(size) bytes: held whatever its size")
            #expect(!DownloadManager.holdsForWiFi(wifiOnly: false, expectedBytes: bytes, readersOwn: true),
                    "the switch off holds nothing: the reader's own, \(size) bytes")
            #expect(!DownloadManager.holdsForWiFi(wifiOnly: false, expectedBytes: bytes, readersOwn: false),
                    "the switch off holds nothing: fetched for the reader, \(size) bytes")
        }
    }

    @Test("a manager asks the rule under its own switch")
    func theManagersSwitch() async {
        let rig = Rig(wifiOnly: true)
        #expect(!rig.manager.holdsForWiFi(expectedBytes: 4_000_000, readersOwn: true))
        #expect(rig.manager.holdsForWiFi(expectedBytes: 4_000_000, readersOwn: false))
        rig.manager.wifiOnly = false
        #expect(!rig.manager.holdsForWiFi(expectedBytes: 4_000_000, readersOwn: false))
        await rig.tearDown()
    }

    /// The bug itself: let through by the refusal, barred by the transfer.
    @Test("under Wi-Fi only, the reader's own small book may use cellular")
    func theReadersSmallBookMayUseCellular() async {
        let rig = Rig(wifiOnly: true)
        let small = Self.job("small")
        await rig.manager.start(small, expectedBytes: 4_000_000, readersOwn: true)
        #expect(rig.manager.state(for: small) == .queued)
        #expect(rig.allowsCellular(small) == true, "the small book the refusal let through waited for Wi-Fi")
        #expect(!rig.manager.isHeldOffCellular(small))
        await rig.tearDown()
    }

    /// The hidden series copy starts with its size and nothing else; the
    /// Watch with neither. Keyed on size alone, both would go onto cellular.
    @Test("under Wi-Fi only, what the reader did not ask for stays off cellular, whatever its size")
    func notTheReadersOwnStaysOffCellular() async {
        let rig = Rig(wifiOnly: true)
        let series = Self.job("series")
        let watch = Self.job("watch")
        await rig.manager.start(series, expectedBytes: 4_000_000)
        await rig.manager.start(watch)
        #expect(rig.allowsCellular(series) == false, "the hidden series copy went onto cellular")
        #expect(rig.allowsCellular(watch) == false, "the Watch's book went onto cellular")
        #expect(rig.manager.isHeldOffCellular(series))
        #expect(rig.manager.isHeldOffCellular(watch))
        await rig.tearDown()
    }

    @Test("under Wi-Fi only, the reader's own book of unknown size or over 20 MB stays off cellular")
    func theReadersLargeBookStaysOffCellular() async {
        let rig = Rig(wifiOnly: true)
        let unknown = Self.job("unknown")
        let large = Self.job("large")
        await rig.manager.start(unknown, readersOwn: true)
        await rig.manager.start(large, expectedBytes: 25_000_000, readersOwn: true)
        #expect(rig.allowsCellular(unknown) == false, "a size the server did not state is not a small one")
        #expect(rig.allowsCellular(large) == false)
        await rig.tearDown()
    }

    /// The control: with the switch off, everything may use cellular, as
    /// before.
    @Test("with Wi-Fi only off, every transfer may use cellular")
    func switchOffAllowsEverything() async {
        let rig = Rig(wifiOnly: false)
        let series = Self.job("series")
        let large = Self.job("large")
        await rig.manager.start(series, expectedBytes: 4_000_000)
        await rig.manager.start(large, expectedBytes: 25_000_000, readersOwn: true)
        #expect(rig.allowsCellular(series) == true)
        #expect(rig.allowsCellular(large) == true)
        #expect(!rig.manager.isHeldOffCellular(series))
        await rig.tearDown()
    }

    @Test("a job with no transfer is not held off cellular")
    func noTransferIsNotHeld() async {
        let rig = Rig(wifiOnly: true)
        #expect(!rig.manager.isHeldOffCellular(Self.job("never")))
        await rig.tearDown()
    }

    /// What an older build left in the field, and what the app does when the
    /// reader asks again: cancelled and started afresh, the new transfer may
    /// use cellular.
    @Test("a transfer held off cellular, cancelled and started again as the reader's own, may use cellular")
    func aHeldTransferMadeAgainMayUseCellular() async {
        let rig = Rig(wifiOnly: true)
        let job = Self.job("stuck")
        await rig.manager.start(job, expectedBytes: 4_000_000)
        #expect(rig.manager.isHeldOffCellular(job))

        // Asked again without the cancel, `start` finds it under way.
        await rig.manager.start(job, expectedBytes: 4_000_000, readersOwn: true)
        #expect(rig.allowsCellular(job) == false, "a second start replaced a transfer under way")

        rig.manager.cancel(job)
        await rig.manager.start(job, expectedBytes: 4_000_000, readersOwn: true)
        #expect(rig.manager.state(for: job) == .queued)
        #expect(rig.allowsCellular(job) == true)
        #expect(!rig.manager.isHeldOffCellular(job))
        await rig.tearDown()
    }
}
