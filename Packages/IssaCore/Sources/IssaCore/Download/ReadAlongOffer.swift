import Foundation

/// What the reader can offer about the read-along of a book it has open as
/// its ebook.
///
/// Resume opens an ebook that is on the device rather than fetching the
/// read-along (`BookContentService.preferredReadingFormat`), so a reader can
/// be in a book whose narration is one download away and have no sign of it:
/// a double tap on a sentence does nothing, and nothing says why. This is the
/// reader's answer, as one row of its menu, a ring while the download runs,
/// and a tip.
///
/// Here rather than in the view for the reason `BookPrimaryAction` is: every
/// case below is drawn by a view with no tests of its own, and the order the
/// cases are decided in is the part that goes wrong quietly.
public enum ReadAlongOffer: Equatable, Sendable {
    /// Nothing to offer: the read-along is what is open, the book came from
    /// the reader's own files, or the server has no read-along to fetch.
    case none
    /// On the server and not here. `bytes` is nil when the server did not say.
    case available(bytes: Int?)
    /// Asked for and held back by the Wi-Fi-only preference, with the app's
    /// own sentence saying so. It starts by itself when the connection allows.
    case waitingForWiFi(String, bytes: Int?)
    /// Arriving. One asked for and not yet started is this with nothing
    /// written. `totalBytes` is zero when neither the transfer nor the server
    /// says how much there is.
    case downloading(fraction: Double, bytesWritten: Int64, totalBytes: Int64)
    /// Paused, which only the Downloads screen can do. Offered as a download
    /// again, and asking picks it up where it stopped.
    case paused(fraction: Double, bytes: Int?)
    /// On the device, with the ebook still open.
    case ready
    /// The download stopped short.
    case failed(reason: String, bytes: Int?)

    /// What the row does when it is chosen, so no view decides it.
    public enum Intent: Equatable, Sendable {
        case download
        case cancel
        case switchToReadAlong
    }

    /// Resolves the offer for an open book.
    ///
    /// - Parameters:
    ///   - isLocal: the book came from the reader's own files, which have no
    ///     server to fetch anything from.
    ///   - opened: the edition the reader has open; nil before it has opened.
    ///   - readaloudOnDevice: by the app's own account of the disk, which
    ///     counts an edition inside its undo window as gone.
    ///   - state: the read-along's transfer, if the download manager has one.
    ///   - refusal: the sentence the Wi-Fi-only preference refused it with.
    public static func resolve(
        book: Book,
        isLocal: Bool,
        opened: BookContentService.Format?,
        readaloudOnDevice: Bool,
        state: DownloadManager.State?,
        refusal: String?,
    ) -> ReadAlongOffer {
        guard !isLocal, opened == .ebook, book.readaloud != nil else { return .none }
        let bytes = book.readaloud?.fileSize.flatMap { $0 > 0 ? $0 : nil }

        // A transfer in flight is said first, as on the book screen: it is
        // what is happening, whatever the server or the disk says besides.
        switch state {
        case .queued:
            return .downloading(fraction: 0, bytesWritten: 0, totalBytes: Int64(bytes ?? 0))
        case let .downloading(fraction, written, total):
            if total > 0 {
                return .downloading(fraction: clamped(fraction), bytesWritten: written, totalBytes: total)
            }
            // A response with no length: measured against the size the server
            // gave for the edition, so the ring still has somewhere to go.
            guard let bytes else { return .downloading(fraction: 0, bytesWritten: written, totalBytes: 0) }
            return .downloading(
                fraction: clamped(Double(written) / Double(bytes)),
                bytesWritten: written, totalBytes: Int64(bytes))
        default:
            break
        }

        // Before the server is asked anything. The copy here opens whatever
        // the server has since done with its own, as `preferredReadingFormat`
        // has it.
        if readaloudOnDevice { return .ready }
        guard BookContentService.servesAlignedReadaloud(book) else { return .none }

        // Newer than any state the manager still holds for the job: a paused
        // transfer resumed on cellular is refused and stays paused.
        if let refusal { return .waitingForWiFi(refusal, bytes: bytes) }
        switch state {
        case let .paused(fraction):
            return .paused(fraction: clamped(fraction), bytes: bytes)
        case let .failed(reason):
            return .failed(reason: reason, bytes: bytes)
        default:
            // `.finished` with the file since removed lands here, and is a
            // download again.
            return .available(bytes: bytes)
        }
    }

