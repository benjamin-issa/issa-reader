import Foundation

/// What the renderer and the note finder have to agree about a chapter's XHTML.
///
/// The renderer turns a chapter into text and numbers its links as it goes; the
/// note finder, at the moment a link is tapped, reads the same file again and
/// has to find that link by its number, and to know a paragraph when it sees
/// one. Two lists of either would drift, and a drift here opens the wrong note.
public enum ChapterMarkup {
    /// The elements that make a paragraph of their own.
    private static let blockElements: Set<String> = [
        "p", "div", "section", "article", "h1", "h2", "h3", "h4", "h5", "h6",
        "blockquote", "li", "ul", "ol", "figure", "figcaption", "header",
        "footer", "main", "aside", "hr", "table", "tr", "dd", "dt", "dl",
    ]

    public static func isBlock(_ name: String) -> Bool {
        blockElements.contains(name.lowercased())
    }

    static func isHeading(_ name: String) -> Bool {
        ["h1", "h2", "h3", "h4", "h5", "h6"].contains(name.lowercased())
    }

    /// The elements the renderer never looks inside, so a link in one has no
    /// place on the page and is given no number.
    private static let unreadElements: Set<String> = [
        "script", "style", "head", "title", "br", "img", "image",
    ]

    /// The href of an element that is a link: an `<a>` that goes somewhere, as
    /// opposed to the `<a id="page_12"/>` that only marks a place.
    public static func linkHref(of node: EPUBXMLNode) -> String? {
        guard node.name.lowercased() == "a", let href = node["href"], !href.isEmpty else { return nil }
        return href
    }

    /// The name of a place marked as it was before an id could do it:
    /// `<a name="_ftn1">`. Books made with a word processor still mark their
    /// notes this way, and nothing else. An id of the same name is the one meant.
    public static func anchorName(of node: EPUBXMLNode) -> String? {
        guard node.name.lowercased() == "a", let name = node["name"], !name.isEmpty else { return nil }
        return name
    }

    /// Every link in a document's body, in the order the renderer numbers them.
    public static func links(in root: EPUBXMLNode) -> [EPUBXMLNode] {
        var found: [EPUBXMLNode] = []
        func walk(_ node: EPUBXMLNode) {
            guard !unreadElements.contains(node.name.lowercased()) else { return }
            if linkHref(of: node) != nil { found.append(node) }
            for child in node.children { walk(child) }
        }
        walk(root.firstDescendant(named: "body") ?? root)
        return found
    }

    /// The words an element carries in one attribute, lowercased, with any
    /// vocabulary prefix taken off: `epub:type="z3998:noteref"` says `noteref`.
    ///
    /// Both spellings of the attribute are read, because `EPUBXML` indexes a
    /// prefixed one under its local name too and books use other prefixes.
    static func words(_ attributes: [String], of node: EPUBXMLNode) -> Set<String> {
        var words: Set<String> = []
        for declared in attributes.compactMap({ node[$0] }) {
            for word in declared.lowercased().split(whereSeparator: \.isWhitespace) {
                words.insert(word.split(separator: ":").last.map(String.init) ?? String(word))
            }
        }
        return words
    }

    /// Whether the publisher marked this link as the number of a note.
    public static func isMarkedNoteReference(_ node: EPUBXMLNode) -> Bool {
        words(["epub:type", "type"], of: node).contains("noteref")
            || words(["role"], of: node).contains("doc-noteref")
    }

    /// Whether the publisher marked this link as the way back from a note.
    static func isMarkedBackLink(_ node: EPUBXMLNode) -> Bool {
        words(["epub:type", "type"], of: node).contains("backlink")
            || words(["role"], of: node).contains("doc-backlink")
    }

    /// Whether the publisher marked this element as one note.
    ///
    /// `endnote`, `rearnote` and `note` are deprecated in the EPUB vocabulary
    /// and still occur. The plurals, `footnotes` and `endnotes`, are the lists
    /// that hold them, and are not here.
    static func isMarkedNote(_ node: EPUBXMLNode) -> Bool {
        !words(["epub:type", "type"], of: node)
            .isDisjoint(with: ["footnote", "endnote", "rearnote", "note"])
            || !words(["role"], of: node).isDisjoint(with: ["doc-footnote", "doc-endnote"])
    }
}
