import IssaCore
import IssaUI
import IssaWatchCore
import SwiftUI

/// Settings' row for the Apple Watch: "Watch Settings", and at its right
/// whether the Watch is signed in.
///
/// A section of its own that is there only when an Apple Watch with Issa
/// Reader on it is found. Without one it draws nothing, and Settings looks as
/// it always has; on an iPad, which pairs with no Watch, it never draws.
/// It reads the bridge for itself, so the row comes and goes as the Watch is
/// paired or the app installed, with Settings open or not.
struct WatchSettingsSection: View {
    var body: some View {
        if let watch = AppServices.shared.watch, watch.isWatchFound {
            Section {
                NavigationLink {
                    WatchSettingsScreen(watch: watch)
                } label: {
                    HStack(spacing: Metrics.spacing8) {
                        Label {
                            Text(PhoneWatchCopy.settingsRow)
                        } icon: {
                            Image(systemName: "applewatch")
                                .foregroundStyle(WatchPageColors.accent)
                        }
                        .labelStyle(.gapped)
                        Spacer(minLength: Metrics.spacing8)
                        if let value = watch.settingsPage.rowValue {
                            Text(value).foregroundStyle(Palette.inkSecondary)
                        }
                    }
                }
                .accessibilityIdentifier("settings.watch")
            }
            .paperRowBackground()
        }
    }
}

/// The iPhone's Watch Settings page: what is on the Watch, what it keeps,
/// how it plays, and whose library it is signed in to.
///
/// The same choices are on the Watch's own Settings screen. A change here is
/// stamped as the iPhone's and sent in its context; a change there arrives in
/// the Watch's and is merged, setting by setting (`WatchSettings`). The page
/// only reads the bridge and asks things of it.
struct WatchSettingsScreen: View {
    let watch: WatchCompanion
    @Environment(AppModel.self) private var app

    var body: some View {
        let page = watch.settingsPage
        let settings = watch.state.settings
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(page)
                onWatch(page)
                downloads(settings)
                listening(settings)
                continuing
                account(page)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(WatchPageColors.ground)
        .navigationTitle(PhoneWatchCopy.settingsRow)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.watchSettings")
        #if ISSA_UITEST_FIXTURE
        .overlay(alignment: .topLeading) { WatchCommandProbe() }
        #endif
        // What was last known is on the page already. A Watch within reach is
        // asked what is on it now, and the page follows when it answers.
        .task { await watch.bridge.refreshStatus() }
    }

    // MARK: - Sections

