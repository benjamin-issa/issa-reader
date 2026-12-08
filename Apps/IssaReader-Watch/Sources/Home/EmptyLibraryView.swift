import IssaWatchCore
import SwiftUI

/// The first screen of a Watch that is signed in and has no book on it.
struct EmptyLibraryView: View {
    @Environment(WatchAppModel.self) private var model
    /// The account's name, where anything has said it.
    let user: String?

    var body: some View {
        ScrollView {
            PhoneNowPlayingTimeline { phoneRow in
                VStack(alignment: .leading, spacing: 6) {
                    // The iPhone's audio, above everything: Now Playing for
                    // it opens over this screen, and this is the way back.
                    if let phoneRow {
                        PhoneNowPlayingRowButton(row: phoneRow, identifier: Identifier.phoneNowPlaying)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Signed in")
                            .font(.footnote)
                            .foregroundStyle(WatchColors.secondaryText.color)
                            .accessibilityIdentifier(Identifier.signedIn)
                        if let user, !user.isEmpty {
                            Text(user)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .accessibilityIdentifier(Identifier.user)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.bottom, 2)

                    Text("No books yet")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(Identifier.heading)
                    Text("Add one to listen without your iPhone.")
                        .font(.footnote)
                        .foregroundStyle(WatchColors.secondaryText.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(Identifier.body)
                    Button("Get books") { model.getBooks() }
                        .buttonStyle(WatchPrimaryButtonStyle())
                        .padding(.top, 8)
                        .accessibilityIdentifier(Identifier.getBooks)
                    // Not in the sketch, and needed: the account line and the
                    // way to sign out live in Settings, and with no book on
                    // the Watch this screen is the only way there.
                    Button("Settings") { model.path.append(.settings) }
                        .buttonStyle(WatchSecondaryButtonStyle())
                        .accessibilityIdentifier(Identifier.settings)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, WatchMetrics.edgePadding)
            }
        }
        .background(WatchColors.screen.color)
        .navigationTitle("Issa Reader")
        // In the title bar, beside the time. Left to itself the system sets
        // a first screen's title large, on a line of its own under the bar.
        .navigationBarTitleDisplayMode(.inline)
    }

    enum Identifier {
        static let signedIn = "watch.empty.signedIn"
        static let user = "watch.empty.user"
        static let heading = "watch.empty.heading"
        static let body = "watch.empty.body"
        static let getBooks = "watch.empty.getBooks"
        static let settings = "watch.empty.settings"
        static let phoneNowPlaying = "watch.empty.phoneNowPlaying"
    }
}
