import IssaCore
import IssaUI
import SwiftUI

/// The history as a sheet over the reader or the player, and on the television
/// a screen of its own.
struct HistorySheet: View {
    let bookUUID: String
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HistoryView(bookUUID: bookUUID) { place in
                // The app's to finish: this sheet is on its way out.
                app.history.goBackSoon(bookUUID, to: place)
                dismiss()
            }
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            #endif
        }
        .macSheetSize()
        #if !os(tvOS)
        .presentationBackground(Palette.paper)
        #endif
        .accessibilityIdentifier("screen.history")
    }
}

/// Sync history: whether this book's place has reached the server, and where
/// the reader has been in it, newest first. A press on a place goes back to it.
struct HistoryView: View {
    let bookUUID: String
    let onGoBack: (HistoryPlace) -> Void
    @Environment(AppModel.self) private var app
    @State private var sessions: [HistorySession]?
    @State private var standing: BookHistory.Standing?

    /// How long a place on its way to the server is given before the page says
    /// it is not there.
    private static let sending = Duration.milliseconds(1200)
    /// How often the page looks again.
    private static let checking = Duration.seconds(2)

    var body: some View {
        let history = app.history
        ZStack {
            Palette.paper.ignoresSafeArea()
            if let sessions, let standing {
                HistoryList(sessions: sessions, standing: standing, now: history.now(), onGoBack: onGoBack)
            }
        }
        .navigationTitle("Sync history")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: history.revision) {
            sessions = HistorySessions.of(await history.events(of: bookUUID))
        }
        .task {
            while !Task.isCancelled {
                var now = await history.standing(of: bookUUID)
                // A place saved a moment ago is on its way, and there before
                // it can be read that it is not.
                if case .waiting = now, history.isOnline {
                    try? await Task.sleep(for: Self.sending)
                    now = await history.standing(of: bookUUID)
                }
                if standing != now { standing = now }
                try? await Task.sleep(for: Self.checking)
            }
        }
    }
}

/// The page itself, given what is in it.
struct HistoryList: View {
    let sessions: [HistorySession]
    let standing: BookHistory.Standing
    let now: Double
    let onGoBack: (HistoryPlace) -> Void
    /// The newest is open when the page comes up: what the reader is after is
    /// most often in it.
    @State private var open: Set<Int64>

    init(
        sessions: [HistorySession], standing: BookHistory.Standing, now: Double,
        onGoBack: @escaping (HistoryPlace) -> Void,
    ) {
        self.sessions = sessions
        self.standing = standing
        self.now = now
        self.onGoBack = onGoBack
        _open = State(initialValue: Set(sessions.prefix(1).map(\.id)))
    }

    private struct Day: Identifiable {
        let id: Date
        var sessions: [HistorySession]
    }

    private func days(_ time: HistoryTime) -> [Day] {
        sessions.reduce(into: []) { days, session in
            let start = time.dayStart(session.start)
            if days.last?.id == start {
                days[days.count - 1].sessions.append(session)
            } else {
                days.append(Day(id: start, sessions: [session]))
            }
        }
    }

    private var hint: String {
        if sessions.isEmpty { return "Nothing here yet. Places are kept as you read and listen." }
        #if os(tvOS)
        // No button over the page to undo with, which would take the remote
        // from it: the place left is the first line here.
        return "Choose a place to go back to it. The place you leave is kept here too."
        #else
        return "Tap a place to go back to it. You can undo."
        #endif
    }

