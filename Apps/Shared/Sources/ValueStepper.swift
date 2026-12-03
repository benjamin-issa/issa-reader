import IssaUI
import SwiftUI

/// A numeric stepper that exists on every platform.
///
/// SwiftUI's `Stepper` is unavailable on tvOS, so there it becomes a pair of
/// focusable buttons — which is the right tvOS idiom anyway, since a Siri Remote
/// has nothing to grab on a stepper's split control.
public struct ValueStepper: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    #if os(macOS)
    @Environment(\.settingsColumnLabels) private var columns
    #endif

    public init(
        _ title: String,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double = 1,
        format: @escaping (Double) -> String = { "\(Int($0))" },
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.format = format
    }

    public var body: some View {
        #if os(tvOS)
        HStack {
            Text(title).foregroundStyle(Palette.ink)
            Spacer()
            Button("−") { adjust(-step) }
                .disabled(value - step < range.lowerBound)
            Text(format(value))
                .font(Typography.body.monospacedDigit())
                .frame(minWidth: 90)
            Button("+") { adjust(step) }
                .disabled(value + step > range.upperBound)
        }
        #elseif os(macOS)
        if columns {
            columnsBody
        } else {
            stepperBody
        }
        #else
        stepperBody
        #endif
    }

    #if os(macOS)
    /// The name in the form's own column and the value beside the arrows, as
    /// the Mac's Settings window lays out a number (`SettingsList`). Only
    /// there: the reader's Aa popover keeps the stepper below.
    private var columnsBody: some View {
        LabeledContent(title.settingsLabel(columns)) {
            HStack(spacing: Metrics.spacing8) {
                Text(format(value))
                    .font(Typography.body.monospacedDigit())
                    .foregroundStyle(Palette.ink)
                    .frame(minWidth: 36, alignment: .trailing)
                Stepper(title, value: $value, in: range, step: step)
                    .labelsHidden()
            }
        }
    }
    #endif

    #if !os(tvOS)
    private var stepperBody: some View {
        Stepper(value: $value, in: range, step: step) {
            HStack {
                // The value beside it was always coloured; the title was not,
                // so it took the system label and disappeared in Dark Mode.
                Text(title).foregroundStyle(Palette.ink)
                Spacer()
                Text(format(value))
                    .font(Typography.body.monospacedDigit())
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
    }
    #endif

    private func adjust(_ delta: Double) {
        value = min(max(value + delta, range.lowerBound), range.upperBound)
    }
}
