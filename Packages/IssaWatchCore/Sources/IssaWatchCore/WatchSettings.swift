import Foundation
import IssaPlayback

/// The Watch's settings: one document, held on the Watch and on the iPhone,
/// that either may change.
///
/// The same choices are on the Watch's own Settings screen and on the
/// iPhone's Watch Settings page, and changing one on either device has to
/// show on the other. There is no server between them and no moment when both
/// are certain to be awake, so each device keeps the whole document, sends
/// the whole document in its application context, and merges what it
/// receives. The merge is per setting, latest change wins: the wearer who
/// turns off "Remove finished books" on the Watch while the iPhone, out of
/// reach, has its speed changed loses neither.
///
/// Each setting therefore carries when it was last changed and on which
/// device. Nothing here reads a clock or knows which device it is on; the
/// caller says both, which is what lets every rule be tested.
public struct WatchSettings: Equatable, Sendable {
    /// Which device a setting was last changed on.
    public enum Origin: String, Sendable, CaseIterable {
        /// Nobody has changed it: it is the default it shipped with.
        case standard = "default"
        case watch
        case phone

        /// Settles two changes made at the same instant on different
        /// devices. The iPhone's stands, for no deeper reason than that one
        /// of them must, on both devices alike.
        var rank: Int {
            switch self {
            case .standard: 0
            case .watch: 1
            case .phone: 2
            }
        }
    }

    /// Whether a book may play out loud from the Watch's own speaker.
    public enum SpeakerPolicy: String, Sendable, CaseIterable {
        /// Ask once in each listening session.
        case askEachSession
        case alwaysAllow
        case never
    }

    /// What a double tap, or the Action button, does while a book is open.
    public enum ButtonAction: String, Sendable, CaseIterable {
        case playPause
        case bookmark
    }

    /// One setting: its value, when it was last changed, and where.
    public struct Field<Value: Equatable & Sendable>: Equatable, Sendable {
        public let value: Value
        /// Milliseconds since 1970, by the clock of the device that made the
        /// change; 0 for a default nobody has changed. Whole milliseconds, so
        /// that the number survives the journey between the devices exactly
        /// and two copies of one change compare equal.
        public let modifiedAt: Int64
        public let origin: Origin

        init(value: Value, modifiedAt: Int64, origin: Origin) {
            self.value = value
            self.modifiedAt = modifiedAt
            self.origin = origin
        }

        /// A default nobody has changed, which loses to any change.
        init(default value: Value) {
            self.init(value: value, modifiedAt: 0, origin: .standard)
        }
    }

    // Each is a `var` so that `set` can be handed its key path. A `Field` can
    // only be made in this module, so the one thing an assignment from
    // outside can do is copy a setting, stamp and all, from another document.

    /// The speed books play at on the Watch. Its own, not the iPhone's.
    public var playbackSpeed: Field<Double>
    public var speakerPolicy: Field<SpeakerPolicy>
    /// "Remove finished books": a day after a book is finished, it is
    /// removed from the Watch to free room.
    public var clearFinished: Field<Bool>
    /// "Keep at most": the room books may take on the Watch before the one
    /// opened longest ago is removed.
    public var keepAtMostBytes: Field<Int64>
    public var doubleTap: Field<ButtonAction>
    public var actionButton: Field<ButtonAction>
    /// "Keep my current book on the Watch".
    public var keepCurrentBook: Field<Bool>
    /// "Offer to continue on iPhone".
    public var offerContinueOnPhone: Field<Bool>
    /// "Keep sync history", which is one switch, on the iPhone's Sync history
    /// page: what is turned off there is turned off here.
    public var keepsHistory: Field<Bool>
    /// When "Clear sync history" was last pressed there, in milliseconds
    /// since 1970: the Watch's lines from before it go too. 0 for never.
    public var historyClearedAt: Field<Int64>

    /// "Keep at most 2 GB", counted the way sizes are shown: in thousands.
    public static let defaultKeepAtMostBytes: Int64 = 2_000_000_000