    @ViewBuilder
    private func onWatch(_ page: WatchSettingsPage) -> some View {
        WatchSectionTitle(title: PhoneWatchCopy.onWatchHeader)
        WatchGroup {
            storage(page)
            ForEach(page.books) { bookRow($0) }
            NavigationLink {
                WatchAddBooksScreen(watch: watch)
            } label: {
                HStack(spacing: 8) {
                    Text(PhoneWatchCopy.addBooks)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(WatchPageColors.accent)
                .watchRow()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("watch.addBooks")
        }
        WatchFootnote(text: PhoneWatchCopy.onWatchNote)
    }

    @ViewBuilder
    private func downloads(_ settings: WatchSettings) -> some View {
        let keepAtMost = settings.keepAtMostBytes.value
        WatchSectionTitle(title: PhoneWatchCopy.downloadsHeader)
        WatchGroup {
            WatchSwitchRow(
                title: PhoneWatchCopy.keepCurrent, identifier: "watch.keepCurrent",
                isOn: setting(\.keepCurrentBook))
            WatchSwitchRow(
                title: PhoneWatchCopy.removeFinished, identifier: "watch.removeFinished",
                isOn: setting(\.clearFinished))
            NavigationLink {
                WatchChoiceScreen(
                    title: PhoneWatchCopy.keepAtMost,
                    choices: WatchKeepAtMost.choices(including: keepAtMost),
                    name: { WatchKeepAtMost.title($0) },
                    selection: keepAtMost,
                    choose: { setKeepAtMost($0) })
            } label: {
                valueRow(PhoneWatchCopy.keepAtMost, WatchKeepAtMost.title(keepAtMost), symbol: "chevron.right")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("watch.keepAtMost")
        }
        WatchFootnote(text: PhoneWatchCopy.downloadsNote)
    }

    @ViewBuilder
    private func listening(_ settings: WatchSettings) -> some View {
        WatchSectionTitle(title: PhoneWatchCopy.listeningHeader)
        WatchGroup {
            choiceRow(
                PhoneWatchCopy.speaker, identifier: "watch.speaker",
                choices: WatchSettings.SpeakerPolicy.allCases, name: { PhoneWatchCopy.title($0) },
                selection: settings.speakerPolicy.value, choose: { setSpeaker($0) })
            choiceRow(
                PhoneWatchCopy.doubleTap, identifier: "watch.doubleTap",
                choices: WatchSettings.ButtonAction.allCases, name: { PhoneWatchCopy.title($0) },
                selection: settings.doubleTap.value, choose: { setDoubleTap($0) })
            choiceRow(
                PhoneWatchCopy.actionButton, identifier: "watch.actionButton",
                choices: WatchSettings.ButtonAction.allCases, name: { PhoneWatchCopy.title($0) },
                selection: settings.actionButton.value, choose: { setActionButton($0) })
        }
        WatchFootnote(text: PhoneWatchCopy.listeningNote)
    }

    @ViewBuilder
    private var continuing: some View {
        WatchSectionTitle(title: PhoneWatchCopy.continuingHeader)
        WatchGroup {
            WatchSwitchRow(
                title: PhoneWatchCopy.offerContinue, identifier: "watch.offerContinue",
                isOn: setting(\.offerContinueOnPhone))
        }
        WatchFootnote(text: PhoneWatchCopy.continuingNote)
    }

    @ViewBuilder
    private func account(_ page: WatchSettingsPage) -> some View {
        WatchSectionTitle(title: PhoneWatchCopy.accountHeader)
        WatchGroup {
            HStack(spacing: 8) {
                Text(PhoneWatchCopy.accountRow)
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(page.account).foregroundStyle(Palette.inkSecondary)
            }
            .watchRow()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("watch.account")
            if page.offersSignOut {
                Button {
                    watch.bridge.signOutWatch()
                } label: {
                    Text(PhoneWatchCopy.signOutWatch)
                        .foregroundStyle(WatchPageColors.destructive)
                        .watchRow()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("watch.signOut")
            }
        }
        WatchFootnote(text: PhoneWatchCopy.accountNote)
    }

    // MARK: - Changes, each stamped as the iPhone's

    private func setKeepAtMost(_ bytes: Int64) {
        watch.bridge.changeSettings { $0.set(\.keepAtMostBytes, to: bytes, at: $1, on: .phone) }
    }

    private func setSpeaker(_ policy: WatchSettings.SpeakerPolicy) {
        watch.bridge.changeSettings { $0.set(\.speakerPolicy, to: policy, at: $1, on: .phone) }
    }

    private func setDoubleTap(_ action: WatchSettings.ButtonAction) {
        watch.bridge.changeSettings { $0.set(\.doubleTap, to: action, at: $1, on: .phone) }
    }

    private func setActionButton(_ action: WatchSettings.ButtonAction) {
        watch.bridge.changeSettings { $0.set(\.actionButton, to: action, at: $1, on: .phone) }
    }

    // MARK: - Header

    private func header(_ page: WatchSettingsPage) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "applewatch")
                .font(.system(size: 26))
                .foregroundStyle(WatchPageColors.accent)
                .frame(width: 48, height: 48)
                .background(WatchPageColors.barTrack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(PhoneWatchCopy.headerTitle)
                    .font(.headline)
                    .foregroundStyle(Palette.ink)
                Text(page.headerSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(WatchPageMetrics.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WatchPageColors.group,
            in: RoundedRectangle(cornerRadius: WatchPageMetrics.groupRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("watch.header")
    }

    // MARK: - On your Watch

    /// The bar, and under it what it measures: the books, against "Keep at
    /// most". Never the Watch's free space, which is not sent to the iPhone.
    private func storage(_ page: WatchSettingsPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                Capsule()
                    .fill(WatchPageColors.barTrack)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(WatchPageColors.accent)
                            .frame(width: proxy.size.width * page.storageFraction)
                    }
            }
            .frame(height: WatchPageMetrics.barHeight)
            .accessibilityHidden(true)
            Text(page.storage)
                .font(.subheadline)
                .foregroundStyle(Palette.inkSecondary)
        }
        .padding(.horizontal, WatchPageMetrics.rowInset)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("watch.storage")
    }

    private func bookRow(_ row: WatchSettingsPage.BookRow) -> some View {
        HStack(spacing: 12) {
            Group {
                if let book = watch.book(row.id) {
                    CoverImage(book: book, session: app.session, localPixels: 120)
                } else {
                    WatchCoverPlaceholder()
                }
            }
            .frame(width: WatchPageMetrics.coverWidth)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                if !row.detail.isEmpty {
                    Text(row.detail)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                }
                if let warning = row.warning {
                    Text(warning)
                        .font(.footnote)
                        .foregroundStyle(Palette.alert)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            // By the row's own book, taken here and not looked up when
            // pressed: a row's button acts on its row.
            Button(PhoneWatchCopy.remove) { watch.bridge.remove(row.id) }
                .buttonStyle(.plain)
                .foregroundStyle(WatchPageColors.destructive)
                .frame(minWidth: 44, minHeight: WatchPageMetrics.rowHeight)
                .contentShape(Rectangle())
                .accessibilityLabel("\(PhoneWatchCopy.remove) \(row.title)")
                .accessibilityIdentifier("watch.remove.\(row.id)")
        }
        .watchRow()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.book.\(row.id)")
    }

    // MARK: - Rows

    private func setting(_ field: WritableKeyPath<WatchSettings, WatchSettings.Field<Bool>>) -> Binding<Bool> {
        Binding(
            get: { watch.state.settings[keyPath: field].value },
            set: { value in watch.bridge.changeSettings { $0.set(field, to: value, at: $1, on: .phone) } })
    }

    private func valueRow(_ title: String, _ value: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).foregroundStyle(Palette.inkSecondary)
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.inkTertiary)
                .accessibilityHidden(true)
        }
        .watchRow()
    }

    /// A row whose value is one of a few: pressed, it offers them where it
    /// stands, the one in force ticked.
    private func choiceRow<Value: Hashable>(
        _ title: String, identifier: String, choices: [Value], name: @escaping (Value) -> String,
        selection: Value, choose: @escaping @MainActor (Value) -> Void,
    ) -> some View {
        Menu {
            Picker(title, selection: Binding(get: { selection }, set: choose)) {
                ForEach(choices, id: \.self) { Text(name($0)).tag($0) }
            }
        } label: {
            valueRow(title, name(selection), symbol: "chevron.up.chevron.down")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// The choices behind a row with a chevron: a page of its own, the one in
/// force ticked. Choosing goes back.
struct WatchChoiceScreen<Value: Hashable>: View {
    let title: String
    let choices: [Value]
    let name: (Value) -> String
    let selection: Value
    let choose: (Value) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            WatchGroup {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        choose(choice)
                        dismiss()
                    } label: {
                        HStack {
                            Text(name(choice))
                                .foregroundStyle(Palette.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if choice == selection {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(WatchPageColors.accent)
                                    .accessibilityLabel("Selected")
                            }
                        }
                        .watchRow()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .background(WatchPageColors.ground)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.watchChoice")
    }
}
