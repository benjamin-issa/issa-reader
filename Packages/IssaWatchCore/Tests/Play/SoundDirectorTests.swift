import Foundation
import Testing

@testable import IssaWatchCore

/// What a press of Play does, for every answer the Watch can give and every
/// choice the wearer can have made.
///
/// A table, walked whole. The five situations of the design are five regions
/// of it, and the cells between them are where a Watch plays out loud that
/// was told never to, or asks its question on a charger.
@Suite("Deciding where a book's sound goes")
struct SoundDirectorTests {
    typealias Policy = WatchSettings.SpeakerPolicy

    static let headphones = SoundActivation(activated: true, route: .headphones(name: "AirPods Pro"))
    static let speaker = SoundActivation(activated: true, route: .speaker)
    static let refused = SoundActivation.refused

    static func decide(
        _ activation: SoundActivation, policy: Policy = .askEachSession,
        allowed: Bool = false, announced: Bool = false,
        charging: Bool = false, hasSpeaker: Bool = false,
    ) -> SoundDirector.Decision {
        SoundDirector.decide(.init(
            activation: activation, policy: policy,
            speakerAllowedThisSession: allowed, speakerAnnouncedThisSession: announced,
            isCharging: charging, hasPlayedFromSpeaker: hasSpeaker))
    }

