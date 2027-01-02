import IssaCore
import IssaUI
import SwiftUI

#if !os(tvOS)

/// The picture and colour a shelf was given on Storyteller's website: a small
/// circle beside its name. Plain for a shelf that was given none.
struct ShelfMark: View {
    let shelf: Shelf
    var size: CGFloat = 20

    var body: some View {
        let tint = ShelfTint(shelf.color)
        Image(systemName: ShelfIcon.symbol(for: shelf))
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(tint.map { Color(hex: $0.ink) } ?? Palette.inkSecondary)
            .frame(width: size, height: size)
            .background(tint.map { Color(hex: $0.fill) } ?? Palette.surfaceRaised, in: Circle())
            // A colour near the ground's own still has an edge.
            .overlay(Circle().strokeBorder(Palette.ink.opacity(0.12), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// A shelf on a book's page: the tag's quiet capsule, with the shelf's mark.
struct ShelfChipStyle: ButtonStyle {
    let shelf: Shelf

    func makeBody(configuration: Configuration) -> some View {
        TagChip(name: shelf.name, isLinked: true, isPressed: configuration.isPressed, shelf: shelf)
    }
}

/// The shelves a book is on, and the way to change them.
struct ShelvesSection: View {
    @Environment(AppModel.self) private var app
    let book: Book
    /// In the Mac's inspector, which has no stack of its own to push onto.
    let isInspector: Bool
    @State private var isEditing = false
    @State private var isMaking = false
    @State private var problem: String?

    var body: some View {
        let shelves = app.shelves.shelves(holding: book.uuid)
        if !shelves.isEmpty || app.canChangeThings {
            VStack(alignment: .leading, spacing: shelves.isEmpty ? Metrics.spacing8 : Self.headingGap) {
                SectionHeading(title: "Shelves") {
                    if app.canChangeThings, !shelves.isEmpty { edit }
                }
                if shelves.isEmpty {
                    add
                } else {
                    FlowRow(spacing: Metrics.spacing8, lineSpacing: Self.headingGap) {
                        ForEach(shelves) { shelf in
                            PageLink(route: .shelf(shelf.uuid), isInspector: isInspector) { Text(shelf.name) }
                                .buttonStyle(ShelfChipStyle(shelf: shelf))
                                .accessibilityLabel(shelf.name)
                                .accessibilityHint("Shows the books on this shelf.")
                                .accessibilityIdentifier(shelf.uuid == shelves.first?.uuid ? "bookDetail.shelf" : "")
                        }
                    }
                }
            }
            .sheet(isPresented: $isEditing) { ShelfPicker(book: book) }
            .sheet(isPresented: $isMaking) { NewShelfSheet(book: book) }
            .tells($problem)
        }
    }

    #if os(macOS)
    private static let headingGap = Metrics.spacing8
    #else
    // The chips carry their own 44-point frames.
    private static let headingGap: CGFloat = 0
    #endif

    @ViewBuilder
    private var edit: some View {
        #if os(macOS)
        Menu("Edit") { choices }.controlSize(.small).fixedSize()
        #else
        HeadingButton(title: "Edit") { isEditing = true }
            .accessibilityLabel("Edit shelves")
            .accessibilityIdentifier("bookDetail.editShelves")
        #endif
    }

    @ViewBuilder
    private var add: some View {
        #if os(macOS)
        Menu("Add to a Shelf") { choices }.controlSize(.small).fixedSize()
        #else
        Button { isEditing = true } label: {
            Label("Add to a shelf", systemImage: "plus")
                .font(Typography.footnote.weight(.semibold))
                .foregroundStyle(Palette.tangerineText.color)
                .padding(.horizontal, Metrics.spacing12)
                .padding(.vertical, 5)
                .overlay(Capsule().strokeBorder(Palette.outline.color, lineWidth: 1))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bookDetail.editShelves")
        #endif
    }

    #if os(macOS)
    private var choices: some View {
        ShelfToggles(book: book, makes: { isMaking = true }, tells: { problem = $0 })
    }
    #endif
}

/// The shelves the reader fills, ticked where the book is on them: a menu's
/// rows, on the Mac.
struct ShelfToggles: View {
    @Environment(AppModel.self) private var app
    let book: Book
    let makes: @MainActor () -> Void
    let tells: @MainActor (String) -> Void

    var body: some View {
        let shelves = (app.shelves.shelves ?? []).filter { !$0.isSmart }
        ForEach(shelves) { shelf in
            Toggle(shelf.name, isOn: Binding(
                get: { app.shelves.shelf(shelf.uuid)?.bookUUIDs.contains(book.uuid) == true },
                set: { isOn in
                    Task {
                        if let why = await app.changeShelf({ try await $0.put([book.uuid], on: isOn, shelf: shelf.uuid) }) {
                            tells(why)
                        }
                    }
                }))
        }
        if !shelves.isEmpty { Divider() }
        Button("New Shelf…", action: makes)
    }
}

/// Which shelves a book is on: a tick each, and the smart ones its rules put it
/// on. A tick counts at once, as it does in the system's own lists.
struct ShelfPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(BookRouter.self) private var router: BookRouter?
    let book: Book
    /// Says a change was refused once this has gone, where no router stands to.
    var tellsLater: (@MainActor (String) -> Void)?
    @State private var isMaking = false
    @State private var problem: String?
    @State private var presence = Presence()

    /// Whether this is still up. A tick is refused when the server is asked, and
    /// the sheet can be shut by then: the page it was opened from says so.
    @MainActor private final class Presence { var isGone = false }

    private func tell(_ why: String) {
        if !presence.isGone {
            problem = why
        } else if let tellsLater {
            tellsLater(why)
        } else {
            router?.alert = BookAlert(title: "That didn’t work", message: why)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach((app.shelves.shelves ?? []).filter { !$0.isSmart }) { shelf in
                        let isOn = shelf.bookUUIDs.contains(book.uuid)
                        Button {
                            Task {
                                if let why = await app.changeShelf({
                                    try await $0.put([book.uuid], on: !isOn, shelf: shelf.uuid)
                                }) { tell(why) }
                            }
                        } label: {
                            ShelfRow(shelf: shelf, caption: BookCount.words(shelf.bookUUIDs.count)) { TickMark(isOn: isOn) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .accessibilityIdentifier("shelves.row.\(shelf.name)")
                    }
                    Button { isMaking = true } label: {
                        HStack(spacing: Metrics.spacing12) {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .background(Palette.Band.provider.badge.color, in: Circle())
                            Text("New shelf…").font(Typography.body.weight(.semibold))
                        }
                        .foregroundStyle(Palette.tangerineText.color)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("shelves.new")
                } header: {
                    Text("Your shelves").overlineStyle()
                }
                .paperRowBackground()
                let smart = app.shelves.shelves(holding: book.uuid).filter(\.isSmart)
                if !smart.isEmpty {
                    Section {
                        ForEach(smart) { shelf in
                            NavigationLink { ShelfPage(uuid: shelf.uuid) } label: {
                                ShelfRow(shelf: shelf, caption: "This book matches its rules") { EmptyView() }
                            }
                        }
                    } header: {
                        Text("Smart shelves").overlineStyle()
                    }
                    .paperRowBackground()
                }
            }
            .paperListBackground()
            .navigationTitle("Edit shelves")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .accessibilityIdentifier("screen.editShelves")
        }
        .presentationBackground(Palette.paper)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .macSheetSize()
        .task(id: app.shelves.revision) { await app.shelves.findSmartShelves(holding: book) }
        .sheet(isPresented: $isMaking) { NewShelfSheet(book: book) }
        .onAppear { presence.isGone = false }
        .onDisappear { presence.isGone = true }
        .tells($problem)
    }
}

/// "6 books".
enum BookCount {
    static func words(_ count: Int) -> String { count == 1 ? "1 book" : "\(count) books" }
}

/// A shelf in a list: its mark, its name, a line about it.
struct ShelfRow<Trailing: View>: View {
    let shelf: Shelf
    var caption: String?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: Metrics.spacing12) {
            ShelfMark(shelf: shelf, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(shelf.name).font(Typography.body).foregroundStyle(Palette.ink)
                if let caption {
                    Text(caption).font(Typography.footnote).foregroundStyle(Palette.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            trailing
        }
        .contentShape(Rectangle())
    }
}

/// Chosen, or not: a filled circle with a tick, or an empty one.
struct TickMark: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22))
            .symbolRenderingMode(.palette)
            .foregroundStyle(isOn ? Color.white : Palette.outline.color, Palette.tangerineButton.color)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Says what the server would not do, in an alert.
    func tells(_ problem: Binding<String?>, title: String = "That didn’t work") -> some View {
        alert(title, isPresented: Binding(
            get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } },
        ), presenting: problem.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0) }
    }
}

