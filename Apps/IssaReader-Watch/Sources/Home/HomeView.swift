import IssaWatchCore
import SwiftUI
import WatchKit

/// The home screen: the book the wearer was last in, with one big button,
/// then the rest of the books on the Watch, then the two ways onward.
struct HomeView: View {
    @Environment(WatchAppModel.self) private var model

    private var screenWidth: CGFloat { WKInterfaceDevice.current().screenBounds.width }

    var body: some View {
        let content = WatchHomeContent(shelf: model.shelf.shelf)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                // The iPhone's audio, above everything on the Watch: it is
                // playing now, and its controls are a tap away.
                if let row = PhoneNowPlayingRow.resolve(model.phoneNowPlaying) {
                    Button { model.openPhoneNowPlaying() } label: {
                        PhoneNowPlayingRowLabel(row: row)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("watch.home.phoneNowPlaying")
                }
                if model.isOffline {
                    OfflineCard()
                }
                if let hero = content.hero {
                    HeroView(hero: hero, coverSize: WatchCoverSize.hero(screenWidth: screenWidth))
                }
                if !content.rows.isEmpty {
                    Text("ON THIS WATCH")
                        .font(.caption2.weight(.medium))
                        .tracking(1)
                        .foregroundStyle(WatchColors.secondaryText.color)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("watch.home.onThisWatch")
                    ForEach(content.rows) { row in
                        Button {
                            model.path.append(.player(bookID: row.id, autoplay: true))
                        } label: {
                            BookRowLabel(
                                bookID: row.id, title: row.title, detail: row.detail,
                                coverSize: WatchCoverSize.row(screenWidth: screenWidth))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("watch.home.book.\(row.id)")
                    }
                }
                Button { model.getBooks() } label: {
                    NavigationRowLabel(title: "Get books", systemImage: "icloud.and.arrow.down")
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .accessibilityIdentifier("watch.home.getBooks")
                Button { model.path.append(.settings) } label: {
                    NavigationRowLabel(title: "Settings", systemImage: "gearshape")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("watch.home.settings")
            }
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
        .navigationTitle("Issa Reader")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The book the wearer was last in.
private struct HeroView: View {
    @Environment(WatchAppModel.self) private var model
    let hero: WatchHomeContent.Hero
    let coverSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                WatchCoverView(bookID: hero.id, title: hero.title, size: coverSize)
                VStack(alignment: .leading, spacing: 1) {
                    if let chapter = hero.chapterTitle {
                        // The book, small and in capitals, above the chapter
                        // the wearer is in, which is what they will hear next.
                        Text(hero.title.uppercased())
                            .font(.caption2.weight(.medium))
                            .tracking(0.6)
                            .foregroundStyle(WatchColors.accent.color)
                            .lineLimit(2)
                            .accessibilityLabel(hero.title)
                            .accessibilityIdentifier("watch.home.hero.book")
                        Text(chapter)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(2)
                            .accessibilityIdentifier("watch.home.hero.chapter")
                    } else {
                        // Not started, or no chapter named: the book is the
                        // title.
                        Text(hero.title)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(3)
                            .accessibilityIdentifier("watch.home.hero.book")
                    }
                    if let detail = hero.detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(WatchColors.secondaryText.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .accessibilityIdentifier("watch.home.hero.detail")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(hero.actionTitle) {
                model.path.append(.player(bookID: hero.id, autoplay: true))
            }
            .buttonStyle(WatchPrimaryButtonStyle(isLarge: true))
            .accessibilityIdentifier("watch.home.resume")
        }
    }
}

/// "Offline": the Watch has no network, or listening it saved has not
/// reached the library yet. Either way the wearer's listening is safe.
private struct OfflineCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Offline")
                .font(.footnote.weight(.semibold))
            Text("Your listening is saved and will sync later.")
                .font(.footnote)
                .foregroundStyle(WatchColors.secondaryText.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .watchCard()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("watch.home.offline")
    }
}

/// A book in a row: its cover, its title, and a line under it.
///
/// Nothing in it is ever cut short: a title's last word and a line's last
/// number are the ones that tell two books apart. So both wrap, and the line
/// is given all the width there is. With nothing at the row's end, the line
/// sits under the title, beside the cover. With a glyph there, as in the
/// Library, the line runs under the cover as well, the glyph at its end: on
/// the smallest Watch that is the difference between "Place saved · 4h 12m
/// left" on two lines and on four.
struct BookRowLabel<Accessory: View>: View {
    let bookID: String
    let title: String
    let detail: String?
    let coverSize: CGFloat
    @ViewBuilder var accessory: Accessory

    private var hasAccessory: Bool { Accessory.self != EmptyView.self }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                WatchCoverView(bookID: bookID, title: title, size: coverSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if !hasAccessory, let detail { line(detail) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if hasAccessory {
                HStack(alignment: .center, spacing: 6) {
                    if let detail { line(detail) }
                    Spacer(minLength: 0)
                    accessory
                }
            }
        }
        .watchCard()
        .contentShape(Rectangle())
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(WatchColors.secondaryText.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension BookRowLabel where Accessory == EmptyView {
    init(bookID: String, title: String, detail: String?, coverSize: CGFloat) {
        self.init(bookID: bookID, title: title, detail: detail, coverSize: coverSize) { EmptyView() }
    }
}

/// A row that leads somewhere: an orange glyph, a title, and a value where
/// there is one.
struct NavigationRowLabel: View {
    let title: String
    var systemImage: String?
    var value: String?

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(WatchColors.accent.color)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let value {
                Text(value)
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(WatchColors.secondaryText.color)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 28)
        .watchCard()
        .contentShape(Rectangle())
    }
}
