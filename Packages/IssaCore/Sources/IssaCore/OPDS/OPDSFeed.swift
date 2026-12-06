import Foundation

/// One page of an OPDS catalog, whichever generation wrote it.
///
/// OPDS 1.x is an Atom feed and OPDS 2.0 a JSON document; both are read into
/// this, so nothing above the parsers knows which a catalog speaks. Everything
/// here came from a server the reader typed an address for and nothing else
/// vouches for: every URL has been resolved against the feed's own address
/// and is `http` or `https`, every string has been cut to a length a list
/// can draw, and a field the feed left out is empty rather than a failure.
public struct OPDSFeed: Equatable, Sendable {
    /// Whether a page lists places to go or books to get. A page that does
    /// both — OPDS 2.0 allows it, and sloppy 1.x feeds do it — counts as an
    /// acquisition feed: its entries each say which they are.
    public enum Kind: String, Equatable, Sendable {
        case navigation
        case acquisition
    }

    public var title: String
    public var kind: Kind
    public var entries: [OPDSEntry]
    /// The page after this one, when the catalog pages its lists.
    public var next: URL?
    /// How to search this catalog, when it says how.
    public var search: OPDSSearchLink?
    /// The catalog's first page.
    public var start: URL?
    /// The page this one was reached from.
    public var up: URL?

    public init(
        title: String,
        kind: Kind,
        entries: [OPDSEntry] = [],
        next: URL? = nil,
        search: OPDSSearchLink? = nil,
        start: URL? = nil,
        up: URL? = nil,
    ) {
        self.title = title
        self.kind = kind
        self.entries = entries
        self.next = next
        self.search = search
        self.start = start
        self.up = up
    }
}

/// One row of a feed: somewhere to go, or a book.
public struct OPDSEntry: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        /// Another page of the catalog.
        case navigation(URL)
        /// A book, with every way the catalog offers to get it.
        case publication([OPDSAcquisitionLink])
    }

    /// The entry's own identifier, or, for a feed that gave none, the address
    /// it points at. Never empty.
    public var id: String
    public var title: String
    public var authors: [String]
    /// Plain text: a feed's HTML is stripped before it gets here.
    public var summary: String?
    public var cover: URL?
    public var thumbnail: URL?
    public var content: Content
    /// The heading this entry sits under, for an OPDS 2.0 page laid out in
    /// groups. Nil everywhere else.
    public var group: String?

    public init(
        id: String,
        title: String,
        authors: [String] = [],
        summary: String? = nil,
        cover: URL? = nil,
        thumbnail: URL? = nil,
        content: Content,
        group: String? = nil,
    ) {
        self.id = id
        self.title = title
        self.authors = authors
        self.summary = summary
        self.cover = cover
        self.thumbnail = thumbnail
        self.content = content
        self.group = group
    }

    /// Whether this is a book rather than a place to go.
    public var isPublication: Bool {
        if case .publication = content { return true }
        return false
    }

    /// The one link this book can be downloaded through, or nil when the
    /// catalog offers it only in ways this app does not take: another format,
    /// or a link that lends, sells or samples (`OPDSAcquisitionLink.isDownloadableEPUB`).
    /// An entry with no such link is shown as "Not supported".
    public var download: OPDSAcquisitionLink? {
        guard case let .publication(links) = content else { return nil }
        return links.first(where: \.isDownloadableEPUB)
    }

    /// The smaller picture where the feed gave one, for a row; else the cover.
    public var listImage: URL? { thumbnail ?? cover }

    /// "Mary Shelley", "Jacob Grimm, Wilhelm Grimm".
    public var byline: String { authors.joined(separator: ", ") }
}

/// One way a catalog offers to get a book.
public struct OPDSAcquisitionLink: Equatable, Sendable {
    /// The two relations that hand over the file itself, to anyone who may
    /// read the feed. Every other acquisition relation — borrow, buy, sample,
    /// subscribe — starts a transaction this app does not carry out.
    public static let acquisition = "http://opds-spec.org/acquisition"
    public static let openAccess = "http://opds-spec.org/acquisition/open-access"
    /// The only format this app opens.
    public static let epubType = "application/epub+zip"

    public var url: URL
    /// The media type the feed states for the file, parameters and all.
    public var type: String?
    public var rel: String
    /// The file's size in bytes, when the feed states one.
    public var size: Int64?

    public init(url: URL, type: String?, rel: String, size: Int64? = nil) {
        self.url = url
        self.type = type
        self.rel = rel
        self.size = size
    }

    /// The format rule: an EPUB, offered outright.
    ///
    /// By the stated type and relation alone. A link with no type is not
    /// guessed at from its file name, and a PDF, MOBI or kepub is refused
    /// however it is offered: the file would be fetched only to be turned
    /// away by the importer.
    public var isDownloadableEPUB: Bool {
        guard rel == Self.acquisition || rel == Self.openAccess, let type else { return false }
        let media = type.split(separator: ";", maxSplits: 1).first.map(String.init) ?? type
        return media.trimmingCharacters(in: .whitespaces).lowercased() == Self.epubType
    }
}

/// How a catalog says it can be searched.
public enum OPDSSearchLink: Equatable, Sendable {
    /// An OpenSearch description document, which has to be fetched to learn
    /// the address a search is sent to.
    case description(URL)
    /// The address itself, with a placeholder for the words: OpenSearch's
    /// `{searchTerms}` or OPDS 2.0's `{?query}`. Kept as written, since a
    /// template is not a URL until it is filled in, with the feed's address to
    /// resolve it against.
    case template(String, base: URL)
}

/// What a catalog's document could not be read as.
public enum OPDSError: Error, Equatable, Sendable {
    /// Nothing answered: no route, refused, timed out, or TLS failed.
    case unreachable
    /// Something answered, and it is not an OPDS catalog: a web page, an
    /// error status, a feed that will not parse.
    case notACatalog
    /// The catalog wants a username and password, and was sent none or
    /// refused the ones it was sent.
    case signInRequired
    /// The catalog wants a kind of sign-in this app does not do: OAuth, a
    /// library card flow, a bearer token.
    case unsupportedSignIn
    /// The catalog's server said it had a problem of its own (a 5xx).
    case server(status: Int)
    /// The answer was larger than a feed, a cover or a book is allowed to be.
    case tooLarge
    /// A book's link gave something that is not an EPUB file.
    case notABook
    /// The download was stopped before it finished.
    case cancelled
}
