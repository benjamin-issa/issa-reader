import Foundation
import Synchronization

/// A copy of the search model's files held by the platform's store, tried
/// before the model's own download.
///
/// The store is only a way of fetching the files. `CoreMLEmbeddingModel` copies
/// them out, holds them to the same sizes and SHA-256 digests as a download,
/// and then asks for the store's copy to be dropped, so the model is kept once
/// and is read from one place whichever way it arrived.
///
/// Every method may fail or never return: the store's delivery is not under
/// this app's control. The caller bounds each one and falls back to the
/// download.
public protocol EmbeddingModelPackSource: Sendable {
    /// Fetches the pack if it is not already on the device, calling `progress`
    /// with 0 to 1 as it arrives. Returns once every file can be read.
    func makeAvailable(progress: @escaping @Sendable (Double) -> Void) async throws

    /// Where one of the model's files is, by its path within the model's
    /// folder. Only meaningful after `makeAvailable` has returned.
    func url(forRelativePath relativePath: String) async throws -> URL

    /// Stops a fetch that is still running and frees the pack's storage. Safe
    /// to call when there is nothing to drop.
    func discard() async
}

/// Runs work that may never finish, giving up when it has shown no sign of
/// life for too long.
enum StallGuard {
    /// The operation went `timeout` without finishing or calling its heartbeat.
    struct Stalled: Error {}

    /// Returns `operation`'s result, or throws `Stalled` once `timeout` has
    /// passed since it began or last called `heartbeat`.
    ///
    /// The caller is released at once on a stall or on cancellation, without
    /// waiting for the operation to stop. That is the point: a task group
    /// would wait for a child that ignores cancellation, and the call this
    /// guards is one that has been seen to hang.
    static func run<T: Sendable>(
        timeout: Duration,
        operation: @escaping @Sendable (_ heartbeat: @escaping @Sendable () -> Void) async throws -> T,
    ) async throws -> T {
        let race = Race<T>(timeout: timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.begin(continuation, operation: operation)
            }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }

    private final class Race<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T, any Error>?
            /// Set by the first `finish`. Kept for a `begin` that comes after
            /// it, which is what a caller cancelled before it started sees.
            var outcome: Result<T, any Error>?
            var lastBeat: ContinuousClock.Instant = .now
            var work: Task<Void, Never>?
            var watchdog: Task<Void, Never>?
        }

        private let state = Mutex(State())
        private let timeout: Duration

        init(timeout: Duration) {
            self.timeout = timeout
        }

        func begin(
            _ continuation: CheckedContinuation<T, any Error>,
            operation: @escaping @Sendable (@escaping @Sendable () -> Void) async throws -> T,
        ) {
            let early: Result<T, any Error>? = state.withLock { state in
                if let outcome = state.outcome { return outcome }
                state.continuation = continuation
                state.lastBeat = .now
                return nil
            }
            if let early {
                continuation.resume(with: early)
                return
            }

            let work = Task { [self] in
                let result: Result<T, any Error>
                do {
                    result = .success(try await operation { [self] in beat() })
                } catch {
                    result = .failure(error)
                }
                finish(result)
            }
            // Often enough that a stall is noticed within a quarter of the
            // timeout, and never slower than once a second.
            let tick = min(timeout / 4, .seconds(1))
            let watchdog = Task { [self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: tick)
                    switch standing() {
                    case .finished: return
                    case .stalled:
                        finish(.failure(Stalled()))
                        return
                    case .alive: continue
                    }
                }
            }
            let alreadyFinished = state.withLock { state in
                if state.outcome != nil { return true }
                state.work = work
                state.watchdog = watchdog
                return false
            }
            if alreadyFinished {
                work.cancel()
                watchdog.cancel()
            }
        }

        func finish(_ result: Result<T, any Error>) {
            let taken = state.withLock { state -> (CheckedContinuation<T, any Error>?, Task<Void, Never>?, Task<Void, Never>?)? in
                guard state.outcome == nil else { return nil }
                state.outcome = result
                let continuation = state.continuation
                state.continuation = nil
                return (continuation, state.work, state.watchdog)
            }
            guard let taken else { return }
            taken.1?.cancel()
            taken.2?.cancel()
            taken.0?.resume(with: result)
        }

        private func beat() {
            state.withLock { $0.lastBeat = .now }
        }

        private enum Standing { case alive, stalled, finished }

        private func standing() -> Standing {
            state.withLock { state in
                if state.outcome != nil { return .finished }
                return ContinuousClock.now - state.lastBeat > timeout ? .stalled : .alive
            }
        }
    }
}
