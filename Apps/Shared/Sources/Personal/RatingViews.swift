import IssaCore
import IssaUI
import SwiftUI

/// Five stars, to tap or only to look at.
struct StarRow: View {
    let rating: Double?
    var size: CGFloat = 14
    /// The width each star is given. The gap between two is part of the target.
    var pitch: CGFloat = 44
    /// What a star does, for VoiceOver: "Rate 4 stars", "Plot, 4 stars".
    var label: (Int) -> String = { "Rate \(StarRow.stars($0))" }
    /// Said of the star that is already chosen.
    var clearing = ""
    /// Nil where they are only to look at.
    var tap: ((Int) -> Void)?

    nonisolated static func stars(_ count: Int) -> String { count == 1 ? "1 star" : "\(count) stars" }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1 ... 5, id: \.self) { star in
                if let tap {
                    Button { tap(star) } label: {
                        // The target is the whole cell, inside the label: on iOS
                        // a frame round the button only makes room.
                        glyph(star).frame(width: pitch, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(star))
                    // The fill never reaches the accessibility tree. The current
                    // score carries the trait, and its hint says what a second
                    // tap does.
                    .accessibilityAddTraits(rating == Double(star) ? .isSelected : [])
                    .accessibilityHint(rating == Double(star) ? clearing : "")
                } else {
                    glyph(star).frame(width: pitch).accessibilityHidden(true)
                }
            }
        }
        .fixedSize()
    }

    /// As much of it filled as the rating comes to: an average of 4.2 is four
    /// stars and a little of the fifth.
    private func glyph(_ star: Int) -> some View {
        let part = min(max((rating ?? 0) - Double(star - 1), 0), 1)
        return Image(systemName: "star")
            .foregroundStyle(rating == nil ? Palette.inkQuaternary : Palette.tangerine)
            .overlay {
                if part > 0 {
                    Image(systemName: "star.fill")
                        .foregroundStyle(Palette.tangerine)
                        .mask(alignment: .leading) {
                            Rectangle().scaleEffect(x: part, anchor: .leading)
                        }
                }
            }
            .font(.system(size: size))
    }
}

/// A heading with what can be done about it at the other end.
struct SectionHeading<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: Metrics.spacing8) {
            Text(title).overlineStyle().accessibilityAddTraits(.isHeader)
            Spacer(minLength: Metrics.spacing8)
            trailing
        }
    }
}

extension SectionHeading where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// The word at the end of a heading: "Edit".
struct HeadingButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        #if os(macOS)
        Button(title, action: action).controlSize(.small)
        #else
        Button(action: action) {
            Text(title)
                .font(Typography.callout.weight(.semibold))
                .foregroundStyle(Palette.tangerineText.color)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The heading's own height, with the 44 points reaching past it.
        .padding(.vertical, -Metrics.spacing12)
        #endif
    }
}

