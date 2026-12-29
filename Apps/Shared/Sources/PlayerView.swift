import IssaCore
import IssaEPUB
import IssaPlayback
import IssaUI
import SwiftUI

/// Where a read-along that nobody has started would begin, in the numbers the
/// player sheet draws.
///
/// What `ReaderModel.pendingNarrationStart` answers: the book position and, for
/// a bar scoped to the chapter, the chapter's extent on the book clock — the
/// pair `ReadalongCoordinator` publishes as `bookProgress` and `chapterSpan`
/// once Play has put the voice there.
///
/// Always on the narrated audio's clock, the one the sheet's bar is drawn on —
/// never the reader's byte-weighted place in the spine, which is a different
/// scale and put the thumb somewhere else entirely.
public struct PendingNarrationStart {
    public let bookProgress: Double
    public let chapterSpan: (start: TimeInterval, duration: TimeInterval)?
    /// The sentence these numbers stand for.
    public let entry: SMILEntry
    /// Whether Play would begin there. False when the narration ahead is too
    /// far from the reader's page for Play to start from: the numbers are
    /// still where that narration is, so the bar is true, but Play and skip
    /// would do nothing and the sheet disables them. A drag on the slider is
    /// still the reader naming a place, and still works.
    public let playable: Bool

    /// The fraction of the book a skip of `delta` seconds lands on, measured
    /// from where the sentence begins on the book clock.
    ///
    /// From the sentence's own time and not from `bookProgress`, so that the
    /// answer is a time on the clock the coordinator seeks by, and clamped to
    /// the book.
    func progress(skippingBy delta: TimeInterval, inBookOf total: TimeInterval) -> Double {
        min(max((entry.cumulativeEnd - entry.duration + delta) / total, 0), 1)
    }
}

/// What the player sheet is given for a read-along that has not started.
///
/// The coordinator exists from the moment a book opens and holds nothing: no
/// sentence, no file, a book position of zero. Drawn as it stands the sheet
/// shows the start of the book, and its Play button asks a player with no file
/// to play. So the reader hands over the two things the sheet cannot find for
/// itself: where Play would begin, and how to make Play begin there.
///
/// Closures, and the first one asked afresh each time, rather than a value taken
/// when the sheet was built. The sheet has to leave this state the moment Play
/// puts the voice somewhere, and reading the reader's own model from inside the
/// sheet's body is what makes it do so.
public struct NarrationFromPage {
    /// Where Play would begin; nil once the narration has a place of its own,
    /// and the sheet draws the coordinator's numbers instead.
    let pending: @MainActor () -> PendingNarrationStart?
    /// What the footer's Play does for this book: begin from the page.
    let start: @MainActor () async -> Void
    /// What the slider and the skip buttons do before the voice has a place:
    /// put it at this fraction of the book, and turn the page to it. The
    /// coordinator alone moves the voice and leaves the page where it was when
    /// the place is in another chapter.
    let cue: @MainActor (Double) async -> Void

    public init(
        pending: @escaping @MainActor () -> PendingNarrationStart?,
        start: @escaping @MainActor () async -> Void,
        cue: @escaping @MainActor (Double) async -> Void,
    ) {
        self.pending = pending
        self.start = start
        self.cue = cue
    }
}

/// The player, as the design lays it out: square audiobook art, title and
/// narrator, a scrubber, and transport whose skip buttons carry their own
/// interval so the amount is never a mystery.
public struct PlayerView: View {
    @Environment(AppModel.self) private var app
    @Environment(PlaybackSettings.self) private var settings
    let book: Book
    let session: Session?
    let coordinator: (any PlaybackDriving)?
    /// The chapter's real name, where the caller has one.
    ///
    /// A read-along coordinator only knows which text document it is in, so
    /// left to itself this line is an archive path or nothing at all. The
    /// reader has the book's table of contents.
    let chapterTitle: String?
    /// How to show, and start, a read-along that has not begun. Nil for every
    /// host that has no page to start from — the mini player's sheet, the
    /// library, the Mac's window — whose coordinator is playing or is not one.
    let fromPage: NarrationFromPage?

