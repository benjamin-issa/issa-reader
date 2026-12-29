import Foundation
import IssaCore
import IssaWatchCore

// The two of the player's ports that need the app itself behind them: the
// link to the iPhone, and the signed-in library. The shelf's and the
// settings' are in IssaWatchCore, beside the stores they stand for
// (`WatchShelfPlayerPort`, `WatchSettingsPlayerPort`).
//
// Each holds the model weakly and is handed it once the model exists: the
// model owns the ports, and the player's centre outlives any screen.

/// The link to the iPhone, as the player is handed it.
@MainActor
final class WatchPlayerLinkPort: WatchLinkPort {
    weak var model: WatchAppModel?

    /// Asks the iPhone to carry the book on, and waits for its answer for
    /// as long as a cold iPhone can take to give one (`WatchLinkWait`).
    ///
    /// Thrown, and never read as "playing": an iPhone out of reach, one
    /// that did not answer, and an answer that is not one, the empty reply
    /// of an iPhone that could not read the message among them. The player
    /// then leaves the book ready on the iPhone instead.
    func handOff(_ handoff: Handoff) async throws -> HandoffReply {
        guard let model else { throw WatchLinkFailure.unavailable }
        return try await model.link.send(.handoffPlay(handoff), expecting: HandoffReply.self)
    }

    func queue(_ transfer: WatchTransfer) async {
        model?.link.queue(transfer)
    }

    func publish(lastListen: LastListen) async {
        model?.noteListening(lastListen)
    }

    func phoneWrites() async -> PositionWrites {
        model?.phoneWrites ?? PositionWrites()
    }
}

/// The signed-in library, as the player is handed it: nil when signed out.
/// And whose a bookmark is, which is known signed out as well.
@MainActor
final class WatchPlayerSyncPort: WatchSyncPort {
    weak var model: WatchAppModel?

    func library() async -> WatchLibrarySync? {
        model?.librarySync
    }

    func historyStore() async -> LibraryStore? {
        model?.store
    }

    func bookmarkOwner() async -> BookmarkOwner? {
        model?.bookmarkOwner
    }
}
