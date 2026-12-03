import IssaPlayback
import IssaUI
import SwiftUI

/// Assign an action to each control, per surface.
///
/// The design puts this front and centre, and it is the feature that makes the
/// steering-wheel buttons genuinely useful: what `»` should do differs between
/// sitting on the sofa and driving.
public struct ControlsSettingsView: View {
    @Environment(PlaybackSettings.self) private var settings
    @State private var surface: ControlSurface = .phone

    public init() {}

    /// Only the controls that surface actually exposes, and that this app can
    /// actually make fire.
    ///
    /// The wheel belongs on the phone's list too, even though the phone has no
    /// wheel: `nextTrack` / `previousTrack` is where AirPods' double- and
    /// triple-press arrive, and where a Bluetooth head unit's buttons arrive.
    /// Leaving the rows out meant the binding those controls actually use was
    /// invisible and unchangeable.
    ///
    /// `.doubleTapForward`/`.doubleTapBackward`/`.holdForward`/`.holdBackward`
    /// are deliberately absent everywhere. `RemoteCommandCenter` never fires
    /// them — `MPRemoteCommandCenter` has no command representing a double tap
    /// distinct from `nextTrack`/`previousTrack`, which `wheelNext`/
    /// `wheelPrevious` already cover, and nothing routes a hold through the
    /// bindings either. They used to be offered here anyway, so rebinding one
    /// silently did nothing — a setting that cannot be wrong because it is
    /// never consulted. See `PlaybackControl` for what a real "hold" would need.
    ///
    /// Headphones list only the wheel for the same reason: a headphone's single
    /// press arrives as `togglePlayPauseCommand`, which is play/pause by the
    /// system's contract and never consults a binding — only the double- and
    /// triple-press, which land on the track commands, reach this surface. The
    /// wheel rows are resolved against it whenever a headphone-class device is
    /// the audio route; see `RemoteCommandCenter.surface(for:active:headphonesRouted:)`.
    private var controls: [PlaybackControl] {
        switch surface {
        case .phone:
            [.tapForward, .tapBackward, .wheelNext, .wheelPrevious]
        case .carPlay:
            [.tapForward, .tapBackward, .wheelNext, .wheelPrevious]
        case .headphones:
            [.wheelNext, .wheelPrevious]
        }
    }

    @Environment(\.settingsColumnLabels) private var columns

    public var body: some View {
        @Bindable var settings = settings
        let platform = SettingsPlatform.current

        SettingsList {
            #if os(macOS)
            // The Mac's place for it: its Settings window has no Playback &
            // reading section, and the bar it sets is the player's, which is
            // what this tab is about. `progressScope` drives the Mac's player
            // and mini player as it does the phone's.
            SettingsSection(note: platform.progressNote(for: settings.progressScope)) {
                Picker("Progress bar".settingsLabel(columns), selection: $settings.progressScope) {
                    ForEach(ProgressScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Player")
            }
            .paperRowBackground()
            #endif

            // Only where there is more than one surface to bind. The Mac uses
            // the phone's bindings and no other, so its one set of buttons is
            // that set.
            if platform.choosesSurface {
                SettingsSection(note: "Assign an action to each button. Bindings are per surface, so the wheel can mean something different in the car.") {
                    Picker("Surface", selection: $surface) {
                        ForEach(ControlSurface.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                .paperRowBackground()
            }

            SettingsSection(note: platform.buttonsNote(surface: surface, wheelIsBound: wheelIsBound)) {
                ForEach(controls, id: \.self) { control in
                    Picker(control.title.settingsLabel(columns), selection: binding(for: control)) {
                        ForEach(actions(for: control), id: \.self) { Text($0.title).tag($0) }
                    }
                }
            } header: {
                Text("Buttons")
            }
            .paperRowBackground()

            SettingsSection(note: platform.skipNote) {
                // The range is `CommandMap`'s own, not a pair of numbers typed
                // here: the decoder clamps a stored interval to it, and a
                // stepper offering a value the decoder would refuse is a
                // setting that quietly moves after a relaunch.
                ValueStepper(
                    "Forward", value: $settings.commandMap.skipForwardInterval,
                    in: CommandMap.intervalRange, step: 5, format: { "\(Int($0))s" },
                )
                ValueStepper(
                    "Back", value: $settings.commandMap.skipBackwardInterval,
                    in: CommandMap.intervalRange, step: 5, format: { "\(Int($0))s" },
                )
            } header: {
                Text("Skip amount")
            }
            .paperRowBackground()

            Section {
                Button(platform.resetTitle(for: surface)) {
                    settings.resetBindings(for: surface)
                }
            }
            .paperRowBackground()
        }
        .navigationTitle("Controls")
    }

    private var wheelIsBound: Bool {
        settings.commandMap.usesTrackCommands(on: surface)
    }

    /// What the picker offers: the assignable actions, plus whatever this
    /// control is already bound to. The addition matters for a reader carrying
    /// a binding no longer on offer — `.sleepTimer` was pickable back when
    /// nothing performed it — whose row would otherwise draw with no selection.
    private func actions(for control: PlaybackControl) -> [PlaybackAction] {
        let current = settings.commandMap.action(for: control, on: surface)
        var options = PlaybackAction.assignable
        if !options.contains(current) { options.append(current) }
        return options
    }

    private func binding(for control: PlaybackControl) -> Binding<PlaybackAction> {
        Binding(
            get: { settings.commandMap.action(for: control, on: surface) },
            set: { settings.commandMap.bind($0, to: control, on: surface) },
        )
    }
}
