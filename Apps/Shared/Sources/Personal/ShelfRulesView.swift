import IssaCore
import IssaUI
import SwiftUI

#if !os(tvOS)

/// A smart shelf as it is being changed, and what it would hold.
@MainActor
@Observable
final class ShelfRulesDraft {
    private(set) var original: Shelf
    var shelf: Shelf
    /// What the rules name by id, as the library had them when this opened.
    private(set) var names = LibraryNames(books: [])
    /// The reader's rating categories can be asked about.
    private(set) var hasCategories = false
    private(set) var preview: ShelfService.Preview?
    private(set) var isLooking = false
    private(set) var couldNotLook = false
    @ObservationIgnored private var looked: Question?

    init(_ shelf: Shelf) {
        original = shelf
        self.shelf = shelf
    }

    var rules: ShelfRuleGroup {
        get { shelf.rules }
        set { shelf.rules = newValue }
    }

    var isChanged: Bool { shelf != original }
    /// With no rules at all it would hold the whole library.
    var canSave: Bool { !rules.rules.isEmpty && rules.isComplete }

    func open(_ app: AppModel, named name: String? = nil) {
        names = app.libraryNames
        hasCategories = app.ratingDimensions != nil
        if let name { (original.name, shelf.name) = (name, name) }
    }

    /// What a look depends on, so that the same is not looked up twice.
    struct Question: Hashable {
        let rules: ShelfRuleGroup
        let sort: ShelfSort
        let limit: Int?
    }

    var question: Question? {
        canSave ? .init(rules: rules, sort: .init(of: shelf), limit: shelf.limitCount) : nil
    }

    /// Asks the server what matches, once the reader stops changing things.
    func look(_ shelves: ShelfModel) async {
        guard let question, question != looked || couldNotLook else { return }
        isLooking = true
        defer { isLooking = false }
        do {
            try await Task.sleep(for: .milliseconds(450))
            let preview = try await shelves.preview(of: shelf)
            guard question == self.question else { return }
            (self.preview, looked, couldNotLook) = (preview, question, false)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            IssaLog.failure("shelf preview", error)
            (preview, looked, couldNotLook) = (nil, nil, true)
        }
    }

    // MARK: - One rule

    func condition(at path: [Int]) -> ShelfCondition? {
        if case let .condition(condition) = rules.rule(at: path) { condition } else { nil }
    }

    func set(_ condition: ShelfCondition, at path: [Int]) { rules.replace(at: path, with: .condition(condition)) }

    func group(at path: [Int]) -> ShelfRuleGroup? {
        if case let .group(group) = rules.rule(at: path) { group } else { nil }
    }
}

/// The screens of a shelf being made or changed.
enum ShelfStep: Hashable {
    /// Choosing the books of one the reader fills.
    case books
    /// The rules of one that fills itself.
    case rules
    /// What to ask about, for a new rule of the group at this place.
    case add([Int])
    /// A rule, or a group of them.
    case rule([Int])
    /// What the rule at this place is about.
    case field([Int])
    /// What it is compared with, from a list.
    case values([Int])
}

/// A smart shelf's rules in a sheet of their own.
struct ShelfRulesSheet: View {
    let shelf: Shelf
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @State private var draft: ShelfRulesDraft
    @State private var path: [ShelfStep] = []

    init(shelf: Shelf, done: @escaping () -> Void) {
        self.shelf = shelf
        self.done = done
        _draft = State(initialValue: ShelfRulesDraft(shelf))
    }

    var body: some View {
        NavigationStack(path: $path) {
            ShelfRulesForm(draft: draft, path: $path, isNew: false, cancel: done) { _ in done() }
                .navigationDestination(for: ShelfStep.self) { ShelfStepView(step: $0, draft: draft, path: $path) }
        }
        .presentationBackground(Palette.paper)
        .macSheetSize(minWidth: 660, idealWidth: 720)
        .interactiveDismissDisabled(draft.isChanged)
        .onAppear { draft.open(app) }
    }
}

/// A shelf's rules: what has to match, in what order they come, and how many.
struct ShelfRulesForm: View {
    @Environment(AppModel.self) private var app
    @Bindable var draft: ShelfRulesDraft
    @Binding var path: [ShelfStep]
    let isNew: Bool
    /// Nil where there is a way back in the bar already.
    var cancel: (() -> Void)?
    let saved: (Shelf) -> Void
    @State private var isSaving = false
    @State private var problem: String?

    var body: some View {
        content
            .navigationTitle(title)
            .toolbar {
                if let cancel {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Create" : "Save", action: save)
                        .disabled(!draft.canSave || isSaving || (!isNew && !draft.isChanged))
                        .accessibilityIdentifier("rules.save")
                }
            }
            .disabled(isSaving)
            .tells($problem, title: isNew ? "The shelf wasn’t made" : "The rules weren’t saved")
            .accessibilityIdentifier("screen.shelfRules")
    }

