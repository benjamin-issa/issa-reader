import Foundation

/// What the iPhone and the Watch say to each other, as types.
///
/// WatchConnectivity carries property-list dictionaries over four channels,
/// and what may travel on each is not the same. An application context and a
/// user-info transfer are both kept on disk by the system, outside any
/// keychain, until they are delivered and for as long as it likes afterwards;
/// an interactive message and its reply exist only in memory, between two
/// apps that are both running. So the sign-in token travels in exactly one
/// place, the reply to the Watch's own request for it, and the types say so:
/// each payload is a context, a transfer, a message or a reply, and only a
/// reply type has anywhere to hold a token. A transport written against
/// `some WatchLinkContext` or `some WatchLinkTransfer` cannot be handed one.
///
/// | Channel | iPhone to Watch | Watch to iPhone |
/// |---|---|---|
/// | Application context | `PhoneContext` | `WatchContext` |
/// | Message (and its reply) | `PhoneRequest` (`StatusReply`) | `WatchRequest` (`AuthReply`, `HandoffReply`) |
/// | User-info transfer | `PhoneTransfer` | `WatchTransfer` |
///
/// No file is ever transferred: books come from the server.
public enum WatchLink {
    /// The version every payload carries under `v`: the oldest reader that
    /// can understand it.
    ///
    /// A key added later needs no new number, because every reader ignores
    /// the keys it does not know. The number moves only when a payload stops
    /// meaning what this version would take it to mean, and a reader handed a
    /// number above its own refuses the payload rather than misreading it:
    /// the Watch app and the iPhone app arrive as one purchase but update at
    /// different moments.
    public static let version = 1

    /// The key the version travels under.
    static let versionKey = "v"
    /// The key a message, a reply or a transfer names itself under.
    static let typeKey = "t"
}

/// Why a payload was not read.
public enum WatchLinkError: Error, Equatable, Sendable {
    /// Written by a version of the app newer than this one can read.
    case newerVersion(Int)
    /// A key this version needs is missing, or holds something else.
    case malformed(String)
    /// A message, reply or transfer of a kind this version does not know.
    case unknownType(String)
}

/// Anything the link carries.
public protocol WatchLinkPayload: Equatable, Sendable {
    /// The payload as WatchConnectivity carries it, version included.
    var propertyList: [String: Any] { get }

    /// Reads a payload the other side wrote. Keys this version does not know
    /// are ignored.
    ///
    /// - Throws: `WatchLinkError`.
    init(propertyList: [String: Any]) throws
}

/// A payload that may ride in an application context, which the system keeps
/// on disk. No conforming type holds a credential.
public protocol WatchLinkContext: WatchLinkPayload {}

/// A payload that may be queued as a user-info transfer, which the system
/// keeps on disk until it is delivered. No conforming type holds a credential.
public protocol WatchLinkTransfer: WatchLinkPayload {}

/// A payload sent as an interactive message, to an app that is running.
public protocol WatchLinkMessage: WatchLinkPayload {}

/// The answer to an interactive message, handed straight back to the app that
/// asked. The one kind of payload that may hold a credential.
public protocol WatchLinkReply: WatchLinkPayload {}

// MARK: - Reading and writing

/// One dictionary off the link, read key by key.
///
/// Every getter takes the value however the transport left it: a dictionary
/// built in this process holds Swift values, and one that has crossed
/// WatchConnectivity holds `NSNumber`, `NSString` and `NSDictionary`.
struct LinkFields {
    let values: [String: Any]

    init(_ values: [String: Any]) { self.values = values }

    /// The top of a payload: checks the version before anything is read.
    init(payload: [String: Any]) throws {
        guard let version = Self.integer(payload[WatchLink.versionKey]) else {
            throw WatchLinkError.malformed(WatchLink.versionKey)
        }
        guard version <= Int64(WatchLink.version) else {
            throw WatchLinkError.newerVersion(Int(clamping: version))
        }
        guard version >= 1 else { throw WatchLinkError.malformed(WatchLink.versionKey) }
        values = payload
    }

