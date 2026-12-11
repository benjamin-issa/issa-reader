import Foundation

/// Building the address a catalog search is sent to.
///
/// Catalogs say how in two dialects. OpenSearch, which OPDS 1.x borrows,
/// writes `…/search?q={searchTerms}&page={startPage?}`; OPDS 2.0 writes a URI
/// template, `…/search{?query}`. Both are filled in here, by one small
/// expander that knows the handful of names either uses, so nothing above it
/// has to know which dialect a catalog speaks.
public enum OPDSSearch {
    /// The search address for `query`, or nil when the template has no place
    /// for the words, or fills in to something that is not a web address.
    ///
    /// - Parameter base: the address of the document the template came from,
    ///   for a template written relative to it.
    public static func url(template: String, base: URL, query: String) -> URL? {
        guard hasTerms(template) else { return nil }
        let filled = expand(template, query: query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let url = URL(string: filled, relativeTo: base)?.absoluteURL, url.isWebLink else { return nil }
        return url
    }

    /// Whether a template has somewhere to put the words.
    public static func hasTerms(_ template: String) -> Bool {
        expressions(in: template).contains { $0.names.contains(where: termNames.contains) }
    }

    /// The names the reader's words go under: OpenSearch's and OPDS 2.0's.
    private static let termNames: Set<String> = ["searchTerms", "query"]

    /// What OpenSearch's other parameters are given when a template insists
    /// on them. One marked optional (`{startPage?}`) is left empty instead.
    private static let defaults: [String: String] = [
        "startPage": "1", "startIndex": "1", "count": "20",
        "language": "*", "inputEncoding": "UTF-8", "outputEncoding": "UTF-8",
    ]

    private struct Expression {
        let range: Range<String.Index>
        /// `?` or `&` for a URI template's form-style expansion; nil for a
        /// plain substitution.
        let form: Character?
        let names: [String]
        /// OpenSearch's trailing `?`, by name.
        let optional: Set<String>
    }

    private static func expressions(in template: String) -> [Expression] {
        var found: [Expression] = []
        var index = template.startIndex
        while let open = template[index...].firstIndex(of: "{"),
              let close = template[open...].firstIndex(of: "}") {
            var inside = template[template.index(after: open) ..< close]
            var form: Character?
            if let first = inside.first, "?&".contains(first) {
                form = first
                inside = inside.dropFirst()
            } else if let first = inside.first, "+#./;".contains(first) {
                inside = inside.dropFirst()
            }
            var names: [String] = []
            var optional: Set<String> = []
            for raw in inside.split(separator: ",") {
                var name = String(raw)
                // OpenSearch marks a parameter it can do without: `{startPage?}`.
                let isOptional = name.hasSuffix("?")
                if isOptional { name.removeLast() }
                // A URI template's modifiers: `{query*}`, `{query:20}`.
                if let colon = name.firstIndex(of: ":") { name = String(name[..<colon]) }
                if name.hasSuffix("*") { name.removeLast() }
                if isOptional { optional.insert(name) }
                names.append(name)
            }
            found.append(Expression(
                range: open ..< template.index(after: close), form: form, names: names, optional: optional))
            index = template.index(after: close)
        }
        return found
    }

    private static func expand(_ template: String, query: String) -> String {
        var out = ""
        var index = template.startIndex
        for expression in expressions(in: template) {
            out += template[index ..< expression.range.lowerBound]
            index = expression.range.upperBound
            func value(_ name: String) -> String? {
                if termNames.contains(name) { return encode(query) }
                if expression.optional.contains(name) { return nil }
                return defaults[name].map(encode)
            }
            if let form = expression.form {
                let pairs = expression.names.compactMap { name in value(name).map { "\(name)=\($0)" } }
                if !pairs.isEmpty { out += String(form) + pairs.joined(separator: "&") }
            } else {
                out += expression.names.compactMap(value).joined(separator: ",")
            }
        }
        out += template[index...]
        return out
    }

    /// Percent-encoded down to the unreserved characters, so the words cannot
    /// add a parameter, a path segment or a fragment of their own.
    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// RFC 3986's unreserved set, ASCII only: `CharacterSet.alphanumerics`
    /// would let every accented letter through unencoded.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
