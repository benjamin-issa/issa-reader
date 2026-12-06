import Foundation

/// A size in bytes the server sent, read as this device's `Int` where it fits
/// one and as nothing where it does not.
///
/// A book's `fileSize` is declared `Int?`, and on every iPhone, iPad, Mac and
/// Apple TV an `Int` holds any size a file can have. The Watch is the
/// exception: older ones run `arm64_32`, where `Int` is 32 bits, and a
/// read-along of 2 GB or more does not fit. Decoding it as `Int` threw, the
/// throw failed the format, the format failed its `Book`, and the whole
/// catalogue stopped refreshing over one large book. That is the trade
/// `CoverReference` already refuses for a cover, and a size is no more worth
/// a book than a cover is.
///
/// So the number is decoded at its full width and narrowed afterwards. The
/// wrapped value stays the `Int?` every caller already reads: nil for a size
/// that is absent, and nil for one this device cannot count to. The projected
/// value (`$fileSize`) is the size as the server gave it, for the code that
/// has to tell those two apart: the Watch refusing a book too long for it.
///
/// On a 64-bit device nothing changes: the same numbers decode to the same
/// values, the same input is refused, and the same JSON is written back.
@propertyWrapper
public struct PlatformByteCount: Hashable, Sendable {
    /// The size at its full width, or nil where none was given.
    public var projectedValue: Int64?

    public var wrappedValue: Int? {
        get { projectedValue.flatMap { Self.narrowed($0) } }
        set { projectedValue = newValue.map(Int64.init) }
    }

    public init(wrappedValue: Int?) {
        projectedValue = wrappedValue.map(Int64.init)
    }

    /// A 64-bit count as a narrower integer, or nil where it does not fit.
    ///
    /// - Parameter width: `Int` wherever a size is read; a narrower type only
    ///   so a test on a 64-bit machine can stand where a 32-bit one would.
    static func narrowed<Width: FixedWidthInteger>(_ count: Int64, to width: Width.Type = Int.self) -> Width? {
        Width(exactly: count)
    }
}

// Synthesised `Codable` hands a wrapped property to the keyed container as the
// wrapper type. These two overloads, more specific than the generic ones it
// would otherwise pick, are what keep the wire shape that of a plain optional
// number: an absent or null key is no size and not an error, and no size is
// written as no key and not as `null`. Public, so a model in another module
// that wraps a size this way decodes the same.

public extension KeyedDecodingContainer {
    func decode(_: PlatformByteCount.Type, forKey key: Key) throws -> PlatformByteCount {
        var count = PlatformByteCount(wrappedValue: nil)
        count.projectedValue = try decodeIfPresent(Int64.self, forKey: key)
        return count
    }
}

public extension KeyedEncodingContainer {
    mutating func encode(_ value: PlatformByteCount, forKey key: Key) throws {
        try encodeIfPresent(value.projectedValue, forKey: key)
    }
}

// Reached only by a container that is not keyed, which no model here is; the
// keyed overloads above are what every `fileSize` goes through.
extension PlatformByteCount: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        projectedValue = container.decodeNil() ? nil : try container.decode(Int64.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let projectedValue {
            try container.encode(projectedValue)
        } else {
            try container.encodeNil()
        }
    }
}
