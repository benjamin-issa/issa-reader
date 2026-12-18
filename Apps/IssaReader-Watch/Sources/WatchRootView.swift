import IssaWatchCore
import SwiftUI

/// The Watch app's one window: the first screen, whichever it is, and
/// everything pushed onto it.
///
/// Which first screen is `WatchRootScreen`'s decision, from the sign-in and
/// whether there is a book on the Watch. Every other screen is a
/// `WatchRoute`, pushed by appending to the model's path; what is playing is
/// pushed by the model itself, whenever the app comes to the front
/// (`WatchRouter`).
struct WatchRootView: View {
    @Environment(WatchAppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            first
                .navigationDestination(for: WatchRoute.self) { route in
                    destination(route)
                }
        }
        // News about the sign-in, over the books it does not take away.
        // Each is held, unread, while the app is routed to what is playing,
        // and comes back when the wearer leaves it (`WatchHeldSheets`): said
        // as covers, so the route waits for one to go down before it pushes.
        .sheet(item: noticeBinding) { shown in
            NoticeSheet(notice: shown.notice)
                .watchCoverShown("root.notice", byWearer: false)
        }
        .sheet(item: finishedBinding) { finished in
            FinishedSheet(bookID: finished.id)
                .watchCoverShown("root.finished", byWearer: false)
        }
        .onOpenURL { model.open($0) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                model.becameActive()
            } else {
                // The wrist went down or the app left the screen. Said for
                // every screen: a book goes on playing behind any of them.
                model.leftTheScreen()
                model.becameInactive()
            }
        }
        .task { await model.start() }
    }

    /// Every one of them offers the way back to Now Playing for the
    /// iPhone's audio, which is opened over whichever is up.
    @ViewBuilder
    private var first: some View {
        switch model.rootScreen {
        case .home: HomeView()
        case let .noBooks(user): EmptyLibraryView(user: user)
        case .connecting: ConnectingView(offersPhoneNowPlaying: true)
        case .signInOnPhone: SignInOnPhoneView(offersPhoneNowPlaying: true)
        case .sessionEnded: SessionEndedView(offersPhoneNowPlaying: true)
        case .signedOut: SignedOutView(offersPhoneNowPlaying: true)
        }
    }

    @ViewBuilder
    private func destination(_ route: WatchRoute) -> some View {
        switch route {
        case .library: LibraryView()
        case let .download(bookID): DownloadView(bookID: bookID)
        case .onWatch: OnWatchView()
        case .settings: SettingsView()
        case .playbackSpeed: PlaybackSpeedView()
        case .speaker: SpeakerSettingView()
        case .doubleTap: ButtonActionView(title: "Double tap", field: \.doubleTap)
        case .actionButton:
            ButtonActionView(
                title: "Action button", field: \.actionButton,
                footnote: "Assign Issa Reader to the Action button in the Watch's Settings.")
        case .cleanup: CleanupView()
        case .keepAtMost: KeepAtMostView()
        case .soundCheck: SoundCheckView()
        case .signIn: SignInRoute()
        case .code: CodeSignInView()
        case let .player(bookID, autoplay):
            WatchPlayerScreen(bookID: bookID, autoplay: autoplay, ports: model.playerPorts)
        case .phoneNowPlaying: PhoneNowPlayingView()
        }
    }

    /// The notice to show, and its dismissal: closing the sheet is reading
    /// it. A sheet taken down because it is held was never read, and is not
    /// marked so.
    private var noticeBinding: Binding<ShownNotice?> {
        Binding(
            get: { model.shownNotice.map(ShownNotice.init) },
            set: { if $0 == nil, model.shownNotice != nil { model.readNotice() } })
    }

    private var finishedBinding: Binding<FinishedBook?> {
        Binding(
            get: { model.shownFinishedBookID.map(FinishedBook.init) },
            set: { if $0 == nil, model.shownFinishedBookID != nil { model.finishedBookID = nil } })
    }
}

/// The book the Finished screen is about, as something a sheet can be
/// presented for.
private struct FinishedBook: Identifiable {
    let id: String
}

/// A notice, as something a sheet can be presented for.
private struct ShownNotice: Identifiable {
    let notice: WatchNotice
    var id: WatchNotice { notice }
}

/// "Get books" on a Watch that is not signed in: the words for whichever way
/// it is not, and the Library as soon as it is.
private struct SignInRoute: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        switch model.handshake.phase {
        case .signedIn: LibraryView()
        case .signedOut: SignedOutView()
        case .asking: ConnectingView()
        case .signInOnPhone, .sessionEnded: SignInOnPhoneView()
        }
    }
}
