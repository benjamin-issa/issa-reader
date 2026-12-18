import Testing

@testable import IssaAsk

/// The rule for when the search model downloads by itself (1.12.1).
@Suite("The search model's automatic download")
struct SearchModelAutoDownloadTests {
    typealias Rule = SearchModelAutoDownload

    /// A model that would download: supported, absent, not declined, not
    /// waiting.
    static let wanted = Rule.Model(hardwareSupported: true, presentOrDownloading: false, declined: false, waiting: false)

    @Test("the set is the cloud methods that are on, and nothing while Ask is off")
    func effectiveSet() {
        #expect(Rule.effectiveSet(askEnabled: true, appleServersOn: true, accounts: [.openAI, .anthropic], accountsOff: ["anthropic"])
            == [.appleServers, .account(.openAI)])
        #expect(Rule.effectiveSet(askEnabled: true, appleServersOn: false, accounts: [], accountsOff: []).isEmpty)
        // Ask off empties it, whatever is on underneath.
        #expect(Rule.effectiveSet(askEnabled: false, appleServersOn: true, accounts: [.openAI], accountsOff: []).isEmpty)
        // A switched-off account that is not connected changes nothing.
        #expect(Rule.effectiveSet(askEnabled: true, appleServersOn: false, accounts: [.openAICompatible], accountsOff: ["openai"])
            == [.account(.openAICompatible)])
    }

    @Test("the first reading only sets the baseline")
    func firstReadingIsTheBaseline() {
        for network in [Rule.Network.unmetered, .metered, .offline] {
            #expect(Rule.decide(before: nil, after: [.appleServers, .account(.openAI)], model: Self.wanted, network: network)
                == .nothing)
        }
    }

    @Test("a member gained on Wi-Fi starts at once; on a metered network it asks; with none it waits")
    func gainingAMember() {
        // Apple's servers switched on.
        #expect(Rule.decide(before: [], after: [.appleServers], model: Self.wanted, network: .unmetered) == .start)
        #expect(Rule.decide(before: [], after: [.appleServers], model: Self.wanted, network: .metered) == .ask)
        #expect(Rule.decide(before: [], after: [.appleServers], model: Self.wanted, network: .offline) == .wait)
        // An account connected beside Apple's servers: a member is gained
        // even though the set was not empty.
        #expect(Rule.decide(
            before: [.appleServers], after: [.appleServers, .account(.anthropic)], model: Self.wanted, network: .unmetered,
        ) == .start)
        // An account switched back on: the same as connecting it.
        let on = Rule.effectiveSet(askEnabled: true, appleServersOn: false, accounts: [.openAI], accountsOff: [])
        let off = Rule.effectiveSet(askEnabled: true, appleServersOn: false, accounts: [.openAI], accountsOff: ["openai"])
        #expect(Rule.decide(before: off, after: on, model: Self.wanted, network: .unmetered) == .start)
    }

    @Test("Ask switched on with an account already on is a member gained")
    func askSwitchedOn() {
        let before = Rule.effectiveSet(askEnabled: false, appleServersOn: false, accounts: [.openAI], accountsOff: [])
        let after = Rule.effectiveSet(askEnabled: true, appleServersOn: false, accounts: [.openAI], accountsOff: [])
        #expect(Rule.decide(before: before, after: after, model: Self.wanted, network: .unmetered) == .start)
        // With nothing that sends on, switching Ask on gains nothing.
        let nothing = Rule.effectiveSet(askEnabled: true, appleServersOn: false, accounts: [], accountsOff: [])
        #expect(Rule.decide(before: [], after: nothing, model: Self.wanted, network: .unmetered) == .nothing)
    }

    @Test("an edit to an account already in the set, or a member lost, starts nothing")
    func editsAndLosses() {
        let set: Set<Rule.CloudMethod> = [.appleServers, .account(.openAI)]
        // A key replaced, or ChatGPT swapped for an OpenAI key: the same kind.
        #expect(Rule.decide(before: set, after: set, model: Self.wanted, network: .unmetered) == .nothing)
        #expect(Rule.decide(before: set, after: [.appleServers], model: Self.wanted, network: .unmetered) == .nothing)
        #expect(Rule.decide(before: set, after: [], model: Self.wanted, network: .unmetered) == .nothing)
    }

    @Test("nothing starts on hardware the model is not used on, while it is here or coming, or once declined")
    func notWanted() {
        var unsupported = Self.wanted
        unsupported.hardwareSupported = false
        var present = Self.wanted
        present.presentOrDownloading = true
        var declined = Self.wanted
        declined.declined = true
        for model in [unsupported, present, declined] {
            for network in [Rule.Network.unmetered, .metered, .offline] {
                #expect(Rule.decide(before: [], after: [.appleServers], model: model, network: network) == .nothing)
            }
        }
    }

    @Test("a reader already waiting is not asked again, and a gain on Wi-Fi ends the wait")
    func whileWaiting() {
        var waiting = Self.wanted
        waiting.waiting = true
        let gain = { (network: Rule.Network) in
            Rule.decide(before: [.appleServers], after: [.appleServers, .account(.openAI)], model: waiting, network: network)
        }
        #expect(gain(.metered) == .nothing)
        #expect(gain(.offline) == .nothing)
        #expect(gain(.unmetered) == .start)
    }

    @Test("a wait is checked again before it starts")
    func recheck() {
        var waiting = Self.wanted
        waiting.waiting = true
        let on: Set<Rule.CloudMethod> = [.account(.anthropic)]
        #expect(Rule.recheck(effective: on, model: waiting, network: .unmetered) == .start)
        #expect(Rule.recheck(effective: on, model: waiting, network: .metered) == .nothing)
        #expect(Rule.recheck(effective: on, model: waiting, network: .offline) == .nothing)
        // What wanted it is off now: the wait has no reason left.
        #expect(Rule.recheck(effective: [], model: waiting, network: .unmetered) == .stopWaiting)
        // Said no since, or on hardware it is not used on.
        var declined = waiting
        declined.declined = true
        #expect(Rule.recheck(effective: on, model: declined, network: .unmetered) == .stopWaiting)
        var unsupported = waiting
        unsupported.hardwareSupported = false
        #expect(Rule.recheck(effective: on, model: unsupported, network: .unmetered) == .stopWaiting)
        // Already on its way: the running download ends the wait.
        var running = waiting
        running.presentOrDownloading = true
        #expect(Rule.recheck(effective: on, model: running, network: .unmetered) == .nothing)
        // Not waiting at all: nothing to check.
        #expect(Rule.recheck(effective: on, model: Self.wanted, network: .unmetered) == .nothing)
    }
}
