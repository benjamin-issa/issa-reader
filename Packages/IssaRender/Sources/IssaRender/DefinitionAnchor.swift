import CoreGraphics
import Foundation

/// Where a word stands on a page, for the Mac's definition of it, which is
/// drawn over the word: the font it is set in and the start of its baseline, in
/// the page's own coordinates.
public struct DefinitionAnchor {
    public let font: PlatformFont
    public let baseline: CGPoint

    public init(font: PlatformFont, baseline: CGPoint) {
        self.font = font
        self.baseline = baseline
    }
}

public extension ChapterLayout {
    /// Where some characters start on a page. For a word broken over two lines,
    /// or over two pages, the first piece of it that is on this one.
    func definitionAnchor(for range: NSRange, on page: RenderedPage) -> DefinitionAnchor? {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= attributedText.length,
              // The line above a page's first ends where the page begins, and is
              // counted among its rectangles though none of it is seen.
              let line = rects(forRange: range, on: page).first(where: { $0.width > 0 && $0.maxY > 1 }),
              let font = attributedText.attribute(.font, at: range.location, effectiveRange: nil) as? PlatformFont
        else { return nil }
        // Line spacing is added above the letters, so whatever the spacing the
        // baseline is one descent above the bottom of the line.
        return DefinitionAnchor(font: font, baseline: CGPoint(x: line.minX, y: line.maxY + font.descender))
    }
}
