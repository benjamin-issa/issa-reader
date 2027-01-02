import Foundation
import Testing

@testable import IssaCore

/// What web-v3.0.1 answered for a small library with everything in it: custom
/// statuses, one of them relabelled; category scores, one in a category since
/// dropped; a graded read-along being made again; and shelves of both kinds.
enum Captured301 {
    static func data(_ name: String) throws -> Data {
        let url = try #require(
            Bundle.module.url(forResource: "Fixtures/v3/3-0-1/\(name)", withExtension: "json"), "no capture of \(name)")
        return try Data(contentsOf: url)
    }

    static func decode<T: Decodable>(_ type: T.Type = T.self, from name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: data(name))
    }

    static func book(_ title: String) throws -> Book {
        try #require(try decode([Book].self, from: "books").first { $0.title.hasPrefix(title) })
    }
}

@Suite("What a reader thinks of a book")
struct PersonalRatingTests {
    private let scored = PersonalRating(rating: 4, review: "Good.", dimensions: ["plot": 4, "prose": 5, "old": 3])

    @Test("the captured ratings decode, scores and review with them")
    func captured() throws {
        let alice = try Captured301.book("Alice")
        let rows: [[String: JSONValue]] = try Captured301.decode(from: "user-ratings")
        let row = try #require(rows.first { $0["bookUuid"]?.string == alice.uuid })
        let rating = try JSONDecoder().decode(PersonalRating.self, from: JSONEncoder().encode(row))
        #expect(rating == PersonalRating(
            rating: 4, review: "Curiouser and curiouser.", dimensions: ["plot": 4, "prose": 5, "old": 3]))
        #expect(rating.average == 4)
        #expect(rating.followsScores)
    }

    @Test("a score of the wrong shape costs the score and nothing else")
    func lenient() throws {
        func decode(_ json: String) throws -> PersonalRating { try JSONDecoder().decode(PersonalRating.self, from: Data(json.utf8)) }
        #expect(try decode(#"{"rating":"four","review":"Good."}"#) == .init(review: "Good."))
        #expect(try decode(#"{"rating":1e300,"dimensions":"{}"}"#) == .init(rating: 5))
        #expect(try decode("[]").isEmpty)
    }

    /// The server throws scores without stars away.
    @Test("taking the stars away leaves the review, and the scores say the figure again")
    func clearingStars() {
        #expect(PersonalRating(rating: 2, review: "Good.").settingStars(nil) == .init(review: "Good."))
        var overruled = scored
        overruled.rating = 1
        #expect(!overruled.followsScores)
        #expect(overruled.settingStars(nil) == scored)
        #expect(PersonalRating(rating: 3).settingStars(nil).isEmpty)
        #expect(scored.settingStars(2).dimensions == scored.dimensions)
        #expect(scored.settingStars(9).rating == 5)
    }

    @Test("only what changed is said to have")
    func changes() {
        #expect(scored.changes(from: scored).isEmpty)
        #expect(scored.settingStars(2).changes(from: scored) == [.rating])
        var reviewed = scored
        reviewed.review = "Very good."
        #expect(reviewed.changes(from: scored) == [.review])
        reviewed.dimensions?["plot"] = 0
        #expect(reviewed.changes(from: scored) == [.rating, .review, .dimensions])
        // Blank is the same as none.
        #expect(PersonalRating(review: "  \n").changes(from: .init()).isEmpty)
    }

    @Test("a figure is said as short as it is", arguments: [(4.0, "4"), (4.2, "4.2"), (4.25, "4.25"), (4.666, "4.67")])
    func figures(rating: Double, text: String) {
        #expect(PersonalRating.text(rating) == text)
    }

    @Test("a category since dropped is still shown where the book was scored in it")
    func dimensions() {
        let chosen = [RatingDimension(id: "prose", label: "Prose")]
        #expect(RatingDimension.shown(chosen, scored: scored).map(\.id) == ["prose", "old", "plot"])
        #expect(RatingDimension.shown(nil, scored: nil) == RatingDimension.standard)
        #expect(RatingDimension.shown([], scored: nil) == RatingDimension.standard)
    }
}

