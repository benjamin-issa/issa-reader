import AVFoundation
import Foundation
import IssaCore
import Observation
#if canImport(UIKit) && !os(watchOS)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Plays a book's narration.
///
/// `AVPlayer` rather than `AVAudioEngine`: it handles HTTP range requests,
/// gapless queueing and rate changes without hand-rolling a scheduling layer,
/// and `audioTimePitchAlgorithm` gives pitch-corrected speech at high rates,
/// which is the single most-used audiobook feature.
@Observable
@MainActor
public final class AudioPlayer {
    /// Settable inside the module so a test can stand for a playing book
    /// without real audio reaching a real end — see `ReadalongFileEndTests`.
    public internal(set) var isPlaying = false
    /// Seconds into the currently loaded audio file.
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var currentAudioHref: String?

    /// 0...1, used by the sleep timer's fade-out.
    ///
    /// The fade owns this number outright — `NowPlayingController` hands the
    /// timer a closure that writes it every tick — so the per-book level cannot
    /// live here as well. It goes through `gain` instead, and the two are
    /// combined in `applyPlayerVolume`.
    public var volume: Float = 1.0 {
        didSet { applyPlayerVolume() }
    }

    /// This book's level, as a multiplier of the recorded one.
    ///
    /// Separate from `volume` because it must be able to exceed 1, which
    /// `AVPlayer.volume` cannot: a quietly mastered book needs *more* than the
    /// file has, and that gain can only come from the samples themselves. The
    /// value is pushed into the tap here so the real-time thread never has to
    /// ask this actor for it.
    public var gain: Float = 1 {
        didSet {
            // Clamp, then apply the clamped value, in one pass — the same
            // shape, and for the same reason, as `PlaybackSettings.playbackRate`
            // documents at length: this class is `@Observable`, so the property
            // is macro-synthesised and the assignment below *does* re-enter this
            // observer. Writing the clamped value afterwards regardless is what
            // makes the method not depend on knowing that.
            let legal = VolumeTrim.clampedGain(gain)
            if legal != gain { gain = legal }
            gainTap.gain.store(legal, ordering: .relaxed)
            // A book set louder mid-file gets its tap now, on the item that
            // is playing, and nothing is reloaded for it. After the store,
            // so the tap's first block is already at the level asked for.
            if let item = player.currentItem, !tapAttached {
                attachTapIfBoosted(to: item)
                if tapAttached {
                    IssaLog.info("audio boost attached to the file that is playing", [
                        "tag": Self.fileTag(currentAudioHref),
                        "at": String(format: "%.1f", currentTime),
                        "gain": String(format: "%.2f", legal),
                        "intent": isPlaying ? "playing" : "paused",
                    ])
                }
            }
            applyPlayerVolume()
        }
    }

    /// What the player is actually set to, for tests. The interesting cases are
    /// the ones where it is *not* `volume`: an item with no tap on it — a book
    /// set no louder than it was recorded, a stream with no loadable tracks —
    /// has the quieter half of the trim carried here.
    var underlyingVolume: Float { player.volume }

    /// Whether the loaded item can be played louder than it was recorded:
    /// whether it has audio tracks a tap could be put on.
    ///
    /// Whether one *is* on it is `tapAttached`. Until 1.12.1 every item was
    /// given a tap and this said whether it had one; a tap is now made only
    /// for a book that is set louder, and what a screen wants to know — can
    /// the louder half of the slider be heard — is the same question either
    /// way.
    ///
    /// False for anything whose tracks could not be loaded, and the fallback
    /// below depends on it. **Nil until something has been loaded to ask
    /// about**, which is a different answer from "no": a player that has not
    /// reached `load` yet is not a book that cannot be made louder, and a
    /// screen that read the two as one would caption every book for the moment
    /// before its first track resolves.
    ///
    /// Public because it is the only signal a reader has. Without the tap
    /// `applyPlayerVolume` below can only go *down* — `AVPlayer.volume` is
    /// documented 0…1 — so a book set louder plays at "as recorded" with
    /// nothing on screen to say why. That was a 3.5 dB silent loss on the
    /// percentage scale this replaced; with the +8 dB top rung it is an 8 dB
    /// one. `VolumeTrimRow` reads it and says so.
    public private(set) var tapCarriesGain: Bool?

    /// Whether a tap is on the item the player holds now.
    ///
    /// Only for a book set louder than it was recorded, and from the moment it
    /// is: at the load, or live when the level is raised mid-file. A level
    /// turned back down leaves the tap where it is until the file changes, and
    /// the tap goes on carrying the level; nothing is reloaded for a change of
    /// level.
    ///
    /// Why not on every item, as it was. A tap is a stage the book's audio has
    /// to pass through, it is put on an item that is already the current one,
    /// and a tap that is not handed the audio passes on silence while the
    /// clock runs (`tapProcess`). On 17 Dec 2026 a read-along went silent as
    /// it crossed into its next file, with the clock running and nothing in
    /// the log. Whether the tap was why is not known; a book at its recorded
    /// level or below no longer has one to ask about.
    private(set) var tapAttached = false

    /// Whether the boost has been taken off because the tap carrying it was
    /// not being given the book's audio (`checkTap`). Until the app is next
    /// in front the book plays no louder than it was recorded, and
    /// `VolumeTrimRow` says so.
    public private(set) var boostStoodDown = false

    /// The loaded item's audio tracks, kept so that a boost chosen mid-file
    /// has something to put its tap on. Emptied whenever the item goes.
    @ObservationIgnored private var audioTracks: [AVAssetTrack] = []

    /// The two levels, resolved into the one number `AVPlayer` accepts.
    ///
    /// With the tap attached the gain is already in the samples, so the fade
    /// multiplies it rather than replacing it. Without the tap the player's own
    /// volume is all there is: `min(gain, 1)` delivers "quieter", and "louder"
    /// degrades to as-recorded rather than to a value the API would clip
    /// anyway — which only arises where there is nothing to put a tap on, or
    /// the boost has been stood down. Nothing loaded yet takes the same branch
    /// as no tap, because there is no tap either way.
    private func applyPlayerVolume() {
        player.volume = tapAttached ? volume : volume * Swift.min(gain, 1)
    }

    /// Puts a tap on `item` when the book is set louder than it was recorded
    /// and the item has none: at each load, and when the level is raised.
    ///
    /// Only for the item the tracks were loaded for. While a new item's tracks
    /// are still being asked for there are none here, and the load attaches
    /// when they arrive.
    private func attachTapIfBoosted(to item: AVPlayerItem) {
        guard gain > 1, !tapAttached, !boostStoodDown, !audioTracks.isEmpty else { return }
        guard let mix = gainTap.makeAudioMix(for: audioTracks) else {
            // There were tracks and no tap could be made for any of them:
            // this item cannot be made louder after all.
            tapCarriesGain = false
            return
        }
        item.audioMix = mix
        tapAttached = true
        // Whatever the taps had counted before this one is not about it.
        tapWatch = nil
    }

    public var rate: Float = 1.0 {
        didSet {
            // Stopping is always safe; starting waits while a load is still
            // placing its item — see `placementPending`, and the placement
            // restores whatever `rate` is by then.
            if !isPlaying {
                player.rate = 0
            } else if !placementPending {
                player.rate = rate
            }
            // The effective rate, not the requested one. Observers treat a
            // non-zero rate as "playing" — the widget publishes `isPlaying`
            // from exactly this number — so choosing 1.5× on a paused book
            // must not announce that it started.
            notifyRateObservers(isPlaying ? rate : 0)
        }
    }

    /// The rate audio is genuinely playing at, as opposed to the one we asked
    /// for. `isPlaying` is a hand-maintained flag and stays true through a
    /// buffering stall, so publishing it as the Now Playing rate told iOS to
    /// keep advancing a clock that had stopped.
    public var effectiveRate: Float {
        player.timeControlStatus == .playing ? player.rate : 0
    }

    /// Called on every observed time update, so a coordinator can advance the
    /// read-along highlight without polling.
    public var onTimeUpdate: ((TimeInterval) -> Void)?
    /// Everything that wants to know the rate moved.
    ///
    /// A list, not one closure. Two things genuinely need this — the lock
    /// screen, so a play tap is not up to five seconds stale, and the widget,
    /// so a paused book stops claiming to be playing — and a single slot meant
    /// whichever attached second silently replaced the first.
    private var rateObservers: [ObjectIdentifier: (Float) -> Void] = [:]

    /// Registers an observer against an owner.
    ///
    /// Keyed rather than appended: `NowPlayingController.attach` runs every
    /// time the reader appears — a tab switch, a pop back from Contents — and
    /// appending meant one play tap eventually performed a dozen Now Playing
    /// rebuilds, with every closure retained for the life of the player.
    /// Registering twice for the same owner replaces, which is what the call
    /// sites have always assumed.
    public func setRateObserver(for owner: AnyObject, _ observer: @escaping (Float) -> Void) {
        rateObservers[ObjectIdentifier(owner)] = observer
    }

    /// Drops every observer, for a coordinator being torn down.
    public func removeRateObservers() {
        rateObservers.removeAll()
    }

    private func notifyRateObservers(_ rate: Float) {
        for observer in rateObservers.values { observer(rate) }
    }
    public var onFinishedFile: (() -> Void)?

    /// The engine. A variable, because the audio system can die under it:
    /// when iOS restarts its media services — a phone call was enough, on 21
    /// Nov 2026 — the player it had is a shell that takes a rate and makes no
    /// sound, and only a new one plays again. See `rebuildEngine`.
    @ObservationIgnored private var player = AVQueuePlayer()
    /// Which engine `player` is, bumped by every `makeEngine`. Observers
    /// capture it, so a report from an engine already replaced is ignored.
    private(set) var engineGeneration = 0
    /// One gain stage for the life of the player. It makes the tap for each
    /// item that needs one (`attachTapIfBoosted`), and holds the level they
    /// all read, so a chapter change does not drop it. Internal so a test can
    /// read, and raise, what its taps have counted.
    let gainTap = GainTap()
    /// Observer tokens live outside the actor so `deinit` — which is
    /// nonisolated under Swift 6 — can still tear them down.
    private let observers = ObserverTokens()

    /// Fired when the system interrupts playback and again when it is safe to
    /// resume, so the app can decide rather than guess.
    public var onInterruption: ((Bool) -> Void)?
    /// Fired when headphones are unplugged or a Bluetooth device disappears.
    public var onRouteLoss: (() -> Void)?

    public init() {
        Self.configureAudioSession()
        PlaybackEnvironmentLog.start()
        observeSession()
        observeApp()
        setUpEngine()
    }

    deinit {
        observers.tearDown()
    }

    /// The settings and observers an engine needs before it plays. Run for
    /// the first engine and for each one `makeEngine` builds, so a rebuilt
    /// engine is the first one again.
    private func setUpEngine() {
        observers.player = player
        player.actionAtItemEnd = .pause
        // Spoken audio at 1.5–3x is unlistenable without pitch correction, and
        // the time-domain algorithm is the one tuned for speech rather than
        // music.
        player.automaticallyWaitsToMinimizeStalling = false
        observeTimeControl()
        observeEngineStatus()
        observeTime(interval: observationInterval)
    }

    /// Replaces the engine with a fresh, empty one.
    ///
    /// The old engine's observers and time observer go first — a time
    /// observer can only be removed from the player it was added to — and it
    /// is emptied before it is dropped, so nothing it says afterwards reaches
    /// this class and nothing it held is kept alive.
    private func makeEngine() {
        observers.removeTimeObserver(from: player)
        observers.removeItemObservers()
        observers.removeEngineObservers()
        player.rate = 0
        player.currentItem?.cancelPendingSeeks()
        player.removeAllItems()
        player = AVQueuePlayer()
        engineGeneration &+= 1
        setUpEngine()
        // The item went with the engine, and its tap with it.
        tapAttached = false
        audioTracks = []
        applyPlayerVolume()
    }

