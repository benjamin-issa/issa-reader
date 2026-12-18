package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BasicAlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.AskSettingsState
import com.benjaminissa.issareader.app.ask.PendingSignIn
import com.benjaminissa.issareader.app.ask.SearchModelRow
import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.app.ui.settings.AddAIAccountSheet
import com.benjaminissa.issareader.app.ui.settings.AddAccountReplaces
import com.benjaminissa.issareader.app.ui.settings.SettingsPage
import com.benjaminissa.issareader.app.ui.settings.SettingsRoutes
import com.benjaminissa.issareader.app.ui.settings.symbol
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ui.BetaPill
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.EInkDialogWindow
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.NavigationRow
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperRowFrame
import com.benjaminissa.issareader.ui.SectionHeaderText
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.ToggleRow
import com.benjaminissa.issareader.ui.einkOutline
import com.benjaminissa.issareader.ui.paperSection

/*
 * Ask AI, one page reached from one row in Settings: Swift's
 * `AskAISettingsPage.swift`. Every place a question can be answered is a
 * card — this phone, and the reader's own AI accounts — several can be on at
 * once, one is the default, and each says what leaves the phone in the same
 * band. There are no Apple's servers here.
 *
 * Reading it asks ML Kit nothing: it draws what the coordinator already
 * knows, which is only ever filled in after the reader has turned Ask on.
 */

/** What the phone's card shows. */
internal data class DeviceCardModel(
    /** Whether Gemini Nano could ever answer here: ready, downloading, or not asked yet. */
    val available: Boolean,
    val isDefault: Boolean,
    /** The line under the band while Gemini Nano is on its way or needs the reader. */
    val note: String? = null,
)

/**
 * Everything the page draws, so it can be drawn without a coordinator behind
 * it — a screenshot's, or a test's.
 *
 * @param switchNote the sentence under the switch while it is off for a
 *   reason (a phone that cannot run Gemini Nano, an update it needs, a
 *   download that failed); null for the usual ones.
 * @param showsPlaces whether the page shows more than the switch: while Ask
 *   is on, and while it is off only because this phone cannot run Gemini
 *   Nano and nothing is connected — where adding an account is the way on.
 * @param defaultPlace the default's short name, or null for "None yet".
 * @param searchModel the search model's card, null where it is not offered
 *   (`AskCoordinator.offersSearchModelRow`).
 * @param hasAccounts whether any account is connected, on or off.
 */
