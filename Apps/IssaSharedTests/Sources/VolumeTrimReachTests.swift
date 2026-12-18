import Foundation
import IssaPlayback
import Testing

@testable import IssaReader_iOS

/// The half of the volume slider that cannot be delivered, and used to say so
/// to nobody.
///
/// `AVPlayer.volume` is documented 0…1, so with no `MTAudioProcessingTap` on
/// the item `AudioPlayer.applyPlayerVolume` computes `volume * min(gain, 1)`:
/// the quieter half arrives and everything right of "as recorded" plays at the
/// recorded level. The arithmetic is right — there is nowhere else for the
/// level to come from — but it was silent, so a reader dragging to the top
/// heard nothing change and had no way to tell that from a broken control. On
/// the percentage scale this replaced the silent loss was 3.5 dB; with the
/// +8 dB top rung it is 8 dB.
///
/// Three states and not two, which is the part worth pinning: nil is "nothing
/// loaded yet", and captioning that would put the warning under every book for
/// the moment before its tracks resolve.
@Suite("Telling a reader their book cannot be made louder")
struct VolumeTrimReachTests {
    @Test("only a player that has answered no says no", arguments: [
        (nil as Bool?, true), (true as Bool?, true), (false as Bool?, false),
    ])
    func canBeLouder(carriesGain: Bool?, expected: Bool) {
        #expect(VolumeTrimReach.canBeLouder(carriesGain: carriesGain) == expected)
    }

    @Test("the caption appears for that one state and no other")
    func captionOnlyWhereItIsTrue() {
        #expect(VolumeTrimReach.caption(carriesGain: nil) == nil)
        #expect(VolumeTrimReach.caption(carriesGain: true) == nil)
        let caption = VolumeTrimReach.caption(carriesGain: false)
        #expect(caption != nil)
        #expect(caption?.contains("quieter") == true)
    }

    /// VoiceOver has no caption to fall back on — the line under the slider is
    /// hidden from it — so the value carries the warning, and only where the
    /// level is actually asking for more than can be delivered.
    @Test("the spoken value warns above as-recorded and stays quiet at or below it")
    func spokenValue() {
        #expect(VolumeTrimReach.spoken(3, carriesGain: true) == "3 decibels louder")
        #expect(VolumeTrimReach.spoken(3, carriesGain: nil) == "3 decibels louder")
        #expect(VolumeTrimReach.spoken(3, carriesGain: false)
            == "3 decibels louder, but this book can only be made quieter")
        #expect(VolumeTrimReach.spoken(1, carriesGain: false)
            == "1 decibel louder, but this book can only be made quieter")
        // Nothing is being lost at or below the recorded level, and a warning
        // there would be noise on every step of the working half.
        #expect(VolumeTrimReach.spoken(0, carriesGain: false) == "as recorded")
        #expect(VolumeTrimReach.spoken(-6, carriesGain: false) == "6 decibels quieter")
        // Through the clamp, so a stored level off the end is judged by the
        // rung it will actually play at.
        #expect(VolumeTrimReach.spoken(Int.max, carriesGain: false)
            == "8 decibels louder, but this book can only be made quieter")
        #expect(VolumeTrimReach.spoken(Int.min, carriesGain: false) == "8 decibels quieter")
    }

    /// A third thing the row can have to say, and not the stream's: the book
    /// can be made louder, and for now is not being, because the player found
    /// the stage that makes it louder passing on silence and took it off
    /// (`AudioPlayer.boostStoodDown`). It ends by itself, so it says so, and it
    /// must not tell the owner of a downloaded book that it is being streamed.
    @Test("a boost the player has stood down has its own line, and a stream keeps the stream's")
    func stoodDownCaption() throws {
        #expect(VolumeTrimReach.caption(carriesGain: true, stoodDown: false) == nil)
        #expect(VolumeTrimReach.caption(carriesGain: nil, stoodDown: false) == nil)

        let stoodDown = try #require(VolumeTrimReach.caption(carriesGain: true, stoodDown: true))
        #expect(stoodDown.contains("no louder than it was recorded"))
        #expect(stoodDown.contains("tried again"))
        #expect(!stoodDown.contains("streamed"), "a downloaded book was told it is being streamed")
        #expect(VolumeTrimReach.caption(carriesGain: nil, stoodDown: true) == stoodDown)

        // A stream is a stream whatever else is true of it.
        #expect(VolumeTrimReach.caption(carriesGain: false, stoodDown: true)
            == VolumeTrimReach.caption(carriesGain: false))
        #expect(!VolumeTrimReach.canBeLouder(carriesGain: true, stoodDown: true))
    }

    @Test("the spoken value says a stood-down boost is not being heard, above as-recorded only")
    func stoodDownSpokenValue() {
        #expect(VolumeTrimReach.spoken(3, carriesGain: true, stoodDown: true)
            == "3 decibels louder, but this book is playing no louder than it was recorded for now")
        #expect(VolumeTrimReach.spoken(0, carriesGain: true, stoodDown: true) == "as recorded")
        #expect(VolumeTrimReach.spoken(-6, carriesGain: true, stoodDown: true) == "6 decibels quieter")
        #expect(VolumeTrimReach.spoken(3, carriesGain: false, stoodDown: true)
            == "3 decibels louder, but this book can only be made quieter")
        #expect(VolumeTrimReach.spoken(3, carriesGain: true, stoodDown: false) == "3 decibels louder")
    }

    /// Every rung, so the warning cannot be attached to the wrong half of the
    /// ladder by a stray comparison.
    @Test("the warning is on exactly the rungs that cannot be heard")
    func everyRung() {
        for level in VolumeTrim.ladder {
            let spoken = VolumeTrimReach.spoken(level, carriesGain: false)
            let warns = spoken.contains("can only be made quieter")
            #expect(warns == (level > 0), "\(level) dB spoke as \(spoken)")
            #expect(VolumeTrimReach.spoken(level, carriesGain: true) == VolumeTrim.spoken(level))
        }
    }
}
