import Foundation
import IssaRender
import Testing

@testable import IssaReader_iOS

/// Pages or Scroll: pages unless the reader chose otherwise, kept across
/// launches, and costing the reading style nothing.
@Suite("The layout setting")
@MainActor
struct PageLayoutSettingTests {
    private func withSuite(_ body: (String) -> Void) {
        let suite = "test.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        body(suite)
    }

    @Test("a reader who never chose has pages, and so does one whose choice this build cannot read")
    func pagesByDefault() {
        withSuite { suite in
            #expect(PlaybackSettings(suiteName: suite).pageLayout == .pages)
            #expect(UserDefaults(suiteName: suite)?.object(forKey: "issa.pageLayout") == nil)
            UserDefaults(suiteName: suite)?.set("spiral", forKey: "issa.pageLayout")
            #expect(PlaybackSettings(suiteName: suite).pageLayout == .pages)
        }
    }

    @Test("the choice is the one a relaunch restores, and neither the page turn nor the style hears of it",
          arguments: PageLayout.allCases)
    func persists(layout: PageLayout) {
        withSuite { suite in
            let settings = PlaybackSettings(suiteName: suite)
            settings.pageTurn = .cover
            let style = settings.readerStyle
            settings.pageLayout = layout
            #expect(settings.readerStyle == style)
            let again = PlaybackSettings(suiteName: suite)
            #expect(again.pageLayout == layout)
            #expect(again.pageTurn == .cover)
        }
    }

    @Test("the note says what Scroll is, and why Page turn cannot be used while it is on",
          arguments: [true, false])
    func note(reduceMotion: Bool) {
        let pages = ReadingSettingsView.pagesNote(
            layout: .pages, reduceMotion: reduceMotion, mentionsBookTitle: true)
        let scroll = ReadingSettingsView.pagesNote(
            layout: .scroll, reduceMotion: reduceMotion, mentionsBookTitle: true)
        let what = "Scroll shows each chapter as one long page. At the end, pull up for the next."
        #expect(pages.contains(what) && scroll.contains(what))
        #expect(pages.contains("Slide moves"))
        #expect(scroll.contains("Page turn is for Pages, so it is off."))
        #expect(!scroll.contains("Slide moves") && !scroll.contains("Reduce Motion"))
        #expect(scroll.contains("Show book title"))
    }
}