internal data class AskAIPageState(
    val switchOn: Boolean,
    val switchEnabled: Boolean = true,
    val switchNote: String? = null,
    val showsPlaces: Boolean = switchOn,
    val defaultPlace: String? = null,
    val device: DeviceCardModel = DeviceCardModel(available = true, isDefault = defaultPlace == null),
    val accounts: List<AccountRowModel> = AccountMethod.entries.map { AccountRowModel(it, it.subtitle, connected = false) },
    val searchModel: SearchModelRow? = null,
    val searchPreparing: Boolean = false,
    val noun: String = AskDevice.noun,
    /**
     * Whether any account is connected, on or off: with one, "None yet" means
     * every account is switched off, and the Default row opens the picker
     * that says so rather than offering to add another.
     */
    val hasAccounts: Boolean = accounts.any { it.connected },
    /** Whether "Skip intros and previews" is on. */
    val skipParatext: Boolean = false,
    /** Whether "Ask across a series" is on (1.12.1). */
    val askSeries: Boolean = true,
    /** Whether to ask Download now or Wait for Wi-Fi, for a place turned on away from Wi-Fi (1.12.1). */
    val searchModelQuestion: Boolean = false,
) {
    companion object {
        /** The page as the coordinator stands. */
        fun of(coordinator: AskCoordinator, noun: String = AskDevice.noun): AskAIPageState {
            val keys = coordinator.keys
            val state = coordinator.settingsState
            val default = coordinator.defaultAnswerer
            val on = state.isOn
            // Off, and kept off because this phone cannot run Gemini Nano:
            // the switch alone would be a dead end, so the accounts are shown
            // as well — connecting one is what makes the switch usable.
            val stranded = !on && !keys.hasAny && state == AskSettingsState.Unsupported
            val accounts = AccountMethod.entries.map { method ->
                val kind = method.kind
                accountRow(method, keys, isDefault = on && default == AskAnswerer.of(kind), isOn = coordinator.isProviderOn(kind))
            }
            return AskAIPageState(
                switchOn = on,
                switchEnabled = coordinator.isSupported,
                switchNote = when {
                    on || state == AskSettingsState.Off -> null
                    // The cards below say what this phone cannot do; the
                    // switch says the way on.
                    stranded -> AskAICopy.defaultNoteNone(noun)
                    else -> state.footer(noun)
                },
                showsPlaces = on || stranded,
                defaultPlace = default?.let { placeName(it, noun) },
                device = DeviceCardModel(
                    available = on && coordinator.deviceSupported,
                    isDefault = on && default == AskAnswerer.DEVICE,
                    note = coordinator.deviceNote,
                ),
                accounts = accounts,
                searchModel = coordinator.searchModelRow,
                searchPreparing = coordinator.isIndexingAnyBook,
                noun = noun,
                skipParatext = coordinator.skipParatext,
                askSeries = coordinator.askSeries,
                searchModelQuestion = coordinator.searchModelQuestion,
            )
        }

        /**
         * One way to connect, as its row (Swift's `AskAISettingsPage.accountSlots`).
         *
         * Connected this way, the account: what it is connected with and its
         * model. Connected this way once, with a key or sign-in that no longer
         * reads back, the way to enter it again. Otherwise the way itself, with
         * its own Add — and, since ChatGPT and an OpenAI key are never both
         * kept, with the other one connected, that it replaces it.
         *
         * @param isDefault whether the provider is the default; only a
         *   connected row shows it.
         */
        fun accountRow(method: AccountMethod, keys: AIKeys, isDefault: Boolean = false, isOn: Boolean = true): AccountRowModel {
            val kind = method.kind
            val registration = keys.registration(kind)
            val lostSignIn = keys.needsSignInAgain(kind)
            val lostKey = keys.needsKeyAgain(kind)
            return when {
                registration != null && registration.isChatGptSignIn == method.isChatGptSignIn -> AccountRowModel(
                    method,
                    when {
                        // A server by its address, with a key or without one.
                        method == AccountMethod.OPENAI_COMPATIBLE ->
                            AskAICopy.accountSubServer(ProviderKind.serverDisplayHost(registration.baseUrl), registration.model.displayName)
                        registration.isChatGptSignIn -> AskAICopy.accountSubChatGpt(registration.model.displayName)
                        else -> AskAICopy.accountSubKey(registration.model.displayName)
                    },
                    connected = true,
                    isDefault = isDefault,
                    isOn = isOn,
                )
                method.isChatGptSignIn && lostSignIn ->
                    AccountRowModel(method, AskAICopy.ACCOUNT_SIGN_IN_AGAIN, connected = false, isDefault = isDefault, needsAgain = true)
                !method.isChatGptSignIn && lostKey ->
                    AccountRowModel(method, AskAICopy.ACCOUNT_KEY_AGAIN, connected = false, isDefault = isDefault, needsAgain = true)
                else -> {
                    // How this provider is connected another way, if it is.
                    val otherIsSignIn = registration?.isChatGptSignIn ?: when {
                        lostSignIn -> true
                        lostKey -> false
                        else -> null
                    }
                    val subtitle = when {
                        method == AccountMethod.CHATGPT && otherIsSignIn == false -> AskAICopy.REPLACES_KEY
                        method == AccountMethod.OPENAI_KEY && otherIsSignIn == true -> AskAICopy.REPLACES_CHATGPT
                        else -> method.subtitle
                    }
                    AccountRowModel(method, subtitle, connected = false)
                }
            }
        }

        /**
         * The OpenAI connection the add sheet's other OpenAI way would
         * replace, as the accounts card says it: one that reads, or one saved
         * here that no longer does. The sheet opens from None yet, where
         * nothing reads, so the second is the one it meets.
         */
        fun openAiReplaces(keys: AIKeys): AddAccountReplaces? {
            val registration = keys.registration(ProviderKind.OPENAI)
            return when {
                registration?.isChatGptSignIn == true || keys.needsSignInAgain(ProviderKind.OPENAI) -> AddAccountReplaces.CHATGPT
                registration != null || keys.needsKeyAgain(ProviderKind.OPENAI) -> AddAccountReplaces.KEY
                else -> null
            }
        }

        /** A place by its short name, as the Default row and the Settings row say it: "This phone", "OpenAI". */
        fun placeName(answerer: AskAnswerer, noun: String = AskDevice.noun): String = AskDefaults.choiceTitle(answerer, model = null, noun = noun)

        /**
         * The Settings row's subtitle: where questions start, or what to do.
         * "Off" while Ask is; "None yet" where nothing can answer; the phone
         * and a nudge while nothing is connected; the default once something is.
         */
        fun settingsSubtitle(coordinator: AskCoordinator, noun: String = AskDevice.noun): String {
            if (!coordinator.settingsState.isOn) return AskAICopy.SETTINGS_SUB_OFF
            val default = coordinator.defaultAnswerer ?: return AskAICopy.DEFAULT_NONE
            if (!coordinator.keys.hasAny) return AskAICopy.settingsSubNone(noun)
            // Inside a sentence, a reader's own server is "your AI server".
            if (default == AskAnswerer.OPENAI_COMPATIBLE) return AskAICopy.settingsSubDefault(ProviderKind.OPENAI_COMPATIBLE.nameInSentence)
            return AskAICopy.settingsSubDefault(placeName(default, noun))
        }
    }
}

