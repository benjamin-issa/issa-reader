import Foundation
import IssaCore

/// Reads OPDS 2.0: a catalog page written as JSON.
///
/// Into the same model as the Atom reader, so a list cannot tell the two
/// apart. Read through `JSONSerialization` rather than `Codable`, because
/// half the format's fields come in more than one shape — a relation is a
/// string or a list of them, an author a string, an object or a list of
/// either — and a document with one field in a shape nobody expected should
/// lose that field, not the page.
public enum OPDS2 {
    /// - Parameter url: the address the document was served from.
    /// - Throws: `OPDSError.notACatalog` for JSON that is not a catalog page.
    public static func feed(from data: Data, url: URL) throws -> OPDSFeed {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let metadata = root["metadata"] as? [String: Any],
              ["links", "navigation", "publications", "groups"].contains(where: { root[$0] is [Any] })
        else { throw OPDSError.notACatalog }

        var entries: [OPDSEntry] = []
        var seen: Set<String> = []
        func add(_ found: [OPDSEntry]) {
            for entry in found where entries.count < OPDSAtom.maximumEntries && seen.insert(entry.id).inserted {
                entries.append(entry)
            }
        }
        add(collection(root, base: url, group: nil))
        for case let group as [String: Any] in (root["groups"] as? [Any] ?? []).prefix(200) {
            let title = (group["metadata"] as? [String: Any]).flatMap { string($0["title"]) }
            add(collection(group, base: url, group: title.map { OPDSText.line($0) }))
        }

        let links = self.links(root["links"], base: url)
        return OPDSFeed(
            title: OPDSText.line(string(metadata["title"]) ?? ""),
            kind: entries.contains(where: \.isPublication) ? .acquisition : .navigation,
            entries: entries,
            next: links.first { $0.rels.contains("next") }?.url,
            search: search(in: links, base: url),
            start: links.first { $0.rels.contains("start") }?.url,
            up: links.first { $0.rels.contains("up") }?.url)
    }

    // MARK: - Collections

    /// The places and the books one collection lists: the page itself, or one
    /// of its groups.
    private static func collection(_ object: [String: Any], base: URL, group: String?) -> [OPDSEntry] {
        let places = links(object["navigation"], base: base).compactMap { link -> OPDSEntry? in
            guard let url = link.url else { return nil }
            return OPDSEntry(
                id: url.absoluteString,
                title: link.title.isEmpty ? "Untitled" : link.title,
                content: .navigation(url),
                group: group)
        }
        let books = (object["publications"] as? [Any] ?? []).prefix(OPDSAtom.maximumEntries)
            .compactMap { ($0 as? [String: Any]).flatMap { publication($0, base: base, group: group) } }
        return places + books
    }

    private static func publication(_ object: [String: Any], base: URL, group: String?) -> OPDSEntry? {
        let metadata = object["metadata"] as? [String: Any] ?? [:]
        let links = self.links(object["links"], base: base)
        let acquisitions = links.flatMap { link -> [OPDSAcquisitionLink] in
            guard let url = link.url,
                  let rel = link.rels.first(where: { $0.hasPrefix(OPDSAtom.acquisitionPrefix) })
            else { return [] }
            return [OPDSAcquisitionLink(url: url, type: link.type.isEmpty ? nil : link.type, rel: rel)]
        }

        let title = OPDSText.line(string(metadata["title"]) ?? "")
        var id = OPDSText.line(string(metadata["identifier"]) ?? "", limit: 1000)
        if id.isEmpty {
            id = links.first { $0.rels.contains("self") }?.url?.absoluteString
                ?? acquisitions.first?.url.absoluteString ?? title
        }
        guard !id.isEmpty else { return nil }

        // Widest first where the catalog gave sizes; as listed where it did
        // not, which by convention is the cover first.
        let images = self.links(object["images"], base: base).filter { $0.url != nil }
        let sized = images.filter { $0.width != nil }.sorted { ($0.width ?? 0) > ($1.width ?? 0) }
        let cover = sized.first ?? images.first
        let thumbnail = sized.count > 1 ? sized.last : nil

        let summary = string(metadata["description"]).map { OPDSText.plain($0) }.flatMap { $0.isEmpty ? nil : $0 }
        return OPDSEntry(
            id: id,
            title: title.isEmpty ? "Untitled" : title,
            authors: Array(names(metadata["author"]).prefix(OPDSAtom.maximumAuthors)),
            summary: summary,
            cover: cover?.url,
            thumbnail: thumbnail?.url,
            content: .publication(acquisitions),
            group: group)
    }

