#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore

/// A sync history for the fixture's read-along book: the two days of the
/// design, told on the morning after them, so that the pictures do not change
/// with the day they are taken on (`-IssaUITestFixtureHistory`).
///
/// Each line names the design's chapters, and leads to one of the two the
/// planted book has: lines from an odd chapter to its first, from an even one
/// to its second. So a test can tell which line was gone back to.
///
/// Debug only, and gated the way `UITestFixture` is.
enum HistoryFixture {
    static let argument = "-IssaUITestFixtureHistory"

    private static func at(_ day: Int, _ hour: Int, _ minute: Int) -> Double {
        let parts = DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)
        return (Calendar(identifier: .gregorian).date(from: parts)?.timeIntervalSince1970 ?? 0) * 1000
    }

    /// Once the library's store is open, which is before a book can be.
    @MainActor
    static func plantIfRequested(in app: AppModel) {
        guard ProcessInfo.processInfo.arguments.contains(argument) else { return }
        UserDefaults.standard.register(defaults: [
            "issa.hasSeenReaderCoach": true,
            "issa.hasSeenNarrationTip": true,
        ])
        let morningAfter = at(29, 7, 40)
        app.history.now = { morningAfter }
        Task {
            while app.store == nil { try? await Task.sleep(for: .milliseconds(20)) }
            try? await app.store?.clearHistory()
            for event in events { _ = try? await app.store?.addHistory(event) }
        }
    }

    private static func place(_ chapter: Int, _ clock: Double? = nil, page: String? = nil) -> HistoryPlace {
        let isFirst = !chapter.isMultiple(of: 2)
        return HistoryPlace(
            locator: ReadiumLocator(
                href: isFirst ? "OEBPS/ch01.xhtml" : "OEBPS/ch02.xhtml", type: "application/xhtml+xml",
                locations: .init(progression: 0, totalProgression: isFirst ? 0 : 0.5)),
            audioHref: clock.map { _ in isFirst ? "OEBPS/Audio/track1.mp3" : "OEBPS/Audio/track2.mp3" },
            audioOffset: clock.map { _ in 0 },
            chapter: "Chapter \(chapter)", clock: clock, page: page, progress: Double(chapter) / 34)
    }

    private static func line(
        _ at: Double, _ kind: HistoryEvent.Kind, _ place: HistoryPlace, mode: HistoryMode = .listening,
        source: HistorySource = .device, seconds: Double? = nil, name: String? = nil,
    ) -> HistoryEvent {
        HistoryEvent(
            bookUUID: FixtureLibrary.readalongUUID, at: at, kind: kind, place: place, mode: mode, source: source,
            seconds: seconds, name: name)
    }

    private static var events: [HistoryEvent] {
        [
            line(at(27, 16, 40), .placeBefore, place(3, 150), source: .watch),
            line(at(27, 16, 40), .serverPlace, place(5, 245), source: .watch),
            line(at(28, 17, 24), .started, place(5, 245), source: .car),
            line(at(28, 17, 34), .tick, place(6, 65), source: .car),
            line(at(28, 17, 58), .paused, place(7, 700), source: .car),
            line(at(28, 18, 12), .placeBefore, place(7, 700), mode: .reading, source: .other),
            line(at(28, 18, 12), .serverPlace, place(8, page: "61"), mode: .reading, source: .other),
            line(at(28, 20, 5), .opened, place(8, page: "61"), mode: .reading),
            line(at(28, 20, 19), .beforeMove, place(8, page: "66"), mode: .reading, name: "Chapter 9"),
            line(at(28, 20, 31), .closed, place(10, page: "78"), mode: .reading),
            line(at(28, 22, 41), .started, place(10, 297)),
            line(at(28, 22, 46), .tick, place(10, 597)),
            line(at(28, 22, 49), .paused, place(10, 777)),
            line(at(28, 22, 51), .started, place(10, 777)),
            line(at(28, 22, 54), .beforeSkip, place(11, 117), seconds: -45),
            line(at(28, 22, 57), .sleepSet, place(11, 252), seconds: 1_800),
            line(at(28, 23, 2), .tick, place(11, 552)),
            line(at(28, 23, 7), .tick, place(11, 852)),
            line(at(28, 23, 12), .tick, place(12, 252)),
            line(at(28, 23, 27), .sleepEnded, place(13, 372)),
        ]
    }
}
#endif