/** What the page's controls do. */
internal class AskAIPageActions(
    val toggle: (Boolean) -> Unit = {},
    val openDefault: () -> Unit = {},
    val add: (AccountMethod) -> Unit = {},
    val manage: (ProviderKind) -> Unit = {},
    val setProvider: (ProviderKind, Boolean) -> Unit = { _, _ -> },
    val howItWorks: () -> Unit = {},
    val searchModel: SearchModelActions = SearchModelActions(),
    val setSkipParatext: (Boolean) -> Unit = {},
    val setAskSeries: (Boolean) -> Unit = {},
    val answerSearchModelQuestion: (Boolean?) -> Unit = {},
)

/**
 * The page, wired to the coordinator.
 *
 * @param onNavigate pushes one of [SettingsRoutes]' Ask AI screens.
 */
@Composable
internal fun AskAISettingsPage(coordinator: AskCoordinator, onBack: () -> Unit, onNavigate: (String) -> Unit) {
    // A key that would not read at launch counts once it reads.
    LaunchedEffect(Unit) { coordinator.refreshKeys() }
    // A ChatGPT sign-in under way with no screen showing it — the screen went
    // with an activity rebuilt while the browser was in front — is taken up
    // where it had got to, so its session is shown, kept or let go of, and
    // never left issued and forgotten. The ChatGPT screen lets go of one
    // whenever it is left, so the page meets one only in that case.
    LaunchedEffect(Unit) {
        val pending = coordinator.pendingSignIn
        if (pending == PendingSignIn.SigningIn || pending is PendingSignIn.Ready) onNavigate(SettingsRoutes.ASK_AI_CHATGPT)
    }
    var adding by rememberSaveable { mutableStateOf(false) }
    var choosingDefault by rememberSaveable { mutableStateOf(false) }
    val state = AskAIPageState.of(coordinator)

    // Each way in opens its own page: a reader who chose an OpenAI key is not
    // asked to choose again. A key or sign-in this phone can no longer read
    // is entered again the same way.
    fun add(method: AccountMethod) {
        onNavigate(
            when {
                method.isChatGptSignIn -> SettingsRoutes.ASK_AI_CHATGPT
                method == AccountMethod.OPENAI_COMPATIBLE -> SettingsRoutes.ASK_AI_SERVER
                else -> SettingsRoutes.askAiKey(method.kind)
            },
        )
    }

    AskAISettingsContent(
        state,
        AskAIPageActions(
            toggle = coordinator::setEnabled,
            // With nothing connected there is nothing to choose: the way to
            // add something. With accounts all switched off, the picker,
            // whose Off section says why none can be chosen.
            openDefault = { if (coordinator.defaultAnswerer == null && !coordinator.keys.hasAny) adding = true else choosingDefault = true },
            add = ::add,
            manage = { onNavigate(SettingsRoutes.askAiManage(it)) },
            setProvider = coordinator::setProvider,
            howItWorks = { onNavigate(SettingsRoutes.ASK_AI_SEARCH) },
            setSkipParatext = coordinator::setSkipParatext,
            setAskSeries = coordinator::setAskSeries,
            answerSearchModelQuestion = coordinator::answerSearchModelQuestion,
            searchModel = SearchModelActions(
                needsMobileDataConsent = coordinator::searchModelNeedsMobileDataConsent,
                download = coordinator::downloadSearchModel,
                cancel = coordinator::cancelSearchModelDownload,
                remove = coordinator::removeSearchModel,
            ),
        ),
        onBack = onBack,
    )

    if (adding) {
        AddAIAccountSheet(
            onDismiss = { adding = false },
            onChatGpt = {
                adding = false
                onNavigate(SettingsRoutes.ASK_AI_CHATGPT)
            },
            onKey = { kind ->
                adding = false
                onNavigate(SettingsRoutes.askAiKey(kind))
            },
            onServer = {
                adding = false
                onNavigate(SettingsRoutes.ASK_AI_SERVER)
            },
            replaces = AskAIPageState.openAiReplaces(coordinator.keys),
        )
    }
    if (choosingDefault) {
        DefaultPlaceDialog(
            offered = AskDefaults.defaultFirst(coordinator.offeredAnswerers, coordinator.defaultAnswerer),
            switchedOff = coordinator.switchedOffProviders,
            current = coordinator.defaultAnswerer,
            title = { AskDefaults.choiceTitle(it, coordinator.providerModelName(it)) },
            serverHost = coordinator.serverHost,
            onChoose = {
                choosingDefault = false
                coordinator.setDefaultAnswerer(it)
            },
            onDismiss = { choosingDefault = false },
        )
    }
}