    /// Prepares the session for spoken audio — without taking the audio route.
    ///
    /// `.playback` keeps sound going when the ring switch is silent and when the
    /// screen locks, which is the whole point of an audiobook app; `.spokenAudio`
    /// tells the system this is speech, so it ducks and resumes the way podcasts
    /// do rather than behaving like music. Declaring the category is free, but
    /// `setActive(true)` is what silences whatever else is audible — and this
    /// runs from `init`, which fires when a book is merely *opened*: a
    /// read-along builds its coordinator eagerly, so activating here stopped
    /// the reader's music the moment they tapped an aligned book. Activation
    /// waits for `play()`, the first moment the app intends to make sound.
    static func configureAudioSession() {
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        #elseif os(watchOS)
        // The same category, under the long-form policy: it is what lets a
        // Watch app keep playing with the screen off, and what sends the
        // sound to headphones (or, where the Watch allows, its speaker)
        // rather than to nothing. Spoken audio first, as on the phone; the
        // plain mode if the Watch will not take the two together, since a
        // session with no category set does not play at all. And the plain
        // mode alone once the Watch has refused spoken audio and given the
        // plain mode in this process: a new player, or a rebuild, that set
        // spoken audio again would have every press after it refused first.
        let session = AVAudioSession.sharedInstance()
        if Self.longFormSession.needsPlainMode {
            try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            return
        }
        do {
            try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio, options: [])
        } catch {
            try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        }
        #endif
    }

    /// Takes the audio route. Without an active session, playback is silent on
    /// a device even though the player reports it is running.
    ///
    /// - Returns: false when the system refused to activate it.
    @discardableResult
    static func activateAudioSession() -> Bool {
        #if os(watchOS)
        // Nothing is activated here. A long-form session goes active only
        // through `activateLongFormSession()`, which is asynchronous and may
        // put the system's route picker on screen, and this is called from
        // `play`, which is neither. So this answers whether that call has
        // already succeeded, and a play before it has is refused like any
        // other the system would not hand the audio to.
        return longFormSession.isActive
        #else
        #if os(iOS) || os(tvOS)
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            return false
        }
        #endif
        return true
        #endif
    }

    #if os(watchOS)
    /// Whether the Watch's long-form session is active. One for the process,
    /// as the session is.
    static let longFormSession = LongFormSession()

    /// Takes the Watch's audio route, and says whether it was given and what
    /// the system said with its answer.
    ///
    /// The one way a session becomes active on the Watch: whatever starts a
    /// book awaits this first and plays only when it was given. The system
    /// may show its own route picker before it answers, when no output has
    /// been chosen for it, and refuses if the wearer dismisses that, if
    /// nothing can play, or while another app holds the audio. A refusal in
    /// the spoken-audio mode that came back at once is asked once more in
    /// the plain mode (`LongFormSession.activate(_:)`).
    ///
    /// The session stops counting as active when the book's listening ends
    /// (`endSession`), when the system interrupts it, when the headphones it
    /// was playing through go away, and when the audio services restart. A
    /// play after any of those needs this again.
    @discardableResult
    public static func activateLongFormSession() async -> LongFormActivation {
        await longFormSession.activate(LongFormSession.Requests(
            request: {
                await withCheckedContinuation { continuation in
                    AVAudioSession.sharedInstance().activate(options: []) { activated, error in
                        continuation.resume(returning: LongFormAnswer(activated: activated, error: error))
                    }
                }
            },
            isSpokenAudio: { AVAudioSession.sharedInstance().mode == .spokenAudio },
            useDefaultMode: {
                do {
                    try AVAudioSession.sharedInstance().setCategory(
                        .playback, mode: .default, policy: .longFormAudio, options: [])
                    return true
                } catch {
                    IssaLog.failure("set the Watch's audio category in the plain mode", error)
                    return false
                }
            }))
    }
    #endif

    /// Stops, and gives the audio route back so whatever this interrupted can
    /// carry on.
    ///
    /// For the ends of listening — the book running out, the sleep timer
    /// expiring — and for nothing else. The session is non-mixable, so going
    /// active stopped the listener's music, and nothing ever went inactive:
    /// without `.notifyOthersOnDeactivation` the app that was interrupted is
    /// never told it may resume. An ordinary pause keeps the route, as Apple's
    /// own players do, and the hand-off from the car to the reader must too —
    /// the book is still being listened to there.
    public func endSession() {
        pause(reason: .sessionEnded)
        sessionsEnded += 1
        holdsSession = false
        #if os(iOS) || os(tvOS) || os(watchOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        #if os(watchOS)
        Self.longFormSession.ended()
        #endif
    }

    /// Takes the session for a play. A test seam: the system's answer is what a
    /// call in progress changes, and nothing else can stage it.
    var activateSession: () -> Bool = { AudioPlayer.activateAudioSession() }

    /// Whether the session was given to this player the last time it asked,
    /// and nothing it has been told of has taken it since: an interruption,
    /// the audio services restarting, or the player giving it back itself.
    ///
    /// The narration running on into its next file reads this instead of
    /// asking again (`play(because:)`). There is no asking the system whether
    /// a session is active, so this is the player's own account, and wherever
    /// it is in doubt it says no and the session is asked for.
    private(set) var holdsSession = false

    /// Whether a file change asks for the session even while this player
    /// holds it.
    ///
    /// On the Watch it does, as it always has. Asking there activates nothing
    /// — it reads what the process was last told (`LongFormSession`) — and
    /// that can change without this player hearing of it, when another start
    /// asks for the session and is refused.
    #if os(watchOS)
    private static let fileChangeAsksForSession = true
    #else
    private static let fileChangeAsksForSession = false
    #endif

    /// How many times `endSession` has run, for tests: the deactivation itself
    /// is a no-op off a device.
    private(set) var sessionsEnded = 0

    /// Called when a rate is *chosen* through `choose(rate:)` — a bound speed
    /// control — so it can be remembered as the listener's speed.
    public var onRateChosen: ((Float) -> Void)?

    /// Sets the rate as the listener's own choice.
    ///
    /// `rate` is also written by things that are not a choice — restoring the
    /// saved speed when a book opens, the hand-off carrying it across — so
    /// persisting from `rate`'s observer would write back what was just read.
    /// The bound speed-up and speed-down actions used to set `rate` and nothing
    /// else, so a speed picked from a steering-wheel or headphone button was
    /// lost at the next book, the next launch, and the car-to-reader hand-off.
    public func choose(rate chosen: Float) {
        rate = chosen
        onRateChosen?(rate)
    }

    /// The system took the audio session: pause, remembering whether the book
    /// was playing so the end of the interruption can carry on.
    ///
    /// - Parameter wasSuspended: the system's report that the interruption
    ///   began because the app was suspended. That one has already ended by the
    ///   time it is delivered and no `.ended` follows, so it is not an
    ///   interruption: nothing is latched and the player is not held back.
    func interruptionBegan(wasSuspended: Bool = false) {
        // Either way the session is not this player's to assume any more.
        holdsSession = false
        #if os(watchOS)
        // Either way the system has the session now, and only an activation
        // gives it back.
        Self.longFormSession.ended()
        #endif
        if wasSuspended {
            // Over before it was heard, so nothing is latched and no
            // interruption is under way. But a player that claimed to be
            // playing has lost its session: it is brought to paused, as the
            // system's pause and not the listener's.
            if isPlaying { stopPlaying(reason: .systemSuspension) }
            return
        }
        // Latched *after* the pause, not before: `pause()` clears it, because
        // an explicit pause during an interruption must not be undone when the
        // interruption ends. Setting it first would have this pause wipe the
        // very flag it is recording.
        //
        // A second `began` before the first has ended — a navigation prompt
        // and then a call — finds the player already paused by the first, and
        // must not record that as the state to go back to: the end would then
        // leave a book the listener was in the middle of silent. A pause the
        // listener makes in between still clears it, through `pause()`.
        let wasPlaying = isPlaying || latchIsLive
        // Not `pause()`: the system's pause is not the listener's, and a start
        // that is opening its file reads a changed `pauseCount` as the
        // listener's last word and never plays. Such a start has `isPlaying`
        // false and no latch, so nothing would resume it either; see
        // `playAfterStart`.
        stopPlaying(reason: .interruption)
        interruptionsBegun &+= 1
        wasPlayingBeforeInterruption = wasPlaying
        // The latch lives from the latest `began`: an interruption that
        // goes on keeps it, and one whose end never came stops being believed.
        latchedAt = wasPlaying ? interruptionClock() : nil
        interruptedAt = interruptionClock()
        onInterruption?(false)
    }

    /// The system gave the session back.
    func interruptionEnded(shouldResume: Bool) {
        let resumes = shouldResume && latchIsLive
        lastInterruptionEndedWithResume = shouldResume
        // Spent, either way. Without clearing it a second `.ended` with no
        // intervening `.began` — which the system does deliver — resumed a book
        // the listener had stopped.
        wasPlayingBeforeInterruption = false
        latchedAt = nil
        // Over before the resume below, so that its `play()` plays.
        interruptedAt = nil
        if resumes {
            #if os(iOS) || os(tvOS)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            #if os(watchOS)
            // The Watch's session comes back only through its asynchronous
            // activation, so the resume is a start that waits on it: a pause
            // or another interruption in between is the last word, and an
            // activation the system refuses is reported as a refused play is.
            let token = beginStart()
            callEndRetry = Task { [weak self] in
                _ = await Self.activateLongFormSession()
                guard !Task.isCancelled else { return }
                self?.playAfterStart(token, because: .callEnded)
            }
            #else
            if activateSession() {
                play(because: .callEnded)
            } else {
                // The route can take a moment to come back from the call
                // profile — a car, AirPods — and a refusal now is not yet
                // "audio busy". Tried once more shortly, as a start: a pause
                // or another interruption in between is the last word.
                let token = beginStart()
                IssaLog.info("resume after the call deferred: the session is not back yet", [:])
                callEndRetry = Task { [weak self] in
                    guard let delay = self?.callEndRetryDelay else { return }
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                    self?.playAfterStart(token, because: .callEnded)
                }
            }
            #endif
        }
        onInterruption?(resumes)
    }

    /// How long a resume the session refused when a call ended waits before
    /// its one more try. A variable so a test can shorten it.
    var callEndRetryDelay: Duration = .milliseconds(500)
    /// That one more try, for a test to await.
    private(set) var callEndRetry: Task<Void, Never>?

    /// Handles the two things that stop audio without the app asking.
    ///
    /// A phone call interrupts; the system says when it is over and whether it
    /// expects playback to resume. Unplugging headphones is a route change, and
    /// the convention — which every audio app is judged against — is to pause
    /// rather than start playing a book out loud in a quiet room.
    private func observeSession() {
        #if os(iOS) || os(tvOS) || os(watchOS)
        let center = NotificationCenter.default
        observers.interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(), queue: .main,
        ) { [weak self] note in
            // Read the primitives out of the notification here: Notification is
            // not Sendable, so carrying it across the actor boundary is a race.
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            // 1 is `.appWasSuspended` (named by the deprecated reason constant);
            // the older `wasSuspended` flag says the same on earlier systems.
            let rawReason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            let suspendedFlag = (note.userInfo?[AVAudioSessionInterruptionWasSuspendedKey] as? NSNumber)?.boolValue ?? false
            let wasSuspended = rawReason == 1 || suspendedFlag
            MainActor.assumeIsolated {
                guard let self, let rawType,
                      let type = AVAudioSession.InterruptionType(rawValue: rawType)
                else { return }
                switch type {
                case .began:
                    self.interruptionBegan(wasSuspended: wasSuspended)
                case .ended:
                    let options = rawOptions.map(AVAudioSession.InterruptionOptions.init) ?? []
                    self.interruptionEnded(shouldResume: options.contains(.shouldResume))
                @unknown default:
                    break
                }
            }
        }

        // The audio system restarted under the app. Apple's guidance is to set
        // the session up again and to build every AVFoundation object afresh:
        // the player that was there takes a rate and makes no sound. See
        // `mediaServicesWereReset`.
        observers.mediaReset = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.mediaServicesWereReset() }
        }

        observers.route = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main,
        ) { [weak self] note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let rawReason,
                      AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable
                else { return }
                self.pause(reason: .routeLoss)
                #if os(watchOS)
                // What is left to play through may be the Watch's own
                // speaker. The next play asks for the route again, so that
                // nothing carries on out loud by itself.
                Self.longFormSession.ended()
                #endif
                self.onRouteLoss?()
            }
        }
        #endif
    }

    /// Whether the interruption arrived mid-playback, so a resume is only
    /// offered to someone who was actually listening.
    private var wasPlayingBeforeInterruption = false
    private var latchedAt: ContinuousClock.Instant?
    /// When the interruption now in progress began, nil between interruptions.
    private var interruptedAt: ContinuousClock.Instant?
    /// How many interruptions have begun, and whether the latest to end said
    /// the book should resume. What a start's token reads; see `beginStart`.
    private var interruptionsBegun = 0
    private var lastInterruptionEndedWithResume = false

    /// Whether the system has the session: an interruption has begun and its
    /// end has not been seen, within the latch's lifetime. The system does not
    /// always deliver an `.ended`, and a play that waited on one for good
    /// would leave the book silent for the listener who asks for it.
    private var isInterrupted: Bool {
        guard let interruptedAt else { return false }
        return interruptionClock() - interruptedAt <= interruptionLatchLifetime
    }

    /// How long after the latest interruption began its end may still resume
    /// the book. The system does not always deliver an `.ended`, and a latch
    /// that never lapsed let a much later, unrelated interruption's end start
    /// the book by itself. An hour, so the end of a long phone call still
    /// resumes. Internal for the tests.
    var interruptionLatchLifetime: Duration = .seconds(3600)
    /// The clock the latch is read against. A test moves its own, so a
    /// loaded machine's slow sleep cannot be mistaken for a long call.
    var interruptionClock: () -> ContinuousClock.Instant = { ContinuousClock.now }

    /// Whether the book was playing when an interruption began, and that
    /// interruption is recent enough to be the one now ending.
    private var latchIsLive: Bool {
        guard wasPlayingBeforeInterruption, let latchedAt else { return false }
        return interruptionClock() - latchedAt <= interruptionLatchLifetime
    }

    /// Coarse cadence, used when nothing is watching the highlight closely.
    static let idleObservationInterval: TimeInterval = 1.0
    /// Fine cadence, used only while a reader is on screen following narration.
    /// Anything faster wakes the CPU for no visible benefit; the display link
    /// interpolates between these.
    static let activeObservationInterval: TimeInterval = 0.20

    /// Switches observation cadence. Called when the reader appears and
    /// disappears, so a screen-off listening session costs a fraction of the
    /// wakeups an always-fine observer would.
    public func setHighFrequencyUpdates(_ enabled: Bool) {
        observationInterval = enabled ? Self.activeObservationInterval : Self.idleObservationInterval
        observeTime(interval: observationInterval)
    }

    /// The cadence asked for last, so a rebuilt engine is observed at it too.
    private var observationInterval = AudioPlayer.idleObservationInterval

    private func observeTime(interval: TimeInterval) {
        observers.removeTimeObserver(from: player)
        let time = CMTime(seconds: interval, preferredTimescale: 600)
        let engine = engineGeneration
        observers.time = player.addPeriodicTimeObserver(forInterval: time, queue: .main) { [weak self] time in
            guard let self else { return }
            MainActor.assumeIsolated {
                // A CMTime is not a Double. This observer is attached to the
                // player, not the item, and it keeps firing across a track
                // change — at which point `removeAllItems()` has left no current
                // item and the player's time is `.invalid`, whose `.seconds` is
                // NaN. Forwarding that poisoned the book clock: it survived
                // every downstream clamp, was published to Now Playing as a
                // non-finite elapsed, and made a skip seek to zero.
                let seconds = time.seconds
                guard time.isValid, seconds.isFinite else { return }
                self.engineTicked(seconds, engine: engine)
            }
        }
    }

    /// One tick of engine `engine`'s clock. Internal so a test can deliver
    /// one at a moment of its choosing.
    func engineTicked(_ seconds: TimeInterval, engine: Int) {
        // Not a tick from an engine already replaced, or from the new one
        // while the rebuild is still putting the book back: its time is the
        // fresh item's first second, and handing that on would jump the
        // read-along highlight to the file's first sentence, turn the page
        // back and tell the sleep timer a chapter had ended.
        guard engine == engineGeneration, !rebuilding else { return }
        let moved = seconds - currentTime
        currentTime = seconds
        // Heard to play: the clock went forward by about a tick.
        if isPlaying, startFailure != nil, moved > 0, moved < 5 { confirmPlaying() }
        onTimeUpdate?(seconds)
    }

    /// What became of a `load`, which decides what its caller may write.
    ///
    /// A `Bool` said only whether a later *load* had replaced this one. It
    /// could not say that a later *seek* had taken the playhead — a scrub into
    /// the file this load was still opening — so the load went on to run its
    /// own trailing seek over the newer one, and `AudiobookCoordinator` then
    /// restated its clock from the load's offset: the audio and the clock both
    /// ended up where the listener had just left.
    public enum LoadOutcome: Equatable, Sendable {
        /// The item is this call's, and the playhead is where it asked.
        case loaded
        /// The item is this call's, but a seek made while it was opening owns
        /// the playhead. The load ran no trailing seek and left the rate to that
        /// seek. Nothing is wrong with the audio; a caller must simply not
        /// restate a clock from this call's offset.
        case overtaken
        /// A later load replaced the item while this one was awaiting
        /// AVFoundation, and owns everything now.
        case superseded
        /// The file would not open: its duration could not be loaded. The
        /// player has paused, so nothing claims to be playing over silence.
        ///
        /// A missing file, a chunk deleted from disk under a paused book, a
        /// streamed track whose request failed or whose token expired. Every
        /// one of these used to come back as success, with `isPlaying` left
        /// true and every surface drawing a pause glyph over silence while the
        /// sleep timer counted down.
        case failed
    }

    /// Loads an audio file, local or streamed, and says what became of it.
    ///
    /// Readaloud audio lives inside the EPUB, so the caller extracts it first;
    /// this never sees the archive. A streamed audiobook track instead needs
    /// credentials, and `cookies` is how they travel: Storyteller accepts its
    /// session token as an `st_token` cookie, and `AVURLAssetHTTPCookiesKey` is
    /// public API, unlike the header field key everyone reaches for first.
    ///
    /// The guards live here rather than only in `AudiobookCoordinator`, where
    /// one sat *after* the damage: everything past the `await` below writes
    /// player state, so two overlapping loads — a scrub racing an end-of-track
    /// advance, two remote commands in a burst — left `duration` describing one
    /// file while the queue held another, and seeked the new item to the old
    /// one's clip time. Two guards, because two things can overtake a load: a
    /// later load takes the item (`itemGeneration`), and a later seek takes
    /// only the playhead (`playheadGeneration`).
    ///
    /// - Parameter fileChange: true when the narration ran off the end of one
    ///   file and this is the next. Nothing is done differently for it; it is
    ///   written to the log, with what the player was left holding, because a
    ///   file change is where a book has gone silent with nothing to say why.
    @discardableResult
    public func load(
        url: URL, href: String, startAt offset: TimeInterval = 0, cookies: [HTTPCookie] = [],
        fileChange: Bool = false,
    ) async -> LoadOutcome {
        guard fileChange else {
            return await open(url: url, href: href, startAt: offset, cookies: cookies)
        }
        // Read before the file goes: where it ended, against how long it was,
        // says whether it ran out or was cut short.
        let from = Self.fileTag(currentAudioHref ?? source?.href)
        let endedAt = player.currentTime().seconds
        let length = duration
        let began = ContinuousClock.now
        let outcome = await open(url: url, href: href, startAt: offset, cookies: cookies)
        let took = ContinuousClock.now - began
        var fields: [String: String] = [
            "from": from,
            "to": Self.fileTag(href),
            "endedAt": String(format: "%.1f", endedAt),
            "duration": String(format: "%.1f", length),
            "loadMs": String(Int((Double(took.components.seconds) * 1_000
                + Double(took.components.attoseconds) / 1e15).rounded())),
            "outcome": String(describing: outcome),
            "intent": isPlaying ? "playing" : "paused",
            "item": player.currentItem.map { Self.describe($0.status) } ?? "none",
            "readyAtStart": readyWhenRateRestored.map(String.init) ?? "",
        ]
        fields.merge(levelFields()) { _, new in new }
        fields.merge(Self.outputFields()) { _, new in new }
        IssaLog.info("audio file change", fields)
        return outcome
    }

    /// The load itself: `load`, without the line a file change writes.
    private func open(
        url: URL, href: String, startAt offset: TimeInterval, cookies: [HTTPCookie],
    ) async -> LoadOutcome {
        itemGeneration &+= 1
        playheadGeneration &+= 1
        let item = itemGeneration
        let playhead = playheadGeneration
        // Whatever an earlier start's check would find is about another item.
        stopStartCheck()
        // Until this load or a seek that overtakes it has put the playhead
        // where it belongs, nothing may start the engine — see
        // `placementPending`.
        placementPending = true
        // Each load is a placement of its own: one that replaces a load still
        // placing starts the watchdog's count again, rather than inheriting
        // the first one's and being called stuck for the burst's length.
        placementBeganAt = .now
        placementTarget = offset
        currentAudioHref = href
        // Kept, so a rebuilt engine can open the same thing again.
        source = (url, href, cookies)
        // The clock belongs to the file being replaced. Left alone it kept
        // reporting the previous file's position until the periodic observer
        // next fired — up to a second with the screen off, which is exactly
        // when `previousChapter` reads it to decide between "restart this
        // chapter" and "go back one". A rebuild's load is not a replacement:
        // the file is the same, and the clock is held at the place it reopens.
        let holdsClock = nextLoadHoldsClock
        nextLoadHoldsClock = false
        currentTime = holdsClock ? offset : 0
        // A load that is not the rebuild's own takes the item from it: the
        // rebuild's load may sit in AVFoundation for a network round trip
        // more, and until it came back every tick was dropped, the start
        // check was off and a second reset was ignored, over a healthy engine.
        if rebuilding, !holdsClock {
            rebuilding = false
            IssaLog.info("audio engine rebuild overtaken by a newer load", [:])
        }
        // A file on disk whose name is not an audio name — a download is kept as
        // `.epub` — is opened as the type its bytes say; see `AudioFileKind`.
        var options: [String: Any] = url.isFileURL ? AudioFileKind.assetOptions(forFileAt: url) ?? [:] : [:]
        if !cookies.isEmpty { options[AVURLAssetHTTPCookiesKey] = cookies }
        currentItemIsFile = url.isFileURL
        let asset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.audioTimePitchAlgorithm = .timeDomain

        observers.removeItemObservers()
        observers.end = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.itemReachedEnd(generation: item) }
        }
        // The two ways an item says it has stopped for good rather than reached
        // its end: it never became playable, or it stopped part-way — a stream
        // that lost its network, a file that went from under it. Neither was
        // observed, so the player went on claiming to play.
        observers.failedToEnd = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: playerItem, queue: .main,
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error
            let reason = error.map { String(describing: $0) } ?? "unknown"
            let servicesReset = error.map(Self.isMediaServicesReset) ?? false
            MainActor.assumeIsolated {
                self?.itemDidStop(generation: item, reason: reason, servicesReset: servicesReset)
            }
        }
        // Said, not acted on: a stall with nothing behind it ends by itself, and
        // the watchdog is what acts when one does not.
        observers.stalled = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: playerItem, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.logState("audio playback stalled") }
        }
        observers.status = playerItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let reason = observed.error.map { String(describing: $0) } ?? "unknown"
            let servicesReset = observed.error.map(Self.isMediaServicesReset) ?? false
            Task { @MainActor [weak self] in
                self?.itemDidStop(generation: item, reason: reason, servicesReset: servicesReset)
            }
        }
        // What the item writes down about trouble it got over, or did not:
        // said, since none of it reaches the status or the stall above.
        observers.errorLog = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemNewErrorLogEntry, object: playerItem, queue: .main,
        ) { [weak self] note in
            let event = (note.object as? AVPlayerItem)?.errorLog()?.events.last
            // Not the entry's address: for a stream that is the server's.
            let fields = [
                "domain": event?.errorDomain ?? "",
                "code": event.map { String($0.errorStatusCode) } ?? "",
                "comment": event?.errorComment ?? "",
            ]
            MainActor.assumeIsolated {
                guard let self, item == self.itemGeneration else { return }
                var all = fields
                all["file"] = Self.fileTag(self.currentAudioHref)
                self.logState("audio item logged an error", all)
            }
        }

        // Stopped explicitly before the item changes hands, rather than trusting
        // the queue to drop its rate when it empties: the new item must not
        // start until it has been placed — see `placementPending`.
        player.rate = 0
        // A seek still waiting on the outgoing item is released before the
        // item goes. Measured: a seek pending on an item that has failed is
        // never called back, and removing the item does not change that — the
        // coordinator's in-flight counter around it would never come down, and
        // the clock would be ignored for the rest of the session.
        player.currentItem?.cancelPendingSeeks()
        player.removeAllItems()
        player.insert(playerItem, after: nil)
        // The new item has no tap, and no tracks to put one on until they
        // load: whatever level the old item's tap was carrying is the
        // player's own to carry from here.
        tapAttached = false
        audioTracks = []
        readyWhenRateRestored = nil
        applyPlayerVolume()
        // Both asked for at once: the tracks are wanted for the gain tap, and
        // asking for them one after the other would be a second network round
        // trip on every streamed track — and a second window in which a later
        // `load` could overtake this one. Both requests are in flight before
        // either is awaited, so this stays one round trip and one window, and
        // the generations are checked once both answers are in.
        //
        // Two of them rather than `load(.duration, .tracks)`, though, because
        // that form is all-or-nothing: a track list that will not load — an
        // HLS playlist, which `makeAudioMix`'s own doc anticipates — nilled the
        // *duration* along with it, so the scrubber lost its length, "…m left"
        // disappeared, and the end-of-track arithmetic ran against zero for an
        // asset whose duration had resolved perfectly well. Caught one at a
        // time, a `.tracks` failure costs the gain tap and nothing else.
        async let loadingDuration = asset.load(.duration)
        async let loadingTracks = asset.load(.tracks)
        if let hook = whileLoadingAsset {
            whileLoadingAsset = nil
            await hook()
        }
        let loadedDuration: CMTime?
        var failure: (any Error)?
        do {
            loadedDuration = try await loadingDuration
        } catch {
            loadedDuration = nil
            failure = error
        }
        let loadedTracks = try? await loadingTracks
        guard item == itemGeneration else { return .superseded }
        // Item-scoped, so written even when a seek has since taken the
        // playhead: the item is still this load's, and these describe it.
        //
        // `?? 0` cannot catch NaN, and a streamed asset with an indefinite
        // duration reports exactly that.
        let seconds = loadedDuration?.seconds ?? 0
        duration = seconds.isFinite ? seconds : 0
        // Before the seek and the rate restore, so the first sample this item
        // plays is already at the book's level. Every read-along file and every
        // audiobook track passes through here, which is why a chapter change
        // needs no separate hook.
        //
        // A tap only for a book set louder than it was recorded — see
        // `tapAttached`. Whether the item *could* carry one is answered for
        // every item, because that is what the volume row asks.
        audioTracks = (loadedTracks ?? []).filter { $0.mediaType == .audio }
        tapCarriesGain = gainTap.canCarry(audioTracks)
        attachTapIfBoosted(to: playerItem)
        applyPlayerVolume()
        // A file that will not open is not a place to be. Stopped here, before
        // anything is told it landed: `isPlaying` is what the transport, the
        // sleep timer and the widget all read.
        if let failure {
            itemDidFail(generation: item, reason: String(describing: failure))
            return .failed
        }
        // Playhead-scoped from here on. A seek made while this load was
        // opening its file — a scrub, the next sentence tapped, a held remote
        // button — has already put the playhead where the listener asked, and
        // restored the rate; seeking back to this load's own offset now is the
        // write that lost it.
        // The item can also fail without its duration throwing: the status
        // observer above stands it down, and nothing past here can place it.
        guard failedItem != item else { return .failed }
        guard playhead == playheadGeneration else { return .overtaken }
        // Placed by a seek at every offset, zero included, and the rate is
        // restored by that seek landing on an item that is ready.
        //
        // An offset of exactly 0 used to have no seek: the rate went straight
        // back on, the moment the tracks had loaded and the mix had been set,
        // whether or not the item was ready to play — and the player does not
        // wait to minimise stalls. Every narration file but a book's first
        // begins there, so that branch was every file change, and it was the
        // only start with nothing between the item changing hands and the
        // engine running. A read-along that went silent at a file change with
        // its clock running (17 Dec 2026) took it. Not shown to be the cause;
        // but there is no reason for one start to be unlike the rest.
        //
        // Not by putting the item in the queue later, once it has loaded: a
        // seek that overtakes this load has to find its item there (above).
        beforeTrailingSeek?()
        guard await seekPlayhead(offset, generation: playhead) else {
            guard item == itemGeneration else { return .superseded }
            return failedItem == item ? .failed : .overtaken
        }
        // Asked once more on the way out, because both ways an item says it
        // failed can arrive while it is being placed. The status observer hops
        // through a Task, so with no trailing seek to wait on this method
        // returned before that Task ran; and a failure that lands while the
        // trailing seek is pending releases the seek through
        // `cancelPendingSeeks` without taking the playhead from it, so the seek
        // came back owning the playhead and this said `.loaded` for a dead item
        // — and its caller pressed play over it.
        if playerItem.status == .failed {
            itemDidFail(
                generation: item, reason: playerItem.error.map { String(describing: $0) } ?? "unknown")
        }
        guard failedItem != item else { return .failed }
        return .loaded
    }

    /// Takes the loaded file out of the player, leaving it paused and empty.
    ///
    /// `load` with nothing to load: for a coordinator that is putting its
    /// position back to the start, which has to stop the player describing a
    /// file. The periodic observer is attached to the player rather than to the
    /// item, and it fires on a pause and on a seek as well as on playback — so
    /// while `currentAudioHref` names a file, every tick is a question a
    /// coordinator can answer with a sentence in it. Cleared, `advance(to:)`
    /// has nothing to resolve the clock against.
    ///
    /// Both generations are bumped, so a `load` still opening its file comes
    /// back `.superseded` and a seek still landing returns without writing the
    /// clock or the rate, exactly as if a newer load had replaced them. The
    /// rate the listener chose, and the level, are untouched: they belong to the
    /// player, not to the file.
    ///
    /// The next `load` is a new item and plays, as after any other.
    func unload() {
        pause(reason: .unloaded)
        itemGeneration &+= 1
        playheadGeneration &+= 1
        placementPending = false
        // The end and failure observers go with the item they were watching,
        // and a notification that item had already queued goes with them — see
        // `ReadalongCoordinator.advanceToNextFile`.
        observers.removeItemObservers()
        player.currentItem?.cancelPendingSeeks()
        player.removeAllItems()
        // The tap went with the item; the level is the player's own to carry.
        tapAttached = false
        audioTracks = []
        applyPlayerVolume()
        currentAudioHref = nil
        source = nil
        currentTime = 0
        duration = 0
        lastStopReason = nil
    }

    /// What the newest `load` opened, so `rebuildEngine` can open it again on
    /// a fresh engine. Nil before anything is loaded and after `unload`.
    @ObservationIgnored private var source: (url: URL, href: String, cookies: [HTTPCookie])?
    /// Set by `rebuildEngine` for its own load, which reopens the same file at
    /// the same place: the clock stays there rather than reading zero while
    /// the file opens. Spent by the load that reads it.
    @ObservationIgnored private var nextLoadHoldsClock = false

    /// Bumped by every `load` and by `unload`. Guards what belongs to the
    /// *item*: its duration, its audio mix, the volume fallback that depends on
    /// the mix.
    private var itemGeneration = 0
    /// Bumped by every `load`, every `seek(to:)` and `unload`. Guards what
    /// belongs to the *playhead*: `currentTime`, a load's trailing seek, and the
    /// rate restore that follows a seek. Readable for tests.
    private(set) var playheadGeneration = 0
    /// Whether the newest load's item has yet to be put where it belongs.
    ///
    /// Between `load` inserting a new item and that item's seek landing,
    /// starting the engine plays the new file from its first second — and for
    /// a streamed track that window is a network round trip. `play()` and
    /// `rate` both used to set the engine's rate straight away, as did a
    /// superseded load's seek completing late. They now record the intent and
    /// leave the engine alone; whatever places the item — the load's own tail,
    /// or a seek that overtook it — restores the rate when it lands.
    ///
    /// A flag for the newest item rather than a count of loads in flight: a
    /// load a newer one superseded can stay suspended in AVFoundation for a
    /// network round trip after the newer one has finished, and counting it
    /// held a listener's play button down that whole time.
    private var placementPending = false {
        didSet {
            if !placementPending { placementBeganAt = nil }
            else if !oldValue { placementBeganAt = .now }
        }
    }

    /// Called from inside `load` once its item is in the queue and the asset has
    /// been asked for its duration and tracks, before either answer is awaited.
    ///
    /// `AudiobookCoordinator.whileLoading`'s counterpart one layer down, and a
    /// test seam for the same reason: a seek or a load made inside it lands in
    /// the window a real overtaking command lands in, deterministically. Nil on
    /// every path a listener can reach, spent when it fires, and behind an
    /// `if let`, so a shipping build adds no suspension point.
    var whileLoadingAsset: (@MainActor () async -> Void)?

    /// Called from inside `load` just before its own trailing seek is issued:
    /// the window in which an item that fails leaves that seek to land on a
    /// dead item. A test seam, nil on every path a listener can reach, and
    /// synchronous, so it adds no suspension point.
    var beforeTrailingSeek: (@MainActor () -> Void)?

    /// The rate the engine is set to, for tests: the interesting cases are the
    /// ones where it is not `rate`.
    var engineRate: Float { player.rate }
    /// Where the engine's playhead is, for tests: `currentTime` is what this
    /// class last *said*, and the two disagreeing is the bug class above.
    var engineTime: TimeInterval { player.currentTime().seconds }

    /// Why a start was asked for, which the log says: "the audio stopped"
    /// is answered by what started it and what stopped it, and on 21 Nov
    /// 2026 the log could say neither.
    public enum StartReason: String, Sendable {
        /// The reader, or a command they gave: a button, the lock screen, the
        /// car.
        case reader
        /// An interruption ended and asked for the book to carry on.
        case callEnded
        /// The narration ran on into its next file.
        case nextFile
        /// The engine was rebuilt under a book that was playing.
        case rebuild
        /// The book moved between the car and the reader.
        case handOff
        /// Ask by voice closed and resumed playback it had paused.
        case askEnded
    }

    public func play(because reason: StartReason = .reader) {
        // Nothing is claimed over an item that would not play. The session is
        // non-mixable, so activating it stopped the listener's music — or the
        // car's working stream — and `isPlaying` drew a pause glyph over
        // silence that nothing ever stood down, because `itemDidFail` fires
        // once per item. The coordinators reopen the file instead; see their
        // `resume()`. The next `load` is a new item, and plays.
        guard !itemHasFailed else {
            IssaLog.info("play refused: the loaded audio would not play", [:])
            if isPlaying, !isInterrupted { stopPlaying(reason: .refused) }
            fail(.wouldNotOpen)
            return
        }
        // Activated here, not in `init`: a non-mixable session interrupts
        // whatever else is playing the moment it goes active, which is right
        // when the listener asks for narration and wrong when they only
        // opened the book.
        // A play is never swallowed: not by an interruption whose end may never
        // come (the system says nothing when it gave the session back before
        // the app was running), and not by one the listener is simply asking
        // to be over. If the system will not hand the session back the play is
        // reported as a failed one is, and nothing claims to be playing.
        //
        // Except that the narration running on into its next file does not
        // ask again for a session it holds. It is not a new start: the book
        // has been playing all along. Asking again was a second activation at
        // every file change, at the one moment the output is known to have
        // gone quiet with nothing said (17 Dec 2026), and an activation is a
        // moment at which the system may choose again where the sound goes.
        // Not shown to be why; but nothing is gained by asking for what is
        // already held. Whenever this player has heard of anything taking
        // the session, it asks as before.
        let carriesOn = reason == .nextFile && isPlaying && holdsSession
            && !Self.fileChangeAsksForSession
        guard carriesOn || activateSession() else {
            holdsSession = false
            // Refused while an interruption is under way: the system has the
            // session, so this is the book that interruption's end resumes.
            if isInterrupted {
                wasPlayingBeforeInterruption = true
                latchedAt = interruptionClock()
            }
            IssaLog.info("play refused: the audio session would not activate", [:])
            // A book already playing — the next file's start, a rebuild's —
            // must not stay "playing" over a session it does not have.
            if isPlaying, !isInterrupted { stopPlaying(reason: .refused) }
            fail(.audioBusy)
            return
        }
        holdsSession = true
        // The listener's own play is the last word on what an interruption
        // should do afterwards, and ends the one it was asked during.
        wasPlayingBeforeInterruption = false
        latchedAt = nil
        interruptedAt = nil
        lastStopReason = nil
        // Every start but the rebuild's own gets one rebuild if it turns out
        // to make no sound; the rebuild's start gets none, so a dead audio
        // system ends in a stop and a message rather than a loop.
        if reason != .rebuild { rebuildSpent = false }
        // Said for every start, and for the next file's as well, which finds
        // the book already playing: it is a start of the engine all the same,
        // and until 1.12.1 the log had no line for it.
        if !isPlaying || reason == .nextFile {
            var fields: [String: String] = [
                "tag": Self.fileTag(currentAudioHref),
                "at": String(format: "%.1f", currentTime),
                "why": reason.rawValue,
            ]
            // The file's own name only where it always has been written, at a
            // start the listener made. The line a file change adds, at every
            // boundary of a long book, names the file by its tag alone: a
            // name can carry the book's title, and the log is made to be sent.
            if reason != .nextFile { fields["file"] = currentAudioHref ?? "" }
            fields.merge(levelFields()) { _, new in new }
            fields.merge(Self.outputFields()) { _, new in new }
            IssaLog.info("audio playing", fields)
        }
        isPlaying = true
        Self.lastStarted = self
        scheduleStartReport(reason)
        // What was said about the last start stays until this one is heard
        // to play (`confirmPlaying`): cleared here, a press on a dead device
        // took the message down and put it back a few seconds later.
        startWatchdog()
        // Intent only, while a load is still placing its item: see
        // `placementPending`.
        let baseline = startCheckBaseline()
        if !placementPending { startEngine() }
        // The rate hook fires only from `rate`'s didSet, and this does not touch
        // it — so without this the lock screen kept the old rate for up to five
        // seconds and extrapolated a clock the audio was not following.
        notifyRateObservers(rate)
        // Unless a rate observer has just stopped it again.
        if isPlaying { armStartCheck(from: baseline) }
    }

    /// How many times the player has been paused.
    ///
    /// Read before and after a suspension by a start that means to play when
    /// it gets there: a pause that landed in between is the listener's last
    /// word, and `isPlaying` cannot say so, because a load leaves it as it
    /// was and a start from a paused player must still play.
    public private(set) var pauseCount = 0

    /// What a start takes before it awaits its file: the listener's pauses and
    /// the interruptions so far, so `playAfterStart` can tell what happened in
    /// between.
    public struct StartToken: Sendable {
        fileprivate let pauses: Int
        fileprivate let interruptions: Int
    }

    /// Takes the token a start holds across its await.
    public func beginStart() -> StartToken {
        StartToken(pauses: pauseCount, interruptions: interruptionsBegun)
    }

    /// The tail of a start: plays unless something that happened during its
    /// await says not to. The one place the rule lives, for every start.
    ///
    /// - The listener paused since the token: not played, their last word.
    /// - An interruption began and is still going: not played, and latched, so
    ///   its end resumes the book.
    /// - One began and ended: played if it ended asking for a resume.
    /// - Otherwise played.
    ///
    /// - Returns: whether it played.
    @discardableResult
    public func playAfterStart(_ token: StartToken, because reason: StartReason = .reader) -> Bool {
        guard pauseCount == token.pauses else { return false }
        if interruptionsBegun != token.interruptions {
            if isInterrupted {
                wasPlayingBeforeInterruption = true
                latchedAt = interruptionClock()
                return false
            }
            guard lastInterruptionEndedWithResume else { return false }
        }
        play(because: reason)
        return isPlaying
    }

    /// Stops, and forgets that we were playing before an interruption.
    ///
    /// The latch is set on `.began` and read on `.ended`, and nothing cleared
    /// it in between — so a listener who took a call and then deliberately
    /// paused on the lock screen had the book start again by itself when the
    /// call ended, against an explicit instruction.
    public func pause(reason: StopReason = .requested) {
        pauseCount &+= 1
        stopPlaying(reason: reason)
    }

    /// Why the audio stopped. Logged once per stop, at the one place every
    /// stop goes through, because "the audio suddenly stopped" (17 Nov 2026)
    /// came back as a log with no line at all for the stop: an interruption, a
    /// route loss, the system and the listener all stopped the same way and
    /// said nothing.
    public enum StopReason: String, Sendable {
        /// The reader, the app, or a command the app was given.
        case requested
        /// Another app or a call took the audio session.
        case interruption
        /// The system suspended the app with the session active.
        case systemSuspension
        /// Headphones or a car went away.
        case routeLoss
        /// The item failed to load or stopped part-way.
        case itemFailed
        /// The book ended, or the sleep timer, or anything else that hands the
        /// audio route back.
        case sessionEnded
        /// The narration's place was cleared.
        case unloaded
        /// The watchdog found the audio not moving and could not get it going
        /// again.
        case watchdog
        /// The engine made no sound after a start, and a fresh one did not
        /// either.
        case engineFailed
        /// Something outside the app paused the engine — AirPods taken out, an
        /// AirPlay receiver, headphones on the Mac — and the flag followed.
        case systemPause
        /// A play the system refused, over a book that was already playing.
        case refused
        /// Ask by voice paused playback while capturing the reader's question.
        case voiceInput

        /// What the reader is told about a stop of this kind, which they did
        /// not ask for and would otherwise only hear as silence. Nil for the
        /// stops that explain themselves.
        var failure: StartFailure? {
            switch self {
            case .itemFailed: .wouldNotOpen
            case .watchdog, .engineFailed: .audioStopped
            case .requested, .interruption, .systemSuspension, .routeLoss, .sessionEnded, .unloaded,
                 .systemPause, .refused, .voiceInput: nil
            }
        }
    }

    /// Why the book that was playing last stopped, until it plays again or is
    /// unloaded. A stop that found nothing playing does not replace it, so a
    /// reader can still be told apart from, say, a call that came in while Ask
    /// by voice already had the narration paused.
    public private(set) var lastStopReason: StopReason?

    /// Stops, without counting as the listener's pause: what `pause()` does,
    /// and what an interruption's pause is.
    private func stopPlaying(reason: StopReason) {
        let wasPlaying = isPlaying
        if isPlaying {
            lastStopReason = reason
            IssaLog.info("audio stopped", [
                "reason": reason.rawValue,
                "file": currentAudioHref ?? "",
                "at": String(format: "%.1f", currentTime),
            ])
        }
        stopWatchdog()
        stopStartCheck()
        startReport?.cancel()
        startReport = nil
        wasPlayingBeforeInterruption = false
        latchedAt = nil
        // A stop is the end of whatever an interruption was holding the book
        // for; `interruptionBegan` sets the state again after its own stop.
        interruptedAt = nil
        isPlaying = false
        player.rate = 0
        notifyRateObservers(0)
        // Said, when it stopped a book that was playing. These stops used to
        // be silent: the button went back to Play and nothing said why. Not
        // during a rebuild, whose own outcome is what the reader is told.
        if wasPlaying, !rebuilding, let failure = reason.failure { fail(failure) }
    }

    // MARK: - A start that made no sound

    /// Why the last start made no sound, until a play goes through.
    public enum StartFailure: String, Sendable {
        /// The file would not open: play was refused over an item that
        /// failed, or the item stopped for good while playing.
        case wouldNotOpen
        /// The system would not hand over the audio: a call, or another app
        /// holding it.
        case audioBusy
        /// The audio stopped responding, and neither the watchdog nor a fresh
        /// engine got it going again.
        case audioStopped
    }

    /// Why the last start failed, for a surface to say under its play button.
    /// Cleared by a play that goes through.
    public private(set) var startFailure: StartFailure?

    /// Told each time a start fails — including the ones found after the
    /// press that asked for it has returned, which no caller is waiting on —
    /// and with nil whenever a play goes through, so a surface still saying
    /// an earlier failure can take it down.
    public var onStartFailure: ((StartFailure?) -> Void)?

    /// What a press that has left nothing playing should say: the failure the
    /// player recorded last, or else that the file would not open, which is
    /// what a start that never reached `play()` is.
    public var failureToReport: StartFailure { startFailure ?? .wouldNotOpen }

    private func fail(_ failure: StartFailure) {
        IssaLog.warning("audio start failed", [
            "why": failure.rawValue, "file": Self.fileTag(currentAudioHref ?? source?.href),
        ])
        startFailure = failure
        startFailureSerial &+= 1
        onStartFailure?(failure)
    }

    /// Counts every failure recorded, so a press can tell one it caused
    /// itself from one left over from an earlier press.
    public private(set) var startFailureSerial = 0

    /// The engine is heard to play: whatever was said about an earlier start
    /// is over, and a later fault gets a rebuild of its own.
    private func confirmPlaying() {
        rebuildSpent = false
        guard startFailure != nil else { return }
        startFailure = nil
        onStartFailure?(nil)
    }

    /// An audio file named in the log without its name: a publisher's file
    /// names can carry the book's title. The same file gets the same tag.
    public static func fileTag(_ href: String?) -> String {
        guard let href, !href.isEmpty else { return "" }
        let name = href.split(separator: "/").last.map(String.init) ?? href
        var hash: UInt32 = 2_166_136_261
        for byte in name.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return String(format: "%08x", hash)
    }

    /// The end of an item, but only of the one the player still holds: a
    /// notification already queued for a replaced item is about audio nobody
    /// is listening to. Internal so a test can deliver one late.
    func itemReachedEnd(generation: Int) {
        guard generation == itemGeneration else { return }
        onFinishedFile?()
    }

    /// An item that stopped for good: paused, its seeks released, and logged.
    ///
    /// Only for the item the player still holds — a failure reported for one a
    /// later load replaced is about audio nobody is listening to.
    func itemDidFail(generation: Int, reason: String) {
        // Once per item: the duration load throwing and the status turning
        // `.failed` are usually the same failure, reported twice.
        guard generation == itemGeneration, failedItem != generation else { return }
        failedItem = generation
        placementPending = false
        player.currentItem?.cancelPendingSeeks()
        // Said when it stops a book that was playing (`stopPlaying`); only
        // recorded otherwise, so a surface can still show why nothing plays
        // and a press that reopens this file and fails says the right thing.
        if isPlaying {
            // Not as the listener's pause during a rebuild: the rebuild reads
            // the pause count to tell their pause from its own failure.
            if rebuilding { stopPlaying(reason: .itemFailed) } else { pause(reason: .itemFailed) }
        } else {
            startFailure = .wouldNotOpen
        }
        IssaLog.warning("audio would not play", [
            "href": currentAudioHref ?? "", "error": reason,
        ])
        // The dead file is no longer the one loaded. Left named, every
        // coordinator's "is this file already in the player?" test said yes:
        // a tap on another sentence in the same file took the seek-only branch
        // over a dead item and played, `currentAnchor` named a file that never
        // opened, and the car's "nothing loaded" check passed. Cleared, the
        // next move into this file opens it again.
        currentAudioHref = nil
    }

    /// The item `itemDidFail` last stood down, so it does so once.
    private var failedItem: Int?

    /// Whether the item the player holds is one that would not play: the
    /// newest load failed, or its item stopped for good. `play()` refuses
    /// while it is true, and the next `load` clears it. Observable, so a
    /// surface can say why nothing is playing.
    public var itemHasFailed: Bool { failedItem != nil && failedItem == itemGeneration }
    /// The current item's generation, for tests that report a failure on it.
    var itemGenerationForTests: Int { itemGeneration }

    // MARK: - When "playing" is not playing

    /// What a stall looked like when the watchdog found it.
    public enum StallKind: String, Sendable {
        /// Meant to be playing, the clock has not moved.
        case frozen
        /// A load or a seek has not finished placing the playhead.
        case stuckPlacement
        /// Stopped at the end of the file with no end notification: the
        /// coordinator's file change never ran.
        case missedEnd
    }

    /// How often the watchdog looks. Variables so tests can run in a second.
    var watchdogInterval: Duration = .seconds(2)
    /// How long the clock may stand still while meant to be playing.
    var stallThreshold: Duration = .seconds(8)
    /// How long a load or a seek may take to place the playhead.
    var placementThreshold: Duration = .seconds(10)
    /// A second stall this soon after a recovery is not recovered from again:
    /// the audio is stopped, said so, and the place saved.
    var recoveryWindow: Duration = .seconds(30)
    /// The engine's clock, for a test to hold still.
    var engineClock: (() -> TimeInterval)?

    /// How many stalls the watchdog has tried to recover from.
    public private(set) var stallRecoveries = 0

    private var watchdog: Task<Void, Never>?
    private var progress: (time: TimeInterval, at: ContinuousClock.Instant)?
    private var placementBeganAt: ContinuousClock.Instant?
    private var seekBeganAt: ContinuousClock.Instant?
    /// Where the load or seek still placing the playhead was taking it. A
    /// stuck placement is placed again *there*: `currentTime` is the wrong
    /// answer, because `load` zeroes it before it awaits — re-placing at it
    /// sent a book opened an hour into a file back to that file's first
    /// second — and during a hung seek it is the place the listener just
    /// skipped away from.
    private var placementTarget: TimeInterval?
    private var lastRecoveryAt: ContinuousClock.Instant?
    /// Whether the current item is a file on this device. A streamed one
    /// (an audiobook track over HTTP) buffers as a matter of course, and the
    /// player does not wait to minimise stalls, so a frozen clock there is
    /// logged and left alone rather than re-placed over and over.
    var currentItemIsFile = false

    /// Why this exists: on 17 Nov 2026 a read-along stopped mid-file and the
    /// app went on believing it was playing for two hours — a later tap on
    /// the play button logged "narration paused" over a place that had not
    /// moved, and nothing in between said a word. Every stop the player makes
    /// itself sets `isPlaying` false, so the audio stopped underneath it.
    ///
    /// Its own timer, because the periodic time observer does not fire while
    /// the timebase is frozen — the very state it has to notice.
    private func startWatchdog() {
        guard watchdog == nil else { return }
        progress = nil
        watchdog = Task { @MainActor [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                guard let interval = self?.watchdogInterval else { return }
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                let now = ContinuousClock.now
                self?.noteWatchdogTick(after: now - last, expecting: interval)
                last = now
                self?.checkForStall()
                self?.checkTap()
            }
        }
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
        progress = nil
        tapWatch = nil
    }

    /// Says when a tick of the watchdog came much later than it was due.
    ///
    /// The timer runs in this process, so a tick that is seconds late is a
    /// process that was not running: suspended by the system, which a book
    /// meant to be playing in the background never should be, or held up on
    /// the main thread. Either is something the log has to be able to say
    /// about a silence. Internal so a test can deliver one.
    func noteWatchdogTick(after gap: Duration, expecting interval: Duration) {
        guard gap > interval * 2 + .seconds(1) else { return }
        IssaLog.warning("audio watchdog woke late", [
            "gap": String(format: "%.1f", Self.seconds(gap)),
            "due": String(format: "%.1f", Self.seconds(interval)),
            "tag": Self.fileTag(currentAudioHref ?? source?.href),
            "at": String(format: "%.1f", currentTime),
        ])
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// One look. Not while paused, interrupted or empty — none of those is
    /// meant to be moving.
    func checkForStall(now: ContinuousClock.Instant = .now) {
        guard isPlaying, !isInterrupted, player.currentItem != nil else {
            progress = nil
            return
        }
        if let began = placementBeganAt ?? seekBeganAt {
            // Placing is not playing, and a long `startAt` seek into a big
            // file takes a moment; only one that never finishes is a stall.
            progress = nil
            if now - began >= placementThreshold {
                stalled(.stuckPlacement, at: placementTarget ?? currentTime)
            }
            return
        }
        let time = engineClock?() ?? player.currentTime().seconds
        guard time.isFinite else { return }
        guard let last = progress, abs(time - last.time) < 0.2 else {
            progress = (time, now)
            return
        }
        guard now - last.at >= stallThreshold else { return }
        let atEnd = duration > 0 && time >= duration - 0.75
        stalled(atEnd ? .missedEnd : .frozen, at: time)
    }

    private func stalled(_ kind: StallKind, at time: TimeInterval) {
        progress = nil
        logState("audio not moving", ["kind": kind.rawValue])
        guard currentItemIsFile else { return }
        let now = ContinuousClock.now
        if let last = lastRecoveryAt, now - last < recoveryWindow {
            IssaLog.warning("audio could not be restarted", [
                "kind": kind.rawValue, "file": currentAudioHref ?? "",
            ])
            pause(reason: .watchdog)
            return
        }
        lastRecoveryAt = now
        stallRecoveries += 1
        switch kind {
        case .missedEnd:
            // The end the item never announced: what the end observer would
            // have done.
            onFinishedFile?()
        case .frozen, .stuckPlacement:
            // A seek that never calls back is completed (as not finished) by
            // cancelling it, which lets whatever awaited it go on; then the
            // playhead is placed again where the clock stopped, and placing
            // restores the rate.
            player.currentItem?.cancelPendingSeeks()
            Task { [weak self] in await self?.seek(to: time) }
        }
    }

    /// The audio system restarted under the app, and every engine it had is
    /// dead: the old player takes a rate and makes no sound. Re-placing it,
    /// which this used to do, re-seeked that same dead player — and for a
    /// streamed track did nothing at all — so the book claimed to play over
    /// silence. Internal so a test can deliver the notice the system would.
    func mediaServicesWereReset() {
        logState("audio services were reset")
        holdsSession = false
        #if os(watchOS)
        // The session went with the services. The rebuild's own play is
        // refused for want of it, and says so; the next press activates.
        Self.longFormSession.ended()
        #endif
        Self.configureAudioSession()
        startRebuild(because: .servicesReset)
    }

    // MARK: - Rebuilding the engine

    /// What made the engine be rebuilt, for the log.
    enum RebuildCause: String, Sendable {
        /// The system said its media services were reset.
        case servicesReset
        /// The item reported the reset (-11819) before the notice did.
        case itemReset
        /// The player itself went `.failed`.
        case engineFailed
        /// A start was found making no sound.
        case deadStart
    }

    /// Whether a rebuild is under way. Ticks are swallowed and a second
    /// request is ignored while it is.
    private(set) var rebuilding = false
    /// Whether the start now running has had its one rebuild. Cleared by
    /// every start but the rebuild's own; see `play(because:)`.
    private var rebuildSpent = false
    /// How many rebuilds have begun, for tests and the log.
    private(set) var rebuilds = 0
    /// The rebuild under way, for a test to await.
    private(set) var rebuildTask: Task<Void, Never>?

    /// Which engine is in use, for tests: a rebuild changes it.
    var engineIdentity: ObjectIdentifier { ObjectIdentifier(player) }

    /// The error AVFoundation reports, on every item and engine it had, when
    /// the media services were reset: `AVError.mediaServicesWereReset`, by
    /// number, because the Mac's SDK does not name it.
    nonisolated static func isMediaServicesReset(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == AVFoundationErrorDomain && error.code == -11819
    }

    /// An item's report that it stopped for good. One cause is not the
    /// item's: -11819 says the media services were reset, and the engine went
    /// with them. That is rebuilt, and handled before `itemDidFail`, whose
    /// pause would lose that the book was playing. Not while a load is placing
    /// its item (that load's caller is told it failed) or during a rebuild
    /// (whose own load failing is its answer).
    func itemDidStop(generation: Int, reason: String, servicesReset: Bool) {
        if servicesReset, generation == itemGeneration, !rebuilding, !placementPending {
            logState("audio item reset with the media services", ["error": reason])
            engineDied(because: .itemReset)
            return
        }
        itemDidFail(generation: generation, reason: reason)
    }

    /// The player's own status, which goes `.failed` when the engine is gone
    /// for good. Nothing watched it, so a failed engine read as a playing one.
    private func observeEngineStatus() {
        let engine = engineGeneration
        observers.engineStatus = player.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let reason = observed.error.map { String(describing: $0) } ?? "unknown"
            Task { @MainActor [weak self] in self?.engineFailed(engine: engine, reason: reason) }
        }
    }

    /// The engine `engine` went `.failed`. Internal for the tests.
    func engineFailed(engine: Int, reason: String) {
        guard engine == engineGeneration else { return }
        logState("audio engine failed", ["error": reason])
        engineDied(because: .engineFailed)
    }

    /// The engine is not making sound and cannot: rebuilt once per start, and
    /// after that the book is stopped and the reader told.
    private func engineDied(because cause: RebuildCause) {
        guard rebuildSpent else {
            startRebuild(because: cause)
            return
        }
        // A paused book has nothing to stop or report; the next press gets a
        // rebuild of its own.
        guard isPlaying, !rebuilding else {
            IssaLog.info("audio engine dead after its rebuild", ["cause": cause.rawValue])
            return
        }
        giveUp(cause)
    }

    /// Bumped by every rebuild, so one that a newer rebuild replaced neither
    /// clears the newer one's flag nor acts on its own late answer.
    private var rebuildID = 0
    /// A reset notice that came while a rebuild was running.
    private var rebuildAgain = false

    /// Throws the engine away and opens the book again on a new one, where it
    /// was, playing if it was — unless a rebuild is already running, in which
    /// case the request is not a second one now. A reset notice is remembered
    /// instead: after a call the item's -11819 often comes first, and the
    /// engine that rebuild makes may be made while the services are still
    /// restarting, so the notice gets one more rebuild when the running one
    /// finishes. Another report of the same fault (the item's, a dead start)
    /// is dropped.
    ///
    /// The old engine goes here, in the same turn as the request, so nothing
    /// it or its item reports afterwards can land on the book between the
    /// request and the reopening. Everything the reader set comes back
    /// through `load`, which restores the place, the gain tap and the volume
    /// on whatever engine it finds, and the rate when the book plays. The play
    /// goes through `playAfterStart`, so a pause, a lost route or an
    /// interruption that lands while the file reopens is the last word; a
    /// paused book keeps any interruption's latch, so the end of a call still
    /// resumes it on the new engine.
    ///
    /// The book stays "playing" across it: the old engine is stopped as it is
    /// dropped (`makeEngine`), and a flag that went false and back made Now
    /// Playing flicker and took down a notice the reader still needed.
    private func startRebuild(because cause: RebuildCause) {
        guard !rebuilding else {
            if cause == .servicesReset { rebuildAgain = true }
            IssaLog.info("audio engine rebuild already running", [
                "cause": cause.rawValue, "again": String(rebuildAgain),
            ])
            return
        }
        rebuilding = true
        rebuildID &+= 1
        let id = rebuildID
        // The system's own reset is the fault fixed at its cause, not a
        // symptom retried, so it does not spend the start's one retry.
        if cause != .servicesReset { rebuildSpent = true }
        rebuilds += 1
        let wasPlaying = isPlaying
        // Where the book is: the place a load or seek is still taking it to,
        // or the clock. Not the dead engine's own time, which may be anything.
        let place = placing ? (placementTarget ?? currentTime) : currentTime
        let token = beginStart()
        let reopening = source
        IssaLog.warning("audio engine rebuilding", [
            "cause": cause.rawValue, "file": Self.fileTag(reopening?.href),
            "at": String(format: "%.1f", place), "intent": wasPlaying ? "playing" : "paused",
        ])
        stopStartCheck()
        makeEngine()
        // The old item, its seeks and any load still opening it are gone with
        // the engine: anything they report from here on is out of date, and
        // a load that was opening comes back superseded, as `unload` leaves it.
        itemGeneration &+= 1
        playheadGeneration &+= 1
        placementPending = false
        let generation = itemGeneration
        Self.configureAudioSession()
        if wasPlaying { holdsSession = activateSession() }
        rebuildTask = Task { [weak self] in
            await self?.reopen(
                reopening, at: place, wasPlaying: wasPlaying, token: token, cause: cause,
                id: id, generation: generation)
        }
    }

    /// The rest of a rebuild: the book opened again on the new engine.
    private func reopen(
        _ reopening: (url: URL, href: String, cookies: [HTTPCookie])?, at place: TimeInterval,
        wasPlaying: Bool, token: StartToken, cause: RebuildCause, id: Int, generation: Int,
    ) async {
        // A load or an unload made between the request and this task owns the
        // item now. Reopening over it put an unloaded book back.
        guard generation == itemGeneration, let reopening else {
            if id == rebuildID { rebuilding = false }
            IssaLog.info("audio engine rebuilt", [
                "cause": cause.rawValue, "outcome": reopening == nil ? "empty" : "replaced",
            ])
            followUpIfAsked(id)
            return
        }
        nextLoadHoldsClock = true
        let outcome = await load(
            url: reopening.url, href: reopening.href, startAt: place, cookies: reopening.cookies)
        // A newer rebuild owns the flag and everything after it.
        guard id == rebuildID else { return }
        rebuilding = false
        IssaLog.info("audio engine rebuilt", [
            "cause": cause.rawValue, "outcome": String(describing: outcome),
            "file": Self.fileTag(reopening.href),
        ])
        switch outcome {
        case .loaded, .overtaken, .superseded:
            // Superseded too: a newer load — the next file, a sentence
            // tapped — owns the item, but the book was playing, and the token
            // still refuses if anyone paused or took the session meanwhile.
            if wasPlaying { playAfterStart(token, because: .rebuild) }
        case .failed:
            // Said, unless the listener paused while it reopened: their pause
            // is the last word, and "audio stopped" over it is not true.
            if wasPlaying || isPlaying, pauseCount == token.pauses { giveUp(cause) }
        }
        followUpIfAsked(id)
    }

    /// The one more rebuild a reset notice asked for while rebuild `id` ran,
    /// on services that have now restarted. It gives the start back the retry
    /// that the first rebuild, made too early, used up.
    private func followUpIfAsked(_ id: Int) {
        guard id == rebuildID, rebuildAgain, !rebuilding else { return }
        rebuildAgain = false
        rebuildSpent = false
        startRebuild(because: .servicesReset)
    }

    /// The book stopped, with the reason, and the reader told: a fresh engine
    /// did not bring the sound back, so pressing Play is the honest next step.
    private func giveUp(_ cause: RebuildCause) {
        IssaLog.warning("audio engine given up", [
            "cause": cause.rawValue, "file": Self.fileTag(currentAudioHref ?? source?.href),
        ])
        if isPlaying { pause(reason: .engineFailed) } else { fail(.audioStopped) }
    }

    // MARK: - The start check

    /// The delays every new player's start check gets: a second, then two
    /// more. A test suite moves them out of reach so the check runs only where
    /// a test drives it by hand. Written only by tests, before their players
    /// exist; never by the app.
    nonisolated(unsafe) static var defaultStartCheckDelay: Duration = .seconds(1)
    nonisolated(unsafe) static var defaultStartCheckPatience: Duration = .seconds(2)
    /// How long after a start the engine is first asked whether it is really
    /// playing. A variable, as the watchdog's intervals are, so a test can
    /// drive the check by hand through `checkStart(now:)`.
    var startCheckDelay: Duration = AudioPlayer.defaultStartCheckDelay
    /// How long after a first look that found the clock still the second look
    /// comes. Only two still looks in a row are a dead start — about three
    /// seconds — because a route coming back from a call (a car, AirPods,
    /// AirPlay) can take a second or two to start moving the clock, and a
    /// stop on a healthy device is worse than a few seconds more of silence.
    var startCheckPatience: Duration = AudioPlayer.defaultStartCheckPatience
    /// The engine's transport state, for a test to stand in for.
    var engineTimeControl: (() -> AVPlayer.TimeControlStatus)?
    /// The rate the engine holds, for a test to stand in for.
    var engineRateReading: (() -> Float)?
    /// Whether a streamed item has data in hand and expects to keep up, for a
    /// test to stand in for.
    var streamBufferedReading: (() -> Bool)?
    /// Marks the engine now in use as failed, for tests: what `player.status`
    /// says when the engine is gone. A rebuilt engine is not marked.
    func markEngineFailedForTests() { engineMarkedFailed = engineGeneration }
    private var engineMarkedFailed: Int?

    /// What a start's check measures from: the engine's time at the last look,
    /// the playhead it was taken under, when, and how many looks in a row
    /// have found the clock still.
    private struct StartCheck {
        var time: TimeInterval
        let playhead: Int
        var at: ContinuousClock.Instant
        var stillLooks = 0
    }
    @ObservationIgnored private var startCheck: StartCheck?
    @ObservationIgnored private var startCheckTask: Task<Void, Never>?

    private var engineNow: TimeInterval { engineClock?() ?? player.currentTime().seconds }
    private var placing: Bool { placementPending || seekBeganAt != nil }

    /// Arms the look a start gets, about a second after it. Why: on 21 Nov
    /// 2026 a press after a phone call drew Pause over silence, and the
    /// watchdog — which waits sixteen seconds and leaves streams alone — never
    /// said a word. A start that makes no sound is found here instead.
    ///
    /// Armed by `play()` and wherever a placement or a seek lands with the
    /// book meant to be playing, so a play made while the file was opening,
    /// or a seek in the first second, is looked at from where it landed. Not
    /// while the playhead is still being placed: the engine is held until it
    /// lands, and one that never lands is the watchdog's.
    private func armStartCheck(from baseline: TimeInterval?) {
        guard !placing, let baseline else { return }
        startCheck = StartCheck(time: baseline, playhead: playheadGeneration, at: .now)
        scheduleStartCheck(after: startCheckDelay)
    }

    /// Where a start's check measures from: the engine's clock, read *before*
    /// the start puts its rate in. Read after it, AVFoundation answers only
    /// once the engine has taken the rate, and the main thread waits for
    /// that: measured on a Mac, a resume a second after its pause took 20 ms
    /// rather than 5. The engine has not moved in between, so it is the same
    /// baseline. Nil while the playhead is still being placed, when no check
    /// is armed.
    private func startCheckBaseline() -> TimeInterval? {
        placing ? nil : engineNow
    }

    private func scheduleStartCheck(after delay: Duration) {
        startCheckTask?.cancel()
        startCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.checkStart()
        }
    }

    /// Disarms it: a pause, a stop, a new load or an unload makes whatever
    /// the earlier start would have found out of date.
    private func stopStartCheck() {
        startCheckTask?.cancel()
        startCheckTask = nil
        startCheck = nil
    }

    /// What one look found.
    enum StartVerdict: Equatable {
        /// Heard to play: the clock moved.
        case playing
        /// Gone for good — the player failed. Acted on at once.
        case failed
        /// Meant to play, and the clock has not moved; dead only if the next
        /// look finds the same.
        case still(String)
        /// Paused by something outside the app with no rate asked of it: the
        /// flag is what is wrong, not the engine.
        case pausedBySystem
        /// Something else owns this, or there is nothing to judge.
        case notMine
    }

    /// One look. Dead is a failed player at once, or two still looks in a row.
    /// Everything something else owns is left to it: a pause, an interruption
    /// (its end resumes), a placement in flight and a seek since the last look
    /// (re-armed where it lands), an item that failed (`itemDidFail` and
    /// `itemDidStop`), a rebuild already running, and an item that has played
    /// to its end while the coordinator opens the next file — it keeps
    /// `isPlaying` across that boundary, and a check there would rebuild at
    /// every file end.
    func checkStart(now: ContinuousClock.Instant = .now) {
        guard var check = startCheck, now - check.at >= .milliseconds(500) else { return }
        stopStartCheck()
        guard isPlaying, !isInterrupted, !rebuilding, !placing, !itemHasFailed,
              check.playhead == playheadGeneration, let item = player.currentItem,
              item.status != .failed
        else { return }
        switch judgeStart(since: check.time) {
        case .playing:
            confirmPlaying()
        case .notMine:
            break
        case .pausedBySystem:
            logState("audio paused by the system while meant to play")
            stopPlaying(reason: .systemPause)
        case .failed:
            logState("audio start made no sound", ["fault": "engineFailed"])
            engineDied(because: .deadStart)
        case .still(let why):
            check.stillLooks += 1
            guard check.stillLooks >= 2 else {
                // One more look, from here: any movement in between is life.
                check.time = engineNow
                check.at = now
                startCheck = check
                scheduleStartCheck(after: startCheckPatience)
                return
            }
            logState("audio start made no sound", ["fault": why])
            engineDied(because: .deadStart)
        }
    }

    /// What one look finds, by the conditions in order.
    private func judgeStart(since baseline: TimeInterval) -> StartVerdict {
        if player.status == .failed || engineMarkedFailed == engineGeneration { return .failed }
        let time = engineNow
        // At the end of a file the item pauses itself until the coordinator
        // loads the next.
        if duration > 0, time.isFinite, time >= duration - 0.75 { return .notMine }
        let moved = time.isFinite && abs(time - baseline) >= 0.1
        switch engineTimeControl?() ?? player.timeControlStatus {
        case .waitingToPlayAtSpecifiedRate:
            // Buffering — what a stream that has run dry reports — and never
            // dead: the watchdog's to judge.
            return .notMine
        case .paused:
            // A rate of zero was not asked by this class while it means to
            // play: something outside it paused the engine. A nonzero rate the
            // engine took and did nothing with is a still clock.
            return (engineRateReading?() ?? player.rate) == 0 ? .pausedBySystem : .still("paused")
        case .playing:
            if moved { return .playing }
            // A stream is judged by its clock only while it has data in hand
            // and expects to keep up; otherwise it is filling its buffer.
            if !currentItemIsFile, !streamIsBuffered { return .notMine }
            return .still("clockStill")
        @unknown default:
            return .notMine
        }
    }

    /// Whether the streamed item has data in hand and expects to keep up.
    private var streamIsBuffered: Bool {
        if let streamBufferedReading { return streamBufferedReading() }
        guard let item = player.currentItem else { return false }
        return !item.isPlaybackBufferEmpty && item.isPlaybackLikelyToKeepUp
    }

    /// The engine's own account of itself, logged when it disagrees with the
    /// intent: waiting while meant to be playing (with why), or paused by
    /// something other than this class.
    private func observeTimeControl() {
        observers.timeControl = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.timeControlChanged() }
        }
    }

    private func timeControlChanged() {
        guard isPlaying, !placementPending, seekBeganAt == nil else { return }
        switch player.timeControlStatus {
        case .waitingToPlayAtSpecifiedRate:
            logState("audio waiting")
        case .paused:
            // At the end of a file the item pauses itself (`actionAtItemEnd`)
            // until the next one is loaded; that is not news.
            let time = player.currentTime().seconds
            guard !(duration > 0 && time.isFinite && time >= duration - 0.75) else { return }
            logState("audio paused by the system")
        case .playing:
            break
        @unknown default:
            break
        }
    }

    /// One line with everything that says why audio is or is not moving.
    private func logState(_ message: String, _ extra: [String: String] = [:]) {
        let item = player.currentItem
        var fields: [String: String] = [
            "file": currentAudioHref ?? "",
            "at": String(format: "%.1f", player.currentTime().seconds),
            "intent": isPlaying ? "playing" : "paused",
            "status": Self.describe(player.timeControlStatus),
            "waiting": player.reasonForWaitingToPlay?.rawValue ?? "",
            "item": item.map { Self.describe($0.status) } ?? "none",
            "bufferEmpty": item.map { String($0.isPlaybackBufferEmpty) } ?? "",
            "rate": String(player.rate),
            "placing": String(placementPending || seekBeganAt != nil),
        ]
        fields.merge(extra) { _, new in new }
        IssaLog.info(message, fields)
    }

    private static func describe(_ status: AVPlayer.TimeControlStatus) -> String {
        switch status {
        case .paused: "paused"
        case .waitingToPlayAtSpecifiedRate: "waiting"
        case .playing: "playing"
        @unknown default: "unknown"
        }
    }

    private static func describe(_ status: AVPlayerItem.Status) -> String {
        switch status {
        case .unknown: "unknown"
        case .readyToPlay: "ready"
        case .failed: "failed"
        @unknown default: "other"
        }
    }

    // MARK: - What the log is told

    /// The player that started most recently, so a line about the device as a
    /// whole — its route changing, the app going to the background — can say
    /// what the book was doing at the time. See `PlaybackEnvironmentLog`.
    static weak var lastStarted: AudioPlayer?

    /// What a line about the device says of this player: whether it means to
    /// be playing, which file, and where.
    var environmentFields: [String: String] {
        [
            "intent": isPlaying ? "playing" : "paused",
            "tag": Self.fileTag(currentAudioHref ?? source?.href),
            "at": String(format: "%.1f", currentTime),
        ]
    }

    /// The level the book is being played at, and through what: the player's
    /// own volume, the book's gain, whether a tap is on the item, and — when
    /// one is — what the taps have counted since the line before.
    private func levelFields() -> [String: String] {
        var fields: [String: String] = [
            "volume": String(format: "%.2f", player.volume),
            "muted": String(player.isMuted),
            "gain": String(format: "%.2f", gain),
            "tap": String(tapAttached),
        ]
        if boostStoodDown { fields["boost"] = "stoodDown" }
        if tapAttached {
            let readings = gainTap.readings(takingPeak: true)
            fields["tapFrames"] = String(readings.frames)
            fields["tapErrors"] = String(readings.errors)
            fields["tapPeak"] = String(format: "%.3f", readings.peak)
        }
        return fields
    }

    /// Where the sound is going and what could be covering it, as the system
    /// says: the outputs by kind, the device's own volume, and whether another
    /// app is playing. Empty on the Mac, which has no audio session to ask.
    static func outputFields() -> [String: String] {
        #if os(iOS) || os(tvOS) || os(watchOS)
        let session = AVAudioSession.sharedInstance()
        return [
            "route": describe(session.currentRoute),
            "deviceVolume": String(format: "%.2f", session.outputVolume),
            "otherAudio": String(session.isOtherAudioPlaying),
        ]
        #else
        return [:]
        #endif
    }

    #if os(iOS) || os(tvOS) || os(watchOS)
    /// A route's outputs by kind — "Speaker", "BluetoothA2DPOutput" — and
    /// never by name: a pair of headphones is named after its owner.
    nonisolated static func describe(_ route: AVAudioSessionRouteDescription) -> String {
        describe(outputs: route.outputs.map(\.portType.rawValue))
    }
    #endif

    /// The kinds of output a route has, as one word for the log.
    nonisolated static func describe(outputs: [String]) -> String {
        outputs.isEmpty ? "none" : outputs.joined(separator: "+")
    }

    /// How long after a start the engine is asked what it is doing. A
    /// variable so a test need not wait for it.
    var startReportDelay: Duration = .seconds(2)
    @ObservationIgnored private var startReport: Task<Void, Never>?

    /// One line, two seconds after every start, of what the engine is doing
    /// by then: its item's status, whether it is waiting and for what, the
    /// level, the tap's counts and the route.
    ///
    /// The start check and the watchdog speak only when the clock is not
    /// moving. A book that is silent with its clock running (17 Dec 2026)
    /// passes both, and this is the line that would have shown what was
    /// different about it. Not written for a start that has been paused, or
    /// has moved to another file, by then.
    private func scheduleStartReport(_ reason: StartReason) {
        startReport?.cancel()
        let item = itemGeneration
        startReport = Task { @MainActor [weak self] in
            guard let delay = self?.startReportDelay else { return }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isPlaying, item == self.itemGeneration else { return }
            self.reportStart(reason)
        }
    }

    /// The line itself. Internal so a test can ask for it without waiting.
    func reportStart(_ reason: StartReason) {
        var fields: [String: String] = [
            "why": reason.rawValue,
            // By tag, as every line written since `fileTag` is: the name
            // `logState` writes can carry the book's title.
            "file": Self.fileTag(currentAudioHref),
            "duration": String(format: "%.1f", duration),
        ]
        fields.merge(levelFields()) { _, new in new }
        fields.merge(Self.outputFields()) { _, new in new }
        logState("audio after its start", fields)
    }

    // MARK: - A tap that is not given the audio

    /// What the taps had counted at the last look, the playhead it was taken
    /// under, and where the engine's clock was.
    private var tapWatch: (readings: TapReadings, playhead: Int, time: TimeInterval)?
    /// How many looks in a row have found new errors. One look can catch a
    /// single block refused while the output changes hands — earphones
    /// connecting — with the audio flowing again a moment later; a tap that is
    /// being starved shows errors at the next look as well.
    private var tapFaultStreak = 0
    static let tapFaultLooks = 2

    /// One look at the tap, on the watchdog's tick.
    ///
    /// A tap that asks for the book's audio and is given an error passes on
    /// silence, and nothing else notices: the item is ready, the clock runs,
    /// the start check and the watchdog are satisfied. If the count of those
    /// errors has risen at two looks in a row while the clock moved, the tap is
    /// taken off the item, live, and the book plays on without it.
    ///
    /// Only errors. Frames that stop arriving are not a fault by themselves —
    /// on some routes the system does not run a tap at all — and a look taken
    /// across a seek or a load starts the count again, since an error there
    /// may be the old audio being let go.
    func checkTap() {
        guard tapAttached, isPlaying, !placing else {
            tapWatch = nil
            tapFaultStreak = 0
            return
        }
        let readings = gainTap.readings()
        let time = engineNow
        defer { tapWatch = (readings, playheadGeneration, time) }
        guard let last = tapWatch, last.playhead == playheadGeneration else {
            tapFaultStreak = 0
            return
        }
        guard time.isFinite, time - last.time >= 0.1 else { return }
        guard readings.errors > last.readings.errors else {
            tapFaultStreak = 0
            return
        }
        tapFaultStreak += 1
        guard tapFaultStreak >= Self.tapFaultLooks else { return }
        tapFaultStreak = 0
        standDownBoost(errors: readings.errors - last.readings.errors,
                       frames: readings.frames - last.readings.frames)
    }

    /// Takes the tap off the item that is playing, and keeps it off until the
    /// app is next in front.
    ///
    /// The level falls back to the player's own volume: a book set louder
    /// plays as recorded, which can be heard, in place of louder, which could
    /// not. Not put back at the next file: whatever starved this tap is as
    /// likely to starve the next, and each attempt is a few seconds of
    /// silence before it is caught.
    private func standDownBoost(errors: Int, frames: Int) {
        IssaLog.warning("audio boost stood down: its tap was not given the audio", [
            "tag": Self.fileTag(currentAudioHref),
            "at": String(format: "%.1f", currentTime),
            "errors": String(errors),
            "frames": String(frames),
            "gain": String(format: "%.2f", gain),
        ])
        player.currentItem?.audioMix = nil
        tapAttached = false
        tapWatch = nil
        boostStoodDown = true
        applyPlayerVolume()
    }

    /// The app is in front again: a boost that was stood down may be tried
    /// once more, on the item that is loaded and on every one after it.
    /// Internal so a test can deliver it.
    func appCameToFront() {
        guard boostStoodDown else { return }
        boostStoodDown = false
        IssaLog.info("audio boost allowed again", ["tag": Self.fileTag(currentAudioHref)])
        if let item = player.currentItem { attachTapIfBoosted(to: item) }
        applyPlayerVolume()
    }

    /// Watches for the app coming to the front, which is when a boost that was
    /// stood down is tried again. Not on the Watch, which has no tap.
    private func observeApp() {
        #if canImport(UIKit) && !os(watchOS)
        let name = UIApplication.didBecomeActiveNotification
        #elseif canImport(AppKit)
        let name = NSApplication.didBecomeActiveNotification
        #endif
        #if !os(watchOS)
        observers.appActive = NotificationCenter.default.addObserver(
            forName: name, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.appCameToFront() }
        }
        #endif
    }

    public func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    /// Moves the playhead, and owns it until something newer does.
    ///
    /// A load still opening this file loses its trailing seek to this one —
    /// see `LoadOutcome.overtaken`.
    ///
    /// - Returns: whether the playhead landed there and this seek still owns
    ///   it. False when the item would not play — `itemHasFailed` then says
    ///   so — or when something newer took the playhead. It used to answer
    ///   nothing, so a seek on a dead item read as a move that had happened.
    @discardableResult
    public func seek(to seconds: TimeInterval) async -> Bool {
        playheadGeneration &+= 1
        return await seekPlayhead(seconds, generation: playheadGeneration)
    }

    /// The tail every seek shares, a load's own trailing seek included.
    ///
    /// The clock and the rate are written only if nothing has taken the
    /// playhead since `generation` was issued. They were written regardless:
    /// a load's seek interrupted by the next load completes — AVFoundation
    /// calls an interrupted seek back with `finished == false` — and went on to
    /// set the clock to the old file's offset and start the *new* item from
    /// its first second, before that load's own seek had landed.
    ///
    /// - Returns: whether this seek still owned the playhead when it landed.
    @discardableResult
    func seekPlayhead(_ seconds: TimeInterval, generation: Int) async -> Bool {
        // Not asked of an item that has failed: AVFoundation never calls such
        // a seek back — measured — and whoever awaits it would wait for good.
        // There is nowhere in that item to go.
        if let current = player.currentItem, current.status == .failed {
            itemDidFail(
                generation: itemGeneration,
                reason: current.error.map { String(describing: $0) } ?? "unknown")
            return false
        }
        let target = Self.cmTime(forSeconds: seconds)
        // Exact seeking: a read-along highlight lands on the wrong sentence if
        // the player rounds to the nearest keyframe.
        seekBeganAt = .now
        placementTarget = seconds
        await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        // A load is still placing its item while this waits
        // (`placementPending`), so nothing starts the engine under it. A seek
        // within a file finds its item ready, and does not wait.
        await waitUntilReady(playhead: generation)
        seekBeganAt = nil
        guard generation == playheadGeneration else { return false }
        // The time asked for, unless it is not a time at all; then where the
        // engine was actually sent, so the clock never holds an infinity.
        currentTime = seconds.isFinite ? seconds : target.seconds
        // Placed: the engine may run, and this is what restores it — and what
        // a start check measures from.
        placementPending = false
        if isPlaying {
            let baseline = startCheckBaseline()
            startEngine()
            armStartCheck(from: baseline)
        }
        return true
    }

    /// Holds a placement until its item says it is ready to play.
    ///
    /// A seek on a newly inserted item comes back once the item is ready, so
    /// this ordinarily finds nothing to wait for. It is here so that the rate
    /// is never restored on the strength of that alone: the engine does not
    /// wait to minimise stalls, so a rate put on an item that is not ready is
    /// taken at once, and what such an item plays is not promised to be
    /// sound. Given up on after `readyPatience`, and said: a start that is
    /// late is better than one that never comes.
    ///
    /// For every seek, not only a load's: on an item that is already ready,
    /// which is every seek within a file, there is nothing to wait for.
    ///
    /// Returns as soon as something newer has the playhead, or the item has
    /// failed or gone: none of those is this placement's to wait on.
    private func waitUntilReady(playhead generation: Int) async {
        let began = ContinuousClock.now
        while generation == playheadGeneration, !Task.isCancelled,
              let item = player.currentItem, itemStatus(of: item) == .unknown {
            guard ContinuousClock.now - began < readyPatience else {
                logState("audio item still not ready; starting it all the same", [
                    "file": Self.fileTag(currentAudioHref),
                ])
                return
            }
            try? await Task.sleep(for: readyPoll)
        }
    }

    /// How long a placement waits for an item that is not ready, and how
    /// often it looks. Variables so a test can run in milliseconds.
    ///
    /// Two seconds, which is long for a file on the device and short enough
    /// that a start held back for nothing is not a silence of its own. An
    /// item that takes longer is started as it always was: the engine takes
    /// the rate and plays when it can.
    var readyPatience: Duration = .seconds(2)
    var readyPoll: Duration = .milliseconds(20)
    /// The item's status, for a test to stand in for.
    var itemStatusReading: (() -> AVPlayerItem.Status)?
    /// Whether the item was ready the last time a placement restored the
    /// rate; nil when the newest item has not had its rate restored. For the
    /// file-change line, and for tests.
    private(set) var readyWhenRateRestored: Bool?

    private func itemStatus(of item: AVPlayerItem) -> AVPlayerItem.Status {
        itemStatusReading?() ?? item.status
    }

    /// Puts the listener's rate on an engine whose playhead is placed, and
    /// notes whether its item was ready when it did.
    private func startEngine() {
        readyWhenRateRestored = player.currentItem.map { itemStatus(of: $0) == .readyToPlay }
        player.rate = rate
    }

    /// The engine's target for a time in seconds: the 1/600 s timescale,
    /// rounded up, and saturating rather than trapping.
    ///
    /// Rounded *up* rather than to nearest. A sentence rarely begins on an
    /// exact 1/600 of a second, so half of all targets used to quantise a
    /// fraction of a millisecond *below* the sentence they name — and the
    /// fragment lookup is half-open, so the next tick resolved to the sentence
    /// before, dragged the highlight back, and across a document turned the
    /// page back and told the sleep timer a chapter had ended. Up to 1/600 s
    /// late is inaudible; early is visible.
    ///
    /// Saturating, because a seek target is whatever a book says. `SMILClock`
    /// refuses only the non-finite and the negative, so a `clipBegin` of
    /// `1e20s` reaches here, and so does a manifest track claiming `1e300`
    /// seconds; `CMTimeValue(Double)` traps past `Int64.max / 600` seconds —
    /// about 1.5e16 — and on infinity, which crashed the app every time such a
    /// book was opened at that place. Anything past the largest value the
    /// timescale can hold is a seek to the end of the item, which is where
    /// AVFoundation puts a seek past it anyway. NaN is no place, and goes to
    /// the start, as `max(0, .nan)` always sent it.
    static func cmTime(forSeconds seconds: TimeInterval) -> CMTime {
        guard !seconds.isNaN else { return .zero }
        let ticks = (max(0, seconds) * 600).rounded(.up)
        guard let value = CMTimeValue(exactly: ticks) else {
            return CMTime(value: .max, timescale: 600)
        }
        return CMTime(value: value, timescale: 600)
    }

    public func skip(by delta: TimeInterval) async {
        await seek(to: max(0, currentTime + delta))
    }
}


