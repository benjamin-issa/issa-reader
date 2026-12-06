import Synchronization

/// Whether the Watch's long-form audio session is active, as far as this
/// process has been told.
///
/// On the iPhone a session is activated where the book is played: `play`
/// calls `setActive(true)` and has its answer on the spot. The Watch cannot
/// do that. Its long-form session is activated by a call that returns later,
/// possibly after the wearer has chosen headphones from a picker the system
/// put up, and `play` cannot wait. So the activation happens first, its
/// outcome is kept here, and `AudioPlayer.activateAudioSession()` answers
/// from it: a play that arrives before an activation has succeeded is
/// refused, and no player is started over a session the Watch does not have.
///
/// Compiled on every platform, though only watchOS uses it, so that the rule
/// is tested where the package's tests run.
final class LongFormSession: Sendable {
    private let active = Atomic<Bool>(false)

    /// Whether the last activation succeeded and nothing has ended the
    /// session since.
    var isActive: Bool { active.load(ordering: .relaxed) }

    /// Asks for the session and keeps the answer.
    ///
    /// - Parameter request: the system's asynchronous activation, reporting
    ///   whether it was given.
    /// - Returns: that report.
    func activate(using request: @Sendable () async -> Bool) async -> Bool {
        let activated = await request()
        active.store(activated, ordering: .relaxed)
        return activated
    }

    /// The session is no longer this app's: it was given back, interrupted,
    /// or lost with its route.
    func ended() {
        active.store(false, ordering: .relaxed)
    }
}