/// A server that keeps one rating, and applies what it is sent as 3.0.1 does.
private final class RatingServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held: [String: JSONValue]?
    nonisolated(unsafe) private static var made: [String] = []

    static func prime(_ rating: PersonalRating?) {
        lock.withLock {
            held = rating.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode($0)) }
            made = []
        }
    }

    static var rating: PersonalRating? {
        lock.withLock { held }.flatMap { try? JSONDecoder().decode(PersonalRating.self, from: JSONEncoder().encode($0)) }
    }

    static var requests: [String] { lock.withLock { made } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { body.append(contentsOf: buffer[..<read]) }
            stream.close()
        }
        let sent = (try? JSONDecoder().decode([String: JSONValue].self, from: body)) ?? [:]
        let (status, answer): (Int, Data) = Self.lock.withLock {
            Self.made.append(request.httpMethod ?? "GET")
            switch request.httpMethod {
            case "GET": return Self.held.map { (200, try! JSONEncoder().encode($0)) } ?? (404, Data())
            case "DELETE":
                Self.held = nil
                return (204, Data())
            default:
                guard sent.values.contains(where: { $0 != .null }) else { return (405, Data("{}".utf8)) }
                var next = (Self.held ?? [:]).merging(sent) { $1 }
                if sent["rating"] == nil, let scores = sent["dimensions"]?.object {
                    next["rating"] = PersonalRating.average(of: scores.compactMapValues(\.number)).map(JSONValue.number)
                }
                // No stars and no review, and the row goes, scores and all.
                if (next["rating"] ?? .null) == .null, (next["review"] ?? .null) == .null {
                    Self.held = nil
                    return (204, Data())
                }
                Self.held = next
                return (200, try! JSONEncoder().encode(next))
            }
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Sending what changed about a rating", .serialized)
struct RatingSendingTests {
    private struct Tokens: TokenProviding {
        func currentToken() async -> String? { "test-token" }
        func invalidate() async {}
    }

    private func send(_ changes: [MutationDrain.RatingPayload], to held: PersonalRating?) async throws -> PersonalRating? {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-rating-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = try MutationQueue(store: LibraryStore(serverKey: "http://example.test", directory: directory))
        for change in changes { try await queue.enqueueRating(change, bookUUID: "book") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RatingServer.self]
        RatingServer.prime(held)
        let drain = MutationDrain(queue: queue, client: APIClient(
            baseURL: URL(string: "https://storyteller.test")!, tokens: Tokens(),
            session: URLSession(configuration: configuration)))
        #expect(await drain.drain() == 1)
        #expect(try await queue.count == 0)
        return RatingServer.rating
    }

    private func change(_ from: PersonalRating, to: PersonalRating) -> MutationDrain.RatingPayload {
        .init(to, changing: to.changes(from: from))
    }

    /// It deleted the whole of it, review and scores included.
    @Test("clearing the stars leaves a review written on the website, known here or not")
    func clearingKeepsTheReview() async throws {
        let website = PersonalRating(rating: 4, review: "From the website.")
        let stale = PersonalRating(rating: 4)
        #expect(try await send([change(stale, to: stale.settingStars(nil))], to: website) == .init(review: "From the website."))
        // And so with a row 1.14.0 queued, which says only that there are none.
        let old = try JSONDecoder().decode(MutationDrain.RatingPayload.self, from: Data("{}".utf8))
        #expect(try await send([old], to: website) == .init(review: "From the website."))
    }

    @Test("clearing stars over scores this device had not heard of gives the scores their say")
    func clearingKeepsScores() async throws {
        let website = PersonalRating(rating: 1, dimensions: ["plot": 4, "prose": 5])
        let stale = PersonalRating(rating: 1)
        #expect(try await send([change(stale, to: .init())], to: website)
            == .init(rating: 4.5, dimensions: ["plot": 4, "prose": 5]))
    }

    @Test("the last of a rating taken away is deleted, and one never there is no error")
    func clearingEverything() async throws {
        let all = PersonalRating(rating: 4, review: "Good.", dimensions: ["plot": 4])
        #expect(try await send([change(all, to: .init())], to: all) == nil)
        #expect(RatingServer.requests == ["GET", "DELETE"])
        #expect(try await send([change(.init(rating: 3), to: .init())], to: nil) == nil)
    }

    @Test("a star tapped leaves the rest as the server has it")
    func starsAlone() async throws {
        let website = PersonalRating(rating: 2, review: "Newer.", dimensions: ["plot": 2])
        let stale = PersonalRating(rating: 2, review: "Older.")
        #expect(try await send([change(stale, to: stale.settingStars(5))], to: website)
            == .init(rating: 5, review: "Newer.", dimensions: ["plot": 2]))
    }

    /// The queue keeps one rating per book, and the second used to replace the first.
    @Test("a review written offline is sent with a star tapped after it")
    func bothAreSent() async throws {
        let reviewed = PersonalRating(review: "Written on a train.")
        let starred = reviewed.settingStars(4)
        #expect(try await send([change(.init(), to: reviewed), change(reviewed, to: starred)], to: nil) == starred)
        // And the later word wins where both are about the same part.
        let other = PersonalRating(rating: 2, review: "Second thoughts.")
        #expect(try await send([change(.init(), to: starred), change(starred, to: other)], to: nil) == other)
    }
}