    @Environment(NowPlayingController.self) private var nowPlaying
    #if !os(tvOS)
    @State private var showsHistory = false
    /// Where the sleep timer that has run out was set (`SleepTimerReturn`).
    @State private var timerPlace: HistoryEvent?
    #endif
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    /// Whether the slider has already set `scrubValue` for the gesture in
    /// progress. A click on the Mac's slider may set the value before it
    /// reports the gesture begun, and seeding then would put the bar's old
    /// place over the one that was clicked.
    @State private var scrubValueIsSet = false

    /// How the player's pieces stand: in one column, as the sheet has always
    /// drawn them, or in a row across a short, wide space — the flat half of
    /// iPhone Duo's inner display propped open like a laptop.
    public enum Arrangement: Sendable {
        case stacked
        case landscape
    }

    let arrangement: Arrangement

    public init(
        book: Book, session: Session?, coordinator: (any PlaybackDriving)?,
        chapterTitle: String? = nil, fromPage: NarrationFromPage? = nil,
        arrangement: Arrangement = .stacked,
    ) {
        self.book = book
        self.session = session
        self.coordinator = coordinator
        self.chapterTitle = chapterTitle
        self.fromPage = fromPage
        self.arrangement = arrangement
    }

    /// Where Play would begin, while the narration has no place of its own.
    ///
    /// Asked of the reader on every use, not kept: it is nil from the moment
    /// Play puts the voice somewhere, and everything below then reads the
    /// coordinator, with no state of this view to fall out of step.
    private var pending: PendingNarrationStart? {
        fromPage?.pending()
    }

    /// What the bar stands for, and what a drag on it means. One value, so the
    /// bar and its two times can never disagree.
    ///
    /// Before narration has started, the place Play would begin. The coordinator
    /// answers a book position of zero then, and a bar that said so would show
    /// the start of the book to someone reading the middle of it.
    private var readout: PlaybackProgress {
        let totalDuration = coordinator?.totalDuration ?? book.narrationDuration ?? 0
        if let pending {
            return PlaybackProgress(
                scope: settings.progressScope,
                bookProgress: pending.bookProgress,
                totalDuration: totalDuration,
                chapterSpan: pending.chapterSpan,
            )
        }
        return PlaybackProgress(
            scope: settings.progressScope,
            bookProgress: coordinator?.bookProgress ?? book.progress ?? 0,
            totalDuration: totalDuration,
            chapterSpan: coordinator?.chapterSpan,
        )
    }

    private var progress: Double {
        scrubbing ? scrubValue : readout.fraction
    }

    /// Why Play and skip are dimmed, when they are because the narration is
    /// out of reach of the page: said once, on each, for VoiceOver.
    private var notPlayableHint: String? {
        guard let pending, !pending.playable else { return nil }
        return "The narration is too far from this page to start here. Drag the slider to choose a place."
    }

    /// Moves to a place in the book the reader chose: through the reader before
    /// the voice has one, so that the page follows, and through the coordinator
    /// after.
    private func move(toBookProgress target: Double) async {
        if pending != nil, let fromPage {
            await fromPage.cue(target)
        } else {
            await coordinator?.seek(toBookProgress: target)
        }
    }

    /// Shown under the title while a chapter is actually playing: an audiobook
    /// has real chapter names and it is the one place they belong.
    private var nowPlayingChapter: String? {
        if let chapterTitle, ChapterNaming.isDisplayable(chapterTitle) { return chapterTitle }
        return coordinator?.displayChapterTitle
    }

    /// The length of whatever the bar is showing — the chapter, or the book.
    private var total: TimeInterval { readout.spanDuration }

    public var body: some View {
        Group {
            switch arrangement {
            case .stacked: stacked
            case .landscape: landscape
            }
        }
        #if !os(tvOS)
        .task(id: [book.uuid, "\(app.history.revision)"]) {
            timerPlace = await app.history.sleepTimerPlace(in: book.uuid)
        }
        .sheet(isPresented: $showsHistory) { HistorySheet(bookUUID: book.uuid) }
        #endif
    }

