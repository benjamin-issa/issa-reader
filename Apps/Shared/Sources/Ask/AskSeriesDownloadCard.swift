#if !os(tvOS)
import IssaUI
import SwiftUI

/// Calm, button-clearly-separated utility card offering to download earlier
/// series books for Series Ask.
///
/// Drawn on `Palette.surface` with a crisp hairline border (matching the input
/// box and `Ask` button rather than a tinted `AskDisclosureBand`) and a warm
/// tinted action pill (`Palette.tangerineText` on `Palette.Band.provider.badge`,
/// the verified 4.5:1 pairing from Settings' Add rows). Transitions in place
/// across offer, downloading (with determinate progress when byte totals are
/// known), and failed states without layout jumps.
struct AskSeriesDownloadCard: View {
    enum Phase: Equatable {
        case offer(title: String, detail: String, a11yLabel: String)
        case downloading(title: String, detail: String, fraction: Double?)
        case failed(title: String, reason: String?)
    }

    let phase: Phase
    var refusal: String?
    var onDownload: () -> Void
    var onCancel: () -> Void
    var onRetry: () -> Void
    var onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var hitSize: CGFloat {
        #if os(macOS)
        28
        #else
        44
        #endif
    }

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private var isDownloading: Bool {
        if case .downloading = phase { return true }
        return false
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Metrics.radiusLarge, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            switch phase {
            case let .offer(title, detail, a11yLabel):
                prompt(
                    symbol: "books.vertical", tone: Palette.Band.neutral, title: title, detail: detail,
                    action: downloadButton(a11yLabel: a11yLabel),
                )
            case let .downloading(title, detail, fraction):
                downloadingContent(title: title, detail: detail, fraction: fraction)
            case let .failed(title, reason):
                prompt(
                    symbol: "exclamationmark.triangle", tone: Palette.Band.warning, title: title, detail: reason,
                    action: retryButton,
                )
            }

            if let refusal, !isDownloading {
                Divider()
                    .overlay(isFailed ? Palette.Band.warning.ink.color.opacity(0.2) : Palette.border)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(Typography.footnote)
                        .foregroundStyle(isFailed ? Palette.Band.warning.ink.color : Palette.inkSecondary)
                        .accessibilityHidden(true)
                    Text(refusal)
                        .font(Typography.footnote)
                        .foregroundStyle(isFailed ? Palette.Band.warning.ink.color : Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ask.seriesDownloadRefusal")
                }
            }
        }
        .padding(.leading, Metrics.spacing12)
        .padding(.trailing, Metrics.spacing8)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isFailed ? Palette.Band.warning.fill.color : Palette.surface, in: cardShape)
        .overlay {
            if !isFailed {
                cardShape.strokeBorder(Palette.borderStrong, lineWidth: 1)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: phase)
        .accessibilityElement(children: .contain)
    }

    /// The offer and the failure, which are one layout: an icon, two lines of
    /// copy, an action and the close button — side by side where they fit,
    /// the action underneath where they do not, and without the icon at the
    /// accessibility text sizes.
    @ViewBuilder
    private func prompt(
        symbol: String, tone: BandTone, title: String, detail: String?, action: some View,
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                HStack(alignment: .top, spacing: Metrics.spacing8) {
                    copy(title: title, detail: detail, singleLine: false)
                    dismissButton
                }
                action
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Metrics.spacing12) {
                    AskIconCircle(symbol: symbol, tone: tone, size: 32)
                    copy(title: title, detail: detail, singleLine: true)
                    Spacer(minLength: Metrics.spacing4)
                    HStack(spacing: Metrics.spacing4) {
                        action
                        dismissButton
                    }
                }
                VStack(alignment: .leading, spacing: Metrics.spacing8) {
                    HStack(alignment: .top, spacing: Metrics.spacing12) {
                        AskIconCircle(symbol: symbol, tone: tone, size: 32)
                        copy(title: title, detail: detail, singleLine: false)
                        dismissButton
                    }
                    action
                        .padding(.leading, 44)
                }
            }
        }
    }

    private func downloadButton(a11yLabel: String) -> some View {
        Button(action: onDownload) {
            Label(AskAICopy.seriesDownloadAction, systemImage: "arrow.down.to.line")
        }
        .buttonStyle(AskTintedPillButtonStyle(minHitHeight: Self.hitSize))
        .fixedSize()
        .accessibilityLabel(a11yLabel)
        .accessibilityIdentifier("ask.seriesDownload")
    }

    private var retryButton: some View {
        Button(action: onRetry) {
            Label(AskAICopy.searchTryAgain, systemImage: "arrow.clockwise")
        }
        .buttonStyle(
            AskTintedPillButtonStyle(
                fill: Palette.surface,
                border: Palette.Band.warning.ink.color.opacity(0.28),
                ink: Palette.tangerineText.color,
                minHitHeight: Self.hitSize,
            ),
        )
        .fixedSize()
        .accessibilityIdentifier("ask.seriesDownloadRetry")
    }

    @ViewBuilder
    private func downloadingContent(title: String, detail: String, fraction: Double?) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Metrics.spacing8))
            : AnyLayout(HStackLayout(spacing: Metrics.spacing12))

        layout {
            HStack(spacing: Metrics.spacing12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.tangerineText.color)
                        .frame(width: 32, height: 32)
                        .background(Palette.Band.neutral.badge.color, in: Circle())
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Typography.subhead.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail)
                        .font(Typography.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let fraction {
                        ProgressView(value: min(max(fraction, 0), 1))
                            .tint(Palette.tangerine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityValue(fraction.map { "\(Int(($0 * 100).rounded())) percent" } ?? "")
            }

            Button(AskAICopy.cancel, action: onCancel)
                .buttonStyle(AskOutlinePillButtonStyle(minHitHeight: Self.hitSize))
                .fixedSize()
                .accessibilityIdentifier("ask.seriesDownloadCancel")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.seriesDownloading")
    }

    private func copy(title: String, detail: String?, singleLine: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Typography.subhead.weight(.semibold))
                .foregroundStyle(isFailed ? Palette.Band.warning.ink.color : Palette.ink)
                .lineLimit(singleLine ? 1 : nil)
                .fixedSize(horizontal: singleLine, vertical: !singleLine)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(singleLine ? 1 : nil)
                    .fixedSize(horizontal: singleLine, vertical: !singleLine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isFailed ? Palette.Band.warning.ink.color : Palette.inkTertiary)
                .frame(minWidth: Self.hitSize, minHeight: Self.hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AskAICopy.nudgeClose)
        .accessibilityIdentifier("ask.seriesDownloadDismiss")
    }
}

/// Calm secondary action pill using the verified Add-pill token pairing
/// (`Palette.tangerineText` on `Palette.Band.provider.badge`, >= 4.5:1 light & dark).
private struct AskTintedPillButtonStyle: ButtonStyle {
    var fill: Color = Palette.Band.provider.badge.color
    var border: Color = Palette.tangerine.opacity(0.28)
    var ink: Color = Palette.tangerineText.color
    var minHitHeight: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.subhead.weight(.semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, Metrics.spacing12)
            .padding(.vertical, 7)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(border, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .frame(minHeight: minHitHeight)
            .contentShape(Rectangle())
            #if os(iOS)
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect(.highlight)
            #endif
    }
}

/// Quiet outlined capsule for secondary controls like Cancel.
private struct AskOutlinePillButtonStyle: ButtonStyle {
    var minHitHeight: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.subhead.weight(.semibold))
            .foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, Metrics.spacing12)
            .padding(.vertical, 7)
            .overlay(Capsule().strokeBorder(Palette.borderStrong, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .frame(minHeight: minHitHeight)
            .contentShape(Rectangle())
            #if os(iOS)
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect(.highlight)
            #endif
    }
}
#endif
