import Foundation
import Testing

@testable import IssaWatchCore

/// A wake for the link waits for what the iPhone sent, and no longer than it
/// can come. It waited while the link was not activated, which a link whose
/// activation failed never is: the wake polled until the system ended it.
@Suite("How long a wake for the link waits for the iPhone's word")
struct WatchLinkDeliveryTests {
    @Test("it waits for the link to come up, then for what is pending to be handed over")
    func waitsForDelivery() {
        #expect(WatchLinkWait.awaitsDelivery(.pending, hasContentPending: false, waited: 0))
        #expect(WatchLinkWait.awaitsDelivery(.activated, hasContentPending: true, waited: 3))
        #expect(!WatchLinkWait.awaitsDelivery(.activated, hasContentPending: false, waited: 3))
    }

    @Test("a link that came up in any other state is not waited on: nothing will come")
    func givesUpOnAFailedActivation() {
        #expect(!WatchLinkWait.awaitsDelivery(.notActivated, hasContentPending: false, waited: 0))
        #expect(!WatchLinkWait.awaitsDelivery(.notActivated, hasContentPending: true, waited: 0))
    }

    @Test("never past twenty seconds, whatever the link is doing")
    func givesUpAfterTwentySeconds() {
        #expect(WatchLinkWait.delivery == 20)
        #expect(WatchLinkWait.awaitsDelivery(.pending, hasContentPending: true, waited: 19.9))
        #expect(!WatchLinkWait.awaitsDelivery(.pending, hasContentPending: true, waited: 20))
        #expect(!WatchLinkWait.awaitsDelivery(.activated, hasContentPending: true, waited: 20))
    }
}