@Suite("Where a book stands with its read-along")
struct ReadAlongStateTests {
    @Test("the captured book is made, graded, and being made again")
    func captured() throws {
        let book = try Captured301.book("Synthetic")
        let state = ReadAlongState(of: book)
        #expect(state.isMade)
        #expect(state.summary?.grade == .a)
        #expect(state.summary?.coverage == "96% of sentences, 98% of the audio")
        #expect(state.work == .making(step: 2, of: 2, stage: .matching, progress: 0.71))
        #expect(try ReadAlongState.line(for: #require(state.work)) == "Step 2 of 2: matching the text, 71%")
        // It has no ebook and audiobook of its own to make one from.
        #expect(!state.canBeMade)
        #expect(ReadAlongState(of: try Captured301.book("Alice")).work == nil)
    }

    private func book(_ readaloud: String, _ rest: String = "") throws -> Book {
        try JSONDecoder().decode(Book.self, from: Data("""
            {"uuid":"11111111-1111-4111-8111-111111111111","title":"T","authors":[],"narrators":[],"creators":[],
            "series":[],"tags":[],"collections":[],"identifiers":[],
            "ebook":{"uuid":"e","filepath":"e.epub","identifiers":[]},"audiobook":{"uuid":"a","filepath":"a","identifiers":[]},
            "readaloud":\(readaloud)\(rest)}
            """.utf8))
    }

