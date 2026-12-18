#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore
import IssaEPUB

/// A newer place on another device, for the pictures of the question the
/// reader is then asked (`LatestPlaceAlertTests`).
///
/// `-IssaUITestFixtureLatestPlace` gives the fixture's read-along book a
/// server that has heard from another device since the reader landed: its
/// `fetchLatestPosition` answers with a place in a chapter other than the one
/// on screen, stamped a minute after the moment it is first asked, which
/// nothing this device has written can be newer than. The check is asked for
/// as soon as the reader has a page (`readerIsReady`). In the app that is the
/// work of `AppModel`'s triggers, the reader coming back on screen and the app
/// coming to the front, which a book opened afresh never meets: its open
/// lands on the newest place itself.
///
/// The place is worked out once for a reader and then kept, as a server keeps
/// a stored place: asked again, it answers the place already offered, which is
/// not newer than itself, so the question is not put twice.
///
/// The first-run guides are marked seen for this launch, in the volatile
/// registration domain, as `UITestFixture` sets its server. The gesture guide
/// comes up with the page, as the question does, and is modal to
/// accessibility: it would stand between the test and the alert, and be in
/// the picture.
///
/// Debug only, and gated the way `UITestFixture` is: this folder is excluded
/// from Release builds by `project.yml`, and the argument contains the marker
/// `scripts/release.sh` greps the archived binary for.
enum LatestPlaceFixture {
    static let argument = "-IssaUITestFixtureLatestPlace"

    private static let isRequested: Bool = {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains(UITestFixture.argument) && arguments.contains(argument)
    }()

    /// How far after now the other device's place is stamped, in
    /// milliseconds: past anything this device writes while the test runs.
    private static let margin: Double = 60_000

    /// Gives the fixture's book its newer place, when asked. Called as the
    /// reader screen resolves its model, after `AppModel` has installed the
    /// real hook, and before the page and its guides are drawn.
    @MainActor
    static func stage(_ model: ReaderModel) {
        guard isRequested, model.book.uuid == FixtureLibrary.readalongUUID else { return }
        UserDefaults.standard.register(defaults: [
            "issa.hasSeenReaderCoach": true,
            "issa.hasSeenNarrationTip": true,
        ])
        var offered: StoredPosition?
        model.fetchLatestPosition = { [weak model] in
            if let offered { return offered }
            guard let model else { return nil }
            offered = newerPlace(than: model)
            return offered
        }
    }

    /// Asks the reader's check, once its page is there.
    @MainActor
    static func readerIsReady(_ model: ReaderModel) {
        guard isRequested, model.book.uuid == FixtureLibrary.readalongUUID else { return }
        model.checkLatestPlace()
    }

    /// Half way into the book's last chapter, or into its first when the
    /// reader is on the last: another chapter either way, so the question is
    /// put rather than the place quietly taken as the page on screen.
    @MainActor
    private static func newerPlace(than model: ReaderModel) -> StoredPosition? {
        guard let spine = model.package?.spine, spine.count > 1 else { return nil }
        let index = model.chapterIndex == spine.count - 1 ? 0 : spine.count - 1
        return StoredPosition(
            locator: ReadiumLocator(
                href: spine[index].href,
                type: "application/xhtml+xml",
                locations: .init(
                    progression: 0.5,
                    totalProgression: (Double(index) + 0.5) / Double(spine.count)),
            ),
            timestamp: ProgressService.now() + margin)
    }
}
#endif
