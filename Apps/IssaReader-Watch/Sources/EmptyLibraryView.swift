import IssaWatchCore
import SwiftUI

/// The first screen of a Watch with no book on it.
///
/// As much of it as there is to show before there is a library to get books
/// from: the words, and the button that will open it.
struct EmptyLibraryView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("No books yet")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(Identifier.heading)
                Text("Add one to listen without your iPhone.")
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
                    .accessibilityIdentifier(Identifier.body)
                // Where the library opens from. There is none in this build,
                // so the button is drawn and goes nowhere.
                Button("Get books") {}
                    .buttonStyle(WatchPrimaryButtonStyle())
                    .padding(.top, 8)
                    .accessibilityIdentifier(Identifier.getBooks)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
        .navigationTitle("Issa Reader")
        // In the title bar, beside the time. Left to itself the system sets
        // a first screen's title large, on a line of its own under the bar.
        .navigationBarTitleDisplayMode(.inline)
    }

    enum Identifier {
        static let heading = "watch.empty.heading"
        static let body = "watch.empty.body"
        static let getBooks = "watch.empty.getBooks"
    }
}

/// The Watch's primary button: a full-width pill in the accent, its label in
/// the dark ink drawn on it.
///
/// A style of its own, not the system's prominent one tinted: that draws its
/// label in white, and the design's label is the ink.
struct WatchPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(WatchColors.onAccent.color)
            .frame(maxWidth: .infinity, minHeight: WatchMetrics.pillHeight)
            .background(WatchColors.accent.color, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
