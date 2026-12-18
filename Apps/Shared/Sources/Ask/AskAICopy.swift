#if !os(tvOS)
import Foundation
import IssaAsk

/// Every sentence the Ask AI settings say, in one place (the design's
/// `COPY.md`, word for word).
///
/// Two rules hold for every sentence here that says where a question goes,
/// and `AskCopyRulesTests` walks them all to hold them to it:
///
/// - It says what Issa Reader sends and to whom, or points at a privacy
///   policy. It never says what another company does with what it receives —
///   not what it stores, keeps or trains on, not "private", not "secure".
///   After what is sent comes only "Governed by {Company}'s privacy policy."
/// - It never promises that the book's title, author or chapter names are
///   left out. `BookIdentityScrubber` still does its work; the words do not
///   lean on it.
///
/// One sentence, one point. A second idea is a second line or an icon row.
@MainActor
enum AskAICopy {
    static var device: String { AskDevice.noun }
    static var deviceCapitalised: String { device.prefix(1).uppercased() + device.dropFirst() }

    // MARK: - Bands

    static var bandDevice: String { "Nothing leaves your \(device)" }
    static let bandApple = "Sent to Apple when you ask with it"
    static let bandAccounts = "Sent to the account you ask with"
    static func bandProvider(_ kind: ProviderKind) -> String { "Sent to \(kind.displayName) when you ask with it" }
    static let bandChatGPT = "Sent to OpenAI when you ask with ChatGPT"
    static func bandKey(_ kind: ProviderKind) -> String {
        if kind == .openAICompatible { return "Sent to your AI server when you ask with it" }
        return "Sent to \(kind.displayName) when you ask with this key"
    }
    static func bandServer(_ host: String) -> String { "Sent to \(host) when you ask with it" }
    static let labelQuestion = "Your question"
    static let labelBook = "The book so far"
    /// The third thing a place can be sent (1.11.0), and the only one that
    /// depends on how the question is asked: the label says so itself, since
    /// the cards in Settings show it whatever book is open.
    static let labelEarlierBooks = "Earlier books, if you ask across the series"

    static let governedBy = "Governed by"
    static let serverGovernedBy = "Governed by whoever operates this server."
    static let applePolicyName = "Apple’s privacy policy"
    static func policyName(_ kind: ProviderKind) -> String { "\(kind.displayName)’s privacy policy" }
    /// Apple's general privacy policy. What Apple does with what it is sent is
    /// Apple's to say there; this app says only what it sends.
    static let applePrivacyURL = URL(string: "https://www.apple.com/legal/privacy/")!

    static let badgeDefault = "DEFAULT"
    static let spoilers = "Answers stay within what you’ve read, but they can include spoilers and mistakes."

    // MARK: - 01 Settings row

    static let rowTitle = "Ask AI"
    static var rowNothingConnected: String { "Answers on this \(device) · Add ChatGPT or Claude" }
    static func rowStartsWith(_ place: String) -> String { "Starts with \(place)" }
    static let rowOff = "Off"

    // MARK: - 02–05 The page

