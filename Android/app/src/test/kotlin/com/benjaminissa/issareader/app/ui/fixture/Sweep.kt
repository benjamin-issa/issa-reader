package com.benjaminissa.issareader.app.ui.fixture

import com.benjaminissa.issareader.app.local.LocalBooksRoute
import com.benjaminissa.issareader.app.local.LocalLibrary
import androidx.compose.runtime.Composable
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.test.core.app.ApplicationProvider
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskVoiceSession
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.RecordingMicrophone
import com.benjaminissa.issareader.app.ask.ScriptedVoiceCapture
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.BrowserSignInModel
import com.benjaminissa.issareader.app.model.CoverCache
import com.benjaminissa.issareader.app.model.CustomFonts
import com.benjaminissa.issareader.app.model.DeviceSignInModel
import com.benjaminissa.issareader.app.model.FontImport
import com.benjaminissa.issareader.app.model.NowPlayingController
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignInHistory
import com.benjaminissa.issareader.app.processStorageRoot
import com.benjaminissa.issareader.app.reader.ReaderServices
import com.benjaminissa.issareader.app.ui.reader.QuietBackend
import com.benjaminissa.issareader.app.ui.reader.ReaderEnvironment
import com.benjaminissa.issareader.app.ui.shell.AppEnvironment
import com.benjaminissa.issareader.app.ui.shell.FoldedDisplay
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.core.StorageRoot
import com.benjaminissa.issareader.core.auth.HttpDeviceGrantTransport
import com.benjaminissa.issareader.core.networking.MonitoredReachability
import com.benjaminissa.issareader.playback.MicrophoneSession
import com.benjaminissa.issareader.render.android.ReaderFonts
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.awaitCancellation
import okhttp3.OkHttpClient

/**
 * The layout sweep's app: an [AppEnvironment] in front of [FixtureServer], on
 * the main thread as the app's is, with its files in [root].
 *
 * Signed in, the keychain holds the fixture's token and the last server is
 * the fixture's, so the launch restore takes the real signed-in path and the
 * library arrives over HTTP. Signed out, nothing is stored, as the iPhone's
 * sweep launches its sign-in screen with `-issa.lastServer ""`.
 */
object Sweep {
    /** The three iPhones the sweep's contact sheets are drawn at, in points. */
    data class Device(val name: String, val width: Int, val height: Int)

    val SE = Device("iphone-se3", 375, 667)
    val PRO = Device("iphone-17-pro", 402, 874)
    val PRO_MAX = Device("iphone-17-pro-max", 440, 956)

    /** And the two widths most Android phones are: a compact one, and the Pixel's. */
    val COMPACT = Device("android-compact", 360, 800)
    val PIXEL = Device("android-pixel", 412, 915)

    /**
     * A book-style foldable's inner display, open: a Galaxy Z Fold's, 707 by
     * 823, with its hinge down the middle (1.12.1).
     */
    val FOLD = Device("android-fold", 707, 823)

    /**
     * The sweep's compose rule, on a foldable's inner display when [fold] is
     * set: every composition it sets is drawn inside the display's fold, open
     * flat with its hinge down the middle ([FoldedDisplay]).
     */
    fun display(rule: ComposeContentTestRule, fold: Boolean): ComposeContentTestRule =
        if (fold) Folded(rule) else rule

    @OptIn(ExperimentalTestApi::class)
    private class Folded(private val rule: ComposeContentTestRule) : ComposeContentTestRule by rule {
        override fun setContent(composable: @Composable () -> Unit) = rule.setContent { FoldedDisplay { composable() } }
    }

