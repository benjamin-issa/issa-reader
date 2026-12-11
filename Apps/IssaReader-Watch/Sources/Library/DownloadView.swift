import IssaWatchCore
import SwiftUI
import WatchKit

/// One book's download, from the sheet that says its size to the tick that
/// says it is ready.
///
/// One screen, redrawn as the download moves through its states, so the
/// wearer who leaves and comes back finds it wherever it has got to. Which
/// state that is comes from `DownloadPresentation`; this only draws it.
struct DownloadView: View {
    @Environment(WatchAppModel.self) private var model
    let bookID: String

    private var screenWidth: CGFloat { WKInterfaceDevice.current().screenBounds.width }
    private var title: String { model.title(of: bookID) }

    var body: some View {
        let presentation = model.presentation(for: bookID)
        Group {
            switch presentation {
            case nil:
                offer
            case let .downloading(fraction, written, total):
                downloading(fraction: fraction, written: written, total: total)
            case let .slow(fraction, written, total):
                downloading(fraction: fraction, written: written, total: total, isSlow: true)
            case .waiting:
                waiting
            case let .paused(fraction):
                paused(fraction: fraction)
            case .readyOffline:
                ready
            case let .notEnoughRoom(needed, free):
                notEnoughRoom(needed: needed, free: free)
            case let .failed(reason):
                failed(reason)
            }
        }
        .navigationTitle(Self.title(for: presentation))
        .navigationBarTitleDisplayMode(.inline)
    }

    static func title(for presentation: DownloadPresentation?) -> String {
        switch presentation {
        case .downloading, .slow: "Downloading"
        default: ""
        }
    }

    private func leave() {
        model.path.removeAll { $0 == .download(bookID: bookID) }
    }

    // MARK: - The sheet

    /// The size first, then the button that spends it.
    private var offer: some View {
        let entry = model.entry(bookID)
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    WatchCoverView(
                        bookID: bookID, title: title, size: WatchCoverSize.sheet(screenWidth: screenWidth))
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(2)
                        .accessibilityIdentifier("watch.download.title")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(WatchText.wholeBook(duration: entry?.duration))
                        .font(.footnote)
                        .accessibilityIdentifier("watch.download.length")
                    Text(WatchText.downloadSize(entry?.bytes))
                        .font(.footnote)
                        .foregroundStyle(WatchColors.secondaryText.color)
                        .accessibilityIdentifier("watch.download.size")
                }
                Button("Download") { Task { await model.download(bookID) } }
                    .buttonStyle(WatchPrimaryButtonStyle())
                    .padding(.top, 4)
                    .accessibilityIdentifier("watch.download.start")
                Button("Cancel") { leave() }
                    .buttonStyle(WatchSecondaryButtonStyle())
                    .accessibilityIdentifier("watch.download.cancel")
            }
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
    }

    // MARK: - The four states

    /// - Parameter isSlow: the download is going slowly, which is said
    ///   under the progress.
    private func downloading(fraction: Double, written: Int64, total: Int64, isSlow: Bool = false) -> some View {
        ScrollView {
            VStack(spacing: 4) {
                ring(fraction)
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityIdentifier("watch.download.title")
                if total > 0 {
                    Text(WatchText.progress(written: written, total: total))
                        .font(.footnote)
                        .foregroundStyle(WatchColors.secondaryText.color)
                        .accessibilityIdentifier("watch.download.progress")
                }
                if isSlow {
                    Text(DownloadPresentation.slowHeading)
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("watch.download.slowHeading")
                        .padding(.top, 2)
                    Text(DownloadPresentation.slowText)
                        .font(.footnote)
                        .foregroundStyle(WatchColors.secondaryText.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("watch.download.slow")
                }
                Button("Pause") { model.pause(bookID) }
                    .buttonStyle(WatchSecondaryButtonStyle())
                    .padding(.top, 4)
                    .accessibilityIdentifier("watch.download.pause")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
    }

    private var waiting: some View {
        WatchMessageScreen(
            heading: "Waiting for Wi-Fi",
            // A hyphen that does not break: on a 42 mm Watch the line ended
            // "Wi-" with "Fi." alone under it.
            message: "It will finish on its own once the Watch is on Wi\u{2011}Fi.",
        ) {
            Image(systemName: "wifi")
                .font(.title3)
                .foregroundStyle(WatchColors.accent.color)
                .accessibilityHidden(true)
        } actions: {
            Button("Pause") { model.pause(bookID) }
                .buttonStyle(WatchSecondaryButtonStyle())
                .accessibilityIdentifier("watch.download.pause")
        }
    }

    private func paused(fraction: Double) -> some View {
        ScrollView {
            VStack(spacing: 4) {
                ring(fraction)
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Text("Paused")
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
                    .accessibilityIdentifier("watch.download.paused")
                Button("Resume") { Task { await model.download(bookID) } }
                    .buttonStyle(WatchPrimaryButtonStyle())
                    .padding(.top, 4)
                    .accessibilityIdentifier("watch.download.resume")
                Button("Cancel") {
                    model.cancelDownload(bookID)
                    leave()
                }
                .buttonStyle(WatchSecondaryButtonStyle())
                .accessibilityIdentifier("watch.download.cancel")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
    }

    private var ready: some View {
        WatchMessageScreen(heading: "Ready offline", message: "It plays without your iPhone.") {
            WatchBadge(systemName: "checkmark", size: screenWidth < 195 ? 40 : 50)
        } actions: {
            Button("Listen") {
                model.path = [.player(bookID: bookID, autoplay: true)]
            }
            .buttonStyle(WatchPrimaryButtonStyle())
            .accessibilityIdentifier("watch.download.listen")
        }
    }

    /// The same screen whether the book was refused before it began or ran
    /// out of room part-way.
    private func notEnoughRoom(needed: Int64, free: Int64) -> some View {
        WatchMessageScreen(
            heading: "Not enough room",
            message: WatchText.notEnoughRoom(title: title, needed: needed, free: free),
        ) {
            Button("Manage storage") { model.path.append(.onWatch) }
                .buttonStyle(WatchPrimaryButtonStyle())
                .accessibilityIdentifier("watch.download.manageStorage")
            Button("Not now") {
                model.notNow(bookID)
                leave()
            }
            .buttonStyle(WatchSecondaryButtonStyle())
            .accessibilityIdentifier("watch.download.notNow")
        }
    }

    private func failed(_ reason: String) -> some View {
        WatchMessageScreen(
            heading: "Couldn't download",
            message: reason.isEmpty ? nil : reason,
        ) {
            Button("Try again") { Task { await model.download(bookID) } }
                .buttonStyle(WatchPrimaryButtonStyle())
                .accessibilityIdentifier("watch.download.tryAgain")
            Button("Not now") {
                model.notNow(bookID)
                leave()
            }
            .buttonStyle(WatchSecondaryButtonStyle())
            .accessibilityIdentifier("watch.download.notNow")
        }
    }

    private func ring(_ fraction: Double) -> some View {
        let side: CGFloat = screenWidth < 195 ? 64 : 80
        return WatchProgressRing(fraction: fraction) {
            Text(WatchText.percent(fraction))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .accessibilityIdentifier("watch.download.percent")
        }
        .frame(width: side, height: side)
        .accessibilityElement(children: .combine)
    }
}
