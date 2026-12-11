import Foundation
import Testing

@testable import IssaWatchCore

/// The record of the last try for the audio, and the Sound check page that
/// says it.
///
/// The page is what a wearer reads out when a book will not start, so its
/// words are stated here on their own account, a line at a time, and the
/// record is read back from where the Watch keeps it.
@Suite("The Sound check page")
struct SoundCheckTests {
    static let airPods = SoundOutput(portType: "BluetoothA2DPOutput", name: "AirPods Pro")
    static let speaker = SoundOutput(portType: "Speaker", name: "Speaker")
    static let priority = SoundError(domain: "NSOSStatusErrorDomain", code: 561_017_449)

    /// 10:42 on 7 December 2026, in London.
    static let tried = london.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10, minute: 42))!

    static let london: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    static let british = Locale(identifier: "en_GB")

    static func record(
        _ activation: SoundActivation, charging: Bool = false,
        policy: WatchSettings.SpeakerPolicy = .askEachSession, trigger: SoundDirector.Trigger = .press,
        routeWait: TimeInterval? = nil,
    ) -> SoundCheckRecord {
        SoundCheckRecord(
            date: tried, activation: activation, isCharging: charging, speakerPolicy: policy,
            trigger: trigger, routeWait: routeWait)
    }

    static func lines(_ record: SoundCheckRecord?, now: Date = tried.addingTimeInterval(5 * 60)) -> [String] {
        SoundCheckText.lines(for: record, now: now, calendar: london, locale: british).map(\.text)
    }

    @Test("with nothing tried, it says so, and how to have something to show")
    func nothingTried() {
        #expect(Self.lines(nil) == ["Nothing tried yet. Play a book, then come back."])
        #expect(SoundCheckText.title == "Sound check")
    }

    @Test("a try that was given, through headphones, line by line")
    func givenThroughHeadphones() {
        let record = Self.record(SoundActivation(activated: true, outputs: [Self.airPods]))
        #expect(Self.lines(record) == [
            "Last try · 10:42",
            "Sound given",
            "Through · AirPods Pro (BluetoothA2DPOutput)",
            "Charging · No",
            "Watch speaker · Ask each session",
            "Started by · You",
        ])
    }

    @Test("a refusal says its error's code, and through nothing")
    func refused() {
        let record = Self.record(
            SoundActivation(activated: false, outputs: [], error: Self.priority),
            charging: true, policy: .never, trigger: .routeChange)
        #expect(Self.lines(record) == [
            "Last try · 10:42",
            "Refused · error 561017449",
            "Through · nothing",
            "Charging · Yes",
            "Watch speaker · Never",
            "Started by · Output change",
        ])
        let silent = Self.record(SoundActivation(activated: false, outputs: []))
        #expect(Self.lines(silent)[1] == "Refused")
    }

    @Test("a second request in the plain mode says what the first one was told")
    func askedTwice() {
        let record = Self.record(
            SoundActivation(activated: true, outputs: [Self.speaker], askedTwice: true, firstError: Self.priority),
            policy: .alwaysAllow, trigger: .returnToApp)
        #expect(Self.lines(record) == [
            "Last try · 10:42",
            "Sound given",
            "Asked twice · first refused, error 561017449",
            "Through · Speaker (Speaker)",
            "Charging · No",
            "Watch speaker · Always allow",
            "Started by · Return to app",
        ])
        let noError = Self.record(SoundActivation(activated: false, outputs: [], askedTwice: true))
        #expect(Self.lines(noError).contains("Asked twice · first refused"))
    }

    @Test("outputs waited for say how long, and every output listed is named")
    func waitedAndListed() {
        let unnamed = SoundOutput(portType: "BluetoothLEA", name: "")
        let record = Self.record(
            SoundActivation(activated: true, outputs: [Self.airPods, Self.speaker, unnamed]), routeWait: 0.4)
        let lines = Self.lines(record)
        #expect(lines.contains(
            "Through · AirPods Pro (BluetoothA2DPOutput), Speaker (Speaker), (BluetoothLEA)"))
        #expect(lines.contains("Waited for output · 0.4 s"))
        #expect(lines.firstIndex(of: "Waited for output · 0.4 s") == 3, "the wait is not beside the outputs")
    }

    @Test("a try on another day says which")
    func otherDays() {
        let record = Self.record(SoundActivation(activated: true, outputs: [Self.airPods]))
        let nextDay = Self.tried.addingTimeInterval(20 * 3600)
        #expect(Self.lines(record, now: nextDay)[0] == "Last try · Yesterday, 10:42")
        let laterStill = Self.tried.addingTimeInterval(3 * 24 * 3600)
        #expect(Self.lines(record, now: laterStill)[0] == "Last try · 7 Dec, 10:42")
    }

    @Test("the time is told on the wearer's own clock")
    func theWearersClock() {
        let record = Self.record(SoundActivation(activated: true, outputs: [Self.airPods]))
        let american = SoundCheckText.lines(
            for: record, now: Self.tried, calendar: Self.london, locale: Locale(identifier: "en_US"))
        #expect(american[0].text.hasPrefix("Last try · 10:42"))
        #expect(american[0].text.hasSuffix("AM"))
    }

    @Test("a setting a later version wrote is shown as it was written")
    func unknownSetting() {
        var record = Self.record(SoundActivation(activated: true, outputs: [Self.airPods]))
        record.speakerSetting = "onlyOnWeekends"
        #expect(record.speakerPolicy == nil)
        #expect(Self.lines(record).contains("Watch speaker · onlyOnWeekends"))
    }

    @Test("each line can be found by what it says")
    func lineIdentifiers() {
        let record = Self.record(
            SoundActivation(activated: true, outputs: [Self.airPods], askedTwice: true), routeWait: 1)
        let ids = SoundCheckText.lines(for: record, now: Self.tried, calendar: Self.london, locale: Self.british)
            .map(\.id)
        #expect(ids == ["lastTry", "answer", "askedTwice", "through", "waited", "charging", "speaker", "startedBy"])
        #expect(SoundCheckText.lines(for: nil, now: Self.tried).map(\.id) == ["nothing"])
    }

    @Test("the log is given every fact, by name")
    func logFields() {
        let record = Self.record(
            SoundActivation(
                activated: false, outputs: [Self.airPods, Self.speaker], error: Self.priority, askedTwice: true,
                firstError: SoundError(domain: "NSOSStatusErrorDomain", code: 1)),
            charging: true, policy: .never, trigger: .routeChange, routeWait: 2)
        #expect(record.logFields == [
            "given": "false",
            "errorDomain": "NSOSStatusErrorDomain",
            "errorCode": "561017449",
            "askedTwice": "true",
            "firstErrorDomain": "NSOSStatusErrorDomain",
            "firstErrorCode": "1",
            "outputs": "BluetoothA2DPOutput, Speaker",
            "charging": "true",
            "speaker": "never",
            "automatic": "true",
            "trigger": "routeChange",
            "routeWait": "2.0 s",
        ])
        let plain = Self.record(SoundActivation(activated: true, outputs: []))
        #expect(plain.logFields["outputs"] == "none")
        #expect(plain.logFields["automatic"] == "false")
        #expect(plain.logFields["errorCode"] == nil)
        #expect(plain.logFields["routeWait"] == nil)
    }

    /// The log is exported for sharing, and headphones are often named for
    /// their owner. The page, which stays on the Watch, names them.
    @Test("the log names no output, only its kind; the page names them")
    func logHoldsNoNames() {
        let owned = SoundOutput(portType: "BluetoothA2DPOutput", name: "Alice's AirPods Pro")
        let record = Self.record(SoundActivation(activated: true, outputs: [owned]))
        for value in record.logFields.values {
            #expect(!value.contains("Alice"), "a name in the log: \(value)")
        }
        #expect(record.logFields["outputs"] == "BluetoothA2DPOutput")
        #expect(Self.lines(record).contains("Through · Alice's AirPods Pro (BluetoothA2DPOutput)"))
    }

    @Test("the last try is kept where the Watch keeps it, and read back whole")
    func keptAndReadBack() throws {
        let suite = "issa.watch.soundcheck.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SoundCheckStore(defaults: defaults)
        #expect(store.last == nil)

        let first = Self.record(SoundActivation(activated: false, outputs: [], error: Self.priority))
        store.save(first)
        #expect(store.last == first)
        // Only the last is kept.
        let second = Self.record(
            SoundActivation(activated: true, outputs: [Self.airPods]), trigger: .returnToApp, routeWait: 0.6)
        store.save(second)
        #expect(SoundCheckStore(defaults: defaults).last == second)

        // Something this version cannot read is no record, not a crash.
        defaults.set(Data("not a record".utf8), forKey: SoundCheckStore.key)
        #expect(store.last == nil)
    }
}
