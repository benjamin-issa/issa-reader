import Foundation
import IssaCore

/// Reads OPDS 1.x: a catalog page written as an Atom feed.
///
/// Forgiving about everything but being a feed. Catalogs in the wild leave
/// out ids, types and relations, write links relative to wherever they were
/// served from, and put HTML in their summaries; each of those has an answer
/// here, and an entry that still cannot be made sense of is left out rather
/// than failing the page. Nothing in a feed is trusted: links that are not
/// `http` or `https` are dropped, text is stripped to plain text and cut to
/// length, and a page is cut off at `maximumEntries`.
public enum OPDSAtom {
    /// The most rows one page may add to a list.
    public static let maximumEntries = 2000
    /// The most links read from one entry, and people from one byline.
    static let maximumLinks = 64
    static let maximumAuthors = 20

    /// - Parameter url: the address the feed was served from.
    /// - Throws: `OPDSError.notACatalog` for anything that is not an Atom feed.
    public static func feed(from data: Data, url: URL) throws -> OPDSFeed {
        guard let root = try? parse(data), root.name == "feed" else { throw OPDSError.notACatalog }
        let base = rebased(url, by: root)
        let links = root.children("link").prefix(maximumLinks).map { Link($0, base: base) }

        var entries: [OPDSEntry] = []
        var seen: Set<String> = []
        for node in root.children("entry").prefix(maximumEntries) {
            guard let entry = entry(node, base: base), seen.insert(entry.id).inserted else { continue }
            entries.append(entry)
        }

        return OPDSFeed(
            title: OPDSText.line(root.firstChild("title").map(text(of:)) ?? ""),
            kind: kind(of: links, entries: entries),
            entries: entries,
            next: links.first { $0.rel == "next" }?.url,
            search: search(in: links, base: base),
            start: links.first { $0.rel == "start" }?.url,
            up: links.first { $0.rel == "up" }?.url)
    }

    /// A catalog's XML, read as forgivingly as its contents are.
    ///
    /// Servers that build their pages from templates print blank lines or a
    /// byte-order mark ahead of the declaration, which `XMLParser` refuses as
    /// a declaration not at the start; and they write HTML's named entities
    /// bare, `&nbsp;` and `&eacute;`, which XML does not define. Either fails
    /// the whole page, so both are put right before it is parsed.
    static func parse(_ data: Data) throws -> EPUBXMLNode {
        let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
        var start = data.startIndex
        while start < data.endIndex {
            if data[start...].starts(with: mark) {
                start += mark.count
            } else if [0x20, 0x09, 0x0A, 0x0D].contains(data[start]) {
                start += 1
            } else {
                break
            }
        }
        return try EPUBXML.parse(Data(data[start...]), substitutingHTMLEntities: true)
    }

    // MARK: - Links

    static let acquisitionPrefix = "http://opds-spec.org/acquisition"
    /// The relations a cover has gone by, OPDS's own and the Stanza names
    /// older servers still write.
    private static let coverRelations: Set<String> = [
        "http://opds-spec.org/image", "http://opds-spec.org/cover", "x-stanza-cover-image",
    ]
    private static let thumbnailRelations: Set<String> = [
        "http://opds-spec.org/image/thumbnail", "http://opds-spec.org/thumbnail",
        "x-stanza-cover-image-thumbnail",
    ]

    private struct Link {
        let rel: String
        /// The media type as written, in lower case, parameters included.
        let type: String
        /// The `href` as written, for a search template, which is not a URL.
        let href: String
        /// The `href` resolved against the feed, when it is a web address.
        let url: URL?
        let length: Int64?

        init(_ node: EPUBXMLNode, base: URL) {
            rel = (node["rel"] ?? "").trimmingCharacters(in: .whitespaces)
            type = (node["type"] ?? "").lowercased()
            href = (node["href"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            url = OPDSAtom.resolve(href, against: base)
            length = node["length"].flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil }
        }

        var isAcquisition: Bool { rel.hasPrefix(OPDSAtom.acquisitionPrefix) }
        /// A link to another page of a catalog, by its type: a feed, in
        /// either generation, and not a single entry's own document.
        var isFeed: Bool {
            (type.contains("application/atom+xml") && !type.contains("type=entry"))
                || type.contains("application/opds+json")
        }
    }

    /// A feed's or an entry's `href`, made absolute. Nil for anything that is
    /// not a web address once resolved: `javascript:`, `file:`, `data:`.
    static func resolve(_ href: String, against base: URL) -> URL? {
        guard !href.isEmpty, let url = URL(string: href, relativeTo: base)?.absoluteURL, url.isWebLink
        else { return nil }
        return url
    }

    /// The address relative links are read against: the feed's own, moved by
    /// an `xml:base` when the element carries one.
    private static func rebased(_ url: URL, by node: EPUBXMLNode) -> URL {
        guard let written = node["xml:base"] else { return url }
        return resolve(written, against: url) ?? url
    }

    private static func search(in links: [Link], base: URL) -> OPDSSearchLink? {
        let offered = links.filter { $0.rel == "search" }
        // The address itself, where the feed gives it, saves fetching the
        // description that would only repeat it.
        if let direct = offered.first(where: { $0.isFeed && OPDSSearch.hasTerms($0.href) }) {
            return .template(direct.href, base: base)
        }
        if let described = offered.first(where: { $0.type.contains("opensearchdescription") }),
           let url = described.url {
            return .description(url)
        }
        return nil
    }