    private static func clamped(_ fraction: Double) -> Double {
        fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    // MARK: - Presentation

    /// The row's title in the reader's menu; nil when there is no row.
    public var menuTitle: String? {
        switch self {
        case .none: nil
        case .available, .waitingForWiFi, .paused, .failed: "Download Read-Along"
        case .downloading: "Cancel Download"
        case .ready: "Switch to Read-Along"
        }
    }

    /// The line under the title: the size, how far the download has got, or
    /// why it is waiting.
    ///
    /// A failure's is the size again. The reason was said over the page when
    /// it happened, and the row is back to what it offered before.
    public var menuSubtitle: String? {
        switch self {
        case .none, .ready:
            return nil
        case let .available(bytes), let .failed(_, bytes):
            return bytes.map(Self.size)
        case let .waitingForWiFi(sentence, _):
            return sentence
        case let .downloading(fraction, written, total):
            // Not "0%": a fraction of zero is also what a stalled transfer
            // looks like, as the book screen's button has it.
            guard written > 0 else { return "Read-along · Waiting…" }
            guard total > 0 else { return "Read-along · \(ByteCountText.text(written))" }
            return "Read-along · \(Self.percent(fraction))% of \(ByteCountText.text(total))"
        case let .paused(fraction, bytes):
            guard let bytes else { return "Paused · \(Self.percent(fraction))%" }
            return "Paused · \(Self.percent(fraction))% of \(Self.size(bytes))"
        }
    }

    /// The tip's button: "Download · 312 MB", or "Download" when the server
    /// did not say how large the read-along is.
    public var tipButtonTitle: String {
        guard let bytes = statedBytes else { return "Download" }
        return "Download · \(Self.size(bytes))"
    }

    /// What choosing the row does; nil when there is no row.
    public var intent: Intent? {
        switch self {
        case .none: nil
        case .available, .waitingForWiFi, .paused, .failed: .download
        case .downloading: .cancel
        case .ready: .switchToReadAlong
        }
    }

    /// How much of the ring around the menu button is drawn: nil unless the
    /// download is running.
    public var ringFraction: Double? {
        if case let .downloading(fraction, _, _) = self { return fraction }
        return nil
    }

    /// What VoiceOver adds to the menu button while the ring is drawn, since
    /// the ring is a picture: "Read-along downloading, 42 percent".
    public var spokenProgress: String? {
        guard case let .downloading(fraction, _, total) = self else { return nil }
        guard total > 0 else { return "Read-along downloading" }
        return "Read-along downloading, \(Self.percent(fraction)) percent"
    }

    /// Whether a download of the read-along can be asked for.
    public var canDownload: Bool { intent == .download }

    /// What is said over the page when the download finishes while the ebook
    /// is still open, and the button beside it.
    public static let readyNotice = "Read-along ready"
    public static let listenTitle = "Listen"

    /// What is said over the page when the download stops short.
    ///
    /// The transfer's own reason, without the "Tap to try again." some of
    /// them end with: that is the Downloads screen's row speaking, and here a
    /// tap only takes the notice down.
    public var failureNotice: String? {
        guard case let .failed(given, _) = self else { return nil }
        var reason = given.trimmingCharacters(in: .whitespaces)
        let hint = "Tap to try again."
        if reason.hasSuffix(hint) {
            reason = String(reason.dropLast(hint.count)).trimmingCharacters(in: .whitespaces)
        }
        return reason.isEmpty
            ? "Couldn't download the read-along."
            : "Couldn't download the read-along. \(reason)"
    }

    private var statedBytes: Int? {
        switch self {
        case let .available(bytes), let .waitingForWiFi(_, bytes),
             let .paused(_, bytes), let .failed(_, bytes):
            bytes
        case let .downloading(_, _, total):
            total > 0 ? Int(total) : nil
        case .none, .ready:
            nil
        }
    }

    private static func size(_ bytes: Int) -> String { ByteCountText.text(Int64(bytes)) }

    private static func percent(_ fraction: Double) -> Int { Int(fraction * 100) }
}

/// Whether the reader may show its tip about the read-along.
///
/// The tip answers a burst of taps on a page that has nothing to play
/// (`FrustratedTapDetector`), and all of this has to hold first. A download
/// that is running or finished never shows it, however long ago it was last
/// dismissed: that is a state, not a timer.
public enum ReadAlongTipPolicy {
    /// How long the tip stays away after it is dismissed, by its close button,
    /// a tap outside it, or its Download button. There is no limit on how
    /// often it can come back after that.
    public static let quietPeriod: TimeInterval = 3_600

    /// Where the last dismissal is kept, in seconds since 1970; absent or zero
    /// for a tip never dismissed.
    public static let dismissedAtKey = "issa.readAlongTip.dismissedAt"

    /// Whether the quiet period after a dismissal is still running.
    ///
    /// A dismissal stamped later than now is a clock that has been set back,
    /// and is not counted: taken at its word it would silence the tip for as
    /// long as the clock had moved.
    public static func isQuiet(dismissedAt: TimeInterval, now: TimeInterval) -> Bool {
        guard dismissedAt > 0 else { return false }
        let elapsed = now - dismissedAt
        return elapsed >= 0 && elapsed < quietPeriod
    }

    /// - Parameters:
    ///   - offer: which carries the first three conditions: the ebook is open
    ///     with the read-along not on the device, the server has one worth
    ///     fetching, and no download of it is running.
    ///   - tapToPlay: "Double-tap a sentence to play it". With it off the
    ///     taps were not asking for narration.
    public static func mayShow(
        offer: ReadAlongOffer, tapToPlay: Bool, dismissedAt: TimeInterval, now: TimeInterval,
    ) -> Bool {
        guard tapToPlay, !isQuiet(dismissedAt: dismissedAt, now: now) else { return false }
        switch offer {
        case .available, .paused, .failed:
            return true
        // Waiting for Wi-Fi is a download already asked for: the tip's button
        // would be refused again, and the row says why it waits.
        case .none, .waitingForWiFi, .downloading, .ready:
            return false
        }
    }
}
