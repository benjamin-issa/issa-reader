import Foundation
import IssaCore

/// Every word and number the Watch's player, its sound screens and its
/// complications show.
///
/// In one place, and with no interface behind it, for two reasons. The copy is
/// the design's and is meant to be used exactly, so it is written down once
/// and a test reads it back. And the numbers are where a small screen goes
/// wrong quietly: a length said as "5h 2m" in one row and "5h 02m" in the
/// next, or a clock that reads "0:60".
public enum WatchPlayerText {
    // MARK: - Titles

    public static let nowPlayingTitle = "Now Playing"
    public static let moreTitle = "More"
    public static let soundTitle = "Sound"
    public static let bookmarkTitle = "Bookmark"
    public static let speedTitle = "Speed"
    public static let chaptersTitle = "Chapters"
    public static let sleepTimerTitle = "Sleep timer"
    /// The speaker question is the app's, asked before any book's screen.
    public static let appTitle = "Issa Reader"

    // MARK: - Times

    /// A length of narration, or a place in a book counted from its start:
    /// "4h 12m", "9h 05m", "42m".
    ///
    /// Whole minutes, counted down and never rounded up, with one exception:
    /// anything short of a minute that is not nothing is "1m", so that a book
    /// with half a minute left is not said to have none. Minutes are two
    /// digits beside an hour, as a clock's are, so a column of these lines up.
    public static func duration(_ seconds: TimeInterval) -> String {
        guard seconds > 0, let total = seconds.rounded(.down).wholeSeconds else { return "0m" }
        guard total >= 60 else { return "1m" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return hours > 0 ? "\(hours)h \(twoDigits(minutes))m" : "\(minutes)m"
    }

    /// "4h 12m left".
    public static func left(_ seconds: TimeInterval) -> String {
        "\(duration(seconds)) left"
    }

    /// "4h 12m left in the book".
    public static func leftInBook(_ seconds: TimeInterval) -> String {
        "\(left(seconds)) in the book"
    }

    /// Time into a chapter, as a player's clock: "6:20", "1:06:20".
    public static func clock(_ seconds: TimeInterval) -> String {
        guard seconds > 0, let total = seconds.rounded(.down).wholeSeconds else { return "0:00" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        return hours > 0
            ? "\(hours):\(twoDigits(minutes)):\(twoDigits(rest))"
            : "\(minutes):\(twoDigits(rest))"
    }

    /// Time left in a chapter: "−12:20". The sign is a minus, not a hyphen.
    public static func remainingClock(_ seconds: TimeInterval) -> String {
        "\(minus)\(clock(seconds))"
    }

    /// The same two numbers to the minute, for a screen that is dimmed: a
    /// figure that changes every second is the one thing a lowered wrist
    /// should not show. "6m", and "−12m".
    public static func dimmedClock(_ seconds: TimeInterval) -> String {
        // Minutes gone, so the first minute of a chapter is "0m": nothing has
        // gone yet.
        seconds < 60 ? "0m" : duration(seconds)
    }
    public static func dimmedRemainingClock(_ seconds: TimeInterval) -> String {
        "\(minus)\(duration(seconds))"
    }

    static let minus = "\u{2212}"

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    // MARK: - Now Playing

    /// The small caps line over a chapter's title: "CHAPTER 12". The number
    /// counts the book's chapters from one.
    public static func chapterLabel(number: Int) -> String {
        "CHAPTER \(max(number, 1))"
    }

    /// A chapter said in a sentence: "Chapter 15".
    public static func chapterName(number: Int) -> String {
        "Chapter \(max(number, 1))"
    }

    /// The chapter's own title, where it says more than its number does.
    ///
    /// Nil for a title that is not one (an archive path, which is what a
    /// document the contents does not list is called) and for one that only
    /// repeats the line above it: a book whose twelfth chapter is titled
    /// "Chapter 12", "Chapter Twelve" or "XII" would otherwise say so twice.
    public static func chapterTitle(_ title: String, number: Int) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"),
              !trimmed.hasSuffix(".xhtml"), !trimmed.hasSuffix(".html"), !trimmed.hasSuffix(".xml")
        else { return nil }
        return saysOnlyItsNumber(trimmed, number: max(number, 1)) ? nil : trimmed
    }

    /// Whether a title is its chapter's number and no more, however the
    /// book writes numbers: in figures, in words or in Roman numerals, with
    /// "Chapter" before it or without.
    private static func saysOnlyItsNumber(_ title: String, number: Int) -> Bool {
        var said = title.lowercased()
        if said.hasPrefix("chapter") { said.removeFirst("chapter".count) }
        said = said.replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".:")))
        return said == String(number) || said == words(for: number) || said == roman(number)
    }

    /// A number in English words, as a chapter heading spells it:
    /// "twenty one", "one hundred and four". Up to 999; no book has more
    /// chapters than that, and a longer number is nil.
    private static func words(for number: Int) -> String? {
        let units = [
            "", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
            "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        ]
        let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        guard (1 ... 999).contains(number) else { return nil }
        let below = number % 100
        var parts: [String] = []
        if number >= 100 { parts += [units[number / 100], "hundred"] }
        if below > 0, number >= 100 { parts.append("and") }
        if below >= 20 {
            parts.append(tens[below / 10])
            if below % 10 > 0 { parts.append(units[below % 10]) }
        } else if below > 0 {
            parts.append(units[below])
        }
        return parts.joined(separator: " ")
    }

    /// A number in Roman numerals, in lower case: "xii".
    private static func roman(_ number: Int) -> String? {
        guard (1 ... 999).contains(number) else { return nil }
        let figures: [(Int, String)] = [
            (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"), (40, "xl"),
            (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i"),
        ]
        var left = number
        var numeral = ""
        for (value, figure) in figures {
            while left >= value {
                numeral += figure
                left -= value
            }
        }
        return numeral
    }

    public static let backFifteen = "Back 15 seconds"
    public static let forwardThirty = "Forward 30 seconds"
    public static let play = "Play"
    public static let pause = "Pause"

    // MARK: - More

    /// A speed as its row shows it: "1.0×", "1.25×".
    public static func speed(_ rate: Double) -> String {
        let legal = rate.isFinite ? rate : 1
        let tenths = (legal * 10).rounded()
        let isTenth = abs(legal * 10 - tenths) < 1e-6
        return String(format: isTenth ? "%.1f×" : "%.2f×", locale: posix, legal)
    }

    /// Where in the list of chapters: "12 of 38".
    public static func chapters(number: Int, of count: Int) -> String {
        "\(max(number, 1)) of \(max(count, 1))"
    }

    public static let sleepTimerOff = "Off"
    public static let sleepTimerEndOfChapter = "End of chapter"
    /// A sleep timer's length as a choice: "15 min".
    public static func sleepTimerChoice(minutes: Int) -> String { "\(minutes) min" }

    public static let addBookmark = "Add bookmark"
    public static let historyTitle = "Sync history"
    public static let historyIsEmpty = "Nothing here yet. Places are kept as you listen."
    public static let historyHint = "Tap a place to go back to it. The place you leave is kept here too."
    public static let playOnPhone = "Play on iPhone"
    /// The output row before anything has said where the sound will go.
    public static let soundRow = "Sound"

    // MARK: - Sound

    public static let watchSpeaker = "Watch speaker"
    public static let usesMoreBattery = "Uses more battery"
    public static let change = "Change"
    public static let chooseHeadphones = "Choose headphones"

    public static let speakerQuestion = "Play on the Watch speaker?"
    public static let speakerQuestionBody = "It uses noticeably more battery."
    public static let playOnSpeaker = "Play on speaker"

    public static let connectHeadphones = "Connect headphones"
    /// Says where headphones are chosen, since no call a Watch app can make
    /// opens that list, and that the screen is listening for them.
    public static let connectHeadphonesBody =
        "Open Control Centre, tap AirPlay and choose your headphones. The book starts when they connect."
    /// Said where no call can put the system's own list of outputs on screen:
    /// the Watch has a route it could use, and has been told not to. The
    /// same sentence: where to connect them is the same place.
    public static let connectInControlCentre = connectHeadphonesBody
    public static let tryAgain = "Try again"

    public static let noSpeakerWhileCharging = "No speaker while charging"
    public static let noSpeakerWhileChargingBody = "Connect headphones to listen."

    public static let soundBusy = "Sound is busy"
    public static let soundBusyBody = "A call or another app is using the sound. Try again when it's finished."

    public static let paused = "Paused"
    /// "AirPods Pro disconnected".
    public static func disconnected(_ name: String?) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "\(trimmed.isEmpty ? "Headphones" : trimmed) disconnected"
    }

    // MARK: - Where you left off

    public static let pickedUpFromPhone = "Picked up from iPhone"
    public static let pickedUpFromAnotherDevice = "Picked up from another device"
    /// "Back to 4h 12m": the other place, counted from the start of the book.
    public static func backTo(place seconds: TimeInterval) -> String {
        "Back to \(duration(seconds))"
    }

    public static let playingOnPhone = "Playing on iPhone"
    /// Home's row for the Watch's own book while it sounds.
    public static let playingOnWatch = "Playing on Watch"
    public static let readyOnPhone = "Ready on iPhone"
    /// "From 5h 02m. The Watch has stopped."
    public static func handedOff(from seconds: TimeInterval) -> String {
        "From \(duration(seconds)). The Watch has stopped."
    }
    public static let backToWatch = "Back to Watch"

    public static let bookmarkAdded = "Bookmark added"
    /// "5h 02m, Chapter 15. It will show on your iPhone too."
    ///
    /// - Parameter chapterNumber: nil for a book with no chapters to count.
    public static func bookmarkAddedBody(place seconds: TimeInterval, chapterNumber: Int?) -> String {
        let place = chapterNumber.map { "\(duration(seconds)), \(chapterName(number: $0))" }
            ?? duration(seconds)
        return "\(place). It will show on your iPhone too."
    }

    // MARK: - A book that will not play

    public static let wontPlay = "This book won't play"
    public static let wontPlayBody = "Try downloading it again."

    // MARK: - Glances

    public static let continueLabel = "CONTINUE"
    /// "43%".
    public static func percent(_ progress: Double) -> String {
        ReadingProgress.percentText(progress)
    }

    /// The one line of text a watch face has room for: "Salt Road · 4h 12m
    /// left". The title loses a leading article, which is the first thing a
    /// line this short cannot afford.
    public static func inline(title: String, remaining: TimeInterval?) -> String {
        let short = shortTitle(title)
        guard let remaining, remaining.isFinite, remaining > 0 else { return short }
        return "\(short) · \(left(remaining))"
    }

    /// A title without its leading "The", "A" or "An".
    public static func shortTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for article in ["The ", "A ", "An "] where trimmed.count > article.count {
            if trimmed.lowercased().hasPrefix(article.lowercased()) {
                return String(trimmed.dropFirst(article.count))
            }
        }
        return trimmed
    }

    /// Numbers are written the one way whatever the Watch's region: the words
    /// around them are English.
    private static let posix = Locale(identifier: "en_US_POSIX")
}
