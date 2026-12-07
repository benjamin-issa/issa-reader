package com.benjaminissa.issareader.app.ui.signin

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.catalogs.CatalogCopy
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.BrowserSignInModel
import com.benjaminissa.issareader.app.model.DeviceSignInModel
import com.benjaminissa.issareader.app.model.SignInForm
import com.benjaminissa.issareader.app.model.SignInGreeting
import com.benjaminissa.issareader.app.ui.catalogs.BoardCaption
import com.benjaminissa.issareader.app.ui.catalogs.BoardField
import com.benjaminissa.issareader.app.ui.catalogs.BoardFilledButton
import com.benjaminissa.issareader.app.ui.catalogs.BoardLabel
import com.benjaminissa.issareader.app.ui.catalogs.BoardLink
import com.benjaminissa.issareader.app.ui.catalogs.BoardOutlinedButton
import com.benjaminissa.issareader.app.ui.catalogs.BoardTone
import com.benjaminissa.issareader.app.ui.catalogs.BoardType
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.core.networking.ServerAddress
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.WrappingText
import kotlinx.coroutines.launch
import java.net.URI

/**
 * Server address, then how to sign in: Swift's `SignInView`.
 *
 * Two routes, both ending in `AppModel.adopt`. The browser is the answer for
 * nearly everyone: the server's own sign-in page offers a password and every
 * identity provider its operator configured, and hands a token straight
 * back. The device code stays for when a browser cannot hand a sign-in back.
 * The client never implements an OIDC client and names no provider.
 *
 * One screen for every signed-out phase, the session-ended notice included, so
 * the screen a tap started in is the one still showing when its work ends.
 *
 * @param onWithoutStoryteller "Use Issa Reader without Storyteller": the way
 *   in for a reader with no server, shown only where that flow exists.
 */
@Composable
fun SignInScreen(onWithoutStoryteller: (() -> Unit)? = null, onStartingSignIn: () -> Unit = {}) {
    val environment = LocalAppEnvironment.current
    val app = environment.app
    // "Welcome." to an install nobody has signed in on, "Welcome back." to
    // one somebody has. Read once, as the form appears.
    val greeting = remember { SignInGreeting.of(app.hasSignedInBefore) }
    var route by remember { mutableStateOf<SignInRoute>(SignInRoute.Address) }
    var address by rememberSaveable { mutableStateOf("") }
    var connecting by remember { mutableStateOf(false) }
    // Why the reader is back here when the browser route ended without a
    // token or an error — a real outcome that used to render as nothing.
    var signInNote by rememberSaveable { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) { if (address.isEmpty()) address = app.serverAddress }

    // The URL the session is actually talking to, not a re-derivation of the
    // text: `connect` resolves a bare hostname by probing.
    fun serverUrl(): URI? = app.session?.serverUrl ?: AppModel.normalizeServerUrl(app.serverAddress)

    // Run on the app's scope, as Swift's unstructured `Task` is: a successful
    // sign-in replaces this screen, and its work must not die with it.
    fun startSignIn(destination: SignInDestination) {
        app.scope.launch {
            connecting = true
            try {
                signInNote = null
                // A sign-in the reader started is the screen they asked for.
                onStartingSignIn()
                if (address.isEmpty()) address = app.serverAddress
                app.connect(address)
                // A stored token may have signed us straight in.
                if (app.phase == AppModel.Phase.READY) return@launch
                // The stored address gave no answer and the form is offering
                // the plain-HTTP one: nothing goes anywhere until that is taken.
                if (app.cleartextOffer != null) return@launch
                val url = serverUrl() ?: return@launch
                // Only when the connect actually succeeded: its early returns
                // leave the previous session in place.
                if (app.loadError != null) return@launch
                when (destination) {
                    SignInDestination.BROWSER -> route = SignInRoute.Browser(environment.browserSignIn(url))
                    SignInDestination.DEVICE_CODE -> {
                        val model = environment.deviceSignIn(url)
                        route = SignInRoute.Pairing(model)
                        model.begin()
                    }
                }
            } finally {
                connecting = false
            }
        }
    }

    /**
     * The reader pressed the button that says the address is not encrypted.
     * The field shows the address now stored, with its "Not encrypted" line,
     * and the form is in the same in-progress state Continue puts it in, so
     * no second press starts a browser or a device code meanwhile.
     */
    fun acceptOffer() {
        if (connecting) return
        val offer = app.takeCleartextOffer() ?: return
        address = app.serverAddress
        signInNote = null
        connecting = true
        app.scope.launch {
            try {
                app.connectTakenOffer(offer)
            } finally {
                connecting = false
            }
        }
    }

    /** The flow the token came from is stopped once it has handed one over. */
    fun adopt(token: String, browser: BrowserSignInModel? = null) {
        app.scope.launch {
            app.adopt(token)
            browser?.cancel()
            // Only when it did not work: a successful adopt ends at READY and
            // the root swaps this whole screen out.
            if (app.phase != AppModel.Phase.READY) route = SignInRoute.Address
        }
    }

    val serverLabel = serverUrl()?.toString() ?: app.serverAddress
    SignInFrame {
        val current = route
        if (app.phase == AppModel.Phase.EXPIRED && current is SignInRoute.Address) {
            ExpiredNotice(
                app.serverAddress,
                onSignInAgain = { startSignIn(SignInDestination.BROWSER) },
                onWithoutStoryteller = onWithoutStoryteller,
            )
            return@SignInFrame
        }
        when (current) {
            SignInRoute.Address -> ServerForm(
                greeting = greeting,
                address = address,
                onAddressChange = { address = it },
                loadError = app.loadError,
                offer = app.cleartextOffer,
                signInNote = signInNote,
                connecting = connecting,
                onAcceptOffer = ::acceptOffer,
                onContinue = { startSignIn(SignInDestination.BROWSER) },
                onDeviceCode = { startSignIn(SignInDestination.DEVICE_CODE) },
                onWithoutStoryteller = onWithoutStoryteller,
            )
            is SignInRoute.Browser -> BrowserSignInView(
                model = current.model,
                serverAddress = serverLabel,
                onGranted = { token -> adopt(token, current.model) },
                onCancel = { note ->
                    // Cancelled here, where the route is actually left.
                    current.model.cancel()
                    signInNote = note
                    route = SignInRoute.Address
                },
                onUseDeviceCode = {
                    current.model.cancel()
                    startSignIn(SignInDestination.DEVICE_CODE)
                },
            )
            is SignInRoute.Pairing -> DeviceCodeView(
                model = current.model,
                onGranted = { token -> adopt(token) },
                onCancel = {
                    current.model.cancel()
                    route = SignInRoute.Address
                },
            )
        }
    }
}