    var body: some View {
        let time = HistoryTime(now: now)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.spacing12) {
                #if os(macOS)
                // A sheet on the Mac has no title bar to say it in.
                Text("Sync history")
                    .font(Typography.title)
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, Metrics.spacing16)
                    .padding(.top, Metrics.spacing12)
                    .accessibilityAddTraits(.isHeader)
                #endif
                if standing != .noServer { StandingCard(standing: standing, time: time) }
                Text(hint)
                    .font(Typography.subhead)
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, Metrics.spacing16)
                    .padding(.vertical, Metrics.spacing4)
                ForEach(days(time)) { day in
                    VStack(alignment: .leading, spacing: Metrics.spacing8) {
                        Text(time.day(day.sessions[0].start))
                            .font(Typography.overline)
                            .tracking(Metrics.overlineTracking)
                            .textCase(.uppercase)
                            .foregroundStyle(Palette.inkCaption.color)
                            .padding(.horizontal, Metrics.spacing16)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            ForEach(day.sessions) { session in
                                if session.id != day.sessions[0].id {
                                    Rectangle()
                                        .fill(Palette.border)
                                        .frame(height: 1)
                                        .padding(.leading, HistoryMetrics.textStart)
                                }
                                SessionRow(
                                    session: session, time: time,
                                    waits: standing.isWaiting(for: session, newest: sessions[0]),
                                    isOpen: open.contains(session.id),
                                    onToggle: { toggle(session.id) },
                                    onGoBack: onGoBack)
                            }
                        }
                        .historyCard()
                    }
                }
                foot
            }
            .frame(maxWidth: HistoryMetrics.width)
            .padding(.horizontal, Metrics.screenMargin)
            .padding(.top, Metrics.spacing8)
            .padding(.bottom, Metrics.spacing32)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("history.list")
    }

    private func toggle(_ id: Int64) {
        withAnimation(.snappy(duration: 0.25)) {
            if open.remove(id) == nil { open.insert(id) }
        }
    }

    private var foot: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing4) {
            Text("Kept on this \(LocalDevice.noun) for 30 days.")
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkCaption.color)
            NavigationLink { HistorySettingsView().settingsPage() } label: {
                Text("Choose what’s kept")
                    .font(Typography.footnote.weight(.semibold))
                    .foregroundStyle(Palette.tangerineText.color)
                    .frame(minHeight: HistoryMetrics.target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HistoryRowStyle())
            .accessibilityIdentifier("history.settings")
        }
        .padding(.horizontal, Metrics.spacing16)
    }
}

private enum HistoryMetrics {
    /// The round badge at a session's start, and the column a moment's icon
    /// stands in the middle of.
    static let badge = Metrics.scaled(34)
    /// Where a session's words begin, and the rule above it.
    static let textStart = Metrics.spacing16 + badge + Metrics.spacing12
    /// The smallest height a row may be pressed by.
    static let target = Metrics.scaled(44)
    /// As wide as a line of this is easy to read across.
    static let width = Metrics.scaled(620)
    /// The most of a row a place may take: a chapter with a name and no number
    /// goes on to a second line sooner than it squeezes the words beside it.
    static let place = Metrics.scaled(150)
}

private extension View {
    /// A white card, as the settings' sections are.
    func historyCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusLarge, style: .continuous))
    }
}

/// A row that is all button. On the television the row under the remote is
/// tinted: the system's own lift would raise one line out of its card.
private struct HistoryRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        Focused(configuration: configuration)
        #else
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
        #endif
    }

    #if os(tvOS)
    private struct Focused: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .background(isFocused ? Palette.ink.opacity(0.16) : .clear)
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
    #endif
}

extension BookHistory.Standing {
    /// Whether a session holds a place the server has not had yet: one since
    /// the place it has, or with none known the newest.
    func isWaiting(for session: HistorySession, newest: HistorySession) -> Bool {
        guard case let .waiting(since) = self, session.kind != .server, session.kind != .kept else { return false }
        guard let since else { return session.id == newest.id }
        return session.end > since
    }
}

private struct StandingCard: View {
    let standing: BookHistory.Standing
    let time: HistoryTime

    private var waits: Bool { if case .waiting = standing { true } else { false } }

    private var detail: String {
        if case let .upToDate(at) = standing {
            return at.map { "Last saved there \(time.lastSaved($0))" } ?? "No place saved there yet"
        }
        return "Your place is safe on this \(LocalDevice.noun). It will be sent when your server can be reached."
    }