    /// The same pieces in a row: the book, then the scrubber over the
    /// transport, then the rate over the sleep timer. Everything a hand
    /// reaches for, on the half of the phone lying flat.
    private var landscape: some View {
        HStack(spacing: Metrics.spacing32) {
            HStack(spacing: Metrics.spacing16) {
                CoverImage(book: book, session: session, aspect: 1, shape: .square)
                    .frame(width: 96, height: 96)
                    .shadow(color: Palette.ink.opacity(0.18), radius: 12, y: 6)
                VStack(alignment: .leading, spacing: Metrics.spacing4) {
                    Text(book.title)
                        .font(Typography.headline)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                    Text(byline)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.inkTertiary)
                        .lineLimit(1)
                    if let nowPlayingChapter {
                        Text(nowPlayingChapter)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.inkQuaternary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: 260, alignment: .leading)

            VStack(spacing: Metrics.spacing16) {
                scrubber
                transport
                sleepTimerReturn
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: Metrics.spacing16) {
                rateControl
                HStack(spacing: Metrics.spacing12) {
                    historyButton
                    sleepTimerControl
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, Metrics.spacing32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.paper)
    }

    private var stacked: some View {
        VStack(spacing: Metrics.spacing24) {
            // Square art on the player, portrait on the shelf — the design uses
            // the two covers Storyteller stores by context.
            CoverImage(book: book, session: session, aspect: 1, shape: .square)
                .frame(maxWidth: 320)
                .shadow(color: Palette.ink.opacity(0.18), radius: 24, y: 12)

            VStack(spacing: Metrics.spacing4) {
                Text(book.title)
                    .font(Typography.title)
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.center)
                Text(byline)
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkTertiary)
                if let nowPlayingChapter {
                    Text(nowPlayingChapter)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.inkQuaternary)
                        .padding(.top, 2)
                }
            }

            sleepTimerReturn
            scrubber
            transport

            // Under the transport, above the rate: it belongs to this book the
            // way the rate belongs to the reader. tvOS has no slider and no
            // player sheet to put one in.
            #if !os(tvOS)
            VolumeTrimRow(book: book, coordinator: coordinator)
            #endif

            HStack(spacing: Metrics.spacing24) {
                rateControl
                Spacer()
                HStack(spacing: Metrics.spacing12) {
                    historyButton
                    sleepTimerControl
                }
            }
            .padding(.horizontal, Metrics.spacing8)
        }
        .padding(Metrics.spacing24)
        // Filled, then painted. A self-sizing stack takes only its intrinsic
        // height, so inside a sheet it sat centred and `Palette.paper` covered
        // just that band — leaving the sheet's own grey backdrop showing above
        // and below it. The Playing tab looked right only because it added
        // these two lines itself at the call site.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.paper)
    }

