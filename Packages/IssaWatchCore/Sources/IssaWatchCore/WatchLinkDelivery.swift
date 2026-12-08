import Foundation

/// How far the Watch's link to the iPhone has got with coming up.
public enum WatchLinkActivation: Equatable, Sendable {
    /// Asked to come up, and not yet answered.
    case pending
    case activated
    /// Answered in any state but activated: nothing will be handed over.
    case notActivated
}

extension WatchLinkWait {
    /// The longest a wake for the link waits for what the iPhone sent to be
    /// handed over.
    public static let delivery: TimeInterval = 20

    /// Whether a wake for the link (`.backgroundTask(.watchConnectivity)`)
    /// is still to wait for what the iPhone sent.
    ///
    /// Until the link is up with nothing pending; not at all once it has
    /// come up in any other state; and never for longer than `delivery`. A
    /// link that never came up was waited on until the system ended the
    /// wake, polling all the while.
    ///
    /// - Parameter waited: how long the wake has waited so far.
    public static func awaitsDelivery(
        _ activation: WatchLinkActivation, hasContentPending: Bool, waited: TimeInterval,
    ) -> Bool {
        guard waited < delivery else { return false }
        switch activation {
        case .pending: return true
        case .activated: return hasContentPending
        case .notActivated: return false
        }
    }
}
