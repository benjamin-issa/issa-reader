#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore

/// Three of the fixture's planted ebooks, marked as copies fetched for "Ask
/// across a series", so the Downloads screen has series rows to lay out and
/// to remove one at a time (`SeriesEbookFlowTests`).
///
/// Asked for with `-IssaSeriesHiddenFixture`. Every other fixture launch takes
/// the marks away again: they are files in the simulator's container, and a
/// mark left by this test would hide Dracula, the first row
/// `DownloadRemovalFlowTests` counts on, from every test after it.
enum SeriesEbookFixture {
    static let argument = "-IssaSeriesHiddenFixture"

    /// Dracula, Frankenstein and The Ballad of Songbirds and Snakes: first,
    /// middle and last by title, as the rows are listed.
    static let marked = [
        "44444444-4444-4444-8444-444444444444",
        "22222222-2222-4222-8222-222222222222",
        "66666666-6666-4666-8666-666666666666",
    ]

    static func markIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains(UITestFixture.argument) else { return }
        let wanted = arguments.contains(argument)
        for uuid in marked {
            if wanted {
                try? BookContentService.markSeriesHidden(bookUUID: uuid)
            } else {
                BookContentService.unmarkSeriesHidden(bookUUID: uuid)
            }
        }
    }
}
#endif
