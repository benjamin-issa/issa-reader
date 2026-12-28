import IssaPlayback
import IssaRender
import IssaUI
import SwiftUI

/// Typography, theme and read-along highlight controls, as the design lays out.
public struct ReadingSettingsView: View {
    @Environment(PlaybackSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsColumnLabels) private var columns

    @State private var customFamilies: [String] = []
    @State private var importing = false

    public init() {}

    public var body: some View {
        #if os(macOS)
        // MacSettingsView places this screen straight into its TabView — no
        // navigation container anywhere above — so the "Fonts & licences"
        // link at the bottom drew as a row and did nothing when clicked,
        // leaving the licence screens unreachable on the one platform's only
        // route to them. The stack is brought along here rather than added
        // there because iOS pushes this same screen inside the Settings tab's
        // own stack, where a second stack must not nest.
        NavigationStack { content }
        #else
        content
        #endif
    }

    private var content: some View {
        @Bindable var settings = settings
        let theme = settings.readerStyle.theme

        return SettingsList {
            SettingsSection(note: "The same control is in the reader under Aa. Page colour is one setting for every book, not a per-book choice like the type. Each page colour remembers its own highlighter for the sentence being read aloud.") {
                caption("Page colour — \(theme.title)")
                ThemePicker(selection: $settings.readerStyle.theme)

                caption("Highlighter on \(theme.title)")
                HighlighterPicker(theme: theme, selection: highlighter(for: theme))
                HighlightSample(
                    theme: theme,
                    highlight: settings.readerStyle.highlightColor,
                    fontFamily: settings.readerStyle.resolvedFamily,
                )

                // Only once this page colour has departed from its default, so
                // the row is an answer to "how do I undo this" rather than a
                // permanent piece of furniture offering to undo nothing.
                if settings.readerStyle.highlighters[theme] != nil {
                    Button("Use default for \(theme.title)") {
                        settings.readerStyle.highlighters[theme] = nil
                    }
                }
            } header: {
                Text("Highlighter")
            }
            .paperRowBackground()

            SettingsSection(note: "These are your defaults. Any book can depart from them — open it and tap Aa.") {
                // The publisher's font is a per-book choice — there is no book
                // here — so this picker offers the app's faces and any the
                // reader imported.
                TypographyControls(
                    style: $settings.readerStyle,
                    publisherFamily: nil,
                    publisherNote: nil,
                    customFamilies: customFamilies,
                    onImport: { importing = true },
                )
            } header: {
                Text("Type")
            }
            .paperRowBackground()

            SettingsSection(note: pagesNote) {
                #if !os(tvOS)
                Picker("Layout".settingsLabel(columns), selection: $settings.pageLayout) {
                    ForEach(PageLayout.availableLayouts) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
                #endif
                Picker("Page turn".settingsLabel(columns), selection: pageTurn) {
                    ForEach(PageTurnStyle.availableStyles) { style in
                        Text(style.title).tag(style)
                    }
                }
                // Shown as None and left alone underneath, so the reader's own
                // choice is still there when Reduce Motion is turned off again.
                // Nor is there anything to turn in a chapter that scrolls.
                .disabled(reduceMotion || scrolls)
                #if os(iOS)
                if showsBookTitleToggle {
                    Toggle("Show book title", isOn: $settings.showsBookTitle)
                }
                #endif
            } header: {
                Text("Pages")
            }
            .paperRowBackground()

            #if !os(tvOS)
            SettingsSection(note: "Tap a footnote to read it without leaving your page. Web links open in your browser. Look Up gives the word to Apple's dictionary.") {
                Toggle("Links and footnotes", isOn: $settings.followsLinks)
                Toggle("Look Up", isOn: $settings.showsLookUp)
            } header: {
                Text("In the text")
            }
            .paperRowBackground()
            #endif

            SettingsSection(note: "“Follow narration” keeps the spoken sentence on screen. Double-tapping a sentence starts the narration there.") {
                // The highlight's Word, Sentence and Line choice, and turning
                // pages mid-sentence, are not offered: nothing reads either, so
                // a control for them did nothing. Their stored values and the
                // way they are read back are kept as they were.
                Toggle("Follow narration", isOn: $settings.readerStyle.followNarration)
                Toggle("Double-tap a sentence to play it", isOn: $settings.readerStyle.tapToPlay)
                Picker("Progress shows".settingsLabel(columns), selection: $settings.readerStyle.progressDisplay) {
                    ForEach(ReaderStyle.ProgressDisplay.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
            } header: {
                Text("Read-along")
            }
            .paperRowBackground()

            Section {
                #if os(macOS)
                // A page of Settings' own list elsewhere.
                NavigationLink { HistorySettingsView().settingsPage() } label: {
                    Label("Sync history", systemImage: "clock.arrow.circlepath")
                }
                .accessibilityIdentifier("settings.history")
                #endif
                NavigationLink { FontLicencesView().settingsPage() } label: {
                    Label("Fonts & licences", systemImage: "textformat.alt")
                }
            }
            .paperRowBackground()
        }
        .navigationTitle("Reading")
        .task { customFamilies = CustomFonts.families() }
        #if os(iOS) || os(macOS)
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: FontImport.contentTypes,
            allowsMultipleSelection: false,
        ) { result in
            guard case let .success(urls) = result, let picked = urls.first else { return }
            // A refusal says itself, under "Add a font…" — see `FontImport`.
            if let family = FontImport.adopt(picked) {
                customFamilies = CustomFonts.families()
                // Selected straight away: importing a font and then having to
                // find it in a list is a step with no purpose. As the app's own
                // face when the file was a copy of one.
                settings.readerStyle.typeface = FontImport.typeface(for: family)
            }
        }
        #endif
    }

    private var scrolls: Bool { settings.pageLayout.availableLayout == .scroll }

    /// What the page-turn picker shows: the reader's choice, or None while
    /// Reduce Motion is deciding for them.
    private var pageTurn: Binding<PageTurnStyle> {
        Binding(
            get: { PageTurn.effectiveStyle(settings.pageTurn.availableStyle, reduceMotion: reduceMotion) },
            set: { settings.pageTurn = $0 },
        )
    }

    #if os(iOS)
    /// Whether this device can show the book's title at all.
    ///
    /// The reader draws it only in the band under the footer, and only where
    /// that band is `ReaderView.bookTitleBandMinimum` tall. An iPad's is the
    /// home indicator's twenty points, so there the switch would change
    /// nothing; it is left out rather than offered as a control that does
    /// nothing.
    static func showsBookTitleToggle(idiom: UIUserInterfaceIdiom) -> Bool {
        idiom != .pad
    }

    private var showsBookTitleToggle: Bool {
        Self.showsBookTitleToggle(idiom: UIDevice.current.userInterfaceIdiom)
    }
    #endif

    /// The Pages section's note, which says first why the picker cannot be
    /// used when it cannot — a disabled control with no reason given reads as
    /// broken. It names "Show book title" only where that switch is shown.
    private var pagesNote: String {
        #if os(iOS)
        Self.pagesNote(
            layout: settings.pageLayout, reduceMotion: reduceMotion, mentionsBookTitle: showsBookTitleToggle)
        #else
        Self.pagesNote(layout: settings.pageLayout, reduceMotion: reduceMotion, mentionsBookTitle: false)
        #endif
    }

    static func pagesNote(
        layout: PageLayout = .pages, reduceMotion: Bool, mentionsBookTitle: Bool,
    ) -> String {
        #if os(tvOS)
        let scrolling = ""
        #elseif os(macOS)
        let scrolling = "Scroll shows each chapter as one long page, with the next at the end of it. "
        #else
        let scrolling = "Scroll shows each chapter as one long page. At the end, pull up for the next. "
        #endif
        let styles = "Slide moves the next page in beside the current one. Cover slides the page away over the next. None changes the page instantly."
        let title = mentionsBookTitle
            ? " Show book title prints the title in small type under the controls at the foot of the page, wherever there is room for it."
            : ""
        guard layout.availableLayout == .pages else {
            return scrolling + "Page turn is for Pages, so it is off." + title
        }
        guard reduceMotion else { return scrolling + styles + title }
        #if os(macOS)
        let path = "System Settings › Accessibility › Display"
        #else
        let path = "Settings › Accessibility › Motion"
        #endif
        return "Reduce Motion is on, so pages change instantly. To choose how they move, turn it off in \(path). " + scrolling + styles + title
    }

    /// A quiet line naming what the control under it applies to.
    ///
    /// Both swatch rows are wordless, and stacked in one section they read as
    /// eight anonymous circles. Naming the page colour in each also states the
    /// thing the section is really about: the second row belongs to whichever
    /// paper the first row has chosen.
    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Typography.subhead)
            .foregroundStyle(Palette.inkSecondary)
    }

    /// A binding into one page colour's entry.
    ///
    /// Written out because `Binding` forwards member lookups, not subscripts,
    /// so `$settings.readerStyle.highlighters[theme]` does not compile.
    /// Assigning `nil` removes the key rather than storing an empty value,
    /// which is what keeps "this page colour has been changed" answerable as a
    /// presence test.
    private func highlighter(for theme: ReaderTheme) -> Binding<HighlighterChoice?> {
        Binding(
            get: { settings.readerStyle.highlighters[theme] },
            set: { settings.readerStyle.highlighters[theme] = $0 },
        )
    }
}