    private var title: String {
        #if os(macOS)
        isNew ? "Rules for “\(draft.shelf.name)”" : "Edit Rules for “\(draft.shelf.name)”"
        #else
        draft.shelf.name
        #endif
    }

    private func save() {
        isSaving = true
        Task {
            problem = await app.changeShelf { shelves in
                if isNew {
                    saved(try await shelves.create(smart: draft.shelf))
                } else {
                    try await shelves.saveRules(of: draft.shelf, from: draft.original)
                    saved(draft.shelf)
                }
            }
            isSaving = false
        }
    }

    private var sort: Binding<ShelfSort> {
        Binding(get: { ShelfSort(of: draft.shelf) }, set: {
            draft.shelf.orderBy = $0.field
            draft.shelf.orderDirection = $0.direction
        })
    }

    /// The reader's own way is kept in the list, whatever it is.
    private var sorts: [ShelfSort] {
        let current = ShelfSort(of: draft.shelf)
        return ShelfSort.all.contains(current) ? ShelfSort.all : [current] + ShelfSort.all
    }

    private var limits: [Int] {
        Array(Set([5, 10, 25, 50, 100] + [draft.shelf.limitCount].compactMap { $0 })).sorted()
    }

    private func sortPicker(_ title: String) -> some View {
        Picker(title, selection: sort) { ForEach(sorts) { Text($0.title).tag($0) } }
    }

    private func limitPicker(_ title: String) -> some View {
        Picker(title, selection: $draft.shelf.limitCount) {
            Text("All of them").tag(Int?.none)
            ForEach(limits, id: \.self) { Text("The first \($0)").tag(Int?.some($0)) }
        }
    }

    #if os(macOS)
    private var content: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing12) {
            HStack(spacing: Metrics.spacing8) {
                Text("Match")
                MatchPicker(draft: draft, path: []).labelsHidden().fixedSize()
                Text("of these rules:")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.spacing12) {
                    MacRuleRows(draft: draft, path: [])
                    MacAddMenu(draft: draft)
                }
                .padding(Metrics.spacing12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: Metrics.radiusMedium))
            HStack(spacing: Metrics.spacing8) {
                sortPicker("Sort by").fixedSize()
                limitPicker("and show").fixedSize()
                Spacer(minLength: 0)
            }
            MatchingBooks(draft: draft)
        }
        .padding(Metrics.spacing16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    #else
    private var content: some View {
        Form {
            RuleGroupSections(draft: draft, path: [], steps: $path)
            Section {
                sortPicker("Sort by")
                limitPicker("How many")
            } header: {
                Text("Show").overlineStyle()
            }
            .paperRowBackground()
        }
        .ruleForm(draft)
    }
    #endif
}

/// Whether all, any or none of a group's rules have to hold.
private struct MatchPicker: View {
    let draft: ShelfRulesDraft
    let path: [Int]
    var title = "Books must match"

    var body: some View {
        Picker(title, selection: Binding(
            get: { draft.group(at: path)?.match ?? .all },
            set: {
                guard var group = draft.group(at: path) else { return }
                group.match = $0
                draft.rules.replace(at: path, with: .group(group))
            },
        )) {
            ForEach(ShelfRuleGroup.Match.allCases, id: \.self) { match in
                #if os(macOS)
                Text(match.rawValue).tag(match)
                #else
                Text(match.words).tag(match)
                #endif
            }
        }
    }
}

/// How many books the rules gather, and the first of their covers.
private struct MatchingBooks: View {
    @Environment(AppModel.self) private var app
    let draft: ShelfRulesDraft

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            Text(words)
                .font(Typography.subhead.weight(.semibold))
                .foregroundStyle(draft.canSave && !draft.couldNotLook ? Palette.ink : Palette.inkSecondary)
                .contentTransition(.numericText())
                .accessibilityIdentifier("rules.matches")
            #if !os(macOS)
            if let found = draft.preview?.bookUUIDs, draft.canSave, !found.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: Metrics.spacing8) {
                        ForEach(found.prefix(30).compactMap { app.bookByUUID[$0] }) { book in
                            CoverImage(book: book, session: app.session, cornerRadius: 3).frame(width: 44)
                        }
                    }
                }
                .frame(height: 44 / Metrics.coverAspect)
                .scrollClipDisabled()
                .opacity(draft.isLooking ? 0.5 : 1)
                .accessibilityHidden(true)
            }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: draft.question) { await draft.look(app.shelves) }
    }

    private var words: String {
        if draft.rules.rules.isEmpty { return "Add a rule to see what matches" }
        if !draft.canSave { return "Finish the rule to see what matches" }
        if draft.couldNotLook { return "Can’t check what matches right now" }
        return draft.preview?.words ?? "Checking…"
    }
}

// MARK: - iPhone and iPad