    static let pageTitle = "Ask AI"
    /// The switch's title: the one string the sheet's way to hide the button
    /// quotes (`AskDevice.switchTitle`), so the two cannot drift apart.
    static var masterTitle: String { AskDevice.switchTitle }
    static let masterOffNote = "Turn on to see the Ask button while you read. Nothing is set up or sent until you do."
    static let defaultHeader = "Start questions with"
    static let defaultRow = "Default"
    static let defaultNone = "None yet"
    static let defaultNote = "You can pick a different place each time you ask."
    static var defaultNoteNone: String { "Add an AI account to ask on this \(device)." }
    static let placesHeader = "Where answers come from"
    static var deviceTitle: String { "On this \(device)" }
    static let deviceSubtitle = "Apple Intelligence"
    static let deviceTrailing = "Always on"
    static let factFree = "Free"
    static let factOffline = "Works offline"
    static let deviceUnavailableTrailing = "Unavailable"
    static var deviceUnavailableBand: String { "This \(device) can’t run Apple Intelligence." }
    static let deviceUnavailableFact = "You can still ask with your own AI account."
    static let appleTitle = "Apple’s servers"
    static let appleSubtitle = "Needs a connection"
    static let appleSubtitleUnavailable = "Needs Apple Intelligence"
    static let appleSwitch = "Use Apple’s servers"
    static let appleFactCost = "Free, with a daily limit"
    /// "A new question": a follow-up Apple can't answer is not answered on
    /// the device, which cannot carry the conversation on (1.10.0).
    static var appleFactFallback: String { "If Apple can’t answer a new question, this \(device) does" }
    /// Which places take follow-up questions (1.10.0): Apple's servers and
    /// the reader's own accounts do; the device answers one at a time.
    static let factFollowUps = "Follow-up questions"
    static let factOneQuestion = "One question at a time"
    static func followUpFact(for place: AskAnswerer) -> String {
        place == .device ? factOneQuestion : factFollowUps
    }
    static let accountsTitle = "Your AI accounts"
    static let accountsSubtitle = "ChatGPT, OpenAI, Anthropic or your own server"
    static let accountsFactCost = "Uses your ChatGPT plan, your API key, or your own server"
    static let accountsFactFallback = "If it can’t answer, you’re told. It’s never sent elsewhere."
    static var accountsNote: String { "Keys and sign-ins stay on this \(device). The switch decides which ones Ask offers." }
    static func accountSubtitleChatGPT(_ model: String) -> String { "ChatGPT account · \(model)" }
    static func accountSubtitleKey(_ model: String) -> String { "API key · \(model)" }
    static func accountSubtitleServer(host: String, model: String) -> String { "\(host) · \(model)" }
    static let accountSignInAgain = "Sign in again"
    static let accountKeyAgain = "Enter key again"
    static let accountAdd = "Add"
    static func accountSwitch(_ kind: ProviderKind) -> String { "Use \(kind.displayName) in Ask AI" }

    // MARK: - What each place is sent

    /// What a place is sent when a question is asked there, in one line: the
    /// line under each row of the Default picker, and the line in the band of
    /// the Apple's-servers card and of the accounts card. One function, so
    /// the picker and the cards cannot say it two ways.
    ///
    /// The house rule for every line that says what is sent (17 Dec 2026):
    /// plain words; say the most that could be sent, never a narrower account
    /// that a request could go beyond; and no engineer's terms (no
    /// "passages", no "tokens", no codes or identifiers). What a question
    /// across a series adds is said beside the switch that turns it on, and
    /// the privacy policy says the rest in full.
    static func sent(for place: AskAnswerer) -> String {
        place == .device ? sentDevice : sentSending
    }

    /// The device sends nothing anywhere: it makes the answer itself.
    static var sentDevice: String { "The answer is made on this \(device)." }
    /// Every place off the device, Apple's servers and each account alike:
    /// the most any of them is sent for a question about the open book.
    static let sentSending = "Your questions and the book up to this point."

    static let betterHeader = "Better answers"
    static let skipParatextHeader = "Book extras"
    static let skipParatextTitle = "Skip intros and previews"
    static let skipParatextNote = "Leaves out introductions, character lists, glossaries and previews in the book you’re reading."

    // MARK: - 06 Default picker

    static let pickerTitle = "Default"
    static let pickerIntro = "Where new questions start."
    static let pickerOn = "On"
    static let pickerOff = "Off"
    static let chipDevice = "Nothing leaves"
    static let chipApple = "Sent to Apple"
    static func chipProvider(_ kind: ProviderKind) -> String { "Sent to \(kind.displayName)" }
    static let pickerOffSubtitle = "Turned off. Turn it on in Ask AI to choose it."
    static let pickerFooter = "You can pick a different place each time you ask."

    // MARK: - 07 Apple's servers consent

    static let appleConsentTitle = "Use Apple’s servers?"
    static let appleConsentBody = "Only for questions you send to Apple’s servers, or all of them if you make it your default."
    /// What turning them on agrees to, in the shape of a key's consent.
    static var appleConsentSent: String {
        "When you ask with Apple’s servers, your question and passages from the book up to your place are sent to Apple. \(consentSeries)"
    }
    /// The second half of every consent: a question asked across a series.
    private static var consentSeries: String {
        "If you ask across a series, passages from the earlier books on this \(device) are sent too."
    }
    static let appleConsentOn = "Turn On"
    static let appleConsentNotNow = "Not Now"
    static let routeApple = "Apple"

    // MARK: - 08 Add an AI account

