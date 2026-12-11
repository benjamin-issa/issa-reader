import Foundation
import Testing

@testable import IssaCore

/// What the reader offers about the read-along of a book open as its ebook.
///
/// Every case is drawn by views with no tests of their own, and the order the
/// cases are decided in is what goes wrong quietly: a row that offers to
/// download what is already arriving, or a ring left drawn over a failure.
@Suite("The reader's read-along offer")
struct ReadAlongOfferTests {
    /// 312 MB as the file formatter counts it, the size the design is drawn with.
    private static let size = 312_000_000

    private func book(
        readaloud: (aligned: Bool, filepath: String?, missing: Bool?, size: Int?)? = (true, "r.epub", nil, size),
        ebook: Bool = true,
    ) -> Book {
        var json: [String: Any] = [
            "uuid": "u", "title": "The Time Machine",
            "authors": [], "narrators": [], "creators": [], "series": [],
            "collections": [], "identifiers": [], "tags": [],
        ]
        if ebook { json["ebook"] = ["uuid": "e", "identifiers": []] }
        if let readaloud {
            var edition: [String: Any] = [
                "uuid": "r", "identifiers": [],
                "status": readaloud.aligned ? "ALIGNED" : "PROCESSING",
            ]
            if let path = readaloud.filepath { edition["filepath"] = path }
            if let missing = readaloud.missing { edition["missing"] = missing }
            if let size = readaloud.size { edition["fileSize"] = size }
            json["readaloud"] = edition
        }
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(Book.self, from: data)
    }

    private func offer(
        _ subject: Book? = nil,
        isLocal: Bool = false,
        opened: BookContentService.Format? = .ebook,
        onDevice: Bool = false,
        state: DownloadManager.State? = nil,
        refusal: String? = nil,
    ) -> ReadAlongOffer {
        ReadAlongOffer.resolve(
            book: subject ?? book(), isLocal: isLocal, opened: opened,
            readaloudOnDevice: onDevice, state: state, refusal: refusal)
    }

    // MARK: - Whether there is anything to offer

    @Test("an ebook open over an aligned read-along on the server is offered the download, with its size")
    func availableWithSize() {
        #expect(offer() == .available(bytes: Self.size))
    }

    @Test("a size the server did not give, or gave as nothing, is unknown")
    func unknownSize() {
        #expect(offer(book(readaloud: (true, "r.epub", nil, nil))) == .available(bytes: nil))
        #expect(offer(book(readaloud: (true, "r.epub", nil, 0))) == .available(bytes: nil))
    }