    var body: some View {
        let warning = Palette.Band.warning
        HStack(spacing: Metrics.spacing12) {
            if waits {
                Image(systemName: "arrow.up.circle")
                    .font(.system(size: Metrics.scaled(24)))
                    .foregroundStyle(warning.ink.color)
                    .frame(width: HistoryMetrics.badge, height: HistoryMetrics.badge)
                    .accessibilityHidden(true)
            } else {
                Badge(symbol: "checkmark", ground: Palette.foundBadge.color, ink: Palette.foundMark.color)
            }
            VStack(alignment: .leading, spacing: Metrics.scaled(2)) {
                Text(waits ? "Not on your server yet" : "Up to date with your server")
                    .font(Typography.body.weight(waits ? .semibold : .medium))
                    .foregroundStyle(waits ? warning.ink.color : Palette.ink)
                Text(detail)
                    .font(Typography.footnote)
                    .foregroundStyle(waits ? warning.ink.color : Palette.inkCaption.color)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.spacing16)
        .padding(.vertical, Metrics.spacing12)
        .background(waits ? warning.fill.color : .clear)
        .historyCard()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("history.standing")
    }
}

private struct Badge: View {
    let symbol: String
    let ground: Color
    let ink: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: Metrics.scaled(16), weight: .medium))
            .foregroundStyle(ink)
            .frame(width: HistoryMetrics.badge, height: HistoryMetrics.badge)
            .background(ground, in: Circle())
            .accessibilityHidden(true)
    }
}

private struct SessionRow: View {
    let session: HistorySession
    let time: HistoryTime
    let waits: Bool
    let isOpen: Bool
    let onToggle: () -> Void
    let onGoBack: (HistoryPlace) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var symbol: String {
        switch session.kind {
        case .server: session.source == .watch ? "applewatch" : "cloud"
        case .kept: "checkmark.shield"
        case .wentBack: "arrow.uturn.backward"
        case .read, .readAlong: "book"
        case .listened:
            switch session.source {
            case .car: "car"
            case .watch: "applewatch"
            case .device, .other: LocalDevice.symbol
            }
        }
    }

