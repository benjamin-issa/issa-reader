import IssaWatchCore
import SwiftUI

@main
struct IssaReaderWatchApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                EmptyLibraryView()
            }
            #if ISSA_UITEST_FIXTURE
            // Zero-sized and invisible; see `WatchLayoutProbe`.
            .overlay(alignment: .topLeading) {
                if WatchUITestFixture.isRequested { WatchLayoutProbe() }
            }
            #endif
        }
    }
}
