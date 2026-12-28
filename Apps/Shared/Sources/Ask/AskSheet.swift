#if !os(tvOS)
import IssaAsk
import IssaUI
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A conversation about the book, nothing kept.
///
/// Laid out as a messages screen (1.10.0): the conversation scrolls above,
/// anchored to the bottom so the newest turn sits against the field, and one
/// field with a Send button is pinned at the foot. Before 1.10.0 the field sat
/// at the top and vanished once an answer arrived, and readers tapped Done
/// when they meant to send; now Send is always on screen next to the field and
/// Done is the only control at the top.
///
/// One view rather than screens, because it is one thought: the reader asks,
/// waits, reads, and either asks again or closes. A navigation stack between
/// them would put a Back button on a conversation that has nowhere to go back
/// to. Done always dismisses, and a working job carries on behind it — which is
/// the point of the whole job model, and the reason the waiting note says so
/// in words.
struct AskSheet: View {
    /// What is holding this view. Both fill the height they are offered now
    /// that the field is pinned at the foot: the sheet's detents decide its
    /// height, and the Mac's panel is a fixed frame the reader drags bigger.
    enum Layout {
        case sheet
        case panel
    }

    let model: ReaderModel
    var layout: Layout = .sheet
    let sheetID: UUID
    @Binding var highlight: AskHighlight?
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(PlaybackSettings.self) private var settings
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(LocalLibrary.self) private var local: LocalLibrary?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// What the reader is typing: the first question, a follow-up, or the
    /// next question after a conversation that takes no more.
    @State private var draft = ""
    /// The question Return was pressed on, until it is sent.
    @State private var returned: String?
    /// Whether the new line about to arrive was asked for, with Shift or
    /// Option held.
    @State private var startsLine = false
    /// The names the reader has met, read once when a voice turn starts: the
    /// same read gives the recogniser its hints and, when the turn ends, says
    /// which of Apple's alternatives is worth offering as a correction.
    @State private var voiceReadNames: [String] = []
    @State private var chips: [String] = AskSuggestions.chips(topNames: [])
    @State private var seriesResolution: AskSeriesResolution = .empty
    @State private var seriesVolumes: [AskScope.Volume] = []
    @State private var seriesLoadTask: Task<Void, Never>?
    @State private var seriesDownloadTask: Task<Void, Never>?
    @State private var availability = AskAvailability.current()
    /// Whether "Use Apple's servers" is offered, and whether it can be used.
    @State private var cloud: CloudAvailability = .unavailable(reason: "not read yet")
    /// Where this question goes. Starts at the Settings default for every new
    /// question, so choosing Apple's servers or a provider once never quietly
    /// sends the next one there too.
    @State private var choice: AskAnswerer = .device
    /// Whether the servers' availability has been read since the sheet opened.
    /// The question's starting choice is set from it once; the task that
    /// reads it runs again when the book finishes opening, and resetting the
    /// choice then overwrote a switch the reader had just turned — sending a
    /// question they had kept on the device to Apple's servers.
    @State private var cloudRead = false
    /// Whether the last Send arrived before the book had finished laying out.
    ///
    /// A flag rather than a computed check on the reader, because the two things
    /// it would have to ask — `askSource()` and `readingBoundary()` — build a
    /// `BookSource` and read the layout, and doing that on every render pass is
    /// the mistake `showsAskPill` was making a few files away.
    @State private var isStillOpening = false
    /// Whether the Ask AI page is open over the sheet, from the menu's "Ask AI
    /// Settings…" or the set-up prompt's Set Up.
    @State private var showsSettings = false
    /// Until when the latest turn's question is held at the top of the view.
    /// An answer's arrival scrolls there, but the sheet then grows from medium
    /// to large and the sources open under the answer, and after those the
    /// view sat on the answer's end instead (the extra-large-text phone's
    /// first answer in the 1.10.0 (76) sweep). A moment, not for good: a reader
    /// opening a source further down must not be thrown back to the question.
    @State private var holdsLatestTurnUntil = Date.distantPast
    @FocusState private var fieldFocused: Bool
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    /// Reported upwards so the presenting sheet can grow from medium to large
    /// when the conversation needs the room. Measured rather than guessed: a
    /// two-line answer in a half sheet and a nine-line one in the same half
    /// sheet are different failures.
    var onContentHeight: ((CGFloat) -> Void)?

    init(
        model: ReaderModel,
        layout: Layout = .sheet,
        sheetID: UUID,
        highlight: Binding<AskHighlight?> = .constant(nil),
        onContentHeight: ((CGFloat) -> Void)? = nil,
    ) {
        self.model = model
        self.layout = layout
        self.sheetID = sheetID
        self._highlight = highlight
        self.onContentHeight = onContentHeight
    }

    private var job: AskJob? { coordinator.job(for: model.book.uuid) }

    /// The reader's own providers. Empty for nearly everyone, and then the
    /// sheet is exactly what it was: no picker until a key is registered.
    private var providers: [ProviderKind] { coordinator.keys.registered }

    /// Whether anything here can answer: the device, or a reader's own
    /// provider — which brings Ask to a device that cannot run Apple
    /// Intelligence.
    private var canAsk: Bool {
        coordinator.canAsk(deviceReady: availability.isReady, providersOff: settings.askProvidersOff)
    }

    /// The places this question could go, for the picker: those that are on.
    private var choices: [AskAnswerer] {
        AskDefaults.offered(
            settings: settings, registered: providers, deviceSupported: AskDefaults.supported(availability),
            cloudOffered: availability.isReady && cloud.offersSwitch,
        )
    }

    /// Where a new question starts.
    private var defaultChoice: AskAnswerer? {
        AskDefaults.defaultAnswerer(stored: settings.askDefaultAnswerer, offered: choices, registered: coordinator.keys.registered)
    }

    /// The model the pill names, for a question going to a reader's provider.
    private var pillModel: String? {
        if let name = job?.providerModelName { return name }
        guard let kind = choice.provider else { return nil }
        return coordinator.keys.registration(for: kind)?.model.displayName
    }

    /// What the pill under the latest turn has to say, when it has anything.
    ///
    /// Nil for a failure, which has nothing to disclose, and nil for
    /// `.withheld` — an answered state with nothing behind it: the "not yet"
    /// sentinel is a constant in this repo, and the pill under it used to say a
    /// machine had written it. While the reader types, the band under "Answer
    /// with" says where the question will go; a pill saying it again was the
    /// same fact twice. The working state gets the same wording as the answer
    /// rather than none, so a pill does not blink out for the twenty seconds a
    /// generation takes.
    private var originState: AskOriginState? {
        guard canAsk else { return nil }
        switch job?.state {
        case .none, .failed:
            return nil
        case .working:
            return .unanswered(job?.answeredBy ?? .device)
        case let .answered(answer):
            return answer.origin == .withheld ? nil : .answered(answer.origin, job?.answeredBy ?? .device)
        }
    }