    var body: some View {
        let title = HistoryWords.title(of: session, device: "this \(LocalDevice.noun)")
        let span = HistoryWords.span(of: session)
        let times = [time.range(session.start, session.end), HistoryWords.aside(of: session)]
            .compactMap(\.self).joined(separator: " · ")
        let stacks = dynamicTypeSize.putsHistoryPlacesUnder

        Button(action: onToggle) {
            HStack(spacing: Metrics.spacing12) {
                Badge(symbol: symbol, ground: Palette.Band.neutral.badge.color, ink: Palette.inkSecondary)
                VStack(alignment: .leading, spacing: Metrics.scaled(3)) {
                    Text(title)
                        .font(Typography.body.weight(.medium))
                        .foregroundStyle(Palette.ink)
                    HStack(spacing: Metrics.scaled(6)) {
                        Text(times)
                            .font(Typography.footnote)
                            .foregroundStyle(Palette.inkCaption.color)
                        if session.usedSleepTimer {
                            Image(systemName: "moon.fill")
                                .font(Typography.caption)
                                .foregroundStyle(Palette.tangerineText.color)
                        }
                    }
                    if waits {
                        Text("Waiting to send")
                            .font(Typography.footnote.weight(.semibold))
                            .foregroundStyle(Palette.Band.warning.ink.color)
                    }
                    if stacks, !span.isEmpty { spanText(span) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !stacks, !span.isEmpty { spanText(span).lineLimit(1).layoutPriority(1) }
                Image(systemName: "chevron.down")
                    .font(Typography.footnote.weight(.semibold))
                    .foregroundStyle(Palette.inkCaption.color)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .padding(.horizontal, Metrics.spacing16)
            .padding(.vertical, Metrics.spacing12)
            .frame(minHeight: Metrics.scaled(66))
            .contentShape(Rectangle())
        }
        .buttonStyle(HistoryRowStyle())
        .accessibilityLabel([
            title, times, session.usedSleepTimer ? "Sleep timer used" : nil, waits ? "Waiting to send" : nil,
            span.isEmpty ? nil : span,
        ].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("history.session")

        if isOpen {
            VStack(spacing: 0) {
                ForEach(session.moments) { moment in
                    MomentRow(moment: moment, time: time) { onGoBack(moment.place) }
                }
            }
            .padding(.bottom, Metrics.spacing8)
            .transition(.opacity)
        }
    }

    private func spanText(_ span: String) -> some View {
        Text(span)
            .font(Typography.footnote)
            .foregroundStyle(Palette.inkSecondary)
    }
}

private struct MomentRow: View {
    let moment: HistoryMoment
    let time: HistoryTime
    let onTap: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var symbol: String? {
        switch moment.event.kind {
        case .tick: nil
        case .started: "play.fill"
        case .paused: "pause.fill"
        case .opened: "book"
        case .closed: "stop.circle"
        case .beforeSkip: (moment.event.seconds ?? 0) > 0 ? "goforward" : "gobackward"
        case .beforeMove: "list.bullet"
        case .sleepSet: "moon.fill"
        case .sleepEnded: "moon"
        case .serverPlace, .serverOlder: "cloud"
        case .placeBefore, .wentBack: "arrow.uturn.backward"
        case .keptPlace: "checkmark.shield"
        }
    }

    var body: some View {
        let title = HistoryWords.title(of: moment)
        let place = HistoryWords.place(moment.place)
        let clock = time.clock(moment.at)
        let isTimer = moment.event.kind == .sleepSet
        let timer = Palette.Band.provider
        let quiet = isTimer ? timer.ink.color : Palette.inkCaption.color
        let stacks = dynamicTypeSize.putsHistoryPlacesUnder

        Button(action: onTap) {
            HStack(spacing: Metrics.spacing12) {
                Group {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: Metrics.scaled(14)))
                            .foregroundStyle(quiet)
                    } else {
                        Circle().fill(quiet).frame(width: Metrics.scaled(5), height: Metrics.scaled(5))
                    }
                }
                .frame(width: HistoryMetrics.badge)
                VStack(alignment: .leading, spacing: 1) {
                    if !title.isEmpty {
                        Text(title)
                            .font(Typography.callout)
                            .foregroundStyle(isTimer ? timer.ink.color : Palette.ink)
                    }
                    Text(clock)
                        .font(Typography.footnote)
                        .foregroundStyle(quiet)
                    if stacks { placeText(place) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !stacks {
                    AtMost(width: HistoryMetrics.place) { placeText(place).multilineTextAlignment(.trailing) }
                        .layoutPriority(1)
                }
            }
            .padding(.horizontal, Metrics.spacing16)
            .padding(.vertical, Metrics.spacing4)
            .frame(minHeight: moment.isQuiet ? HistoryMetrics.target : Metrics.scaled(50))
            .background(isTimer ? timer.badge.color : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(HistoryRowStyle())
        .accessibilityLabel("Go back to \(place), \(clock)")
        .accessibilityValue(title)
        .accessibilityIdentifier("history.moment")
    }

    private func placeText(_ place: String) -> some View {
        Text(place)
            .font(Typography.callout.weight(.semibold))
            .foregroundStyle(Palette.tangerineText.color)
            .lineLimit(2)
    }
}

/// As wide as its words, and no wider than this: a frame with a largest width
/// takes all of it, whatever is in it.
private struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let room = min(width, proposal.width ?? width)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: room, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private extension DynamicTypeSize {
    /// With large type on a phone there is no room for a place beside the
    /// words: it goes under them.
    var putsHistoryPlacesUnder: Bool { self >= .xxxLarge }
}
