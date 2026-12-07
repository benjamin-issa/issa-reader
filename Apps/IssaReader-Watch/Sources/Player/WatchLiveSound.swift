import AVFAudio
import Foundation
import IssaPlayback
import IssaWatchCore
import SwiftUI
import WatchKit

/// The Watch's audio, its charger and its memory of its own speaker, as the
/// system reports them.
///
/// The only place the player's decisions meet the audio session. What it is
/// asked comes back as plain values, and `SoundDirector` decides from those;
/// what cannot be asked at all is said here once: no call chooses the
/// speaker, and none opens the list of outputs. The list appears by itself
/// when the audio is asked for and nothing is there to play through.
@MainActor
final class WatchLiveSound: WatchSoundEnvironment {
    var onRouteChange: (@MainActor () -> Void)?

    private let defaults: UserDefaults
    private var routeObserver: (any NSObjectProtocol)?

    static let playedFromSpeakerKey = "issa.watch.hasPlayedFromSpeaker"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // The charger is only reported while this is on.
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onRouteChange?() }
        }
    }

    func activate() async -> SoundActivation {
        let activated = await AudioPlayer.activateLongFormSession()
        return SoundActivation(activated: activated, route: currentRoute())
    }

    func currentRoute() -> SoundRoute {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if let headphones = outputs.first(where: { Self.headphonePorts.contains($0.portType) }) {
            return .headphones(name: headphones.portName)
        }
        return outputs.contains { $0.portType == .builtInSpeaker } ? .speaker : .nowhere
    }

    private static let headphonePorts: Set<AVAudioSession.Port> = [
        .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .headphones,
    ]

    var isCharging: Bool {
        switch WKInterfaceDevice.current().batteryState {
        case .charging, .full: true
        case .unplugged, .unknown: false
        @unknown default: false
        }
    }

    /// Kept across launches: a Watch that has played out loud once has a
    /// speaker for good.
    var hasPlayedFromSpeaker: Bool {
        get { defaults.bool(forKey: Self.playedFromSpeakerKey) }
        set { if newValue { defaults.set(true, forKey: Self.playedFromSpeakerKey) } }
    }
}

/// Gives the Digital Crown to the volume while the Now Playing page is up.
///
/// SwiftUI has no volume control on the Watch. WatchKit's is an interface
/// object, which draws its own small indicator and takes the Crown when it
/// is focused; it is kept out of sight here, and the page draws its own bar
/// from the level the audio session reports.
struct VolumeCrown: WKInterfaceObjectRepresentable {
    /// Whether the Crown should be the volume's now: only on the page that
    /// has nothing else to scroll.
    let isActive: Bool

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        WKInterfaceVolumeControl(origin: .local)
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        if isActive { control.focus() } else { control.resignFocus() }
    }
}

/// Watches the volume the audio session reports, and says when the bar that
/// shows it should be up.
@MainActor
@Observable
final class VolumeWatcher {
    /// The level to draw, or nil while the bar is down.
    private(set) var shown: Double?

    @ObservationIgnored private var bar = VolumeBar()
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var fade: Task<Void, Never>?

    func start() {
        guard observation == nil else { return }
        let session = AVAudioSession.sharedInstance()
        bar.adopt(Double(session.outputVolume))
        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let level = change.newValue else { return }
            Task { @MainActor [weak self] in self?.changed(to: Double(level)) }
        }
    }

    func stop() {
        observation = nil
        fade?.cancel()
        shown = nil
    }

    private func changed(to level: Double) {
        bar.changed(to: level, at: Date())
        guard bar.isVisible(at: Date()) else { return }
        withAnimation(.easeOut(duration: 0.15)) { shown = bar.level }
        fade?.cancel()
        fade = Task { [weak self] in
            try? await Task.sleep(for: .seconds(WatchTimings.volumeBarFades))
            guard !Task.isCancelled, let self else { return }
            if !self.bar.isVisible(at: Date()) {
                withAnimation(.easeOut(duration: 0.4)) { self.shown = nil }
            }
        }
    }
}