    /// The question's starting choice: the reader's default, where the servers
    /// can take a question at all.
    private func resetAnswerer() {
        choice = defaultChoice ?? .device
        if choice == .cloud { coordinator.prepareCloud() }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Metrics.spacing24)
                .padding(.top, Metrics.spacing16)
                .padding(.bottom, Metrics.spacing12)
            conversation
            if canAsk { composer }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.paper)
        #if os(macOS)
        .sheet(isPresented: $showsSettings) { settingsSheet }
        #else
        // The reader's "Go to your latest place?" question, here because on
        // the iPhone and iPad this sheet covers the page: shown by this sheet,
        // or by its own settings sheet while that one is up, and never by
        // both, which UIKit would refuse. The Mac's Ask is a popover, which
        // leaves the reader window's own alert free to show.
        .latestPlaceAlert(model: model, isTopmost: !showsSettings)
        .sheet(isPresented: $showsSettings) { settingsSheet.latestPlaceAlert(model: model) }
        #endif
        // Keyed on whether the book has finished opening. The sparkle opens
        // this sheet while the book is still laying out, when there is no file
        // to warm up from, and a bare `.task` ran once, found nothing, and was
        // never run again: no warm-up for that book at all, so the reader's
        // question built the index itself — and a warm-up started by the next
        // opening raced it over the same file.
        .task(id: model.package != nil) {
            // Availability can have changed since the app launched — the reader
            // may have been to Settings and turned Apple Intelligence on — and
            // this is the moment the copy has to be right.
            coordinator.keys.refresh()
            availability = coordinator.deviceAvailability()
            cloud = coordinator.cloudAvailability()
            if job == nil, !cloudRead {
                resetAnswerer()
                // Focused on open when typing; skip keyboard flash when launching voice.
                if coordinator.voice.pendingLaunchBookUUID != model.book.uuid {
                    fieldFocused = true
                }
            }
            cloudRead = true
            // Before the availability guard: a notification was delivered while
            // Apple Intelligence was on, and turning it off afterwards must not
            // leave the banner about it sitting on the lock screen for ever.
            coordinator.reopened(bookUUID: model.book.uuid)
            // The index is built and the chips found wherever something can
            // answer. Nothing in this is a request to a provider: the device's
            // model is warmed only where it is ready (`AskCoordinator.prepare`).
            guard canAsk else { return }
            coordinator.prepare(for: model)
            refreshSeries()
            if coordinator.voice.consumePendingLaunch(for: model.book.uuid) {
                startVoiceCapture(for: voiceTarget)
            }
            chips = await coordinator.suggestions(for: model)
        }
        .onChange(of: coordinator.voice.pendingLaunchBookUUID) { _, pending in
            guard pending == model.book.uuid, canAsk else { return }
            if coordinator.voice.consumePendingLaunch(for: model.book.uuid) {
                startVoiceCapture(for: voiceTarget)
            }
        }
        .onChange(of: downloadsKey) {
            guard canAsk else { return }
            refreshSeries()
        }
        .onDisappear {
            seriesLoadTask?.cancel()
            seriesLoadTask = nil
        }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: Metrics.spacing8) {
            Text("Ask about this book")
                .font(Typography.headline)
                .foregroundStyle(Palette.ink)
            BetaPill()
            Spacer()
            Button("Done") { dismiss() }
                .font(Typography.callout.weight(.semibold))
                .foregroundStyle(Palette.tangerine)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
    }

    // MARK: - Conversation

    /// The turns, scrolling, with the newest against the field.
    ///
    /// Anchored to the bottom twice over: a conversation shorter than the
    /// sheet rests on the field rather than hanging from the title, and a new
    /// sheet opens on the latest turn. When a question goes, the view follows
    /// it down; when its answer arrives, the view goes to the top of that turn
    /// so a long answer is read from its first line, not its last (1.10.0;
    /// before it the conversation grew downwards and the newest answer ended
    /// up below the fold, UI-1).
    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                conversationContent
                    .padding(.horizontal, Metrics.spacing24)
                    .padding(.top, Metrics.spacing4)
                    .padding(.bottom, Metrics.spacing16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Only once an answer is on screen: a new question with
                    // its chips and band, or a question being worked out, must
                    // not drag a medium sheet open over the page it is about.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if job?.state.isAnswered == true { onContentHeight?(height) }
                    }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("ask.conversation")
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .onChange(of: turnKey) { _, _ in
                guard let job else { return }
                holdsLatestTurnUntil = job.state.isWorking ? .distantPast : .now.addingTimeInterval(1.5)
                withAnimation(.easeOut(duration: 0.25)) {
                    if job.state.isWorking {
                        proxy.scrollTo(Self.endID, anchor: .bottom)
                    } else {
                        proxy.scrollTo(Self.latestTurnID, anchor: .top)
                    }
                }
            }
            // The sheet's height and the content's, which change just after
            // an answer arrives; the scroll itself changes neither, so this
            // cannot feed itself.
            .onScrollGeometryChange(for: CGSize.self) { geometry in
                CGSize(width: geometry.containerSize.height, height: geometry.contentSize.height)
            } action: { _, _ in
                if Date.now < holdsLatestTurnUntil { proxy.scrollTo(Self.latestTurnID, anchor: .top) }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { holdsLatestTurnUntil = .distantPast }
            }
        }
    }

    private static let latestTurnID = "ask.turn.latest"
    private static let endID = "ask.conversation.end"

    /// Changes when a turn starts or ends, not with every streamed word.
    private var turnKey: String {
        guard let job else { return "none" }
        let phase = switch job.state {
        case .working: "working"
        case .answered: "answered"
        case .failed: "failed"
        }
        return "\(job.earlier.count)-\(phase)"
    }

    @ViewBuilder
    private var conversationContent: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing24) {
            if !canAsk {
                unavailable
            } else if let job {
                ForEach(job.earlier) { exchange in
                    earlierTurn(exchange, scope: job.seriesScope)
                }
                latestTurn(job)
                    .id(Self.latestTurnID)
            } else {
                newQuestion
            }
            Color.clear.frame(height: 0).id(Self.endID)
        }
    }

    @ViewBuilder
    private func latestTurn(_ job: AskJob) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing16) {
            QuestionBubble(text: job.question, highlight: job.highlight?.text, maxWidth: bubbleWidth)
            switch job.state {
            case .working:
                working(job)
            case let .answered(answer):
                // An answer with no prose in it is a failure that got this far.
                // The engine refuses those now, so this is the last line of
                // defence — and it is the line that would have turned 1.2.0
                // (41)'s blank card into a sentence the reader could act on.
                if answer.text.isEmpty {
                    failed(job, .other(AskFailure.couldNotAnswer))
                } else {
                    answered(job, answer)
                }
            case let .failed(failure):
                failed(job, failure)
            }
        }
    }

    /// An earlier turn: the question, the answer and what it rests on, without
    /// the footnote, the actions or the pill, which belong to the latest.
    private func earlierTurn(_ exchange: AskJob.Exchange, scope: AskScope?) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing16) {
            QuestionBubble(text: exchange.question, highlight: exchange.highlight?.text, maxWidth: bubbleWidth)
            AnswerText(text: exchange.answer.text)
            AskSourcesRow(
                sources: exchange.answer.sources,
                title: { source in
                    AskSeriesResolution.sourceHeading(for: source, in: scope) {
                        model.title(inSpineItem: $0.passage.spineIndex, atOffset: $0.passage.start)
                    }
                },
                canOpen: { canOpenSource($0, scope: scope) },
                onOpen: openInTheBook,
                opensFirst: false,
            )
        }
    }

    /// The design's 310 on a phone; a third of the width, at least that, on a
    /// wider sheet, so a question still reads as a bubble on an iPad or a Mac.
    private var bubbleWidth: CGFloat {
        #if os(iOS)
        horizontalSizeClass == .regular ? 420 : 310
        #else
        360
        #endif
    }

    // MARK: - A new question

    private var newQuestion: some View {
        let downloads = seriesDownloads
        return VStack(alignment: .leading, spacing: Metrics.spacing16) {
            answerer

            if showsSeriesSendButtons {
                Text(seriesResolution.scopeCaption(omittingMissing: downloads?.coversAllMissing == true))
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ask.seriesCaption")
            }

            // Six, wrapped. Two of them were two spellings of the same idea —
            // "Who is X?" and the recap — and a reader who wanted to know what
            // the feature could do learned that it did those two things.
            //
            // `FlowRow` rather than an `HStack` that clips or a scroller: the
            // chips are different lengths, a fixed row leaves the last one half
            // off the screen, and `AskSourcesRow` explains why a horizontal
            // scroller inside a sheet detent is a gesture fight. It is the same
            // layout the book details screen wraps its tags with.
            if highlight == nil {
                FlowRow(spacing: Metrics.spacing8) {
                    ForEach(chips, id: \.self) { chip in
                        Button {
                            send(chip, includeSeries: false)
                        } label: {
                            Text(chip)
                                .font(Typography.footnote)
                                .foregroundStyle(Palette.inkSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .padding(.horizontal, Metrics.spacing12)
                                // The text's own height and 8 above and below, as
                                // before 1.10.0: a 44-point minimum in build 76
                                // made the chips look swollen (the user, 3 Dec 2026).
                                .padding(.vertical, Metrics.spacing8)
                                .background(Palette.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // The chips take the same path as the field, so they need the same
            // answer: tapping one before the book is laid out used to do
            // nothing at all.
            if isStillOpening {
                Text("Still opening this book. Try again in a moment.")
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ask.stillOpening")
            }

            if let downloads {
                seriesDownloadCard(downloads)
            }

            if showsSetupNudge {
                setupNudge
            }
        }
    }

    /// Where this question goes, and what it sends.
    ///
    /// A menu of every place that is on whenever there is more than one — the
    /// default first, then the rest, then the way to Ask AI's settings — and
    /// under it, always, the band that says what leaves the device and to
    /// whom: the same band Settings draws on each place's card. A menu rather
    /// than a segmented control, because four places do not fit a phone's
    /// width at the larger text sizes, and never a menu of one (`ios27` pill).
    /// Only on a new question: once it is sent the place is fixed for that
    /// conversation, and the pill under the answer says where it came from.
    private var answerer: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing12) {
            if choices.count > 1 {
                HStack(spacing: Metrics.spacing8) {
                    Text(AskAICopy.sheetAnswerWith)
                        .font(Typography.callout)
                        .foregroundStyle(Palette.ink)
                    Spacer(minLength: Metrics.spacing8)
                    answererMenu
                }
                .frame(minHeight: 44)
            }
            AskDisclosureBand(disclosure: captionDisclosure)
                .accessibilityIdentifier("ask.answerer.caption")
        }
        .onChange(of: choice) { _, now in
            if now == .cloud { coordinator.prepareCloud() }
        }
        // A place switched off while the sheet is open — from another window
        // on the Mac or the iPad — is no longer where this question goes, and
        // the band must not keep naming it: back to the default.
        .onChange(of: choices) { _, now in
            if !now.contains(choice) { resetAnswerer() }
            refreshSeries()
        }
    }

    private var answererMenu: some View {
        Menu {
            ForEach(AskDefaults.defaultFirst(choices, default: defaultChoice), id: \.self) { place in
                Toggle(isOn: Binding(get: { choice == place }, set: { if $0 { choice = place } })) {
                    Text(AskDefaults.choiceTitle(place, model: modelName(place)))
                    if place == defaultChoice { Text(AskAICopy.sheetMenuDefault) }
                }
                .accessibilityIdentifier("ask.answerer.\(AskDefaults.settingsValue(place))")
            }
            Divider()
            Button { openAskSettings() } label: {
                Label(AskAICopy.sheetMenuSettings, systemImage: "gearshape")
            }
            .accessibilityIdentifier("ask.answerer.settings")
        } label: {
            #if os(macOS)
            // Bare text on the Mac. A `Menu` there is an AppKit pop-up that
            // draws its own bezel and arrows around whatever label it is
            // handed, so the phone's chevron came out as a second control
            // inside the first (`LibraryHeader.tagsChip`).
            Text(AskDefaults.choiceTitle(choice))
            #else
            HStack(spacing: 4) {
                Text(AskDefaults.choiceTitle(choice))
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(Typography.callout)
            .foregroundStyle(Palette.tangerineText.color)
            .frame(minHeight: 44)
            #endif
        }
        #if os(macOS)
        .fixedSize()
        #else
        .menuStyle(.button)
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(AskAICopy.sheetAnswerWith)
        .accessibilityValue(AskDefaults.choiceTitle(choice))
        .accessibilityIdentifier("ask.answerer")
    }

    private func modelName(_ place: AskAnswerer) -> String? {
        place.provider.flatMap { coordinator.keys.registration(for: $0)?.model.displayName }
    }

    /// The band under the menu. The device chosen while it cannot answer yet
    /// — Apple Intelligence off or downloading — says why, and Apple's
    /// servers with the day's allowance spent say when it comes back, rather
    /// than the question going somewhere the reader did not pick.
    private var captionDisclosure: AskDisclosure {
        if choice == .device, !availability.isReady {
            return .warning(Self.unavailableSentence(for: availability))
        }
        if choice == .cloud, let limit = Self.cloudLimitSentence(for: cloud) {
            return .warning(limit)
        }
        // The third label only where this book has earlier ones to send: the
        // same condition as the caption and the button that would send them.
        return .caption(for: choice, authMethod: choiceAuthMethod, offersSeries: showsSeriesSendButtons, serverHost: choiceServerHost)
    }

    private var choiceAuthMethod: AIKeys.AuthMethod {
        choice.provider.flatMap { coordinator.keys.registration(for: $0)?.authMethod } ?? .apiKey
    }

    private var choiceServerHost: String? {
        guard choice == .openAICompatible else { return nil }
        return coordinator.keys.registration(for: .openAICompatible)?.baseURL.map {
            ProviderKind.serverDisplayHost($0)
        }
    }

    /// Apple's servers with today's allowance spent: when it comes back.
    /// Static and pure so a test can hold it to saying so.
    static func cloudLimitSentence(for cloud: CloudAvailability) -> String? {
        guard case let .limitReached(resetDate) = cloud else { return nil }
        return AskFailure.cloudLimitReached(resetDate: resetDate).message(deviceNoun: AskDevice.noun)
    }

    // MARK: - Set-up prompt

    /// Shown with a new question to a reader with no account of their own,
    /// until they close it: the one place outside Settings that says an
    /// account can answer instead.
    private var showsSetupNudge: Bool {
        job == nil && canAsk && providers.isEmpty && !settings.askSetupNudgeDismissed && seriesDownloads == nil
    }

    private var setupNudge: some View {
        // Side by side, as the design draws it; stacked at the accessibility
        // text sizes, where a sentence, a button and a close button in one
        // row leave the sentence a word per line.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Metrics.spacing12))
            : AnyLayout(HStackLayout(spacing: Metrics.spacing12))
        return layout {
            HStack(spacing: Metrics.spacing12) {
                AskIconCircle(symbol: "sparkle", tone: Palette.Band.provider)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AskAICopy.nudgeTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text(AskAICopy.nudgeBody)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: Metrics.spacing12) {
                Button(AskAICopy.nudgeSetUp) { openAskSettings() }
                    .buttonStyle(AskPrimaryButtonStyle(fullWidth: false))
                    .accessibilityIdentifier("ask.nudge.setUp")
                Button {
                    settings.askSetupNudgeDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(minWidth: 32, minHeight: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AskAICopy.nudgeClose)
                .accessibilityIdentifier("ask.nudge.close")
            }
        }
        .padding(Metrics.spacing16)
        .background(Palette.Band.provider.fill.color, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.nudge")
    }

    // MARK: - Ask AI settings from the sheet

    /// The Ask AI page, over the reader on the phone and the iPad, and the
    /// Settings window's own tab on the Mac.
    private func openAskSettings() {
        #if os(macOS)
        UserDefaults.standard.set(SettingsWindowTab.askAI.rawValue, forKey: SettingsWindowTab.storageKey)
        openSettings()
        #else
        showsSettings = true
        #endif
    }

    private var settingsSheet: some View {
        NavigationStack {
            AskAISettingsPage()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showsSettings = false }
                            .accessibilityIdentifier("ask.settings.done")
                    }
                }
        }
        .tint(Palette.tangerineText.color)
        // Back to this question, with whatever the reader changed: a place
        // turned off is no longer where it goes, and a newly added provider or
        // cloud toggle unlocks series warm-up immediately.
        .onDisappear {
            coordinator.keys.refresh()
            availability = coordinator.deviceAvailability()
            cloud = coordinator.cloudAvailability()
            if !choices.contains(choice) { resetAnswerer() }
            if canAsk {
                coordinator.prepare(for: model)
                refreshSeries()
            }
        }
    }

    // MARK: - Series Ask

    /// Resolves earlier downloaded whole-number books in the series, opens
    /// their EPUB headers off the main actor, and starts sequential index
    /// warm-up only when Ask is enabled and a cloud or user provider is offered
    /// (Ask-off and device-only readers pay zero EPUB I/O and zero background
    /// earlier-volume embedding).
    private func refreshSeries() {
        seriesLoadTask?.cancel()
        let resolved = settings.askEnabled && settings.askSeries && choices.contains(where: { $0 != .device })
            ? AskSeriesResolution.resolve(for: model.book, app: app, local: local)
            : .empty
        guard !resolved.isEmpty else {
            seriesResolution = resolved
            seriesVolumes = []
            seriesLoadTask = nil
            coordinator.prepareEarlierVolumes([], for: model.book.uuid)
            return
        }
        seriesLoadTask = Task {
            let opened = await Task.detached(priority: .utility) {
                resolved.openVolumes()
            }.value
            guard !Task.isCancelled else { return }
            seriesVolumes = opened.volumes
            seriesResolution = resolved.dropping(failedNumbers: opened.failedNumbers)
            coordinator.prepareEarlierVolumes(
                opened.volumes.map(\.source), for: model.book.uuid,
            )
        }
    }

    /// Side-by-side send buttons appear whenever earlier whole-number books of
    /// the current series are open on the device and a cloud or user provider
    /// is selected (the on-device model stays single-book).
    private var showsSeriesSendButtons: Bool {
        !seriesVolumes.isEmpty && !seriesResolution.isEmpty && choice != .device
    }

    /// Bumped or changed whenever a book lands on the device or leaves it,
    /// which is when the earlier books of the series have to be resolved again.
    private var downloadsKey: [Int] {
        // And the series' queue, which hides a book from the card while its
        // ebook is fetched on its own and offers it again when that is given up.
        [app?.downloadsRevision ?? 0, app?.downloadedUUIDs.count ?? 0, app?.seriesEbookQueue.count ?? 0]
    }

    /// Where the missing earlier books' downloads stand, or nil when the card
    /// that offers them has no place here: Ask is off, the device answers
    /// alone, the reader may not download, nothing is left to fetch, or the
    /// offer was dismissed (or cannot be taken up offline) with nothing under
    /// way.
    private var seriesDownloads: AskSeriesResolution.DownloadStatus? {
        guard settings.askEnabled, settings.askSeries, choice != .device, let app,
              case .signedIn(let user)? = app.session?.state,
              user.permissions?.bookDownload != false
        else { return nil }
        let status = seriesResolution.downloadStatus(
            state: { app.transferState(for: $0) },
            refusal: { app.downloadRefusals[$0] },
        )
        guard !status.pending.isEmpty else { return nil }
        guard status.isUnderWay
            || (app.reachability.isOnline && !settings.isSeriesDownloadDismissed(model.book.uuid))
        else { return nil }
        return status
    }

    private func startEarlierSeriesDownloads(_ items: [AskSeriesResolution.DownloadItem]) {
        guard let app, !items.isEmpty else { return }
        seriesDownloadTask?.cancel()
        seriesDownloadTask = Task {
            for item in items {
                guard !Task.isCancelled else { break }
                _ = await app.download(item.book, format: item.format)
                if Task.isCancelled {
                    app.cancelDownload(item.job)
                    break
                }
            }
        }
    }

    private func seriesDownloadCard(_ downloads: AskSeriesResolution.DownloadStatus) -> some View {
        AskSeriesDownloadCard(
            phase: seriesResolution.downloadCardPhase(for: downloads, allMissing: !showsSeriesSendButtons),
            refusal: downloads.active.isEmpty ? downloads.refusal : nil,
            onDownload: { startEarlierSeriesDownloads(downloads.pending) },
            onCancel: {
                seriesDownloadTask?.cancel()
                seriesDownloadTask = nil
                for item in downloads.active { app?.cancelDownload(item.job) }
            },
            onRetry: { startEarlierSeriesDownloads(downloads.failed.map(\.item)) },
            onDismiss: {
                // What failed or was turned away goes with the card.
                for entry in downloads.failed { app?.cancelDownload(entry.item.job) }
                for item in downloads.pending where app?.downloadRefusals[item.job] != nil {
                    app?.cancelDownload(item.job)
                }
                settings.dismissSeriesDownload(model.book.uuid)
            },
        )
    }

    private var seriesSendButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.spacing8) {
                singleBookSendButton(fillsWidth: false)
                seriesSendButton(fixedHorizontal: true)
            }
            VStack(spacing: Metrics.spacing8) {
                singleBookSendButton(fillsWidth: true)
                seriesSendButton(fixedHorizontal: false)
            }
        }
    }

    private func singleBookSendButton(fillsWidth: Bool) -> some View {
        Button {
            sendFromButton(includeSeries: false)
        } label: {
            Text("Ask")
                .font(Typography.callout.weight(.semibold))
                .foregroundStyle(Palette.ink)
                .opacity(!draftIsEmpty ? 1 : 0.45)
                .lineLimit(fillsWidth ? 2 : 1)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: !fillsWidth, vertical: false)
                .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 44)
                .padding(.horizontal, fillsWidth ? Metrics.spacing12 : Metrics.spacing16)
                .background(
                    Palette.surface,
                    in: RoundedRectangle(cornerRadius: Metrics.radiusMedium, style: .continuous),
                )
                .overlay {
                    RoundedRectangle(cornerRadius: Metrics.radiusMedium, style: .continuous)
                        .strokeBorder(Palette.borderStrong, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .disabled(draftIsEmpty)
        .accessibilityIdentifier("ask.send")
    }

    private func seriesSendButton(fixedHorizontal: Bool) -> some View {
        Button {
            sendFromButton(includeSeries: true)
        } label: {
            Text(seriesResolution.buttonTitle)
                .font(Typography.callout.weight(.semibold))
                .foregroundStyle(.white)
                .opacity(!draftIsEmpty ? 1 : 0.7)
                .lineLimit(fixedHorizontal ? 1 : 2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: fixedHorizontal, vertical: false)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, Metrics.spacing12)
                .background(
                    Palette.tangerineButton.color.opacity(!draftIsEmpty ? 1 : 0.35),
                    in: RoundedRectangle(cornerRadius: Metrics.radiusMedium, style: .continuous),
                )
        }
        .buttonStyle(.plain)
        .disabled(draftIsEmpty)
        .accessibilityIdentifier("ask.sendSeries")
    }

    // MARK: - The field

    /// What Send does, decided by what is on screen — and what the field's
    /// placeholder says it will do.
    private enum ComposerMode: Equatable {
        /// No conversation yet: the question goes where the selector says.
        case newQuestion
        /// The conversation takes follow-ups: Send continues it.
        case followUp
        /// It does not — the device answered, or the conversation is full or
        /// at its limit: Send starts a fresh conversation at the same place.
        case another
        /// An answer is being worked out; the field waits.
        case waiting
    }

    private var composerMode: ComposerMode {
        guard let job else { return .newQuestion }
        if job.state.isWorking { return .waiting }
        return continues(job) ? .followUp : .another
    }

    /// Whether this conversation takes another question: a reader's own
    /// provider or Apple's servers, still switched on, with room and turns
    /// left. A failed follow-up can be asked past — the failed question is
    /// simply not part of the conversation — but not a full one.
    private func continues(_ job: AskJob) -> Bool {
        job.canContinue(offered: choices)
    }

    private var placeholder: String {
        switch composerMode {
        case .newQuestion: highlight == nil ? AskAICopy.sheetFieldNew : AskAICopy.sheetFieldHighlighted
        case .followUp: AskAICopy.sheetFieldFollowUp
        case .another: AskAICopy.sheetFieldAnother
        case .waiting: job?.engine == nil ? AskAICopy.sheetFieldAnother : AskAICopy.sheetFieldFollowUp
        }
    }

    private var draftIsEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The field and Send, pinned at the foot under a hairline.
    ///
    /// Send is always there — dimmed until there is something to send, then
    /// filled — because Done at the top was what readers tapped when they
    /// meant to send. Return sends too, and the keyboard says so.
    private var composer: some View {
        let mode = composerMode
        let target = voiceTarget
        let listening = isListening
        let alternatives = listening ? [] : voiceAlternatives
        let showSeriesButtons = (mode == .newQuestion && showsSeriesSendButtons)
        return VStack(spacing: 0) {
            Rectangle()
                .fill(Palette.border)
                .frame(height: 1)
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                if mode == .newQuestion, let activeHighlight = highlight {
                    HStack(alignment: .center, spacing: Metrics.spacing8) {
                        HighlightQuote(text: activeHighlight.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            highlight = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Palette.inkTertiary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(AskAICopy.sheetClearHighlight)
                        .accessibilityIdentifier("ask.highlight.clear")
                    }
                    .padding(.leading, Metrics.spacing12)
                    .padding(.trailing, Metrics.spacing4)
                    .padding(.vertical, Metrics.spacing8)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Palette.border, lineWidth: 1)
                    }
                    .accessibilityIdentifier("ask.highlight.strip")
                }
                if !alternatives.isEmpty {
                    voiceAlternativesBar(alternatives)
                }
                if !listening, coordinator.voice.showsBanner(for: target, bookUUID: model.book.uuid, sheetID: sheetID) {
                    voiceBanner
                }
                if listening {
                    voiceLiveField(mode: mode, showSeriesButtons: showSeriesButtons)
                } else {
                    // The buttons stay on the last line, under the thumb, as
                    // the field grows.
                    HStack(alignment: .bottom, spacing: Metrics.spacing4) {
                        TextField(placeholder, text: typed, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(Typography.body)
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1 ... (dynamicTypeSize.isAccessibilitySize ? Self.mostLargeLines : Self.mostLines))
                            .submitLabel(.send)
                            .focused($fieldFocused)
                            .onSubmit { submit(includeSeries: showSeriesButtons) }
                            .onKeyPress(keys: [.return], phases: .down) { startLine($0) }
                            .onChange(of: returned) {
                                guard let question = returned else { return }
                                returned = nil
                                draft = question
                                submit(includeSeries: showSeriesButtons)
                            }
                            .onChange(of: draft) {
                                coordinator.voice.clearNotice(forBookUUID: model.book.uuid, sheetID: sheetID)
                            }
                            .accessibilityIdentifier("ask.field")
                            .padding(.vertical, Metrics.spacing8)
                            .frame(minHeight: Self.lineHeight)
                        voiceMicButton(for: target, disabled: mode == .waiting)
                            .padding(.vertical, (Self.lineHeight - Self.voiceControlSize) / 2)
                        if !showSeriesButtons {
                            Button { submit() } label: {
                                sendCircleIcon(enabled: !draftIsEmpty && mode != .waiting)
                            }
                            .buttonStyle(.plain)
                            .disabled(draftIsEmpty || mode == .waiting)
                            .accessibilityLabel(mode == .followUp ? AskAICopy.sheetSendFollowUp : AskAICopy.sheetSend)
                            .accessibilityIdentifier("ask.send")
                            .padding(.vertical, (Self.lineHeight - 44) / 2)
                        }
                    }
                    .padding(.leading, Metrics.spacing12)
                    .padding(.trailing, 2)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Palette.border, lineWidth: 1)
                    }
                }

                if showSeriesButtons {
                    seriesSendButtons
                }
            }
            .padding(.horizontal, Metrics.spacing16)
            .padding(.top, Metrics.spacing8)
            .padding(.bottom, layout == .panel ? Metrics.spacing16 : Metrics.spacing12)
        }
        .opacity(mode == .waiting ? 0.55 : 1)
        .disabled(mode == .waiting)
        #if os(iOS)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: coordinator.voice.micReadyPulse)
        #endif
    }

    /// How many lines of a question the field shows before it scrolls, and how
    /// many at the largest text sizes, where six would leave no room for the
    /// conversation.
    private static let mostLines = 6
    private static let mostLargeLines = 3
    /// The field with one line in it, and so the row its buttons stand in.
    private static let lineHeight: CGFloat = 46

    /// The question, watched for Return: in a field of several lines iOS
    /// starts a new one with it, whatever the key says. The Mac's Return
    /// sends, through `onSubmit`.
    private var typed: Binding<String> {
        Binding(
            get: { draft },
            set: { text in
                #if os(iOS)
                if !startsLine { returned = AskFieldReturn.question(draft, text) }
                #endif
                startsLine = false
                draft = text
            })
    }

    /// Return with Shift or Option held starts a new line. Any other is the
    /// field's own, which knows a word still being composed from a question
    /// that is finished.
    private func startLine(_ press: KeyPress) -> KeyPress.Result {
        guard !press.modifiers.isDisjoint(with: [.shift, .option]) else { return .ignored }
        #if os(macOS)
        // What the Mac does for Option+Return already.
        NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
        return .handled
        #else
        startsLine = true
        return .ignored
        #endif
    }

    private func submit(includeSeries: Bool = false) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch composerMode {
        case .waiting:
            return
        case .newQuestion:
            send(text, includeSeries: includeSeries)
        case .followUp:
            guard coordinator.followUp(text, bookUUID: model.book.uuid) != nil else { return }
            draft = ""
            fieldFocused = false
        case .another:
            // At the place this conversation was at, while it is still on;
            // otherwise wherever a new question starts.
            let place = job.map(\.answerer).flatMap { choices.contains($0) ? $0 : nil }
                ?? defaultChoice ?? .device
            ask(text, at: place, includeSeries: false)
        }
    }

    /// Sends a new question from the selector, or says why it could not be
    /// sent.
    private func send(_ text: String, includeSeries: Bool = false) {
        // What the reader chose, if it can still take a question.
        let answerer: AskAnswerer = choices.contains(choice) ? choice : (choices.first ?? .device)
        ask(text, at: answerer, includeSeries: includeSeries)
    }

    /// The reader's position and the book's file are both missing for the
    /// second or two a book takes to lay out — which is exactly when a reader
    /// who tapped the sparkle on the way in is typing. Sending then used to
    /// wipe the field, put the keyboard down, and do nothing whatever, with no
    /// message. The question is kept and the keyboard with it, because the fix
    /// for this is to tap Send again a moment later.
    ///
    /// The place is read once, here, and the coordinator asks at exactly it: a
    /// series question's scope is built from the same source and boundary the
    /// answer will be bounded by.
    private func ask(_ text: String, at answerer: AskAnswerer, includeSeries: Bool = false) {
        // The device, chosen while it cannot answer yet: the caption already
        // says why, and the question stays in the field.
        if answerer == .device, !availability.isReady { return }
        let activeHighlight = highlight
        guard let source = model.askSource(),
              let boundary = model.readingBoundary(reaching: activeHighlight)
        else {
            isStillOpening = true
            return
        }
        coordinator.ask(
            text, source: source, boundary: boundary, answerer: answerer,
            seriesScope: includeSeries
                ? seriesResolution.scope(current: source, boundary: boundary, earlier: seriesVolumes)
                : nil,
            highlight: activeHighlight,
        )
        highlight = nil
        isStillOpening = false
        fieldFocused = false
        draft = ""
    }

    /// The job's question again, from where the reader is now and with the
    /// earlier books it was asked with.
    private func askAgain(_ job: AskJob) {
        guard let source = model.askSource(),
              let boundary = model.readingBoundary(reaching: job.highlight)
        else { return }
        coordinator.ask(
            job.question, source: source, boundary: boundary, answerer: job.answerer,
            seriesScope: job.seriesScope?.withCurrent(source: source, boundary: boundary),
            highlight: job.highlight,
        )
    }

    /// Back to a new question: the conversation goes, the selector comes back
    /// at the reader's default, and the field is ready to type into.
    private func askAnother() {
        coordinator.discard(bookUUID: model.book.uuid)
        resetAnswerer()
        refreshSeries()
        fieldFocused = true
    }

    // MARK: - Working

    private func working(_ job: AskJob) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing16) {
            if let line = job.phaseLine {
                Text(line)
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkTertiary)
            }

            if job.partial.isEmpty {
                PlaceholderBars()
            } else {
                AnswerText(text: job.partial)
            }

            Button(AskAICopy.sheetCancel) { coordinator.cancel(bookUUID: model.book.uuid) }
                .font(Typography.callout)
                .foregroundStyle(Palette.inkSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())

            Text(AskAICopy.sheetWorkingNote)
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)

            if let originState {
                AskOriginPill(state: originState, providerModel: pillModel)
            }
        }
    }

    // MARK: - Answer

    private func answered(_ job: AskJob, _ answer: AskAnswer) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing16) {
            AnswerText(text: answer.text)
                .accessibilityIdentifier("ask.answer")

            // Inside this stack on purpose — see `AskSourcesRow`. It is part of
            // the answer, so the height an opened excerpt adds is height the
            // sheet should grow to fit, and the measurement above already does
            // that.
            AskSourcesRow(
                sources: answer.sources,
                title: { source in
                    AskSeriesResolution.sourceHeading(for: source, in: job.seriesScope) {
                        model.title(inSpineItem: $0.passage.spineIndex, atOffset: $0.passage.start)
                    }
                },
                canOpen: { canOpenSource($0, scope: job.seriesScope) },
                onOpen: openInTheBook,
            )

            // The reader sent this to Apple's servers and the device answered:
            // said, because it is not what they chose.
            if job.fellBackToDevice {
                Text(Self.fellBackSentence(for: job.fallback ?? .unreachable))
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ask.fellBack")
            }

            // Kept on the scope/boundary rather than written here, so the
            // popover and the sheet cannot come to word the same claim differently.
            Text(job.scopeFooter)
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let note = endNote(job) {
                Text(note.text)
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(note.identifier)
            }

            HStack(spacing: Metrics.spacing16) {
                Button(AskAICopy.sheetAskAnother, action: askAnother)
                    .font(Typography.callout.weight(.semibold))
                    .foregroundStyle(Palette.tangerineText.color)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                // Non-expiring: an answer is the reader's, and a Copy that
                // silently empties itself after two minutes is a Copy that
                // sometimes does nothing.
                Button(AskAICopy.sheetCopy) { Clipboard.copy(answer.text, lifetime: nil) }
                    .font(Typography.callout)
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                Spacer()
            }

            if let originState {
                AskOriginPill(state: originState, providerModel: pillModel)
            }
        }
    }

    /// Why the field under this answer starts a new conversation rather than
    /// continuing this one, when the reason is not obvious.
    private func endNote(_ job: AskJob) -> (text: String, identifier: String)? {
        if job.isConversationFull {
            return (AskAICopy.sheetConversationFull, "ask.conversationFull")
        }
        if job.reachedFollowUpLimit {
            return (AskAICopy.sheetFollowUpLimit, "ask.followUpLimit")
        }
        return nil
    }

    /// Leaves for the cited paragraph.
    ///
    /// A departure rather than a detour, and deliberately so: closing the sheet
    /// discards the answer — that is what `sheetDismissed` does with an answered
    /// job, and what keeps "nothing is written down" true — so the reader who
    /// taps a source has chosen the book over the answer. The excerpt is read
    /// out of the source before the sheet goes, because the job it belongs to
    /// goes with it.
    private func canOpenSource(_ source: AskSource, scope: AskScope?) -> Bool {
        scope?.isSeries == true
            ? source.passage.bookUUID == model.book.uuid
            : (source.passage.bookUUID.isEmpty || source.passage.bookUUID == model.book.uuid)
    }

    private func openInTheBook(_ source: AskSource) {
        let passage = source.passage
        // The reader is leaving for the page, so narration the voice paused
        // stays paused: closing the sheet would otherwise start it again.
        coordinator.voice.sheetClosed(bookUUID: model.book.uuid, sheetID: sheetID, resumingPlayback: false)
        dismiss()
        Task { await model.go(to: passage) }
    }

    // MARK: - Voice

    private var voiceTarget: AskVoiceSession.Target {
        composerMode == .followUp ? .followUp : .compose
    }

    private var isListening: Bool {
        coordinator.voice.isListening(for: voiceTarget, bookUUID: model.book.uuid, sheetID: sheetID)
    }

    private static var voiceControlSize: CGFloat {
        #if os(macOS)
        32
        #else
        44
        #endif
    }

    private func sendFromButton(includeSeries: Bool) {
        if isListening {
            stopAndSend(includeSeries: includeSeries)
        } else {
            submit(includeSeries: includeSeries)
        }
    }

    private func sendCircleIcon(enabled: Bool) -> some View {
        Image(systemName: "arrow.up")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Palette.surface)
            .frame(width: 30, height: 30)
            .background(enabled ? Palette.tangerineText.color : Palette.borderStrong, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func voiceMicButton(for target: AskVoiceSession.Target, disabled: Bool) -> some View {
        Button { startVoiceCapture(for: target) } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(disabled ? Palette.inkTertiary : Palette.inkSecondary)
                .frame(width: Self.voiceControlSize, height: Self.voiceControlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(AskAICopy.voiceActionLabel)
        .accessibilityIdentifier("ask.voice.mic")
    }

    private func startVoiceCapture(for target: AskVoiceSession.Target) {
        guard composerMode != .waiting else { return }
        fieldFocused = false
        voiceReadNames = []
        let player = model.readalong?.player
        let existing = draft
        let activeHighlight = highlight
        let source = model.askSource()
        let boundary = model.readingBoundary(reaching: activeHighlight)
        let coordinator = self.coordinator
        coordinator.voice.start(
            bookUUID: model.book.uuid,
            sheetID: sheetID,
            target: target,
            existingText: existing,
            hintsProvider: {
                // Wait for any in-flight earlier-book EPUB header load (~10 ms)
                // so tap-mic and Hold-to-Open both get full series hints.
                await seriesLoadTask?.value
                guard let resolvedSource = source ?? model.askSource(),
                      let resolvedBoundary = boundary ?? model.readingBoundary(reaching: activeHighlight)
                else { return [] }
                // The conversation's own scope once there is one; otherwise
                // the one a series question asked now would have.
                let conversation = job?.seriesScope.flatMap { $0.isSeries ? $0 : nil }
                let vocabulary = await coordinator.voiceVocabulary(
                    for: resolvedSource, boundary: resolvedBoundary,
                    seriesScope: conversation ?? seriesResolution.scope(
                        current: resolvedSource, boundary: resolvedBoundary, earlier: seriesVolumes,
                    ),
                )
                voiceReadNames = vocabulary.allReadNames
                return vocabulary.hints
            },
            pausing: player,
        ) { updated in
            draft = updated
        }
    }

    /// Stops listening and sends what was heard. Only a turn that finishes
    /// with something heard is sent: one that is cancelled, fails or times out
    /// with nothing leaves the field as it is.
    private func stopAndSend(includeSeries: Bool) {
        guard !draftIsEmpty else { return }
        coordinator.voice.stop { submit(includeSeries: includeSeries) }
    }

    /// One-tap "Did you mean <Name>?" corrections, offered while the field
    /// still holds the transcript as it was heard: where one of Apple's own
    /// alternatives for a segment is a name the reader has met and the
    /// transcript's wording is not.
    private var voiceAlternatives: [AskVoiceAlternative] {
        let transcript = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let segments = coordinator.voice.alternativeSegments(
            for: transcript, bookUUID: model.book.uuid, target: voiceTarget,
        )
        guard !segments.isEmpty, !voiceReadNames.isEmpty else { return [] }
        return AskVoiceAlternative.suggestions(
            for: transcript, segments: segments, readNames: voiceReadNames, limit: 1,
        )
    }

    @ViewBuilder
    private func voiceLiveField(mode: ComposerMode, showSeriesButtons: Bool) -> some View {
        let voice = coordinator.voice
        let stable = voice.stableText
        let volatile = voice.volatileText
        let hasText = !voice.combinedText.isEmpty
        let maxHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 140 : 104

        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            ScrollView {
                Group {
                    if voice.phase == .downloading {
                        Text(AskAICopy.voiceDownloading).foregroundStyle(Palette.inkTertiary)
                    } else if voice.phase == .preparing {
                        Text(AskAICopy.voicePreparing).foregroundStyle(Palette.inkTertiary)
                    } else if !hasText {
                        Text(AskAICopy.voiceListening).foregroundStyle(Palette.inkTertiary)
                    } else {
                        Text(liveAttributedTranscript(stable: stable, volatile: volatile))
                    }
                }
                .font(Typography.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .defaultScrollAnchor(.bottom)
            .frame(minHeight: 28, maxHeight: maxHeight)
            .accessibilityIdentifier("ask.voice.liveText")

            HStack(spacing: Metrics.spacing8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Metrics.spacing8) {
                        VoiceLevelBars(voice: voice, reduceMotion: reduceMotion)
                        Text(AskAICopy.voiceOnDeviceNote)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(1)
                    }
                    VoiceLevelBars(voice: voice, reduceMotion: reduceMotion)
                }

                Spacer(minLength: 4)

                Button {
                    coordinator.voice.cancel(forBookUUID: model.book.uuid, sheetID: sheetID, restoreText: true)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: Self.voiceControlSize, height: Self.voiceControlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AskAICopy.voiceCancelLabel)
                .accessibilityIdentifier("ask.voice.cancel")

                Button {
                    coordinator.voice.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 30, height: 30)
                        .background(Palette.Band.neutral.badge.color, in: Circle())
                        .frame(width: Self.voiceControlSize, height: Self.voiceControlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AskAICopy.voiceStopLabel)
                .accessibilityIdentifier("ask.voice.stop")

                if !showSeriesButtons {
                    Button { stopAndSend(includeSeries: false) } label: {
                        sendCircleIcon(enabled: hasText && mode != .waiting)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasText || mode == .waiting)
                    .accessibilityLabel(mode == .followUp ? AskAICopy.sheetSendFollowUp : AskAICopy.sheetSend)
                    .accessibilityIdentifier("ask.send")
                }
            }
        }
        .padding(.horizontal, Metrics.spacing12)
        .padding(.vertical, Metrics.spacing8)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Palette.tangerineText.color.opacity(0.65), lineWidth: 1.5)
        }
    }

    private func liveAttributedTranscript(stable: String, volatile: String) -> AttributedString {
        var result = AttributedString(stable)
        result.foregroundColor = Palette.ink
        if !volatile.isEmpty {
            let separator = AskVoiceText.separator(between: stable, and: volatile)
            var tail = AttributedString(separator + volatile)
            tail.foregroundColor = Palette.inkTertiary
            result.append(tail)
        }
        return result
    }

    private func voiceAlternativesBar(_ alternatives: [AskVoiceAlternative]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Metrics.spacing8) {
                ForEach(alternatives, id: \.self) { alt in
                    Button {
                        // An edited transcript is no longer the one the
                        // alternatives were heard for, so the chips go with it.
                        draft = alt.applied(to: draft)
                    } label: {
                        Text(AskAICopy.voiceDidYouMean(alt.replacement))
                            .font(Typography.footnote.weight(.medium))
                            .foregroundStyle(Palette.tangerineText.color)
                            .lineLimit(2)
                            .padding(.horizontal, Metrics.spacing12)
                            .padding(.vertical, 7)
                            .frame(minHeight: 36)
                            .background(Palette.Band.provider.badge.color, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ask.voice.alt.\(alt.replacement)")
                }
            }
        }
    }

    @ViewBuilder
    private var voiceBanner: some View {
        let message: String = switch coordinator.voice.phase {
        case let .notice(text): text
        case let .unavailable(failure): failure.message
        default: ""
        }
        let isDenied: Bool = if case .unavailable(.microphonePermissionDenied) = coordinator.voice.phase { true } else { false }
        if !message.isEmpty {
            let bannerLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Metrics.spacing4))
                : AnyLayout(HStackLayout(spacing: Metrics.spacing8))
            bannerLayout {
                Text(message)
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 4)
                }
                if isDenied {
                    Button(AskAICopy.voiceOpenSettings) { openMicrophoneSettings() }
                        .font(Typography.footnote.weight(.semibold))
                        .foregroundStyle(Palette.tangerineText.color)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Metrics.spacing12)
            .padding(.vertical, Metrics.spacing8)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Palette.border, lineWidth: 1)
            }
        }
    }

    private func openMicrophoneSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        #elseif os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            openURL(url)
        }
        #endif
    }

    // MARK: - Failure and unavailability

    private func failed(_ job: AskJob, _ failure: AskFailure) -> some View {
        let isFollowUp = !job.earlier.isEmpty
        let isMemoryFull = isFollowUp && failure == .tooMuchContext
        return VStack(alignment: .leading, spacing: Metrics.spacing16) {
            Text(
                isMemoryFull
                    ? "This conversation has reached the model's memory limit, so this follow-up couldn't be answered at full quality."
                    : failure.message(
                        deviceNoun: AskDevice.noun, answerer: job.answeredBy,
                        chatGPTPlan: job.usesChatGPTPlan,
                    ),
            )
                .font(Typography.body)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(isMemoryFull ? "ask.conversationFull" : "ask.failureMessage")
            if isMemoryFull {
                Text(job.scopeFooter)
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowRow(spacing: Metrics.spacing16) {
                // The place the reader chose, again — not wherever the switch
                // in Settings happens to point now. Not offered once that
                // place has been switched off: the reader turned it off, and
                // a retry must not send the book there anyway.
                if choices.contains(job.answerer) {
                    if isMemoryFull {
                        Button("Ask in a new chat") {
                            draft = ""
                            askAgain(job)
                        }
                        .font(Typography.callout.weight(.semibold))
                        .foregroundStyle(Palette.tangerineText.color)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("ask.newChatFromFull")
                    } else {
                        Button("Try again") {
                            if isFollowUp {
                                coordinator.followUp(job.question, bookUUID: model.book.uuid)
                            } else {
                                askAgain(job)
                            }
                        }
                        .font(Typography.callout.weight(.semibold))
                        .foregroundStyle(Palette.tangerineText.color)
                        .frame(minHeight: 44)
                    }
                }
                // Apple's servers or the reader's provider refused, ran out or
                // could not be reached: the device may well answer, and asking
                // it is the reader's call — where it can answer at all. On a
                // follow-up it is a new question there: the device cannot
                // carry the conversation on.
                if job.answeredBy != .device, failure.offersDeviceInstead, availability.isReady {
                    Button(isFollowUp ? AskAICopy.sheetAskOnDeviceInstead : "Answer on this \(AskDevice.noun)") {
                        coordinator.ask(
                            job.question, in: model, answerer: .device,
                            highlight: job.highlight,
                        )
                    }
                    .font(Typography.callout)
                    .foregroundStyle(Palette.tangerineText.color)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("ask.answerOnDevice")
                }
                if isFollowUp {
                    Button(AskAICopy.sheetAskAnother, action: askAnother)
                        .font(Typography.callout)
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(minHeight: 44)
                }
            }
        }
    }

    static func fellBackSentence(for reason: AskJob.Fallback) -> String {
        switch reason {
        case .unreachable:
            "Couldn't reach Apple's servers, so this was answered on your \(AskDevice.noun)."
        case .declined:
            "Apple's servers declined this one, so it was answered on your \(AskDevice.noun)."
        }
    }

    /// One sentence, and never a toggle: a switch that can do nothing is worse
    /// than an explanation.
    private var unavailable: some View {
        Text(Self.unavailableSentence(for: availability))
            .font(Typography.body)
            .foregroundStyle(Palette.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What the sheet says when the device could answer but is not ready to.
    ///
    /// Both of those states end with the way to hide the button, because Ask is
    /// on by default: a reader who opened this sheet by tapping a sparkle they
    /// never asked for needs the way out as much as the way forward.
    static func unavailableSentence(for availability: AskAvailability) -> String {
        switch availability {
        case .appleIntelligenceOff:
            "Apple Intelligence is turned off. \(AskDevice.turnOnSentence) \(AskDevice.hideButtonSentence)"
        case .modelDownloading:
            "Apple Intelligence is still downloading its model to this \(AskDevice.noun). Asking will work once it finishes. \(AskDevice.hideButtonSentence)"
        case .available:
            ""
        case .unsupportedDevice, .unsupportedOnThisPlatform:
            "This \(AskDevice.noun) doesn't support Apple Intelligence, so asking isn't available here."
        }
    }
}

// MARK: -

/// Compact quoted highlight: one or two lines (`beginning … end` when long),
/// and a small bounded scroll box when a long quote is tapped so it never
/// takes over the sheet or stretches short quotes into empty space.
private struct HighlightQuote: View {
    let text: String
    @State private var expanded = false

    private var singleLine: String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private var canExpand: Bool {
        singleLine.count > 90
    }

    var body: some View {
        HStack(alignment: .center, spacing: Metrics.spacing8) {
            Capsule()
                .fill(Palette.tangerine)
                .frame(width: 2.5)
                .padding(.vertical, 2)
            if expanded && canExpand {
                ScrollView {
                    Text(text)
                        .font(Typography.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
                .onTapGesture { expanded = false }
            } else {
                Text(singleLine)
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if canExpand { expanded = true }
                    }
            }
        }
        .frame(maxHeight: (expanded && canExpand) ? 96 : nil)
        .fixedSize(horizontal: false, vertical: !(expanded && canExpand))
    }
}

/// The reader's question, as a messages screen draws one: on the right, in a
/// bubble.
private struct QuestionBubble: View {
    let text: String
    var highlight: String? = nil
    let maxWidth: CGFloat

    var body: some View {
        HStack {
            Spacer(minLength: Metrics.spacing48)
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                if let highlight {
                    HighlightQuote(text: highlight)
                }
                Text(text)
                    .font(Typography.body)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.vertical, Metrics.spacing8)
            .padding(.horizontal, Metrics.spacing12)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.border, lineWidth: 1)
            }
            .frame(maxWidth: maxWidth, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(highlight == nil ? "You asked: \(text)" : "About highlighted text, you asked: \(text)")
    }
}

/// An answer, as plain prose with no bubble: it is the book talking back, not
/// a correspondent.
private struct AnswerText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Typography.body)
            .lineSpacing(4)
            .foregroundStyle(Palette.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Three bars where the answer will be, sweeping.
///
/// A shimmer rather than a spinner because the wait is five to thirty seconds
/// and the shape of what is coming is known: a spinner says "something is
/// happening", these say "prose is coming, here". They are replaced the moment
/// the first words stream in.
private struct PlaceholderBars: View {
    private static let widths: [CGFloat] = [1.0, 0.92, 0.6]

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            ForEach(Array(Self.widths.enumerated()), id: \.offset) { index, fraction in
                Capsule()
                    .phaseAnimator([false, true]) { bar, lit in
                        bar.foregroundStyle(lit ? Palette.borderStrong : Palette.border)
                    } animation: { _ in
                        // Staggered, so the three read as one sweep down the
                        // paragraph rather than three things blinking together.
                        .easeInOut(duration: 0.9).delay(Double(index) * 0.12)
                    }
                    .frame(height: 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Scaled rather than measured: a `GeometryReader` per bar
                    // would be three layout passes for a shape whose only job
                    // is to be roughly the width of a line of prose.
                    .scaleEffect(x: fraction, anchor: .leading)
            }
        }
        .accessibilityLabel("Working out the answer")
    }
}

/// Subtle five-bar live microphone level indicator. Reads `voice.level` inside
/// its own view so 20 Hz level updates never re-evaluate the Ask conversation.
private struct VoiceLevelBars: View {
    let voice: AskVoiceSession
    let reduceMotion: Bool
    private static let weights: [CGFloat] = [0.45, 0.85, 1.0, 0.75, 0.5]

    var body: some View {
        let active = voice.phase == .listening
        let level = voice.level
        HStack(spacing: 3) {
            ForEach(Array(Self.weights.enumerated()), id: \.offset) { _, weight in
                let clamped = active ? max(0.18, CGFloat(level) * weight) : 0.18
                Capsule()
                    .fill(active ? Palette.tangerineText.color : Palette.borderStrong)
                    .frame(width: 3, height: 4 + clamped * 12)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}
#endif
