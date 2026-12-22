#if !os(tvOS)
import IssaCore
import IssaRender
import IssaUI
import SwiftUI

/// What to do with the selected text. Copy first, because that is what a
/// selection is usually for.
///
/// Drawn over the foot of the page by whatever holds the page, which also
/// decides how it comes and goes.
struct SelectionCapsule: View {
    let model: ReaderModel
    /// Shows what a dictionary says of the word pressed. Nil where there is no
    /// one word, or the reader has turned Look Up off, and then its button is
    /// not here either.
    let onLookUp: (@MainActor () -> Void)?
    /// Opens Ask about the words selected. Nil where Ask is not offered, and
    /// then its button is not here either.
    let onAsk: (@MainActor () -> Void)?

    var body: some View {
        HStack(spacing: Metrics.spacing16) {
            Button {
                if let text = model.selectedText { Clipboard.copy(text) }
                model.clearSelection()
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }

            Menu {
                ForEach(Annotation.Tint.allCases, id: \.self) { tint in
                    Button {
                        model.annotate(kind: .highlight, tint: tint)
                    } label: {
                        // The tint's own colour as a bitmap, not a symbol: a
                        // menu paints a template symbol in the accent, which
                        // made all five swatches tangerine.
                        Label {
                            Text(tint.title)
                        } icon: {
                            ReaderPalette.swatchIcon(for: tint)
                        }
                    }
                }
            } label: {
                Label("Highlight", systemImage: "highlighter")
            }

            if let onLookUp {
                Button(action: onLookUp) {
                    Label("Look Up", systemImage: "character.book.closed")
                }
                #if os(macOS)
                // The keys every Mac app looks a word up with.
                .keyboardShortcut("d", modifiers: [.control, .command])
                #endif
                .accessibilityIdentifier("reader.selection.lookUp")
            }

            if model.hasNarration {
                Button {
                    Task {
                        await model.playSelection()
                        model.clearSelection()
                    }
                } label: {
                    Label("Play", systemImage: "play.circle")
                }
            }

            if let onAsk {
                Button(action: onAsk) {
                    Label("Ask", systemImage: "sparkles")
                }
                .accessibilityIdentifier("reader.selection.ask")
            }

            Button {
                model.clearSelection()
            } label: {
                Label("Done", systemImage: "xmark")
            }
        }
        .labelStyle(.iconOnly)
        .font(.system(size: 18))
        .foregroundStyle(model.style.theme.text)
        .padding(.horizontal, Metrics.spacing16)
        .padding(.vertical, Metrics.spacing12)
        // The page's own surface, not `.regularMaterial`. A system material
        // goes dark against a light page whenever the device is in Dark Mode,
        // and the reader's theme has nothing to do with the device's.
        .background(model.style.theme.background, in: Capsule())
        .overlay(Capsule().stroke(model.style.theme.text.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .padding(.bottom, Metrics.spacing24)
    }
}
#endif
