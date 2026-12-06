#if !os(tvOS)
import IssaCore
import IssaUI
import SwiftUI
import UniformTypeIdentifiers

/// "Add your books": the two ways a reader without Storyteller gets a book
/// onto this device, as two cards.
///
/// The column itself, shared by the phone's screen and the Mac's window, which
/// shows it for as long as there is nothing there.
struct AddBooksContent: View {
    let onCatalog: () -> Void
    let onFiles: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text(CatalogCopy.addBooksEyebrow).boardLabel(Palette.tangerineText.color)
                Text(CatalogCopy.addBooksTitle)
                    .font(BoardType.title)
                    .tracking(BoardType.titleTracking)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(CatalogCopy.addBooksLead)
                    .font(BoardType.body)
                    .lineSpacing(1)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: Metrics.spacing12) {
                card(
                    symbol: "globe", title: CatalogCopy.catalogCardTitle, detail: CatalogCopy.catalogCardDetail,
                    identifier: "addBooks.catalog", action: onCatalog)
                card(
                    symbol: "folder", title: CatalogCopy.filesCardTitle, detail: CatalogCopy.filesCardDetail,
                    identifier: "addBooks.files", action: onFiles)
            }

            Text(CatalogCopy.addBooksFooter)
                .boardCaption()
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content.addBooks")
    }

    private func card(
        symbol: String, title: String, detail: String, identifier: String, action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Metrics.spacing12) {
                BoardIconTile(symbol: symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(BoardType.emphasis)
                        .foregroundStyle(Palette.ink)
                    Text(detail)
                        .font(BoardType.detail)
                        .foregroundStyle(Palette.inkSecondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Metrics.spacing8)
                Image(systemName: "chevron.right")
                    .font(BoardType.caption.weight(.semibold))
                    .foregroundStyle(Palette.inkCaption.color)
                    .accessibilityHidden(true)
            }
            .padding(Metrics.spacing16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .boardCard()
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}

#if os(iOS)
/// "Add your books" as the phone and the iPad show it: this window's root for
/// as long as the reader has chosen to do without Storyteller and has nothing
/// here yet.
///
/// Back returns to the sign-in form. Either card ends on the list: a chosen
/// file is on it as a row from the moment the picker closes, and so is a
/// catalog once it has been added (`LocalBooksRoute.contentsChanged`).
struct AddBooksScreen: View {
    @Environment(LocalLibrary.self) private var library
    @Environment(LocalBooksRoute.self) private var route: LocalBooksRoute?
    @State private var choosing = false
    @State private var addingCatalog = false

    var body: some View {
        ScrollView {
            AddBooksContent(onCatalog: { addingCatalog = true }, onFiles: { choosing = true })
                .frame(maxWidth: 460)
                .padding(.horizontal, Metrics.spacing32)
                // The design starts the column 127 points down; the bar
                // above it ends at 117.
                .padding(.top, 10)
                .padding(.bottom, Metrics.spacing32)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Palette.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { route?.showSignIn() } label: { Label("Back", systemImage: "chevron.left") }
                    .tint(Palette.ink)
                    .accessibilityIdentifier("button.addBooksBack")
            }
        }
        .navigationDestination(isPresented: $addingCatalog) { AddCatalogScreen() }
        .fileImporter(
            isPresented: $choosing, allowedContentTypes: [.epub], allowsMultipleSelection: true,
        ) { result in
            // Cancelling the picker leaves the reader here; choosing books
            // puts their rows on the list, which this window then shows.
            guard case let .success(urls) = result, !urls.isEmpty else { return }
            library.importBooks(urls)
        }
        .accessibilityIdentifier("screen.addBooks")
    }
}
#endif
#endif
