#if os(iOS) || os(tvOS)
import UIKit
#endif
#if os(iOS)
// For `ScenePhase`, which is what asks the question `SceneForeground` answers.
import SwiftUI
#endif

/// Whether the display may be held awake while a book is open.
///
/// `isIdleTimerDisabled` appeared **nowhere** in this app until 1.1.1, so a
/// reader following the highlight down a page watched the screen dim and lock
/// at the device's Auto-Lock interval — thirty seconds at its shortest setting.
/// 1.1.1 held the display only while a read-along was *playing*, which left
/// the same complaint standing for every other page: a book with no narration,
/// or a read-along paused so the reader could take a page in at their own pace.
/// A page turn is a touch and resets the idle timer, so it was the pages that
/// took longest to read that went dark.
///
/// 1.4.1 adopts Storyteller's behaviour on the phone and the iPad, at the
/// reader's request: the display stays awake for as long as a book is on
/// screen, and the sleep timer running out is what lets it go. That is the
/// answer to a book left open on the nightstand — a reader who set a timer has
/// said in as many words that they want the device to stop.
///
/// The failure mode of getting this wrong is still worse than the bug it fixes:
/// an idle timer left disabled never lets the phone sleep again, and a flat
/// battery is a larger complaint than a dimmed screen. So every input is also
/// a release path — the reader being dismissed, the app being backgrounded and
/// the sleep timer expiring each take one away — and `AppModel` recomputes on
/// every write to each of them.
///
/// Pure, and in `Apps/Shared` for the reason `NarrationReach` and
/// `TVReaderStyle` are: the screens that supply the inputs are SwiftUI views
/// the test bundle cannot see at all. The truth table is the part of this that
/// can be asserted.
enum ScreenAwake {
    /// Which rule a platform applies.
    enum Policy: Equatable, Sendable {
        /// A book on screen holds the display, narrated or not, playing or
        /// paused. Storyteller's phone app, and this app's phone and iPad.
        case whileReaderOpen
        /// Only narration playing for its own page holds it — the 1.1.1 rule,
        /// kept on the television. It is also Storyteller's own rule there,
        /// and a television's screen saver is what keeps a paused page from
        /// sitting on the panel all night.
        case whileNarrating
    }

    /// The rule this build applies. The Mac compiles a rule too but never
    /// applies one — `ScreenAwakeAssertion.apply` is a no-op there; see the
    /// comment at the bottom of this file.
    static var platformPolicy: Policy {
        #if os(tvOS)
        .whileNarrating
        #else
        .whileReaderOpen
        #endif
    }

    /// Whether the display should be kept awake right now.
    ///
    /// - Parameters:
    ///   - policy: which rule applies; `platformPolicy` outside tests.
    ///   - isPlaying: whether audio is genuinely running. Read from
    ///     `AudioPlayer.isPlaying`, which every route into playback moves — the
    ///     reader's own button, a tapped sentence, the player sheet, a remote
    ///     command, an interruption, and the sleep timer's `pause()`.
    ///   - isReaderVisible: whether a reader screen is on screen. False for the
    ///     player sheet, the Lock Screen and CarPlay, and false again the
    ///     moment the reader is dismissed.
    ///   - followsText: whether what is audible is the narration belonging to
    ///     *that* reader. An audiobook has no text to follow, so listening with
    ///     the screen off goes on working, which is the whole point of an
    ///     audiobook. Only the television's rule asks.
    ///   - isForeground: whether the app is frontmost. The reader is a
    ///     full-screen cover on iOS and backgrounding does not dismiss it, so
    ///     without this a phone put in a pocket with a book open would hold its
    ///     own display awake for as long as the book stayed open.
    ///   - sleepTimerRanOut: whether the sleep timer has expired since the
    ///     reader last opened a book, pressed play or picked the phone up.
    static func shouldKeepAwake(
        policy: Policy,
        isPlaying: Bool, isReaderVisible: Bool, followsText: Bool, isForeground: Bool,
        sleepTimerRanOut: Bool,
    ) -> Bool {
        guard isReaderVisible, isForeground, !sleepTimerRanOut else { return false }
        switch policy {
        case .whileReaderOpen: return true
        case .whileNarrating: return isPlaying && followsText
        }
    }
}

