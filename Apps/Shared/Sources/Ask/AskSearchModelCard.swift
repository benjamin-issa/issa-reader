#if !os(tvOS)
import IssaAsk
import IssaUI
import SwiftUI

/// The optional on-device search model, as a card under "Better answers".
///
/// Every state of the download is drawn here: not installed (with why it is
/// recommended), waiting for Wi-Fi, downloading, indexing a book, ready (with
/// why it is here: since 1.12.1 it can arrive without the reader tapping
/// anything), and failed. The actions are the coordinator's own — download,
/// cancel, remove — so the card decides nothing about the model; it only
/// shows where it stands.
///
/// Deleting the ~307 MB download asks first, matching `SettingsView`'s rule
/// for expensive downloads, and says what removing it means.
struct AskSearchModelCard: View {
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(PlaybackSettings.self) private var settings
    @State private var confirmingRemoval = false

    static var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: CoreMLEmbeddingModel.totalDownloadBytes, countStyle: .file)
    }

    static var facts: [AskFact] {
        [
            AskFact(symbol: "magnifyingglass", text: AskAICopy.searchFactPassages),
            AskFact(symbol: "lock", text: AskAICopy.searchFactLeaves),
            AskFact(symbol: "creditcard", text: AskAICopy.searchFactTokens),
        ]
    }

    var body: some View {
        let state = coordinator.embeddingModelState
        VStack(alignment: .leading, spacing: 12) {
            header(state)
            switch state {
            case .notInstalled where settings.askSearchModelWaiting:
                // Waiting for Wi-Fi: the reader chose to wait, or a download
                // the app started stopped. Download is still theirs to tap.
                Label(AskAICopy.searchWaiting, systemImage: "wifi")
                    .foregroundStyle(Palette.ink)
                    .accessibilityIdentifier("settings.ask.searchModel.waiting")
                factList
                downloadRow
            case .notInstalled:
                factList
                downloadRow
            case let .downloading(progress):
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Text(AskAICopy.searchDownloading)
                            .foregroundStyle(Palette.ink)
                        Spacer(minLength: 0)
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.subheadline)
                            .foregroundStyle(Palette.inkSecondary)
                            .monospacedDigit()
                        Button(AskAICopy.cancel) { coordinator.cancelEmbeddingModelDownload() }
                            .buttonStyle(AskTextButtonStyle())
                            .accessibilityIdentifier("settings.ask.searchModel.cancel")
                    }
                    ProgressView(value: progress)
                        .tint(Palette.tangerine)
                }
                // A container, so its buttons keep their own identifiers: an
                // identifier on a plain stack is stamped on every child.
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.ask.searchModel.downloading")
            case .ready where !coordinator.indexingBooks.isEmpty:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(AskAICopy.searchIndexing)
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.ask.searchModel.indexing")
            case .ready:
                // Why 307 MB is here (1.12.1), where it is used: hardware it
                // is not used on never downloads it by itself.
                if coordinator.isEmbeddingModelHardwareSupported {
                    Text(AskAICopy.searchReadyWhy)
                        .font(.subheadline)
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.ask.searchModel.why")
                }
                factList
                HStack {
                    if coordinator.isEmbeddingModelHardwareSupported {
                        Label(AskAICopy.searchReady, systemImage: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Palette.Band.device.ink.color)
                    } else {
                        Text(AskAICopy.searchNotUsed)
                            .foregroundStyle(Palette.inkSecondary)
                    }
                    Spacer(minLength: 12)
                    Button(AskAICopy.searchRemove, role: .destructive) { confirmingRemoval = true }
                        .buttonStyle(AskTextButtonStyle(color: Palette.alert))
                        .accessibilityIdentifier("settings.ask.searchModel.remove")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.ask.searchModel.ready")
            case let .failed(reason):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(AskAICopy.searchFailed)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                        Spacer(minLength: 12)
                        Button(AskAICopy.searchTryAgain) { coordinator.downloadEmbeddingModel() }
                            .buttonStyle(AskTextButtonStyle())
                            .accessibilityIdentifier("settings.ask.searchModel.retry")
                    }
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.ask.searchModel.failed")
            }
        }
        .askCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.ask.searchModel")
        .confirmationDialog(AskAICopy.searchRemoveTitle, isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button(AskAICopy.searchRemoveConfirm(Self.formattedSize), role: .destructive) {
                coordinator.removeEmbeddingModel()
            }
            .accessibilityIdentifier("settings.ask.searchModel.remove.confirm")
            Button(AskAICopy.cancel, role: .cancel) {}
        } message: {
            Text(AskAICopy.searchRemoveBody(Self.formattedSize))
        }
    }

    private func header(_ state: EmbeddingModelState) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AskIconCircle(symbol: "magnifyingglass", tone: Palette.Band.neutral)
            VStack(alignment: .leading, spacing: 2) {
                Text(AskAICopy.searchTitle)
                    .font(.headline)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(state == .notInstalled ? AskAICopy.searchSubtitle(Self.formattedSize) : Self.formattedSize)
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if state == .notInstalled {
                AskChip(symbol: "sparkle", title: AskAICopy.searchRecommended, tone: Palette.Band.neutral)
            }
        }
    }

    /// Download, and how it works: while the model is not here.
    private var downloadRow: some View {
        HStack(spacing: 12) {
            Button {
                coordinator.downloadEmbeddingModel()
            } label: {
                Label(AskAICopy.searchDownload(Self.formattedSize), systemImage: "arrow.down.to.line")
            }
            .buttonStyle(AskPrimaryButtonStyle(fullWidth: false))
            .accessibilityIdentifier("settings.ask.searchModel.download")
            Spacer(minLength: 0)
            NavigationLink {
                AskSearchModelPage().settingsPage()
            } label: {
                Text(AskAICopy.searchHowItWorks)
            }
            .buttonStyle(AskTextButtonStyle())
            .accessibilityIdentifier("settings.ask.searchModel.howItWorks")
        }
    }

    private var factList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Self.facts, id: \.self) { AskFactRow(fact: $0) }
        }
    }
}

