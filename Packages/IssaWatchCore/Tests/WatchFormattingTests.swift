import Foundation
import Testing

@testable import IssaWatchCore

/// Every number the Watch's rows and sheets show, against the design's own
/// examples.
@Suite("Watch formatting")
struct WatchFormattingTests {
    /// Lengths in seconds, and how each is said.
    static let durations: [(Double, String)] = [
        (42_000, "11h 40m"),
        (32_700, "9h 05m"),
        // A second short of 14h 23m: counted down, not rounded up.
        (51_779, "14h 22m"),
        (3_600, "1h 00m"),
        (2_700, "45m"),
        (30, "1m"),
        (0, "0m"),
        (-5, "0m"),
        (.nan, "0m"),
        (.infinity, "0m"),
        (1e300, "0m"),
    ]

    @Test("a length is hours and two-digit minutes, or minutes alone", arguments: durations)
    func duration(_ seconds: Double, _ text: String) {
        #expect(WatchText.duration(seconds) == text)
    }

    @Test("time left, with the chapter where there is one")
    func timeLeft() {
        let left = 4 * 3600.0 + 12 * 60
        #expect(WatchText.timeLeft(left) == "4h 12m left")
        #expect(WatchText.heroLine(chapterNumber: 12, left: left) == "Ch 12 · 4h 12m left")
        #expect(WatchText.heroLine(chapterNumber: nil, left: left) == "4h 12m left")
        #expect(WatchText.heroLine(chapterNumber: 0, left: left) == "4h 12m left")
        #expect(WatchText.placeSaved(left: left) == "Place saved · 4h 12m left")
    }

    @Test("a row says the time left once a book is started, its length before")
    func rowDetail() {
        let started = WatchShelf.Place(bookTime: 3600, total: 3600 + 9 * 3600 + 5 * 60, timestamp: 1)
        #expect(WatchText.rowDetail(duration: 40_000, place: started) == "9h 05m left")
        let untouched = WatchShelf.Place(bookTime: 0, total: 40_000, timestamp: 1)
        #expect(WatchText.rowDetail(duration: 14 * 3600 + 22 * 60, place: untouched) == "14h 22m")
        #expect(WatchText.rowDetail(duration: 14 * 3600 + 22 * 60, place: nil) == "14h 22m")
        #expect(WatchText.rowDetail(duration: nil, place: nil) == nil)
        #expect(WatchText.rowDetail(duration: 0, place: nil) == nil)
    }

    @Test("the download sheet's two lines")
    func downloadSheet() {
        #expect(WatchText.wholeBook(duration: 11 * 3600 + 40 * 60) == "Whole book · 11h 40m")
        #expect(WatchText.wholeBook(duration: nil) == "Whole book")
        #expect(WatchText.downloadSize(640_000_000) == "640 MB · uses Wi-Fi")
        #expect(WatchText.downloadSize(nil) == "Size unknown · uses Wi-Fi")
        #expect(WatchText.downloadSize(0) == "Size unknown · uses Wi-Fi")
    }

    static let sizes: [(Int64, String)] = [
        (640_000_000, "640 MB"),
        (310_400_000, "310 MB"),
        (1_500_000_000, "1.5 GB"),
        (6_200_000_000, "6.2 GB"),
        (2_000_000_000, "2 GB"),
        (999_400_000, "999 MB"),
        (999_600_000, "1 GB"),
        (1_040_000_000, "1 GB"),
        (1_060_000_000, "1.1 GB"),
        (400_000, "1 MB"),
        (0, "0 MB"),
        (-12, "0 MB"),
        (16_000_000_000, "16 GB"),
    ]

    @Test("a size is whole megabytes, then gigabytes to one place", arguments: sizes)
    func size(_ bytes: Int64, _ text: String) {
        #expect(WatchText.size(bytes) == text)
    }

    @Test("the storage footer, with and without the room that is free")
    func storageFooter() {
        #expect(WatchText.storageFooter(used: 1_500_000_000, free: 6_200_000_000) == "1.5 GB used · 6.2 GB free")
        #expect(WatchText.storageFooter(used: 640_000_000, free: nil) == "640 MB used")
    }

    @Test("progress is counted in the unit of the whole, and counted down")
    func progress() {
        #expect(WatchText.progress(written: 270_000_000, total: 640_000_000) == "270 of 640 MB")
        #expect(WatchText.progress(written: 639_999_999, total: 640_000_000) == "639 of 640 MB")
        #expect(WatchText.progress(written: 640_000_000, total: 640_000_000) == "640 of 640 MB")
        #expect(WatchText.progress(written: 1_250_000_000, total: 3_200_000_000) == "1.2 of 3.2 GB")
        #expect(WatchText.progress(written: 0, total: 3_200_000_000) == "0 of 3.2 GB")
        // More than the whole is the whole; less than nothing is nothing.
        #expect(WatchText.progress(written: 900_000_000, total: 640_000_000) == "640 of 640 MB")
        #expect(WatchText.progress(written: -1, total: 640_000_000) == "0 of 640 MB")
    }

