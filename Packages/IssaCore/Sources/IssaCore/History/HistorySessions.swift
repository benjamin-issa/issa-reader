import Foundation

/// One line under a session: a place to go back to, and what happened there.
public struct HistoryMoment: Equatable, Sendable, Identifiable {
    public var event: HistoryEvent
    /// For a pause that was followed by a start: how long it lasted, in seconds.
    public var pausedFor: Double?

    public init(event: HistoryEvent, pausedFor: Double? = nil) {
        self.event = event
        self.pausedFor = pausedFor
    }

    public var id: Int64 { event.id }
    public var at: Double { event.at }
    public var place: HistoryPlace { event.place }

    /// A place kept every five minutes, which says when and where and nothing
    /// else.
    public var isQuiet: Bool { event.kind == .tick }
}

/// A stretch of reading or listening, or one thing the server did.
public struct HistorySession: Equatable, Sendable, Identifiable {
    public enum Kind: Sendable {
        case read, listened, readAlong
        /// Another device's place arrived.
        case server
        /// The server's place was older, and this device kept its own.
        case kept
        case wentBack
    }

    public var kind: Kind
    public var source: HistorySource
    /// Newest first, and never empty.
    public var moments: [HistoryMoment]

    init(kind: Kind, source: HistorySource, moments: [HistoryMoment]) {
        self.kind = kind
        self.source = source
        self.moments = moments
    }

    public var id: Int64 { moments[moments.count - 1].id }
    public var start: Double { moments[moments.count - 1].at }
    public var end: Double { moments[0].at }
    public var usedSleepTimer: Bool {
        moments.contains { $0.event.kind == .sleepSet || $0.event.kind == .sleepEnded }
    }
}

/// A book's lines, put together the way its reader would tell them: "I
/// listened for an hour last night, and the sleep timer stopped it."
public enum HistorySessions {
    /// A book left alone for longer than this was put down.
    public static let pauseMilliseconds: Double = 5 * 60 * 1000
    /// And a page left open for longer than this with no move made on it: the
    /// time a slow page takes, and more.
    public static let silenceMilliseconds: Double = 12 * 60 * 1000
    /// The longest a sitting goes without a line, where the reader chose to
    /// have few of them kept. More than this is a night in between.
    public static let nightMilliseconds: Double = 4 * 60 * 60 * 1000
    /// A pause shorter than this is the audio changing files, or a slip of the
    /// thumb.
    public static let blinkMilliseconds: Double = 5 * 1000
    /// How long the way back to a sleep timer's place is offered.
    public static let sleepOfferMilliseconds: Double = 24 * 60 * 60 * 1000

    /// The sessions, newest first.
    public static func of(_ events: [HistoryEvent]) -> [HistorySession] {
        var sessions: [HistorySession] = []
        var open: [HistoryEvent] = []
        for event in inOrder(events) {
            if let last = open.last, !belongTogether(last, event) {
                if let done = session(open) { sessions.append(done) }
                open = []
            }
            open.append(event)
        }
        if let done = session(open) { sessions.append(done) }
        return sessions.reversed()
    }

    private static func inOrder(_ events: [HistoryEvent]) -> [HistoryEvent] {
        events.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
    }

    private static func kind(_ event: HistoryEvent) -> HistorySession.Kind {
        switch event.kind {
        case .serverPlace, .placeBefore: .server
        case .keptPlace, .serverOlder: .kept
        case .wentBack: .wentBack
        default:
            switch event.mode {
            case .reading: .read
            case .listening: .listened
            case .readingAlong: .readAlong
            }
        }
    }

    private static func belongTogether(_ last: HistoryEvent, _ next: HistoryEvent) -> Bool {
        let before = kind(last), after = kind(next)
        let gap = next.at - last.at
        switch after {
        // The two halves of one arrival are written together.
        case .server, .kept: return before == after && gap < 1000
        case .wentBack: return false
        case .read, .listened, .readAlong: break
        }
        // What the server did, and a way back, end where they end.
        guard [.read, .listened, .readAlong].contains(before) else { return false }
        // Reading along is reading with the voice on, and listening with the
        // page up: the voice stops and starts, and the phone goes into a
        // pocket, as its reader pleases.
        guard last.source == next.source, before == after || before == .readAlong || after == .readAlong
        else { return false }
        if stops.contains(last.kind) { return gap <= pauseMilliseconds }
        // Begun again with no word of its having stopped: the app went away in
        // between.
        if (next.kind == .started && before == after) || next.kind == .opened { return gap <= pauseMilliseconds }
        // Audio that was going is still the same audio, however few lines the
        // reader chose to have kept of it.
        if last.mode != .reading { return gap <= nightMilliseconds }
        // A book closed was read until then, unless its quiet places are kept
        // and had stopped coming.
        if next.kind == .closed, last.kind != .tick { return gap <= nightMilliseconds }
        return gap <= silenceMilliseconds
    }