    /// The settings as they ship, with nothing yet changed by anyone.
    public init() {
        playbackSpeed = Field(default: 1.0)
        speakerPolicy = Field(default: .askEachSession)
        clearFinished = Field(default: true)
        keepAtMostBytes = Field(default: Self.defaultKeepAtMostBytes)
        doubleTap = Field(default: .playPause)
        actionButton = Field(default: .playPause)
        keepCurrentBook = Field(default: false)
        offerContinueOnPhone = Field(default: false)
        keepsHistory = Field(default: true)
        historyClearedAt = Field(default: 0)
    }

    // MARK: - Changing a setting

    /// Changes one setting, as the person holding `device` just did.
    ///
    /// Stamped with `now`, or with the instant after the change it replaces
    /// where that is later: a device whose clock is behind the other's would
    /// otherwise make a change that loses to the very value it was made
    /// over, and a switch that springs back is the one thing this document
    /// must never do. Setting a value to what it already is changes nothing,
    /// so a control that writes on every redraw does not make the documents
    /// differ.
    ///
    /// - Parameters:
    ///   - field: which setting, as a key path: `\.playbackSpeed`.
    ///   - value: the new value. A speed off the players' ladder is brought
    ///     to the nearest on it, and a size below nothing to nothing.
    public mutating func set(
        _ field: WritableKeyPath<WatchSettings, Field<Bool>>, to value: Bool, at now: Date, on device: Origin,
    ) {
        change(field, to: value, at: now, on: device)
    }

    public mutating func set(
        _ field: WritableKeyPath<WatchSettings, Field<Double>>, to value: Double, at now: Date, on device: Origin,
    ) {
        change(field, to: value, at: now, on: device)
    }

    public mutating func set(
        _ field: WritableKeyPath<WatchSettings, Field<Int64>>, to value: Int64, at now: Date, on device: Origin,
    ) {
        change(field, to: value, at: now, on: device)
    }

    public mutating func set(
        _ field: WritableKeyPath<WatchSettings, Field<SpeakerPolicy>>, to value: SpeakerPolicy,
        at now: Date, on device: Origin,
    ) {
        change(field, to: value, at: now, on: device)
    }

    public mutating func set(
        _ field: WritableKeyPath<WatchSettings, Field<ButtonAction>>, to value: ButtonAction,
        at now: Date, on device: Origin,
    ) {
        change(field, to: value, at: now, on: device)
    }

    /// The one implementation behind the five. They are five, and not one
    /// generic method, so that what a setting can hold is this module's
    /// business: see `WatchSettingValue`.
    private mutating func change<Value: WatchSettingValue>(
        _ field: WritableKeyPath<WatchSettings, Field<Value>>, to value: Value,
        at now: Date, on device: Origin,
    ) {
        let current = self[keyPath: field]
        let value = value.settingNormalized
        guard value != current.value else { return }
        let milliseconds = Int64(exactly: (now.timeIntervalSince1970 * 1000).rounded()) ?? 0
        let after = current.modifiedAt == .max ? Int64.max : current.modifiedAt + 1
        let stamp = max(milliseconds, after)
        self[keyPath: field] = Field(value: value, modifiedAt: stamp, origin: device)
    }

    // MARK: - Meeting the other device's copy

    /// This document and another, setting by setting, each taking the change
    /// that stands. The same whichever is asked, and the same however often.
    public func merged(with other: WatchSettings) -> WatchSettings {
        var merged = self
        merged.playbackSpeed = playbackSpeed.merged(with: other.playbackSpeed)
        merged.speakerPolicy = speakerPolicy.merged(with: other.speakerPolicy)
        merged.clearFinished = clearFinished.merged(with: other.clearFinished)
        merged.keepAtMostBytes = keepAtMostBytes.merged(with: other.keepAtMostBytes)
        merged.doubleTap = doubleTap.merged(with: other.doubleTap)
        merged.actionButton = actionButton.merged(with: other.actionButton)
        merged.keepCurrentBook = keepCurrentBook.merged(with: other.keepCurrentBook)
        merged.offerContinueOnPhone = offerContinueOnPhone.merged(with: other.offerContinueOnPhone)
        merged.keepsHistory = keepsHistory.merged(with: other.keepsHistory)
        merged.historyClearedAt = historyClearedAt.merged(with: other.historyClearedAt)
        return merged
    }

