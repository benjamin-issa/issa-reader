package com.benjaminissa.issareader.app.ui.settings

import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.PendingSignIn
import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.app.ui.ask.AskCircleIcon
import com.benjaminissa.issareader.app.ui.ask.AskDisclosure
import com.benjaminissa.issareader.app.ui.ask.AskPill
import com.benjaminissa.issareader.app.ui.ask.CircleTints
import com.benjaminissa.issareader.app.ui.ask.Fact
import com.benjaminissa.issareader.app.ui.ask.PillStyle
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.modelGroups
import com.benjaminissa.issareader.ui.ButtonRow
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperRowFrame
import com.benjaminissa.issareader.ui.SettingsFooter
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.paperSection

/*
 * Sign in with ChatGPT: Swift's `ChatGPTConnect.swift` (09, 10, 11).
 *
 * The consent comes first now: what is sent, to whom, against which limit,
 * and whose policy governs it, with "Agree and Sign In" — then OpenAI's page
 * in the browser — then the model, and whether ChatGPT is where questions
 * start. The session is stored only on "Connect ChatGPT".
 *
 * The sign-in under way is the coordinator's (`AskCoordinator.pendingSignIn`),
 * in memory only: the browser is in front for most of it, and this screen
 * may be rebuilt before the reader is back. Leaving the screen abandons it.
 */

/**
 * @param onUseKey "Use an API Key Instead": OpenAI's key page.
 * @param onDone the sign-in is stored: back to Ask AI.
 */
