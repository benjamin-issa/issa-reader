#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore

/// A book open as its ebook with its read-along still on the server, for the
/// layout sweep: the menu's row, the tip and the ring are drawn nowhere else.
///
/// `-IssaUITestFixtureReadAlongOffer <state>` adds one book to the catalogue,
/// with an aligned read-along of 312 MB the stub server will never serve, and
/// puts its ebook on the device:
///
/// - `available`: the menu's "Download Read-Along" row, with the size.
/// - `tip`: the same, with the tip up as soon as the page has drawn. Three
///   taps inside two seconds are not something a test runner can promise.
/// - `downloading`: 42% of a download, for the ring and "Cancel Download". A
///   real transfer cannot be had: the download manager's session is not one
///   `URLProtocol` can answer, so the offer itself is staged
///   (`ReaderModel.stagedReadAlongOffer`).
///
/// The ebook is a plain one, which `scripts/layout-sweep.sh` generates and
/// plants in the app's `tmp/`; the fixture's read-along would open with a
/// play button. It is copied into place only for a launch that asks, and
/// taken away again by every fixture launch that does not: left behind, it is
/// a download of a book the ordinary catalogue does not list, and the
/// Downloads screens of every other test would show it.
///
/// Debug only, and gated the way `UITestFixture` is: this folder is excluded
/// from Release builds by `project.yml`, and the argument contains the marker
/// `scripts/release.sh` greps the archived binary for.
enum ReadAlongOfferFixture {
    static let argument = "-IssaUITestFixtureReadAlongOffer"

    enum State: String {
        case available, tip, downloading
    }

    /// The book's title, which the sweep searches the shelf for.
    static let title = "The Time Machine"
    static let bookUUID = "77777777-7777-4777-8777-777777777777"
    /// 312 MB as the file formatter counts it: the size the design is drawn with.
    static let readaloudBytes = 312_000_000
    /// The plain ebook's name in the app's `tmp/`, where the sweep plants it.
    static let plantedName = "readalong-offer.epub"

    static let state: State? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: argument), arguments.indices.contains(flag + 1)
        else { return nil }
        return State(rawValue: arguments[flag + 1])
    }()

    static var showsTip: Bool { state == .tip }

    /// The book's row in the catalogue, in the shape the server sends; nil on
    /// a launch that did not ask for it.
    static var catalogueRow: [String: Any]? {
        guard state != nil else { return nil }
        return [
            "uuid": bookUUID,
            "title": title,
            "authors": [["uuid": "\(bookUUID)-aut", "name": "H. G. Wells", "role": "aut"]],
            "narrators": [["uuid": "\(bookUUID)-nrt", "name": "A Narrator", "role": "nrt"]],
            "creators": [],
            "tags": [],
            "collections": [],
            "identifiers": [],
            "series": [],
            "status": ["uuid": "status-Reading", "name": "Reading"],
            "createdAt": "2026-09-02T09:00:00.000Z",
            "ebook": [
                "uuid": "\(bookUUID)-ebook", "filepath": "\(bookUUID)-ebook.epub",
                "missing": false, "identifiers": [],
            ],
            "readaloud": [
                "uuid": "\(bookUUID)-readaloud", "filepath": "\(bookUUID)-readaloud.epub",
                "missing": false, "identifiers": [],
                "status": "ALIGNED", "fileSize": readaloudBytes,
            ],
        ]
    }

    /// Puts the ebook on the device for a launch that asked for the offer,
    /// and takes both editions away for one that did not.
    static func prepareDownloads() {
        let directory = BookContentService.defaultDirectory()
        let ebook = BookContentService.localURL(in: directory, bookUUID: bookUUID, format: .ebook)
        guard state != nil else {
            for format in BookContentService.Format.allCases {
                BookContentService.removeDownload(bookUUID: bookUUID, format: format, in: directory)
            }
            return
        }
        // Never the read-along: its absence is the state under test.
        BookContentService.removeDownload(bookUUID: bookUUID, format: .readaloud, in: directory)
        let planted = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: plantedName)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: ebook)
            try FileManager.default.copyItem(at: planted, to: ebook)
        } catch {
            // Said, because what follows is a reader that never draws a page.
            IssaLog.failure("plant read-along offer ebook", error, ["from": planted.lastPathComponent])
        }
    }

    /// Stages the download in flight on this book's reader, when asked.
    @MainActor
    static func stage(_ model: ReaderModel) {
        guard state == .downloading, model.book.uuid == bookUUID else { return }
        model.stagedReadAlongOffer = .downloading(
            fraction: 0.42, bytesWritten: 131_040_000, totalBytes: Int64(readaloudBytes))
    }
}
#endif
