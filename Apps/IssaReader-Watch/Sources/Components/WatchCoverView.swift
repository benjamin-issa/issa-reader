import IssaWatchCore
import SwiftUI

/// A book's cover, or a tile standing in for one.
///
/// Square, because the art a read-along's audio carries is, and because a
/// Watch's rows have no height to spare for a portrait. To VoiceOver it is
/// the book's title.
struct WatchCoverView: View {
    @Environment(WatchAppModel.self) private var model
    let bookID: String
    let title: String
    let size: CGFloat

    var body: some View {
        Group {
            if let image = model.covers.image(for: bookID) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: max(4, size * 0.16), style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isImage)
        .task(id: bookID) {
            await model.covers.load(bookID, fetch: model.coverFetch(for: bookID))
        }
    }

    /// The book's initial on a warm tile: what a book looks like before its
    /// cover has arrived, and for good when it has none.
    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [WatchColors.selectedFill.color, WatchColors.control.color],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(title.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                .font(.system(size: size * 0.46, weight: .semibold, design: .serif))
                .foregroundStyle(WatchColors.accent.color)
        }
    }
}

/// How large the Watch draws a cover, by the width of its screen.
///
/// The cover is what gives way first on the smallest Watch, so the words
/// beside it keep their room.
enum WatchCoverSize {
    /// A screen narrower than this is the 42 mm Watch's, or smaller.
    private static let narrow: CGFloat = 195

    /// A row's cover.
    static func row(screenWidth: CGFloat) -> CGFloat {
        screenWidth < narrow ? 28 : 34
    }

    /// The hero's cover.
    static func hero(screenWidth: CGFloat) -> CGFloat {
        screenWidth < narrow ? 40 : 54
    }

    /// The cover on a sheet that is about one book.
    static func sheet(screenWidth: CGFloat) -> CGFloat {
        screenWidth < narrow ? 28 : 34
    }
}