#if os(iOS)
/// Whether *any* window of this app is on screen.
///
/// `AppModel.isForeground` is one flag for the whole process, and it was being
/// written by a **per-scene** handler: `RootView` lives inside a `WindowGroup`,
/// `Info.plist` sets `UIApplicationSupportsMultipleScenes`, and every scene
/// therefore has its own `RootView` with its own `scenePhase`. On an iPad with
/// two windows open, sending one of them to the background wrote
/// `setForeground(false)` — releasing the display assertion the *other*
/// window's read-along was relying on, with the reader still looking at it, and
/// nothing to put it back until that other window's phase happened to move.
/// One window closing did the same thing.
///
/// So the flag is derived from every scene rather than assigned by whichever
/// one moved last. `scenePhase` is still what asks the question; it is no
/// longer what answers it.
///
/// `.unattached` is deliberately not foreground. A scene that has been
/// disconnected can linger in the connected set, and counting it would hold the
/// assertion open for ever — the flat battery `ScreenAwake` above is scoped to
/// avoid, which is a worse bug than the one being fixed here.
///
/// `.foregroundInactive` *is* foreground, matching the `!= .background` this
/// replaces: an app switcher glance or a Control Centre pull is not the iPad
/// going into a bag, and the reader is looking at the screen throughout.
///
/// And a car is not a face. `connectedScenes` is every scene this process has,
/// which on a drive includes CarPlay's — and a CarPlay scene is `.foregroundActive`
/// for the whole journey, phone locked in a pocket or not. With no scene-class
/// filter the OR below could never go false while the car was plugged in, and
/// `AppModel.setForeground` no-ops on an unchanged value, so nothing corrected
/// it afterwards either: the flag was pinned true from the moment the cable went
/// in. That made `ListeningHandoff.decide`'s `guard isForeground` rung dead at
/// the exact moment it was written for — parking with the phone still locked
/// handed the book to a read-along playing into a pocket. So the fold asks
/// whether the scene is one a person could be *looking* at, which is what
/// "foreground" was always meant to mean here.
enum SceneForeground {
    /// One connected scene, reduced to the two facts the fold needs.
    ///
    /// A value rather than the scene itself so the decision can be stated in a
    /// test: `UIScene` cannot be constructed, and a CarPlay scene doubly so —
    /// it needs a car.
    struct SceneState: Equatable, Sendable {
        /// Whether this scene draws on a display belonging to this device.
        ///
        /// `UIWindowScene` is an exact test, not an approximation.
        /// `CPTemplateApplicationScene` and its dashboard and instrument-cluster
        /// siblings all derive from `UIScene` **directly**, so every scene that
        /// can put pixels in front of the person holding the phone is a window
        /// scene and every scene that puts them on a dashboard is not.
        let isOnThisDevice: Bool
        let state: UIScene.ActivationState

        init(isOnThisDevice: Bool, state: UIScene.ActivationState) {
            self.isOnThisDevice = isOnThisDevice
            self.state = state
        }

        init(_ scene: UIScene) {
            self.init(isOnThisDevice: scene is UIWindowScene, state: scene.activationState)
        }
    }

    static func isAnyForeground(_ scenes: some Sequence<SceneState>) -> Bool {
        scenes.contains {
            $0.isOnThisDevice && ($0.state == .foregroundActive || $0.state == .foregroundInactive)
        }
    }

    /// The same fold over bare activation states, which is a different question
    /// and deliberately kept: *which window speaks for the process*. Every state
    /// handed here is a window's by construction, so they all count.
    static func isAnyForeground(_ states: some Sequence<UIScene.ActivationState>) -> Bool {
        isAnyForeground(states.map { SceneState(isOnThisDevice: true, state: $0) })
    }

    /// The same question of the live scene list, plus the asking scene's own
    /// phase.
    ///
    /// The phase is OR-ed in because it is the one answer that cannot be stale:
    /// it is the transition that triggered this call. `connectedScenes` is what
    /// sees the *other* windows, which is the half `scenePhase` alone could
    /// never answer. Safe to OR in even now: `RootView` lives in a `WindowGroup`,
    /// so the phase reaching here is always a window scene's own.
    @MainActor
    static func isAnyForeground(asking phase: ScenePhase) -> Bool {
        phase != .background
            || isAnyForeground(UIApplication.shared.connectedScenes.map { SceneState($0) })
    }
}
#endif