    /// What to do about a copy that has just arrived from the other device.
    public struct Receipt: Equatable, Sendable {
        /// The document to hold from now on.
        public let settings: WatchSettings
        /// Whether that differs from what was held: save it, and redraw.
        public let changed: Bool
        /// Whether it differs from what arrived: the other device is behind,
        /// and is sent this document. False when it is not, which is what
        /// stops two devices that agree from telling each other so for ever.
        public let reply: Bool
    }

    /// Takes in the other device's copy.
    public func receiving(_ theirs: WatchSettings) -> Receipt {
        let merged = merged(with: theirs)
        return Receipt(settings: merged, changed: merged != self, reply: merged != theirs)
    }
}

// MARK: - What a setting can hold

/// A value a Watch setting can hold: one a property list can carry, with an
/// order to settle a tie by.
///
/// Internal, and so are its conformances: the five kinds of value below are
/// all a setting is, and nothing outside this module gains a member on `Bool`
/// or `Double` for it.
protocol WatchSettingValue: Equatable, Sendable {
    /// The value as a property list holds it.
    var settingPropertyList: Any { get }
    /// Reads one back, or nil for anything this version cannot take as one.
    init?(settingPropertyList: Any)
    /// A total order over the values. It decides nothing a person would
    /// notice: see `WatchSettings.Field.supersedes`.
    static func settingPrecedes(_ lhs: Self, _ rhs: Self) -> Bool
    /// The value brought within what the setting allows.
    var settingNormalized: Self { get }
}

extension WatchSettingValue {
    var settingNormalized: Self { self }
}

extension Bool: WatchSettingValue {
    var settingPropertyList: Any { self }

    init?(settingPropertyList value: Any) {
        guard let value = LinkFields.boolean(value) else { return nil }
        self = value
    }

    static func settingPrecedes(_ lhs: Bool, _ rhs: Bool) -> Bool { !lhs && rhs }
}

/// A playback speed, the one setting that is a `Double`. Kept on the ladder
/// the players use, so a value from a version with a wider one is brought
/// back to the nearest this one plays.
extension Double: WatchSettingValue {
    var settingPropertyList: Any { self }

    init?(settingPropertyList value: Any) {
        guard let value = LinkFields.number(value) else { return nil }
        self = value.settingNormalized
    }

    static func settingPrecedes(_ lhs: Double, _ rhs: Double) -> Bool { lhs < rhs }

    var settingNormalized: Double { PlaybackRate.clamped(self) }
}

/// A size in bytes, never negative.
extension Int64: WatchSettingValue {
    var settingPropertyList: Any { NSNumber(value: self) }

    init?(settingPropertyList value: Any) {
        guard let value = LinkFields.integer(value), value >= 0 else { return nil }
        self = value
    }

    static func settingPrecedes(_ lhs: Int64, _ rhs: Int64) -> Bool { lhs < rhs }

    var settingNormalized: Int64 { Swift.max(self, 0) }
}

extension WatchSettingValue where Self: RawRepresentable, RawValue == String {
    var settingPropertyList: Any { rawValue }

    /// Nil for a name this version does not know: a choice added later is
    /// left for the version that has it, and this one keeps its own.
    init?(settingPropertyList value: Any) {
        guard let raw = value as? String else { return nil }
        self.init(rawValue: raw)
    }

