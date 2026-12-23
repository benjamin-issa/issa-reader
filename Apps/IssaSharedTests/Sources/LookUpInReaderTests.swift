import CoreGraphics
import Foundation
import IssaRender
import Testing

@testable import IssaReader_iOS

/// Look Up, from the finger to what the dictionary is handed.
///
/// A press selects the whole sentence, because that is what a reader quotes.
/// What must not follow is the sentence going to a dictionary: it defines
/// words, and it is not the app's.
@Suite("What Look Up is given", .serialized)
@MainActor
struct LookUpInReaderTests {
    /// Presses a word of the sentence that stands whole on the page, as a
    /// finger would, and says what the page selected.
    private func press(_ word: String, of fragment: String, in model: ReaderModel) throws -> NSRange {
        let layout = try #require(model.layout), page = try #require(model.currentPage)
        let sentence = try #require(layout.fragmentRange(for: fragment))
        let range = (layout.attributedText.string as NSString).range(of: word, options: [], range: sentence)
        try #require(range.location != NSNotFound)
        let rect = try #require(layout.rects(forRange: range, on: page).first { $0.maxY > 1 })
        model.beginSelection(at: CGPoint(x: rect.midX, y: rect.midY))
        try #require(model.selection == sentence, "a press selects the sentence")
        return range
    }

    /// "Sentence 13 of chapter 1, set down at length so that only a handful of
    /// them stand on one page, and thirty run to several."
    @Test("the word pressed is looked up, in the middle of the sentence and at its end",
          arguments: ["handful", "several"], [true, false])
    func theWordPressed(word: String, known: Bool) async throws {
        let (model, opening) = try await PageMoveTests.opened()
        defer { opening.tearDown() }
        let range = try press(word, of: "c1s13", in: model)
        var asked: [String] = []

        let found = try #require(model.lookUp { asked.append($0); return known })

        #expect(found.text == word)
        #expect(asked == [word], "the dictionary was asked about something else")
        // The page shows the word that was looked up, and it can be again.
        #expect(model.selection == range)
        #expect(model.selectedText == word)
        #expect(model.lookUp { _ in known }?.text == word)
    }

    @Test("a selection drawn down to a phrase is tried as one, and never more of the sentence")
    func aPhrase() async throws {
        let (model, opening) = try await PageMoveTests.opened()
        defer { opening.tearDown() }
        let word = try press("handful", of: "c1s13", in: model)
        let layout = try #require(model.layout), page = try #require(model.currentPage)
        let end = NSRange(location: NSMaxRange(word) + 1, length: 2)
        let rect = try #require(layout.rects(forRange: end, on: page).first)
        model.extendSelection(to: CGPoint(x: rect.maxX - 1, y: rect.midY))
        try #require(model.selectedText?.hasPrefix("handful") != nil)
        var asked: [String] = []

        let found = model.lookUp { asked.append($0); return false }

        #expect(found?.text.hasPrefix("handful ") == true, "the phrase was cut to its first word")
        #expect(!asked.isEmpty)
        #expect(asked.allSatisfy { $0.split(separator: " ").count <= LookUpTerm.longestPhrase })
    }

    /// "pomme de terre" is one thing, and its first word another.
    @Test("a phrase the reader drew is looked up whole, and one chosen for them is not")
    func aDrawnPhrase() async throws {
        let (model, opening) = try await PageMoveTests.opened()
        defer { opening.tearDown() }
        let word = try press("handful", of: "c1s13", in: model)
        #expect(!model.selectionIsDrawn)
        let layout = try #require(model.layout), page = try #require(model.currentPage)
        let end = NSRange(location: NSMaxRange(word) + 1, length: 2)
        let rect = try #require(layout.rects(forRange: end, on: page).first { $0.maxY > 1 })
        model.extendSelection(to: CGPoint(x: rect.midX, y: rect.midY))
        #expect(model.selectedText == "handful of")
        #expect(model.selectionIsDrawn)
        #expect(model.lookUp { _ in false }?.text == "handful of")
        #expect(model.selectedText == "handful of")

        _ = try press("handful", of: "c1s13", in: model)
        #expect(!model.selectionIsDrawn)
        #expect(model.lookUp { _ in false }?.text == "handful")
    }

    @Test("nothing selected, or a passage nobody pressed, has nothing to look up")
    func nothingToLookUp() async throws {
        let (model, opening) = try await PageMoveTests.opened()
        defer { opening.tearDown() }
        #expect(model.lookUpTerm == nil)
        await model.go(toChapter: 1, charOffset: 0, marking: 60)
        try #require(model.selection != nil)
        #expect(model.lookUpTerm == nil)
        #expect(model.lookUp { _ in true } == nil)
    }

    @Test("it works where a link led, and moves nothing")
    func duringAVisit() async throws {
        let (model, opening) = try await PageMoveTests.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        let here = model.pageKey
        _ = try press("handful", of: "c3s15", in: model)
        #expect(model.lookUp { _ in true }?.text == "handful")
        #expect(model.pageKey == here)
        #expect(model.isVisiting)
    }

    @Test("it is on until it is turned off, and stays as it was left")
    func stored() {
        let suite = "look-up-setting-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = PlaybackSettings(suiteName: suite)
        #expect(settings.showsLookUp)
        settings.showsLookUp = false
        #expect(!PlaybackSettings(suiteName: suite).showsLookUp)
    }
}