    private static let stops: Set<HistoryEvent.Kind> = [.paused, .closed, .sleepEnded]

    /// One session, its short pauses folded into one line each. Nil for a book
    /// opened and shut again.
    private static func session(_ events: [HistoryEvent]) -> HistorySession? {
        guard let first = events.first, let last = events.last else { return nil }
        var moments: [HistoryMoment] = []
        var previous: HistoryEvent?
        for event in events {
            defer { previous = event }
            if event.kind == .started, let stop = previous, stop.kind == .paused {
                moments.removeLast()
                let gap = event.at - stop.at
                if gap >= blinkMilliseconds { moments.append(HistoryMoment(event: stop, pausedFor: gap / 1000)) }
                continue
            }
            moments.append(HistoryMoment(event: event))
        }
        let opensOnly = events.allSatisfy { $0.kind == .opened || $0.kind == .closed }
        if moments.isEmpty || (opensOnly && samePlace(first.place, last.place)) { return nil }
        return HistorySession(kind: kindOf(events), source: first.source, moments: moments.reversed())
    }

    /// What most of a session was: listening that began with a glance at the
    /// page is listening.
    private static func kindOf(_ events: [HistoryEvent]) -> HistorySession.Kind {
        let own = kind(events[0])
        guard [.read, .listened, .readAlong].contains(own) else { return own }
        let heard = events.count { $0.mode == .listening }
        let along = events.count { $0.mode == .readingAlong }
        if heard == 0, along == 0 { return .read }
        return heard >= along ? .listened : .readAlong
    }

    private static func samePlace(_ one: HistoryPlace, _ other: HistoryPlace) -> Bool {
        guard let a = one.progress else { return one == other }
        guard let b = other.progress else { return false }
        return abs(a - b) < 0.0005
    }

    /// Where the reader last set a sleep timer that has since run out, while
    /// going back there is still the likely thing to want.
    ///
    /// Not once they have gone back, or listened on for as long as makes a
    /// line, or set another; and not after a day.
    public static func sleepTimerPlace(_ events: [HistoryEvent], now: Double) -> HistoryEvent? {
        let ordered = inOrder(events)
        guard let ending = ordered.lastIndex(where: { $0.kind == .sleepEnded }),
              now - ordered[ending].at <= sleepOfferMilliseconds
        else { return nil }
        let movedOn: Set<HistoryEvent.Kind> = [.tick, .wentBack, .sleepSet, .serverPlace]
        guard !ordered[(ending + 1)...].contains(where: { movedOn.contains($0.kind) }) else { return nil }
        return ordered[..<ending].last { $0.kind == .sleepSet }
    }
}

/// What the history says, in the words of the design. Times of day are left to
/// the screen, which knows the reader's clock.
public enum HistoryWords {
    /// A session's title.
    ///
    /// - Parameter device: what this one is called: "this iPhone".
    public static func title(
        of session: HistorySession, device: String, car: String = "CarPlay", watch: String = "Apple Watch",
    ) -> String {
        let place = switch session.source {
        case .car: "with \(car)"
        case .watch: "on \(watch)"
        case .device, .other: "on \(device)"
        }
        return switch session.kind {
        case .read: "Read \(place)"
        case .listened: "Listened \(place)"
        case .readAlong: "Read along \(place)"
        case .server: session.source == .watch ? "Listened on \(watch)" : "Updated from the server"
        case .kept: "Server had an older place"
        case .wentBack: "You went back"
        }
    }

    /// What follows the time in a session's second line, if anything does.
    public static func aside(of session: HistorySession) -> String? {
        switch session.kind {
        case .server: session.source == .other ? "another device" : nil
        case .kept: "kept yours"
        default: nil
        }
    }

