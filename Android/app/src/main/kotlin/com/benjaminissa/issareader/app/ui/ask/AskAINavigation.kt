package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ui.settings.ChangeProviderModelScreen
import com.benjaminissa.issareader.app.ui.settings.ChatGPTConnect
import com.benjaminissa.issareader.app.ui.settings.CustomServerEntry
import com.benjaminissa.issareader.app.ui.settings.ProviderKeyEntry
import com.benjaminissa.issareader.app.ui.settings.ProviderManagePage
import com.benjaminissa.issareader.app.ui.settings.SettingsRoutes
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ui.Palette

/**
 * Ask AI's screens, pushed inside whichever stack shows them: Settings' own,
 * or the one the reader opens over the book from the Ask sheet's menu
 * ([AskAISettingsOverlay]).
 *
 * @param onExit what Back does on the Ask AI page itself.
 */
internal fun NavGraphBuilder.askAIRoutes(navigation: NavHostController, ask: AskCoordinator, onExit: () -> Unit) {
    val back: () -> Unit = { navigation.popBackStack() }
    // A connection made, or let go of: back to the page, which shows it.
    val toPage: () -> Unit = { navigation.popBackStack(SettingsRoutes.ASK_AI, inclusive = false) }
    composable(SettingsRoutes.ASK_AI) {
        AskAISettingsPage(ask, onBack = onExit, onNavigate = { navigation.navigate(it) })
    }
    composable(SettingsRoutes.ASK_AI_SEARCH) { SearchModelPage(ask, onBack = back) }
    composable(SettingsRoutes.ASK_AI_CHATGPT) {
        ChatGPTConnect(
            ask,
            onBack = back,
            onUseKey = {
                navigation.navigate(SettingsRoutes.askAiKey(ProviderKind.OPENAI)) {
                    popUpTo(SettingsRoutes.ASK_AI_CHATGPT) { inclusive = true }
                }
            },
            onDone = toPage,
        )
    }
    composable(SettingsRoutes.ASK_AI_KEY) { entry ->
        val kind = ProviderKind.fromRawValue(entry.arguments?.getString("provider"))
        // A server is not a key: its own page, whichever way it is reached.
        if (kind == ProviderKind.OPENAI_COMPATIBLE) {
            CustomServerEntry(ask, onBack = back, onDone = toPage)
        } else if (kind != null) {
            ProviderKeyEntry(kind, ask, onBack = back, onDone = toPage)
        }
    }
    composable(SettingsRoutes.ASK_AI_SERVER) { CustomServerEntry(ask, onBack = back, onDone = toPage) }
    composable(SettingsRoutes.ASK_AI_MANAGE) { entry ->
        val kind = ProviderKind.fromRawValue(entry.arguments?.getString("provider"))
        if (kind != null) {
            ProviderManagePage(
                kind,
                ask,
                onBack = back,
                onChangeModel = { navigation.navigate(SettingsRoutes.askAiModel(kind)) },
                // From a sign-in, OpenAI's key, which replaces it once saved;
                // from a key, the same provider's, to replace it; from a
                // server, the server's page, to edit it.
                onKey = {
                    navigation.navigate(if (kind == ProviderKind.OPENAI_COMPATIBLE) SettingsRoutes.ASK_AI_SERVER else SettingsRoutes.askAiKey(kind))
                },
            )
        }
    }
    composable(SettingsRoutes.ASK_AI_MODEL) { entry ->
        val kind = ProviderKind.fromRawValue(entry.arguments?.getString("provider"))
        if (kind != null) ChangeProviderModelScreen(kind, ask, onBack = back)
    }
}

/**
 * The Ask AI page over the book, full height, from the Ask sheet's menu or
 * its set-up prompt. Its own stack, so everything the page leads to is
 * reached from here too; Back on the page, or the system's, closes it and the
 * sheet is where it was.
 */
@Composable
fun AskAISettingsOverlay(ask: AskCoordinator, onClose: () -> Unit) {
    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        val navigation = rememberNavController()
        Box(Modifier.fillMaxSize().background(Palette.paper)) {
            NavHost(
                navController = navigation,
                startDestination = SettingsRoutes.ASK_AI,
                enterTransition = { slideInHorizontally { it } },
                exitTransition = { slideOutHorizontally { -it / 3 } },
                popEnterTransition = { slideInHorizontally { -it / 3 } },
                popExitTransition = { slideOutHorizontally { it } },
            ) {
                askAIRoutes(navigation, ask, onExit = onClose)
            }
        }
    }
}
