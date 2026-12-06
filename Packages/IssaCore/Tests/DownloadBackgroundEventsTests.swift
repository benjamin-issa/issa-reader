import Foundation
import Testing

@testable import IssaCore

/// An app woken because a transfer finished has to stay awake until the
/// session has handed over everything it held, and no longer. On the Watch the
/// system takes the return of the code it woke as "done": return early and a
/// finished book is left in the system's staging folder; never return and the
/// app is killed for overrunning.
@Suite("Waiting for a background session's events")
@MainActor
struct DownloadBackgroundEventsTests {
    func manager(books: URL? = nil) -> DownloadManager {
        DownloadManager(
            baseURL: unreachableServer,
            tokens: EventsTokens(),
            identifier: "test.\(UUID().uuidString)",
            fenceStore: nil,
            destinationFor: { job in
                guard let books else { return URL(fileURLWithPath: "/dev/null") }
                return BookContentService.localURL(in: books, bookUUID: job.bookUUID, format: job.format)
            },
        )
    }

    /// A wait, running, and whether it has returned.
    final class Wait: Sendable {
        let task: Task<Void, Never>
        private let done: SetOnceFlag

        @MainActor
        init(on manager: DownloadManager) {
            let done = SetOnceFlag()
            self.done = done
            task = Task { @MainActor in
                await manager.finishBackgroundEvents()
                done.set()
            }
        }

        var isDone: Bool { done.isSet }
    }

    @Test("a wait ends when the session says it has delivered everything")
    func waitEndsOnTheReport() async {
        let manager = manager()
        let wait = Wait(on: manager)
        await settle { manager.backgroundEventsWaiterCount == 1 }
        #expect(manager.backgroundEventsWaiterCount == 1)
        #expect(!wait.isDone, "returned before the session had reported")

        manager.backgroundEventsDidFinish()
        await settle { wait.isDone }
        #expect(wait.isDone)
        #expect(manager.backgroundEventsWaiterCount == 0)
        await manager.shutDown()
    }

    /// The order a relaunch can produce: the manager is built, the session
    /// replays its events and reports, and only then does the woken code get
    /// as far as waiting. It must not wait for a report that has been made.
    @Test("a report made before anyone waited ends the next wait at once")
    func anEarlyReportIsKept() async {
        let manager = manager()
        manager.backgroundEventsDidFinish()
        let wait = Wait(on: manager)
        await settle { wait.isDone }
        #expect(wait.isDone, "waited for a report the session had already made")
        #expect(manager.backgroundEventsWaiterCount == 0)
        await manager.shutDown()
    }

    /// One report is one launch's. The next launch's wait is for the next.
    @Test("a kept report is spent by the wait it ends")
    func aKeptReportIsSpentOnce() async {
        let manager = manager()
        manager.backgroundEventsDidFinish()
        manager.backgroundEventsDidFinish()
        let first = Wait(on: manager)
        await settle { first.isDone }
        #expect(first.isDone)

        let second = Wait(on: manager)
        await settle { manager.backgroundEventsWaiterCount == 1 }
        #expect(!second.isDone, "a report from an earlier launch ended this one's wait")
        manager.backgroundEventsDidFinish()
        await settle { second.isDone }
        #expect(second.isDone)
        await manager.shutDown()
    }

    /// A report nobody waited on belongs to the launch that made it. Hours
    /// later, another launch's wait has to hear that launch's own report, or
    /// the app says it is done before its transfers have been handed over.
    @Test("a report from long ago does not end a later wait")
    func anOldReportIsNotBelieved() async {
        let manager = manager()
        let start = ContinuousClock.now
        manager.backgroundEventsClock = { start }
        manager.backgroundEventsDidFinish()
        manager.backgroundEventsClock = { start + .seconds(3600) }

        let wait = Wait(on: manager)
        await settle { manager.backgroundEventsWaiterCount == 1 }
        #expect(manager.backgroundEventsWaiterCount == 1)
        #expect(!wait.isDone, "a report an hour old ended this launch's wait")

        manager.backgroundEventsDidFinish()
        await settle { wait.isDone }
        #expect(wait.isDone)
        await manager.shutDown()
    }

