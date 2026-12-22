#if os(macOS)
import AppKit
import CoreServices
import SwiftUI

/// The Mac's own definition of a word, shown over the word on the page.
///
/// AppKit draws it, on whatever view it is asked through: the word in a yellow
/// lozenge where it stands on the page, and the definition beside it. So this
/// is a view that draws nothing and takes no clicks, laid over the page to give
/// AppKit somewhere to measure from. Its corner is the page's top left one, and
/// it counts down from there as the page does.
public struct DefinitionOverlay: NSViewRepresentable {
    /// One definition to show, once. A class, so that it is the request itself
    /// that remembers: a page can be built again under the reader, on a turn or
    /// a new chapter, and a definition they closed is not to come back with it.
    /// The same word asked for again is another request.
    @MainActor
    public final class Request {
        /// The word, as the dictionary should have it.
        public let word: String
        /// The font it is set in on the page, which the lozenge copies.
        public let font: NSFont
        /// Where its first letter stands on its line, from this view's top left.
        public let baseline: CGPoint
        fileprivate var isShown = false

        public init(word: String, font: NSFont, baseline: CGPoint) {
            self.word = word
            self.font = font
            self.baseline = baseline
        }
    }

    private let request: Request?

    /// - Parameter request: what to show, or `nil`. The reader closes it by
    ///   clicking elsewhere, which nobody is told of.
    public init(_ request: Request?) {
        self.request = request
    }

    /// Whether a dictionary the reader has turned on has the term. For choosing
    /// between a phrase and the word in it (`LookUpTerm.chosen(where:)`), when
    /// the reader asks and never while a view is being drawn: it reads the
    /// dictionaries.
    public static func hasEntry(for term: String) -> Bool {
        let whole = CFRange(location: 0, length: (term as NSString).length)
        return DCSCopyTextDefinition(nil, term as CFString, whole) != nil
    }

    public func makeNSView(context: Context) -> Canvas { Canvas() }

    public func updateNSView(_ canvas: Canvas, context: Context) { canvas.request = request }

    public final class Canvas: NSView {
        /// How a definition is shown; a test looks at what would have been.
        var show: (Canvas, NSAttributedString, NSPoint) -> Void = { canvas, word, baseline in
            canvas.showDefinition(for: word, at: baseline)
        }

        var request: Request? {
            didSet { showRequest() }
        }

        /// Down the page, as text is laid out.
        override public var isFlipped: Bool { true }

        /// The page under it takes every click.
        override public func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// A request can arrive before the view has a window to show it in.
        override public func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            showRequest()
        }

        private func showRequest() {
            guard let request, !request.isShown, window != nil else { return }
            request.isShown = true
            // After the update SwiftUI is in the middle of: showing a
            // definition opens a window of its own.
            Task { @MainActor [weak self] in
                guard let self, self.request === request else { return }
                // In the page's font and no colour of its own. The lozenge is
                // yellow on every page theme, and Night's ink is nearly white.
                show(self, NSAttributedString(string: request.word, attributes: [.font: request.font]), request.baseline)
            }
        }
    }
}
#endif