    @Test("a first try, as Storyteller 2 tells it", arguments: [
        (#"{"uuid":"r","status":"CREATED","identifiers":[]}"#, ReadAlongState.Work.waiting),
        (#"{"uuid":"r","status":"QUEUED","queuePosition":3,"identifiers":[]}"#, .waiting),
        (#"{"uuid":"r","status":"PROCESSING","currentStage":"SPLIT_TRACKS","stageProgress":0.5,"identifiers":[]}"#,
         .making(step: 1, of: 3, stage: .preparing, progress: 0.5)),
        (#"{"uuid":"r","status":"PROCESSING","currentStage":"SYNC_CHAPTERS","stageProgress":0.25,"identifiers":[]}"#,
         .making(step: 3, of: 3, stage: .matching, progress: 0.25)),
    ])
    func storyteller2(readaloud: String, work: ReadAlongState.Work) throws {
        let state = ReadAlongState(of: try book(readaloud))
        #expect(state.work == work)
        #expect(!state.isMade && !state.isUnfinished && state.canBeMade)
    }

    @Test("one that stopped can be tried again, and one from before is still there to read")
    func stopped() throws {
        let first = ReadAlongState(of: try book(#"{"uuid":"r","status":"ERROR","identifiers":[]}"#))
        #expect(first.isUnfinished && !first.isMade && first.work == nil)
        let again = try book(#"{"uuid":"r","status":"STOPPED","filepath":"r.epub","duration":360,"identifiers":[]}"#)
        #expect(ReadAlongState(of: again).isMade && !ReadAlongState(of: again).isUnfinished)
        #expect(BookContentService.preferredReadingFormat(for: again) == .readaloud)
    }

    /// For as long as it took to make one again, which can be hours, Read opened
    /// the ebook and said nothing of the narration that was still there.
    @Test("while one is made again, the one there is stays the one to open")
    func beingMadeAgain() throws {
        let again = try book(
            #"{"uuid":"r","status":"PROCESSING","filepath":"r.epub","duration":360,"identifiers":[]}"#,
            #","processingJob":{"status":"RUNNING","stage":"TRANSCRIBE_CHAPTERS","progress":0.42}"#)
        #expect(BookContentService.preferredReadingFormat(for: again) == .readaloud)
        #expect(BookContentService.servesAlignedReadaloud(again))
        #expect(ReadAlongState(of: again).work == .making(step: 1, of: 2, stage: .listening, progress: 0.42))
        // A file with nothing to show it was ever finished is not one.
        let first = try book(#"{"uuid":"r","status":"PROCESSING","filepath":"r.epub","identifiers":[]}"#)
        #expect(BookContentService.preferredReadingFormat(for: first) == .ebook)
    }

    @Test("work on the audio is not work on a read-along, and one on hold says so")
    func otherWork() throws {
        func state(_ job: String) throws -> ReadAlongState {
            ReadAlongState(of: try book(
                #"{"uuid":"r","status":"ALIGNED","filepath":"r.epub","identifiers":[]}"#, ",\"processingJob\":\(job)"))
        }
        let audio = try state(#"{"type":"book_transcode","status":"RUNNING","stage":"TRANSCODE","progress":0.5}"#)
        #expect(audio.work == nil && audio.isMade)
        #expect(try state(#"{"type":"book_align","status":"PAUSED","stage":"SYNC_CHAPTERS","progress":0.5}"#).work == .paused)
        #expect(try state(#"{"type":"book_align","status":"QUEUED"}"#).work == .waiting)
    }

    @Test("an answer this version does not know is no grade and no work, and the book is still a book")
    func unknown() throws {
        let odd = try book(
            #"{"uuid":"r","status":"ALIGNED","filepath":"r.epub","identifiers":[]}"#,
            #","alignmentSummary":{"grade":"Z","sentenceCoverage":"lots"},"processingJob":"busy""#)
        #expect(ReadAlongState(of: odd).summary == nil)
        #expect(ReadAlongState(of: odd).work == nil)
        #expect(ReadAlongState(of: odd).isMade)
    }
}

@Suite("A reader's shelves")
struct ShelfTests {
    private func shelf(_ name: String) throws -> Shelf {
        try #require(try Captured301.decode([Shelf].self, from: "shelves").first { $0.name == name })
    }

    private let words = ShelfWords { kind, id in
        switch kind {
        case .ratingDimension: id.capitalized
        case .person: "Lewis Carroll"
        case .tag: "Fantasy"
        case .status: "Did not finish"
        default: nil
        }
    }

    /// Every kind of condition the server takes, as it gave them back. None may
    /// be lost, changed or unknown, or saving the shelf would change it.
    @Test("every kind of rule is known, and goes back as it came")
    func everyRule() throws {
        let raw: [[String: JSONValue]] = try Captured301.decode(from: "shelves")
        for name in ["Every kind of rule", "Groups", "Did not finish"] {
            let shelf = try shelf(name)
            let filter = try #require(shelf.filter)
            #expect(raw.first { $0["name"]?.string == name }?["filter"] == filter.json, "\(name) changed")
            #expect(try JSONDecoder().decode(ShelfRule.self, from: JSONEncoder().encode(filter)) == filter)
        }
        for rule in try shelf("Every kind of rule").rules.rules {
            guard case let .condition(condition) = rule else {
                Issue.record("not understood: \(rule.json)")
                continue
            }
            let field = try #require(ShelfField.named(condition.field))
            // The day itself is taken by the server, and no book answers to it.
            let isOnADay = field.kind == .date && [.is, .isNot].contains(condition.comparison)
            #expect(isOnADay || field.comparisons(counting: condition.counts).contains(condition.comparison),
                    "\(condition.field) \(condition.comparison) is not offered")
            let sentence = words.sentence(for: rule)
            #expect(!sentence.contains("…") && !sentence.contains("gone"), "\(sentence)")
        }
    }

    @Test("a rule from a newer server is kept whole and shown as what it is", arguments: [
        #"{"type":"condition","field":"mood","operator":"is","value":"blue"}"#,
        #"{"type":"condition","field":"title","operator":"rhymesWith","value":"blue"}"#,
        #"{"type":"condition","field":"title","operator":"is","value":"blue","weight":2}"#,
        #"{"type":"condition","field":"tags","operator":"includes","value":[1,2]}"#,
        #"{"type":"xor","children":[]}"#, #"{"type":"and"}"#, #"{"type":"not"}"#, "7",
    ])
    func unknownRules(json: String) throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let rule = ShelfRule(value)
        #expect(rule == .unknown(value))
        #expect(rule.json == value)
        #expect(words.sentence(for: rule) == ShelfWords.unknown)
        // And inside a group, without taking the group with it.
        let group = ShelfRule(.object(["type": .string("and"), "children": .array([value])]))
        #expect(group == .group(.init(rules: [.unknown(value)])))
    }

    @Test("none of these is how the server's not is said")
    func noneOf() throws {
        let title = ShelfCondition(field: "title", comparison: .contains, value: .text("A"))
        let pages = ShelfCondition(field: "pageCount", comparison: .greaterThan, value: .number(300))
        for rules in [[title], [title, pages]] {
            let group = ShelfRule.group(.init(match: .none, rules: rules.map(ShelfRule.condition)))
            #expect(ShelfRule(group.json) == group)
            #expect(group.json.object?["type"] == .string("not"))
        }
    }

    @Test("rules are said as a person would", arguments: [
        (ShelfCondition(field: "duration", comparison: .lessThan, value: .number(21600)), "Length is less than 6 hours"),
        (.init(field: "duration", comparison: .between, value: .between(.number(5400), .number(7260))),
         "Length is between 1 hour 30 minutes and 2 hours 1 minute"),
        (.init(field: "tags", comparison: .excludes, value: .list(["t"])), "Tags don’t include Fantasy"),
        (.init(field: "tags", comparison: .includesAll, value: .list(["t", "t", "t"])),
         "Tags include all of Fantasy, Fantasy and Fantasy"),
        (.init(field: "tags", comparison: .includes, value: .list(["t", "t"])), "Tags include Fantasy or Fantasy"),
        (.init(field: "authors", comparison: .includes, value: .list(["p"])), "Author is Lewis Carroll"),
        (.init(field: "authors", comparison: .greaterOrEqual, value: .number(2), counts: true),
         "Number of authors is at least 2"),
        (.init(field: "userRating", comparison: .greaterOrEqual, value: .number(4)), "Your rating is at least 4 stars"),
        (.init(field: "userRating", comparison: .greaterThan, value: .number(3), qualifier: "prose"),
         "Your rating for Prose is more than 3 stars"),
        (.init(field: "userRating", comparison: .isEmpty), "Your rating isn’t there yet"),
        (.init(field: "status", comparison: .is, value: .text("s")), "Status is Did not finish"),
        (.init(field: "readingPosition", comparison: .greaterThan, value: .number(0.5)),
         "How far you’ve read is more than 50%"),
        (.init(field: "duration", comparison: .greaterThan, value: .field(.init(field: "pageCount", factor: 0.8))),
         "Length is more than 80% of its pages"),
        (.init(field: "creators", comparison: .intersects, value: .field(.init(qualifier: "nrt")), qualifier: "aut"),
         "Author is also the narrator"),
        (.init(field: "format", comparison: .is, value: .text("readaloud")), "It has a read-along"),
        (.init(field: "format", comparison: .is, value: .text("missing-readaloud")), "It has a read-along still to make"),
        (.init(field: "title", comparison: .contains, value: .text("")), "Title contains …"),
    ] as [(ShelfCondition, String)])
    func sentences(condition: ShelfCondition, sentence: String) {
        #expect(words.sentence(for: .condition(condition)) == sentence)
    }

    @Test("dates are days, wherever the reader is")
    func dates() throws {
        let day = try #require(ShelfWords.day("2027-01-02"))
        #expect(ShelfWords.text(ofDay: day) == "2027-01-02")
        #expect(ShelfWords.day("2027-01-02T10:00:00.000Z") == day)
        #expect(ShelfWords.day("soon") == nil)
    }

    @Test("no two comparisons for a field read the same")
    func choices() {
        for field in ShelfField.all {
            for counting in field.isCountable ? [false, true] : [false] {
                let choices = field.comparisons(counting: counting).map { words.choice($0, for: field, counting: counting) }
                #expect(Set(choices).count == choices.count, "\(field.id): \(choices)")
            }
        }
    }

    @Test("a comparison reads on from what goes before it")
    func leads() throws {
        func said(_ id: String, counting: Bool = false) throws -> [String] {
            let field = try #require(ShelfField.named(id))
            return field.comparisons(counting: counting).map {
                "\(ShelfWords.lead(for: field, counting: counting)) \(words.choice($0, for: field, counting: counting))"
            }
        }
        #expect(try said("duration") == [
            "It is less than", "It is at most", "It is more than", "It is at least", "It is exactly", "It is not",
            "It is between", "It is not known", "It is known",
        ])
        #expect(try said("authors") == [
            "It has any of", "It has all of", "It has none of", "It has none at all", "It has at least one",
            "It has one who is also the",
        ])
        #expect(try said("authors", counting: true).first == "It is less than")
        #expect(try said("language").prefix(3) == ["It is any of", "It is none of", "It contains"])
        #expect(try said("status") == [
            "It is this", "It is not this", "It is any of", "It is none of", "It is not there yet", "It is there",
        ])
        #expect(try said("format") == ["It has", "It doesn’t have", "It has any of", "It has none of"])
        // The server's "after" has the day itself in it, and its "on" has no book.
        #expect(try said("createdAt") == ["It is on or after", "It is before", "It is between", "It is not known", "It is known"])
        // And on one line with the field's name, as the Mac has it.
        let tags = try #require(ShelfField.named("tags")), length = try #require(ShelfField.named("duration"))
        #expect(words.phrase(.excludes, for: tags) == "don’t include")
        #expect(words.phrase(.lessThan, for: length) == "is less than")
    }

    @Test("every field has a first condition the server would take, once filled in")
    func blanks() throws {
        for field in ShelfField.all {
            let blank = field.blank()
            #expect(field.comparisons().contains(blank.comparison), "\(field.id)")
            #expect(ShelfRule(ShelfRule.condition(blank).json) == .condition(blank), "\(field.id)")
        }
        for quick in ShelfQuickRule.all {
            #expect(ShelfRule(ShelfRule.condition(quick.condition).json) == .condition(quick.condition), "\(quick.name)")
        }
    }

    @Test("a shelf keeps its books in order, and says what it is")
    func shelves() throws {
        let holiday = try shelf("Seaside holiday")
        #expect(!holiday.isSmart)
        #expect(holiday.bookUUIDs == [try Captured301.book("The Time").uuid, try Captured301.book("Alice").uuid])
        #expect(ShelfIcon.symbol(for: holiday) == "sun.max")
        #expect(holiday.color == "#BF9100")
        #expect(ShelfIcon.symbol(for: try shelf("Groups")) == "line.3.horizontal.decrease")
        #expect(ShelfIcon.symbol(for: Shelf(uuid: "1", name: "N", icon: "one-of-next-years")) == "books.vertical")
        #expect(try JSONDecoder().decode(Shelf.self, from: JSONEncoder().encode(holiday)) == holiday)
        #expect(ShelfSort(of: try shelf("Groups")).title == "Date added, newest first")
        #expect(ShelfSort(field: "title", descending: false).title == "Title, A to Z")
        #expect(ShelfSort(field: "alignmentGrade", descending: true).title == "Grade, best first")
        #expect(ShelfSort(field: "alignmentGrade", descending: false).title == "Grade, worst first")
        #expect(ShelfSort.all.first == ShelfSort.standard)
        #expect(Shelf.isSameName(" Lent Out", "lent out "))
    }

    /// Apple keeps these for its own products, and App Review refuses an app that
    /// draws them for anything else.
    @Test("no shelf is drawn with a symbol that stands for an Apple product")
    func symbols() {
        let kept = ["apple.logo", "safari", "message", "facetime", "icloud", "airplayvideo", "applewatch", "appletv"]
        #expect(ShelfIcon.symbols.count == 55)
        #expect(ShelfIcon.symbols.values.allSatisfy { symbol in !kept.contains { symbol.hasPrefix($0) } })
    }
}

/// Storyteller 3 lets whoever runs the server add statuses of their own.
@Suite("Statuses beyond the three")
struct CustomStatusTests {
    private func statuses() throws -> [Status] { try Captured301.decode(from: "statuses") }

    @Test("the server's list is shown in its own words, the last one too")
    func words() throws {
        let statuses = try statuses()
        #expect(statuses.map(\.displayName)
            == ["To read", "Reading", "Read", "Did not finish", "Lent to a friend", "Someday"])
        let menu = BookMenu.resolve(
            for: try Captured301.book("The Time"), inputs: .init(isSignedIn: true, statuses: statuses))
        let choices = menu.sections.joined().compactMap { item -> [BookMenu.StatusChoice]? in
            if case let .markAs(choices) = item { choices } else { nil }
        }.first
        #expect(choices?.map(\.status.displayName) == statuses.map(\.displayName))
        #expect(choices?.filter(\.isCurrent).map(\.status.displayName) == ["Lent to a friend"], "a middle row")
    }

    /// The server moves a book on from To read and Reading, and from nothing.
    @Test("a place saved in a book with one is not a reason to change it", arguments: [0.1, 0.99])
    func keptWhenReadOn(progress: Double) throws {
        let place = ReadiumLocator(
            href: "a", type: "application/xhtml+xml", locations: .init(totalProgression: progress))
        for status in try statuses() {
            #expect(StatusAdvance.statusToSet(
                after: place, current: status, generation: .v3, statuses: try statuses()) == nil, "\(status.name)")
        }
    }

