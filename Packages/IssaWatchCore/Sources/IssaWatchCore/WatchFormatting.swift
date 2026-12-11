import Foundation
import IssaCore

/// Every number and sentence the Watch's screens build from one, in one
/// place.
///
/// The Watch's rows are short and its numbers are read at a glance, so each
/// is written the one way the design writes it: a length as "11h 40m" with
/// the minutes always two digits beside an hour, a size in the units a
/// person counts in ("640 MB", "1.5 GB"), never the device's locale's idea of
/// either. The words around them are English and fixed, as the rest of the
/// app's are, and a comma for a decimal point inside an English sentence
/// would be half a translation.
public enum WatchText {
    // MARK: - Lengths of time

    /// A length of narration: "11h 40m", "9h 05m", "45m".
    ///
    /// Counted down to the whole minute. Anything under a minute that is not
    /// nothing is "1m": a book with thirty seconds left has not finished.
    public static func duration(_ seconds: Double) -> String {
        guard seconds > 0, let total = seconds.wholeSeconds else { return "0m" }
        let minutes = max(total / 60, 1)
        let hours = minutes / 60
        let rest = minutes % 60
        guard hours > 0 else { return "\(rest)m" }
        return "\(hours)h \(rest < 10 ? "0" : "")\(rest)m"
    }

    /// "4h 12m left".
    public static func timeLeft(_ seconds: Double) -> String {
        "\(duration(seconds)) left"
    }

    /// The line under the hero's title: "Ch 12 · 4h 12m left", or the time
    /// alone where the place names no chapter.
    public static func heroLine(chapterNumber: Int?, left seconds: Double) -> String {
        guard let chapterNumber, chapterNumber > 0 else { return timeLeft(seconds) }
        return "Ch \(chapterNumber) · \(timeLeft(seconds))"
    }

    /// What a row says under a book's title: the time left in a book that
    /// has been started, the book's length for one that has not, and nothing
    /// for a book whose length nobody has said.
    public static func rowDetail(duration: Double?, place: WatchShelf.Place?) -> String? {
        if let place, place.bookTime > 0, place.total > 0 { return timeLeft(place.remaining) }
        guard let duration, duration > 0 else { return nil }
        return self.duration(duration)
    }

    /// "Whole book · 11h 40m", or "Whole book" where the length is unknown.
    public static func wholeBook(duration: Double?) -> String {
        guard let duration, duration > 0 else { return "Whole book" }
        return "Whole book · \(self.duration(duration))"
    }

    /// "Place saved · 4h 12m left": a book taken off the Watch, in the
    /// Library.
    public static func placeSaved(left seconds: Double) -> String {
        "Place saved · \(timeLeft(seconds))"
    }

    // MARK: - Sizes

    /// One size is a thousand of the one below, as sizes are shown everywhere
    /// a person meets them, and as "Keep at most 2 GB" counts.
    private static let megabyte: Double = 1_000_000
    private static let gigabyte: Double = 1_000_000_000

    /// A size: "640 MB", "1.5 GB", "2 GB".
    ///
    /// Whole megabytes below a gigabyte; from there, gigabytes to one place,
    /// with a ".0" left off.
    public static func size(_ bytes: Int64) -> String {
        let megabytes = wholeMegabytes(bytes)
        return megabytes < 1000 ? "\(megabytes) MB" : "\(gigabytes(bytes)) GB"
    }

    // Counted in `Int64` throughout. A size is the server's number, and the
    // older Watches' `Int` is 32 bits: a size that does not fit one must
    // come out as a large number, not stop the app.

    /// To the nearest megabyte, and never nothing for a file that is there.
    private static func wholeMegabytes(_ bytes: Int64) -> Int64 {
        guard bytes > 0 else { return 0 }
        return max(1, Int64((Double(bytes) / megabyte).rounded()))
    }

    /// Gigabytes to one place, as text: "1.5", "2".
    private static func gigabytes(_ bytes: Int64) -> String {
        let tenths = Int64((Double(max(bytes, 0)) / gigabyte * 10).rounded())
        return tenths % 10 == 0 ? String(tenths / 10) : "\(tenths / 10).\(tenths % 10)"
    }

    /// "1.5 GB used · 6.2 GB free", or the first half alone where the Watch
    /// would not say how much it has free.
    public static func storageFooter(used: Int64, free: Int64?) -> String {
        guard let free else { return "\(size(used)) used" }
        return "\(size(used)) used · \(size(free)) free"
    }

