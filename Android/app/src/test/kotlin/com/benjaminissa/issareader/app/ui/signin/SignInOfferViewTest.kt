package com.benjaminissa.issareader.app.ui.signin

import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.benjaminissa.issareader.app.model.SignInForm
import com.benjaminissa.issareader.app.model.SignInGreeting
import com.benjaminissa.issareader.core.networking.ServerAddress
import com.benjaminissa.issareader.ui.IssaTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.net.URI

/**
 * The sign-in form's plain-HTTP offer: shown only when there is one, worded
 * so the button itself says the address is not encrypted, and pressing it is
 * the only way it is taken.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w402dp-h1960dp-xxhdpi")
class SignInOfferViewTest {
    @get:Rule
    val compose = createComposeRule()

    private val offer = ServerAddress.CleartextOffer(
        tried = URI("https://storyteller.test"),
        offered = URI("http://storyteller.test:8001"),
    )

    private fun show(
        offer: ServerAddress.CleartextOffer?,
        connecting: Boolean = false,
        address: String = "https://storyteller.test",
        onContinue: () -> Unit = {},
        onDeviceCode: () -> Unit = {},
        onAccept: () -> Unit = {},
    ) = compose.setContent {
        IssaTheme(darkTheme = false) {
            ServerForm(
                address = address,
                onAddressChange = {},
                loadError = null,
                offer = offer,
                signInNote = null,
                connecting = connecting,
                onAcceptOffer = onAccept,
                onContinue = onContinue,
                onDeviceCode = onDeviceCode,
                onWithoutStoryteller = null,
            )
        }
    }

    @Test
    fun `the offer names both addresses and its button takes it`() {
        var taken = 0
        show(offer) { taken += 1 }

        compose.onNodeWithTag("text.cleartextOffer").assertExists()
        compose.onNodeWithText(SignInForm.offerText(offer)).assertExists()
        compose.onNodeWithText("Use http://storyteller.test:8001 (not encrypted)").assertExists()
        assertEquals("taken before it was pressed", 0, taken)

        compose.onNodeWithTag("button.useCleartext").performClick()

        assertEquals(1, taken)
    }

    /**
     * While the taken offer connects, the form is in the state Continue puts
     * it in: the bare address with its "Not encrypted" line, "Connecting…",
     * and nothing else to press, so no second press starts a browser or a
     * device code meanwhile.
     */
    @Test
    fun `while the offer connects nothing else can be pressed`() {
        var pressed = 0
        show(offer = null, connecting = true, address = "storyteller.test", onContinue = { pressed += 1 }, onDeviceCode = { pressed += 1 })

        compose.onNodeWithText("Not encrypted", substring = true).assertExists()
        compose.onNodeWithText("Connecting…").assertIsNotEnabled()
        compose.onNodeWithText("Use a device code").assertIsNotEnabled()
        compose.onNodeWithText("Connecting…").performClick()
        compose.onNodeWithText("Use a device code").performClick()
        assertEquals("a press went through while connecting", 0, pressed)
    }

    @Test
    fun `with no offer there is no button`() {
        show(null)
        assertEquals(0, compose.onAllNodesWithTag("button.useCleartext").fetchSemanticsNodes().size)
        assertEquals(0, compose.onAllNodesWithTag("text.cleartextOffer").fetchSemanticsNodes().size)
    }
}

/**
 * The sign-in form as 1.11.0 draws it: who it welcomes, and the way in for a
 * reader with no server.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w402dp-h1960dp-xxhdpi")
class SignInFormViewTest {
    @get:Rule
    val compose = createComposeRule()

    private fun show(greeting: SignInGreeting, address: String = "", onWithoutStoryteller: (() -> Unit)? = {}) = compose.setContent {
        IssaTheme(darkTheme = false) {
            ServerForm(
                address = address,
                onAddressChange = {},
                loadError = null,
                offer = null,
                signInNote = null,
                connecting = false,
                onAcceptOffer = {},
                onContinue = {},
                onDeviceCode = {},
                onWithoutStoryteller = onWithoutStoryteller,
                greeting = greeting,
            )
        }
    }

    @Test
    fun `a first visit is welcomed, and a return is welcomed back`() {
        show(SignInGreeting.FIRST)
        compose.onNodeWithText("Welcome.").assertExists()
        compose.onNodeWithText("Connect to your Storyteller server for your library, sync and read-along.").assertExists()
        compose.onNodeWithText("ISSA READER").assertExists()
        compose.onNodeWithText("SERVER").assertExists()
        compose.onNodeWithText("Your library's own sign-in page opens, then you land back here.").assertExists()
    }

    @Test
    fun `a reader who has signed in before is welcomed back`() {
        show(SignInGreeting.RETURNING)
        compose.onNodeWithText("Welcome back.").assertExists()
        compose.onNodeWithText("Connect to your server and pick up exactly where the narrator left off.").assertExists()
    }

    /** Enabled whatever the address field says: it has nothing to do with a server. */
    @Test
    fun `the way in without Storyteller is a button of its own, and needs no address`() {
        var taken = 0
        show(SignInGreeting.FIRST, address = "") { taken += 1 }
        compose.onNodeWithText("Continue in browser").assertIsNotEnabled()
        compose.onNodeWithText("Use a device code").assertIsNotEnabled()
        compose.onNodeWithText("Read your own EPUB files, or browse an OPDS catalog.").assertExists()

        compose.onNodeWithTag("button.withoutStoryteller").performClick()
        assertEquals(1, taken)
        compose.onNodeWithText("Use Issa Reader without Storyteller").assertExists()
        assertEquals(0, compose.onAllNodesWithTag("link.readFromFiles").fetchSemanticsNodes().size)
    }

    @Test
    fun `where there are no books on the device to go to, there is no button`() {
        show(SignInGreeting.FIRST, onWithoutStoryteller = null)
        assertEquals(0, compose.onAllNodesWithTag("button.withoutStoryteller").fetchSemanticsNodes().size)
    }
}
