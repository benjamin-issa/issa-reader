import Foundation
import Testing

@testable import IssaWatchCore

/// A moment, in whole seconds since 1970, for a change to be stamped with.
private func moment(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

@Suite("Watch Settings: the defaults")
struct WatchSettingsDefaultsTests {
    /// The defaults the design names, one by one.
    @Test("a new document holds the defaults the design names")
    func defaults() {
        let settings = WatchSettings()
        // Keep my current book on the Watch: Off.
        #expect(settings.keepCurrentBook.value == false)
        // Remove finished books: On.
        #expect(settings.clearFinished.value == true)
        // Keep at most: 2 GB.
        #expect(settings.keepAtMostBytes.value == 2_000_000_000)
        // Watch speaker: Ask each session.
        #expect(settings.speakerPolicy.value == .askEachSession)
        // Double tap and Action button: Play / pause.
        #expect(settings.doubleTap.value == .playPause)
        #expect(settings.actionButton.value == .playPause)
        // Offer to continue on iPhone: Off.
        #expect(settings.offerContinueOnPhone.value == false)
        // Sync history: kept, and never cleared.
        #expect(settings.keepsHistory.value == true)
        #expect(settings.historyClearedAt.value == 0)
        // Playback speed: 1.0×.
        #expect(settings.playbackSpeed.value == 1.0)
    }

    @Test("a default is nobody's change, and loses to any")
    func defaultsAreUnchanged() {
        let settings = WatchSettings()
        #expect(settings.playbackSpeed.modifiedAt == 0)
        #expect(settings.playbackSpeed.origin == .standard)
        var changed = WatchSettings()
        changed.set(\.clearFinished, to: false, at: moment(1), on: .watch)
        #expect(settings.merged(with: changed).clearFinished.value == false)
        #expect(changed.merged(with: settings).clearFinished.value == false)
    }

    @Test("two devices that have changed nothing hold the same document")
    func untouchedDocumentsAgree() {
        #expect(WatchSettings() == WatchSettings())
        let receipt = WatchSettings().receiving(WatchSettings())
        #expect(!receipt.changed)
        #expect(!receipt.reply)
    }
}

@Suite("Watch Settings: changing one")
struct WatchSettingsChangeTests {
    @Test("a change is stamped with when and where")
    func stamped() {
        var settings = WatchSettings()
        settings.set(\.speakerPolicy, to: .alwaysAllow, at: moment(1_796_400_000.25), on: .phone)
        #expect(settings.speakerPolicy.value == .alwaysAllow)
        #expect(settings.speakerPolicy.modifiedAt == 1_796_400_000_250)
        #expect(settings.speakerPolicy.origin == .phone)
        // And nothing else moved.
        var expected = WatchSettings()
        expected.speakerPolicy = settings.speakerPolicy
        #expect(settings == expected)
    }

    @Test("setting a value to what it already is changes nothing")
    func sameValueIsNoChange() {
        var settings = WatchSettings()
        settings.set(\.clearFinished, to: true, at: moment(50), on: .watch)
        #expect(settings == WatchSettings())
        settings.set(\.playbackSpeed, to: 1.5, at: moment(60), on: .watch)
        let once = settings
        settings.set(\.playbackSpeed, to: 1.5, at: moment(70), on: .phone)
        #expect(settings == once)
    }

    /// The Watch's clock is behind the iPhone's. The wearer changes, on the
    /// Watch, a setting the iPhone changed "later": the change has to stand,
    /// here and after the next merge, or the switch springs back.
    @Test("a change made over a later-stamped value still stands")
    func aSlowClockStillWins() {
        var phone = WatchSettings()
        phone.set(\.clearFinished, to: false, at: moment(1_000), on: .phone)
        var watch = WatchSettings().merged(with: phone)
        watch.set(\.clearFinished, to: true, at: moment(400), on: .watch)
        #expect(watch.clearFinished.value == true)
        #expect(watch.clearFinished.modifiedAt == 1_000_001)
        #expect(phone.merged(with: watch).clearFinished.value == true)
    }

    @Test("a speed off the ladder is brought onto it")
    func speedIsClamped() {
        var settings = WatchSettings()
        settings.set(\.playbackSpeed, to: 9, at: moment(1), on: .watch)
        #expect(settings.playbackSpeed.value == 3.0)
        settings.set(\.playbackSpeed, to: .nan, at: moment(2), on: .watch)
        #expect(settings.playbackSpeed.value == 1.0)
        settings.set(\.keepAtMostBytes, to: -5, at: moment(3), on: .watch)
        #expect(settings.keepAtMostBytes.value == 0)
    }
}

@Suite("Watch Settings: two copies meeting")
struct WatchSettingsMergeTests {
    /// Three documents that disagree in every way two can: changes to
    /// different settings, to the same setting at different times, and to the
    /// same setting at the same instant on different devices.
    static var documents: [WatchSettings] {
        var a = WatchSettings()
        a.set(\.playbackSpeed, to: 1.5, at: moment(100), on: .watch)
        a.set(\.clearFinished, to: false, at: moment(300), on: .watch)
        a.set(\.doubleTap, to: .bookmark, at: moment(500), on: .watch)
        var b = WatchSettings()
        b.set(\.playbackSpeed, to: 2.0, at: moment(200), on: .phone)
        b.set(\.keepAtMostBytes, to: 4_000_000_000, at: moment(250), on: .phone)
        b.set(\.doubleTap, to: .bookmark, at: moment(500), on: .phone)
        var c = WatchSettings()
        c.set(\.speakerPolicy, to: .never, at: moment(50), on: .phone)
        c.set(\.clearFinished, to: false, at: moment(350), on: .phone)
        c.set(\.playbackSpeed, to: 1.25, at: moment(200), on: .watch)
        c.set(\.keepsHistory, to: false, at: moment(60), on: .phone)
        c.set(\.historyClearedAt, to: 70_000, at: moment(70), on: .phone)
        return [a, b, c, WatchSettings()]
    }

    @Test("the later change to a setting stands, setting by setting")
    func latestWinsPerSetting() {
        let merged = Self.documents[0].merged(with: Self.documents[1])
        // The iPhone changed the speed later; the Watch alone changed the
        // other two, and the iPhone alone the cap.
        #expect(merged.playbackSpeed.value == 2.0)
        #expect(merged.playbackSpeed.origin == .phone)
        #expect(merged.clearFinished.value == false)
        #expect(merged.keepAtMostBytes.value == 4_000_000_000)
        #expect(merged.speakerPolicy == WatchSettings().speakerPolicy)
    }

    @Test("it does not matter which copy is asked")
    func commutative() {
        for lhs in Self.documents {
            for rhs in Self.documents {
                #expect(lhs.merged(with: rhs) == rhs.merged(with: lhs))
            }
        }
    }

    @Test("merging the same copy again changes nothing")
    func idempotent() {
        for lhs in Self.documents {
            #expect(lhs.merged(with: lhs) == lhs)
            for rhs in Self.documents {
                let once = lhs.merged(with: rhs)
                #expect(once.merged(with: rhs) == once)
                #expect(once.merged(with: lhs) == once)
            }
        }
    }

    @Test("nor does the order three copies meet in")
    func associative() {
        let documents = Self.documents
        for a in documents {
            for b in documents {
                for c in documents {
                    #expect(a.merged(with: b).merged(with: c) == a.merged(with: b.merged(with: c)))
                }
            }
        }
    }

    @Test("at the same instant the iPhone's change stands, on both devices")
    func deviceTieBreak() {
        var watch = WatchSettings()
        watch.set(\.speakerPolicy, to: .alwaysAllow, at: moment(700), on: .watch)
        var phone = WatchSettings()
        phone.set(\.speakerPolicy, to: .never, at: moment(700), on: .phone)
        #expect(watch.speakerPolicy.modifiedAt == phone.speakerPolicy.modifiedAt)
        #expect(watch.merged(with: phone).speakerPolicy.value == .never)
        #expect(phone.merged(with: watch).speakerPolicy.value == .never)
        #expect(watch.merged(with: phone).speakerPolicy.origin == .phone)
    }

    /// No device writes this, but a copy could claim it, and the two devices
    /// must still end up agreeing.
    @Test("the same instant on the same device is settled by the value, the same way round")
    func valueTieBreak() {
        typealias Field = WatchSettings.Field
        let slower = Field(value: 1.25, modifiedAt: 9, origin: .watch)
        let faster = Field(value: 1.75, modifiedAt: 9, origin: .watch)
        #expect(slower.merged(with: faster) == faster)
        #expect(faster.merged(with: slower) == faster)
        let off = Field(value: false, modifiedAt: 9, origin: .phone)
        let on = Field(value: true, modifiedAt: 9, origin: .phone)
        #expect(off.merged(with: on) == on)
        #expect(on.merged(with: off) == on)
        let bookmark = Field(value: WatchSettings.ButtonAction.bookmark, modifiedAt: 9, origin: .phone)
        let playPause = Field(value: WatchSettings.ButtonAction.playPause, modifiedAt: 9, origin: .phone)
        #expect(bookmark.merged(with: playPause) == playPause.merged(with: bookmark))
    }
}

@Suite("Watch Settings: a copy arriving")
struct WatchSettingsReceiptTests {
    @Test("a copy that says what is already held is neither saved nor answered")
    func nothingNewIsNotResent() {
        for document in WatchSettingsMergeTests.documents {
            let receipt = document.receiving(document)
            #expect(receipt.settings == document)
            #expect(!receipt.changed)
            #expect(!receipt.reply)
        }
    }

    @Test("a copy that is ahead is taken, and not answered")
    func aheadIsTaken() {
        let mine = WatchSettings()
        var theirs = WatchSettings()
        theirs.set(\.keepCurrentBook, to: true, at: moment(10), on: .phone)
        let receipt = mine.receiving(theirs)
        #expect(receipt.settings == theirs)
        #expect(receipt.changed)
        #expect(!receipt.reply)
    }

    @Test("a copy that is behind changes nothing here, and is answered")
    func behindIsAnswered() {
        var mine = WatchSettings()
        mine.set(\.keepCurrentBook, to: true, at: moment(10), on: .watch)
        let receipt = mine.receiving(WatchSettings())
        #expect(receipt.settings == mine)
        #expect(!receipt.changed)
        #expect(receipt.reply)
    }

    @Test("copies that each hold a change the other lacks are both brought up")
    func bothWays() {
        let documents = WatchSettingsMergeTests.documents
        let receipt = documents[0].receiving(documents[1])
        #expect(receipt.changed)
        #expect(receipt.reply)
        #expect(receipt.settings == documents[0].merged(with: documents[1]))
    }

    /// The whole exchange, as the two devices would have it: each sends its
    /// document when told to, until neither has anything to say. It has to
    /// stop, and they have to agree when it does.
    @Test("two devices that disagree settle in at most two sends, holding the same thing")
    func theExchangeEnds() {
        let documents = WatchSettingsMergeTests.documents
        for start in documents {
            for other in documents {
                var watch = start
                var phone = other
                // The Watch speaks first: its context reaches the iPhone.
                var sends = 1
                var toPhone: WatchSettings? = watch
                var toWatch: WatchSettings?
                while toPhone != nil || toWatch != nil {
                    if let arriving = toPhone {
                        toPhone = nil
                        let receipt = phone.receiving(arriving)
                        phone = receipt.settings
                        if receipt.reply { toWatch = phone; sends += 1 }
                    }
                    if let arriving = toWatch {
                        toWatch = nil
                        let receipt = watch.receiving(arriving)
                        watch = receipt.settings
                        if receipt.reply { toPhone = watch; sends += 1 }
                    }
                    #expect(sends <= 2, "the devices went on telling each other what they both knew")
                    if sends > 2 { break }
                }
                #expect(watch == phone)
                #expect(watch == start.merged(with: other))
            }
        }
    }
}

@Suite("Watch Settings: as a property list")
struct WatchSettingsPropertyListTests {
    @Test("a document comes back the same after crossing the link")
    func roundTrips() throws {
        for document in WatchSettingsMergeTests.documents + [LinkSamples.settings] {
            #expect(WatchSettings(propertyList: try crossed(document.propertyList)) == document)
        }
    }

    @Test("each setting is written as value, modifiedAt and origin")
    func shape() throws {
        let plist = LinkSamples.settings.propertyList
        #expect(Set(plist.keys) == [
            "playbackSpeed", "speakerPolicy", "clearFinished", "keepAtMostBytes",
            "doubleTap", "actionButton", "keepCurrentBook", "offerContinueOnPhone",
        ])
        let speed = try #require(plist["playbackSpeed"] as? [String: Any])
        #expect(Set(speed.keys) == ["value", "modifiedAt", "origin"])
        #expect(speed["value"] as? Double == 1.5)
        #expect((speed["modifiedAt"] as? NSNumber)?.int64Value == 1_796_400_000_000)
        #expect(speed["origin"] as? String == "watch")
        let untouched = try #require(plist["actionButton"] as? [String: Any])
        #expect(untouched["origin"] as? String == "default")
        #expect(untouched["value"] as? String == "playPause")
    }

    @Test("sync history's settings are written once somebody has changed them")
    func historyIsWrittenWhenChanged() throws {
        let plist = try #require(LinkSamples.phoneContextHistory.settings).propertyList
        #expect(Set(plist.keys).subtracting(LinkSamples.settings.propertyList.keys) == ["keepsHistory", "historyClearedAt"])
        #expect((plist["keepsHistory"] as? [String: Any])?["value"] as? Bool == false)
        #expect((plist["historyClearedAt"] as? [String: Any])?["value"] as? Int == 1_796_400_700_000)
    }

    @Test("a setting this version has never heard of is ignored")
    func unknownSettingsAreIgnored() throws {
        var plist = try crossed(LinkSamples.settings.propertyList)
        plist["hapticStrength"] = ["value": 3, "modifiedAt": 99, "origin": "phone"] as [String: Any]
        #expect(WatchSettings(propertyList: plist) == LinkSamples.settings)
    }

    /// A choice a later version added, or a copy damaged on the way: that one
    /// setting reads as an unchanged default, which loses to whatever this
    /// device holds, and the rest of the document is taken as usual.
    @Test("a setting that cannot be read falls back to its default, and takes nothing with it")
    func unreadableSettingsFallBack() throws {
        var plist = try crossed(LinkSamples.settings.propertyList)
        plist["speakerPolicy"] = ["value": "headphonesOnly", "modifiedAt": 99, "origin": "phone"] as [String: Any]
        plist["clearFinished"] = ["value": 1, "modifiedAt": 99, "origin": "phone"] as [String: Any]
        plist["doubleTap"] = ["value": "bookmark", "modifiedAt": -4, "origin": "watch"] as [String: Any]
        plist["keepCurrentBook"] = ["value": true, "modifiedAt": 99, "origin": "tablet"] as [String: Any]
        plist["keepAtMostBytes"] = "2 GB"
        plist.removeValue(forKey: "offerContinueOnPhone")
        let read = WatchSettings(propertyList: plist)
        let defaults = WatchSettings()
        #expect(read.speakerPolicy == defaults.speakerPolicy)
        #expect(read.clearFinished == defaults.clearFinished)
        #expect(read.doubleTap == defaults.doubleTap)
        #expect(read.keepCurrentBook == defaults.keepCurrentBook)
        #expect(read.keepAtMostBytes == defaults.keepAtMostBytes)
        #expect(read.offerContinueOnPhone == defaults.offerContinueOnPhone)
        // The one setting left readable still came through.
        #expect(read.playbackSpeed == LinkSamples.settings.playbackSpeed)
        // And held against a device's own copy, the unreadable ones lose.
        #expect(LinkSamples.settings.merged(with: read) == LinkSamples.settings)
    }

    @Test("an empty document is the defaults")
    func emptyIsDefaults() {
        #expect(WatchSettings(propertyList: [:]) == WatchSettings())
    }

    @Test("a speed from a wider ladder is read as the nearest this one plays")
    func speedIsClampedOnTheWayIn() {
        let plist: [String: Any] = ["playbackSpeed": ["value": 4.5, "modifiedAt": 10, "origin": "phone"] as [String: Any]]
        #expect(WatchSettings(propertyList: plist).playbackSpeed.value == 3.0)
    }
}
