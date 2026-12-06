#if ISSA_UITEST_FIXTURE
import Foundation
import IssaWatchCore
import SwiftUI

/// The switch a UI test throws to put the Watch app in a known state.
///
/// Kept out of a shipping build the way the iPhone's `UITestFixture` is, and
/// by the same three things, of which only the first is structural.
/// `project.watch.yml` sets `EXCLUDED_SOURCE_FILE_NAMES` for this directory on
/// Release, so the compiler is never handed these files. `ISSA_UITEST_FIXTURE`
/// is defined for Debug alone, which keeps the call sites out as well. And
/// nothing here does anything unless a launch **argument** asks for it, which
/// only whoever launches the process can set.
///
/// The argument is the iPhone's, on purpose: `scripts/release.sh` greps every
/// archived binary for that one string, the Watch app's and its widget's
/// among them, and fails the release if it finds it.
enum WatchUITestFixture {
    static let argument = "-IssaUITestFixture"

    /// Whether this launch asked for the fixture.
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains(argument)
    }
}

/// Publishes the numbers the Watch's UI tests measure against.
///
/// For the reason the iPhone's `LayoutProbe` gives: a test that asserts a
/// margin of 13 holds a second copy of `WatchMetrics.edgePadding`, and a
/// margin drifting from its token is exactly what such a test exists to
/// catch. The test reads the token out of the running app instead.
///
/// An invisible element of its own, so that it changes nothing it measures.
struct WatchLayoutProbe: View {
    static let identifier = "probe.layout"

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityIdentifier(Self.identifier)
            .accessibilityLabel("layout probe")
            .accessibilityValue(Self.reading)
            .allowsHitTesting(false)
    }

    /// `edge=13;pill=36`
    static var reading: String {
        "edge=\(Self.number(WatchMetrics.edgePadding));pill=\(Self.number(WatchMetrics.pillHeight))"
    }

    private static func number(_ value: Double) -> String {
        String(format: "%g", value)
    }
}
#endif
