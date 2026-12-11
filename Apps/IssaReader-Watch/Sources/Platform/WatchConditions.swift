import Foundation
import Network
import Observation
import WatchKit

/// What the Watch can see of its own circumstances: whether it has a
/// network, whether that network is Wi-Fi, and whether it is on its charger.
///
/// The three things "Waiting for Wi-Fi", "Downloading slowly" and the
/// Offline card are decided from. None of them is a promise about the
/// library's server, which is often on a home network the Watch may not be
/// on; they are what is sufficient to explain why nothing is arriving.
@Observable
@MainActor
final class WatchConditions {
    var isOnline = true
    /// On Wi-Fi itself. A Watch reaching the network through its iPhone, or
    /// over cellular, is online and not on Wi-Fi, and a download waits.
    ///
    /// Nil from `start()` until the network's first word: a Watch woken in
    /// the background is asked where it stands before then, and a guess of
    /// Wi-Fi told the iPhone a waiting book was downloading. A fixture never
    /// starts watching, and keeps what its scene says.
    var isOnWiFi: Bool? = true
    var isCharging = false

    private var monitor: NWPathMonitor?

    /// Begins watching. Not called for a fixture, whose conditions are
    /// whatever its scene says.
    func start() {
        guard monitor == nil else { return }
        isOnWiFi = nil
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let wifi = online && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                self?.isOnline = online
                self?.isOnWiFi = wifi
            }
        }
        monitor.start(queue: DispatchQueue(label: "issa.watch.conditions"))
        self.monitor = monitor

        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        readPower()
    }

    /// Reads the charger again. The Watch announces no change of it, so this
    /// is asked whenever something is about to be decided from it.
    func readPower() {
        guard monitor != nil else { return }
        let state = WKInterfaceDevice.current().batteryState
        isCharging = state == .charging || state == .full
    }
}
