import Foundation
import Testing

@testable import IssaWatchCore

/// Every string on the player, its sound screens and the complications.
///
/// The words are the design's and are quoted there; they are restated here on
/// their own account, so a word changed by accident in the code is a failed
/// test and not something found on a wrist. The numbers are the part with
/// rules: where a length is cut, how a clock is padded, what is said for less
/// than a minute.
@Suite("The Watch player's words and numbers")
struct WatchPlayerTextTests {
    @Test("a length is hours and two-digit minutes, or minutes alone")
    func durations() {
        #expect(WatchPlayerText.duration(4 * 3600 + 12 * 60) == "4h 12m")
        #expect(WatchPlayerText.duration(5 * 3600 + 2 * 60) == "5h 02m")
        #expect(WatchPlayerText.duration(9 * 3600 + 5 * 60 + 59) == "9h 05m")
        #expect(WatchPlayerText.duration(14 * 3600 + 22 * 60) == "14h 22m")
        #expect(WatchPlayerText.duration(42 * 60) == "42m")
        #expect(WatchPlayerText.duration(3600) == "1h 00m")
        #expect(WatchPlayerText.duration(60) == "1m")
        // Short of a minute and not nothing is a minute, never none.
        #expect(WatchPlayerText.duration(59) == "1m")
        #expect(WatchPlayerText.duration(0.4) == "1m")
        #expect(WatchPlayerText.duration(0) == "0m")
    }

    @Test("a length that is no number says nothing worse than none")
    func durationsThatAreNotNumbers() {
        for value in [Double.nan, .infinity, -.infinity, -30, 0, 1e300] {
            #expect(WatchPlayerText.duration(value) == "0m")
            #expect(WatchPlayerText.clock(value) == "0:00")
        }
    }

    @Test("time left is the length with the word after it")
    func timeLeft() {
        #expect(WatchPlayerText.left(4 * 3600 + 12 * 60) == "4h 12m left")
        #expect(WatchPlayerText.leftInBook(4 * 3600 + 12 * 60 + 30) == "4h 12m left in the book")
        #expect(WatchPlayerText.left(60) == "1m left")
        #expect(WatchPlayerText.left(59.9) == "1m left")
        #expect(WatchPlayerText.leftInBook(0) == "0m left in the book")
        #expect(WatchPlayerText.left(.nan) == "0m left")
    }

    @Test("a chapter's clocks read minutes and seconds, with a true minus on the one counting down")
    func clocks() {
        #expect(WatchPlayerText.clock(6 * 60 + 20) == "6:20")
        #expect(WatchPlayerText.clock(5) == "0:05")
        #expect(WatchPlayerText.clock(59.99) == "0:59")
        #expect(WatchPlayerText.clock(3600 + 6 * 60 + 20) == "1:06:20")
        #expect(WatchPlayerText.remainingClock(12 * 60 + 20) == "\u{2212}12:20")
        #expect(!WatchPlayerText.remainingClock(60).hasPrefix("-"))
    }

    @Test("dimmed, the same two clocks are said to the minute")
    func dimmedClocks() {
        #expect(WatchPlayerText.dimmedClock(6 * 60 + 20) == "6m")
        #expect(WatchPlayerText.dimmedClock(40) == "0m")
        #expect(WatchPlayerText.dimmedRemainingClock(40) == "\u{2212}1m")
        #expect(WatchPlayerText.dimmedRemainingClock(12 * 60 + 20) == "\u{2212}12m")
        #expect(WatchPlayerText.dimmedRemainingClock(6 * 3600 + 38 * 60) == "\u{2212}6h 38m")
    }

