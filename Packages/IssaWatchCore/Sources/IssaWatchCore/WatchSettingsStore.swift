import Foundation
import Observation

/// The Watch's copy of its settings, kept between launches.
///
/// `WatchSettings` is the document and its merge; this is the Watch holding
/// one. A change made on the Watch is stamped as the Watch's, saved, and
/// announced, so the app can publish it to the iPhone. A copy arriving from
/// the iPhone is merged in, and the answer says whether the iPhone is now the
/// one behind.
@Observable
@MainActor
public final class WatchSettingsStore {
    public private(set) var settings: WatchSettings
    /// Called after the document changed, whoever changed it.
    public var onChange: (() -> Void)?

    public static let key = "issa.watch.settings"
    private let defaults: UserDefaults
    private let now: () -> Date

    public init(defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        settings = (defaults.dictionary(forKey: Self.key)).map(WatchSettings.init(propertyList:)) ?? WatchSettings()
    }

    // One per kind of value a setting holds, as `WatchSettings.set` is.

    public func set(_ field: WritableKeyPath<WatchSettings, WatchSettings.Field<Bool>>, to value: Bool) {
        change { $0.set(field, to: value, at: now(), on: .watch) }
    }

    public func set(_ field: WritableKeyPath<WatchSettings, WatchSettings.Field<Double>>, to value: Double) {
        change { $0.set(field, to: value, at: now(), on: .watch) }
    }

    public func set(_ field: WritableKeyPath<WatchSettings, WatchSettings.Field<Int64>>, to value: Int64) {
        change { $0.set(field, to: value, at: now(), on: .watch) }
    }

    public func set(
        _ field: WritableKeyPath<WatchSettings, WatchSettings.Field<WatchSettings.SpeakerPolicy>>,
        to value: WatchSettings.SpeakerPolicy,
    ) {
        change { $0.set(field, to: value, at: now(), on: .watch) }
    }

    public func set(
        _ field: WritableKeyPath<WatchSettings, WatchSettings.Field<WatchSettings.ButtonAction>>,
        to value: WatchSettings.ButtonAction,
    ) {
        change { $0.set(field, to: value, at: now(), on: .watch) }
    }

    /// Takes in the iPhone's copy.
    ///
    /// - Returns: whether the iPhone should be sent this one: true when the
    ///   merge holds something its copy did not.
    @discardableResult
    public func receive(_ theirs: WatchSettings) -> Bool {
        let receipt = settings.receiving(theirs)
        if receipt.changed {
            settings = receipt.settings
            defaults.set(settings.propertyList, forKey: Self.key)
            onChange?()
        }
        return receipt.reply
    }

    private func change(_ body: (inout WatchSettings) -> Void) {
        var changed = settings
        body(&changed)
        guard changed != settings else { return }
        settings = changed
        defaults.set(settings.propertyList, forKey: Self.key)
        onChange?()
    }
}

/// The sizes "Keep at most" offers on the Watch.
public enum WatchKeepAtMost {
    /// In bytes, counted in thousands as sizes are shown. The default is
    /// among them.
    public static let choices: [Int64] = [
        1_000_000_000, WatchSettings.defaultKeepAtMostBytes, 4_000_000_000, 8_000_000_000, 16_000_000_000,
    ]

    /// The choices, with the current value added in its place when it is
    /// none of them: the iPhone may offer sizes the Watch does not.
    public static func choices(including current: Int64) -> [Int64] {
        choices.contains(current) ? choices : (choices + [current]).sorted()
    }
}