/** The page's drawing: the switch, and while Ask is on the default, the places and the search model. */
@Composable
internal fun AskAISettingsContent(state: AskAIPageState, actions: AskAIPageActions, onBack: (() -> Unit)? = null) {
    val flow = rememberSearchModelFlow(actions.searchModel)
    SettingsPage(
        title = AskAICopy.PAGE_TITLE,
        onBack = onBack,
        listTag = "screen.askAI",
        titleAccessory = { BetaPill() },
    ) {
        askAIContent(state, actions, flow)
    }
    flow.Dialogs(state.searchModel)
    val question = state.searchModel
    if (state.searchModelQuestion && question != null) SearchModelQuestion(question.size, actions.answerSearchModelQuestion)
}

private fun LazyListScope.askAIContent(state: AskAIPageState, actions: AskAIPageActions, flow: SearchModelFlow) {
    val noun = state.noun
    paperSection(
        key = "askai.switch",
        footer = when {
            state.switchOn -> AskAICopy.SPOILERS
            else -> state.switchNote ?: AskAICopy.MASTER_OFF_NOTE
        },
    ) {
        row {
            ToggleRow(
                title = AskCopy.SWITCH_TITLE,
                checked = state.switchOn,
                onCheckedChange = actions.toggle,
                enabled = state.switchEnabled,
                icon = Symbols.sparkles,
                iconTint = Palette.tangerinePressed,
                checkThumb = true,
                modifier = Modifier.testTag("settings.ask.toggle"),
            )
        }
    }
    if (state.showsPlaces) {
        // Nothing to start questions with while the switch is off.
        if (state.switchOn) paperSection(
            key = "askai.default",
            header = AskAICopy.DEFAULT_HEADER,
            footer = if (state.defaultPlace == null && !state.hasAccounts) AskAICopy.defaultNoteNone(noun) else AskAICopy.DEFAULT_NOTE,
        ) {
            row {
                NavigationRow(
                    AskAICopy.DEFAULT_ROW,
                    actions.openDefault,
                    modifier = Modifier.testTag("settings.ask.defaultAnswerer"),
                    value = state.defaultPlace ?: AskAICopy.DEFAULT_NONE,
                )
            }
        }
        item(key = "askai.places") {
            CardSection(AskAICopy.PLACES_HEADER) {
                DeviceCard(state.device, noun)
                AccountsCard(state.accounts, actions, noun)
            }
        }
        // Book extras: what of each book a question reads. With Ask on, as
        // the default is.
        if (state.switchOn) paperSection(
            key = "askai.skipParatext",
            header = AskAICopy.SKIP_PARATEXT_HEADER,
            footer = AskAICopy.SKIP_PARATEXT_NOTE,
        ) {
            row {
                ToggleRow(
                    title = AskAICopy.SKIP_PARATEXT_TITLE,
                    checked = state.skipParatext,
                    onCheckedChange = actions.setSkipParatext,
                    checkThumb = true,
                    modifier = Modifier.testTag("settings.ask.skipParatext"),
                )
            }
        }
        // And whether a question may read the earlier books of a series,
        // which brings their small ebooks with a series book (1.12.1). Its
        // note is where Settings says a question across a series sends them.
        if (state.switchOn) paperSection(key = "askai.series", footer = AskAICopy.SERIES_NOTE) {
            row {
                ToggleRow(
                    title = AskAICopy.SERIES_TITLE,
                    checked = state.askSeries,
                    onCheckedChange = actions.setAskSeries,
                    checkThumb = true,
                    modifier = Modifier.testTag("settings.ask.series"),
                )
            }
        }
    }
    val search = state.searchModel
    if (search != null) {
        item(key = "askai.search") {
            CardSection(AskAICopy.BETTER_HEADER) {
                SearchModelCard(search, flow, actions.howItWorks, preparing = state.searchPreparing, noun = noun)
            }
        }
    }
}