// MARK: - A new shelf

/// Names a shelf and says which kind it is, then goes on to fill it.
struct NewShelfSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// The book it is being made for, which goes straight on it.
    var book: Book?
    /// Told of the shelf made, for a screen that goes to it.
    var made: (Shelf) -> Void = { _ in }

    @State private var name = ""
    @State private var isSmart = false
    @State private var path: [ShelfStep] = []
    @State private var draft = ShelfRulesDraft(Shelf(uuid: "", name: "", filter: .group(.init())))
    @State private var chosen: Set<String> = []
    @State private var isSaving = false
    @State private var problem: String?
    @FocusState private var isNaming: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTaken: Bool { app.shelves.isTaken(trimmed) }
    /// With a book to go on it, a shelf the reader fills is finished here.
    private var isLastStep: Bool { book != nil && !isSmart }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Name"))
                        .font(Typography.body)
                        .labelsHidden()
                        .focused($isNaming)
                        .submitLabel(.next)
                        .onSubmit(goOn)
                        .accessibilityIdentifier("newShelf.name")
                } footer: {
                    if isTaken { Text("You already have a shelf called “\(trimmed)”.").font(Typography.footnote) }
                }
                .paperRowBackground()
                Section {
                    kind("Choose the books myself", "You add them and take them off.", symbol: "books.vertical", smart: false)
                    kind("Fill it with rules", "Books come and go as they match.", symbol: "line.3.horizontal.decrease", smart: true)
                }
                .paperRowBackground()
            }
            .formStyle(.grouped)
            .paperListBackground()
            .navigationTitle("New shelf")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isLastStep ? "Create" : "Next", action: goOn)
                        .disabled(trimmed.isEmpty || isTaken || isSaving)
                        .accessibilityIdentifier("newShelf.next")
                }
            }
            .navigationDestination(for: ShelfStep.self) { step in
                switch step {
                case .books:
                    BookChooser(title: trimmed, before: [], isOn: { chosen.contains($0) }) { uuid, isOn in
                        if isOn { chosen.insert(uuid) } else { chosen.remove(uuid) }
                    } done: {
                        create()
                    }
                    .disabled(isSaving)
                case .rules:
                    ShelfRulesForm(draft: draft, path: $path, isNew: true) { shelf in
                        made(shelf)
                        dismiss()
                    }
                default: ShelfStepView(step: step, draft: draft, path: $path)
                }
            }
            .accessibilityIdentifier("screen.newShelf")
        }
        .presentationBackground(Palette.paper)
        .macSheetSize(minWidth: 620, idealWidth: 680)
        .interactiveDismissDisabled(!chosen.isEmpty || path.first == .rules)
        .onAppear { isNaming = true }
        .tells($problem, title: "The shelf wasn’t made")
    }

    private func kind(_ title: String, _ caption: String, symbol: String, smart: Bool) -> some View {
        Button { isSmart = smart } label: {
            HStack(spacing: Metrics.spacing12) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(Palette.surfaceRaised, in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Typography.body).foregroundStyle(Palette.ink)
                    Text(caption).font(Typography.footnote).foregroundStyle(Palette.inkSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                Image(systemName: isSmart == smart ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isSmart == smart ? Palette.tangerineButton.color : Palette.outline.color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSmart == smart ? .isSelected : [])
    }

    private func goOn() {
        guard !trimmed.isEmpty, !isTaken, !isSaving else { return }
        if isLastStep {
            chosen = book.map { [$0.uuid] } ?? []
            create()
        } else {
            if isSmart { draft.open(app, named: trimmed) }
            path = [isSmart ? .rules : .books]
        }
    }

    private func create() {
        isSaving = true
        // In the library's order, which is the one they were chosen from.
        let books = app.books.map(\.uuid).filter(chosen.contains)
        Task {
            problem = await app.changeShelf { shelves in
                let shelf = try await shelves.create(named: trimmed, books: books)
                made(shelf)
                dismiss()
            }
            isSaving = false
        }
    }
}

/// The library as a list with a tick on each book: what goes on a shelf.
struct BookChooser: View {
    @Environment(AppModel.self) private var app
    let title: String
    /// What was on the shelf as this opened, listed first. It stays so while the
    /// reader ticks: a row that jumped to the other list would be lost.
    let before: [String]
    let isOn: (String) -> Bool
    let set: (String, Bool) -> Void
    let done: () -> Void
    @State private var query = ""
    @State private var rest: [Book] = []

    var body: some View {
        let on = found(before.compactMap { app.bookByUUID[$0] }), rest = found(rest)
        List {
            if !on.isEmpty {
                Section { ForEach(on) { row($0) } } header: { Text("On this shelf").overlineStyle() }
                    .paperRowBackground()
            }
            if !rest.isEmpty {
                Section { ForEach(rest) { row($0) } } header: {
                    if !before.isEmpty { Text("Everything else").overlineStyle() }
                }
                .paperRowBackground()
            }
        }
        .paperListBackground()
        .overlay {
            if on.isEmpty, rest.isEmpty, !query.isEmpty { ContentUnavailableView.search(text: query) }
        }
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search your library")
        .navigationBarTitleDisplayMode(.inline)
        #else
        .searchable(text: $query, prompt: "Search your library")
        #endif
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: done).accessibilityIdentifier("chooseBooks.done")
            }
        }
        .onAppear {
            guard rest.isEmpty else { return }
            let before = Set(before)
            self.rest = app.books.filter { !before.contains($0.uuid) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        .accessibilityIdentifier("screen.chooseBooks")
    }

    private func found(_ books: [Book]) -> [Book] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return books }
        return books.filter { $0.title.localizedStandardContains(query) || $0.byline.localizedStandardContains(query) }
    }

    private func row(_ book: Book) -> some View {
        let isOn = isOn(book.uuid)
        return Button { set(book.uuid, !isOn) } label: {
            HStack(spacing: Metrics.spacing12) {
                CoverImage(book: book, session: app.session, cornerRadius: 3).frame(width: 34)
                    // Until there is a cover it draws a letter, which was read
                    // out before the title.
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(book.title).font(Typography.body).foregroundStyle(Palette.ink).lineLimit(2)
                    Text(book.byline).font(Typography.footnote).foregroundStyle(Palette.inkSecondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                TickMark(isOn: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("chooseBooks.row.\(book.title)")
    }
}

// MARK: - A shelf's page

/// The books on one of the reader's shelves.
struct ShelfPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let uuid: String
    /// Its page on the Mac is a place in the sidebar, which goes somewhere else
    /// when the shelf goes. Elsewhere the page is popped.
    var closes: (() -> Void)?
    @State private var sheet: Sheet?
    @State private var couldNotLoad = false
    @State private var isRenaming = false
    @State private var isDeleting = false
    @State private var newName = ""
    @State private var problem: String?

    private enum Sheet: Identifiable {
        case books([String])
        case rules(Shelf)
        var id: Int {
            switch self {
            case .books: 0
            case .rules: 1
            }
        }
    }

    private var shelf: Shelf? { app.shelves.shelf(uuid) }

    var body: some View {
        let books = shelf.map { app.shelves.bookUUIDs(on: $0).compactMap { app.bookByUUID[$0] } } ?? []
        ScrollView {
            if let shelf {
                VStack(alignment: .leading, spacing: Metrics.spacing16) {
                    header(shelf)
                    // What a smart shelf holds is the server's to say, and may not
                    // be known yet. That is not a shelf nothing matches.
                    let isPartial = shelf.isSmart
                        && app.shelves.count(of: shelf).map { app.shelves.bookUUIDs(on: shelf).count < $0 } ?? true
                    if books.isEmpty, !isPartial { empty(shelf) } else {
                        if !books.isEmpty { BookGrid(books: books, session: app.session) }
                        if isPartial {
                            if couldNotLoad {
                                Text("\(books.isEmpty ? "Its books" : "The rest") will show when your server can be reached.")
                                    .font(Typography.footnote)
                                    .foregroundStyle(Palette.inkSecondary)
                            } else {
                                ProgressView().frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("content.shelf")
                .padding(Metrics.screenMargin)
            } else {
                PalettePlaceholder(
                    symbol: "books.vertical", title: "Shelf unavailable",
                    message: "It may have been deleted on another device.",
                )
                .containerRelativeFrame([.horizontal, .vertical])
            }
        }
        .accessibilityIdentifier("screen.shelf")
        .background(Palette.paper)
        .navigationTitle(shelf?.name ?? "Shelf")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let shelf, app.canChangeThings {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Shelf options", systemImage: "ellipsis") { options(shelf) }
                        .accessibilityIdentifier("shelf.options")
                }
            }
        }
        #endif
        .refreshable {
            await app.refreshLibrary()
            await load()
        }
        .task(id: app.shelves.revision) { await load() }
        .bookRoutes(place: .userShelf(uuid, isSmart: shelf?.isSmart == true))
        .libraryPageToolbar()
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case let .books(before): chooser(before)
            case let .rules(shelf): ShelfRulesSheet(shelf: shelf) { self.sheet = nil }
            }
        }
        .alert("Rename shelf", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Rename") { rename() }
                .disabled(trimmed.isEmpty || app.shelves.isTaken(trimmed, except: uuid))
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete “\(shelf?.name ?? "this shelf")”?", isPresented: $isDeleting, titleVisibility: .visible,
        ) {
            Button("Delete shelf", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The books on it stay in your library.")
        }
        .tells($problem)
    }

    private var trimmed: String { newName.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// How many, and where they come from.
    @ViewBuilder
    private func header(_ shelf: Shelf) -> some View {
        let count = app.shelves.count(of: shelf)
        HStack(alignment: .center, spacing: Metrics.spacing8) {
            ShelfMark(shelf: shelf)
            Text(Self.summary(count: count, isSmart: shelf.isSmart))
                .font(Typography.footnote)
                .foregroundStyle(Palette.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if app.canChangeThings {
                #if os(macOS)
                Button(shelf.isSmart ? "Edit Rules…" : "Choose Books…") { edit(shelf) }
                Menu("Shelf options", systemImage: "ellipsis.circle") { options(shelf) }
                    .labelStyle(.iconOnly)
                    .menuStyle(.button)
                    .fixedSize()
                #else
                if shelf.isSmart {
                    HeadingButton(title: "Edit rules") { edit(shelf) }.accessibilityIdentifier("shelf.editRules")
                }
                #endif
            }
        }
    }

    nonisolated static func summary(count: Int?, isSmart: Bool) -> String {
        guard let count else { return isSmart ? "Books that match your rules" : "" }
        guard isSmart else { return count == 1 ? "1 book" : "\(count) books" }
        return count == 1 ? "1 book that matches your rules" : "\(count) books that match your rules"
    }

    @ViewBuilder
    private func options(_ shelf: Shelf) -> some View {
        Button(shelf.isSmart ? "Edit rules…" : "Choose books…",
               systemImage: shelf.isSmart ? "line.3.horizontal.decrease" : "checkmark.circle") { edit(shelf) }
        Button("Rename…", systemImage: "pencil") {
            newName = shelf.name
            isRenaming = true
        }
        Divider()
        Button("Delete shelf…", systemImage: "trash", role: .destructive) { isDeleting = true }
    }

    private func edit(_ shelf: Shelf) {
        sheet = shelf.isSmart ? .rules(shelf) : .books(shelf.bookUUIDs)
    }

    private func empty(_ shelf: Shelf) -> some View {
        PalettePlaceholder(
            symbol: ShelfIcon.symbol(for: shelf),
            title: shelf.isSmart ? "No books match" : "Nothing on this shelf yet",
            message: shelf.isSmart
                ? "Books appear here when they match your rules." : "Add books here, or from a book’s own page.",
            actionTitle: app.canChangeThings ? (shelf.isSmart ? "Edit rules" : "Choose books…") : nil,
            action: { edit(shelf) })
    }

    private func chooser(_ before: [String]) -> some View {
        NavigationStack {
            BookChooser(
                title: shelf?.name ?? "", before: before,
                isOn: { app.shelves.shelf(uuid)?.bookUUIDs.contains($0) == true },
            ) { book, isOn in
                Task { problem = await app.changeShelf { try await $0.put([book], on: isOn, shelf: uuid) } ?? problem }
            } done: {
                sheet = nil
            }
        }
        .presentationBackground(Palette.paper)
        .macSheetSize()
        .tells($problem)
    }

    private func load() async {
        guard let shelf else { return }
        do {
            try await app.shelves.load(shelf)
            couldNotLoad = false
        } catch is CancellationError {
        } catch {
            couldNotLoad = true
        }
    }

    private func rename() {
        let name = trimmed
        guard !name.isEmpty else { return }
        Task { problem = await app.changeShelf { try await $0.rename(uuid, to: name) } }
    }

    private func delete() {
        Task {
            problem = await app.changeShelf {
                try await $0.delete(uuid)
                if let closes { closes() } else { dismiss() }
            }
        }
    }
}

// MARK: - In Browse

/// The reader's shelves as stacked-cover tiles, with a "See all" to the full
/// list.
struct ShelvesRail: View {
    let shelves: [Shelf]

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Shelves").overlineStyle()
                Spacer()
                NavigationLink { ShelvesListView() } label: {
                    Text("See all")
                        .font(Typography.caption.weight(.semibold))
                        .foregroundStyle(Palette.tangerinePressed)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("See all shelves")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Metrics.spacing12) {
                    ForEach(shelves) { ShelfTile(shelf: $0) }
                }
                .padding(.top, Metrics.spacing4)
            }
            .scrollClipDisabled()
            .padding(.horizontal, -Metrics.screenMargin)
            .contentMargins(.horizontal, Metrics.screenMargin, for: .scrollContent)
            .accessibilityIdentifier("rail.shelves")
        }
    }
}

/// One shelf: its first two covers fanned, a count, its name.
struct ShelfTile: View {
    @Environment(AppModel.self) private var app
    let shelf: Shelf

    private static let width: CGFloat = 104
    private static let coverWidth: CGFloat = 60

    var body: some View {
        let count = app.shelves.count(of: shelf)
        NavigationLink { ShelfPage(uuid: shelf.uuid) } label: {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                covers(count)
                HStack(alignment: .top, spacing: Metrics.spacing4) {
                    ShelfMark(shelf: shelf, size: 16)
                    Text(shelf.name)
                        .font(Typography.serif(13, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(width: Self.width, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel([shelf.name, count.map(BookCount.words)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("cell.shelf.\(shelf.uuid)")
    }

    private func covers(_ count: Int?) -> some View {
        let books = app.shelves.bookUUIDs(on: shelf).prefix(4).compactMap { app.bookByUUID[$0] }
        let height = Self.coverWidth / Metrics.coverAspect
        return ZStack(alignment: .topLeading) {
            if let back = books.dropFirst().first {
                CoverImage(book: back, session: app.session)
                    .frame(width: Self.coverWidth)
                    .rotationEffect(.degrees(-4))
                    .offset(y: 6)
            }
            if let front = books.first {
                CoverImage(book: front, session: app.session)
                    .frame(width: Self.coverWidth)
                    .offset(x: 22)
            } else {
                RoundedRectangle(cornerRadius: Metrics.radiusSmall)
                    .strokeBorder(Palette.borderStrong, style: .init(lineWidth: 1, dash: [4, 3]))
                    .frame(width: Self.coverWidth, height: height)
                    .offset(x: 22)
            }
        }
        .frame(width: Self.width, height: height + 6, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {
            if let count { NumberBadge("\(count)") }
        }
    }
}

/// Every shelf, as tiles, and the way to make another.
struct ShelvesListView: View {
    @Environment(AppModel.self) private var app
    @State private var isMaking = false
    /// The shelf just made, and then its page, once the sheet it was made in has gone.
    @State private var made: String?
    @State private var opened: String?

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 140), spacing: Metrics.spacing16)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: Metrics.spacing24) {
                ForEach(app.shelves.shelves ?? []) { shelf in
                    ShelfTile(shelf: shelf).frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .padding(Metrics.screenMargin)
        }
        .background(Palette.paper)
        .navigationTitle("Shelves")
        .toolbar {
            if app.canChangeThings {
                ToolbarItem(placement: .primaryAction) {
                    Button("New shelf", systemImage: "plus") { isMaking = true }
                }
            }
        }
        .refreshable { await app.refreshLibrary() }
        .accessibilityIdentifier("screen.shelves")
        .sheet(isPresented: $isMaking, onDismiss: {
            opened = made
            made = nil
        }) {
            NewShelfSheet { made = $0.uuid }
        }
        .navigationDestination(item: $opened) { ShelfPage(uuid: $0) }
        // As `BookRoutes` takes down what it pushed: this page is in no path.
        .onChange(of: app.pendingBook) { _, pending in
            if BookRouter.dropsPushedPage(for: pending?.uuid, visibleReader: app.visibleReaderUUID) { opened = nil }
        }
    }
}
#endif
