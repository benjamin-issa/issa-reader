import Foundation

/// How well a read-along's narration was matched to its text. Storyteller 3's
/// letters, S best, and its own words for what each means.
public enum AlignmentGrade: String, Codable, Hashable, Sendable, CaseIterable {
    case s = "S", a = "A", b = "B", c = "C", d = "D", f = "F"

    /// "Strong match".
    public var title: String {
        switch self {
        case .s: "Excellent match"
        case .a: "Strong match"
        case .b: "Good match"
        case .c: "Fair match"
        case .d: "Weak match"
        case .f: "Failed match"
        }
    }

    /// What it means for the reader.
    public var meaning: String {
        switch self {
        case .s: "Practically all of the book is matched to the narration."
        case .a: "Nearly all of the book is matched to the narration."
        case .b: "Most of the book is matched to the narration. You may notice a few gaps."
        case .c: "Much of the book is matched to the narration. Expect some gaps."
        case .d: "A good part of the book isn’t matched to the narration."
        case .f: "Too little of the book is matched to the narration to follow along."
        }
    }
}

/// The result of making a read-along, on 3.x: `alignmentSummary` on a book.
public struct AlignmentSummary: Codable, Hashable, Sendable {
    public var grade: AlignmentGrade?
    /// 0...100. How much of the text has narration.
    public var sentenceCoverage: Double?
    /// 0...100. How much of the narration has text.
    public var audioCoverage: Double?

    public init(grade: AlignmentGrade?, sentenceCoverage: Double? = nil, audioCoverage: Double? = nil) {
        self.grade = grade
        self.sentenceCoverage = sentenceCoverage
        self.audioCoverage = audioCoverage
    }

    private enum CodingKeys: String, CodingKey { case grade, sentenceCoverage, audioCoverage }

    /// Leniently, and never failing: it is inside every book of the catalogue,
    /// and a letter this app does not know is a book without a grade.
    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        grade = (try? container?.decodeIfPresent(AlignmentGrade.self, forKey: .grade)) ?? nil
        sentenceCoverage = (try? container?.decodeIfPresent(Double.self, forKey: .sentenceCoverage)) ?? nil
        audioCoverage = (try? container?.decodeIfPresent(Double.self, forKey: .audioCoverage)) ?? nil
    }

    /// "96% of sentences, 98% of the audio", with whichever is known.
    public var coverage: String? {
        let parts = [
            sentenceCoverage.flatMap(Self.percent).map { "\($0) of sentences" },
            audioCoverage.flatMap(Self.percent).map { "\($0) of the audio" },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Down, so that nothing short of all of it is said to be.
    public static func percent(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return "\(Int(min(max(value, 0), 100)))%"
    }
}

/// Work a 3.x server is doing on a book, or has lined up: `processingJob`.
public struct ProcessingJob: Codable, Hashable, Sendable {
    /// QUEUED, RUNNING or PAUSED.
    public var status: String?
    public var stage: String?
    /// 0...1, within the stage.
    public var progress: Double?
    /// What the work is: `book_align`, or `book_transcode`, which is the audio
    /// being put in another format.
    public var type: String?

    public init(status: String?, stage: String? = nil, progress: Double? = nil, type: String? = nil) {
        self.status = status
        self.stage = stage
        self.progress = progress
        self.type = type
    }

    /// The work is on the book's read-along. One that does not say is taken to be.
    public var isReadAlong: Bool { type == nil || type == "book_align" }

    private enum CodingKeys: String, CodingKey { case status, stage, progress, type }

    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        status = (try? container?.decodeIfPresent(String.self, forKey: .status)) ?? nil
        stage = (try? container?.decodeIfPresent(String.self, forKey: .stage)) ?? nil
        progress = (try? container?.decodeIfPresent(Double.self, forKey: .progress)) ?? nil
        type = (try? container?.decodeIfPresent(String.self, forKey: .type)) ?? nil
    }
}

/// Where a book stands with having a read-along, for its page: one answer from
/// the several things the two generations say.
public struct ReadAlongState: Hashable, Sendable {
    /// What the server is doing about it now.
    public enum Work: Hashable, Sendable {
        /// Asked for, behind other books.
        case waiting
        /// Held by someone on the server until they let it go on.
        case paused
        /// Being made: which step of how many, what the step is, and how far
        /// through it, 0...1.
        case making(step: Int, of: Int, stage: Stage, progress: Double?)
    }

