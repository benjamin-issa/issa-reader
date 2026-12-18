import Foundation

/// When the on-device search model downloads without the reader tapping
/// Download (1.12.1).
///
/// The model helps every place a question can go, and it matters most where
/// a question leaves the device: Apple's servers and the reader's own
/// accounts are sent what the search finds. So it comes with them. The rule
/// fires when the *effective set* — the cloud methods that are on while Ask
/// is on — gains a member: Apple's servers switched on, an account connected
/// or switched on, or Ask itself switched on with one of them already on.
///
/// It does not fire for anything else:
///
/// - **Not at launch.** The first reading only sets the baseline, so an
///   update that brings this rule to a reader who already has an account on
///   downloads nothing.
/// - **Not for an edit.** Replacing an account's key or model leaves the set
///   as it was; the set holds kinds of account, not credentials.
/// - **Not on hardware the model is not used on**, not while it is installed
///   or downloading, and not once the reader has said no to it (removed it,
///   or cancelled its download) until they tap Download again.
///
/// Where the network is metered the reader is asked first; where there is
/// none, the download waits for one. A reader who chose to wait is not asked
/// again: the wait is checked once more whenever the app is next in front on
/// an unmetered network (`recheck`).
///
/// Pure, so every case is a unit test; the app only carries it out.
public enum SearchModelAutoDownload {
    /// One way a question can leave the device, as the rule counts them.
    public enum CloudMethod: Hashable, Sendable {
        case appleServers
        /// A reader's own account, by its kind: a key replaced by another of
        /// the same kind, or a ChatGPT sign-in swapped for an OpenAI key, is
        /// the same member.
        case account(ProviderKind)
    }

    /// The network a download would use.
    public enum Network: Hashable, Sendable {
        /// Wi-Fi or a wire: neither expensive nor in Low Data Mode.
        case unmetered
        /// Cellular, a personal hotspot, or any network in Low Data Mode.
        case metered
        case offline
    }

    /// Where the model stands, as far as the rule cares.
    public struct Model: Hashable, Sendable {
        /// Whether this device's hardware runs the model at all.
        public var hardwareSupported: Bool
        /// Installed, or a download is already under way.
        public var presentOrDownloading: Bool
        /// The reader removed it, or cancelled its download, and has not
        /// tapped Download since.
        public var declined: Bool
        /// The reader chose to wait for Wi-Fi, or an automatic download
        /// stopped, and it is to resume on an unmetered network.
        public var waiting: Bool

        public init(hardwareSupported: Bool, presentOrDownloading: Bool, declined: Bool, waiting: Bool) {
            self.hardwareSupported = hardwareSupported
            self.presentOrDownloading = presentOrDownloading
            self.declined = declined
            self.waiting = waiting
        }
    }

    /// What to do.
    public enum Decision: Hashable, Sendable {
        case nothing
        /// Start the download now, quietly: no prompt, no screen held awake,
        /// and no error shown if it stops.
        case start
        /// Ask the reader: download now on this metered network, or wait for
        /// Wi-Fi.
        case ask
        /// Remember to download on the next unmetered network, without asking:
        /// there is no network to ask about.
        case wait
        /// Forget a wait that no longer has a reason: nothing that sends a
        /// question is on any more, or the reader said no to the model.
        case stopWaiting
    }

    /// The cloud methods that are on while Ask is on. Empty with Ask off,
    /// whatever else is on.
    ///
    /// - Parameters:
    ///   - accounts: every account the reader has connected, by kind, whether
    ///     or not its key could be read just now. A key the Keychain gives
    ///     back only after the first unlock is not a new account.
    ///   - accountsOff: the accounts switched off, by `ProviderKind.rawValue`.
    public static func effectiveSet(
        askEnabled: Bool, appleServersOn: Bool, accounts: [ProviderKind], accountsOff: [String],
    ) -> Set<CloudMethod> {
        guard askEnabled else { return [] }
        var set = Set(accounts.filter { !accountsOff.contains($0.rawValue) }.map(CloudMethod.account))
        if appleServersOn { set.insert(.appleServers) }
        return set
    }

    /// Whether a change from `before` to `after` downloads the model.
    ///
    /// - Parameter before: the set as last read, or nil when this is the
    ///   first reading, which only sets the baseline.
    public static func decide(
        before: Set<CloudMethod>?, after: Set<CloudMethod>, model: Model, network: Network,
    ) -> Decision {
        guard let before else { return .nothing }
        guard model.hardwareSupported, !model.presentOrDownloading, !model.declined else { return .nothing }
        guard !after.subtracting(before).isEmpty else { return .nothing }
        // Already waiting for Wi-Fi: on it, the wait is over; off it, the
        // reader has answered once and is not asked again.
        if model.waiting { return network == .unmetered ? .start : .nothing }
        switch network {
        case .unmetered: return .start
        case .metered: return .ask
        case .offline: return .wait
        }
    }

    /// Whether a download that is waiting starts now: when the app is in
    /// front again, or its network has just become unmetered.
    ///
    /// The conditions are read again rather than trusted from when the wait
    /// began: the reader may since have turned off what wanted the model, or
    /// said no to it.
    public static func recheck(effective: Set<CloudMethod>, model: Model, network: Network) -> Decision {
        guard model.waiting else { return .nothing }
        guard model.hardwareSupported, !model.declined, !effective.isEmpty else { return .stopWaiting }
        // Arrived, or on its way: the wait ends with the download that is
        // running, not before it.
        if model.presentOrDownloading { return .nothing }
        return network == .unmetered ? .start : .nothing
    }
}