private extension View {
    /// A screen of rules: the app's paper, and what matches along the bottom.
    @ViewBuilder
    func ruleForm(_ draft: ShelfRulesDraft) -> some View {
        #if os(iOS)
        formStyle(.grouped)
            .paperListBackground()
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MatchingBooks(draft: draft)
                    .padding(.horizontal, Metrics.screenMargin)
                    .padding(.vertical, Metrics.spacing12)
                    .background(Palette.surface, ignoresSafeAreaEdges: .bottom)
                    .overlay(alignment: .top) { Rectangle().fill(Palette.borderStrong).frame(height: 0.5) }
            }
        #else
        formStyle(.grouped).paperListBackground()
        #endif
    }
}

/// One of the screens after the first.
struct ShelfStepView: View {
    let step: ShelfStep
    @Bindable var draft: ShelfRulesDraft
    @Binding var path: [ShelfStep]

    var body: some View {
        switch step {
        // The first screens are the caller's own.
        case .books, .rules: EmptyView()
        case let .add(place):
            // In place of this screen, so that Back goes to the rules. A
            // ready-made rule needs no screen.
            RuleSubjects(title: "Add rule", selected: nil, quick: { condition in
                guard draft.rules.add(.condition(condition), to: place) != nil else { return }
                path.removeLast()
            }) { condition in
                guard let new = draft.rules.add(.condition(condition), to: place) else { return }
                path.removeLast()
                path.append(.rule(new))
            } group: {
                guard let new = draft.rules.add(.group(.init(match: .any)), to: place) else { return }
                path.removeLast()
                path.append(.rule(new))
            }
        case let .rule(place):
            if draft.group(at: place) != nil {
                RuleGroupPage(draft: draft, place: place, path: $path)
            } else {
                RulePage(draft: draft, place: place, path: $path)
            }
        case let .field(place):
            RuleSubjects(title: "Look at", selected: draft.condition(at: place)?.field, quick: nil) { condition in
                if draft.condition(at: place)?.field != condition.field { draft.set(condition, at: place) }
                path.removeLast()
            } group: {}
        case let .values(place):
            RuleValues(draft: draft, place: place)
        }
    }
}

/// A group's rules, and the way to add one: the heart of the shelf's own screen
/// and of a group inside it.
private struct RuleGroupSections: View {
    let draft: ShelfRulesDraft
    let path: [Int]
    @Binding var steps: [ShelfStep]

    var body: some View {
        let group = draft.group(at: path) ?? .init(), words = draft.names.words
        Section { MatchPicker(draft: draft, path: path) }
            .paperRowBackground()
        Section {
            ForEach(Array(group.rules.enumerated()), id: \.offset) { index, rule in
                row(rule, at: path + [index], words: words)
            }
            .onDelete { for index in $0.sorted(by: >) { draft.rules.remove(at: path + [index]) } }
            Button { steps.append(.add(path)) } label: {
                Label("Add rule…", systemImage: "plus")
                    .font(Typography.body.weight(.semibold))
                    .foregroundStyle(Palette.tangerineText.color)
            }
            .accessibilityIdentifier("rules.add")
        } header: {
            Text("Rules").overlineStyle()
        }
        .paperRowBackground()
    }

    @ViewBuilder
    private func row(_ rule: ShelfRule, at place: [Int], words: ShelfWords) -> some View {
        let (title, detail) = lines(rule, words: words)
        let lines = VStack(alignment: .leading, spacing: 1) {
            Text(title).font(Typography.body).foregroundStyle(Palette.ink)
            if let detail { Text(detail).font(Typography.footnote).foregroundStyle(Palette.inkSecondary) }
        }
        if case .unknown = rule {
            lines
        } else {
            NavigationLink(value: ShelfStep.rule(place)) { lines }
                .accessibilityIdentifier("rules.row.\(place.map(String.init).joined(separator: "."))")
        }
    }

    private func lines(_ rule: ShelfRule, words: ShelfWords) -> (String, String?) {
        switch rule {
        case let .condition(condition): (words.subject(of: condition), words.predicate(of: condition))
        case let .group(group):
            (group.match.words.prefix(1).uppercased() + group.match.words.dropFirst(),
             group.rules.isEmpty ? "No rules yet" : group.rules.map { words.sentence(for: $0) }
                .joined(separator: group.match == .all ? ", and " : ", or "))
        case .unknown: (ShelfWords.unknown, "Change it there, or swipe to remove it.")
        }
    }
}

private struct RuleGroupPage: View {
    let draft: ShelfRulesDraft
    let place: [Int]
    @Binding var path: [ShelfStep]

    var body: some View {
        Form {
            RuleGroupSections(draft: draft, path: place, steps: $path)
            Section {
                Button("Remove these rules", role: .destructive) {
                    path.removeLast()
                    draft.rules.remove(at: place)
                }
                .foregroundStyle(Palette.alert)
            }
            .paperRowBackground()
        }
        .ruleForm(draft)
        .navigationTitle("Group of rules")
    }
}

