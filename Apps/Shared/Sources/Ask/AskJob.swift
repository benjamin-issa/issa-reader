#if !os(tvOS)
import Foundation
import IssaAsk
import Observation

/// One question about one book, and everything the sheet draws from it.
///
/// It outlives the sheet on purpose. A first question about a long book on a
/// phone can take half a minute, and a reader who closes the sheet to carry on
/// reading — or leaves the app altogether — should come back to an answer
/// rather than to a blank field. So the job belongs to `AskCoordinator`, which
/// lives above the reader, and the sheet is only a view of it.
@Observable
@MainActor
final class AskJob {
    /// Where the job has got to. `working` carries the phase so the sheet can
    /// say "Reading what you've read…" rather than showing a bare spinner for
    /// eight seconds.
    enum State {
        case working(AskPhase)
        case answered(AskAnswer)
        case failed(AskFailure)

        var isWorking: Bool {
            if case .working = self { return true }
            return false
        }

        var isAnswered: Bool {
            if case .answered = self { return true }
            return false
        }
    }

    let bookUUID: String
    let question: String
    /// What the notification calls the book, when the answer finishes with
    /// nobody looking at it.
    ///
    /// Carried by value beside the boundary and for the same reason: the job
    /// outlives the reader screen, and `AppModel.readerDidClose` evicts the
    /// `ReaderModel` this came from the moment the screen goes away.
    let bookTitle: String?
    /// The boundary the answer was actually bounded by, captured when the
    /// question was asked. The footer names this and not wherever the reader
    /// has turned to since.
    let boundary: ReadingBoundary
    /// Where the reader asked for this question to be answered: on the device,
    /// or on Apple's servers. "Try again" asks the same place.
    let answerer: AskAnswerer
    /// Where the answer on screen actually came from. Differs from `answerer`
    /// only when Apple's servers could not be reached and the device answered
    /// instead — which the sheet says, because the reader chose otherwise.
    var answeredBy: AskAnswerer

    var state: State = .working(.thinking)
    /// The answer so far, already stripped of a half-typed `Sources:` line.
    var partial = ""
    /// Whether the reader has been promised a notification about this answer.
    ///
    /// Named for what it means rather than for the one thing that used to set
    /// it. Closing the sheet on a running question is one way to stop watching
    /// it; leaving the app altogether is the other, and while this was called
    /// `wasDismissedWhileWorking` only the first set it — so backgrounding with
    /// the sheet open held the process awake for up to thirty seconds of
    /// inference and then logged "ask job finished quietly".
    var owesNotification = false
    /// Whether iOS ended this rather than the reader.
    ///
    /// The difference decides whether the job survives its own cancellation. A
    /// reader who tapped Cancel wants it gone. A reader whose app was suspended
    /// mid-answer has to be told that is what happened, and the sentence is
    /// already written — `AskFailure.backgroundExpired`.
    var wasExpired = false

    /// The pipeline, so `cancel` has something to cancel.
    var task: Task<Void, Never>?

    init(
        bookUUID: String,
        question: String,
        boundary: ReadingBoundary,
        bookTitle: String? = nil,
        answerer: AskAnswerer = .device,
    ) {
        self.bookUUID = bookUUID
        self.question = question
        self.boundary = boundary
        self.bookTitle = bookTitle
        self.answerer = answerer
        self.answeredBy = answerer
    }

    /// Why the device answered a question the reader sent to Apple's servers.
    enum Fallback: Equatable {
        /// The servers could not be reached, or sent nothing in time.
        case unreachable
        /// The servers' guardrails stopped the answer. They cannot be relaxed
        /// for fiction the way the on-device model's can, so the device usually
        /// answers what the servers would not.
        case declined
    }

    /// Set when the device answered instead of Apple's servers, and why.
    var fallback: Fallback?

    /// The model a reader's own provider was asked with, for the pill.
    var providerModelName: String?

    /// Whether the provider was asked through the reader's ChatGPT sign-in,
    /// not a key, so a failure is worded for a sign-in and a plan.
    var usesChatGPTPlan = false

    /// Whether the device answered a question the reader sent to Apple's servers.
    var fellBackToDevice: Bool { answerer == .cloud && answeredBy == .device }

    /// What the status line says while the answer is being worked out.
    ///
    /// Two sentences for four phases, because the reader does not care which
    /// index is being built — they care whether the app is reading or thinking.
    var phaseLine: String? {
        guard case let .working(phase) = state else { return nil }
        switch phase {
        case .preparingIndex, .retrieving: return "Reading what you've read…"
        case .thinking, .answering: return "Thinking…"
        }
    }
}
#endif