/**
 * A section of cards: a header as a paper section's, over cards a little apart.
 *
 * @param headerTag the header's test tag, where a test finds the section by it.
 */
@Composable
internal fun CardSection(header: String?, headerTag: String? = null, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin)) {
        if (header != null) {
            SectionHeaderText(
                header,
                Modifier
                    .padding(start = 16.dp, end = 16.dp, top = Metrics.spacing24, bottom = Metrics.spacing8)
                    .then(if (headerTag != null) Modifier.testTag(headerTag) else Modifier),
            )
        } else {
            androidx.compose.foundation.layout.Spacer(Modifier.padding(top = Metrics.spacing24))
        }
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing12)) { content() }
    }
}

/** This phone: Gemini Nano, always on where it can answer, and nothing sent. */
@Composable
private fun DeviceCard(model: DeviceCardModel, noun: String) {
    val deviceSymbol = LocalDevice.symbol
    if (model.available) {
        AskPlaceCard(
            icon = deviceSymbol,
            tint = CircleTints.device,
            title = AskAICopy.deviceTitle(noun),
            subtitle = AskAICopy.DEVICE_SUB,
            modifier = Modifier.testTag("settings.ask.card.device"),
            isDefault = model.isDefault,
            trailing = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Icon(painterResource(Symbols.checkmark), contentDescription = null, tint = Palette.bandDeviceInk, modifier = Modifier.size(14.dp))
                    Text(AskAICopy.DEVICE_TRAILING, style = SystemText.footnote, color = Palette.inkSecondary, maxLines = 1)
                }
            },
            band = AskDisclosure.device(noun),
            bandNote = model.note,
            facts = listOf(
                Fact(Symbols.creditcard, AskAICopy.FACT_FREE),
                Fact(Symbols.icloudSlash, AskAICopy.FACT_OFFLINE),
                Fact(Symbols.bubbleLeft, AskAICopy.FACT_ONE_QUESTION),
            ),
            governed = AskAICopy.governedGoogle,
        )
    } else {
        AskPlaceCard(
            icon = deviceSymbol,
            tint = CircleTints.neutral,
            title = AskAICopy.deviceTitle(noun),
            subtitle = AskAICopy.DEVICE_SUB,
            modifier = Modifier.testTag("settings.ask.card.device"),
            trailing = { Text(AskAICopy.DEVICE_UNAVAILABLE_TRAILING, style = SystemText.footnote, color = Palette.inkSecondary, maxLines = 1) },
            band = AskDisclosure.warning(AskAICopy.deviceUnavailableBand(noun)),
            facts = listOf(Fact(Symbols.key, AskAICopy.DEVICE_UNAVAILABLE_FACT)),
        )
    }
}