    /// Situation 1. Nothing else about the Watch changes it: not the
    /// setting, not the charger, not what was asked before.
    @Test("headphones play, with their name, whatever else is true")
    func headphonesAlwaysPlay() {
        for policy in Policy.allCases {
            for allowed in [false, true] {
                for charging in [false, true] {
                    for hasSpeaker in [false, true] {
                        #expect(
                            Self.decide(
                                Self.headphones, policy: policy, allowed: allowed,
                                charging: charging, hasSpeaker: hasSpeaker)
                                == .play(.headphones(name: "AirPods Pro")))
                    }
                }
            }
        }
    }

    /// Situation 2 and the question, off the charger.
    @Test("on the speaker, the setting decides: ask once a session, always, or never")
    func theSpeakerByPolicy() {
        #expect(Self.decide(Self.speaker, policy: .askEachSession) == .prompt(.speakerQuestion))
        #expect(Self.decide(Self.speaker, policy: .askEachSession, allowed: true) == .play(.speakerBar))
        #expect(Self.decide(Self.speaker, policy: .alwaysAllow) == .play(.speakerBar))
        // Never is never, even for a wearer who said yes earlier in the
        // session and then changed the setting.
        #expect(Self.decide(Self.speaker, policy: .never) == .prompt(.connectInControlCentre))
        #expect(Self.decide(Self.speaker, policy: .never, allowed: true) == .prompt(.connectInControlCentre))
    }

    @Test("the bar is shown once a session; after that the speaker goes straight to its chip")
    func theBarThenTheChip() {
        #expect(
            Self.decide(Self.speaker, policy: .askEachSession, allowed: true, announced: true)
                == .play(.speakerChip))
        #expect(Self.decide(Self.speaker, policy: .alwaysAllow, announced: true) == .play(.speakerChip))
        #expect(Self.decide(Self.speaker, policy: .alwaysAllow, announced: false) == .play(.speakerBar))
        // Having been shown the bar is not having said yes.
        #expect(
            Self.decide(Self.speaker, policy: .askEachSession, allowed: false, announced: true)
                == .prompt(.speakerQuestion))
    }

    /// Situation 5, in every cell that has a charger in it and no headphones.
    @Test("on the charger there is no speaker and no question, whatever the setting")
    func theCharger() {
        for policy in Policy.allCases {
            for allowed in [false, true] {
                for hasSpeaker in [false, true] {
                    #expect(
                        Self.decide(
                            Self.speaker, policy: policy, allowed: allowed, charging: true,
                            hasSpeaker: hasSpeaker) == .prompt(.noSpeakerWhileCharging))
                    #expect(
                        Self.decide(
                            Self.refused, policy: policy, allowed: allowed, charging: true,
                            hasSpeaker: hasSpeaker) == .prompt(.noSpeakerWhileCharging))
                }
            }
        }
    }

    /// Situation 3, and the one beside it the design did not draw.
    @Test("refused off the charger: a Watch that has never played aloud is told to connect headphones")
    func refusedOffTheCharger() {
        for policy in Policy.allCases {
            #expect(Self.decide(Self.refused, policy: policy) == .prompt(.connectHeadphones))
            // A Watch that has played from its speaker was not refused for
            // want of somewhere to play.
            #expect(Self.decide(Self.refused, policy: policy, hasSpeaker: true) == .prompt(.busy))
        }
    }

    @Test("given the audio and nowhere to send it is not a place to play")
    func activatedWithNoRoute() {
        let nowhere = SoundActivation(activated: true, route: .nowhere)
        #expect(Self.decide(nowhere) == .prompt(.connectHeadphones))
        #expect(Self.decide(nowhere, charging: true) == .prompt(.noSpeakerWhileCharging))
        // And a refusal that names a route is still a refusal.
        let refusedWithRoute = SoundActivation(activated: false, route: .speaker)
        #expect(Self.decide(refusedWithRoute, policy: .alwaysAllow) == .prompt(.connectHeadphones))
    }

    @Test("the audio is given back for every screen but the question")
    func whenTheAudioIsReleased() {
        #expect(!SoundDirector.Decision.play(.speakerChip).releasesAudio)
        #expect(!SoundDirector.Decision.play(.headphones(name: "x")).releasesAudio)
        #expect(!SoundDirector.Decision.prompt(.speakerQuestion).releasesAudio)
        #expect(SoundDirector.Decision.prompt(.connectInControlCentre).releasesAudio)
        #expect(SoundDirector.Decision.prompt(.connectHeadphones).releasesAudio)
        #expect(SoundDirector.Decision.prompt(.noSpeakerWhileCharging).releasesAudio)
        #expect(SoundDirector.Decision.prompt(.busy).releasesAudio)
    }

    @Test("a Watch is known to have a speaker once it has been given it, and not before")
    func learningTheSpeaker() {
        #expect(SoundDirector.provesSpeaker(Self.speaker))
        #expect(!SoundDirector.provesSpeaker(Self.headphones))
        #expect(!SoundDirector.provesSpeaker(Self.refused))
        #expect(!SoundDirector.provesSpeaker(SoundActivation(activated: false, route: .speaker)))
    }

    @Test("Choose headphones asks again where that can bring up the system's list, and says where to connect them where it cannot")
    func choosingHeadphones() {
        #expect(SoundDirector.headphonesChoice(from: .connectHeadphones) == .activateAgain)
        #expect(SoundDirector.headphonesChoice(from: .noSpeakerWhileCharging) == .activateAgain)
        #expect(SoundDirector.headphonesChoice(from: .busy) == .activateAgain)
        #expect(SoundDirector.headphonesChoice(from: .speakerQuestion) == .showControlCentre)
        #expect(SoundDirector.headphonesChoice(from: .connectInControlCentre) == .showControlCentre)
        #expect(SoundDirector.headphonesChoice(from: nil) == .showControlCentre)
    }

    @Test("the Sound list shows where the sound is going, and always offers headphones")
    func theSoundList() {
        #expect(
            SoundList.rows(route: .speaker, hasPlayedFromSpeaker: true)
                == [.speaker(isCurrent: true), .chooseHeadphones])
        #expect(
            SoundList.rows(route: .headphones(name: "AirPods Pro"), hasPlayedFromSpeaker: true)
                == [.headphones(name: "AirPods Pro"), .chooseHeadphones])
        // Nothing playing: the speaker is listed only on a Watch known to
        // have one, and with no tick.
        #expect(SoundList.rows(route: nil, hasPlayedFromSpeaker: true) == [.speaker(isCurrent: false), .chooseHeadphones])
        #expect(SoundList.rows(route: nil, hasPlayedFromSpeaker: false) == [.chooseHeadphones])
        #expect(SoundList.rows(route: .nowhere, hasPlayedFromSpeaker: false) == [.chooseHeadphones])
    }

    @Test("the volume bar shows from a change until two seconds after the last one")
    func theVolumeBar() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var bar = VolumeBar(level: 0.5)
        #expect(!bar.isVisible(at: start))
        // What the system reports with nobody turning anything is adopted
        // and not shown.
        bar.adopt(0.6)
        #expect(bar.level == 0.6)
        #expect(!bar.isVisible(at: start))
        bar.changed(to: 0.7, at: start)
        #expect(bar.isVisible(at: start))
        #expect(bar.isVisible(at: start + 1.9))
        #expect(!bar.isVisible(at: start + 2))
        // Each click starts the two seconds again.
        bar.changed(to: 0.8, at: start + 1.5)
        #expect(bar.isVisible(at: start + 3.4))
        #expect(!bar.isVisible(at: start + 3.5))
        // A report of the level it already has is not a click.
        bar.changed(to: 0.8, at: start + 10)
        #expect(!bar.isVisible(at: start + 10))
        bar.changed(to: 7, at: start + 20)
        #expect(bar.level == 1)
        bar.changed(to: .nan, at: start + 30)
        #expect(bar.level == 0)
    }
}
