import IssaCore
import IssaUI
import SwiftUI

#if !os(tvOS)

/// A read-along's grade: its letter, on Storyteller's own colour for it.
struct GradeMark: View {
    let grade: AlignmentGrade
    var size: CGFloat = 32

    var body: some View {
        let tone = Palette.grade(grade.rawValue)
        Text(grade.rawValue)
            .font(Typography.serif(size * 0.56, weight: .medium))
            .foregroundStyle(tone?.ink.color ?? Palette.ink)
            .dynamicTypeSize(.large)
            .frame(width: size, height: size)
            .background(tone?.fill.color ?? Palette.surfaceRaised, in: Circle())
            .overlay(Circle().strokeBorder(tone?.line.color ?? Palette.borderStrong, lineWidth: size > 40 ? 1.5 : 1))
            .accessibilityHidden(true)
    }
}

/// Where a book stands with having a read-along, and the way to have one made.
///
/// Only what the account may do is offered. With nothing to say and nothing to
/// offer there is no section.
struct ReadAlongSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    let book: Book
    @State private var showsQuality = false
    @State private var asksHow = false
    @State private var isAsking = false
    /// The server was asked and has not said anything of it yet. It can take most
    /// of a minute to line a book up.
    @State private var isExpected = false
    @State private var problem: String?

    var body: some View {
        let state = ReadAlongState(of: book)
        let canMake = app.canMakeReadAlongs
        let work = state.work ?? (isExpected ? .waiting : nil)
        if Self.isShown(state, canMake: canMake, isWorking: work != nil) {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                SectionHeading(title: "Read-along")
                VStack(spacing: 0) {
                    if state.isMade, state.summary != nil || canMake {
                        made(state, canMakeAgain: canMake && state.canBeMade && work == nil)
                        if work != nil { Divider().overlay(Palette.borderStrong).padding(.leading, Metrics.spacing12) }
                    }
                    if let work {
                        working(work, isAnother: state.isMade, canStop: canMake)
                    } else if !state.isMade {
                        unmade(isUnfinished: state.isUnfinished)
                    }
                }
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("bookDetail.readAlong")
            // Asked how it is getting on, while this page is open and something is
            // being made.
            .task(id: work != nil && scenePhase == .active) {
                guard work != nil, scenePhase == .active else { return }
                let asked = ContinuousClock.now
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    await app.refresh(book: book)
                    if asked.duration(to: .now) > .seconds(60) { isExpected = false }
                }
            }
            .onChange(of: state.work != nil) { _, isWorking in
                if isWorking { isExpected = false }
            }
            .sheet(isPresented: $showsQuality) { ReadAlongQuality(book: book) }
            .confirmationDialog("Make the read-along again?", isPresented: $asksHow, titleVisibility: .visible) {
                Button("Match again") { ask(.matchAgain) }
                Button("Start over") { ask(.startOver) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You can keep using this one until the new one is ready. Matching again is quicker. Starting over listens to the whole audiobook first.")
            }
            .tells($problem)
        }
    }

    nonisolated static func isShown(_ state: ReadAlongState, canMake: Bool, isWorking: Bool) -> Bool {
        if isWorking { return true }
        if state.isMade { return state.summary != nil || (canMake && state.canBeMade) }
        return canMake && (state.canBeMade || state.isUnfinished)
    }

    private func ask(_ request: ReadAlongRequest) {
        isAsking = true
        // Said before asking: a short job can have come and gone by the answer,
        // and would then be waited for again.
        isExpected = true
        Task {
            problem = await app.makeReadAlong(request, for: book)
            if problem != nil { isExpected = false }
            isAsking = false
        }
    }

    private func stop() {
        isAsking = true
        Task {
            problem = await app.stopReadAlong(for: book)
            if problem == nil { isExpected = false }
            isAsking = false
        }
    }

    // MARK: - What there is

    private func unmade(isUnfinished: Bool) -> some View {
        Group {
            if isUnfinished {
                line("Not finished", "Your server stopped before the read-along was done.") {
                    pill("Try again") { ask(.make) }
                }
            } else {
                VStack(alignment: .leading, spacing: Metrics.spacing12) {
                    words("Not made yet", "Your server can match the audiobook to the text, so you can read and listen together.")
                    pill("Create read-along", symbol: "waveform") { ask(.make) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Metrics.spacing12)
    }

    private func working(_ work: ReadAlongState.Work, isAnother: Bool, canStop: Bool) -> some View {
        let title = switch work {
        case .waiting: "Waiting for your server"
        case .paused: "Paused"
        case .making: isAnother ? "Making a new one" : "Making the read-along"
        }
        let isMaking = if case .making = work { true } else { false }
        return VStack(alignment: .leading, spacing: Metrics.spacing8) {
            line(title, ReadAlongState.line(for: work)) {
                if canStop { pill(isMaking ? "Stop" : "Cancel", action: stop) }
            }
            if case let .making(_, _, _, progress) = work {
                ProgressView(value: progress ?? 0)
                    .tint(Palette.tangerine)
                    .accessibilityHidden(true)
            }
        }
        .padding(Metrics.spacing12)
    }

    @ViewBuilder
    private func made(_ state: ReadAlongState, canMakeAgain: Bool) -> some View {
        if let summary = state.summary, let grade = summary.grade {
            HStack(spacing: Metrics.spacing8) {
                Button { showsQuality = true } label: {
                    HStack(spacing: Metrics.spacing12) {
                        GradeMark(grade: grade)
                        words(grade.title, summary.coverage)
                        Spacer(minLength: 0)
                        if !canMakeAgain {
                            Image(systemName: "chevron.forward")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.inkQuaternary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(["Grade \(grade.rawValue)", grade.title, summary.coverage].compactMap { $0 }.joined(separator: ", "))
                .accessibilityHint("Shows how well it matches.")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("bookDetail.grade")
                if canMakeAgain {
                    Menu {
                        Button("Read-along quality", systemImage: "info.circle") { showsQuality = true }
                        Button("Make it again…", systemImage: "arrow.clockwise") { asksHow = true }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.tangerineText.color)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    #if os(macOS)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    #endif
                    .disabled(isAsking)
                    .accessibilityLabel("Read-along options")
                }
            }
            .padding(Metrics.spacing12)
        } else {
            line("Ready", "You can read and listen together.") {
                if canMakeAgain { pill("Make again…") { asksHow = true } }
            }
            .padding(Metrics.spacing12)
        }
    }

    // MARK: - Parts

    private func words(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Typography.body).foregroundStyle(Palette.ink)
            if let detail {
                Text(detail)
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
    }

    /// Words with a button beside them, or under them where there is no room.
    private func line(_ title: String, _ detail: String?, @ViewBuilder button: () -> some View) -> some View {
        let button = button()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.spacing12) {
                words(title, detail).frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                button
            }
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                words(title, detail).frame(maxWidth: .infinity, alignment: .leading)
                button
            }
        }
    }

    private func pill(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        #if os(macOS)
        Button(title, action: action).disabled(isAsking)
        #else
        Button(action: action) {
            HStack(spacing: Metrics.spacing8) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(Typography.callout.weight(.semibold))
            .foregroundStyle(Palette.tangerineText.color)
            .padding(.horizontal, Metrics.spacing16)
            .frame(minHeight: 36)
            .overlay(Capsule().strokeBorder(Palette.outline.color, lineWidth: 1))
            .contentShape(Capsule().inset(by: -4))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .opacity(isAsking ? 0.5 : 1)
        .disabled(isAsking)
        .accessibilityIdentifier("readAlong.\(title)")
        #endif
    }
}

/// What a read-along's grade is made of.
struct ReadAlongQuality: View {
    @Environment(\.dismiss) private var dismiss
    let book: Book

    var body: some View {
        let summary = ReadAlongState(of: book).summary
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.spacing16) {
                    if let grade = summary?.grade {
                        HStack(alignment: .top, spacing: Metrics.spacing16) {
                            GradeMark(grade: grade, size: 64)
                            VStack(alignment: .leading, spacing: Metrics.spacing4) {
                                Text(grade.title).font(Typography.title).foregroundStyle(Palette.ink)
                                Text(grade.meaning).font(Typography.callout).foregroundStyle(Palette.inkSecondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Grade \(grade.rawValue), \(grade.title). \(grade.meaning)")
                        card {
                            share("Sentences matched", summary?.sentenceCoverage, grade: grade)
                            if summary?.sentenceCoverage != nil, summary?.audioCoverage != nil { line }
                            share("Audio matched", summary?.audioCoverage, grade: grade)
                        }
                    }
                    card {
                        if let made = book.alignedAt?.value {
                            fact("Made", made.formatted(date: .long, time: .omitted))
                        }
                        if let version = book.alignedByStorytellerVersion, !version.isEmpty {
                            if book.alignedAt?.value != nil { line }
                            fact("Made by", "Storyteller \(version)")
                        }
                    }
                }
                .padding(Metrics.screenMargin)
            }
            .background(Palette.paper)
            .navigationTitle("Read-along quality")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .accessibilityIdentifier("screen.readAlongQuality")
        }
        .presentationBackground(Palette.paper)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .macSheetSize(minWidth: 400, idealWidth: 440, minHeight: 340, idealHeight: 380)
    }

    private var line: some View { Divider().overlay(Palette.borderStrong).padding(.leading, Metrics.spacing12) }

    private func card(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0, content: rows)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
    }

    @ViewBuilder
    private func share(_ title: String, _ value: Double?, grade: AlignmentGrade) -> some View {
        if let value, let words = AlignmentSummary.percent(value) {
            VStack(spacing: Metrics.spacing8) {
                HStack {
                    Text(title).font(Typography.body).foregroundStyle(Palette.ink)
                    Spacer()
                    Text(words).font(Typography.body.weight(.semibold)).foregroundStyle(Palette.ink).monospacedDigit()
                }
                ProgressView(value: min(max(value, 0), 100), total: 100)
                    .tint(Palette.grade(grade.rawValue)?.ink.color ?? Palette.tangerine)
                    .accessibilityHidden(true)
            }
            .padding(Metrics.spacing12)
            .accessibilityElement(children: .combine)
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(Typography.callout).foregroundStyle(Palette.inkSecondary)
            Spacer(minLength: Metrics.spacing16)
            Text(value).font(Typography.callout).foregroundStyle(Palette.ink).multilineTextAlignment(.trailing)
        }
        .padding(Metrics.spacing12)
        .accessibilityElement(children: .combine)
    }
}
#endif
