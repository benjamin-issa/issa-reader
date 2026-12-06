import IssaWatchCore
import SwiftUI

/// Where the player goes.
///
/// The player is built apart from the rest of the Watch app, and this stands
/// in its place at `WatchRoute.player` until the two are joined: it shows
/// which book was asked for and how, and nothing else. It plays nothing.
struct PlayerPlaceholder: View {
    @Environment(WatchAppModel.self) private var model
    let bookID: String
    let autoplay: Bool

    var body: some View {
        WatchMessageScreen(
            heading: model.title(of: bookID),
            message: autoplay ? "The player opens here, playing." : "The player opens here, paused.",
        ) {
            EmptyView()
        }
        .navigationTitle("Now Playing")
        .navigationBarTitleDisplayMode(.inline)
        // What the real player does on opening, so the shelf's order and the
        // home screen's hero are already right while this stands in for it.
        .task { model.shelf.recordOpened(bookID) }
    }
}
