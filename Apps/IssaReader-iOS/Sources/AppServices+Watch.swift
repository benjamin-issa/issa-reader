import IssaWatchCore

/// The Apple Watch, for the reason CarPlay is wired from `AppServices` and
/// not from a view: the Watch can launch this app in the background, to be
/// signed in or to hand a book over, and the link has to be open and the
/// app answering with no window on screen.
extension AppServices {
    /// One for the process, as the session it stands on is.
    private static var companion: WatchCompanion?

    /// The iPhone's dealings with its Apple Watch. Nil until the app has
    /// started, which is before any view can ask.
    var watch: WatchCompanion? { Self.companion }

    /// Opens the link to the Watch and begins answering it. Called once, from
    /// `start()`. On an iPad, which pairs with no Watch, the link never opens
    /// and nothing that reads `watch` finds a Watch to show.
    func connectWatch() {
        guard Self.companion == nil else { return }
        #if ISSA_UITEST_FIXTURE
        // The layout sweep's stand-in for a paired Watch, with somewhere to
        // keep its state that leaves nothing in the app's preferences.
        let fixture = WatchFixture.installIfRequested()
        let transport: any PhoneLinkTransport = fixture?.transport ?? WatchSessionTransport()
        let storage: any PhoneBridgeStorage = fixture?.storage ?? WatchDefaultsStorage()
        #else
        let transport: any PhoneLinkTransport = WatchSessionTransport()
        let storage: any PhoneBridgeStorage = WatchDefaultsStorage()
        #endif
        let companion = WatchCompanion(
            app: app, settings: settings, nowPlaying: nowPlaying, transport: transport, storage: storage)
        #if ISSA_UITEST_FIXTURE
        if let fixture { companion.now = fixture.now }
        #endif
        Self.companion = companion
        companion.start()
    }
}
