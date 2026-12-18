package com.benjaminissa.issareader.app.ui.shell

import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.navigation.NavDestination.Companion.hasRoute
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.toRoute
import com.benjaminissa.issareader.app.ask.LocalBookRequests
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.RootScreen
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ui.catalogs.AddBooksScreen
import com.benjaminissa.issareader.app.model.showLibrary
import com.benjaminissa.issareader.app.ui.local.LocalBooksScreen
import com.benjaminissa.issareader.app.ui.player.PlayerSheet
import com.benjaminissa.issareader.app.ui.reader.ReaderScreen
import com.benjaminissa.issareader.app.ui.signin.SignInScreen
import com.benjaminissa.issareader.core.model.isLocal
import com.benjaminissa.issareader.core.sync.LibraryArrangement
import com.benjaminissa.issareader.ui.Palette

/**
 * What the window shows: Swift's `RootView`.
 *
 * Two levels. The root holds the app's phase — launching, signing in, the
 * books from the reader's files, the library — and, over all of it, the
 * reader: a full-screen destination the tabs do not reach, so a session
 * expiring mid-chapter swaps the screen underneath the book rather than the
 * book itself.
 */
@Composable
fun IssaRoot(environment: AppEnvironment) {
    CompositionLocalProvider(LocalAppEnvironment provides environment) {
        val app = environment.app
        val rootNav = rememberNavController()
        val state = remember { RootState() }
        val actions = remember(rootNav, state, app) { RootActions(rootNav, state, app) }
        // Nothing to expand into once the book has stopped — unless the sheet
        // is the reader's own, for a read-along that has not started.
        // Only while that reader is still the one on screen: a reader closed
        // under the sheet (a link, a removal) takes its sheet with it, and is
        // not kept alive by it.
        val fromReader = state.playerFromReader?.takeIf { it.hasNarration && !app.hasLeft(it) && app.visibleReader === it }
        LaunchedEffect(state.playerFromReader != null && fromReader == null) {
            if (state.playerFromReader != null && fromReader == null) {
                state.playerFromReader = null
                state.showsPlayer = false
            }
        }
        LaunchedEffect(app.playback == null && fromReader == null) {
            if (app.playback == null && fromReader == null) state.showsPlayer = false
        }

        // The books from the reader's files: the route says which one's reader
        // is over this window, and the root presents it — and takes it down
        // when the route lets it go (the book removed, a server book pushed).
        val localRoute = environment.localRoute
        val local = environment.local
        if (localRoute != null && local != null) {
            LaunchedEffect(localRoute, local) { localRoute.observe(app, local, this) }
            LaunchedEffect(rootNav, localRoute) {
                snapshotFlow { localRoute.openBook }.collect { uuid ->
                    val reader = rootNav.currentBackStackEntry?.takeIf { it.destination.hasRoute<ReaderRoute>() }?.toRoute<ReaderRoute>()
                    when {
                        // Another book's reader over an open one replaces it: the
                        // navigation's single-top launch pops the old route.
                        uuid != null && reader?.bookUuid != uuid -> actions.openReader(uuid, local = true)
                        uuid == null && reader?.local == true -> rootNav.popBackStack(RootRoute, inclusive = false)
                    }
                }
            }
            // A tapped answer for one of those books: not in the catalogue, so
            // it comes to the local route rather than the app's pending book.
            LaunchedEffect(localRoute) {
                snapshotFlow { LocalBookRequests.shared.pending }.collect {
                    LocalBookRequests.shared.take()?.let(localRoute::open)
                }
            }
        }

        // A link to another book arriving while a reader is up takes the
        // reader down, so the tabs underneath can open the link's book; a
        // link to the book already being read is that book, and is dropped.
        LaunchedEffect(rootNav, app) {
            snapshotFlow { app.pendingBook }.collect { pending ->
                pending ?: return@collect
                val reader = rootNav.currentBackStackEntry?.takeIf { it.destination.hasRoute<ReaderRoute>() }?.toRoute<ReaderRoute>()
                when {
                    reader == null -> Unit
                    reader.bookUuid == pending.uuid || app.visibleReaderUuid == pending.uuid -> app.discardPendingBook()
                    else -> {
                        // The route mirrors the stack: left holding the book
                        // just popped, a tap on that book's row would assign
                        // the value it already has and open nothing.
                        if (reader.local) localRoute?.openBook = null
                        rootNav.popBackStack(RootRoute, inclusive = false)
                    }
                }
            }
        }

        CompositionLocalProvider(LocalShellActions provides actions) {
            Box(Modifier.fillMaxSize().background(Palette.paper)) {
                NavHost(
                    navController = rootNav,
                    startDestination = RootRoute,
                    enterTransition = { fadeIn(tween(200)) },
                    exitTransition = { fadeOut(tween(200)) },
                ) {
                    composable<RootRoute> { PhaseSwitch(state) }
                    composable<ReaderRoute>(
                        // A full-screen cover: up from the bottom, and back down.
                        enterTransition = { slideInVertically(tween(320)) { it } },
                        exitTransition = { fadeOut(tween(200)) },
                        popEnterTransition = { fadeIn(tween(200)) },
                        popExitTransition = { slideOutVertically(tween(320)) { it } },
                    ) { entry ->
                        val route = entry.toRoute<ReaderRoute>()
                        ReaderScreen(
                            bookUuid = route.bookUuid,
                            local = route.local,
                            onClose = {
                                if (route.local) localRoute?.openBook = null
                                rootNav.popBackStack()
                            },
                            onOpenPlayer = actions::showPlayerFromReader,
                        )
                    }
                }
                // The full player, over the tabs or the reader alike: the
                // reader's waveform raises it as the mini bar does.
                if (state.showsPlayer) {
                    PlayerSheet(
                        onDismiss = {
                            state.showsPlayer = false
                            state.playerFromReader = null
                        },
                        onReadAlong = {
                            state.showsPlayer = false
                            app.playbackBook?.let { actions.openReader(it.uuid, local = it.isLocal) }
                        },
                        fromReader = fromReader,
                    )
                }
            }
        }
    }
}

