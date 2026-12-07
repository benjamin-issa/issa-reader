import Foundation

/// Where a book's sound is going, as the Watch reports it once it has been
/// asked for the audio.
public enum SoundRoute: Equatable, Sendable {
    /// Headphones of any kind, by the name the Watch knows them by.
    case headphones(name: String)
    /// The Watch's own speaker.
    case speaker
    /// Nothing to play through.
    case nowhere
}

/// What became of asking the Watch for the audio.
///
/// The Watch's session is activated by a call that answers later, possibly
/// after the system has put its own list of outputs on screen, and that can
/// be refused. Everything the player decides about sound is decided from this
/// answer, never from a guess made before it.
public struct SoundActivation: Equatable, Sendable {
    /// Whether the Watch gave this app the audio.
    public var activated: Bool
    /// Where the sound would go, read after the answer.
    public var route: SoundRoute

    public init(activated: Bool, route: SoundRoute) {
        self.activated = activated
        self.route = route
    }

    public static let refused = SoundActivation(activated: false, route: .nowhere)
}

/// How the player shows where the sound is going while a book plays.
public enum SoundBadge: Equatable, Sendable {
    /// Headphones: a chip with their name.
    case headphones(name: String)
    /// The speaker, just chosen: a bar near the bottom, with Change.
    case speakerBar
    /// The speaker: the chip at the top, for as long as the sound is there.
    case speakerChip

    public var isSpeaker: Bool {
        switch self {
        case .speakerBar, .speakerChip: true
        case .headphones: false
        }
    }
}

/// A screen the player shows in place of playing.
public enum SoundPrompt: Equatable, Sendable {
    /// "Play on the Watch speaker?"
    case speakerQuestion
    /// "Connect headphones", for a Watch with nothing to play through.
    /// Its button asks for the audio again, which is when the system shows
    /// its own list of outputs.
    case connectHeadphones
    /// "Connect headphones", for a Watch that has a speaker it may not use,
    /// or whose wearer asked for headphones instead: no call can put the
    /// system's list on screen while the Watch has somewhere to play, so
    /// this one says where to connect them, and offers to try again.
    case connectInControlCentre
    /// "No speaker while charging".
    case noSpeakerWhileCharging
    /// The Watch would not hand over the audio, and it is not for want of
    /// somewhere to play: a call, or another app.
    case busy
}

/// Decides what a press of Play does, once the Watch has answered.
///
/// The five situations of the design, and the one question, as a function.
/// Nothing here touches the audio session: the caller activates it, reads the
/// route, and brings both here with what else is known. That is what lets
/// every cell of the table be tested on a Mac, where there is no Watch
/// speaker, no charger and no picker.
public enum SoundDirector {
    /// Everything a decision is made from.
    public struct Circumstances: Equatable, Sendable {
        public var activation: SoundActivation
        /// The lasting choice in Watch Settings.
        public var policy: WatchSettings.SpeakerPolicy
        /// Whether the wearer has said yes to the speaker in this listening
        /// session.
        public var speakerAllowedThisSession: Bool
        /// Whether this session has already shown the bar that says so.
        public var speakerAnnouncedThisSession: Bool
        public var isCharging: Bool
        /// Whether this Watch has ever been given its speaker. There is no
        /// asking a Watch whether it has one a book can play from, so it is
        /// learnt the first time it happens.
        public var hasPlayedFromSpeaker: Bool

        public init(
            activation: SoundActivation,
            policy: WatchSettings.SpeakerPolicy,
            speakerAllowedThisSession: Bool,
            speakerAnnouncedThisSession: Bool,
            isCharging: Bool,
            hasPlayedFromSpeaker: Bool,
        ) {
            self.activation = activation
            self.policy = policy
            self.speakerAllowedThisSession = speakerAllowedThisSession
            self.speakerAnnouncedThisSession = speakerAnnouncedThisSession
            self.isCharging = isCharging
            self.hasPlayedFromSpeaker = hasPlayedFromSpeaker
        }
    }

    public enum Decision: Equatable, Sendable {
        /// Play, and show where the sound is going.
        case play(SoundBadge)
        /// Do not play. Show this instead.
        case prompt(SoundPrompt)

        /// Whether the audio should be given back before the decision is
        /// shown. True for every prompt but the question: a Watch told never
        /// to use its speaker must not sit holding it, and one that is asking
        /// keeps what it was given for the answer.
        public var releasesAudio: Bool {
            switch self {
            case .play, .prompt(.speakerQuestion): false
            case .prompt: true
            }
        }
    }