/// How the search model works (23): what it does, why it is recommended, that
/// it changes nothing about what leaves the device, and where it comes from.
struct AskSearchModelPage: View {
    @Environment(AskCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    AskIconCircle(symbol: "magnifyingglass", tone: Palette.Band.neutral, size: 64)
                    Text(AskAICopy.searchTitle)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Palette.ink)
                    AskChip(symbol: "sparkle", title: AskAICopy.searchRecommended, tone: Palette.Band.neutral)
                }
                VStack(alignment: .leading, spacing: 12) {
                    AskFactRow(fact: AskFact(symbol: "magnifyingglass", text: AskAICopy.searchPage1), font: .body)
                    AskFactRow(fact: AskFact(symbol: "sparkles", text: AskAICopy.searchPage2), font: .body)
                    AskFactRow(fact: AskFact(symbol: "lock", text: AskAICopy.searchPage3), font: .body)
                    AskFactRow(fact: AskFact(symbol: "creditcard", text: AskAICopy.searchPage4), font: .body)
                }
                VStack(spacing: 0) {
                    HStack {
                        Text(AskAICopy.searchPageSize).foregroundStyle(Palette.ink)
                        Spacer()
                        Text(AskSearchModelCard.formattedSize).foregroundStyle(Palette.inkSecondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    Divider().overlay(Palette.border).padding(.leading, 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AskAICopy.searchPageSourceTitle).foregroundStyle(Palette.ink)
                        Text(AskAICopy.searchPageSource)
                            .font(.footnote)
                            .foregroundStyle(Palette.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .askRowGroup()
                if coordinator.embeddingModelState == .notInstalled {
                    Button {
                        coordinator.downloadEmbeddingModel()
                        dismiss()
                    } label: {
                        Text(AskAICopy.searchPageDownload(AskSearchModelCard.formattedSize))
                    }
                    .buttonStyle(AskPrimaryButtonStyle())
                    .accessibilityIdentifier("ask.searchModel.page.download")
                }
            }
            .padding(16)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.paper)
        .navigationTitle(AskAICopy.searchPageTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityIdentifier("screen.ask.searchModel")
    }
}
#endif