/** The phase's screen, decided in one place a test can ask (`RootScreen.forPhase`). */
@Composable
private fun PhaseSwitch(state: RootState) {
    val environment = LocalAppEnvironment.current
    val app = environment.app
    // This window's place in the flow of a reader without Storyteller: the
    // list is the root while signed out once the reader has chosen it —
    // remembered by the route, so a reader with no server lands on their books
    // every launch — and "Add your books" stands before it the first time.
    // A window without the route (a test's) keeps the list for itself.
    val route = environment.localRoute
    var ownShowsList by rememberSaveable { mutableStateOf(false) }
    fun useWithoutStoryteller() {
        if (route != null) route.useWithoutStoryteller(hasAnything = environment.local?.hasAnything == true) else ownShowsList = true
    }
    // "Connect to a Storyteller server", Back on "Add your books", and a
    // sign-in the reader started: the form, for now.
    fun showSignIn() {
        if (route != null) route.showSignIn() else ownShowsList = false
    }
    LaunchedEffect(app.phase) {
        if (route == null && app.phase == AppModel.Phase.READY) ownShowsList = false
    }
    val screen = RootScreen.forPhase(app.phase, route?.showsList ?: ownShowsList, route?.showsAddBooks == true)
    when (screen) {
        // Deliberately no content, painted in the app's own ground: the
        // launch, this and the library are one continuous colour.
        RootScreen.LAUNCHING -> Box(Modifier.fillMaxSize().background(Palette.paper))
        RootScreen.SIGN_IN -> SignInScreen(
            onWithoutStoryteller = if (environment.localBooksAvailable) ::useWithoutStoryteller else null,
            onStartingSignIn = ::showSignIn,
        )
        // The first time a reader chooses to do without Storyteller, with
        // nothing here yet: the two ways to add a book.
        RootScreen.ADD_BOOKS -> AddBooksScreen(onBack = ::showSignIn)
        RootScreen.LOCAL_BOOKS -> LocalBooksScreen(standalone = true, onConnectServer = ::showSignIn)
        RootScreen.LIBRARY -> LibraryShell(state)
    }
    // Signed out, or off to the books from the reader's files: the library's
    // chosen book goes with it, as it did when it lived in the shell.
    val inLibrary = screen == RootScreen.LIBRARY
    LaunchedEffect(inLibrary) { if (!inLibrary) state.splitSelection = SplitBookSelection() }
}

/** The root's own state, shared with the shell it draws. */
class RootState {
    /** The full player, which the mini bar's tap and a "Now Playing" raise. */
    var showsPlayer: Boolean by mutableStateOf(false)

    /**
     * The reader whose waveform raised the player, or null when the mini bar
     * or a book's page did. The reader's sheet is about the reader's book,
     * started or not; the others are about whatever is playing.
     */
    var playerFromReader: ReaderModel? by mutableStateOf(null)

    /**
     * A request to show the Library tab from its root, bumped by each and
     * reset by the shell once it has acted, so a shell that comes back (after
     * a reader closes, or a sign-in) does not act on one already spent.
     */
    var libraryRootRequests: Int by mutableStateOf(0)

    /**
     * The book beside the shelf on a foldable's inner display (1.12.1), and
     * what the split held. Here rather than in the shell: the reader is a
     * destination of the root's, and while it is open the shell, and every
     * plain `remember` in it, is gone, so the book chosen would be forgotten
     * and a fold while reading never caught up. On the iPhone it is the root
     * view's state too.
     */
    var splitSelection: SplitBookSelection by mutableStateOf(SplitBookSelection())
}

/** What a screen can ask of the root. */
private class RootActions(
    private val rootNav: NavHostController,
    private val state: RootState,
    private val app: AppModel,
) : ShellActions {
    override fun openReader(bookUuid: String, local: Boolean) {
        state.showsPlayer = false
        state.playerFromReader = null
        rootNav.navigate(ReaderRoute(bookUuid, local)) { launchSingleTop = true }
    }

    override fun showPlayer() {
        state.playerFromReader = null
        if (app.playback != null) state.showsPlayer = true
    }

    /**
     * The player for the book on screen, raised from its reader: its own
     * read-along even before anything has played, so the sheet can show where
     * Play would begin rather than the start of the book.
     */
    fun showPlayerFromReader() {
        val reader = app.visibleReader?.takeIf { it.hasNarration }
        state.playerFromReader = reader
        if (reader != null || app.playback != null) state.showsPlayer = true
    }

    override fun showLibrary(fromReading: LibraryArrangement.Shelf?) {
        app.showLibrary(fromReading = fromReading)
        state.libraryRootRequests += 1
    }
}

/** The root's first destination: the phase's screen. */
@kotlinx.serialization.Serializable
data object RootRoute