#if !os(tvOS)
/// What the reader wrote about a book, and the scores under it. Opens the whole
/// of it.
struct ReviewCard: View {
    let rating: PersonalRating
    let categories: [RatingDimension]
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: Metrics.spacing12) {
                VStack(alignment: .leading, spacing: Metrics.spacing8) {
                    if let words = rating.words {
                        Text(words)
                            .font(Typography.callout)
                            .foregroundStyle(Palette.ink)
                            .lineLimit(5)
                            .multilineTextAlignment(.leading)
                    }
                    if !rating.scores.isEmpty {
                        FlowRow(spacing: Metrics.spacing12, lineSpacing: Metrics.spacing4) {
                            ForEach(scored) { category in
                                Text(line(for: category))
                                    .font(Typography.footnote)
                                    .foregroundStyle(Palette.inkSecondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.inkQuaternary)
                    .accessibilityHidden(true)
            }
            .padding(Metrics.spacing12)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows all of it.")
        .accessibilityIdentifier("bookDetail.review")
    }

    private var scored: [RatingDimension] { categories.filter { rating.scores[$0.id] != nil } }

    /// "Plot 4", the figure a little stronger.
    private func line(for category: RatingDimension) -> AttributedString {
        var line = AttributedString(category.label + " ")
        var figure = AttributedString(PersonalRating.text(rating.scores[category.id] ?? 0))
        figure.foregroundColor = Palette.ink
        figure.font = Typography.footnote.weight(.semibold)
        line.append(figure)
        return line
    }
}

/// All a reader has said about a book: the stars, the scores drawn, the review.
struct RatingDetails: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let book: Book
    /// The editor is up, on top of this.
    @Binding var isEditing: Bool

    private var rating: PersonalRating { app.ratings[book.uuid] ?? .init() }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.spacing24) {
                    VStack(spacing: Metrics.spacing4) {
                        StarRow(rating: rating.rating, size: 26, pitch: 42)
                        if let caption {
                            Text(caption).font(Typography.footnote).foregroundStyle(Palette.inkSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(BookDetailView.ratingLabel(rating.rating))
                    .accessibilityValue(caption ?? "")
                    if !rating.scores.isEmpty {
                        VStack(alignment: .leading, spacing: Metrics.spacing8) {
                            SectionHeading(title: "Scores")
                            ScoreChart(scores: scores)
                                .padding(Metrics.spacing12)
                                .frame(maxWidth: .infinity)
                                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
                        }
                    }
                    if let words = rating.words {
                        VStack(alignment: .leading, spacing: Metrics.spacing8) {
                            SectionHeading(title: "Review")
                            Text(words)
                                .font(Typography.body)
                                .foregroundStyle(Palette.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(Metrics.spacing12)
                                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
                        }
                    }
                }
                .padding(Metrics.screenMargin)
            }
            .background(Palette.paper)
            .navigationTitle(rating.words == nil ? "Your rating" : "Your review")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if app.canChangeThings {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Edit") { isEditing = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .accessibilityIdentifier("screen.review")
        }
        .presentationBackground(Palette.paper)
        .macSheetSize()
        .sheet(isPresented: $isEditing) { RatingEditor(book: book, rating: app.ratings[book.uuid]) }
        // Taken away from in there, there is nothing left to show.
        .onChange(of: rating.isEmpty) { _, isEmpty in
            if isEmpty { dismiss() }
        }
    }

    private var caption: String? {
        guard let stars = rating.rating else { return nil }
        return switch RatingDraft(rating).note {
        case let .average(text): "\(text), the average of your scores"
        case let .own(stars, average): "\(stars). Your scores average \(average)."
        case nil: stars == 1 ? "1 star" : "\(PersonalRating.text(stars)) stars"
        }
    }

    private var scores: [ScoreChart.Score] {
        app.scoreCategories(for: rating).compactMap { category in
            rating.scores[category.id].map { .init(name: category.label, score: $0) }
        }
    }
}

/// A book's scores as a shape, one corner for each category. As a plain list
/// where there are too few for a shape or too many to read, and at the largest
/// text sizes.
struct ScoreChart: View {
    struct Score: Identifiable {
        let name: String
        let score: Double
        var id: String { name }
        var text: String { "\(name) \(PersonalRating.text(score))" }
    }

    let scores: [Score]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if (3 ... 8).contains(scores.count), !dynamicTypeSize.isAccessibilitySize {
            GeometryReader { proxy in web(in: proxy.size) }
                .frame(height: 230)
                .frame(maxWidth: 420)
                .accessibilityElement()
                .accessibilityLabel(scores.map(\.text).joined(separator: ", "))
        } else {
            VStack(spacing: Metrics.spacing8) {
                ForEach(Array(scores.enumerated()), id: \.offset) { _, score in
                    HStack(spacing: Metrics.spacing12) {
                        Text(score.name).font(Typography.callout).foregroundStyle(Palette.ink)
                        Spacer(minLength: Metrics.spacing8)
                        StarRow(rating: score.score, pitch: 22)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(score.text)
                }
            }
        }
    }

    private func web(in size: CGSize) -> some View {
        let radius = min(size.height / 2 - 30, size.width * 0.27)
        let centre = CGPoint(x: size.width / 2, y: size.height / 2 + 4)
        func direction(_ index: Int) -> CGPoint {
            let angle = 2 * Double.pi * Double(index) / Double(scores.count) - .pi / 2
            return CGPoint(x: cos(angle), y: sin(angle))
        }
        func point(_ index: Int, _ part: Double) -> CGPoint {
            let way = direction(index)
            return CGPoint(x: centre.x + way.x * radius * part, y: centre.y + way.y * radius * part)
        }
        func ring(_ part: (Int) -> Double) -> Path {
            Path { path in
                path.addLines(scores.indices.map { point($0, part($0)) })
                path.closeSubpath()
            }
        }
        let shape = ring { scores[$0].score / 5 }
        return ZStack {
            Path { path in
                for index in scores.indices {
                    path.move(to: centre)
                    path.addLine(to: point(index, 1))
                }
            }
            .stroke(Palette.borderStrong, lineWidth: 1)
            ring { _ in 1 }.stroke(Palette.borderStrong, lineWidth: 1)
            ring { _ in 0.5 }.stroke(Palette.borderStrong, lineWidth: 1)
            shape.fill(Palette.tangerine.opacity(0.3))
            shape.stroke(Palette.tangerine, style: .init(lineWidth: 2, lineJoin: .round))
            ForEach(scores.indices, id: \.self) { index in
                Circle().fill(Palette.tangerine).frame(width: 11, height: 11)
                    .position(point(index, scores[index].score / 5))
                label(index, way: direction(index), corner: point(index, 1), in: size)
            }
        }
    }

    /// A corner's name: above or below it at the top and the bottom, and beside
    /// it at the sides, in the room there is.
    private func label(_ index: Int, way: CGPoint, corner: CGPoint, in size: CGSize) -> some View {
        let isBeside = abs(way.x) > 0.75
        let gap: CGFloat = 9
        let room = isBeside
            ? (way.x > 0 ? size.width - corner.x : corner.x) - gap
            : max(2 * min(corner.x, size.width - corner.x, size.width * 0.19), 60)
        let width = max(room, 40)
        let middle = isBeside
            ? CGPoint(x: corner.x + (way.x > 0 ? 1 : -1) * (gap + width / 2), y: corner.y)
            : CGPoint(x: corner.x, y: corner.y + (way.y > 0 ? 1 : -1) * (gap + 9))
        return Text(scores[index].text)
            .font(Typography.subhead)
            .foregroundStyle(Palette.ink)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(isBeside ? (way.x > 0 ? .leading : .trailing) : .center)
            .frame(width: width, height: 34, alignment: isBeside ? (way.x > 0 ? .leading : .trailing) : .center)
            .position(middle)
    }
}

/// Says what a reader thinks of a book: stars, a score for each of their
/// categories, and a review.
struct RatingEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @State private var draft: RatingDraft
    @State private var isRemoving = false

    init(book: Book, rating: PersonalRating?) {
        self.book = book
        _draft = State(initialValue: RatingDraft(rating))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: Metrics.spacing4) {
                        StarRow(
                            rating: draft.stars, size: 26, pitch: 46,
                            clearing: draft.value.scores.isEmpty ? "Removes your rating." : "",
                            tap: { draft.tapStar($0) })
                        note
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(BookDetailView.ratingLabel(draft.stars))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                let categories = app.scoreCategories(for: draft.original)
                if !categories.isEmpty {
                    Section {
                        ForEach(categories) { category in score(category) }
                    } header: {
                        Text("Scores").overlineStyle()
                    } footer: {
                        Text("Change your categories on Storyteller’s website.").font(Typography.footnote)
                    }
                    .paperRowBackground()
                }
                Section {
                    TextField("What did you think of this book?", text: $draft.review, axis: .vertical)
                        .font(Typography.body)
                        .lineLimit(5...)
                        .labelsHidden()
                        .accessibilityIdentifier("rating.review")
                } header: {
                    Text("Review").overlineStyle()
                } footer: {
                    Text("Sent to your Storyteller server, under your account.").font(Typography.footnote)
                }
                .paperRowBackground()
                if !draft.original.isEmpty {
                    Section {
                        Button("Remove rating and review…", role: .destructive) { isRemoving = true }
                            .foregroundStyle(Palette.alert)
                            .confirmationDialog(
                                "Remove your rating and review?", isPresented: $isRemoving, titleVisibility: .visible,
                            ) {
                                Button("Remove", role: .destructive) { save(.init()) }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("This removes your stars, scores and review of “\(book.title)”.")
                            }
                    }
                    .paperRowBackground()
                }
            }
            .formStyle(.grouped)
            .paperListBackground()
            .navigationTitle("Rating and review")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(draft.applied(to: app.ratings[book.uuid])) }.disabled(!draft.isChanged)
                }
            }
            .accessibilityIdentifier("screen.rate")
        }
        .presentationBackground(Palette.paper)
        .macSheetSize()
        // A review part-way through is not lost to a swipe.
        .interactiveDismissDisabled(draft.isChanged)
    }

    private func save(_ value: PersonalRating) {
        Task { await app.setPersonalRating(value, for: book) }
        dismiss()
    }

    @ViewBuilder
    private var note: some View {
        switch draft.note {
        case let .average(text):
            Text("\(text), the average of your scores")
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkSecondary)
        case let .own(stars, average):
            let words = Text("\(stars). Your scores average \(average).")
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkSecondary)
                .frame(minHeight: 30)
            let use = Button { draft.useAverage() } label: {
                Text("Use that")
                    .font(Typography.footnote.weight(.semibold))
                    .foregroundStyle(Palette.tangerineText.color)
                    .frame(minHeight: 30)
                    .contentShape(Rectangle().inset(by: -7))
            }
            .buttonStyle(.plain)
            // On two lines where the text is too large for one.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Metrics.spacing4) { words; use }
                VStack(spacing: 0) { words; use }
            }
        case nil: EmptyView()
        }
    }

    private func score(_ category: RatingDimension) -> some View {
        let stars = StarRow(
            rating: draft.score(for: category.id), size: 18, pitch: 34,
            label: { "\(category.label), \(StarRow.stars($0))" }, clearing: "Removes this score.",
            tap: { draft.tapScore($0, for: category.id) })
        let name = Text(category.label).font(Typography.body).foregroundStyle(Palette.ink)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.spacing8) {
                name.lineLimit(1)
                Spacer(minLength: Metrics.spacing8)
                stars
            }
            VStack(alignment: .leading, spacing: 0) {
                name
                stars
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(category.label)
    }
}
#endif
