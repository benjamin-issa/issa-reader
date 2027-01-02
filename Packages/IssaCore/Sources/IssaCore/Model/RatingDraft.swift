import Foundation

/// What a reader thinks of a book, while they are saying it.
///
/// Where there are category scores the stars are their average, and move with
/// them, until the reader taps a star of their own.
public struct RatingDraft: Equatable, Sendable {
    public let original: PersonalRating
    public private(set) var value: PersonalRating
    /// The reader has said the stars themselves, and they do not move.
    private var isOwn: Bool

    public init(_ original: PersonalRating?) {
        self.original = original ?? .init()
        value = self.original
        isOwn = value.rating != nil && !value.followsScores
    }

    public var stars: Double? { value.rating }
    public var review: String {
        get { value.review ?? "" }
        set { value.review = newValue }
    }

    public var isChanged: Bool { !value.changes(from: original).isEmpty }

    /// Taps a star. The one already tapped is taken away, and the stars go back
    /// to saying what the scores come to.
    public mutating func tapStar(_ star: Int) {
        let clears = isOwn && value.rating == Double(star)
        value = value.settingStars(clears ? nil : Double(star))
        isOwn = !clears
    }

    /// Scores a category, or takes the score away when it is the one there.
    public mutating func tapScore(_ star: Int, for id: String) {
        var scores = value.dimensions ?? [:]
        scores[id] = scores[id] == Double(star) ? nil : Double(star)
        value.dimensions = scores
        if !isOwn { value.rating = value.average }
    }

    public func score(for id: String) -> Double? { value.scores[id] }

    /// "Use that": the average, in place of the reader's own stars.
    public mutating func useAverage() {
        value.rating = value.average
        isOwn = false
    }

    public enum Note: Hashable, Sendable {
        case average(String)
        case own(stars: String, average: String)
    }

    /// What is said under the stars. Nothing where there are no scores.
    public var note: Note? {
        guard let average = value.average, let stars = value.rating else { return nil }
        let text = PersonalRating.text(stars)
        return isOwn && !value.followsScores
            ? .own(stars: text, average: PersonalRating.text(average)) : .average(text)
    }
}