    public static func decide(_ circumstances: Circumstances) -> Decision {
        let activation = circumstances.activation
        guard activation.activated, activation.route != .nowhere else {
            // Refused. On the charger that is the charger's doing, whatever
            // the Watch; off it, a Watch that has played out loud before was
            // not refused for want of an output.
            if circumstances.isCharging { return .prompt(.noSpeakerWhileCharging) }
            return .prompt(circumstances.hasPlayedFromSpeaker ? .busy : .connectHeadphones)
        }
        switch activation.route {
        case let .headphones(name):
            return .play(.headphones(name: name))
        case .nowhere:
            return .prompt(.connectHeadphones)
        case .speaker:
            // Not on the charger, whatever the Watch offered and whatever the
            // wearer chose: the design's rule, and the question is never
            // asked there.
            if circumstances.isCharging { return .prompt(.noSpeakerWhileCharging) }
            let badge: SoundBadge = circumstances.speakerAnnouncedThisSession ? .speakerChip : .speakerBar
            switch circumstances.policy {
            case .never:
                return .prompt(.connectInControlCentre)
            case .alwaysAllow:
                return .play(badge)
            case .askEachSession:
                return circumstances.speakerAllowedThisSession ? .play(badge) : .prompt(.speakerQuestion)
            }
        }
    }

    /// Whether this answer shows the Watch has a speaker a book can use.
    public static func provesSpeaker(_ activation: SoundActivation) -> Bool {
        activation.activated && activation.route == .speaker
    }

    /// What "Choose headphones" does from each place it is offered.
    public enum HeadphonesChoice: Equatable, Sendable {
        /// Ask for the audio again: with nothing to play through, that is
        /// what brings up the system's own list.
        case activateAgain
        /// Nothing can bring the list up. Stop, and say where to connect.
        case showControlCentre
    }

    /// - Parameter prompt: the screen the button is on, or nil for the Sound
    ///   list, which is only reached while something is playing or could.
    public static func headphonesChoice(from prompt: SoundPrompt?) -> HeadphonesChoice {
        switch prompt {
        case .connectHeadphones, .noSpeakerWhileCharging, .busy: .activateAgain
        case .speakerQuestion, .connectInControlCentre, nil: .showControlCentre
        }
    }
}

/// The rows of the Sound list.
///
/// It shows where the sound is going, with a tick, and offers headphones.
/// The speaker is a row to read and not one to choose: nothing a Watch app
/// can call selects it.
public enum SoundList {
    public enum Row: Equatable, Sendable {
        case speaker(isCurrent: Bool)
        case headphones(name: String)
        case chooseHeadphones
    }

    /// - Parameters:
    ///   - route: where the sound is going now, where that is known.
    ///   - hasPlayedFromSpeaker: whether this Watch is known to have a
    ///     speaker a book can use.
    public static func rows(route: SoundRoute?, hasPlayedFromSpeaker: Bool) -> [Row] {
        var rows: [Row] = []
        switch route {
        case .speaker:
            rows.append(.speaker(isCurrent: true))
        case let .headphones(name):
            rows.append(.headphones(name: name))
        case .nowhere, nil:
            if hasPlayedFromSpeaker { rows.append(.speaker(isCurrent: false)) }
        }
        rows.append(.chooseHeadphones)
        return rows
    }
}

/// When the volume bar is on screen: from a change in volume until two
/// seconds after the last one.
public struct VolumeBar: Equatable, Sendable {
    public private(set) var level: Double
    private var changedAt: Date?

    public init(level: Double = 0) {
        self.level = Self.clamped(level)
    }

    /// The Crown moved the volume.
    public mutating func changed(to level: Double, at now: Date) {
        let legal = Self.clamped(level)
        guard legal != self.level else { return }
        self.level = legal
        changedAt = now
    }

    /// The level as the system reports it, with nobody having turned
    /// anything: adopted without showing the bar.
    public mutating func adopt(_ level: Double) {
        self.level = Self.clamped(level)
    }

    public func isVisible(at now: Date) -> Bool {
        guard let changedAt else { return false }
        let age = now.timeIntervalSince(changedAt)
        return age >= 0 && age < WatchTimings.volumeBarFades
    }

    private static func clamped(_ level: Double) -> Double {
        level.isFinite ? min(max(level, 0), 1) : 0
    }
}
