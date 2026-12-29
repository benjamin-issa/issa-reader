import IssaWatchCore
import SwiftUI

/// The player, for one book.
///
/// The way in for the rest of the app. Resume and Listen push it with
/// `autoplay: true`; a link from a complication or the Smart Stack card
/// pushes it with `autoplay: false`, and it opens at the book's place with
/// Play as the biggest thing on the screen, because a tap from outside the
/// app never starts sound.
///
/// The book goes on playing when this screen is left: the player belongs to
/// `WatchPlayerCenter`, and this shows the one it holds for the book.
struct WatchPlayerScreen: View {
    let bookID: String
    let autoplay: Bool
    let ports: WatchPlayerPorts
    /// Called when the book has played to its end and the shelf has been
    /// told, so the app can say so.
    var onFinished: (@MainActor () -> Void)?

    @State private var model: WatchPlayerModel?
    /// Whether the centre has been asked for the book's player yet. Until
    /// it has, there is nothing to say about the book either way.
    @State private var hasAsked = false

    var body: some View {
        Group {
            if let model {
                WatchPlayerView(model: model, autoplay: autoplay)
            } else if hasAsked {
                WontPlayView()
            } else {
                ProgressView()
            }
        }
        .task(id: bookID) {
            let model = WatchPlayerCenter.shared.model(for: bookID, ports: ports)
            model?.onFinished = onFinished
            self.model = model
            hasAsked = true
        }
    }
}

/// The player's screens over a model, wherever the model came from: the
/// centre's, for a book on the Watch, or a fixture's.
struct WatchPlayerView: View {
    @Bindable var model: WatchPlayerModel
    let autoplay: Bool

    @Environment(\.isLuminanceReduced) private var isDimmed
    @Environment(\.scenePhase) private var scenePhase
    /// The app around the player, where there is one: a fixture's player
    /// stands alone.
    @Environment(WatchAppModel.self) private var app: WatchAppModel?
    /// Whether this screen has asked the book to open. Once: the task below
    /// runs again each time the screen comes back from one of its lists, and
    /// coming back from choosing a speed must not start a paused book.
    @State private var hasAsked = false

    var body: some View {
        content
            .background(WatchColors.screen.color.ignoresSafeArea())
            .playerTitle(title, isDimmed: isDimmed)
            .navigationDestination(item: $model.list) { list in
                destination(for: list)
            }
            // A list the wearer opens is the wearer moving: a late word about
            // what is playing does not take it from under them. The app
            // closes it itself when it goes to what is playing.
            .onChange(of: model.list) { _, list in
                if list != nil { app?.wearerOpenedList() }
            }
            .task {
                guard !hasAsked else { return }
                hasAsked = true
                await model.start(autoplay: autoplay)
            }
            // Leaving with a question unanswered answers it: nothing plays,
            // and the Watch is not left holding the speaker it was asking
            // about.
            .onDisappear { model.session.dismissPrompt() }
            .onChange(of: scenePhase) { _, phase in
                Task {
                    if phase == .active {
                        await model.refreshSettings()
                        // Back from Control Centre, perhaps, with headphones
                        // chosen there: a screen asking for them tries again
                        // by itself, if the Watch lists them.
                        session.returnedToApp()
                    } else {
                        await model.appDidLeaveForeground()
                    }
                }
            }
    }

    private var session: WatchListeningSession { model.session }

    private var title: String {
        if let prompt = session.prompt { return SoundPromptView.title(for: prompt) }
        if model.isHandingOff { return session.details?.title ?? WatchPlayerText.nowPlayingTitle }
        switch model.notice {
        case .bookmark: return WatchPlayerText.bookmarkTitle
        case .handoff: return session.details?.title ?? WatchPlayerText.nowPlayingTitle
        case nil: break
        }
        return model.page == .more && session.phase == .ready
            ? WatchPlayerText.moreTitle : WatchPlayerText.nowPlayingTitle
    }

