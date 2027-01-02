import Foundation
import Testing

@testable import IssaCore

@Suite("Changing a shelf's rules")
struct ShelfRuleEditingTests {
    private func condition(_ field: String) throws -> ShelfCondition { try #require(ShelfField.named(field)).blank() }

    /// Whatever a reader picks, what is on screen is something the server takes.
    /// Held to the decoder, which refuses a value that does not fit.
    @Test("every field, compared every way, asks for a value of the right kind")
    func everyComparison() throws {
        for field in ShelfField.all {
            for counting in field.isCountable ? [false, true] : [false] {
                let ways = field.comparisons(counting: counting)
                for from in ways {
                    for to in ways {
                        var condition = field.blank()
                        condition.count(counting)
                        condition.compare(from)
                        condition.compare(to)
                        let place = "\(field.id) \(from) → \(to)"
                        #expect(condition.comparison == to)
                        #expect(ShelfRule(ShelfRule.condition(condition).json) == .condition(condition), "\(place)")
                        switch (condition.valueKind, condition.value) {
                        case (.nothing, nil), (.words, .text), (.one, .text), (.several, .list), (.manyWords, .list),
                             (.number, .number), (.range, .between), (.day, .text), (.days, .dates), (.role, .field): break
                        default: Issue.record("\(place): \(condition.valueKind) with \(String(describing: condition.value))")
                        }
                    }
                }
            }
        }
    }

    @Test("what was there is kept where it still means something")
    func keeps() throws {
        var title = try condition("title")
        title.value = .text("Wendy")
        title.compare(.isAnyOf)
        #expect(title.value == .list(["Wendy"]))
        title.compare(.startsWith)
        #expect(title.value == .text("Wendy"))
        var length = try condition("duration")
        length.compare(.between)
        #expect(length.value == .between(.number(21600), .number(21600)))
        length.compare(.greaterThan)
        #expect(length.value == .number(21600))
        length.value = .field(.init(field: "pageCount", factor: 0.8))
        length.compare(.lessOrEqual)
        #expect(length.value == .field(.init(field: "pageCount", factor: 0.8)))
        var status = try condition("status")
        status.value = .text("s1")
        status.compare(.isNot)
        #expect(status.value == .text("s1"))
        status.compare(.isEmpty)
        #expect(status.value == nil)
    }

    @Test("counting, and back")
    func counting() throws {
        var authors = try condition("authors")
        authors.value = .list(["p1"])
        authors.count(true)
        #expect(authors == .init(field: "authors", comparison: .greaterThan, value: .number(1), counts: true))
        #expect(authors.valueKind == .number(.count))
        authors.count(false)
        #expect(authors == ShelfField.named("authors")?.blank())
        var title = try condition("title")
        title.count(true)
        #expect(!title.counts)
    }

    @Test("a number as it is typed and as it is sent", arguments: [
        (ShelfField.Unit.ratio, 0.5, 50.0), (.bytes, 104_857_600, 100), (.percent, 90, 90), (.stars, 4.5, 4.5),
        (.count, 300, 300),
    ])
    func units(unit: ShelfField.Unit, stored: Double, shown: Double) {
        #expect(unit.shown(stored) == shown)
        #expect(unit.stored(shown) == stored)
    }

    @Test("a number out of reach is brought back")
    func limits() {
        #expect(ShelfField.Unit.ratio.stored(250) == 1)
        #expect(ShelfField.Unit.stars.stored(9) == 5)
        #expect(ShelfField.Unit.count.stored(-4) == 0)
        #expect(ShelfField.Unit.bytes.stored(.nan) == 0)
    }

    @Test("a rule not yet filled in is not run")
    func complete() throws {
        #expect(try !condition("tags").isComplete)
        #expect(try !condition("title").isComplete)
        #expect(try !condition("lastRead").isComplete)
        #expect(try condition("duration").isComplete)
        #expect(try condition("review").isComplete)
        var title = try condition("title")
        title.value = .text("  ")
        #expect(!title.isComplete)
        let empty = ShelfRuleGroup(rules: [.group(.init(match: .any))])
        #expect(!empty.isComplete)
        #expect(ShelfRuleGroup().isComplete)
        #expect(ShelfRuleGroup(rules: [.unknown(.string("?"))]).isComplete)
    }

    /// The row acted on is the row tapped: the middle one and the last, and inside
    /// a group as well.
    @Test("a rule is changed, added and taken off where it is")
    func places() throws {
        let rules = try ["title", "duration", "status"].map { ShelfRule.condition(try condition($0)) }
        let inner = ShelfRuleGroup(match: .any, rules: rules)
        var group = ShelfRuleGroup(rules: [rules[0], .group(inner), rules[2]])
        #expect(group.rule(at: []) == .group(group))
        #expect(group.rule(at: [1, 1]) == rules[1])
        #expect(group.rule(at: [2]) == rules[2])
        #expect(group.rule(at: [2, 0]) == nil)
        #expect(group.rule(at: [3]) == nil)

        let unrated = ShelfRule.condition(.init(field: "userRating", comparison: .isEmpty))
        group.replace(at: [1, 2], with: unrated)
        #expect(group.rule(at: [1]) == .group(.init(match: .any, rules: [rules[0], rules[1], unrated])))
        #expect(group.rules.count == 3)
        group.remove(at: [1, 1])
        #expect(group.rule(at: [1]) == .group(.init(match: .any, rules: [rules[0], unrated])))
        #expect(group.add(rules[1], to: [1]) == [1, 2])
        #expect(group.add(rules[1], after: 0) == [1])
        #expect(group.rules.map { if case .group = $0 { true } else { false } } == [false, false, true, false])
        group.remove(at: [3])
        #expect(group.rules.count == 3)
        #expect(group.add(rules[1], to: [0]) == nil)
        group.remove(at: [9])
        #expect(group.rules.count == 3)
    }
}

@Suite("Rating a book, while it is being said")
struct RatingDraftTests {
    @Test("stars alone")
    func stars() {
        var draft = RatingDraft(nil)
        #expect(!draft.isChanged && draft.note == nil)
        draft.tapStar(4)
        #expect(draft.stars == 4 && draft.isChanged && draft.note == nil)
        draft.tapStar(4)
        #expect(draft.stars == nil && !draft.isChanged)
    }