    @Test("a book opened as its read-along has nothing to offer")
    func readalongOpenHasNoOffer() {
        #expect(offer(opened: .readaloud) == .none)
        #expect(offer(opened: .readaloud, onDevice: true) == .none)
        #expect(offer(opened: .readaloud, state: .downloading(
            fractionCompleted: 0.4, bytesWritten: 4, totalBytes: 10)) == .none)
    }

    @Test("a book not yet open has nothing to offer")
    func unopenedHasNoOffer() {
        #expect(offer(opened: nil) == .none)
    }

    @Test("a book from the reader's own files has nothing to offer")
    func localBookHasNoOffer() {
        #expect(offer(isLocal: true) == .none)
        #expect(offer(isLocal: true, onDevice: true) == .none)
    }

    @Test("a book with no read-along has nothing to offer")
    func noReadalongNoOffer() {
        #expect(offer(book(readaloud: nil)) == .none)
        // Not even with a stray file under its name.
        #expect(offer(book(readaloud: nil), onDevice: true) == .none)
    }

    /// The read-along Read would not have fetched either: the same megabytes,
    /// and no voice at the end of them.
    @Test("a read-along the server cannot usefully serve is not offered")
    func unusableReadalongIsNotOffered() {
        #expect(offer(book(readaloud: (false, "r.epub", nil, Self.size))) == .none, "still being aligned")
        #expect(offer(book(readaloud: (true, nil, nil, Self.size))) == .none, "no file behind the row")
        #expect(offer(book(readaloud: (true, "r.epub", true, Self.size))) == .none, "lost")
    }

    // MARK: - Order

    @Test("on the device with the ebook open, it is ready to switch to")
    func readyWhenOnDevice() {
        #expect(offer(onDevice: true) == .ready)
        #expect(offer(onDevice: true, state: .finished) == .ready)
    }

    /// The copy here opens whatever the server has since done with its own.
    @Test("a read-along on the device is ready even while the server redoes its copy")
    func readyOutlivesARealignment() {
        #expect(offer(book(readaloud: (false, "r.epub", nil, Self.size)), onDevice: true) == .ready)
    }

    /// The ordering that matters most: a finished state whose file is gone is
    /// a download again, and a failure over a file that is here is not one.
    @Test("a finished transfer whose file has gone is a download again, and a failure over a file is ready")
    func stateAndDiskDisagree() {
        #expect(offer(state: .finished) == .available(bytes: Self.size))
        #expect(offer(onDevice: true, state: .failed("The server returned 500.")) == .ready)
    }

    @Test("a transfer in flight is said first, whatever else is true")
    func transferInFlightComesFirst() {
        let running = DownloadManager.State.downloading(
            fractionCompleted: 0.42, bytesWritten: 131_040_000, totalBytes: 312_000_000)
        let expected = ReadAlongOffer.downloading(
            fraction: 0.42, bytesWritten: 131_040_000, totalBytes: 312_000_000)
        #expect(offer(state: running) == expected)
        #expect(offer(onDevice: true, state: running) == expected, "a re-download over an older copy")
        #expect(offer(state: running, refusal: "Waiting for Wi-Fi to download this.") == expected)
        #expect(offer(book(readaloud: (false, "r.epub", nil, Self.size)), state: running) == expected)
    }

    @Test("a download asked for and not yet started is arriving, with nothing written")
    func queuedIsDownloading() {
        #expect(offer(state: .queued)
            == .downloading(fraction: 0, bytesWritten: 0, totalBytes: 312_000_000))
        #expect(offer(book(readaloud: (true, "r.epub", nil, nil)), state: .queued)
            == .downloading(fraction: 0, bytesWritten: 0, totalBytes: 0))
    }

    /// A response with no Content-Length still has the catalogue's size to be
    /// measured against, so the ring has somewhere to go.
    @Test("a transfer that does not say its length is measured against the server's size")
    func lengthFromTheCatalogue() {
        let blind = DownloadManager.State.downloading(
            fractionCompleted: 0, bytesWritten: 156_000_000, totalBytes: -1)
        #expect(offer(state: blind)
            == .downloading(fraction: 0.5, bytesWritten: 156_000_000, totalBytes: 312_000_000))
        // Past the stated size, a full ring and not more.
        let over = DownloadManager.State.downloading(
            fractionCompleted: 0, bytesWritten: 400_000_000, totalBytes: 0)
        #expect(offer(state: over).ringFraction == 1)
        // And with no size anywhere, no fraction is invented.
        #expect(offer(book(readaloud: (true, "r.epub", nil, nil)), state: blind)
            == .downloading(fraction: 0, bytesWritten: 156_000_000, totalBytes: 0))
    }

    @Test("a refusal by the Wi-Fi rule is waiting, and is newer than a paused or failed state")
    func refusalIsWaiting() {
        let sentence = "Waiting for Wi-Fi to download this."
        #expect(offer(refusal: sentence) == .waitingForWiFi(sentence, bytes: Self.size))
        #expect(offer(state: .paused(fractionCompleted: 0.3), refusal: sentence)
            == .waitingForWiFi(sentence, bytes: Self.size))
        #expect(offer(state: .failed("x"), refusal: sentence)
            == .waitingForWiFi(sentence, bytes: Self.size))
    }

    @Test("a paused transfer and a failed one are each their own case")
    func pausedAndFailed() {
        #expect(offer(state: .paused(fractionCompleted: 0.42)) == .paused(fraction: 0.42, bytes: Self.size))
        #expect(offer(state: .failed("The server returned 500."))
            == .failed(reason: "The server returned 500.", bytes: Self.size))
    }

    // MARK: - The menu row

    @Test("not yet downloaded: Download Read-Along, with the size under it")
    func rowWhenAvailable() {
        let subject = offer()
        #expect(subject.menuTitle == "Download Read-Along")
        #expect(subject.menuSubtitle == "312 MB")
        #expect(subject.intent == .download)
        #expect(subject.ringFraction == nil)
        #expect(subject.spokenProgress == nil)
        // No size, no second line.
        #expect(ReadAlongOffer.available(bytes: nil).menuSubtitle == nil)
    }

    @Test("downloading: Cancel Download, with how far it has got under it")
    func rowWhenDownloading() {
        let subject = ReadAlongOffer.downloading(
            fraction: 0.42, bytesWritten: 131_040_000, totalBytes: 312_000_000)
        #expect(subject.menuTitle == "Cancel Download")
        #expect(subject.menuSubtitle == "Read-along · 42% of 312 MB")
        #expect(subject.intent == .cancel)
        #expect(subject.ringFraction == 0.42)
        #expect(subject.spokenProgress == "Read-along downloading, 42 percent")
    }

    /// Not "0%", which is also what a stalled transfer looks like.
    @Test("a download with nothing written yet says it is waiting")
    func rowWhenQueued() {
        let subject = ReadAlongOffer.downloading(fraction: 0, bytesWritten: 0, totalBytes: 312_000_000)
        #expect(subject.menuTitle == "Cancel Download")
        #expect(subject.menuSubtitle == "Read-along · Waiting…")
        #expect(subject.ringFraction == 0)
        #expect(subject.spokenProgress == "Read-along downloading, 0 percent")
    }

    @Test("a download of unknown length says how much has arrived, and claims no percentage")
    func rowWhenLengthUnknown() {
        let subject = ReadAlongOffer.downloading(fraction: 0, bytesWritten: 12_000_000, totalBytes: 0)
        #expect(subject.menuSubtitle == "Read-along · 12 MB")
        #expect(subject.spokenProgress == "Read-along downloading")
    }

    @Test("the percentage is never rounded up to a hundred before the file is here")
    func percentIsFloored() {
        let subject = ReadAlongOffer.downloading(
            fraction: 0.999, bytesWritten: 311_688_000, totalBytes: 312_000_000)
        #expect(subject.menuSubtitle == "Read-along · 99% of 312 MB")
        #expect(subject.spokenProgress == "Read-along downloading, 99 percent")
    }

    @Test("ready: Switch to Read-Along, with no second line and no ring")
    func rowWhenReady() {
        #expect(ReadAlongOffer.ready.menuTitle == "Switch to Read-Along")
        #expect(ReadAlongOffer.ready.menuSubtitle == nil)
        #expect(ReadAlongOffer.ready.intent == .switchToReadAlong)
        #expect(ReadAlongOffer.ready.ringFraction == nil)
    }

    @Test("held back by the Wi-Fi rule: still Download Read-Along, with the app's sentence under it")
    func rowWhenWaitingForWiFi() {
        let subject = ReadAlongOffer.waitingForWiFi("Waiting for Wi-Fi to download this.", bytes: Self.size)
        #expect(subject.menuTitle == "Download Read-Along")
        #expect(subject.menuSubtitle == "Waiting for Wi-Fi to download this.")
        #expect(subject.intent == .download)
        #expect(subject.ringFraction == nil)
    }

    @Test("after a failure the row is back to Download Read-Along and its size")
    func rowAfterFailure() {
        let subject = ReadAlongOffer.failed(reason: "The server returned 500.", bytes: Self.size)
        #expect(subject.menuTitle == "Download Read-Along")
        #expect(subject.menuSubtitle == "312 MB")
        #expect(subject.intent == .download)
        #expect(subject.ringFraction == nil)
    }

    @Test("a paused download is offered again, and says where it stopped")
    func rowWhenPaused() {
        let subject = ReadAlongOffer.paused(fraction: 0.42, bytes: Self.size)
        #expect(subject.menuTitle == "Download Read-Along")
        #expect(subject.menuSubtitle == "Paused · 42% of 312 MB")
        #expect(subject.intent == .download)
        #expect(subject.ringFraction == nil)
        #expect(ReadAlongOffer.paused(fraction: 0.42, bytes: nil).menuSubtitle == "Paused · 42%")
    }

    @Test("nothing to offer is no row at all")
    func noRow() {
        #expect(ReadAlongOffer.none.menuTitle == nil)
        #expect(ReadAlongOffer.none.menuSubtitle == nil)
        #expect(ReadAlongOffer.none.intent == nil)
        #expect(ReadAlongOffer.none.ringFraction == nil)
    }

    // MARK: - The tip's button and the notices

    @Test("the tip's button names the size, or just says Download")
    func tipButton() {
        #expect(offer().tipButtonTitle == "Download · 312 MB")
        #expect(ReadAlongOffer.available(bytes: nil).tipButtonTitle == "Download")
        #expect(ReadAlongOffer.failed(reason: "x", bytes: Self.size).tipButtonTitle == "Download · 312 MB")
        #expect(ReadAlongOffer.paused(fraction: 0.2, bytes: Self.size).tipButtonTitle == "Download · 312 MB")
    }

    @Test("a failure is said with its reason, without the Downloads screen's hint to tap")
    func failureNotice() {
        #expect(ReadAlongOffer.failed(reason: "The server returned 500.", bytes: nil).failureNotice
            == "Couldn't download the read-along. The server returned 500.")
        #expect(ReadAlongOffer.failed(
            reason: "The download was interrupted. Tap to try again.", bytes: nil).failureNotice
            == "Couldn't download the read-along. The download was interrupted.")
        #expect(ReadAlongOffer.failed(reason: "Tap to try again.", bytes: nil).failureNotice
            == "Couldn't download the read-along.")
        #expect(ReadAlongOffer.failed(reason: "", bytes: nil).failureNotice
            == "Couldn't download the read-along.")
        #expect(offer().failureNotice == nil)
        #expect(ReadAlongOffer.ready.failureNotice == nil)
    }
}

