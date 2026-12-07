#if ISSA_UITEST_FIXTURE
import Foundation
import IssaWatchCore
import Observation
import SwiftUI
import UIKit

/// A paired Apple Watch with Issa Reader on it, for the layout sweep.
///
/// No simulator can pretend to be one: `WCSession.isPaired` is the system's
/// to answer, and on a simulator with no Watch paired it answers no. So the
/// row in Settings, the Watch Settings page, Add books and the switch on a
/// book's screen could never be photographed, and on a device with no Watch
/// they do not exist. With `-IssaUITestFixtureWatch` beside the fixture's own
/// argument, the link is this file's stand-in: a Watch that is found, and
/// that has said what `context` says.
///
/// Its own argument, and off without it, so every other sweep screen is shot
/// as an iPhone with no Watch sees it, which is how Settings must still look.
enum WatchFixture {
    static let argument = "-IssaUITestFixtureWatch"

    struct Installed {
        let transport: InMemoryWatchTransport
        let storage: InMemoryWatchStorage
        let now: @MainActor () -> Date
    }

    /// A book the Watch holds that the fixture's library does not list: a row
    /// with a title from the Watch and no cover to draw.
    static let timeMachineID = "77777777-7777-4777-8777-777777777777"
    static let aliceID = "88888888-8888-4888-8888-888888888888"
    /// The fixture library's other read-along.
    static let prideID = "55555555-5555-4555-8555-555555555555"

    /// What every fixture book's position is stamped (`FixtureLibrary`), and
    /// so the stamp the Watch has to have written for "Listened on Apple
    /// Watch" to show.
    static let positionTimestamp: Double = 1_756_000_000_000

    /// The stand-in this launch is using, for `WatchCommandProbe`.
    @MainActor private(set) static var transport: InMemoryWatchTransport?

    /// Only on an iPhone. An iPad pairs with no Watch, and a stand-in that
    /// said otherwise would have the sweep photograph screens no iPad shows.
    @MainActor
    static func installIfRequested() -> Installed? {
        guard ProcessInfo.processInfo.arguments.contains(argument),
              UIDevice.current.userInterfaceIdiom == .phone
        else { return nil }
        let transport = InMemoryWatchTransport()
        transport.receivedContext = context.propertyList
        Self.transport = transport
        return Installed(
            transport: transport, storage: InMemoryWatchStorage(),
            // Twelve minutes after the Watch last wrote, whatever the day.
            now: { Date(timeIntervalSince1970: positionTimestamp / 1000 + 12 * 60) })
    }

    /// What the Watch last said: four books in the four states a row has to
    /// be drawn in, and where the wearer stopped listening.
    static var context: WatchContext {
        WatchContext(
            status: WatchStatus(
                signedIn: true,
                books: [
                    WatchBookStatus(
                        id: FixtureLibrary.readalongUUID, title: "Peter and Wendy", bytes: 640_000_000,
                        state: .onWatch, fraction: 1),
                    WatchBookStatus(
                        id: timeMachineID, title: "The Time Machine", bytes: 860_000_000,
                        state: .onWatch, fraction: 1),
                    // Wanted, and too large for the room the Watch has.
                    WatchBookStatus(
                        id: prideID, title: "Pride and Prejudice", bytes: 3_200_000_000,
                        state: .init(rawValue: "needsAttention"), fraction: 0),
                    WatchBookStatus(
                        id: aliceID, title: "Alice’s Adventures in Wonderland", bytes: 210_000_000,
                        state: .downloading, fraction: 0.42),
                ],
                usedBytes: 1_500_000_000),
            lastListen: LastListen(
                bookID: FixtureLibrary.readalongUUID, bookTime: 5 * 3600 + 2 * 60, timestamp: positionTimestamp),
            writes: PositionWrites([FixtureLibrary.readalongUUID: positionTimestamp]))
    }
}

/// A link with no Watch on the other end: it says a Watch is found, keeps
/// what the iPhone sends, and answers nothing.
///
/// The layout sweep's Watch, and the loopback the bridge's tests in
/// `IssaSharedTests` play the Watch through.
@MainActor
@Observable
final class InMemoryWatchTransport: PhoneLinkTransport {
    @ObservationIgnored weak var receiver: (any PhoneLinkReceiver)?
    var presence = WatchPresence(isSupported: true, isPaired: true, isWatchAppInstalled: true, isReachable: true)
    @ObservationIgnored var receivedContext: [String: Any]?
    /// What the Watch answers when asked what is on it. Nil: no answer.
    @ObservationIgnored var statusAnswer: WatchStatus?

    /// Everything the iPhone sent, oldest first.
    private(set) var contexts: [PhoneContext] = []
    private(set) var commands: [PhoneTransfer] = []
    private(set) var requests: [PhoneRequest] = []

    func activate() {}

    @discardableResult
    func publish(_ context: PhoneContext) -> Bool {
        contexts.append(context)
        return true
    }

    func queue(_ transfer: PhoneTransfer) {
        commands.append(transfer)
    }

    func ask(_ request: PhoneRequest) async -> [String: Any]? {
        requests.append(request)
        return statusAnswer.map { StatusReply(status: $0).propertyList }
    }

    /// The Watch was paired or unpaired, or its app installed or removed.
    func watchBecomes(_ presence: WatchPresence) {
        self.presence = presence
        receiver?.watchPresenceChanged()
    }
}

/// The bridge's state, kept for one launch and no longer.
@MainActor
final class InMemoryWatchStorage: PhoneBridgeStorage {
    private(set) var kept: [String: Any]?

    func load() -> [String: Any]? { kept }
    func save(_ state: [String: Any]) { kept = state }
}

/// The last command sent to the Watch, as an invisible element on the Watch
/// Settings page, as `LinkDecisionProbe` publishes a link's decision.
///
/// A row that disappears when its "Remove" is pressed looks the same whether
/// the command named that book or another. The test reads here which book
/// the command reached.
struct WatchCommandProbe: View {
    static let identifier = "probe.watch"

    var body: some View {
        if let transport = WatchFixture.transport {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier(Self.identifier)
                .accessibilityLabel("watch probe")
                .accessibilityValue(Self.value(transport.commands))
                .allowsHitTesting(false)
        }
    }

    /// `<count>:remove:<book>`, `<count>:signOut`, or `none` before any.
    static func value(_ commands: [PhoneTransfer]) -> String {
        switch commands.last {
        case let .remove(bookID, _): "\(commands.count):remove:\(bookID)"
        case .signOut: "\(commands.count):signOut"
        case nil: "none"
        }
    }
}
#endif