    @Test("a refresh brings the server's, and keeps one this device has yet to send")
    func keptAcrossARefresh() throws {
        let statuses = try statuses()
        let someday = try #require(statuses.last)
        let server = try Captured301.book("Alice")
        var mine = server
        mine.status = someday
        #expect(mine.reconciled(with: server, keepingStatus: true).status?.uuid == someday.uuid)
        #expect(mine.reconciled(with: server).status?.name == "Did not finish")
    }

    /// Deleting one on the website takes it from every book that had it.
    @Test("a book whose status was deleted has none, and is filed by where it was left")
    func deleted() throws {
        var book = try Captured301.book("Alice")
        book.status = nil
        book.position = nil
        #expect(LibraryArrangement.stage(of: book) == .toRead)
        book.position = StoredPosition(
            locator: .init(href: "a", type: "application/xhtml+xml", locations: .init(totalProgression: 0.4)), timestamp: 1)
        #expect(LibraryArrangement.stage(of: book) == .reading)
    }

    @Test("every book is under one of the three filters, whatever its status is called")
    func filed() throws {
        let books: [Book] = try Captured301.decode(from: "books")
        let staged = StagedBooks(books: books, statuses: try statuses())
        #expect(staged.sections.flatMap(\.books).count == books.count)
    }
}

