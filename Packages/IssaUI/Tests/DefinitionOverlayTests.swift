#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import IssaUI

/// The view the Mac's definition is asked through. What AppKit then draws is
/// AppKit's; what is checked is that it is asked once for each request, for the
/// right word, in the page's font, at the right place from the page's top left.
@MainActor
@Suite("The Mac's definition")
struct DefinitionOverlayTests {
    private final class Shown {
        var words: [NSAttributedString] = []
        var baselines: [NSPoint] = []
    }

    private static let font = NSFont(name: "Georgia", size: 21) ?? .systemFont(ofSize: 21)

    /// A canvas that keeps what it would have shown, in a window that is never
    /// put on the screen.
    private static func canvas(inWindow: Bool = true) -> (DefinitionOverlay.Canvas, Shown, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let shown = Shown()
        let canvas = DefinitionOverlay.Canvas(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        canvas.show = { _, word, baseline in
            shown.words.append(word)
            shown.baselines.append(baseline)
        }
        if inWindow { window.contentView = canvas }
        return (canvas, shown, window)
    }

    /// Lets what a request puts off until after the update happen.
    private static func settle() async {
        for _ in 0 ..< 5 { await Task.yield() }
    }

    @Test("a request is shown once, in the page's font and with no colour of its own")
    func shownOnce() async throws {
        let (canvas, shown, window) = Self.canvas()
        let request = DefinitionOverlay.Request(word: "hearth", font: Self.font, baseline: CGPoint(x: 40, y: 210))
        canvas.request = request
        // SwiftUI updates the view for every change on the page under it.
        for _ in 0 ..< 3 { canvas.request = request }
        await Self.settle()
        canvas.request = request
        await Self.settle()
        let word = try #require(shown.words.first)
        #expect(shown.words.count == 1)
        #expect(word.string == "hearth")
        #expect(word.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == Self.font)
        #expect(word.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
        #expect(shown.baselines == [NSPoint(x: 40, y: 210)])
        _ = window
    }

    @Test("the same word asked for again is shown again")
    func shownAgain() async {
        let (canvas, shown, window) = Self.canvas()
        for _ in 0 ..< 2 {
            canvas.request = DefinitionOverlay.Request(word: "hearth", font: Self.font, baseline: .zero)
            await Self.settle()
        }
        #expect(shown.words.map(\.string) == ["hearth", "hearth"])
        _ = window
    }

    @Test("a page built again does not bring a closed definition back")
    func notShownByANewPage() async {
        let (canvas, shown, window) = Self.canvas()
        let request = DefinitionOverlay.Request(word: "hearth", font: Self.font, baseline: .zero)
        canvas.request = request
        await Self.settle()
        let (next, shownNext, nextWindow) = Self.canvas()
        next.request = request
        await Self.settle()
        #expect(shown.words.count == 1)
        #expect(shownNext.words.isEmpty)
        _ = (window, nextWindow)
    }

    @Test("a request withdrawn before it is shown is not shown")
    func withdrawn() async {
        let (canvas, shown, window) = Self.canvas()
        canvas.request = DefinitionOverlay.Request(word: "hearth", font: Self.font, baseline: .zero)
        canvas.request = nil
        await Self.settle()
        #expect(shown.words.isEmpty)
        _ = window
    }

    @Test("a request made before there is a window waits for one")
    func waitsForAWindow() async {
        let (canvas, shown, window) = Self.canvas(inWindow: false)
        canvas.request = DefinitionOverlay.Request(word: "hearth", font: Self.font, baseline: .zero)
        await Self.settle()
        #expect(shown.words.isEmpty)
        window.contentView = canvas
        await Self.settle()
        #expect(shown.words.map(\.string) == ["hearth"])
    }

    @Test("it counts down from the top left, and the page under it takes the clicks")
    func liesOverThePage() {
        let (canvas, _, window) = Self.canvas()
        #expect(canvas.isFlipped)
        #expect(canvas.hitTest(NSPoint(x: 100, y: 100)) == nil)
        _ = window
    }

    @Test("SwiftUI makes it the size of the page, and hands it the request")
    func throughSwiftUI() async throws {
        let request = DefinitionOverlay.Request(word: "hearth", font: Self.font, baseline: CGPoint(x: 12, y: 34))
        let host = NSHostingView(rootView: Color.white.overlay { DefinitionOverlay(nil) }.frame(width: 300, height: 500))
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 500)
        host.layoutSubtreeIfNeeded()
        let canvas = try #require(Self.first(DefinitionOverlay.Canvas.self, in: host))
        #expect(canvas.bounds.size == CGSize(width: 300, height: 500))
        #expect(canvas.request == nil)
        host.rootView = Color.white.overlay { DefinitionOverlay(request) }.frame(width: 300, height: 500)
        host.layoutSubtreeIfNeeded()
        // The host is in no window, so nothing is shown on anybody's screen.
        #expect(canvas.request === request)
    }

    private static func first<Wanted: NSView>(_ type: Wanted.Type, in view: NSView) -> Wanted? {
        if let found = view as? Wanted { return found }
        for subview in view.subviews { if let found = first(type, in: subview) { return found } }
        return nil
    }
}
#endif