/** Where the reader is, carrying the model that route needs. */
private sealed interface SignInRoute {
    data object Address : SignInRoute
    data class Browser(val model: BrowserSignInModel) : SignInRoute
    data class Pairing(val model: DeviceSignInModel) : SignInRoute
}

/** Which way in a tap asked for; neither can be entered without a resolved server. */
private enum class SignInDestination { BROWSER, DEVICE_CODE }

/**
 * The paper, and the content at most 460 wide, 32 in from the edges, centred
 * in the height when it fits and scrolling when it does not — the device
 * code's screen is taller than a small phone.
 */
@Composable
private fun SignInFrame(content: @Composable () -> Unit) {
    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .background(Palette.paper)
            .testTag("screen.signIn")
            .safeDrawingPadding()
            .imePadding(),
    ) {
        val viewport = maxHeight
        Box(
            Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState()),
            contentAlignment = Alignment.TopCenter,
        ) {
            Box(
                Modifier
                    .heightIn(min = viewport)
                    .widthIn(max = 460.dp)
                    .fillMaxWidth()
                    .padding(Metrics.spacing32)
                    .testTag("content.signIn"),
                contentAlignment = Alignment.CenterStart,
            ) {
                content()
            }
        }
    }
}

/**
 * Shown when a token has gone stale, rather than dropping the reader back to
 * a blank field. In the form's own type and colours: "Sign in again" leads to
 * the form's routes, and backing out of one lands on the form itself.
 */
@Composable
private fun ExpiredNotice(server: String, onSignInAgain: () -> Unit, onWithoutStoryteller: (() -> Unit)?) {
    Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing24)) {
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            BoardLabel("Signed out", color = Palette.accentText)
            WrappingText("Your session has ended.", style = BoardType.title, color = Palette.ink, modifier = Modifier.semantics { heading() })
            WrappingText(
                "Sessions last about a month. Your library and downloads are still here — sign in again to carry on.",
                style = BoardType.body,
                color = Palette.inkSecondary,
            )
        }
        Text(server, style = BoardType.body.copy(fontFamily = FontFamily.Monospace), color = Palette.inkCaption)
        Column {
            BoardFilledButton("Sign in again", onSignInAgain, Modifier.testTag("button.signInAgain"))
            // A small link here, where the form has a button: this reader
            // already has a server.
            if (onWithoutStoryteller != null) {
                BoardLink(
                    CatalogCopy.WITHOUT_STORYTELLER,
                    onClick = onWithoutStoryteller,
                    modifier = Modifier.padding(top = Metrics.spacing8).testTag("link.withoutStoryteller"),
                )
            }
        }
    }
}