    @Test("a chapter is numbered in small caps, and titled only where the title adds something")
    func chapters() {
        #expect(WatchPlayerText.chapterLabel(number: 12) == "CHAPTER 12")
        #expect(WatchPlayerText.chapterLabel(number: 0) == "CHAPTER 1")
        #expect(WatchPlayerText.chapterTitle("The Ferry at Dusk", number: 12) == "The Ferry at Dusk")
        #expect(WatchPlayerText.chapterTitle("  Chapter 12 ", number: 12) == nil)
        #expect(WatchPlayerText.chapterTitle("chapter 12", number: 12) == nil)
        #expect(WatchPlayerText.chapterTitle("Chapter 12", number: 13) == "Chapter 12")
        #expect(WatchPlayerText.chapterTitle("OEBPS/text/ch12.xhtml", number: 12) == nil)
        #expect(WatchPlayerText.chapterTitle("ch12.xhtml", number: 12) == nil)
        #expect(WatchPlayerText.chapterTitle("", number: 1) == nil)
        #expect(WatchPlayerText.chapters(number: 12, of: 38) == "12 of 38")
    }

    /// Under "CHAPTER 1", a line reading "Chapter One" says nothing.
    @Test("a title that is only the chapter's number is no title, however the book writes numbers")
    func numbersAsTitles() {
        #expect(WatchPlayerText.chapterTitle("Chapter One", number: 1) == nil)
        #expect(WatchPlayerText.chapterTitle("CHAPTER TWENTY-ONE", number: 21) == nil)
        #expect(WatchPlayerText.chapterTitle("Chapter Twenty One", number: 21) == nil)
        #expect(WatchPlayerText.chapterTitle("One Hundred and Four", number: 104) == nil)
        #expect(WatchPlayerText.chapterTitle("Chapter XII", number: 12) == nil)
        #expect(WatchPlayerText.chapterTitle("xiv.", number: 14) == nil)
        #expect(WatchPlayerText.chapterTitle("12", number: 12) == nil)
        #expect(WatchPlayerText.chapterTitle("Chapter 12:", number: 12) == nil)
        #expect(WatchPlayerText.chapterTitle("Thirty", number: 30) == nil)
        // Another chapter's number is news, and so is anything after it.
        #expect(WatchPlayerText.chapterTitle("Chapter One", number: 2) == "Chapter One")
        #expect(WatchPlayerText.chapterTitle("Chapter Two", number: 3) == "Chapter Two")
        #expect(WatchPlayerText.chapterTitle("One Summer", number: 1) == "One Summer")
        #expect(WatchPlayerText.chapterTitle("Chapter 12: The Ferry", number: 12) == "Chapter 12: The Ferry")
        #expect(WatchPlayerText.chapterTitle("I", number: 2) == "I")
        #expect(WatchPlayerText.chapterTitle("Chapter", number: 3) == "Chapter")
    }

    @Test("a speed shows as many decimals as it has, and never fewer than one")
    func speeds() {
        #expect(WatchPlayerText.speed(1) == "1.0×")
        #expect(WatchPlayerText.speed(0.75) == "0.75×")
        #expect(WatchPlayerText.speed(1.25) == "1.25×")
        #expect(WatchPlayerText.speed(1.5) == "1.5×")
        #expect(WatchPlayerText.speed(3) == "3.0×")
        #expect(WatchPlayerText.speed(.nan) == "1.0×")
    }

    @Test("the More page's rows")
    func moreRows() {
        #expect(WatchPlayerText.speedTitle == "Speed")
        #expect(WatchPlayerText.chaptersTitle == "Chapters")
        #expect(WatchPlayerText.sleepTimerTitle == "Sleep timer")
        #expect(WatchPlayerText.sleepTimerOff == "Off")
        #expect(WatchPlayerText.addBookmark == "Add bookmark")
        #expect(WatchPlayerText.playOnPhone == "Play on iPhone")
        #expect(WatchPlayerText.nowPlayingTitle == "Now Playing")
        #expect(WatchPlayerText.moreTitle == "More")
    }