/** The reader's own AI accounts: what they are sent, whose policy governs it, and a row for each. */
@Composable
private fun AccountsCard(rows: List<AccountRowModel>, actions: AskAIPageActions, noun: String) {
    AskPlaceCard(
        icon = Symbols.key,
        tint = CircleTints.accent,
        title = AskAICopy.ACCOUNTS_TITLE,
        subtitle = AskAICopy.ACCOUNTS_SUB,
        modifier = Modifier.testTag("settings.ask.card.accounts"),
        band = AskDisclosure.accounts,
        // Every account is sent the same, so any of them says it: the one
        // line the picker shows under each, in place of the labels.
        bandSentence = AskAICopy.sent(AskAnswerer.OPENAI, noun),
        facts = listOf(
            Fact(Symbols.creditcard, AskAICopy.ACCOUNTS_FACT_COST),
            Fact(Symbols.bubbleLeft, AskAICopy.FACT_FOLLOW_UPS),
            Fact(Symbols.arrowClockwise, AskAICopy.ACCOUNTS_FACT_FALLBACK),
        ),
        governed = AskAICopy.governedAccounts,
    ) {
        AccountRows(rows, onOpen = actions.manage, onAdd = actions.add, onToggle = actions.setProvider)
        Text(AskAICopy.accountsNote(noun), style = SystemText.footnote, color = Palette.inkSecondary)
    }
}

/**
 * The Settings row: Ask AI, with where questions start under it, in its own
 * section headed with the Beta capsule.
 */
internal fun LazyListScope.askAIRow(coordinator: AskCoordinator, onNavigate: (String) -> Unit) {
    paperSection(key = "settings.ask", header = AskAICopy.SETTINGS_HEADER, headerContent = { BetaPill() }) {
        row {
            // A key that would not read at launch counts once it reads, as
            // Settings opens: the row says where questions start.
            LaunchedEffect(coordinator) { coordinator.refreshKeys() }
            AskAIRow(AskAIPageState.settingsSubtitle(coordinator)) { onNavigate(SettingsRoutes.ASK_AI) }
        }
    }
}

@Composable
internal fun AskAIRow(subtitle: String, onClick: () -> Unit) {
    PaperRowFrame(Modifier.testTag("settings.askAI"), onClick = onClick) {
        AskCircleIcon(Symbols.sparkles, CircleTint(Palette.accentTint, Palette.accentDeep), size = 36.dp, glyph = 20.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(AskAICopy.SETTINGS_ROW, style = SystemText.body, color = Palette.ink)
            Text(subtitle, style = SystemText.subheadline, color = Palette.inkSecondary)
        }
        Icon(painterResource(Symbols.chevronRight), contentDescription = null, tint = Palette.symbolQuaternary, modifier = Modifier.size(20.dp))
    }
}