    /// "270 of 640 MB": both in the unit of the whole, and the part counted
    /// down, so it reaches the whole only when the whole has arrived.
    public static func progress(written: Int64, total: Int64) -> String {
        let total = max(total, 0)
        let written = min(max(written, 0), total)
        if wholeMegabytes(total) < 1000 {
            return "\(Int64((Double(written) / megabyte).rounded(.down))) of \(wholeMegabytes(total)) MB"
        }
        let tenths = Int64((Double(written) / gigabyte * 10).rounded(.down))
        let part = tenths % 10 == 0 ? String(tenths / 10) : "\(tenths / 10).\(tenths % 10)"
        return "\(part) of \(gigabytes(total)) GB"
    }

    /// "42%". Counted down, so a book is at 100% only when it is all there.
    public static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite else { return "0%" }
        // The sliver is for fractions such as 0.29, which a `Double` holds
        // as a shade under and would otherwise count down to 28.
        return "\(Int((min(max(fraction, 0), 1) * 100 + 1e-9).rounded(.down)))%"
    }

    /// "640 MB · uses Wi-Fi": the line that says what a download will cost,
    /// before the button that starts it.
    public static func downloadSize(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "Size unknown · uses Wi-Fi" }
        return "\(size(bytes)) · uses Wi-Fi"
    }

    /// "The Salt Road needs 840 MB. 310 MB is free."
    ///
    /// What is needed is counted up and what is free counted down. A book is
    /// refused only when it needs more than is free, but the two can be
    /// close enough to round to one number, which would read as room to
    /// spare.
    public static func notEnoughRoom(title: String, needed: Int64, free: Int64) -> String {
        "\(title) needs \(size(needed, countedUp: true)). \(size(free, countedUp: false)) is free."
    }

    /// A size in the units `size(_:)` uses, counted up or down to the last
    /// one shown rather than to the nearest. In whole numbers, so that a
    /// size of exactly 3.4 GB is 3.4 counted either way.
    private static func size(_ bytes: Int64, countedUp: Bool) -> String {
        let bytes = max(bytes, 0)
        func count(_ unit: Int64) -> Int64 {
            bytes / unit + (countedUp && bytes % unit != 0 ? 1 : 0)
        }
        let megabytes = count(1_000_000)
        guard megabytes >= 1000 else { return "\(megabytes) MB" }
        let tenths = count(100_000_000)
        return tenths % 10 == 0 ? "\(tenths / 10) GB" : "\(tenths / 10).\(tenths % 10) GB"
    }

    // MARK: - Removal and finishing

    /// "Remove The Salt Road?"
    public static func removeHeading(title: String) -> String { "Remove \(title)?" }

    /// "You finished The Salt Road"
    public static func finishedHeading(title: String) -> String { "You finished \(title)" }

    /// "It will be removed tomorrow to free 640 MB."
    public static func finishedBody(bytes: Int64) -> String {
        "It will be removed tomorrow to free \(size(bytes))."
    }

    // MARK: - Settings

    /// A playback speed: "1.0×", "1.25×".
    public static func speed(_ rate: Double) -> String {
        // Whatever it is handed: a speed that is not a number is the usual one.
        let rate = rate.isFinite ? min(max(rate, 0), 99) : 1
        let hundredths = Int((rate * 100).rounded())
        let whole = hundredths / 100
        let fraction = hundredths % 100
        let digits = fraction % 10 == 0 ? String(fraction / 10) : (fraction < 10 ? "0\(fraction)" : String(fraction))
        return "\(whole).\(digits)×"
    }

    /// What "Watch speaker" is set to, as its row says it.
    public static func speakerPolicy(_ policy: WatchSettings.SpeakerPolicy) -> String {
        switch policy {
        case .askEachSession: "Ask each session"
        case .alwaysAllow: "Always allow"
        case .never: "Never"
        }
    }

    // MARK: - Sign-in

    /// "Code lasts 15 minutes": the server's own lifetime for the code on
    /// screen, in whole minutes, and never less than one.
    public static func codeLifetime(seconds: Int) -> String {
        let minutes = max(1, Int((Double(max(seconds, 0)) / 60).rounded()))
        return minutes == 1 ? "Code lasts 1 minute" : "Code lasts \(minutes) minutes"
    }

    /// A sign-in code read out a character at a time, for VoiceOver, which
    /// would otherwise try to pronounce it.
    public static func spokenCode(_ code: String) -> String {
        code.filter { $0.isLetter || $0.isNumber }.map(String.init).joined(separator: " ")
    }

    /// A library's address as a person would say it: "library.example.com",
    /// without the scheme.
    public static func host(_ server: String) -> String {
        guard let url = URL(string: server) else { return server }
        return ServerAddress.bare(url)
    }
}