    static let percentages: [(Double, String)] = [
        (0.42, "42%"), (0.429, "42%"), (0.29, "29%"), (0.999, "99%"), (1.0, "100%"), (1.7, "100%"),
        (-0.2, "0%"), (.nan, "0%"),
    ]

    @Test("a percentage is counted down and stays between 0 and 100", arguments: percentages)
    func percent(_ fraction: Double, _ text: String) {
        #expect(WatchText.percent(fraction) == text)
    }

    @Test("the sentences that name a book")
    func sentences() {
        #expect(WatchText.notEnoughRoom(title: "The Time Machine", needed: 640_000_000, free: 310_000_000)
            == "The Time Machine needs 640 MB. 310 MB is free.")
        #expect(WatchText.removeHeading(title: "Dracula") == "Remove Dracula?")
        #expect(WatchText.finishedHeading(title: "Dracula") == "You finished Dracula")
        #expect(WatchText.finishedBody(bytes: 640_000_000) == "It will be removed tomorrow to free 640 MB.")
    }

    /// A refused book needs more than is free, but the two can be close
    /// enough to print as one number, which reads as room to spare.
    @Test("Not enough room counts what is needed up and what is free down, so the two never read as one")
    func notEnoughRoomNeverReadsAsEnough() {
        #expect(WatchText.notEnoughRoom(title: "Emma", needed: 3_400_000_000, free: 3_370_000_000)
            == "Emma needs 3.4 GB. 3.3 GB is free.")
        #expect(WatchText.notEnoughRoom(title: "Emma", needed: 3_310_000_000, free: 3_290_000_000)
            == "Emma needs 3.4 GB. 3.2 GB is free.")
        #expect(WatchText.notEnoughRoom(title: "Dracula", needed: 839_600_000, free: 839_500_000)
            == "Dracula needs 840 MB. 839 MB is free.")
        #expect(WatchText.notEnoughRoom(title: "Dracula", needed: 999_500_000, free: 999_400_000)
            == "Dracula needs 1 GB. 999 MB is free.")
        // A size in whole units is said as it is.
        #expect(WatchText.notEnoughRoom(title: "Little Women", needed: 840_000_000, free: 40_000_000)
            == "Little Women needs 840 MB. 40 MB is free.")
        #expect(WatchText.notEnoughRoom(title: "Emma", needed: 3_400_000_000, free: 0)
            == "Emma needs 3.4 GB. 0 MB is free.")
    }

    static let speeds: [(Double, String)] = [
        (0.75, "0.75×"), (1.0, "1.0×"), (1.25, "1.25×"), (1.5, "1.5×"), (2.0, "2.0×"), (3.0, "3.0×"),
    ]

    @Test("a speed always shows its tenths", arguments: speeds)
    func speed(_ rate: Double, _ text: String) {
        #expect(WatchText.speed(rate) == text)
    }

    @Test("the speaker choices, as their rows say them")
    func speaker() {
        #expect(WatchText.speakerPolicy(.askEachSession) == "Ask each session")
        #expect(WatchText.speakerPolicy(.alwaysAllow) == "Always allow")
        #expect(WatchText.speakerPolicy(.never) == "Never")
    }

    static let lifetimes: [(Int, String)] = [
        (900, "Code lasts 15 minutes"), (600, "Code lasts 10 minutes"), (60, "Code lasts 1 minute"),
        (20, "Code lasts 1 minute"), (0, "Code lasts 1 minute"), (-5, "Code lasts 1 minute"),
    ]

    @Test("the code's lifetime is the server's, in whole minutes", arguments: lifetimes)
    func codeLifetime(_ seconds: Int, _ text: String) {
        #expect(WatchText.codeLifetime(seconds: seconds) == text)
    }

    @Test("a code is spoken a character at a time, without its hyphen")
    func spokenCode() {
        #expect(WatchText.spokenCode("K7FQ-29QX") == "K 7 F Q 2 9 Q X")
    }

    @Test("a library's address is shown without its scheme")
    func host() {
        #expect(WatchText.host("https://library.example.com") == "library.example.com")
        #expect(WatchText.host("http://192.168.1.10:8001") == "192.168.1.10:8001")
        #expect(WatchText.host("library.example.com") == "library.example.com")
    }

    @Test("Keep at most offers the default, and whatever the iPhone chose")
    func keepAtMost() {
        #expect(WatchKeepAtMost.choices.contains(WatchSettings.defaultKeepAtMostBytes))
        #expect(WatchKeepAtMost.choices(including: 2_000_000_000) == WatchKeepAtMost.choices)
        let odd = WatchKeepAtMost.choices(including: 3_000_000_000)
        #expect(odd.contains(3_000_000_000))
        #expect(odd == odd.sorted())
        #expect(WatchKeepAtMost.choices.map(WatchText.size) == ["1 GB", "2 GB", "4 GB", "8 GB", "16 GB", "32 GB"])
        // The Watch's own words for a size and the iPhone's page agree on every row.
        #expect(WatchKeepAtMost.choices.map(WatchText.size) == WatchKeepAtMost.choices.map { WatchKeepAtMost.title($0) })
    }
}