    /// At the edge of how long a report stands, it still does.
    @Test("a report made moments ago still ends the wait that follows it")
    func aRecentReportIsBelieved() async {
        let manager = manager()
        let start = ContinuousClock.now
        manager.backgroundEventsClock = { start }
        manager.backgroundEventsDidFinish()
        let lifetime = manager.backgroundEventsReportLifetime
        manager.backgroundEventsClock = { start + lifetime }

        let wait = Wait(on: manager)
        await settle { wait.isDone }
        #expect(wait.isDone)
        await manager.shutDown()
    }

    @Test("one report ends every wait there is")
    func everyWaiterIsResumed() async {
        let manager = manager()
        let waits = [Wait(on: manager), Wait(on: manager), Wait(on: manager)]
        await settle { manager.backgroundEventsWaiterCount == 3 }
        #expect(manager.backgroundEventsWaiterCount == 3)
        manager.backgroundEventsDidFinish()
        await settle { waits.allSatisfy { $0.isDone } }
        let allDone = waits.allSatisfy { $0.isDone }
        #expect(allDone)
        await manager.shutDown()
    }

    /// How the system says the time it allowed is up: it cancels the task.
    @Test("a wait that is cancelled returns, and leaves the others waiting")
    func cancellationEndsAWait() async {
        let manager = manager()
        let cancelled = Wait(on: manager)
        let other = Wait(on: manager)
        await settle { manager.backgroundEventsWaiterCount == 2 }
        cancelled.task.cancel()
        await settle { cancelled.isDone }
        #expect(cancelled.isDone)
        #expect(!other.isDone)
        #expect(manager.backgroundEventsWaiterCount == 1)
        // And a wait begun by a task already cancelled never waits at all.
        let late = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await manager.finishBackgroundEvents()
        }
        await late.value
        #expect(manager.backgroundEventsWaiterCount == 1)

        manager.backgroundEventsDidFinish()
        await settle { other.isDone }
        #expect(other.isDone)
        await manager.shutDown()
    }

    @Test("the session's own callback is that report")
    func theDelegateCallbackReports() async {
        let manager = manager()
        let wait = Wait(on: manager)
        await settle { manager.backgroundEventsWaiterCount == 1 }
        // From off the main actor, as the session calls it.
        await Task.detached { manager.urlSessionDidFinishEvents(forBackgroundURLSession: .shared) }.value
        await settle { wait.isDone }
        #expect(wait.isDone)
        await manager.shutDown()
    }

    /// What the wait is for. The session calls its delegate for each finished
    /// transfer and then, last, to say it is done; all of it reaches the
    /// actor in that order. So when the wait returns the book is in place,
    /// its state says so, and `onFinished` has run.
    @Test("when the wait returns, the transfers before the report have finished")
    func theReportComesAfterTheTransfers() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "issa-background-events-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let books = root.appending(path: "Books", directoryHint: .isDirectory)
        let manager = manager(books: books)
        let finished = SetOnceFlag()
        manager.onFinished = { _ in finished.set() }

        let job = DownloadManager.Job(bookUUID: "b", format: .ebook)
        let task = await DownloadStubProtocol.finishedTask(.epub)
        let arrived = try DownloadStubProtocol.arrivedFile(.epub, in: root)
        let response = task.response

        let wait = Wait(on: manager)
        await settle { manager.backgroundEventsWaiterCount == 1 }
        // One after the other on one thread that is not the main one, as the
        // session's delegate queue would.
        await Task.detached {
            manager.finishDownload(job: job, location: arrived, response: response)
            manager.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        }.value
        await wait.task.value
        #expect(manager.state(for: job) == .finished)
        #expect(finished.isSet)
        #expect(FileManager.default.fileExists(
            atPath: BookContentService.localURL(in: books, bookUUID: "b", format: .ebook).path))
        await manager.shutDown()
    }
}

private struct EventsTokens: TokenProviding {
    func currentToken() async -> String? { "test-token" }
    func invalidate() async {}
}

/// A flag one task sets and another reads.
final class SetOnceFlag: Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