    /// The kind a message, reply or transfer names itself as.
    func type() throws -> String { try string(WatchLink.typeKey) }

    func string(_ key: String) throws -> String {
        guard let value = optionalString(key) else { throw WatchLinkError.malformed(key) }
        return value
    }

    func optionalString(_ key: String) -> String? { values[key] as? String }

    func bool(_ key: String) throws -> Bool {
        guard let value = optionalBool(key) else { throw WatchLinkError.malformed(key) }
        return value
    }

    func optionalBool(_ key: String) -> Bool? { Self.boolean(values[key]) }

    /// A whole number that fits this device's `Int`: a counter, never a size.
    func int(_ key: String) throws -> Int {
        guard let wide = optionalInt64(key), let value = Int(exactly: wide) else {
            throw WatchLinkError.malformed(key)
        }
        return value
    }

    /// A byte count or a timestamp in whole milliseconds, at its full width
    /// whatever the device.
    func int64(_ key: String) throws -> Int64 {
        guard let value = optionalInt64(key) else { throw WatchLinkError.malformed(key) }
        return value
    }

    func optionalInt64(_ key: String) -> Int64? { Self.integer(values[key]) }

    func double(_ key: String) throws -> Double {
        guard let value = optionalDouble(key) else { throw WatchLinkError.malformed(key) }
        return value
    }

    /// Finite, or nothing: a NaN that reached a seek has been persisted as a
    /// place in this app before.
    func optionalDouble(_ key: String) -> Double? { Self.number(values[key]) }

    func fields(_ key: String) throws -> LinkFields {
        guard let value = optionalFields(key) else { throw WatchLinkError.malformed(key) }
        return value
    }

    func optionalFields(_ key: String) -> LinkFields? {
        (values[key] as? [String: Any]).map(LinkFields.init)
    }

    func optionalArray(_ key: String) -> [Any]? { values[key] as? [Any] }

    func optionalData(_ key: String) -> Data? { values[key] as? Data }

    /// One of the two booleans, and not a number that happens to be 0 or 1.
    static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    /// A whole number, from an integer or from a real that is one.
    static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
        let wide = number.int64Value
        // A real with a fraction, or one past sixty-four bits, is not the
        // whole number it would be truncated to.
        guard NSNumber(value: wide) == number else { return nil }
        return wide
    }

    /// A finite number, from a real or an integer.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// Whether a number is one of the two booleans, which bridge to
    /// `NSNumber` like any other and would otherwise read as 0 and 1.
    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

/// A dictionary being built for the link: a key with no value is left out,
/// never written as a placeholder, since a property list has no null.
struct LinkWriter {
    private(set) var values: [String: Any] = [:]

    /// The top of a payload, stamped with the version.
    static func payload(type: String? = nil) -> LinkWriter {
        var writer = LinkWriter()
        writer.values[WatchLink.versionKey] = WatchLink.version
        if let type { writer.values[WatchLink.typeKey] = type }
        return writer
    }

    mutating func set(_ key: String, _ value: String?) { if let value { values[key] = value } }
    mutating func set(_ key: String, _ value: Bool?) { if let value { values[key] = value } }
    mutating func set(_ key: String, _ value: Int?) { if let value { values[key] = value } }
    mutating func set(_ key: String, _ value: Int64?) { if let value { values[key] = NSNumber(value: value) } }
    mutating func set(_ key: String, _ value: Double?) { if let value { values[key] = value } }
    mutating func set(_ key: String, _ value: Data?) { if let value { values[key] = value } }
    mutating func set(_ key: String, _ value: [String: Any]?) { if let value { values[key] = value } }
    mutating func set(_ key: String, _ value: [Any]?) { if let value { values[key] = value } }
}