    @Test("the sound screens say what the design says")
    func sound() {
        #expect(WatchPlayerText.watchSpeaker == "Watch speaker")
        #expect(WatchPlayerText.usesMoreBattery == "Uses more battery")
        #expect(WatchPlayerText.change == "Change")
        #expect(WatchPlayerText.soundTitle == "Sound")
        #expect(WatchPlayerText.speakerQuestion == "Play on the Watch speaker?")
        #expect(WatchPlayerText.speakerQuestionBody == "It uses noticeably more battery.")
        #expect(WatchPlayerText.playOnSpeaker == "Play on speaker")
        #expect(WatchPlayerText.chooseHeadphones == "Choose headphones")
        #expect(WatchPlayerText.connectHeadphones == "Connect headphones")
        #expect(
            WatchPlayerText.connectHeadphonesBody
                == "Open Control Centre, tap AirPlay and choose your headphones. The book starts when they connect.")
        #expect(
            WatchPlayerText.connectInControlCentre
                == "Open Control Centre, tap AirPlay and choose your headphones. The book starts when they connect.")
        #expect(WatchPlayerText.tryAgain == "Try again")
        #expect(WatchPlayerText.noSpeakerWhileCharging == "No speaker while charging")
        #expect(WatchPlayerText.noSpeakerWhileChargingBody == "Connect headphones to listen.")
        #expect(WatchPlayerText.paused == "Paused")
        #expect(WatchPlayerText.disconnected("AirPods Pro") == "AirPods Pro disconnected")
        #expect(WatchPlayerText.disconnected(nil) == "Headphones disconnected")
        #expect(WatchPlayerText.disconnected("  ") == "Headphones disconnected")
    }

    @Test("a place is named by how far into the book it is")
    func places() {
        #expect(WatchPlayerText.pickedUpFromPhone == "Picked up from iPhone")
        #expect(WatchPlayerText.pickedUpFromAnotherDevice == "Picked up from another device")
        #expect(WatchPlayerText.backTo(place: 4 * 3600 + 12 * 60) == "Back to 4h 12m")
        #expect(WatchPlayerText.playingOnPhone == "Playing on iPhone")
        #expect(WatchPlayerText.readyOnPhone == "Ready on iPhone")
        #expect(WatchPlayerText.handedOff(from: 5 * 3600 + 2 * 60) == "From 5h 02m. The Watch has stopped.")
        #expect(WatchPlayerText.backToWatch == "Back to Watch")
        #expect(WatchPlayerText.bookmarkAdded == "Bookmark added")
        #expect(
            WatchPlayerText.bookmarkAddedBody(place: 5 * 3600 + 2 * 60, chapterNumber: 15)
                == "5h 02m, Chapter 15. It will show on your iPhone too.")
        #expect(
            WatchPlayerText.bookmarkAddedBody(place: 125, chapterNumber: nil)
                == "2m. It will show on your iPhone too.")
        #expect(
            WatchPlayerText.bookmarkAddedBody(place: 0, chapterNumber: 1)
                == "0m, Chapter 1. It will show on your iPhone too.")
    }

    @Test("a watch face's one line drops the title's article, and the time left when there is none")
    func glances() {
        #expect(WatchPlayerText.continueLabel == "CONTINUE")
        #expect(WatchPlayerText.percent(0.43) == "43%")
        #expect(
            WatchPlayerText.inline(title: "The Salt Road", remaining: 4 * 3600 + 12 * 60)
                == "Salt Road · 4h 12m left")
        #expect(WatchPlayerText.inline(title: "Dracula", remaining: nil) == "Dracula")
        #expect(WatchPlayerText.inline(title: "A Room with a View", remaining: 0) == "Room with a View")
        #expect(WatchPlayerText.shortTitle("An Ideal Husband") == "Ideal Husband")
        #expect(WatchPlayerText.shortTitle("Theatre") == "Theatre")
        #expect(WatchPlayerText.shortTitle("The") == "The")
        #expect(WatchPlayerText.shortTitle("the time machine") == "time machine")
    }
}
