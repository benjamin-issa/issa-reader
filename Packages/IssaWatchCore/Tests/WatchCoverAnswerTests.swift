import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

@Suite("What the Watch remembers of asking for a cover")
struct WatchCoverAnswerTests {
    static let book = "96bc0e87-0000-4000-8000-000000000002"

    @Test("only the library's not found says a book has no cover")
    func notFoundIsAbsent() {
        #expect(WatchCoverAnswer(StorytellerError.notFound) == .absent)
    }

    /// A Library row that scrolls away calls its asking off. The request
    /// fails as any request cut short does, and that is not the library's
    /// word on the book.
    @Test("an asking called off, or one the library did not answer, is no answer", arguments: [
        StorytellerError.transport("cancelled"), .transport("The request timed out."),
        .server(status: 500, message: nil), .notAuthenticated, .forbidden,
    ])
    func otherwiseUnanswered(_ error: StorytellerError) {
        #expect(WatchCoverAnswer(error) == .unanswered)
    }

    @Test("a task's own cancellation is no answer either")
    func cancellation() {
        #expect(WatchCoverAnswer(CancellationError()) == .unanswered)
        #expect(WatchCoverAnswer(URLError(.cancelled)) == .unanswered)
    }

    @Test("a book is remembered as having no cover only when the library has said so")
    func remembered() {
        var absences = WatchCoverAbsences()
        absences.note(.unanswered, for: Self.book)
        #expect(!absences.isAbsent(Self.book))
        absences.note(.absent, for: Self.book)
        #expect(absences.isAbsent(Self.book))
        // An asking called off later does not undo what the library said.
        absences.note(.unanswered, for: Self.book)
        #expect(absences.isAbsent(Self.book))
        // A cover that has since arrived does.
        absences.note(.cover(Data([0x89, 0x50])), for: Self.book)
        #expect(!absences.isAbsent(Self.book))
    }

    @Test("what is remembered is one book's, and no other's")
    func byBook() {
        var absences = WatchCoverAbsences()
        let other = "35f8896e-0000-4000-8000-000000000003"
        absences.note(.absent, for: Self.book)
        #expect(absences.isAbsent(Self.book))
        #expect(!absences.isAbsent(other))
    }
}
