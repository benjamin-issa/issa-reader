import Foundation
import Testing

@testable import IssaAsk

/// Names the spoiler check still misses (review finding L2, 1.10.0): written
/// as the behaviour wanted, inside `withKnownIssue`, so the suite stays green
/// while the gap is open and the test fails — "known issue was not recorded"
/// — the day someone closes it, which is the moment to drop the wrapper.
///
/// Pre-existing on `main`; PR #20 narrowed some of these and not others. Not
/// fixed in 1.10.0 by the owner's decision: tests only.
struct NameCheckKnownGapsTests {
    // MARK: Answer vetting: unusual punctuation joining a name to a word

    @Test("a name after a non-ASCII hyphen is vetted", arguments: ["\u{2011}", "\u{2010}", "\u{2212}"])
    func nameAfterUnicodeHyphen(_ hyphen: String) {
        let answer = "Later she met the half\(hyphen)Aldric heir."
        withKnownIssue("L2: only the ASCII hyphen splits a lower-case prefix from a name") {
            #expect(AskEngine.unvettedNames(in: answer).contains("aldric"))
        }
    }

    @Test("a name glued to a colon is vetted")
    func nameAfterUnspacedColon() {
        withKnownIssue("L2: answer words are not split on an unspaced colon") {
            #expect(AskEngine.unvettedNames(in: "The note said:Aldric is alive.").contains("aldric"))
        }
    }

    @Test("a name glued to a comma is vetted")
    func nameAfterUnspacedComma() {
        withKnownIssue("L2: answer words are not split on an unspaced comma") {
            #expect(AskEngine.unvettedNames(in: "She waved,Aldric waved back.").contains("aldric"))
        }
    }

    @Test("a name after an elided article is vetted")
    func nameAfterElision() {
        withKnownIssue("L2: an elided article (d', l') hides the capitalised name after it") {
            #expect(AskEngine.unvettedNames(in: "They reached the house of d'Aldric at dusk.").contains("aldric"))
        }
    }

    // MARK: The question gate: a character the reader has not met, in lower case

    @Test("a lower-case question about a character not yet met is stopped by the name check")
    func lowerCaseUnmetCharacterIsProbed() async throws {
        let (store, source, directory) = try await AskFixture.preparedStore()
        defer { AskFixture.remove(directory) }
        // The end of Chapter II: the Mock Turtle first appears in Chapter IX.
        let boundary = try AskFixture.endOf(spine: AskFixture.Spine.chapterII)
        let known = try await store.topNames(in: source.bookUUID, before: boundary, limit: 200)
        let bookNames = try await store.nameWords(in: source.bookUUID)
        let terms = QueryTerms.extract(from: "and the mock turtle?", knownNames: known, bookNames: bookNames)
        let unmet = try await store.unmetWords(terms.nameCandidates, in: source.bookUUID, before: boundary)
        withKnownIssue("L2: lower-case words are probed only when the book's name table holds them") {
            #expect(!unmet.isEmpty)
        }
    }
}
