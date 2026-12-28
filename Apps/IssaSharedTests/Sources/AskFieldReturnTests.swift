import Testing

@testable import IssaReader_iOS

/// Return sends, and a new line that was not Return's stays.
@Suite("Return in the Ask field")
struct AskFieldReturnTests {
    @Test("a new line by itself is Return, wherever the cursor was", arguments: [
        ("Who is she?", "Who is she?\n"),
        ("Who is she?", "Who\n is she?"),
        ("Who is she?", "\nWho is she?"),
        ("One\nTwo", "One\n\nTwo"),
        ("One\n", "One\n\n"),
        ("", "\n"),
    ])
    func aNewLineAlone(before: String, after: String) {
        #expect(AskFieldReturn.question(before, after) == before)
    }

    @Test("the last word put right by the same press is sent put right")
    func theLastWordPutRight() {
        #expect(AskFieldReturn.question("Who is teh", "Who is the\n") == "Who is the")
        #expect(AskFieldReturn.question("cant", "can’t\n") == "can’t")
    }

    @Test("anything else is the question being written", arguments: [
        ("Who is sh", "Who is she"),
        ("Who is she?", "Who is she? "),
        ("Who is she?\n", "Who is she?"),
        // Pasted: several lines, and one that ends in a new line.
        ("", "Who is she?\nWhy did she go?"),
        ("Tell me: ", "Tell me: who is she?\n"),
        ("Who", "Who\nis she?"),
        ("Who is she?", ""),
    ])
    func anythingElse(before: String, after: String) {
        #expect(AskFieldReturn.question(before, after) == nil)
    }
}
