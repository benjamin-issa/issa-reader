import Foundation
import IssaCore
import Testing

@testable import IssaReader_iOS

/// What the book page and the shelves say, where a screen has more to decide than
/// the package it draws.
@Suite("Ratings, shelves and read-alongs on screen")
struct PersonalScreensTests {
    private func state(_ json: String) throws -> ReadAlongState {
        let book = #"{"uuid":"b","title":"Emma","authors":[],"narrators":[],"creators":[],"series":[],"tags":[],"collections":[],"statuses":[],"identifiers":[],"#
            + json + "}"
        return ReadAlongState(of: try JSONDecoder().decode(Book.self, from: Data(book.utf8)))
    }

    private let ebook = #""ebook":{"identifiers":[],"uuid":"e","filepath":"/a.epub","missing":false}"#
    private let audiobook = #""audiobook":{"identifiers":[],"uuid":"a","filepath":"/a.m4b","missing":false}"#
    private let made = #""readaloud":{"identifiers":[],"uuid":"r","filepath":"/r.epub","missing":false,"status":"ALIGNED","duration":60}"#

    /// The table in the design: a row is there only when it says something or
    /// offers something this account may do.
    @Test("a read-along's card is there only when it has something to say")
    func readAlongCard() throws {
        func isShown(_ state: ReadAlongState, _ canMake: Bool) -> Bool {
            ReadAlongSection.isShown(state, canMake: canMake, isWorking: state.work != nil)
        }
        let could = try state("\(ebook),\(audiobook)")
        #expect(isShown(could, true))
        #expect(!isShown(could, false))

        let cannot = try state(ebook)
        #expect(!isShown(cannot, true))

        let making = try state(#"\#(ebook),\#(audiobook),"readaloud":{"identifiers":[],"uuid":"r","status":"PROCESSING","currentStage":"SYNC_CHAPTERS","stageProgress":0.5}"#)
        #expect(isShown(making, true))
        #expect(isShown(making, false))

        let stopped = try state(#"\#(ebook),\#(audiobook),"readaloud":{"identifiers":[],"uuid":"r","status":"STOPPED"}"#)
        #expect(isShown(stopped, true))
        #expect(!isShown(stopped, false))

        let graded = try state(#"\#(ebook),\#(audiobook),\#(made),"alignmentSummary":{"grade":"A","sentenceCoverage":96,"audioCoverage":98}"#)
        #expect(isShown(graded, true))
        #expect(isShown(graded, false))

        // Storyteller 2 gives no grade: there is only the offer to make it again.
        let ungraded = try state("\(ebook),\(audiobook),\(made)")
        #expect(isShown(ungraded, true))
        #expect(!isShown(ungraded, false))
        #expect(!isShown(try state(made), true))
    }

    @Test("a shelf's page says how many, and where they come from")
    func shelfSummary() {
        #expect(ShelfPage.summary(count: 6, isSmart: false) == "6 books")
        #expect(ShelfPage.summary(count: 1, isSmart: false) == "1 book")
        #expect(ShelfPage.summary(count: 9, isSmart: true) == "9 books that match your rules")
        #expect(ShelfPage.summary(count: 1, isSmart: true) == "1 book that matches your rules")
        #expect(ShelfPage.summary(count: nil, isSmart: true) == "Books that match your rules")
    }

    /// Five taps land on five stars, whichever of them it is.
    @Test("a star's label says what it does")
    func starLabels() {
        #expect((1 ... 5).map(StarRow.stars) == ["1 star", "2 stars", "3 stars", "4 stars", "5 stars"])
    }

    @MainActor
    @Test("a smart shelf is saved and looked up only when every rule is finished")
    func draft() {
        let draft = ShelfRulesDraft(Shelf(uuid: "s", name: "Short", filter: .group(.init())))
        #expect(!draft.canSave)
        #expect(draft.question == nil)
        #expect(!draft.isChanged)

        draft.rules.add(.condition(.init(field: "duration", comparison: .lessThan, value: .number(21600))))
        #expect(draft.canSave)
        #expect(draft.isChanged)
        let first = draft.question
        #expect(first != nil)

        // A rule with nothing typed in it yet.
        let place = draft.rules.add(.condition(.init(field: "title", comparison: .contains, value: .text(""))))
        #expect(place == [1])
        #expect(!draft.canSave)
        #expect(draft.question == nil)
        draft.set(.init(field: "title", comparison: .contains, value: .text("Emma")), at: [1])
        #expect(draft.canSave)
        #expect(draft.condition(at: [0])?.field == "duration", "the other rule was changed too")

        // An empty group says nothing.
        draft.rules.add(.group(.init(match: .any)))
        #expect(!draft.canSave)
        draft.rules.remove(at: [2])
        draft.rules.remove(at: [1])
        #expect(draft.question == first)
    }
}