@Composable
internal fun ChatGPTConnect(coordinator: AskCoordinator, onBack: () -> Unit, onUseKey: () -> Unit, onDone: () -> Unit) {
    val pending = coordinator.pendingSignIn
    // A sign-in this phone can no longer read says so as the screen opens.
    var notice by remember { mutableStateOf(if (coordinator.keys.needsSignInAgain(ProviderKind.OPENAI)) signInUnreadable() else null) }
    // Leaving the screen is backing out: a browser still open stops being
    // waited for, and a session issued but never agreed to is let go of. A
    // screen torn down with its activity has not been left — the phone was
    // turned while the browser was in front — and its sign-in goes on.
    val activity = LocalActivity.current
    DisposableEffect(coordinator) {
        onDispose {
            val tornDown = (activity as? LifecycleOwner)?.lifecycle?.currentState == Lifecycle.State.DESTROYED
            if (!tornDown) coordinator.abandonChatGptSignIn()
        }
    }

    val ready = pending as? PendingSignIn.Ready
    if (ready != null) {
        // A reader already connected to OpenAI keeps the model they chose.
        var chosen by remember(ready) { mutableStateOf(coordinator.modelToTick(ProviderKind.OPENAI, ready.models)) }
        // Whether "Other models" is unfolded: decided as the list arrives,
        // and the reader's from then on.
        var othersOpen by remember(ready) { mutableStateOf(ProviderKind.OPENAI.modelGroups(ready.models, chosen).othersStartOpen) }
        // As for a key: a new account starts as the default, a sign-in that
        // replaces OpenAI's key or sign-in starts where the reader left it.
        var makeDefault by remember(ready) {
            mutableStateOf(if (coordinator.isReplacement(ProviderKind.OPENAI)) coordinator.isStoredDefault(ProviderKind.OPENAI) else true)
        }
        // Back from the models lets the session go and returns to the start.
        BackHandler { coordinator.abandonChatGptSignIn() }
        SettingsPage(
            title = AskAICopy.MODEL_TITLE,
            onBack = { coordinator.abandonChatGptSignIn() },
            largeTitle = false,
            listTag = "screen.aiKey",
            // Everything that finishes the page, fixed under the list rather
            // than at the end of it. What was sent was agreed to before the
            // browser opened, so there is no consent sentence here.
            bottomBar = {
                AskPinnedBar(details = { MakeDefaultSwitch(AskAICopy.CHATGPT_TITLE, makeDefault) { makeDefault = it } }) {
                    AskPill(
                        AskAICopy.CHATGPT_CONNECT,
                        onClick = {
                            val model: ProviderModel = chosen ?: return@AskPill
                            // Stored only now. One that could not be is let go
                            // of by the coordinator, and the reader starts again.
                            if (coordinator.finishChatGptSignIn(model, makeDefault)) onDone() else notice = signInNotSaved()
                        },
                        enabled = chosen != null,
                        fillWidth = true,
                        modifier = Modifier.testTag("aiKey.agree"),
                    )
                }
            },
        ) {
            modelChoices(ProviderKind.OPENAI, ready.models, chosen, onChoose = { chosen = it }, othersOpen, onOthersOpen = { othersOpen = it }, chatGptPlan = true)
        }
        return
    }

    val signingIn = pending == PendingSignIn.SigningIn
    SettingsPage(title = AskAICopy.CHATGPT_TITLE, onBack = onBack, largeTitle = false, listTag = "screen.aiKey") {
        item(key = "chatgpt.intro") {
            Text(
                AskAICopy.CHATGPT_INTRO,
                style = SystemText.callout,
                color = Palette.inkSecondary,
                modifier = Modifier.padding(horizontal = Metrics.screenMargin + 4.dp).padding(top = Metrics.spacing8, bottom = Metrics.spacing12),
            )
        }
        item(key = "chatgpt.sends") {
            SendsCard(
                band = AskDisclosure.chatGpt,
                facts = listOf(
                    Fact(Symbols.creditcard, AskAICopy.CHATGPT_FACT_COST),
                    Fact(Symbols.clock, AskAICopy.FACT_WHEN),
                    Fact(Symbols.person, AskAICopy.chatGptFactSignIn()),
                ),
                governed = AskAICopy.governedOne(ProviderKind.OPENAI),
                modifier = Modifier.padding(horizontal = Metrics.screenMargin),
                top = { RouteGraphic(ProviderKind.OPENAI.displayName) },
            )
        }
        // Errors keep today's sentences, said where the sign-in is.
        val problem = (pending as? PendingSignIn.Failed)?.message ?: notice
        if (signingIn) {
            paperSection(key = "chatgpt.signingIn", footer = AskAICopy.SIGNING_IN_FOOTER) {
                row {
                    PaperRowFrame(modifier = Modifier.testTag("aiKey.signingIn")) {
                        WaitingIndicator(color = Palette.tangerine, strokeWidth = 2.dp, size = 18.dp)
                        Text(AskAICopy.SIGNING_IN, style = SystemText.body, color = Palette.inkSecondary)
                    }
                }
                // The browser can be closed without OpenAI ever answering, and
                // nothing tells the app: this is the way out of the wait.
                row {
                    ButtonRow(AskAICopy.CANCEL, onClick = { coordinator.abandonChatGptSignIn() }, modifier = Modifier.testTag("aiKey.signIn.cancel"))
                }
            }
        } else {
            item(key = "chatgpt.agree") {
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin).padding(top = Metrics.spacing24),
                    verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                ) {
                    // What the button agrees to, directly above it, as a
                    // key's sentence is above Connect: a series question's
                    // earlier books are named before the browser opens.
                    Text(
                        AskAICopy.chatGptConsent(),
                        style = SystemText.subheadline,
                        color = Palette.inkSecondary,
                        modifier = Modifier.padding(horizontal = Metrics.spacing8).testTag("aiKey.chatGPT.consent"),
                    )
                    SearchModelDisclosure(
                        coordinator.searchModelDisclosure(ProviderKind.OPENAI),
                        Modifier.padding(horizontal = Metrics.spacing8),
                    )
                    AskPill(
                        AskAICopy.CHATGPT_AGREE,
                        onClick = {
                            notice = null
                            coordinator.startChatGptSignIn()
                        },
                        fillWidth = true,
                        modifier = Modifier.testTag("aiKey.signInWithChatGPT"),
                    )
                    AskPill(AskAICopy.USE_KEY_INSTEAD, onUseKey, style = PillStyle.OUTLINED, fillWidth = true, modifier = Modifier.testTag("aiKey.useKeyInstead"))
                    problem?.let {
                        Text(it, style = SystemText.subheadline, color = Palette.ink, modifier = Modifier.padding(horizontal = Metrics.spacing16).testTag("aiKey.signIn.problem"))
                    }
                    SettingsFooter(AskAICopy.CHATGPT_FOOTER, Modifier.padding(horizontal = Metrics.spacing16))
                }
            }
        }
    }
}

/** This phone, a dashed line, and where the question goes: the route the band describes. */
@Composable
internal fun RouteGraphic(destination: String, noun: String = AskDevice.noun) {
    val dash = Palette.tangerine
    Row(
        Modifier.fillMaxWidth().clearAndSetSemantics {},
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.Top,
    ) {
        RouteEnd(LocalDevice.symbol, "This $noun", CircleTints.neutral)
        Canvas(Modifier.padding(top = 27.dp).width(64.dp).height(2.dp)) {
            drawLine(
                dash,
                start = Offset(0f, size.height / 2),
                end = Offset(size.width, size.height / 2),
                strokeWidth = size.height,
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 4.dp.toPx())),
            )
        }
        RouteEnd(Symbols.building2, destination, CircleTints.accent)
    }
}

@Composable
private fun RouteEnd(icon: Int, label: String, tint: com.benjaminissa.issareader.app.ui.ask.CircleTint) {
    Column(Modifier.width(96.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        AskCircleIcon(icon, tint, size = 56.dp, glyph = 26.dp)
        Text(label, style = SystemText.footnote.copy(fontWeight = FontWeight.SemiBold), color = Palette.inkSecondary, maxLines = 1)
    }
}
