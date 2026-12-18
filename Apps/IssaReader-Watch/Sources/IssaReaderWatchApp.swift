import IssaCore
import IssaWatchCore
import SwiftUI
import WatchKit

@main
struct IssaReaderWatchApp: App {
    @State private var model: WatchAppModel
    /// For watchOS's word that the iPhone started audio.
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate

    init() {
        #if ISSA_UITEST_FIXTURE
        if let fixture = WatchUITestFixture.model() {
            _model = State(initialValue: fixture)
            // watchOS's word, heard before there is a model to tell: kept,
            // and told as the model is handed over.
            if WatchUITestFixture.phoneStartsAudio == .beforeModel { WatchAppDelegate.remoteNowPlayingActivity() }
            WatchAppDelegate.model = fixture
            WatchPlayerCenter.shared.configure(
                ports: fixture.playerPorts, standIns: WatchUITestFixture.playerStandIns())
            Task { await fixture.start() }
            return
        }
        #endif
        let model = WatchAppModel(.live)
        _model = State(initialValue: model)
        // Before WatchKit can say the iPhone has started audio: an app it
        // launches for that is built first, and told after.
        WatchAppDelegate.model = model
        // Here, and not when the first screen appears. The Action button's
        // shortcut launches the app with no screen at all, and has to find a
        // player that knows its shelf and an app that has opened its link
        // and its library.
        WatchPlayerCenter.shared.configure(ports: model.playerPorts)
        Task { await model.start() }
        // Builds before 1.12.1 left the server's replies, and the sign-in
        // token with them, in the system's URL cache and cookie jar. Off the
        // main thread: the first launch after the upgrade may find a large
        // cache, and nothing waits on it.
        Task.detached(priority: .utility) { ServerTransport.purgeLeftovers() }
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(model)
            #if ISSA_UITEST_FIXTURE
            // Zero-sized and invisible; see `WatchLayoutProbe`.
            .overlay(alignment: .topLeading) {
                if WatchUITestFixture.isRequested { WatchLayoutProbe() }
            }
            #endif
        }
        // A transfer finished while the app was not running. The model, and
        // with it both download sessions, exists before either of these is
        // awaited: the system hands a session's events to a session that is
        // there to take them.
        .backgroundTask(.urlSession(WatchDownloadManagers.wearerIdentifier)) { [model] in
            await model.finishBackgroundDownloads(WatchDownloadManagers.wearerIdentifier)
        }
        .backgroundTask(.urlSession(WatchDownloadManagers.phoneIdentifier)) { [model] in
            await model.finishBackgroundDownloads(WatchDownloadManagers.phoneIdentifier)
        }
        // The first chance after a finished book's day is up.
        .backgroundTask(.appRefresh(WatchAppModel.cleanupRefreshIdentifier)) { [model] in
            await model.backgroundRefresh()
        }
        // The iPhone said something while the app was not running: a book
        // added there is begun now, not when the app is next opened.
        .backgroundTask(.watchConnectivity) { [model] in
            await model.receiveFromPhoneInBackground()
        }
    }
}

extension WatchDependencies {
    /// The app's own: the Watch's storage, its keychain, and the link to the
    /// iPhone.
    @MainActor static var live: WatchDependencies {
        // The Watch's own service, apart from any other app's token.
        let keychain = KeychainStorage(service: "com.benjaminissa.issareader.watch.token")
        // Before anything reads it: a token left in the keychain by an
        // install that has since been deleted is not this install's.
        InstallMarker.settle(keychain)
        return WatchDependencies(
            root: StorageRoot.url,
            defaults: .standard,
            keychain: keychain,
            link: WatchPhoneLink(),
            downloads: nil,
            freeBytes: { DiskSpace.available() },
            now: { Date() },
            isLive: true,
            codeTransport: nil,
            afterStart: nil)
    }
}
