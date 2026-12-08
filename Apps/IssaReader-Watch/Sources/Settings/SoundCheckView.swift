import IssaWatchCore
import SwiftUI

/// "Sound check": the last time a book asked the Watch for the audio, and
/// what the Watch said, a fact a line.
///
/// Nothing on it is chosen or changed. It is there for the day a book will
/// not start: "Connect headphones" looks the same whatever the reason, and
/// this says which reason it was, in words a wearer can read out. The words
/// are `SoundCheckText`'s, tested on a Mac.
struct SoundCheckView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        List {
            ForEach(SoundCheckText.lines(for: model.lastSoundCheck, now: Date())) { line in
                Text(line.text)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .watchListRow()
                    .accessibilityIdentifier("watch.soundCheck.\(line.id)")
            }
        }
        .navigationTitle(SoundCheckText.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