    private var byline: String {
        var parts = [book.byline]
        let narrators = book.narrators.map(\.name).joined(separator: ", ")
        if !narrators.isEmpty { parts.append(narrators) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var scrubber: some View {
        VStack(spacing: Metrics.spacing4) {
            // tvOS has no Slider, and dragging a scrubber with a Siri Remote is
            // miserable anyway — there, seeking is the remote's job and this is
            // a read-only indicator.
            #if os(tvOS)
            ProgressBar(value: progress)
            #else
            Slider(
                value: Binding(get: { progress }, set: { scrubValue = $0; scrubValueIsSet = true }),
                in: 0 ... 1,
                onEditingChanged: { editing in
                    // Seeded from where the bar is drawn, before `scrubbing`
                    // turns the bar over to `scrubValue`. A touch that is lifted
                    // without moving never calls the setter above, and the
                    // release would otherwise seek to whatever the last scrub
                    // left here, or to zero. Not over a value the slider set
                    // first: whichever order it reports them in, the gesture's
                    // own value is the one used.
                    if editing, !scrubValueIsSet { scrubValue = progress }
                    scrubbing = editing
                    if !editing {
                        // Through the bar's own inverse, so a drag lands where
                        // the bar drew it — which for a chapter-scoped bar is
                        // not the same as the raw fraction.
                        let target = readout.bookProgress(forFraction: scrubValue)
                        scrubValueIsSet = false
                        Task { await move(toBookProgress: target) }
                    }
                },
            )
            .tint(Palette.tangerine)
            .disabled(coordinator == nil)
            #endif

            HStack {
                Text(Self.timeText(total * progress))
                Spacer()
                Text("-" + Self.timeText(total * (1 - progress)))
            }
            .font(Typography.caption.monospacedDigit())
            .foregroundStyle(Palette.inkTertiary)

            bookReadout
        }
    }

    /// How much of the *book* is left, under a bar that is usually a chapter.
    ///
    /// The scope setting exists because a five-hour bar makes a chapter a
    /// sliver you cannot aim at — but it left the player with nothing anywhere
    /// saying how far through the book the listener is. One quiet line answers
    /// that without giving the bar back.
    @ViewBuilder
    private var bookReadout: some View {
        // A manifest that has not loaded would otherwise read
        // "0m left in book · 0%", which is worse than saying nothing.
        if bookLine.bookDuration > 0 {
            Text(bookReadoutText)
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkTertiary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.top, 2)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(bookReadoutSpoken)
        }
    }

    /// At book scope the right-hand time above already *is* the book's
    /// remaining time. Printing it again in a second format invites the reader
    /// to hunt for a difference between two renderings of one number; the
    /// percent is the only part that is new information there.
    private var bookReadoutText: String {
        let percent = "\(bookLine.bookPercentComplete)%"
        guard settings.progressScope != .book else { return percent }
        return "\(Self.durationText(bookLine.bookRemaining)) left in book · \(percent)"
    }

    private var bookReadoutSpoken: String {
        let percent = "\(bookLine.bookPercentComplete) percent complete"
        guard settings.progressScope != .book else { return percent }
        return "\(Self.spokenDuration(bookLine.bookRemaining)) left in the book, \(percent)"
    }

    /// The book numbers, following a drag in progress.
    ///
    /// While `scrubbing`, the two times above are drawn from `scrubValue` and
    /// move with the thumb. A line read straight off `readout` would sit still
    /// through the drag and jump when it ended — three readouts of one position
    /// disagreeing, which is the thing `PlaybackProgress` exists to prevent.
    /// Built through the bar's own inverse, so the dragged fraction becomes a
    /// book position the same way a released drag does.
    private var bookLine: PlaybackProgress {
        guard scrubbing else { return readout }
        return PlaybackProgress(
            scope: .book,
            bookProgress: readout.bookProgress(forFraction: scrubValue),
            totalDuration: readout.bookDuration,
            chapterSpan: nil,
        )
    }

    private var transport: some View {
        VStack(spacing: Metrics.spacing12) {
            transportButtons
            // Why the last press made no sound, under the button that made
            // it. A failed press here used to change nothing on screen at
            // all; the reader's own notice is under this sheet.
            if let failure = coordinator?.player.startFailure {
                Text(ReaderModel.narrationFailureText(failure))
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.startFailure")
            }
        }
    }

    private var transportButtons: some View {
        HStack(spacing: Metrics.spacing32) {
            skipButton(
                seconds: settings.commandMap.skipBackwardInterval,
                symbol: "gobackward", action: .skipBackward,
            )
            Button {
                Task {
                    // Through the reader whenever the sheet came from one. Its
                    // transport starts from the page when the voice has no
                    // place, carries on when it has, and does nothing past the
                    // last narrated chapter, where there is no start ahead and
                    // no sentence either: the coordinator's own play there
                    // pressed play on a player with no file in it and called
                    // that playing.
                    if let fromPage {
                        await fromPage.start()
                    } else {
                        await coordinator?.perform(.playPause, using: settings.commandMap)
                    }
                    // The lock screen otherwise keeps the old rate until the
                    // five-second poll, extrapolating a clock the audio has
                    // stopped following. The mini player already does this.
                    nowPlaying.publish()
                }
            } label: {
                Image(systemName: (coordinator?.player.isPlaying ?? false) ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .frame(width: 68, height: 68)
                    .background(Palette.tangerine, in: Circle())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(coordinator == nil || pending?.playable == false)
            .accessibilityHint(notPlayableHint ?? "")

            skipButton(
                seconds: settings.commandMap.skipForwardInterval,
                symbol: "goforward", action: .skipForward,
            )
        }
    }

    /// The interval is drawn inside the button, so "how far does this jump" is
    /// answered without opening settings.
    private func skipButton(seconds: TimeInterval, symbol: String, action: PlaybackAction) -> some View {
        Button {
            Task {
                // Before the voice has a place, a skip is measured from where
                // Play would begin, on the book clock, and goes through the
                // reader so the page follows. The coordinator refuses a skip it
                // has no anchor for, so as it stands the button did nothing.
                if let pending, pending.playable, let total = coordinator?.totalDuration, total > 0 {
                    let delta = action == .skipForward ? seconds : -seconds
                    await move(toBookProgress: pending.progress(skippingBy: delta, inBookOf: total))
                } else {
                    await coordinator?.perform(action, using: settings.commandMap)
                }
            }
        } label: {
            ZStack {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .regular))
                Text("\(Int(seconds))")
                    .font(Typography.sans(11, weight: .semibold))
                    .offset(y: 1)
            }
            .foregroundStyle(Palette.ink)
        }
        .buttonStyle(.plain)
        .disabled(coordinator == nil || pending?.playable == false)
        .accessibilityHint(notPlayableHint ?? "")
    }

    private var rateControl: some View {
        Menu {
            ForEach(PlaybackRate.ladder, id: \.self) { rate in
                Button(Self.rateText(rate)) {
                    coordinator?.player.rate = Float(rate)
                    settings.playbackRate = rate
                }
            }
        } label: {
            #if os(macOS)
            // Plain text. The Mac's pull-down draws its own bezel and
            // indicator around the label, so the capsule came out as a second
            // button inside the first. A pull-down rather than a pop-up: ⌘]
            // and ⌘[ step by a quarter and clamp without snapping to the
            // ladder, so 2.25× is a rate this can be showing, and a pop-up can
            // only title itself with one of its own items.
            Text(Self.rateText(Double(coordinator?.player.rate ?? Float(settings.playbackRate))))
            #else
            Text(Self.rateText(Double(coordinator?.player.rate ?? Float(settings.playbackRate))))
                .font(Typography.subhead)
                .padding(.horizontal, Metrics.spacing12)
                .padding(.vertical, Metrics.spacing8)
                .background(Palette.surface, in: Capsule())
                .foregroundStyle(Palette.ink)
            #endif
        }
        #if os(macOS)
        .help("Playback speed")
        #endif
        .disabled(coordinator == nil)
        .accessibilityIdentifier("player.rate")
    }

    /// The timer belongs to the Now Playing controller, not this sheet — it has
    /// to keep running after the sheet is dismissed, which is the entire point.
    ///
    /// And only when this sheet's book is the one Now Playing is driving. The
    /// controller builds its timer in `attach`, capturing *that* coordinator:
    /// before narration has started there is no timer at all, and while a
    /// different book holds Now Playing the timer on offer here would pause
    /// the other book while this one kept narrating. Nil in both cases, which
    /// also disables the control below.
    private var sleepTimer: SleepTimer? {
        guard nowPlaying.coordinator === coordinator else { return nil }
        return nowPlaying.sleepTimer
    }

    /// The book's sync history, behind the clock beside the moon.
    @ViewBuilder private var historyButton: some View {
        #if !os(tvOS)
        if settings.keepsHistory {
            Button { showsHistory = true } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 16))
                    .foregroundStyle(Palette.inkTertiary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .help("Sync History")
            #endif
            .accessibilityLabel("Sync history")
            .accessibilityIdentifier("player.history")
        }
        #endif
    }