/// One rule: what it looks at, how, and with what.
private struct RulePage: View {
    let draft: ShelfRulesDraft
    let place: [Int]
    @Binding var path: [ShelfStep]
    /// What was here as the screen opened. It stays drawn while the screen leaves
    /// and the rule has already gone.
    @State private var last: ShelfCondition?

    var body: some View {
        let condition = last ?? draft.condition(at: place)
        Form {
            if let condition, let field = ShelfField.named(condition.field) {
                // Read afresh: two rows that fill themselves in as they appear
                // would each start from a copy without the other's.
                let binding = Binding(
                    get: { last ?? draft.condition(at: place) ?? condition }, set: { draft.set($0, at: place) })
                Section {
                    NavigationLink(value: ShelfStep.field(place)) {
                        LabeledContent("Look at") { Text(field.name).foregroundStyle(Palette.inkSecondary) }
                    }
                    RuleOptions(condition: binding, field: field, draft: draft)
                    RuleComparison(condition: binding, field: field, words: draft.names.words)
                    RuleValueRows(condition: binding, field: field, draft: draft, place: place)
                }
                .paperRowBackground()
                Section {
                    Button("Remove rule", role: .destructive) {
                        last = condition
                        path.removeLast()
                        draft.rules.remove(at: place)
                    }
                    .foregroundStyle(Palette.alert)
                }
                .paperRowBackground()
            }
        }
        .ruleForm(draft)
        .navigationTitle(condition.map { draft.names.words.subject(of: $0) } ?? "")
        .accessibilityIdentifier("screen.rule")
    }
}

/// Everything a rule can be about, in groups, under the ones worth a tap.
private struct RuleSubjects: View {
    let title: String
    let selected: String?
    /// Adds one of the ready-made rules. Nil where a rule is only being changed.
    let quick: ((ShelfCondition) -> Void)?
    let pick: (ShelfCondition) -> Void
    let group: () -> Void