    // MARK: - Links

    private struct Link {
        let rels: [String]
        let type: String
        let href: String
        let url: URL?
        let title: String
        let isTemplated: Bool
        let width: Double?
    }

    private static func links(_ value: Any?, base: URL) -> [Link] {
        (value as? [Any] ?? []).prefix(OPDSAtom.maximumEntries).compactMap { item in
            guard let object = item as? [String: Any], let href = object["href"] as? String else { return nil }
            let rels: [String] = switch object["rel"] {
            case let one as String: [one]
            case let many as [Any]: many.compactMap { $0 as? String }
            default: []
            }
            let isTemplated = object["templated"] as? Bool ?? false
            return Link(
                rels: rels,
                type: (object["type"] as? String ?? "").lowercased(),
                href: href,
                // A template is not an address until it is filled in.
                url: isTemplated ? nil : OPDSAtom.resolve(href, against: base),
                title: OPDSText.line(string(object["title"]) ?? ""),
                isTemplated: isTemplated,
                width: (object["width"] as? NSNumber)?.doubleValue)
        }
    }

    private static func search(in links: [Link], base: URL) -> OPDSSearchLink? {
        let offered = links.filter { $0.rels.contains("search") }
        if let direct = offered.first(where: { OPDSSearch.hasTerms($0.href) }) {
            return .template(direct.href, base: base)
        }
        if let described = offered.first(where: { $0.type.contains("opensearchdescription") }),
           let url = described.url {
            return .description(url)
        }
        return nil
    }

    // MARK: - Values that come in several shapes

    /// A string, or the first value of a language map (`{"en": "…"}`).
    private static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: text
        case let localized as [String: Any]:
            (localized["en"] as? String) ?? localized.keys.sorted().lazy.compactMap { localized[$0] as? String }.first
        default: nil
        }
    }

    /// Contributors: a name, an object with a `name`, or a list of either.
    private static func names(_ value: Any?) -> [String] {
        let found: [String] = switch value {
        case let many as [Any]: many.prefix(OPDSAtom.maximumAuthors).flatMap { names($0) }
        case let person as [String: Any] where person["name"] != nil: [string(person["name"])].compactMap(\.self)
        default: [string(value)].compactMap(\.self)
        }
        return found.map { OPDSText.line($0, limit: 200) }.filter { !$0.isEmpty }
    }
}

/// Reads whatever a catalog served, in whichever generation it speaks.
///
/// The `OPDSDecoding` the apps hand to `OPDSClient`.
public struct OPDSDocuments: OPDSDecoding {
    public init() {}

    enum Format: Equatable {
        case atom
        case json
    }

    /// Which reader a body goes to: by its first byte where that settles it,
    /// since catalogs serve Atom as `text/xml`, JSON as `text/plain` and
    /// either as nothing at all; by the content type otherwise.
    static func format(of data: Data, contentType: String?) -> Format? {
        var bytes = data.prefix(512)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        switch bytes.first(where: { !$0.isASCIIWhitespace }) {
        case UInt8(ascii: "<"): return .atom
        case UInt8(ascii: "{"): return .json
        default: break
        }
        let type = contentType?.lowercased() ?? ""
        if type.contains("json") { return .json }
        if type.contains("xml") { return .atom }
        return nil
    }

    public func feed(from data: Data, contentType: String?, url: URL) throws -> OPDSFeed {
        switch Self.format(of: data, contentType: contentType) {
        case .atom: try OPDSAtom.feed(from: data, url: url)
        case .json: try OPDS2.feed(from: data, url: url)
        case nil: throw OPDSError.notACatalog
        }
    }

    public func searchTemplate(fromDescription data: Data) -> String? {
        OpenSearchDescription.template(from: data)
    }
}

private extension UInt8 {
    var isASCIIWhitespace: Bool { self == 0x20 || self == 0x09 || self == 0x0A || self == 0x0D }
}