#if os(iOS) || os(tvOS)
/// The system's idle timer, wanted off for more than one reason at a time.
///
/// `isIdleTimerDisabled` is one flag for the whole app. An open book was the
/// only thing that ever set it; the search model's download is a second, and
/// the two overlap — a reader starts the download and goes back to their book.
/// Each writing the flag for itself would have the book closing let the phone
/// lock under the download, and the download finishing let it dim under the
/// book. So each states its own reason here, and the flag is whether any
/// reason stands.
@MainActor
enum IdleTimer {
    enum Reason: Hashable {
        /// `ScreenAwakeAssertion`'s: a book on screen.
        case openBook
        /// `AskCoordinator`'s: the search model is downloading.
        case searchModelDownload
    }

    private static var standing: Set<Reason> = []

    /// Whether `reason` is asking for the display to stay awake just now.
    static func isHeld(for reason: Reason) -> Bool { standing.contains(reason) }

    /// Takes or gives back one reason, and leaves the others as they are.
    static func hold(_ held: Bool, for reason: Reason) {
        if held {
            standing.insert(reason)
        } else {
            standing.remove(reason)
        }
        UIApplication.shared.isIdleTimerDisabled = !standing.isEmpty
    }
}
#endif

/// The single holder of the "keep the display awake" assertion.
///
/// One instance, owned by `AppModel`, because the state it guards is a global
/// on `UIApplication`: two screens each setting `isIdleTimerDisabled` for
/// themselves means whichever leaves second decides, and the reader that is
/// still open loses its hold — or worse, the reader that closed clears a flag
/// the still-open one is relying on. `AppModel` already owns both inputs that
/// change most often (`visibleReaderUUID` and which book is narrating), so it
/// is the only object that can see the whole decision at once.
///
/// Idempotent on purpose: `apply(_:)` is called from a rate observer that fires
/// on every play, pause, rate change and chapter boundary, and touching UIKit
/// on each of those for a value that has not moved is work for nothing.
@MainActor
final class ScreenAwakeAssertion {
    /// Whether the display is being held awake. Not merely for tests: it is
    /// what makes `apply(_:)` idempotent, and it is the value `AppModel`
    /// exposes so a sign-out or a background can be shown to have released.
    private(set) var isHeld = false

    /// Applies a decision, doing nothing when it has not changed.
    func apply(_ shouldKeepAwake: Bool) {
        guard shouldKeepAwake != isHeld else { return }
        isHeld = shouldKeepAwake
        #if os(iOS) || os(tvOS)
        // iOS is the platform the complaint was made about. tvOS gets the same
        // treatment because the television is the worst case of the two: this
        // app draws its page with TextKit and plays audio through a bare
        // `AVQueuePlayer`, so there is no video layer for tvOS to recognise and
        // suppress its screen saver against — and nobody touches a remote while
        // reading, which is precisely the condition the screen saver waits for.
        // An Apple TV is also mains-powered, so the battery objection that
        // makes the scope above so tight does not apply to it at all.
        //
        // macOS is deliberately left out; see the comment below.
        //
        // Through `IdleTimer`, not straight at the flag: the search model's
        // download holds the display too, and this letting go must not let go
        // for it.
        IdleTimer.hold(shouldKeepAwake, for: .openBook)
        #endif
        // Nothing on macOS. The Mac's spelling would be
        // `ProcessInfo.beginActivity(options: .idleDisplaySleepDisabled, ...)`, and
        // holding one is easy; releasing it on the terms the rest of this file
        // insists on is not. SwiftUI's `scenePhase` does not go `.background`
        // on macOS when the app is merely hidden or its window occluded — which
        // is why `TerminationWatcher` exists at all — so the "released when the
        // app leaves the foreground" leg of the decision has no signal behind
        // it there, and an activity assertion nothing releases is exactly the
        // flat battery this is scoped to avoid, on the one platform in the list
        // that runs on a battery for a working day. The Mac also has a real
        // Energy Saver setting its owner controls. If this is wanted on the
        // Mac, the missing piece is a foreground signal — `NSApplication`'s
        // `didHideNotification`/`didUnhideNotification` plus window occlusion —
        // not another branch here.
    }
}
