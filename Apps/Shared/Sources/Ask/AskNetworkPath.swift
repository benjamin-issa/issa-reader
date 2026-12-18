#if !os(tvOS)
import Foundation
import IssaAsk
import Network

/// The network the search model would download over, as it changes.
///
/// The search model's own, small and apart from `AppModel`'s metered state:
/// the rule needs three answers (Wi-Fi, metered, none), the coordinator has
/// to be told when the answer changes, and a test has to be able to say what
/// it is.
@MainActor
protocol AskNetworkWatching: AnyObject {
    var current: SearchModelAutoDownload.Network { get }
    /// Called whenever `current` changes.
    var onChange: (@MainActor (SearchModelAutoDownload.Network) -> Void)? { get set }
}

/// `NWPathMonitor`, read as the three networks the rule tells apart.
@MainActor
final class AskNetworkPath: AskNetworkWatching {
    /// Offline until the monitor's first report, which comes within moments
    /// of starting: a decision made before it waits rather than asks.
    private(set) var current: SearchModelAutoDownload.Network = .offline
    var onChange: (@MainActor (SearchModelAutoDownload.Network) -> Void)?

    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let network = Self.network(
                satisfied: path.status == .satisfied, expensive: path.isExpensive, constrained: path.isConstrained,
            )
            Task { @MainActor [weak self] in self?.update(network) }
        }
        monitor.start(queue: DispatchQueue(label: "issa.ask.network"))
    }

    deinit { monitor.cancel() }

    private func update(_ network: SearchModelAutoDownload.Network) {
        guard network != current else { return }
        current = network
        onChange?(network)
    }

    /// Wi-Fi or a wire is unmetered; cellular, a personal hotspot (which the
    /// system marks expensive) and any network in Low Data Mode (constrained)
    /// are metered.
    nonisolated static func network(
        satisfied: Bool, expensive: Bool, constrained: Bool,
    ) -> SearchModelAutoDownload.Network {
        guard satisfied else { return .offline }
        return expensive || constrained ? .metered : .unmetered
    }
}

/// A network that is whatever it is told to be: for the tests, and for the
/// layout sweep, which must never fetch the model.
@MainActor
final class FixedAskNetwork: AskNetworkWatching {
    var current: SearchModelAutoDownload.Network {
        didSet { if current != oldValue { onChange?(current) } }
    }

    var onChange: (@MainActor (SearchModelAutoDownload.Network) -> Void)?

    init(_ network: SearchModelAutoDownload.Network) {
        current = network
    }
}
#endif