    /**
     * The process's storage root, the one the model suites share: the download
     * service settles on its Books directory once per process, and the app's
     * suites run in one, so every one of them has to use the same root. Made
     * the root again for each test, with the fixture's downloads planted
     * afresh, because a model test empties it after itself.
     */
    private fun useStorage(planted: Boolean) {
        val storage = processStorageRoot
        // Emptied first, as the model suites empty it around themselves: the
        // library store lives here too, and a position an earlier test saved
        // (a book opened in the reader) changed which book Continue showed.
        storage.listFiles()?.forEach { it.deleteRecursively() }
        StorageRoot.configure(root = File(storage, "files"), caches = File(storage, "caches"), isPurgeable = false)
        if (planted) FixtureLibrary.plantDownloads()
    }

    /**
     * @param root this test's own files: its cover cache. The books on the
     *   device are the process's (see [useStorage]).
     * @param signedInBefore whether anyone has signed in on this install,
     *   which is what the sign-in form's greeting turns on.
     * @param live the client to reach a real server by, in place of the
     *   fixture: nothing is planted then (`LiveServerTest`).
     */
    fun environment(
        root: File,
        signedIn: Boolean,
        local: LocalLibrary? = null,
        localRoute: LocalBooksRoute? = null,
        localBook: (String) -> com.benjaminissa.issareader.app.ui.reader.LocalReaderBook? = { null },
        signedInBefore: Boolean = false,
        live: OkHttpClient? = null,
    ): AppEnvironment {
        useStorage(planted = live == null)
        val http = live ?: FixtureServer.client
        val defaults = InMemoryKeyValueStore()
        if (signedIn) defaults.putString("issa.lastServer", FixtureServer.SERVER)
        if (signedInBefore) SignInHistory.noteSignedIn(defaults)
        val tokens = InMemoryTokens(signedIn)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        val app = AppModel(
            keychain = tokens,
            defaults = defaults,
            reachability = MonitoredReachability(),
            scope = scope,
            makeSession = { Session(it, tokens, http = http) },
            probeClient = http,
        )
        val covers = CoverCache(File(root, "caches/Covers"))
        val nowPlaying = NowPlayingController(scope)
        // As the graph wires them.
        app.nowPlayingController = nowPlaying
        nowPlaying.history = app.history
        val settings = PlaybackSettings(defaults)
        app.history.keeping = { settings.historyKeeping }
        val fonts = ReaderFonts(ApplicationProvider.getApplicationContext())
        // The reader's services, as the graph hands the app its own: a book
        // opened here lays out in the real reader and plays into nothing.
        app.readerServices = ReaderServices(scope = scope, fonts = fonts, makeMediaBackend = { QuietBackend() })
        // "Add a font…", over this test's own faces and fonts folder.
        val fontImport = FontImport(CustomFonts(fonts, directory = { File(root, "Fonts") }), contentResolver = null)
        return AppEnvironment(
            app = app,
            nowPlaying = nowPlaying,
            settings = settings,
            browserSignIn = { url -> BrowserSignInModel(url, scope, isSupported = { true }) { awaitCancellation() } },
            deviceSignIn = { url -> DeviceSignInModel(url, scope) { HttpDeviceGrantTransport(url, http) } },
            isBrowserSupported = { true },
            // The way in without Storyteller is offered wherever there is a
            // library on the device to go to, as in the app.
            localBooksAvailable = local != null,
            covers = { covers },
            readerEnvironment = { ReaderEnvironment(settings, fonts, defaults, scope, app, nowPlaying, fontImport = fontImport) },
            fontImport = fontImport,
            localBook = localBook,
            local = local,
            localRoute = localRoute,
            versionText = "1.5.1 (52)",
            // Settings carries Ask's section, as the iPhone's sweep shows it:
            // off, so nothing is asked of the stand-in for Gemini Nano.
            // On a phone with a speech recogniser of its own, as most the
            // sheets are compared with are: Ask AI's page says what a spoken
            // question sends only where one can be asked.
            ask = AskCoordinator(
                settings, CountingPlatform(), defaults, scope, AskIndexStore(File(root, "Ask")),
                voice = AskVoiceSession(ScriptedVoiceCapture(scope), MicrophoneSession(RecordingMicrophone(), scope), scope),
            ),
        )
    }
}