    /// The way back to where the sleep timer was set, the morning after.
    @ViewBuilder private var sleepTimerReturn: some View {
        #if !os(tvOS)
        if settings.keepsHistory { SleepTimerReturn(bookUUID: book.uuid, timer: timerPlace) }
        #endif
    }

    private var sleepTimerControl: some View {
        Menu {
            ForEach(SleepTimer.presets, id: \.self) { mode in
                Button(mode.title) { sleepTimer?.choose(mode) }
            }
            if sleepTimer?.mode != SleepTimer.Mode.off {
                Divider()
                Button("Cancel timer", role: .destructive) { sleepTimer?.cancel() }
            }
        } label: {
            HStack(spacing: Metrics.spacing4) {
                Image(systemName: sleepTimer?.mode == SleepTimer.Mode.off ? "moon" : "moon.fill")
                    .font(.system(size: 16))
                    .accessibilityLabel(
                        sleepTimer?.mode == SleepTimer.Mode.endOfChapter
                            ? "Sleep timer, end of chapter" : "Sleep timer")
                if let text = sleepTimer?.remainingText {
                    Text(text).font(Typography.caption.monospacedDigit())
                }
            }
            .foregroundStyle(sleepTimer?.mode == SleepTimer.Mode.off ? Palette.inkTertiary : Palette.tangerine)
        }
        // On the timer, not the coordinator: an enabled moon over a nil timer
        // was a menu whose every choice silently did nothing.
        .disabled(sleepTimer == nil)
        .accessibilityIdentifier("player.sleepTimer")
    }