    /// A line's title; empty for a quiet one.
    public static func title(of moment: HistoryMoment) -> String {
        switch moment.event.kind {
        case .started: return "Started"
        case .paused: return moment.pausedFor.map { "Paused for \(length($0))" } ?? "Paused"
        case .opened: return "Opened the book"
        case .closed: return "Closed the book"
        case .beforeSkip:
            let seconds = moment.event.seconds ?? 0
            return "Before skipping \(seconds < 0 ? "back" : "ahead") \(length(abs(seconds)))"
        case .beforeMove:
            return moment.event.name.map { "Before going to \(shortChapter($0) ?? $0)" } ?? "Before moving"
        case .sleepSet:
            return moment.event.seconds.map { "Sleep timer set, \(Int(($0 / 60).rounded())) min" }
                ?? "Sleep timer set, end of chapter"
        case .sleepEnded: return "Sleep timer ended"
        case .tick: return ""
        case .serverPlace: return "New place"
        case .placeBefore, .wentBack: return "Your place before"
        case .keptPlace: return "Kept your place"
        case .serverOlder: return "Place on the server"
        }
    }

    /// "45 s", "2 min", "1 hr 5 min": near enough for a pause or a skip.
    public static func length(_ seconds: Double) -> String {
        if seconds < 100 { return "\(Int(seconds.rounded())) s" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    /// "Ch. 11 · 4:12", "Ch. 8 · p. 61", "The Voyage · 29%".
    public static func place(_ place: HistoryPlace) -> String {
        let chapter = place.chapter.map { shortChapter($0) ?? clipped($0, to: 22) }
        let within = place.clock.map(clock) ?? place.page.map { "p. \($0)" } ?? place.progress.map(percent)
        let words = [chapter, within].compactMap(\.self).filter { !$0.isEmpty }
        return words.isEmpty ? "This place" : words.joined(separator: " · ")
    }

    /// The chapters a session went through: "Ch. 10 to 13". By how far through
    /// the book, where they have no numbers.
    public static func span(of session: HistorySession) -> String {
        guard session.kind != .wentBack else { return "" }
        let to = session.moments[0].place
        // The place kept is the one that counts, and not the way from the old
        // one.
        let from = session.kind == .kept ? to : session.moments[session.moments.count - 1].place
        if let a = from.chapter.flatMap(shortChapter), let b = to.chapter.flatMap(shortChapter) {
            return a == b ? a : "\(a) to \(b.dropFirst(chapterPrefix.count))"
        }
        guard let p = from.progress, let q = to.progress else { return "" }
        let first = percent(min(p, q)), last = percent(max(p, q))
        return first == last ? first : "\(first) to \(last)"
    }

    private static let chapterPrefix = "Ch. "

    /// "Ch. 11" for "Chapter 11: What I Heard in the Apple Barrel" and for
    /// "11. What I Heard"; nil for a chapter with no number.
    public static func shortChapter(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = /^(?:chapter|ch\.?)\s+([0-9]{1,4}|[ivxlc]+)\b/.ignoresCase()
        let numbered = /^([0-9]{1,3})(?:$|\s*[.:)\u{2013}\u{2014}\-]\s)/
        if let match = trimmed.prefixMatch(of: named) {
            let number = match.1.uppercased()
            guard number.first?.isNumber == true || isNumeral(number) else { return nil }
            return chapterPrefix + number
        }
        return trimmed.prefixMatch(of: numbered).map { chapterPrefix + $0.1 }
    }

    /// "Chapter XIV" is a number and "Chapter Civil" is a name: up to 99, as
    /// numerals are written.
    private static func isNumeral(_ text: String) -> Bool {
        text.wholeMatch(of: /(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3})/) != nil
    }

    private static func clipped(_ text: String, to most: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > most else { return trimmed }
        return trimmed.prefix(most - 1).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

    private static func percent(_ progress: Double) -> String { "\(Int((progress * 100).rounded()))%" }

    /// "4:12", "1:04:12".
    public static func clock(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds)) : 0
        func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
        return total >= 3600
            ? "\(total / 3600):\(two(total / 60 % 60)):\(two(total % 60))"
            : "\(total / 60):\(two(total % 60))"
    }
}