/// When the reader's tip about the read-along may show.
@Suite("The read-along tip's conditions")
struct ReadAlongTipPolicyTests {
    private static let now: TimeInterval = 1_800_000_000

    private func mayShow(
        _ offer: ReadAlongOffer = .available(bytes: 312_000_000),
        tapToPlay: Bool = true,
        dismissedAt: TimeInterval = 0,
        now: TimeInterval = now,
    ) -> Bool {
        ReadAlongTipPolicy.mayShow(offer: offer, tapToPlay: tapToPlay, dismissedAt: dismissedAt, now: now)
    }

    @Test("an ebook with a read-along to fetch, the setting on and no quiet period: the tip may show")
    func allConditionsMet() {
        #expect(mayShow())
        #expect(mayShow(.available(bytes: nil)))
    }

    @Test("no tip when there is nothing to offer")
    func nothingToOffer() {
        #expect(!mayShow(ReadAlongOffer.none))
    }

    /// A state, not a timer: however long ago the tip was last dismissed.
    @Test("a running or finished download never shows the tip")
    func downloadRunningOrFinished() {
        #expect(!mayShow(.downloading(fraction: 0.4, bytesWritten: 4, totalBytes: 10)))
        #expect(!mayShow(.downloading(fraction: 0, bytesWritten: 0, totalBytes: 0)))
        #expect(!mayShow(.ready))
    }