    @Test("the stars move with the scores until the reader says otherwise")
    func scores() {
        var draft = RatingDraft(.init(rating: 4, review: "Good."))
        // Four of the reader's own, from before there were scores.
        draft.tapScore(5, for: "plot")
        #expect(draft.stars == 4)
        #expect(draft.note == .own(stars: "4", average: "5"))
        draft.useAverage()
        #expect(draft.stars == 5 && draft.note == .average("5"))
        draft.tapScore(4, for: "prose")
        #expect(draft.stars == 4.5 && draft.note == .average("4.5"))
        draft.tapStar(3)
        #expect(draft.note == .own(stars: "3", average: "4.5"))
        draft.tapScore(1, for: "prose")
        #expect(draft.stars == 3)
        // The star tapped again is taken back, and the scores speak.
        draft.tapStar(3)
        #expect(draft.stars == 3 && draft.note == .average("3"))
        draft.tapScore(1, for: "prose")
        #expect(draft.score(for: "prose") == nil && draft.stars == 5)
        #expect(draft.value.review == "Good.")
    }

    @Test("scores that came with their average keep to it, and ones that did not do not")
    func opens() {
        var following = RatingDraft(.init(rating: 4.2, dimensions: ["a": 4, "b": 5, "c": 5, "d": 4, "e": 3]))
        #expect(following.note == .average("4.2"))
        following.tapScore(5, for: "e")
        #expect(following.stars == 4.6)
        var own = RatingDraft(.init(rating: 2, dimensions: ["a": 4]))
        #expect(own.note == .own(stars: "2", average: "4"))
        own.tapScore(5, for: "a")
        #expect(own.stars == 2)
        #expect(own.value.changes(from: own.original) == [.dimensions, .rating])
    }

    /// Another device's words can come while this one's are being written.
    @Test("what came while it was open stays, but for what the reader changed")
    func applied() {
        let opened = PersonalRating(rating: 4, review: "Old.", dimensions: ["plot": 3, "prose": 5])
        var draft = RatingDraft(opened)
        draft.tapStar(2)
        let since = PersonalRating(rating: 4, review: "From the website.", dimensions: ["plot": 1, "world": 2])
        #expect(draft.applied(to: since) == .init(rating: 2, review: "From the website.", dimensions: ["plot": 1, "world": 2]))
        var scored = RatingDraft(opened)
        scored.tapScore(4, for: "prose")
        #expect(scored.applied(to: since).scores == ["plot": 1, "prose": 4, "world": 2])
        #expect(scored.applied(to: since).review == "From the website.")
        #expect(RatingDraft(opened).applied(to: since) == since)
        #expect(draft.applied(to: nil) == .init(rating: 2))
    }

    @Test("only a review changed is only a review sent, and blank is none")
    func review() {
        var draft = RatingDraft(.init(rating: 4, review: "Good."))
        draft.review = "Good. "
        draft.review = "Better."
        #expect(draft.value.changes(from: draft.original) == [.review])
        draft.review = "  "
        #expect(draft.value.words == nil && draft.isChanged)
        draft.review = "Good."
        #expect(!draft.isChanged)
    }
}
