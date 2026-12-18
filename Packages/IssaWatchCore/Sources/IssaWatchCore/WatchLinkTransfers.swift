import Foundation
import IssaCore

// User-info transfers: queued by the system, kept on disk until the other
// device can take them, and delivered in the order they were sent. For what
// must arrive however long it takes, and may arrive twice.

// MARK: - Watch to iPhone

/// What the Watch leaves for the iPhone.
public enum WatchTransfer: WatchLinkTransfer {
    /// A bookmark made on the Watch, as the Watch saved it. Its identifier is
    /// what makes a second delivery of the same one harmless.
    ///
    /// - Parameter owner: the library and account it was made under, so the
    ///   iPhone adds it for that account only, and keeps it until that
    ///   account is signed in there. Nil from a Watch that does not say: a
    ///   build before 1.12.1 (85), or one that has identified no account.
    ///   Two keys beside the annotation, which an older iPhone ignores.
    case bookmarkAdd(Annotation, owner: BookmarkOwner? = nil)
    /// A book handed to an iPhone that could not be reached: it is left
    /// ready there, at the place, for when the iPhone is next picked up.
    case handoffReady(Handoff)

    public var propertyList: [String: Any] {
        switch self {
        case let .bookmarkAdd(annotation, owner):
            var writer = LinkWriter.payload(type: Name.bookmarkAdd)
            writer.set(Key.annotation, try? Self.encoder.encode(annotation))
            writer.set(Key.server, owner?.server)
            writer.set(Key.account, owner?.account)
            return writer.values
        case let .handoffReady(handoff):
            var writer = LinkWriter.payload(type: Name.handoffReady)
            handoff.write(to: &writer)
            return writer.values
        }
    }

    public init(propertyList: [String: Any]) throws {
        let fields = try LinkFields(payload: propertyList)
        switch try fields.type() {
        case Name.bookmarkAdd:
            guard let data = fields.optionalData(Key.annotation),
                  let annotation = try? Self.decoder.decode(Annotation.self, from: data)
            else { throw WatchLinkError.malformed(Key.annotation) }
            // Both keys, or no owner: half an owner is not a reason to lose
            // the bookmark, which is then kept as an older Watch's is.
            let owner = BookmarkOwner(
                server: fields.optionalString(Key.server), account: fields.optionalString(Key.account))
            self = .bookmarkAdd(annotation, owner: owner)
        case Name.handoffReady:
            self = .handoffReady(try Handoff(fields))
        case let other:
            throw WatchLinkError.unknownType(other)
        }
    }

    // The annotation travels as the JSON the model already has, inside the
    // property list, so a bookmark is one shape on the Watch, on the link and
    // on the iPhone. Every choice the coders offer is made here, in one
    // place, because the two ends are different builds and neither may leave
    // one to a default: dates as `Date` writes itself, which comes back the
    // exact instant it went, and a number that is not one written as a word,
    // so a locator holding a NaN costs that field and not the bookmark.
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }

    private enum Name {
        static let bookmarkAdd = "bookmark.add"
        static let handoffReady = "handoff.ready"
    }

    private enum Key {
        static let annotation = "annotation"
        static let server = "server"
        static let account = "account"
    }
}

// MARK: - iPhone to Watch

/// What the iPhone leaves for the Watch: something to do, from the Watch
/// Settings page.
public enum PhoneTransfer: WatchLinkTransfer {
    /// "Remove": take this book off the Watch. Its place is kept.
    ///
    /// - Parameter revision: the revision of the iPhone's switches as this
    ///   was sent, once the book had been switched off in them
    ///   (`DesiredBooks.revision`). A command and the context travel by
    ///   different channels and arrive in either order, and a transfer can
    ///   wait hours for a Watch that is out of reach. Without the number a
    ///   Watch cannot tell a "Remove" sent before the switch went back on
    ///   from one sent after it; with it, a set numbered above this that
    ///   lists the book was switched on later, and the command is out of
    ///   date. Nil from a sender that does not say.
    case remove(bookID: String, revision: Int? = nil)
    /// "Sign out of Watch": forget the sign-in. The Watch's downloads stay.
    case signOut

    public var propertyList: [String: Any] {
        var writer = LinkWriter.payload(type: Self.name)
        switch self {
        case let .remove(bookID, revision):
            writer.set(Key.operation, Operation.remove)
            writer.set(Key.id, bookID)
            writer.set(Key.revision, revision)
        case .signOut:
            writer.set(Key.operation, Operation.signOut)
        }
        return writer.values
    }

    public init(propertyList: [String: Any]) throws {
        let fields = try LinkFields(payload: propertyList)
        let type = try fields.type()
        guard type == Self.name else { throw WatchLinkError.unknownType(type) }
        switch try fields.string(Key.operation) {
        case Operation.remove:
            // A revision that cannot be read is one not said: the book is
            // still named, and the command still stands.
            self = .remove(bookID: try fields.string(Key.id), revision: try? fields.int(Key.revision))
        case Operation.signOut: self = .signOut
        // A command from a later version: refused by name, so the Watch does
        // nothing where it does not know what was asked.
        case let other: throw WatchLinkError.unknownType("\(Self.name) \(other)")
        }
    }

    private static let name = "command"

    private enum Operation {
        static let remove = "remove"
        static let signOut = "signOut"
    }

    private enum Key {
        static let operation = "op"
        static let id = "id"
        static let revision = "rev"
    }
}
