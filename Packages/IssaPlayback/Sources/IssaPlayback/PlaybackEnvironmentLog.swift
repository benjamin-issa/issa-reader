import AVFoundation
import Foundation
import IssaCore
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// What happens to the device around a book that is playing, written to the
/// log as it happens.
///
/// On 17 Dec 2026 a read-along went silent on an iPhone's speaker as it
/// crossed from one audio file to the next, with the screen locked and a pair
/// of earphones nearby, while the player's clock ran on at full speed. The
/// log had no line that could say why, because the app wrote none for any of
/// the things that can take the sound away without stopping the player: the
/// output moving to another device (only a device going away was handled, and
/// that silently), the audio services being lost, the app being sent to the
/// background or the phone locking under it. These are those lines.
///
/// One for the process, not one per player: a reader and the car each have a
/// player, and the route changes once. Each line says what the player that
/// started last was doing (`AudioPlayer.lastStarted`), so "the output moved"
/// can be read against "and the book was playing, here".
///
/// Outputs are named by kind — "Speaker", "BluetoothA2DPOutput" — and never by
/// name: a pair of headphones is named after its owner, and this log is made
/// to be sent to somebody else.
///
/// iPhone, iPad and Apple TV. The Mac has no audio session, and the Watch
/// keeps its own account of its routes.
@MainActor
enum PlaybackEnvironmentLog {
    private static var started = false

    /// Begins watching, the first time it is called. Every `AudioPlayer` calls
    /// it as it is made.
    static func start() {
        guard !started else { return }
        started = true
        #if os(iOS) || os(tvOS)
        let center = NotificationCenter.default
        // The tokens are not kept: these last as long as the process does.
        _ = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main,
        ) { note in
            // Read out here: a Notification is not Sendable.
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let previous = (note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                as? AVAudioSessionRouteDescription).map { AudioPlayer.describe($0) }
            MainActor.assumeIsolated { routeChanged(reason: reason, from: previous) }
        }
        _ = center.addObserver(
            forName: AVAudioSession.mediaServicesWereLostNotification, object: nil, queue: .main,
        ) { _ in
            MainActor.assumeIsolated { say("audio services were lost", level: .warning) }
        }
        _ = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main,
        ) { _ in
            MainActor.assumeIsolated { say("app went to the background") }
        }
        _ = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main,
        ) { _ in
            MainActor.assumeIsolated { say("app came to the foreground") }
        }
        #endif
        #if os(iOS)
        // The nearest thing to "the phone locked" an app is told: its
        // protected files going out of reach, some seconds after the lock,
        // on a phone that has a passcode.
        _ = center.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main,
        ) { _ in
            MainActor.assumeIsolated { say("device locked") }
        }
        _ = center.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main,
        ) { _ in
            MainActor.assumeIsolated { say("device unlocked") }
        }
        #endif
    }

    /// One route change: why, what the outputs were, and what they are now.
    ///
    /// Every one, not only a device going away. A book that is playing when
    /// its output changes to a device nobody is listening to goes on playing,
    /// and this line is the only thing that says so.
    static func routeChanged(reason: UInt?, from previous: String?) {
        var fields = AudioPlayer.outputFields()
        fields["reason"] = name(ofRouteChange: reason)
        fields["from"] = previous ?? ""
        say("audio route changed", fields)
    }

    /// `AVAudioSession.RouteChangeReason`, by its number, as a word. By number
    /// so that it is the same function on the Mac, where the type does not
    /// exist and the tests run.
    nonisolated static func name(ofRouteChange reason: UInt?) -> String {
        switch reason {
        case 0: "unknown"
        case 1: "newDeviceAvailable"
        case 2: "oldDeviceUnavailable"
        case 3: "categoryChange"
        case 4: "override"
        case 6: "wakeFromSleep"
        case 7: "noSuitableRouteForCategory"
        case 8: "routeConfigurationChange"
        case let other?: "reason\(other)"
        case nil: "none"
        }
    }

    /// Writes the line, with what the player that started last was doing.
    private static func say(
        _ message: String, _ fields: [String: String] = [:], level: IssaLog.Level = .info,
    ) {
        var all = fields
        for (key, value) in AudioPlayer.lastStarted?.environmentFields ?? [:] { all[key] = value }
        switch level {
        case .warning, .error: IssaLog.warning(message, all)
        case .debug, .info: IssaLog.info(message, all)
        }
    }
}
