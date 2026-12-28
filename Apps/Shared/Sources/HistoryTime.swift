import Foundation

/// The history's days and times, by the reader's own clock. Moments are in
/// milliseconds since 1970, as the history keeps them.
struct HistoryTime {
    let now: Double
    var calendar = Calendar.autoupdatingCurrent
    var locale = Locale.autoupdatingCurrent

    private func date(_ at: Double) -> Date { Date(timeIntervalSince1970: at / 1000) }

    private func format(
        _ date: Date.FormatStyle.DateStyle? = nil, _ time: Date.FormatStyle.TimeStyle? = nil,
    ) -> Date.FormatStyle {
        Date.FormatStyle(date: date, time: time, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    /// The day a moment was in, to group by.
    func dayStart(_ at: Double) -> Date { calendar.startOfDay(for: date(at)) }

    /// "10:57 PM", or "22:57".
    func clock(_ at: Double) -> String { date(at).formatted(format(.omitted, .shortened)) }

    /// "Today", "Yesterday", "Sunday 27 December".
    func day(_ at: Double) -> String {
        let today = calendar.startOfDay(for: date(now))
        let day = dayStart(at)
        if day == today { return "Today" }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        return date(at).formatted(format().weekday(.wide).day().month(.wide))
    }

    /// "10:41 – 11:27 PM": the half of the day once, where both are in it.
    func range(_ from: Double, _ to: Double) -> String {
        let first = clock(from), last = clock(to)
        guard first != last else { return first }
        let half = String(last.reversed().prefix { !$0.isNumber }.reversed())
        let hasHalf = !half.allSatisfy(\.isWhitespace) && first.hasSuffix(half)
        return "\(hasHalf ? String(first.dropLast(half.count)) : first) – \(last)"
    }

    /// When a place was last saved, to follow "Last saved there": "just now",
    /// "yesterday, 11:27 PM".
    func lastSaved(_ at: Double) -> String {
        if now - at < 60_000 { return "just now" }
        let day = day(at)
        return "\(["Today", "Yesterday"].contains(day) ? day.lowercased() : day), \(clock(at))"
    }
}
