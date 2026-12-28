import Foundation
import IssaCore
import Testing

@testable import IssaReader_iOS

/// How the Sync history page says a day and a time, and which rows it marks
/// as not sent yet.
@Suite("The Sync history page")
struct HistoryPageTests {
    /// 23:30 on Sunday 27 December 2026, in London.
    private static let now: Double = 1_798_414_200_000
    private static let minute: Double = 60_000
    private static let day: Double = 24 * 60 * minute

    private static func time(_ locale: String, now: Double = now) -> HistoryTime {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        calendar.locale = Locale(identifier: locale)
        return HistoryTime(now: now, calendar: calendar, locale: Locale(identifier: locale))
    }

    /// With the narrow space some systems put before "PM" made a plain one.
    private static func plain(_ text: String) -> String {
        text.replacing("\u{202F}", with: " ").replacing("\u{00A0}", with: " ")
    }

    @Test("days are Today and Yesterday by the reader's midnight, and then a date")
    func days() {
        let time = Self.time("en_GB")
        #expect(time.day(Self.now) == "Today")
        #expect(time.day(Self.now - 23 * 60 * Self.minute) == "Today")
        #expect(time.day(Self.now - 24 * 60 * Self.minute) == "Yesterday")
        #expect(time.day(Self.now - 2 * Self.day).contains("25 December"))
        #expect(time.dayStart(Self.now) != time.dayStart(Self.now - Self.day))
        #expect(time.dayStart(Self.now) == time.dayStart(Self.now - 20 * 60 * Self.minute))
    }

    @Test("a range says the half of the day once, where both ends are in it")
    func ranges() {
        let american = Self.time("en_US")
        #expect(Self.plain(american.range(Self.now - 46 * Self.minute, Self.now)) == "10:44 – 11:30 PM")
        #expect(Self.plain(american.range(Self.now - 12 * 60 * Self.minute, Self.now)) == "11:30 AM – 11:30 PM")
        #expect(Self.plain(american.range(Self.now, Self.now + 1_000)) == "11:30 PM")
        let british = Self.time("en_GB")
        #expect(british.range(Self.now - 46 * Self.minute, Self.now) == "22:44 – 23:30")
    }

    @Test("when a place was last saved reads on from the words before it")
    func lastSaved() {
        let time = Self.time("en_GB")
        #expect(time.lastSaved(Self.now - 20_000) == "just now")
        #expect(time.lastSaved(Self.now - 5 * Self.minute) == "today, 23:25")
        #expect(time.lastSaved(Self.now - Self.day) == "yesterday, 23:30")
        #expect(time.lastSaved(Self.now - 2 * Self.day).hasSuffix("25 December, 23:30"))
    }

    // MARK: - What the server has not had

    private static func session(_ kind: HistoryEvent.Kind, at: Double, id: Int64) throws -> HistorySession {
        let place = HistoryPlace(
            locator: ReadiumLocator(
                href: "OEBPS/ch1.xhtml", type: "application/xhtml+xml", locations: .init(totalProgression: 0.1)),
            chapter: "Chapter 1", clock: 12, progress: 0.1)
        return try #require(HistorySessions.of([
            HistoryEvent(bookUUID: "book", at: at, kind: kind, place: place, mode: .listening, source: .device, id: id),
        ]).first)
    }

    @Test("a session is marked as waiting while it ends after the place the server has")
    func waiting() throws {
        let sent = try Self.session(.started, at: 1_000, id: 1)
        let middle = try Self.session(.beforeSkip, at: 3_000, id: 2)
        let newest = try Self.session(.started, at: 5_000, id: 3)
        let theirs = try Self.session(.serverPlace, at: 6_000, id: 4)

        let since = BookHistory.Standing.waiting(since: 2_000)
        #expect([sent, middle, newest, theirs].map { since.isWaiting(for: $0, newest: newest) }
            == [false, true, true, false], "a place that came from the server is not on its way to it")
        // Nothing known of what the server has: the newest, and no more is
        // claimed.
        let unknown = BookHistory.Standing.waiting(since: nil)
        #expect([sent, middle, newest].map { unknown.isWaiting(for: $0, newest: newest) } == [false, false, true])
        #expect(!BookHistory.Standing.upToDate(at: 2_000).isWaiting(for: newest, newest: newest))
        #expect(!BookHistory.Standing.noServer.isWaiting(for: newest, newest: newest))
    }
}