    @ViewBuilder private var content: some View {
        if session.phase == .unplayable {
            WontPlayView()
        } else if let prompt = session.prompt {
            SoundPromptView(
                prompt: prompt, isBusy: session.isStarting,
                playOnSpeaker: { Task { await session.playOnSpeaker() } },
                chooseHeadphones: { Task { await session.chooseHeadphones() } },
                tryAgain: { Task { await session.tryAgain() } })
        } else if model.isHandingOff {
            HandoffWaitingView()
        } else if case let .bookmark(receipt) = model.notice {
            BookmarkAddedView(bookTime: receipt.bookTime, chapterNumber: receipt.chapterNumber)
                .onTapGesture { model.dismissNotice() }
        } else if case let .handoff(receipt) = model.notice {
            HandoffView(
                outcome: receipt.outcome, bookTime: receipt.bookTime,
                backToWatch: { Task { await model.backToWatch() } },
                nowPlaying: app.map { app in { app.openPhoneNowPlaying() } })
        } else if let state = model.nowPlaying {
            pages(state)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pages(_ state: NowPlayingPresentation.State) -> some View {
        TabView(selection: $model.page) {
            nowPlaying(state)
                .tag(WatchPlayerModel.Page.nowPlaying)
            MorePage(content: model.more, actions: MoreActions(
                speed: { model.list = .speed },
                chapters: { model.list = .chapters },
                sleepTimer: { model.list = .sleepTimer },
                addBookmark: { Task { await model.addBookmark() } },
                history: session.history.isOffered ? { model.list = .history } : nil,
                sound: { model.list = .sound },
                playOnPhone: { Task { await model.playOnPhone() } }))
                .tag(WatchPlayerModel.Page.more)
        }
        .tabViewStyle(.verticalPage)
    }

    /// The first page, with the Crown given to the volume while it is up.
    ///
    /// Dimmed, it is asked for again at each minute and no oftener: what it
    /// says is said to the minute, so nothing on a lowered wrist moves in
    /// between.
    @ViewBuilder
    private func nowPlaying(_ state: NowPlayingPresentation.State) -> some View {
        if isDimmed {
            TimelineView(.everyMinute) { _ in
                nowPlayingPage(model.nowPlaying ?? state)
            }
        } else {
            nowPlayingPage(state)
                .background {
                    VolumeCrown(isActive: model.page == .nowPlaying && model.list == nil)
                        .frame(width: 1, height: 1)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
                .onAppear { model.volume.start() }
                .onDisappear { model.volume.stop() }
        }
    }

    private func nowPlayingPage(_ state: NowPlayingPresentation.State) -> some View {
        NowPlayingPage(
            content: NowPlayingPresentation(state, isDimmed: isDimmed),
            cover: model.cover,
            arrangement: model.arrangement,
            badge: session.badge,
            disconnected: session.disconnection.map { WatchPlayerText.disconnected($0.name) },
            pickedUp: session.pickedUp.map(PickedUpNotice.init),
            volume: model.volume.shown,
            isStarting: session.isStarting,
            doubleTapBookmarks: model.doubleTapBookmarks,
            actions: NowPlayingActions(
                playPause: { Task { await model.playPause() } },
                back: { Task { await model.skipBack() } },
                forward: { Task { await model.skipForward() } },
                openSound: { model.list = .sound },
                goBack: { Task { await session.goBack() } },
                bookmark: { Task { await model.addBookmark() } }))
    }

    @ViewBuilder
    private func destination(for list: WatchPlayerModel.List) -> some View {
        switch list {
        case .speed:
            SpeedList(current: session.speed) { rate in Task { await model.choose(speed: rate) } }
        case .chapters:
            ChapterList(chapters: model.chapters, current: session.state?.chapterIndex ?? 0) { index in
                Task { await model.choose(chapter: index) }
            }
        case .sleepTimer:
            SleepTimerList(current: model.sleepTimer.mode) { model.choose(sleep: $0) }
        case .sound:
            SoundListView(rows: session.soundRows) { Task { await model.chooseHeadphones() } }
        case .history:
            HistoryList(moments: session.history.moments) { moment in
                Task { await model.goBack(to: moment) }
            }
        }
    }
}