@Suite("What Settings says a reader can do on their server")
struct ServerFeatureTests {
    private func user(_ json: String) throws -> User { try JSONDecoder().decode(User.self, from: Data(json.utf8)) }
    private func server(_ generation: ServerGeneration?, _ version: String? = nil) -> ServerCapabilities {
        var capabilities = ServerCapabilities()
        capabilities.generation = generation
        capabilities.reportedVersion = version
        return capabilities
    }
    private func answers(_ capabilities: ServerCapabilities, _ user: User) -> [String?] {
        ServerFeature.allCases.map { $0.answer(capabilities, for: user)?.words }
    }

    @Test("each answer, by server and by account")
    func answers() throws {
        let admin = try Captured301.decode(User.self, from: "user")
        let reader = try user(#"{"id":"1","permissions":{"bookList":true,"bookProcess":false}}"#)
        let shown = try user(#"{"id":"1","readOnly":true,"permissions":{"bookList":true,"bookProcess":true}}"#)
        #expect(answers(server(.v3), admin) == ["Yes", "Yes", "Yes", "Yes"])
        #expect(answers(server(.v2), admin) == ["Needs Storyteller 3", "Yes", "Needs Storyteller 3", "Yes"])
        #expect(answers(server(.v3), reader) == ["Yes", "Yes", "Yes", "Not with your account"])
        #expect(answers(server(.v3), shown) == .init(repeating: "Not with your account", count: 4))
        // Nothing is said of a server that has not said what it is.
        #expect(answers(server(nil), admin) == [nil, nil, nil, nil])
    }

    @Test("the server by name")
    func name() {
        #expect(server(.v3, "3.0.1").serverName == "3.0.1")
        #expect(server(.v3).serverName == "3")
        #expect(server(.v2).serverName == "2")
        #expect(server(.v3, "2.14.21").serverName == "3.x (reports 2.14.21)")
        #expect(server(nil).serverName == nil)
    }

    /// A box is read at every key, so what is half typed must be told from what
    /// is a number, in any reader's digits.
    @Test("a typed number is read back, in the reader's own digits")
    func typedNumbers() {
        #expect(ShelfWords.typed("1.5") == 1.5)
        #expect(ShelfWords.typed("1,5") == 1.5)
        #expect(ShelfWords.typed(" 200 ") == 200)
        #expect(ShelfWords.typed("٢٠٫٥") == 20.5)
        for none in ["", ".", "ten", "1.2.3", "-", "-4", "nan", "inf", "1e9"] { #expect(ShelfWords.typed(none) == nil, "\(none)") }
        for locale in ["en_US", "de_DE", "ar_EG", "fr_CH"].map(Locale.init(identifier:)) {
            for number in [0, 1, 1.5, 200, 12345.25] {
                #expect(ShelfWords.typed(ShelfWords.box(number, isWhole: false, locale: locale)) == number, "\(locale.identifier) \(number)")
            }
        }
        #expect(ShelfWords.box(12345, isWhole: true, locale: Locale(identifier: "en_US")) == "12345")
    }
}