/// Holds AVFoundation and NotificationCenter tokens outside the main actor.
///
/// A `@MainActor` type's `deinit` is nonisolated, so it cannot read isolated
/// stored properties. Keeping the tokens here lets teardown happen wherever the
/// object is released without weakening the isolation of everything else.
private final class ObserverTokens: @unchecked Sendable {
    /// The engine in use, which the time observer belongs to. Held here as
    /// well as on the actor because `deinit` cannot read the actor's own
    /// variable, and a time observer can only be removed from its player.
    var player: AVQueuePlayer?
    var time: Any?
    var end: (any NSObjectProtocol)?
    var failedToEnd: (any NSObjectProtocol)?
    var status: NSKeyValueObservation?
    var stalled: (any NSObjectProtocol)?
    var errorLog: (any NSObjectProtocol)?
    var interruption: (any NSObjectProtocol)?
    var route: (any NSObjectProtocol)?
    var mediaReset: (any NSObjectProtocol)?
    var appActive: (any NSObjectProtocol)?
    var timeControl: NSKeyValueObservation?
    var engineStatus: NSKeyValueObservation?

    func removeTimeObserver(from player: AVPlayer) {
        if let time { player.removeTimeObserver(time) }
        time = nil
    }

    /// Everything observed on the engine itself.
    func removeEngineObservers() {
        timeControl?.invalidate()
        timeControl = nil
        engineStatus?.invalidate()
        engineStatus = nil
    }

    /// Everything observed on the current item.
    func removeItemObservers() {
        if let end { NotificationCenter.default.removeObserver(end) }
        end = nil
        if let failedToEnd { NotificationCenter.default.removeObserver(failedToEnd) }
        failedToEnd = nil
        status?.invalidate()
        status = nil
        if let stalled { NotificationCenter.default.removeObserver(stalled) }
        stalled = nil
        if let errorLog { NotificationCenter.default.removeObserver(errorLog) }
        errorLog = nil
    }

    func tearDown() {
        if let player { removeTimeObserver(from: player) }
        removeItemObservers()
        for token in [interruption, route, mediaReset, appActive].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(token)
        }
        interruption = nil
        route = nil
        mediaReset = nil
        appActive = nil
        removeEngineObservers()
        player = nil
    }
}
