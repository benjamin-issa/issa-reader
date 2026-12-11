import Foundation

/// The last time the Watch was asked for the audio, and what it said.
///
/// Kept because a book that will not start on a wrist cannot be watched from
/// a Mac: "Connect headphones" on screen is the same whether the Watch
/// refused, named an output nothing here knew, or named nothing at all. The
/// next report from a wrist reads this off the Sound check page, and says
/// which it was.
public struct SoundCheckRecord: Codable, Equatable, Sendable {
    public var date: Date
    /// Whether the Watch gave the audio.
    public var given: Bool
    /// The error it gave with its answer, if any.
    public var error: SoundError?
    /// Whether the answer is a second request's, made in the plain mode
    /// after the first was refused in the spoken-audio one.
    public var askedTwice: Bool
    /// The first request's error, where there were two.
    public var firstError: SoundError?
    /// The outputs the Watch listed, after any wait for them.
    public var outputs: [SoundOutput]
    public var isCharging: Bool
    /// The Watch speaker setting, by its raw value: a record written by a
    /// later version, with a setting this one does not know, still reads.
    public var speakerSetting: String
    public var trigger: SoundDirector.Trigger
    /// How long the outputs were waited for, where the Watch gave the audio
    /// and at first listed nowhere to send it.
    public var routeWait: TimeInterval?

    public init(
        date: Date, activation: SoundActivation, isCharging: Bool,
        speakerPolicy: WatchSettings.SpeakerPolicy, trigger: SoundDirector.Trigger,
        routeWait: TimeInterval? = nil,
    ) {
        self.date = date
        given = activation.activated
        error = activation.error
        askedTwice = activation.askedTwice
        firstError = activation.firstError
        outputs = activation.outputs
        self.isCharging = isCharging
        speakerSetting = speakerPolicy.rawValue
        self.trigger = trigger
        self.routeWait = routeWait
    }

    public var speakerPolicy: WatchSettings.SpeakerPolicy? {
        WatchSettings.SpeakerPolicy(rawValue: speakerSetting)
    }

    /// The record as fields of the app's log.
    ///
    /// The outputs by their port types alone. Their names often name their
    /// owner ("Alice's AirPods Pro"), and the log is exported; the Sound
    /// check page, which stays on the Watch, keeps the names.
    public var logFields: [String: String] {
        var fields = [
            "given": String(given),
            "outputs": outputs.isEmpty ? "none" : outputs.map(\.portType).joined(separator: ", "),
            "charging": String(isCharging),
            "speaker": speakerSetting,
            "automatic": String(trigger.isAutomatic),
            "trigger": trigger.rawValue,
            "askedTwice": String(askedTwice),
        ]
        if let error {
            fields["errorDomain"] = error.domain
            fields["errorCode"] = String(error.code)
        }
        if let firstError {
            fields["firstErrorDomain"] = firstError.domain
            fields["firstErrorCode"] = String(firstError.code)
        }
        if let routeWait { fields["routeWait"] = SoundCheckText.seconds(routeWait) }
        return fields
    }
}

/// Where the record of the last try is kept: the Watch's own defaults,
/// where it outlives the app being closed and nothing sends it anywhere.
public struct SoundCheckStore {
    public static let key = "issa.watch.lastSoundCheck"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The last try, or nil for none, or for one this version cannot read.
    public var last: SoundCheckRecord? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(SoundCheckRecord.self, from: data)
    }

    public func save(_ record: SoundCheckRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

/// The Sound check page's words: the last try, said plainly, a line a fact.
public enum SoundCheckText {
    public static let title = "Sound check"
    public static let nothingTried = "Nothing tried yet. Play a book, then come back."

    public struct Line: Equatable, Sendable, Identifiable {
        /// Which fact the line is, for a test to find it by.
        public var id: String
        public var text: String

        public init(id: String, text: String) {
            self.id = id
            self.text = text
        }
    }

    /// The page's lines, in the order they are read.
    ///
    /// - Parameters:
    ///   - now: what "today" is, for when the try was.
    ///   - calendar: whose day and time zone the try is told in.
    ///   - locale: whose clock the time is told on: "10:42", or "10:42 AM".
    public static func lines(
        for record: SoundCheckRecord?, now: Date,
        calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent,
    ) -> [Line] {
        guard let record else { return [Line(id: "nothing", text: nothingTried)] }
        var lines = [Line(id: "lastTry", text: "Last try · \(when(record.date, now: now, calendar: calendar, locale: locale))")]
        lines.append(Line(id: "answer", text: answer(given: record.given, error: record.error)))
        if record.askedTwice {
            let first = record.firstError.map { "first refused, error \($0.code)" } ?? "first refused"
            lines.append(Line(id: "askedTwice", text: "Asked twice · \(first)"))
        }
        lines.append(Line(id: "through", text: "Through · \(through(record.outputs))"))
        if let wait = record.routeWait {
            lines.append(Line(id: "waited", text: "Waited for output · \(seconds(wait))"))
        }
        lines.append(Line(id: "charging", text: "Charging · \(record.isCharging ? "Yes" : "No")"))
        let speaker = record.speakerPolicy.map(WatchText.speakerPolicy) ?? record.speakerSetting
        lines.append(Line(id: "speaker", text: "Watch speaker · \(speaker)"))
        lines.append(Line(id: "startedBy", text: "Started by · \(startedBy(record.trigger))"))
        return lines
    }

    /// "Sound given", "Refused · error 561017449", "Refused".
    static func answer(given: Bool, error: SoundError?) -> String {
        let error = error.map { "error \($0.code)" }
        if given { return error.map { "Sound given · \($0)" } ?? "Sound given" }
        return error.map { "Refused · \($0)" } ?? "Refused"
    }

    /// "AirPods Pro (BluetoothA2DPOutput)", each output the Watch listed, or
    /// "nothing".
    static func through(_ outputs: [SoundOutput]) -> String {
        guard !outputs.isEmpty else { return "nothing" }
        return outputs.map { output in
            let name = output.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "(\(output.portType))" : "\(name) (\(output.portType))"
        }.joined(separator: ", ")
    }

    static func startedBy(_ trigger: SoundDirector.Trigger) -> String {
        switch trigger {
        case .press: "You"
        case .routeChange: "Output change"
        case .returnToApp: "Return to app"
        }
    }

    /// "0.4 s".
    static func seconds(_ seconds: TimeInterval) -> String {
        String(format: "%.1f s", locale: posix, seconds.isFinite ? max(seconds, 0) : 0)
    }

    /// When the try was: the time alone today, "Yesterday, 10:42", and
    /// "5 Dec, 10:42" before that.
    static func when(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let time = date.formatted(Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday, \(time)"
        }
        // The words are English whatever the Watch's region, as the rest of
        // the app's are; the day and month are the Gregorian ones in the
        // Watch's own time zone.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let day = gregorian.component(.day, from: date)
        let month = gregorian.component(.month, from: date)
        return "\(day) \(months[month - 1]), \(time)"
    }

    private static let months = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    private static let posix = Locale(identifier: "en_US_POSIX")
}