    public enum Stage: Hashable, Sendable {
        case preparing, listening, matching

        public var words: String {
            switch self {
            case .preparing: "getting the audiobook ready"
            case .listening: "listening to the audiobook"
            case .matching: "matching the text"
            }
        }
    }

    /// Whether there is one to read now. While another is being made, the one
    /// there is keeps working.
    public var isMade: Bool
    public var work: Work?
    /// The last try did not get to the end, and there is none from before.
    public var isUnfinished: Bool
    /// An ebook and an audiobook are here to make one from.
    public var canBeMade: Bool
    /// How good the one there is is. 3.x only, and not for one it did not make.
    public var summary: AlignmentSummary?

    public init(of book: Book) {
        let readaloud = book.readaloud
        isMade = book.hasFinishedReadalong
        canBeMade = book.ebook != nil && book.ebook?.missing != true
            && book.audiobook != nil && book.audiobook?.missing != true
        summary = isMade && book.alignmentSummary?.grade != nil ? book.alignmentSummary : nil
        work = Self.work(readaloud: readaloud, job: book.processingJob.flatMap { $0.isReadAlong ? $0 : nil })
        isUnfinished = !isMade && work == nil && ["STOPPED", "ERROR"].contains(readaloud?.status)
    }

    private static func work(readaloud: ReadaloudFormat?, job: ProcessingJob?) -> Work? {
        let status = job?.status ?? readaloud?.status
        switch status {
        case "QUEUED", "CREATED":
            return .waiting
        case "PAUSED":
            return .paused
        case "RUNNING", "PROCESSING":
            let progress = (job?.progress ?? readaloud?.stageProgress)?.asProgression
            // 3.x listens and matches. 2.x has a step before, in which it cuts
            // the audio up.
            switch job?.stage ?? readaloud?.currentStage {
            case "SPLIT_TRACKS": return .making(step: 1, of: 3, stage: .preparing, progress: progress)
            case "TRANSCRIBE_CHAPTERS":
                return job == nil
                    ? .making(step: 2, of: 3, stage: .listening, progress: progress)
                    : .making(step: 1, of: 2, stage: .listening, progress: progress)
            case "SYNC_CHAPTERS":
                return job == nil
                    ? .making(step: 3, of: 3, stage: .matching, progress: progress)
                    : .making(step: 2, of: 2, stage: .matching, progress: progress)
            default: return .making(step: 1, of: job == nil ? 3 : 2, stage: .preparing, progress: nil)
            }
        default:
            return nil
        }
    }

    /// "Step 1 of 2: listening to the audiobook, 42%".
    public static func line(for work: Work) -> String {
        switch work {
        case .waiting: "It’s working on other books first."
        case .paused: "It goes on when it’s resumed on your server."
        case let .making(step, count, stage, progress):
            "Step \(step) of \(count): \(stage.words)" + (progress.map { ", \(Int($0 * 100))%" } ?? "")
        }
    }
}

public extension Book {
    /// Whether there is a finished read-along to open: the file, and not one the
    /// server is still on its first try at.
    ///
    /// The server's status is about the copy it is building. While it makes one
    /// again the status leaves ALIGNED, for hours sometimes, and the file it
    /// serves is the one from before, whole. Going by the status alone took a
    /// reader's read-along away for as long as that took. A finished one is known
    /// by what only finishing gives it: a length, a date, or a grade.
    var hasFinishedReadalong: Bool {
        guard let readaloud, readaloud.filepath != nil, readaloud.missing != true else { return false }
        return readaloud.isAligned || (readaloud.duration ?? 0) > 0 || alignedAt != nil || alignmentSummary != nil
    }
}

/// What a tap on a read-along's controls asks the server for.
public enum ReadAlongRequest: Hashable, Sendable {
    /// Make one, or go on with one that stopped.
    case make
    /// Match the text again, from what was heard the last time.
    case matchAgain
    /// From nothing.
    case startOver

    /// `restart` on `POST /books/{uuid}/process`.
    var restart: String? {
        switch self {
        case .make: nil
        case .matchAgain: "sync"
        case .startOver: "full"
        }
    }
}