    static let addTitle = "Add an AI account"
    static let addIntro = "Ask with a model from an account you already have."
    static let addChatGPTTitle = "ChatGPT account"
    static let addChatGPTSubtitle = "Use your ChatGPT Plus or Pro plan. No key needed."
    static let addOpenAIKeyTitle = "OpenAI API key"
    static let addOpenAIKeySubtitle = "Billed to your OpenAI account, per question."
    static let addAnthropicKeyTitle = "Anthropic API key"
    static let addAnthropicKeySubtitle = "Billed to your Anthropic account, per question."
    static let addCustomServerTitle = "OpenAI-compatible server"
    static let addCustomServerSubtitle = "Ollama, LM Studio, llama.cpp, OpenRouter or your own server."
    static let anthropicWhy = "Claude needs an API key. Anthropic doesn’t let other apps sign in with a Claude plan."
    static let anthropicWhyLink = "Why?"
    static let anthropicWhyURL = URL(string: "https://code.claude.com/docs/en/legal-and-compliance")!
    static let addFooter = "Each one shows what it sends before you connect. ChatGPT and an OpenAI key can’t both be connected."
    static let addReplacesChatGPT = "Replaces your ChatGPT sign-in"
    static let addReplacesKey = "Replaces your OpenAI key"
    static let addAccountBack = "Add account"
    static let cancel = "Cancel"

    // MARK: - 09–11 ChatGPT

    static let chatGPTTitle = "ChatGPT"
    static let chatGPTIntro = "Use your ChatGPT Plus or Pro plan for Ask AI."
    static let chatGPTFactCost = "Counts toward your ChatGPT plan’s usage limit"
    static let factWhen = "Only when you ask with it, or make it your default"
    static var chatGPTFactSignIn: String { "Your sign-in stays on this \(device)" }
    static let chatGPTAgree = "Agree and Sign In"
    static let useKeyInstead = "Use an API Key Instead"
    static let chatGPTFooter = "You’ll sign in on OpenAI’s website. Nothing about your books is sent until you ask."
    /// What Agree and Sign In agrees to, above the button.
    static var chatGPTConsent: String {
        "When you ask with ChatGPT, your question and the book up to your place are sent to OpenAI. \(consentSeries)"
    }
    static let chatGPTSigningIn = "Signing in with ChatGPT…"
    static let chatGPTSigningInFooter = "Finish signing in on OpenAI’s website, then come back here."
    static let modelTitle = "Choose a model"
    static let modelHeaderPlan = "Models your ChatGPT plan can use"
    static let modelTested = "Tested with Issa Reader"
    /// The row the untested models are folded under.
    static let modelOthers = "Other models"
    static let modelFooterPlan = "Larger models answer better and use more of your plan’s limit."
    static let makeDefaultTitle = "Make it my default"
    /// "ChatGPT" for a sign-in, the company for a key.
    static func makeDefaultSubtitle(_ name: String) -> String { "Start new questions with \(name)." }
    static let chatGPTConnect = "Connect ChatGPT"

    // MARK: - 13–18 Keys

    static func keyTitle(_ kind: ProviderKind) -> String {
        kind == .openAICompatible ? serverTitle : "\(kind.displayName) API key"
    }
    static func keyFactCost(_ kind: ProviderKind) -> String {
        kind == .openAICompatible ? serverFactCost : "Billed to your \(kind.displayName) account, per question"
    }
    static let keyHeader = "Your key"
    static let keyField = "API key"
    static func keyPlaceholder(_ kind: ProviderKind) -> String {
        switch kind {
        case .openAI: "sk-proj-…"
        case .anthropic: "sk-ant-…"
        case .openAICompatible: "Leave blank if not required"
        }
    }
    static let keyPaste = "Paste"
    static let keyCheck = "Check Key"
    static func keyFooter(_ kind: ProviderKind) -> String {
        switch kind {
        case .openAI: "Create a key on the OpenAI platform, under API keys. It stays on this \(device)."
        case .anthropic: "Create a key in the Claude Console, under API keys. It stays on this \(device)."
        case .openAICompatible: serverFooter
        }
    }
    static let keyGetKey = "Get a key"
    static func keyGetKeyURL(_ kind: ProviderKind) -> URL? {
        switch kind {
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        case .anthropic: URL(string: "https://platform.claude.com/docs/en/get-api-key")!
        case .openAICompatible: nil
        }
    }
    static let anthropicHowToGetKey = "How to get a key"
    static let modelHeaderKey = "Models your key can use"
    static let modelHeaderServer = "Models on this server"
    static let modelFooterKey = "Larger models answer better and cost more per question."
    static let modelFooterServer = "Larger models answer better and may take longer on local hardware."
    static func keyConsent(_ kind: ProviderKind) -> String {
        if kind == .openAICompatible {
            return "When you ask with this server, your question and the book up to your place are sent to your AI server. \(consentSeries)"
        }
        return "When you ask with this key, your question and the book up to your place are sent to \(kind.displayName). \(consentSeries)"
    }
    static let keyAgree = "Agree and Add Key"