    static func settingPrecedes(_ lhs: Self, _ rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension WatchSettings.Field where Value: WatchSettingValue {
    /// Whether this is the change that stands when the two meet.
    ///
    /// The later one. At the same instant, the one from the device that
    /// ranks higher. And for the same instant on the same device, which a
    /// device does not write (see `WatchSettings.set`) but a damaged copy
    /// could claim, the greater value: any rule will do there so long as
    /// both devices apply the same one, because what matters is that they
    /// end up holding the same thing.
    func supersedes(_ other: Self) -> Bool {
        if modifiedAt != other.modifiedAt { return modifiedAt > other.modifiedAt }
        if origin != other.origin { return origin.rank > other.origin.rank }
        return Value.settingPrecedes(other.value, value)
    }

    func merged(with other: Self) -> Self {
        other.supersedes(self) ? other : self
    }
}

extension WatchSettings.SpeakerPolicy: WatchSettingValue {}
extension WatchSettings.ButtonAction: WatchSettingValue {}

// MARK: - As a property list

public extension WatchSettings {
    /// The document as it rides in an application context, and as either
    /// device may keep it between launches: one entry per setting, each
    /// `{value, modifiedAt, origin}`.
    ///
    /// The two of sync history, which came with 1.14.0, only once somebody has
    /// changed them: until then a document is the one the builds before wrote,
    /// and a missing setting reads as its unchanged default either way.
    var propertyList: [String: Any] {
        var document: [String: Any] = [
            Key.playbackSpeed: Self.entry(playbackSpeed),
            Key.speakerPolicy: Self.entry(speakerPolicy),
            Key.clearFinished: Self.entry(clearFinished),
            Key.keepAtMostBytes: Self.entry(keepAtMostBytes),
            Key.doubleTap: Self.entry(doubleTap),
            Key.actionButton: Self.entry(actionButton),
            Key.keepCurrentBook: Self.entry(keepCurrentBook),
            Key.offerContinueOnPhone: Self.entry(offerContinueOnPhone),
        ]
        if keepsHistory.modifiedAt > 0 { document[Key.keepsHistory] = Self.entry(keepsHistory) }
        if historyClearedAt.modifiedAt > 0 { document[Key.historyClearedAt] = Self.entry(historyClearedAt) }
        return document
    }

    /// Reads a document. It never fails: a setting that is missing, or that
    /// this version cannot read, is its default with no change recorded,
    /// which loses to whatever this device already holds. A setting this
    /// version has never heard of is ignored.
    init(propertyList: [String: Any]) {
        self.init()
        let fields = LinkFields(propertyList)
        playbackSpeed = Self.field(fields, Key.playbackSpeed) ?? playbackSpeed
        speakerPolicy = Self.field(fields, Key.speakerPolicy) ?? speakerPolicy
        clearFinished = Self.field(fields, Key.clearFinished) ?? clearFinished
        keepAtMostBytes = Self.field(fields, Key.keepAtMostBytes) ?? keepAtMostBytes
        doubleTap = Self.field(fields, Key.doubleTap) ?? doubleTap
        actionButton = Self.field(fields, Key.actionButton) ?? actionButton
        keepCurrentBook = Self.field(fields, Key.keepCurrentBook) ?? keepCurrentBook
        offerContinueOnPhone = Self.field(fields, Key.offerContinueOnPhone) ?? offerContinueOnPhone
        keepsHistory = Self.field(fields, Key.keepsHistory) ?? keepsHistory
        historyClearedAt = Self.field(fields, Key.historyClearedAt) ?? historyClearedAt
    }

    private enum Key {
        static let playbackSpeed = "playbackSpeed"
        static let speakerPolicy = "speakerPolicy"
        static let clearFinished = "clearFinished"
        static let keepAtMostBytes = "keepAtMostBytes"
        static let doubleTap = "doubleTap"
        static let actionButton = "actionButton"
        static let keepCurrentBook = "keepCurrentBook"
        static let offerContinueOnPhone = "offerContinueOnPhone"
        static let keepsHistory = "keepsHistory"
        static let historyClearedAt = "historyClearedAt"

        static let value = "value"
        static let modifiedAt = "modifiedAt"
        static let origin = "origin"
    }

    private static func entry<Value: WatchSettingValue>(_ field: Field<Value>) -> [String: Any] {
        [
            Key.value: field.value.settingPropertyList,
            Key.modifiedAt: NSNumber(value: field.modifiedAt),
            Key.origin: field.origin.rawValue,
        ]
    }

    private static func field<Value: WatchSettingValue>(_ fields: LinkFields, _ key: String) -> Field<Value>? {
        guard let entry = fields.optionalFields(key),
              let raw = entry.values[Key.value], let value = Value(settingPropertyList: raw),
              let modifiedAt = entry.optionalInt64(Key.modifiedAt), modifiedAt >= 0,
              let origin = entry.optionalString(Key.origin).flatMap(Origin.init(rawValue:))
        else { return nil }
        return Field(value: value, modifiedAt: modifiedAt, origin: origin)
    }
}
