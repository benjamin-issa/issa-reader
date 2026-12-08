#if ISSA_UITEST_FIXTURE
import IssaWatchCore
import SwiftUI
import WatchKit

/// What the fixture needs for Now Playing on the iPhone's audio.
@MainActor
enum PhoneNowPlayingFixture {
    /// The book the iPhone says it is playing: one the Watch does not have,
    /// so the row cannot be mistaken for the hero's.
    static var playing: PhoneNowPlaying {
        PhoneNowPlaying(
            bookID: WatchUITestFixture.littleWomen.id, title: WatchUITestFixture.littleWomen.title)
    }

    /// Says the iPhone started audio the way watchOS does: to whatever the
    /// app's delegate is, by the delegate's own method. A delegate that was
    /// never attached hears nothing, and no screen opens.
    static func phoneStartsAudio() {
        WKApplication.shared().delegate?.handleRemoteNowPlayingActivity?()
    }
}

/// What Play on iPhone ends on, handed a way to Now Playing as the app's
/// player is: pressed, "Now Playing" opens the screen the app opens, in this
/// scene's own stack. "Ready on iPhone" is handed the same way and must not
/// offer it.
struct HandoffNowPlayingScene: View {
    let outcome: WatchHandoff.Outcome
    @State private var path: [WatchRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            HandoffView(outcome: outcome, bookTime: 5 * 3600 + 2 * 60) {} nowPlaying: {
                path.append(.phoneNowPlaying)
            }
            .background(WatchColors.screen.color.ignoresSafeArea())
            .playerTitle("The Salt Road")
            .navigationDestination(for: WatchRoute.self) { _ in PhoneNowPlayingView() }
        }
    }
}
#endif