    // MARK: - OpenAI-compatible server

    static let serverTitle = "OpenAI-compatible server"
    static let serverAddressHeader = "Server"
    static let serverAddressField = "Server address"
    static let serverAddressPlaceholder = "http://localhost:11434/v1"
    static let serverKeyField = "API key (optional)"
    static let serverCheck = "Connect"
    static let serverManualProceed = "Enter Model ID Manually"
    static var serverFooter: String {
        "Works with Ollama, LM Studio, llama.cpp, OpenRouter and other Chat Completions servers. Any key you add stays on this \(device)."
    }
    static let serverInvalidURL = "Enter a valid http:// or https:// server address without embedded credentials."
    static let serverHTTPWarning = "Plain http:// sends your question and book excerpts unencrypted across the network."
    static let serverFactCost = "Runs on the server you choose, under its operator’s terms"
    static func serverConsent(_ host: String) -> String {
        "When you ask with this server, your question and the book up to your place are sent to \(host). \(consentSeries)"
    }
    static let serverAgree = "Agree and Add Server"
    static let serverManualModelHeader = "Model ID"
    static let serverManualModelPlaceholder = "e.g. qwen3:32b"
    static let serverKeyKeepPlaceholder = "Leave blank to keep saved key"
    static let serverClearSavedKey = "Remove saved key"
    static let manageServerAddress = "Server"
    static let manageServerKeyNone = "None"
    static let manageThinking = "Thinking"
    static func thinkingLabel(_ level: OpenAICompatibleThinking) -> String {
        switch level {
        case .serverDefault: "Server default"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra high"
        }
    }
    static let manageEditServer = "Edit Server"
    static let manageRemoveServer = "Remove Server"
    static var manageFooterServer: String { "Your server settings stay on this \(device). Keys aren’t synced or backed up." }
    static var removeServerBody: String {
        "Remove your AI server from this \(device)? Questions can't be sent there until you add it again."
    }

    // MARK: - 20–22 Manage

    static let manageSubtitleChatGPT = "Signed in with ChatGPT"
    static let manageSubtitleKey = "API key"
    static let manageUse = "Use in Ask AI"
    static let manageDefault = "Default"
    static let manageDefaultYes = "Yes"
    static let manageMakeDefault = "Make Default"
    static let manageMakeDefaultOff = "Turn it on first."
    static let manageAccount = "Account"
    static let manageKey = "Key"
    static let manageModel = "Model"
    static let manageHeader = "When you ask with it"
    static let manageSignOut = "Sign Out of ChatGPT"
    static let manageReplaceKey = "Replace Key"
    static let manageRemoveKey = "Remove Key"
    static var manageFooterSignIn: String { "Your sign-in stays on this \(device). It isn’t synced or backed up." }
    static var manageFooterKey: String { "Your key stays on this \(device). It isn’t synced or backed up." }
    static let signOutTitle = "Sign out of ChatGPT?"
    static let signOutBody = "Questions can’t be sent to OpenAI until you connect again."
    static let signOutConfirm = "Sign Out"
    /// Today's removal sentence, kept as it was.
    static func removeKeyBody(_ kind: ProviderKind) -> String {
        if kind == .openAICompatible { return removeServerBody }
        return "Remove the \(kind.displayName) key from this \(device)? Questions can't be sent to \(kind.displayName) until you add one again."
    }

    // MARK: - 23–25 Search model