/**
 * Where new questions start: Material's radio alert, with each place's
 * one-chip summary of where it answers and the one line of what it is sent
 * ([AskAICopy.sent]), and the accounts switched off listed after, greyed, to
 * say why they cannot be chosen. Cancel and OK.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DefaultPlaceDialog(
    offered: List<AskAnswerer>,
    switchedOff: List<ProviderKind>,
    current: AskAnswerer?,
    title: (AskAnswerer) -> String,
    onChoose: (AskAnswerer) -> Unit,
    onDismiss: () -> Unit,
    noun: String = AskDevice.noun,
    /** The reader's own server by its address, for its chip. */
    serverHost: String = ProviderKind.OPENAI_COMPATIBLE.nameInSentence,
) {
    var chosen by rememberSaveable { mutableStateOf(current) }
    val eink = Palette.isEInk
    BasicAlertDialog(onDismissRequest = onDismiss) {
        EInkDialogWindow()
        Surface(
            modifier = Modifier.sizeIn(minWidth = 280.dp, maxWidth = 560.dp).testTag("settings.ask.defaultPicker"),
            shape = RoundedCornerShape(if (eink) EInk.radius else 28.dp),
            color = Palette.surface,
            tonalElevation = 0.dp,
            border = if (eink) BorderStroke(EInk.dialogOutline, Palette.ink) else null,
        ) {
            Column(Modifier.width(IntrinsicSize.Max).padding(top = Metrics.spacing24, bottom = Metrics.spacing12)) {
                Text(AskAICopy.PICKER_TITLE, style = SystemText.title3, color = Palette.ink, modifier = Modifier.padding(horizontal = Metrics.spacing24))
                Text(
                    AskAICopy.PICKER_INTRO,
                    style = SystemText.subheadline,
                    color = Palette.inkSecondary,
                    modifier = Modifier.padding(start = Metrics.spacing24, end = Metrics.spacing24, top = Metrics.spacing12, bottom = Metrics.spacing8),
                )
                Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) {
                    for (place in offered) {
                        PlaceChoice(
                            title = title(place),
                            selected = place == chosen,
                            enabled = true,
                            onSelect = { chosen = place },
                            tag = "settings.ask.defaultPicker.${place.rawValue}",
                        ) {
                            val provider = place.provider
                            when {
                                provider == null ->
                                    SummaryChip(AskAICopy.pickerChipDevice(noun), Symbols.lock, Palette.bandDevice, Palette.bandDeviceInk)
                                // A reader's own server by its address, as everywhere else.
                                provider == ProviderKind.OPENAI_COMPATIBLE ->
                                    SummaryChip(AskAICopy.pickerChipServer(serverHost), Symbols.arrowUpRight, Palette.accentTint, Palette.accentDeep)
                                else ->
                                    SummaryChip(AskAICopy.pickerChipProvider(provider), Symbols.arrowUpRight, Palette.accentTint, Palette.accentDeep)
                            }
                            // What it is sent, in the words the accounts' card uses (1.12.1).
                            Text(
                                AskAICopy.sent(place, noun),
                                style = SystemText.footnote,
                                color = Palette.inkSecondary,
                                modifier = Modifier.testTag("settings.ask.defaultPicker.${place.rawValue}.sent"),
                            )
                            // Which places take follow-ups (1.10.0).
                            Text(
                                AskAICopy.followUpFact(place),
                                style = SystemText.footnote,
                                color = Palette.inkSecondary,
                                modifier = Modifier.testTag("settings.ask.defaultPicker.${place.rawValue}.followUps"),
                            )
                        }
                    }
                    for (kind in switchedOff) {
                        PlaceChoice(
                            title = title(AskAnswerer.of(kind)),
                            selected = false,
                            enabled = false,
                            onSelect = {},
                            tag = "settings.ask.defaultPicker.${kind.rawValue}",
                        ) {
                            Text(AskAICopy.PICKER_OFF_SUB, style = SystemText.footnote, color = Palette.inkSecondary)
                        }
                    }
                }
                Row(
                    Modifier.fillMaxWidth().padding(start = Metrics.spacing12, end = Metrics.spacing12, top = Metrics.spacing16),
                    horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8, Alignment.End),
                ) {
                    DialogTextButton(onClick = onDismiss) {
                        Text(AskAICopy.CANCEL, style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold), color = Palette.accentText)
                    }
                    DialogTextButton(onClick = { chosen?.let(onChoose) ?: onDismiss() }) {
                        Text(
                            AskAICopy.OK,
                            style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold),
                            color = Palette.accentText,
                            modifier = Modifier.testTag("settings.ask.defaultPicker.ok"),
                        )
                    }
                }
            }
        }
    }
}

/** One place in the picker: a radio, its title, and under it where it answers and what it is sent. */
@Composable
private fun PlaceChoice(
    title: String,
    selected: Boolean,
    enabled: Boolean,
    onSelect: () -> Unit,
    tag: String,
    summary: @Composable () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .selectable(selected = selected, enabled = enabled, role = Role.RadioButton, onClick = onSelect)
            .heightIn(min = 56.dp)
            .padding(horizontal = Metrics.spacing12, vertical = 6.dp)
            .testTag(tag),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        RadioButton(
            selected = selected,
            onClick = null,
            enabled = enabled,
            colors = RadioButtonDefaults.colors(
                selectedColor = Palette.tangerinePressed,
                unselectedColor = Palette.inkSecondary,
                disabledUnselectedColor = Palette.inkTertiary,
            ),
        )
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = SystemText.body, color = if (enabled) Palette.ink else Palette.inkTertiary)
            summary()
        }
    }
}

/** What a place sends, in one tinted capsule. */
@Composable
private fun SummaryChip(text: String, icon: Int, ground: androidx.compose.ui.graphics.Color, ink: androidx.compose.ui.graphics.Color) {
    Row(
        Modifier
            .clip(CircleShape)
            .background(ground)
            .einkOutline(CircleShape)
            .padding(horizontal = 10.dp, vertical = 3.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = ink, modifier = Modifier.size(14.dp))
        Text(text, style = SystemText.footnote.copy(fontWeight = FontWeight.SemiBold), color = ink, maxLines = 1)
    }
}