/**
 * The address form, as 1.11.0's design draws it: eleven things in one
 * column, in groups 24 apart, with what the server said and the plain-HTTP
 * offer when there is one. Internal for its tests.
 */
@Composable
internal fun ServerForm(
    address: String,
    onAddressChange: (String) -> Unit,
    loadError: String?,
    offer: ServerAddress.CleartextOffer?,
    signInNote: String?,
    connecting: Boolean,
    onAcceptOffer: () -> Unit,
    onContinue: () -> Unit,
    onDeviceCode: () -> Unit,
    onWithoutStoryteller: (() -> Unit)?,
    greeting: SignInGreeting = SignInGreeting.RETURNING,
) {
    Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing24)) {
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            BoardLabel("Issa Reader", color = Palette.accentText)
            Text(greeting.title, style = BoardType.title, color = Palette.ink, modifier = Modifier.semantics { heading() })
            WrappingText(greeting.lead, style = BoardType.body, color = Palette.inkSecondary)
        }
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            BoardLabel("Server")
            // Named "Server", as the Swift field's label is: the prompt is an
            // example, not a name, and a screen reader is told both.
            BoardField(
                value = address,
                onValueChange = onAddressChange,
                label = "Server",
                placeholder = "https://yourlibrary.com",
                modifier = Modifier.testTag("field.serverAddress"),
                keyboardOptions = KeyboardOptions(
                    capitalization = KeyboardCapitalization.None,
                    autoCorrectEnabled = false,
                    keyboardType = KeyboardType.Uri,
                    imeAction = ImeAction.Go,
                ),
                keyboardActions = KeyboardActions(onGo = { if (address.isNotEmpty() && !connecting) onContinue() }),
            )
            BoardCaption("Your library's web address. On your own network it might look like 192.168.1.10:8001.")
            // From the field, not from the session: the fact is about the
            // address being typed.
            if (SignInForm.isCleartext(address)) {
                BoardCaption("Not encrypted — this server is on http://.", color = Palette.alert)
            }
        }
        // The server's answer, then this attempt's: two slots, because they
        // say different things.
        if (loadError != null) BoardCaption(loadError, color = Palette.alert)
        // Only ever offered: the button names the address and says it is not
        // encrypted, and nothing is sent there until it is pressed. The same
        // red-edged button a catalog's plain-HTTP sign-in is behind: one look
        // for "this sends a credential in the clear".
        if (offer != null) {
            Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                BoardCaption(SignInForm.offerText(offer), color = Palette.alert, modifier = Modifier.testTag("text.cleartextOffer"))
                BoardOutlinedButton(
                    SignInForm.offerButton(offer),
                    onClick = onAcceptOffer,
                    enabled = !connecting,
                    tone = BoardTone.WARNING,
                    modifier = Modifier.testTag("button.useCleartext"),
                )
            }
        }
        if (signInNote != null) BoardCaption(signInNote, color = Palette.inkSecondary)

        // The one way in the design puts forward: the browser is the button
        // and the device code is a link.
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8 + 2.dp)) {
            BoardFilledButton(
                if (connecting) "Connecting…" else "Continue in browser",
                onClick = onContinue,
                enabled = address.isNotEmpty() && !connecting,
                working = connecting,
                trailingIcon = Symbols.arrowUpRight,
                dimsWhenDisabled = false,
            )
            BoardCaption(
                "Your library's own sign-in page opens, then you land back here.",
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            // A link rather than a second button, and still a full-width
            // target: demoting it in the hierarchy must not demote it as
            // something to hit.
            BoardLink("Use a device code", onClick = onDeviceCode, enabled = address.isNotEmpty() && !connecting)
        }
        // A line, the word "or", and a line: what is above is for a reader
        // with a server, and what is below for one without.
        if (onWithoutStoryteller != null) {
            Row(
                Modifier.clearAndSetSemantics {},
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Box(Modifier.weight(1f).height(1.dp).background(Palette.borderStrong))
                BoardCaption("or")
                Box(Modifier.weight(1f).height(1.dp).background(Palette.borderStrong))
            }
            // A button of the form's own weight since 1.11.0, where it was a
            // quiet link under the device code's: the form's first question
            // is "do you have a Storyteller server", and "no" deserves as
            // plain an answer as "yes". Enabled whatever the address field
            // says; it has nothing to do with a server.
            Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                BoardOutlinedButton(
                    CatalogCopy.WITHOUT_STORYTELLER,
                    onClick = onWithoutStoryteller,
                    leadingIcon = Symbols.booksVertical,
                    modifier = Modifier.testTag("button.withoutStoryteller"),
                )
                BoardCaption(CatalogCopy.WITHOUT_STORYTELLER_CAPTION, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
            }
        }
    }
}