    static let searchTitle = "On-device search model"
    static func searchSubtitle(_ size: String) -> String { "\(size) · one-time download" }
    static let searchRecommended = "Recommended"
    static let searchFactPassages = "Finds the passages a question needs, for better answers"
    static var searchFactLeaves: String { "Runs on this \(device). Doesn’t change what can leave it." }
    static let searchFactTokens = "Can use fewer of your AI account’s tokens"
    static func searchDownload(_ size: String) -> String { "Download · \(size)" }
    static let searchHowItWorks = "How it works"
    static let searchPageTitle = "Search model"
    static let searchPage1 = "Prepares your books so Ask AI can find the passages a question needs."
    static let searchPage2 = "Better passages, better answers. Issa Reader recommends it."
    static var searchPage3: String { "Runs on this \(device). It doesn’t change what can leave it." }
    static let searchPage4 = "With your own AI account, it can use fewer tokens on long books."
    static let searchPageSize = "Size"
    static let searchPageSourceTitle = "One-time download"
    static let searchPageSource = "From Apple, or from Issa Reader’s GitHub releases."
    static func searchPageDownload(_ size: String) -> String { "Download (\(size))" }
    static let searchDownloading = "Downloading…"
    static let searchIndexing = "Indexing this book for search"
    static let searchReady = "Ready"
    static let searchRemove = "Remove"
    static let searchFailed = "Couldn’t download"
    static let searchTryAgain = "Try Again"
    /// Today's, for a device whose hardware the model is not used on.
    static var searchNotUsed: String { "Not used on this \(device)" }
    // The model comes by itself with a method that sends questions (1.12.1).
    // Everything said about that: why it is here, what removing it means,
    // the question on a metered network, and the wait for Wi-Fi.

    /// The ready card's line: why 307 MB is on the device that the reader
    /// may never have asked for.
    static let searchReadyWhy = "Issa Reader downloads it when you turn on Apple’s servers or an AI account, to find what a question needs in the book."
    static let searchRemoveTitle = "Remove on-device search model?"
    static func searchRemoveConfirm(_ size: String) -> String { "Remove (\(size))" }
    /// What the model does, what removing it means, and that the reader's no
    /// is kept: the same sentence on Ask AI and on Downloads & storage.
    static func searchRemoveBody(_ size: String) -> String {
        "It finds what a question needs in the book. Without it, Ask searches by keyword. Removing it frees \(size) on this \(device), and it won’t download again unless you \(tapOrClick) Download."
    }
    /// The one line on Apple's servers' consent and the add-account screens:
    /// turning one on downloads the model too.
    static func searchAutoNote(_ size: String) -> String {
        "Also downloads the on-device search model (\(size)) on Wi-Fi. You can remove it in Ask AI."
    }
    static let searchAskTitle = "Download the search model now?"
    static func searchAskBody(_ size: String) -> String {
        #if os(macOS)
        "It’s \(size), and this Mac is on a metered connection, such as an iPhone hotspot or Low Data Mode. It can wait until it isn’t."
        #else
        "It’s \(size), and this \(device) is using cellular data or Low Data Mode. It can wait for Wi-Fi."
        #endif
    }
    static let searchAskNow = "Download Now"
    static let searchAskWait = "Wait for Wi-Fi"
    /// A Mac has no cellular radio: what it waits for is a connection that is
    /// not metered, as the Mac's other downloads say (`AppModel`).
    static var searchWaiting: String {
        #if os(macOS)
        "Waiting for an unmetered connection"
        #else
        "Waiting for Wi-Fi"
        #endif
    }
    private static var tapOrClick: String {
        #if os(macOS)
        "click"
        #else
        "tap"
        #endif
    }

    // MARK: - 26–27 The Ask sheet

    static let sheetAnswerWith = "Answer with"
    static let sheetMenuDefault = "Default"
    static let sheetMenuSettings = "Ask AI Settings…"
    // The messages-style sheet (1.10.0): one field pinned at the foot, whose
    // placeholder says what Send will do.
    static let sheetFieldNew = "Ask about the story so far…"
    static let sheetFieldHighlighted = "Ask about this selection…"
    static let sheetFieldFollowUp = "Ask a follow-up…"
    static let sheetClearHighlight = "Remove selected text"
    static let sheetFieldAnother = "Ask a new question…"
    static let sheetSend = "Send"
    static let sheetSendFollowUp = "Send follow-up"
    static let sheetAskAnother = "Ask another"
    static let sheetCopy = "Copy"
    static let sheetCancel = "Cancel"
    static let sheetWorkingNote = "You can close this; you'll be told when the answer is ready."
    static let sheetConversationFull = "This conversation has reached the model's memory limit. Ask a new question to keep going."
    static var sheetFollowUpLimit: String {
        "This conversation has reached the \(AskJob.followUpLimit) follow-up limit. Ask a new question to keep going."
    }
    static var sheetAskOnDeviceInstead: String { "Ask on this \(device) instead" }
    static let sheetCaptionChatGPT = "Sent to OpenAI, using your ChatGPT plan"
    static func sheetCaptionKey(_ kind: ProviderKind) -> String {
        if kind == .openAICompatible { return "Sent to your AI server" }
        return "Sent to \(kind.displayName), using your key"
    }
    static func sheetCaptionServer(_ host: String) -> String { "Sent to \(host)" }
    static func chipServer(_ host: String) -> String { "Sent to \(host)" }
    static let nudgeTitle = "Want stronger answers?"
    static let nudgeBody = "Use your ChatGPT or Claude account."
    static let nudgeSetUp = "Set Up"
    static let nudgeClose = "Not now"