    static func rateText(_ rate: Double) -> String {
        // %g, not %.2g: two *significant* digits printed 1.25 as "1.2" and
        // 1.75 as "1.8" — a menu offering speeds the player never plays.
        rate == rate.rounded() ? "\(Int(rate))×" : String(format: "%g×", rate)
    }

    /// A length in units a person says out loud: `4h 12m`, `47m`, `1h 0m`.
    ///
    /// Not `timeText`. That prints `4:12:00`, which is a correct clock reading
    /// and the wrong thing here: beside a scrubber, a colon-separated figure
    /// reads as a position in the book rather than an amount of it left.
    ///
    /// Rounded to the nearest minute rather than truncated, so a book with four
    /// hours, twelve minutes and fifty seconds left does not claim 4h 12m for
    /// most of a minute.
    ///
    /// The rounding is this screen's own and the wording is not. `isFinite`
    /// plus `Int(_:)` is the guard `DurationText` names as insufficient —
    /// `1e300` is finite, and converting it traps — and `bookRemaining` is
    /// arithmetic over a duration the server supplied, so that is a reachable
    /// crash. Rounded here in whole seconds, because `(seconds / 60).rounded()`
    /// and then `Int(_:)` is the same trap under another name.
    static func durationText(_ seconds: TimeInterval) -> String {
        guard seconds > 0, let whole = seconds.wholeSeconds else { return "0m" }
        return DurationText.text(Double(minutesRounding(whole)) * 60)
    }

    /// The same length for VoiceOver, which must not be handed `4h 12m`.
    ///
    /// Guarded like `durationText` above, and for the same reason: the two are
    /// handed the same number, so a magnitude that traps one traps the other.
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        guard seconds > 0, let whole = seconds.wholeSeconds else { return "no time" }
        let minutes = minutesRounding(whole)
        let hours = minutes / 60
        let mins = minutes % 60
        let hourPart = hours == 1 ? "1 hour" : "\(hours) hours"
        let minutePart = mins == 1 ? "1 minute" : "\(mins) minutes"
        if hours == 0 { return minutePart }
        return mins == 0 ? hourPart : "\(hourPart) \(minutePart)"
    }

    /// Whole seconds as whole minutes, rounded rather than floored.
    ///
    /// `DurationText` floors, which is right for a book's length and wrong for
    /// what is left of one: fifty seconds remaining should not read as "0m"
    /// beside a scrubber that is visibly not at the end.
    private static func minutesRounding(_ whole: Int) -> Int {
        whole / 60 + (whole % 60 >= 30 ? 1 : 0)
    }

    /// A position on the clock, under the scrubber: `4:12:00` or `47:31`.
    ///
    /// Guarded like `durationText` and `spokenDuration` above, and it is the
    /// same guard for the same reason — this had `isFinite` and stopped there,
    /// which is precisely what `DurationText`'s own comment names as
    /// insufficient. `1e300` is finite and greater than zero, and
    /// `Int(1e300.rounded())` is an uncatchable crash rather than a wrong
    /// number. Both readings above the bar are `total * progress` over a
    /// duration the server supplied or an audio file's metadata declared, so a
    /// single malformed `media:duration` takes the player down as it draws.
    static func timeText(_ seconds: TimeInterval) -> String {
        guard seconds > 0, let total = seconds.wholeSeconds else { return "0:00" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}