    private static func kind(of links: [Link], entries: [OPDSEntry]) -> OPDSFeed.Kind {
        if entries.contains(where: \.isPublication) { return .acquisition }
        let own = links.first { $0.rel == "self" }?.type ?? ""
        return own.contains("kind=acquisition") ? .acquisition : .navigation
    }

    // MARK: - Entries

    private static func entry(_ node: EPUBXMLNode, base feedBase: URL) -> OPDSEntry? {
        let base = rebased(feedBase, by: node)
        let links = node.children("link").prefix(maximumLinks).map { Link($0, base: base) }

        let content: OPDSEntry.Content
        if links.contains(where: \.isAcquisition) {
            // A book, whatever else it links to. One whose every link is
            // unusable is still listed, as a book this app cannot get.
            content = .publication(links.filter(\.isAcquisition).compactMap { link in
                link.url.map {
                    OPDSAcquisitionLink(
                        url: $0, type: link.type.isEmpty ? nil : link.type, rel: link.rel, size: link.length)
                }
            })
        } else if let target = navigationTarget(in: links) {
            content = .navigation(target)
        } else {
            return nil
        }

        let title = OPDSText.line(node.firstChild("title").map(text(of:)) ?? "")
        var id = OPDSText.line(node.firstChild("id")?.allText ?? "", limit: 1000)
        if id.isEmpty {
            switch content {
            case let .navigation(url): id = url.absoluteString
            case let .publication(found): id = found.first?.url.absoluteString ?? title
            }
        }
        guard !id.isEmpty else { return nil }

        var people = node.children("author").compactMap { $0.firstChild("name").map(text(of:)) }
        if people.isEmpty { people = node.children("creator").map(text(of:)) }
        let authors = people.map { OPDSText.line($0, limit: 200) }.filter { !$0.isEmpty }

        let summary = [node.firstChild("summary"), node.firstChild("content")]
            .compactMap { $0.map(text(of:)) }
            .map { OPDSText.plain($0) }
            .first { !$0.isEmpty }

        return OPDSEntry(
            id: id,
            title: title.isEmpty ? "Untitled" : title,
            authors: Array(authors.prefix(maximumAuthors)),
            summary: summary,
            cover: links.first { coverRelations.contains($0.rel) }?.url,
            thumbnail: links.first { thumbnailRelations.contains($0.rel) }?.url,
            content: content)
    }

    /// Where an entry that is not a book leads.
    ///
    /// In the order a tidy catalog would say it, down to the least a sloppy
    /// one gets away with: a subsection, a link typed as a catalog page, any
    /// link typed as a feed, and last a link that says nothing about itself
    /// at all. A link typed as a web page is never followed: it is not a
    /// page of the catalog.
    private static func navigationTarget(in links: [Link]) -> URL? {
        let usable = links.filter { $0.url != nil && $0.rel != "self" && !$0.type.hasPrefix("image/") }
        let choice = usable.first { $0.rel == "subsection" && !$0.type.contains("html") }
            ?? usable.first { $0.isFeed && $0.type.contains("opds-catalog") }
            ?? usable.first(where: \.isFeed)
            ?? usable.first { $0.type.isEmpty && ($0.rel.isEmpty || $0.rel == "alternate") }
        return choice?.url
    }

    // MARK: - Text

    private static let blocks: Set<String> = ["p", "div", "li", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6"]

    /// An element's text, with the paragraph breaks its XHTML children would
    /// have drawn: `content type="xhtml"` arrives as elements, not as markup
    /// in a string, and read flat its paragraphs run together.
    private static func text(of node: EPUBXMLNode) -> String {
        guard !node.children.isEmpty else { return node.text }
        var out = node.text
        for child in node.children {
            let name = child.name.lowercased()
            if name == "br" { out += "\n" }
            let isBlock = blocks.contains(name)
            if isBlock { out += "\n\n" }
            out += text(of: child)
            if isBlock { out += "\n\n" }
            out += child.tail
        }
        return out
    }
}

/// Reads an OpenSearch description document for the one thing a catalog
/// needs from it: the address a search is sent to.
public enum OpenSearchDescription {
    /// The template for catalog results, as written, or nil when the
    /// document offers none.
    ///
    /// A description usually lists several: a web page of results, an RSS
    /// feed, suggestions as you type. Only one that answers with a catalog
    /// page is any use here, preferring the one that says so outright.
    public static func template(from data: Data) -> String? {
        guard let root = try? OPDSAtom.parse(data), root.name.lowercased() == "opensearchdescription"
        else { return nil }
        let offered = root.children.filter { $0.name.lowercased() == "url" }.prefix(32).compactMap {
            node -> (template: String, rank: Int)? in
            let type = (node["type"] ?? "").lowercased()
            let relations = (node["rel"] ?? "results").lowercased().split(separator: " ")
            guard relations.contains("results"), let template = node["template"],
                  OPDSSearch.hasTerms(template)
            else { return nil }
            if type.contains("application/atom+xml") {
                return (template, type.contains("opds-catalog") ? 3 : 2)
            }
            return type.contains("application/opds+json") ? (template, 2) : nil
        }
        return offered.max { $0.rank < $1.rank }?.template
    }
}
