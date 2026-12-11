import IssaWatchCore
import SwiftUI

// Compiled into the Watch app and into its widget extension, which is why it
// sits apart from the app's own sources. The colours themselves are in
// IssaWatchCore, as numbers; this is only the step from a number to something
// SwiftUI can draw, so that neither target keeps a second list of them.

extension WatchRGB {
    /// The colour as SwiftUI draws it: `WatchColors.accent.color`.
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }
}
