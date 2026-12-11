import Foundation

/// Text from a catalog, made safe to draw.
///
/// A feed's title, author and summary are whatever its server wrote: plain
/// text, escaped HTML, a megabyte of either. Both parsers put every string
/// through here, so nothing a list draws is markup and nothing is longer than
/// a list can hold.
public enum OPDSText {
    /// The longest summary kept, in characters.
    public static let summaryLimit = 4000
    /// The longest title, name or identifier kept.
    public static let lineLimit = 500

    /// One line: no markup, no line breaks, cut to `limit`.
    public static func line(_ raw: String, limit: Int = lineLimit) -> String {
        let text = plain(raw, limit: limit)
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// Plain text from text or HTML: tags dropped, entities decoded, runs of
    /// white space closed up, paragraphs kept as blank lines, cut to `limit`.
    ///
    /// A scanner, not a parser. Summaries are fragments, routinely unclosed
    /// and full of bare ampersands; anything that is not recognisably a tag
    /// is kept as the text it is.
    public static func plain(_ raw: String, limit: Int = summaryLimit) -> String {
        // Far more than is ever shown, so the scan below is bounded however
        // long the feed's string is.
        let source = raw.prefix(limit * 8)
        var out = ""
        var index = source.startIndex
        while index < source.endIndex {
            let character = source[index]
            if character == "<", let close = tagEnd(in: source, from: index) {
                let name = tagName(source[source.index(after: index) ..< close])
                if skipped.contains(name), let end = closing(of: name, in: source, after: close) {
                    index = end
                    continue
                }
                if breaking.contains(name) { out.append("\n") }
                if paragraph.contains(name) { out.append("\n\n") }
                index = source.index(after: close)
                continue
            }
            if character == "&", let (decoded, end) = entity(in: source, from: index) {
                out.append(decoded)
                index = end
                continue
            }
            out.append(character)
            index = source.index(after: index)
        }
        return cut(tidy(out), to: limit)
    }

    /// Elements whose text is not prose.
    private static let skipped: Set<String> = ["script", "style"]
    private static let breaking: Set<String> = ["br", "li", "tr"]
    private static let paragraph: Set<String> = [
        "p", "/p", "div", "/div", "ul", "/ul", "ol", "/ol", "blockquote", "/blockquote",
        "h1", "h2", "h3", "h4", "h5", "h6", "/h1", "/h2", "/h3", "/h4", "/h5", "/h6",
    ]

    /// The `>` that ends a tag opened at `start`, when what follows `<` reads
    /// as a tag at all: a letter, `/`, `!` or `?`. "2 < 3" is text.
    private static func tagEnd(in source: Substring, from start: Substring.Index) -> Substring.Index? {
        let after = source.index(after: start)
        guard after < source.endIndex else { return nil }
        let first = source[after]
        guard first.isLetter || first == "/" || first == "!" || first == "?" else { return nil }
        return source[after...].firstIndex(of: ">")
    }

    /// "p", "/p", "br": the tag's name in lower case, with its slash.
    private static func tagName(_ inside: Substring) -> String {
        let end = inside.firstIndex { $0.isWhitespace || $0 == ">" } ?? inside.endIndex
        var name = inside[..<end].lowercased()
        if name.hasSuffix("/") { name.removeLast() }
        return name
    }

    /// Just past `</name>`, for an element whose contents are dropped whole.
    private static func closing(
        of name: String, in source: Substring, after open: Substring.Index,
    ) -> Substring.Index? {
        source[open...].range(of: "</\(name)", options: .caseInsensitive)
            .flatMap { source[$0.upperBound...].firstIndex(of: ">") }
            .map { source.index(after: $0) }
    }

    /// `&amp;`, `&eacute;`, `&#233;`, `&#xE9;` at `start`, and where it ends.
    private static func entity(
        in source: Substring, from start: Substring.Index,
    ) -> (Character, Substring.Index)? {
        let after = source.index(after: start)
        let limit = source.index(after, offsetBy: 12, limitedBy: source.endIndex) ?? source.endIndex
        guard let semicolon = source[after ..< limit].firstIndex(of: ";") else { return nil }
        let name = source[after ..< semicolon]
        let end = source.index(after: semicolon)
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.hasPrefix("x") || digits.hasPrefix("X")
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            guard let value, let scalar = Unicode.Scalar(value) else { return nil }
            return (Character(scalar), end)
        }
        return HTMLEntities.character(named: String(name)).map { ($0, end) }
    }

    /// Runs of spaces to one space, any run of empty lines to one blank
    /// line, nothing at either end.
    private static func tidy(_ text: String) -> String {
        var lines: [String] = []
        var owesBlank = false
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if line.isEmpty {
                owesBlank = true
                continue
            }
            if !lines.isEmpty, owesBlank { lines.append("") }
            owesBlank = false
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return text.prefix(limit).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
