import WatchKit

/// WatchKit's delegate, for the one thing only it is told: that the iPhone
/// has started audio, and watchOS has brought this app to the front for it.
///
/// Before there was a Watch app, watchOS showed its own Now Playing for the
/// iPhone's audio. With this app installed it opens the app instead, and
/// calls `handleRemoteNowPlayingActivity()`: what the wearer then sees is the
/// app's to show. With nobody to hear it, that was the home screen, and the
/// iPhone's book could not be reached from the wrist at all. The app goes to
/// what is playing (`WatchAppModel.phoneStartedAudio`); with Auto-Launch
/// Audio Apps off, watchOS may not open it at all, and the app goes there
/// anyway the next time it comes to the front.
///
/// Attached by `@WKApplicationDelegateAdaptor`, and handed the app's model as
/// the app builds it, which is before WatchKit calls anything here.
@MainActor
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    /// The app's model. Weak: the app holds it.
    static weak var model: WatchAppModel? {
        didSet {
            guard let model, isOwed else { return }
            isOwed = false
            model.phoneStartedAudio()
        }
    }

    /// WatchKit spoke before there was a model to tell. The app is built
    /// first, so this is not expected; were it ever so, the word is kept for
    /// the model rather than lost.
    private static var isOwed = false

    func handleRemoteNowPlayingActivity() {
        Self.remoteNowPlayingActivity()
    }

    /// watchOS's word, by whatever door it came: told to the model, or kept
    /// for it.
    static func remoteNowPlayingActivity() {
        guard let model else {
            isOwed = true
            return
        }
        model.phoneStartedAudio()
    }
}