    @Test("a download already asked for and waiting on Wi-Fi does not show the tip")
    func waitingForWiFi() {
        #expect(!mayShow(.waitingForWiFi("Waiting for Wi-Fi to download this.", bytes: nil)))
    }

    @Test("a download that failed or was paused can be offered by the tip again")
    func failedOrPaused() {
        #expect(mayShow(.failed(reason: "The server returned 500.", bytes: nil)))
        #expect(mayShow(.paused(fraction: 0.4, bytes: nil)))
    }

    @Test("no tip with double-tap to play switched off")
    func tapToPlayOff() {
        #expect(!mayShow(tapToPlay: false))
    }

    @Test("the quiet period is an hour from the dismissal, and ends on the hour")
    func quietPeriod() {
        #expect(ReadAlongTipPolicy.quietPeriod == 3_600)
        #expect(!mayShow(dismissedAt: Self.now), "dismissed this instant")
        #expect(!mayShow(dismissedAt: Self.now - 1))
        #expect(!mayShow(dismissedAt: Self.now - 3_599.9))
        #expect(mayShow(dismissedAt: Self.now - 3_600), "the hour has ended")
        #expect(mayShow(dismissedAt: Self.now - 86_400))
    }

    @Test("there is no limit on dismissals: every hour's end offers the tip again")
    func noDismissalLimit() {
        var dismissedAt: TimeInterval = 0
        var now = Self.now
        for _ in 0 ..< 10 {
            #expect(mayShow(dismissedAt: dismissedAt, now: now))
            dismissedAt = now
            #expect(!mayShow(dismissedAt: dismissedAt, now: now + 60))
            now += ReadAlongTipPolicy.quietPeriod
        }
    }

    @Test("a tip never dismissed has no quiet period")
    func neverDismissed() {
        #expect(!ReadAlongTipPolicy.isQuiet(dismissedAt: 0, now: Self.now))
        #expect(!ReadAlongTipPolicy.isQuiet(dismissedAt: -5, now: Self.now))
    }

    /// Taken at its word, a dismissal from "tomorrow" would silence the tip
    /// for a day and an hour.
    @Test("a dismissal stamped in the future, by a clock since set back, is not counted")
    func clockSetBack() {
        #expect(!ReadAlongTipPolicy.isQuiet(dismissedAt: Self.now + 86_400, now: Self.now))
        #expect(mayShow(dismissedAt: Self.now + 86_400))
    }

    @Test("the quiet period does not make an offer out of nothing")
    func quietPeriodOverIsNotEnough() {
        #expect(!mayShow(.ready, dismissedAt: Self.now - 7_200))
        #expect(!mayShow(ReadAlongOffer.none, dismissedAt: Self.now - 7_200))
    }
}