    var body: some View {
        Form {
            if let quick {
                Section {
                    FlowRow(spacing: Metrics.spacing8, lineSpacing: 0) {
                        ForEach(ShelfQuickRule.all) { rule in
                            Button { quick(rule.condition) } label: {
                                Text(rule.name)
                                    .font(Typography.subhead)
                                    .foregroundStyle(Palette.ink)
                                    .padding(.horizontal, Metrics.spacing12)
                                    .padding(.vertical, 7)
                                    .background(Palette.surface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Palette.borderStrong, lineWidth: 1))
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowInsets(.init())
                    .listRowBackground(Color.clear)
                } header: {
                    Text("Quick add").overlineStyle()
                }
            }
            ForEach(ShelfField.Group.allCases, id: \.self) { group in
                Section {
                    ForEach(ShelfField.all.filter { $0.group == group }) { field in
                        Button { pick(field.blank()) } label: {
                            HStack {
                                Text(field.name).foregroundStyle(Palette.ink)
                                Spacer()
                                Image(systemName: field.id == selected ? "checkmark" : "chevron.forward")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(field.id == selected ? Palette.tangerineText.color : Palette.inkQuaternary)
                                    .opacity(quick != nil || field.id == selected ? 1 : 0)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(field.id == selected ? .isSelected : [])
                    }
                } header: {
                    Text(group.rawValue).overlineStyle()
                }
                .paperRowBackground()
            }
            if quick != nil {
                Section {
                    Button("Group of rules", action: group).foregroundStyle(Palette.ink)
                } footer: {
                    Text("For when any one of a few rules is enough.").font(Typography.footnote)
                }
                .paperRowBackground()
            }
        }
        .formStyle(.grouped)
        .paperListBackground()
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityIdentifier("screen.ruleSubjects")
    }
}

// MARK: - A rule's parts

/// Which of several a field means: one rating category, one series, one edition;
/// and whether it is asked how many there are.
private struct RuleOptions: View {
    @Binding var condition: ShelfCondition
    let field: ShelfField
    let draft: ShelfRulesDraft

    var body: some View {
        if field.isCountable {
            Picker("Ask", selection: Binding(get: { condition.counts }, set: { condition.count($0) })) {
                Text("Which").tag(false)
                Text("How many").tag(true)
            }
        }
        if let choices {
            Picker(choices.title, selection: $condition.qualifier) {
                Text(choices.any).tag(String?.none)
                ForEach(choices.options) { Text($0.name).tag(String?.some($0.id)) }
                if let now = condition.qualifier, !choices.options.contains(where: { $0.id == now }) {
                    Text(field.id == "creators" ? ShelfWords.role(now) : "One that’s gone").tag(String?.some(now))
                }
            }
        }
        if !field.formats.isEmpty {
            Picker("Edition", selection: $condition.format) {
                Text("Any").tag(BookFormat?.none)
                ForEach(field.formats, id: \.self) { Text(Self.name($0)).tag(BookFormat?.some($0)) }
            }
        }
    }

    static func name(_ format: BookFormat) -> String {
        switch format {
        case .ebook: "Ebook"
        case .audiobook: "Audiobook"
        case .readaloud: "Read-along"
        }
    }

    private var choices: (title: String, any: String, options: [LibraryNames.Option])? {
        switch field.id {
        case "userRating":
            draft.hasCategories || condition.qualifier != nil
                ? ("Score", "Overall", draft.names.ratingDimensions) : nil
        case "seriesPosition": ("Series", "Any", draft.names.all(.series))
        case "identifiers": ("Kind", "Any", draft.names.all(.identifier))
        case "creators": ("As", "Anything", Self.roles)
        default: nil
        }
    }

    static let roles: [LibraryNames.Option] = [
        .init(id: "aut", name: "Author"), .init(id: "nrt", name: "Narrator"), .init(id: "trl", name: "Translator"),
        .init(id: "edt", name: "Editor"), .init(id: "ill", name: "Illustrator"),
    ]
}

/// How it is compared.
private struct RuleComparison: View {
    @Binding var condition: ShelfCondition
    let field: ShelfField
    let words: ShelfWords

    var body: some View {
        let offered = field.comparisons(counting: condition.counts)
        let kept = offered.contains(condition.comparison) ? [] : [condition.comparison]
        Picker(
            ShelfWords.lead(for: field, counting: condition.counts),
            selection: Binding(get: { condition.comparison }, set: { condition.compare($0) }),
        ) {
            ForEach(offered + kept, id: \.self) { comparison in
                #if os(macOS)
                Text(words.phrase(comparison, for: field, counting: condition.counts)).tag(comparison)
                #else
                Text(words.choice(comparison, for: field, counting: condition.counts)).tag(comparison)
                #endif
            }
        }
        .accessibilityIdentifier("rule.comparison")
    }
}

/// What it is compared with: a row, or two, or none.
private struct RuleValueRows: View {
    @Binding var condition: ShelfCondition
    let field: ShelfField
    let draft: ShelfRulesDraft
    let place: [Int]

    var body: some View {
        switch condition.valueKind {
        case .nothing: EmptyView()
        case .words:
            TextField(field.name, text: text, prompt: Text(field.name))
                .autocorrectionDisabled()
                .accessibilityIdentifier("rule.words")
        case .manyWords: ManyWords(items: list)
        case .one: onePicker
        case .several: several
        case let .number(unit): NumberRows(title: title(unit), unit: unit, condition: condition, names: draft.names, value: number)
        case let .range(unit):
            NumberRows(title: "From", unit: unit, condition: condition, names: draft.names, value: bound(first: true))
            NumberRows(title: "To", unit: unit, condition: condition, names: draft.names, value: bound(first: false))
        case .day: DayRow(title: "Day", text: text)
        case .days:
            DayRow(title: "From", text: day(first: true))
            // The day itself is left out, as it is on the website.
            DayRow(title: "Before", text: day(first: false))
        case .role:
            let roles = RuleOptions.roles.filter { $0.id != field.role }
            Picker("Part", selection: role) {
                ForEach(roles) { Text($0.name.lowercased()).tag($0.id) }
                if !roles.contains(where: { $0.id == role.wrappedValue }) {
                    Text(ShelfWords.role(role.wrappedValue).lowercased()).tag(role.wrappedValue)
                }
            }
        }
    }

    private func title(_ unit: ShelfField.Unit) -> String {
        switch unit {
        case .seconds: "This long"
        case .count: "This many"
        case .stars: "This"
        case .bytes, .ratio, .percent: "This much"
        }
    }

    private var onePicker: some View {
        let options = draft.names.options(for: field)
        return Picker(field.name, selection: text) {
            if text.wrappedValue.isEmpty { Text("Choose…").tag("") }
            ForEach(options) { Text($0.name).tag($0.id) }
            if !text.wrappedValue.isEmpty, !options.contains(where: { $0.id == text.wrappedValue }) {
                Text("One that’s gone").tag(text.wrappedValue)
            }
        }
    }

    @ViewBuilder
    private var several: some View {
        let words = list.wrappedValue.isEmpty ? "Choose…" : chosen
        #if os(macOS)
        MacValuesButton(title: words, draft: draft, place: place)
        #else
        NavigationLink(value: ShelfStep.values(place)) {
            LabeledContent(field.name) { Text(words).foregroundStyle(Palette.inkSecondary).lineLimit(2) }
        }
        .accessibilityIdentifier("rule.values")
        #endif
    }

    private var chosen: String {
        let options = Dictionary(draft.names.options(for: field).map { ($0.id, $0.name) }, uniquingKeysWith: { one, _ in one })
        return list.wrappedValue.map { options[$0] ?? "one that’s gone" }.joined(separator: ", ")
    }

    // MARK: Bindings into the value

    private var text: Binding<String> {
        Binding(get: { if case let .text(text) = condition.value { text } else { "" } }, set: { condition.value = .text($0) })
    }

    private var list: Binding<[String]> {
        Binding(get: { if case let .list(items) = condition.value { items } else { [] } }, set: { condition.value = .list($0) })
    }

    private var number: Binding<ShelfValue.Bound> {
        Binding(get: {
            switch condition.value {
            case let .number(number): .number(number)
            case let .field(other): .field(other)
            default: .number(0)
            }
        }, set: {
            switch $0 {
            case let .number(number): condition.value = .number(number)
            case let .field(other): condition.value = .field(other)
            }
        })
    }

    private func bound(first: Bool) -> Binding<ShelfValue.Bound> {
        Binding(get: {
            guard case let .between(from, to) = condition.value else { return .number(0) }
            return first ? from : to
        }, set: {
            guard case let .between(from, to) = condition.value else { return }
            condition.value = first ? .between($0, to) : .between(from, $0)
        })
    }

    private func day(first: Bool) -> Binding<String> {
        Binding(get: {
            guard case let .dates(from, to) = condition.value else { return "" }
            return first ? from : to
        }, set: {
            guard case let .dates(from, to) = condition.value else { return }
            condition.value = first ? .dates($0, to) : .dates(from, $0)
        })
    }

    private var role: Binding<String> {
        Binding(get: {
            if case let .field(other) = condition.value { other.qualifier ?? "" } else { "" }
        }, set: { condition.value = .field(.init(qualifier: $0)) })
    }
}

/// A number, or another of the book's own numbers and how much of it.
private struct NumberRows: View {
    let title: String
    let unit: ShelfField.Unit
    let condition: ShelfCondition
    let names: LibraryNames
    @Binding var value: ShelfValue.Bound

    var body: some View {
        let others = condition.comparableReferences()
        if !others.isEmpty || reference != nil {
            Picker("Compare with", selection: Binding(
                get: { reference.map { Self.plain($0) } },
                set: { value = $0.map { .field($0) } ?? .number(start) },
            )) {
                Text("A number").tag(ShelfValue.Reference?.none)
                ForEach(others, id: \.self) { other in
                    Text(ShelfField.named(other.field ?? "")?.name ?? "").tag(ShelfValue.Reference?.some(other))
                }
                if let now = reference.map(Self.plain), !others.contains(now) {
                    Text(ShelfField.named(now.field ?? condition.field)?.name ?? "Another field")
                        .tag(ShelfValue.Reference?.some(now))
                }
            }
        }
        if let reference {
            row("How much of it") {
                NumberBox(value: Binding(
                    get: { ((reference.factor ?? 1) * 1000).rounded() / 10 },
                    set: {
                        var other = reference
                        other.factor = $0 == 100 ? nil : max($0, 0) / 100
                        value = .field(other)
                    }), suffix: "%")
            }
        } else if case let .number(number) = value {
            switch unit {
            case .stars:
                Picker(title, selection: Binding(get: { number }, set: { value = .number($0) })) {
                    ForEach(Array(Set([1, 2, 3, 4, 5, number])).sorted(), id: \.self) {
                        Text(ShelfWords.number($0, unit: .stars)).tag($0)
                    }
                }
            case .seconds:
                row(title) {
                    HStack(spacing: Metrics.spacing8) {
                        let minutes = Int((min(max(number, 0), 1e8) / 60).rounded())
                        NumberBox(value: Binding(
                            get: { Double(minutes / 60) },
                            set: { value = .number(Double(Int(min(max($0, 0), 9999))) * 3600 + Double(minutes % 60) * 60) }),
                            suffix: "hours", isWhole: true)
                        NumberBox(value: Binding(
                            get: { Double(minutes % 60) },
                            set: { value = .number(Double(minutes / 60) * 3600 + Double(Int(min(max($0, 0), 59))) * 60) }),
                            suffix: "minutes", isWhole: true)
                    }
                }
            default:
                row(title) {
                    NumberBox(
                        value: Binding(get: { unit.shown(number) }, set: { value = .number(unit.stored($0)) }),
                        suffix: unit.suffix)
                }
            }
        }
    }

    private var reference: ShelfValue.Reference? { if case let .field(other) = value { other } else { nil } }
    private static func plain(_ reference: ShelfValue.Reference) -> ShelfValue.Reference {
        var plain = reference
        plain.factor = nil
        return plain
    }

    private var start: Double {
        if case let .number(number) = ShelfField.named(condition.field)?.blank().value { number } else { 1 }
    }

    @ViewBuilder
    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        #if os(macOS)
        content()
        #else
        LabeledContent(title, content: content)
        #endif
    }
}

/// A box a number is typed in, and what it is a number of.
private struct NumberBox: View {
    @Binding var value: Double
    var suffix: String?
    var isWhole = false
    /// Its own text, read at every key: a box bound to the number gives it up only
    /// when the keyboard goes, and a number pad has no key for that.
    @State private var text = ""
    @State private var hasAppeared = false
    @FocusState private var isTyping: Bool

    var body: some View {
        HStack(spacing: Metrics.spacing4) {
            TextField(suffix ?? "Number", text: $text)
                .labelsHidden()
                .focused($isTyping)
                .multilineTextAlignment(.trailing)
                .onAppear { show(value) }
                .onChange(of: text) { _, typed in
                    // What the box says by itself is rounded, and no change.
                    if typed == ShelfWords.box(value, isWhole: isWhole) { return }
                    if let number = ShelfWords.typed(typed) { value = number } else if typed.isEmpty { value = 0 }
                }
                .onChange(of: value) { _, new in show(new) }
                #if os(iOS)
                .keyboardType(isWhole ? .numberPad : .decimalPad)
                .padding(.horizontal, Metrics.spacing8)
                .frame(minWidth: 52, maxWidth: 88, minHeight: 34)
                .background(Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: Metrics.radiusSmall))
                // The whole box, and not the line of digits across its middle.
                .contentShape(Rectangle())
                .onTapGesture { isTyping = true }
                #else
                .frame(width: 56)
                #endif
                .accessibilityIdentifier("rule.number")
            if let suffix { Text(suffix).font(Typography.callout).foregroundStyle(Palette.inkSecondary) }
        }
        .fixedSize()
    }

    /// Writes the number in the box, unless the box says it already: a box
    /// emptied to type another stays empty, and "1." stays as it is typed.
    private func show(_ value: Double) {
        let now = ShelfWords.box(value, isWhole: isWhole)
        if text.isEmpty, value == 0, hasAppeared { return }
        hasAppeared = true
        if ShelfWords.typed(text).map({ ShelfWords.box($0, isWhole: isWhole) }) != now { text = now }
    }
}

/// A day, as the server writes one. Today until another is chosen.
private struct DayRow: View {
    let title: String
    @Binding var text: String

    var body: some View {
        DatePicker(title, selection: Binding(
            get: { ShelfWords.day(text) ?? Self.today }, set: { text = ShelfWords.text(ofDay: $0) },
        ), displayedComponents: .date)
        // A rule's day is the same day wherever the reader is.
        .environment(\.timeZone, .gmt)
        .environment(\.calendar, Self.calendar)
        .onAppear { if text.isEmpty { text = ShelfWords.text(ofDay: Self.today) } }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar.current
        calendar.timeZone = .gmt
        return calendar
    }()

    /// The reader's own today, at midnight UTC.
    private static var today: Date {
        calendar.date(from: Calendar.current.dateComponents([.year, .month, .day], from: .now)) ?? .now
    }
}

/// Words typed, as many as are wanted, with an empty row for the next.
private struct ManyWords: View {
    @Binding var items: [String]
    @State private var rows: [String] = []

    var body: some View {
        ForEach(rows.indices, id: \.self) { index in
            TextField("Words", text: Binding(
                get: { rows.indices.contains(index) ? rows[index] : "" },
                set: {
                    guard rows.indices.contains(index) else { return }
                    rows[index] = $0
                    if rows.last?.isEmpty == false { rows.append("") }
                    items = Self.filled(rows)
                }), prompt: Text(index == 0 ? "This" : "Or this"))
            .autocorrectionDisabled()
        }
        .onAppear { if rows.isEmpty { rows = items + [""] } }
        // On the Mac the box stays while the rule it belongs to is another.
        .onChange(of: items) { _, now in
            if now != Self.filled(rows) { rows = now + [""] }
        }
    }

    private static func filled(_ rows: [String]) -> [String] {
        rows.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// People, tags and the like to tick, with a search.
private struct RuleValues: View {
    let draft: ShelfRulesDraft
    let place: [Int]
    @State private var query = ""
    @State private var options: [LibraryNames.Option]?

    private var chosen: [String] {
        if case let .list(items) = draft.condition(at: place)?.value { items } else { [] }
    }

    var body: some View {
        let chosen = chosen, options = options ?? []
        let gone = chosen.filter { id in !options.contains { $0.id == id } }.map { LibraryNames.Option(id: $0, name: "One that’s gone") }
        let found = (gone + options).filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        List(found) { option in
            let isOn = chosen.contains(option.id)
            Button { set(option.id, !isOn) } label: {
                HStack {
                    Text(option.name).foregroundStyle(Palette.ink)
                    Spacer()
                    TickMark(isOn: isOn)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .paperRowBackground()
        }
        .paperListBackground()
        .overlay {
            if found.isEmpty {
                if query.isEmpty {
                    PalettePlaceholder(
                        symbol: "books.vertical", title: "Nothing to choose", message: "None of your books have this yet.")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        .navigationBarTitleDisplayMode(.inline)
        #else
        .safeAreaInset(edge: .top) {
            TextField("Search", text: $query).textFieldStyle(.roundedBorder).padding(Metrics.spacing8)
        }
        #endif
        .navigationTitle(draft.condition(at: place).flatMap { ShelfField.named($0.field)?.name } ?? "")
        .onAppear {
            guard self.options == nil, let field = draft.condition(at: place).flatMap({ ShelfField.named($0.field) }) else { return }
            self.options = draft.names.options(for: field)
        }
        .accessibilityIdentifier("screen.ruleValues")
    }

    private func set(_ id: String, _ isOn: Bool) {
        guard var condition = draft.condition(at: place) else { return }
        condition.value = .list(isOn ? chosen + [id] : chosen.filter { $0 != id })
        draft.set(condition, at: place)
    }
}

// MARK: - The Mac

#if os(macOS)
/// A group's rules as rows of pop-ups, a group inside it set in under its own.
private struct MacRuleRows: View {
    let draft: ShelfRulesDraft
    let path: [Int]

    var body: some View {
        let rules = draft.group(at: path)?.rules ?? []
        VStack(alignment: .leading, spacing: Metrics.spacing12) {
            ForEach(Array(rules.enumerated()), id: \.offset) { index, rule in
                row(rule, at: path + [index])
            }
        }
    }

    // Erased: a group's rows hold groups.
    private func row(_ rule: ShelfRule, at place: [Int]) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: Metrics.spacing12) {
            HStack(alignment: .top, spacing: Metrics.spacing8) {
                FlowRow(spacing: Metrics.spacing8, lineSpacing: Metrics.spacing8) { parts(rule, at: place) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Remove rule", systemImage: "minus") { draft.rules.remove(at: place) }
                Button("Add a rule after this", systemImage: "plus") {
                    draft.rules.add(.condition(Self.first), to: Array(place.dropLast()), after: place.last)
                }
            }
            .labelStyle(.iconOnly)
            if case .group = rule {
                MacRuleRows(draft: draft, path: place).padding(.leading, Metrics.spacing24)
            }
        })
    }

    static let first = ShelfCondition(field: "title", comparison: .contains, value: .text(""))

    @ViewBuilder
    private func parts(_ rule: ShelfRule, at place: [Int]) -> some View {
        switch rule {
        case let .condition(condition):
            if let field = ShelfField.named(condition.field) {
                let binding = Binding(get: { draft.condition(at: place) ?? condition }, set: { draft.set($0, at: place) })
                Group {
                    Picker("Look at", selection: Binding(
                        get: { condition.field },
                        set: { id in
                            guard id != condition.field, let field = ShelfField.named(id) else { return }
                            draft.set(field.blank(), at: place)
                        },
                    )) {
                        ForEach(ShelfField.Group.allCases, id: \.self) { group in
                            Section(group.rawValue) {
                                ForEach(ShelfField.all.filter { $0.group == group }) { Text($0.name).tag($0.id) }
                            }
                        }
                    }
                    RuleOptions(condition: binding, field: field, draft: draft)
                    RuleComparison(condition: binding, field: field, words: draft.names.words)
                    RuleValueRows(condition: binding, field: field, draft: draft, place: place)
                        .frame(maxWidth: 220)
                }
                .labelsHidden()
                .fixedSize(horizontal: condition.valueKind != .words && condition.valueKind != .manyWords, vertical: true)
                // Another field's boxes are other boxes.
                .id(condition.field)
            }
        case .group:
            MatchPicker(draft: draft, path: place).labelsHidden().fixedSize()
            Text("of these are true:").frame(minHeight: 22)
        case .unknown:
            Text(ShelfWords.unknown).foregroundStyle(Palette.inkSecondary).frame(minHeight: 22)
        }
    }
}

/// What a new rule can be, under the last of them.
private struct MacAddMenu: View {
    let draft: ShelfRulesDraft

    var body: some View {
        Menu("Add Rule") {
            ForEach(ShelfQuickRule.all) { rule in
                Button(rule.name) { draft.rules.add(.condition(rule.condition)) }
            }
            Divider()
            Button("Another Rule") { draft.rules.add(.condition(MacRuleRows.first)) }
            Button("Group of Rules") {
                draft.rules.add(.group(.init(match: .any, rules: [.condition(MacRuleRows.first)])))
            }
        }
        .fixedSize()
    }
}

/// Opens the list of people or tags beside the rule.
private struct MacValuesButton: View {
    let title: String
    let draft: ShelfRulesDraft
    let place: [Int]
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: { Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 200) }
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                RuleValues(draft: draft, place: place).frame(width: 280, height: 320)
            }
    }
}
#endif
#endif
