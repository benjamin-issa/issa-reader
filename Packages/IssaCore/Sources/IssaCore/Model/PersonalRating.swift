import Foundation

/// What a reader thinks of a book: their stars, a score for each of their own
/// categories, and a review. Theirs alone: no one else on the server sees it.
///
/// The categories are Storyteller 3's. Storyteller 2 keeps the stars and the
/// review, and a book there never has any.
public struct PersonalRating: Codable, Hashable, Sendable {
    /// 0...5, and not always a whole number: 3.x averages the category scores.
    public var rating: Double?
    public var review: String?
    /// Category id → 0...5. An id the reader's list no longer has is kept and
    /// shown, or the score could never be taken away.
    public var dimensions: [String: Double]?

    public init(rating: Double? = nil, review: String? = nil, dimensions: [String: Double]? = nil) {
        self.rating = rating
        self.review = review
        self.dimensions = dimensions
    }

    private enum CodingKeys: String, CodingKey { case rating, review, dimensions }

    /// Leniently, because this comes inside every book of a 3.x catalogue: a
    /// score of the wrong shape must not cost the reader the book.
    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        rating = ((try? container?.decodeIfPresent(Double.self, forKey: .rating)) ?? nil).flatMap(StarRating.clamped)
        review = (try? container?.decodeIfPresent(String.self, forKey: .review)) ?? nil
        dimensions = ((try? container?.decodeIfPresent([String: Double].self, forKey: .dimensions)) ?? nil)?
            .compactMapValues(StarRating.clamped)
    }

    /// The review, when there are words in it.
    public var words: String? {
        guard let review, !review.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return review
    }

    /// The scores that say something. No stars is no score.
    public var scores: [String: Double] { (dimensions ?? [:]).filter { $0.value > 0 } }

    public var isEmpty: Bool { rating == nil && words == nil && scores.isEmpty }

    /// What the category scores come to, as the server works it out.
    public var average: Double? { Self.average(of: scores) }

    public static func average(of scores: [String: Double]) -> Double? {
        guard !scores.isEmpty else { return nil }
        return (scores.values.reduce(0, +) / Double(scores.count) * 100).rounded() / 100
    }

    /// Whether the stars are what the scores come to, and so move with them.
    public var followsScores: Bool {
        guard let average else { return false }
        guard let rating else { return true }
        return abs(rating - average) < 0.005
    }

    /// This, with other stars, or with none.
    ///
    /// Taking the stars away takes only them. Where there are category scores
    /// there is always a figure, so they go back to saying it: the server holds
    /// no score without stars, and would throw the scores away with them.
    public func settingStars(_ stars: Double?) -> PersonalRating {
        var changed = self
        changed.rating = stars.flatMap(StarRating.clamped) ?? average
        return changed
    }

    /// The stars as a figure: "4", "4.2", "4.25".
    public static func text(_ rating: Double) -> String {
        rating.formatted(.number.precision(.fractionLength(0 ... 2)))
    }

    // MARK: - Changes

    public enum Field: String, Codable, Hashable, Sendable, CaseIterable {
        case rating, review, dimensions
    }

    /// Which parts differ from `other`. What is sent: a part the reader did not
    /// touch is left as the server has it, which may be newer.
    public func changes(from other: PersonalRating) -> Set<Field> {
        var fields: Set<Field> = []
        if rating != other.rating { fields.insert(.rating) }
        if words != other.words { fields.insert(.review) }
        if scores != other.scores {
            // The server works the stars out from scores sent alone. Saying both
            // keeps the figure the reader saw.
            fields.formUnion([.dimensions, .rating])
        }
        return fields
    }
}

/// One of a reader's own categories, from `GET /api/v2/user/settings` on 3.x.
/// They are edited on Storyteller's website and not here.
public struct RatingDimension: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }

    /// What the server uses for a reader who has not chosen their own.
    public static let standard: [RatingDimension] = [
        .init(id: "plot", label: "Plot"),
        .init(id: "personal", label: "Personal"),
        .init(id: "pleasure", label: "Pleasure"),
        .init(id: "purpose", label: "Purpose"),
        .init(id: "prose", label: "Prose"),
    ]

    /// The categories to show for a book: the reader's, and any it was scored in
    /// since taken off their list.
    public static func shown(_ chosen: [RatingDimension]?, scored rating: PersonalRating?) -> [RatingDimension] {
        let list = chosen.flatMap { $0.isEmpty ? nil : $0 } ?? standard
        let known = Set(list.map(\.id))
        return list + (rating?.scores.keys.filter { !known.contains($0) }.sorted() ?? [])
            .map { .init(id: $0, label: $0) }
    }
}
