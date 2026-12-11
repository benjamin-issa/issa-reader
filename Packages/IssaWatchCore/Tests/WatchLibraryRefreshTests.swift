import Foundation
import Testing

@testable import IssaWatchCore

@Suite("When the Watch asks its library for the list again")
struct WatchLibraryRefreshTests {
    typealias Reason = WatchLibraryRefresh.Reason

    static let arrived = Date(timeIntervalSince1970: 1_796_400_000)

    static func resolve(
        _ reason: Reason, underWay: Bool = false, lastSuccess: Date? = arrived, minutesLater: Double,
    ) -> WatchLibraryRefresh {
        WatchLibraryRefresh.resolve(
            reason, isUnderWay: underWay, lastSuccess: lastSuccess, now: arrived.addingTimeInterval(minutesLater * 60))
    }

    @Test("coming to the front asks only once the last list is a quarter of an hour old")
    func activation() {
        #expect(Self.resolve(.activation, minutesLater: 0) == .skip)
        #expect(Self.resolve(.activation, minutesLater: 14 + 59.0 / 60) == .skip)
        #expect(Self.resolve(.activation, minutesLater: 15) == .start)
        #expect(Self.resolve(.activation, minutesLater: 600) == .start)
        #expect(WatchLibraryRefresh.activationInterval == 15 * 60)
    }

    @Test("with no list yet under this sign-in, coming to the front asks")
    func activationWithNothing() {
        #expect(Self.resolve(.activation, lastSuccess: nil, minutesLater: 0) == .start)
    }

    @Test("a clock put back does not keep the list from being asked for")
    func clockPutBack() {
        #expect(Self.resolve(.activation, minutesLater: -1) == .start)
    }

    @Test(
        "starting, a sign-in, opening the Library and Try again ask whatever the list's age",
        arguments: [Reason.launch, .signIn, .libraryOpened, .tryAgain])
    func alwaysAsk(_ reason: Reason) {
        #expect(Self.resolve(reason, minutesLater: 0) == .start)
        #expect(Self.resolve(reason, lastSuccess: nil, minutesLater: 0) == .start)
    }

    @Test(
        "never two at once: one asked for while another is under way waits for its answer",
        arguments: [Reason.launch, .signIn, .libraryOpened, .tryAgain, .activation])
    func joins(_ reason: Reason) {
        #expect(Self.resolve(reason, underWay: true, minutesLater: 0) == .join)
        #expect(Self.resolve(reason, underWay: true, lastSuccess: nil, minutesLater: 600) == .join)
    }
}