    static let seriesDownloadAction = "Download"
    static let seriesDownloadAllTitle = "Ask across the series"
    static func seriesDownloadPartialTitle(_ books: String) -> String { "Include \(books)" }
    static let seriesDownloadNotDownloaded = "Not downloaded"
    static let seriesDownloadingDetail = "You can still ask about this book."

    static func seriesDownloadAll(_ books: String) -> String {
        "Download \(books) to ask across the series"
    }

    static func seriesDownloadPartial(_ books: String, count: Int) -> String {
        "Download \(books) to include \(count == 1 ? "it" : "them")"
    }

    static func seriesDownloading(_ books: String) -> String {
        "Downloading \(books)…"
    }

    static func seriesDownloadFailed(_ books: String) -> String {
        "\(books) didn’t download."
    }

    // MARK: - Ask by voice

    static let voicePreparing = "Starting microphone…"
    static let voiceListening = "Listening…"
    static let voiceDownloading = "Preparing on-device speech…"
    static var voiceDidntCatchThat: String {
        #if os(macOS)
        "Didn’t catch that. Click the mic to try again."
        #else
        "Didn’t catch that. Tap the mic to try again."
        #endif
    }
    static var voiceMicDenied: String {
        #if os(macOS)
        "Microphone access is turned off for Issa Reader. Turn it on in System Settings on this \(device) to ask by voice."
        #else
        "Microphone access is turned off for Issa Reader. Turn it on in Settings on this \(device) to ask by voice."
        #endif
    }
    static let voiceUnsupported = "On-device voice isn’t available for this language."
    static let voiceDownloadFailed = "Couldn’t download Apple’s on-device speech model. Check your connection and try again."
    static let voiceAudioUnavailable = "Couldn’t start the microphone right now."
    static let voiceActionLabel = "Ask by voice"
    static let voiceHoldHint = "Hold to ask by voice"
    static let voiceStopLabel = "Stop listening"
    static let voiceCancelLabel = "Cancel voice input"
    static var voiceOnDeviceNote: String { "Transcribed on this \(device)" }
    static var voiceOpenSettings: String {
        #if os(macOS)
        "System Settings"
        #else
        "Open Settings"
        #endif
    }
    static func voiceDidYouMean(_ name: String) -> String { "Did you mean \(name)?" }

    // MARK: - Ask across a series (Book extras, and the Downloads screen)

    static let seriesSwitchTitle = "Ask across a series"
    /// What the switch does, and the one place in Settings that says earlier
    /// books are sent: "the earlier books", the most a question across a
    /// series can send of them.
    static var seriesSwitchNote: String {
        "When you download a book in a series, the ebooks of the books before it download too, if each is under 30 MB. They’re listed only in \(downloadsScreen). When you ask across a series, the earlier books are sent too."
    }
    /// The Downloads screen, by the name the platform's Settings gives it.
    static var downloadsScreen: String {
        #if os(macOS)
        "Downloads"
        #else
        "Downloads & storage"
        #endif
    }
    /// The Downloads screen's heading over those ebooks, and its band.
    static let seriesHiddenHeader = "For Ask across a series"
    static let seriesHiddenNote = "Downloaded so you can ask across a series, and shown nowhere else. One you remove isn’t downloaded this way again."
    static let seriesHiddenRemove = "Remove"
    static let seriesHiddenWaiting = "Ebook · Waiting"
    static var seriesHiddenWaitingForWiFi: String {
        #if os(macOS)
        "Ebook · Waiting for an unmetered connection"
        #else
        "Ebook · Waiting for Wi-Fi"
        #endif
    }
    static func seriesHiddenDownloading(_ percent: Int) -> String { "Ebook · Downloading · \(percent)%" }
    static let searchModelBand = "Search model"
}
#endif
