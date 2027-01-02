import Foundation
import Synchronization

/// A reading or listening place as Storyteller 3 keeps one, and as
/// `/api/v3/books/{uuid}/progress` takes and returns it.
///
/// A place here is a list of references into the book's own files:
///
/// - `OEBPS/text/ch01.xhtml#char=4596`, so many characters into a chapter's file
///   (`ReadiumLocator.Locations.sourceOffset`);
/// - `OEBPS/text/ch01.xhtml#ch01-s40`, an element in it;
/// - `Audio/01.mp3#t=12.5`, so many seconds into an audio file.
///
/// The server works out the rest from whichever it is given: where the same
/// words are in the book's other edition, the audio that speaks them, and the
/// older kind of position, which `GET /api/v2/books` goes on carrying.
///
/// Verified against a running 3.0.1. What the older route does with a place is
/// why this one is used where there is one: it has to guess which edition the
/// place is in. Which places go which way is in `ProgressService.send`.
public struct ProgressDocument: Codable, Hashable, Sendable {
    /// What saved the place. The server keeps it and shows it to no one yet; its
    /// own app sends the device's name here.
    public struct Device: Codable, Hashable, Sendable {
        /// A URI. Anything else is refused.
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public var title: String?
    /// When the reader was there, in ISO 8601, to the millisecond. A place older
    /// than the one the server holds is refused with a 409.
    public var modified: String
    public var device: Device
    /// How far through the book, 0...1.
    public var progression: Double
    public var references: [String]

    public init(title: String?, modified: String, device: Device, progression: Double, references: [String]) {
        self.title = title
        self.modified = modified
        self.device = device
        self.progression = progression
        self.references = references
    }

    /// The place a locator names, or nil when it names none the server could
    /// find in the book again: a fraction of a chapter and nothing else.
    public init?(
        _ locator: ReadiumLocator, timestamp: Double, device: Device = ProgressDevice.current,
    ) {
        guard let path = Self.path(locator.href), let modified = Self.string(fromMilliseconds: timestamp)
        else { return nil }
        let reference: String
        if locator.isAudioScaled {
            guard let time = locator.audioOffset.flatMap(ReadiumLocator.fragment(atSeconds:)) else { return nil }
            reference = "\(path)#\(time)"
        } else if let offset = locator.locations?.sourceOffset, offset >= 0 {
            // By itself. The element this app names is the first to *begin* on
            // the page, which is not where the page does, and the server works
            // out the one the character is in.
            reference = "\(path)#char=\(offset)"
        } else if let element = locator.sentenceID,
                  let fragment = element.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
                  // Not one the server would read as something else.
                  !element.isEmpty, !element.contains("="), !element.contains("(") {
            reference = "\(path)#\(fragment)"
        } else {
            return nil
        }
        self.init(
            title: locator.title, modified: modified, device: device,
            progression: locator.totalProgression?.asProgression ?? 0, references: [reference])
    }

    /// The place as the rest of the app knows one, or nil when nothing in it is
    /// a place this app can find.
    public func position(in format: BookFormat) -> StoredPosition? {
        guard let timestamp = Self.milliseconds(from: modified) else { return nil }
        let places = references.compactMap(Reference.init)
        let locator: ReadiumLocator
        if format == .audiobook {
            guard let audio = places.first(where: { $0.seconds != nil }), let seconds = audio.seconds,
                  let time = ReadiumLocator.fragment(atSeconds: seconds) else { return nil }
            locator = ReadiumLocator(
                href: audio.path, type: Self.audioType(of: audio.path), title: title,
                locations: .init(fragments: [time], totalProgression: progression))
        } else {
            let character = places.first { $0.character != nil }
            let element = places.first { $0.element != nil && (character == nil || $0.path == character?.path) }
            guard let path = character?.path ?? element?.path else { return nil }
            locator = ReadiumLocator(
                href: path, type: "application/xhtml+xml", title: title,
                locations: .init(
                    // The sentence, in a read-along, is what the audio is found
                    // by. In an ebook it is whatever element came before, a
                    // chapter's heading more often than not, and would be taken
                    // for where the page begins.
                    fragments: format == .readaloud || character == nil ? element?.element.map { [$0] } : nil,
                    totalProgression: progression,
                    sourceOffset: character?.character))
        }
        return StoredPosition(locator: locator, timestamp: timestamp)
    }

    /// One reference, taken apart.
    private struct Reference {
        let path: String
        var character: Int?
        var element: String?
        var seconds: TimeInterval?

        init?(_ reference: String) {
            let parts = reference.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            path = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let fragment = String(parts[1])
            if fragment.hasPrefix("char=") {
                // A range is allowed, and begins where the place is.
                let first = fragment.dropFirst(5).prefix { $0.isASCII && $0.isNumber }
                guard let value = Int(first) else { return nil }
                character = value
            } else if let time = ReadiumLocator.seconds(inFragment: fragment) {
                seconds = time
            } else if fragment.contains("(") || fragment.contains("=") {
                // An `epubcfi(…)` or a `crengine(…)`. The server always sends
                // the others beside them.
                return nil
            } else {
                element = fragment.removingPercentEncoding ?? fragment
            }
        }
    }

    /// A file's path as a URI reference: percent-encoded once, whether or not it
    /// already was, and from the book's root.
    ///
    /// Encoded as the server encodes its own, by JavaScript's
    /// `encodeURIComponent`. It compares the two as they are written, so a comma
    /// or an ampersand left bare is a file it does not have, and the place is
    /// taken and matched to nothing.
    static func path(_ href: String) -> String? {
        let bare = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let plain = bare.removingPercentEncoding ?? bare
        let rooted = String(plain.drop { $0 == "/" })
        guard !rooted.isEmpty, !rooted.contains("://") else { return nil }
        return rooted.addingPercentEncoding(withAllowedCharacters: unescaped)
    }

    private static let unescaped = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()/")

    private static func audioType(of path: String) -> String {
        switch path.split(separator: ".").last.map({ $0.lowercased() }) {
        case "m4a", "m4b", "mp4", "aac": "audio/mp4"
        case "ogg", "oga", "opus": "audio/ogg"
        case "flac": "audio/flac"
        case "wav": "audio/wav"
        default: "audio/mpeg"
        }
    }

    // MARK: - Time

    // By whole numbers, because a place is known by its timestamp: this app
    // compares one it wrote with the one the server sends back, to the
    // millisecond, and a date formatted through a `Double` comes back one short.

    static func string(fromMilliseconds timestamp: Double) -> String? {
        guard timestamp.isFinite, timestamp >= 0, timestamp < 253_402_300_800_000 else { return nil }
        let (seconds, rest) = Int64(timestamp.rounded()).quotientAndRemainder(dividingBy: 1000)
        let whole = Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(Date.ISO8601FormatStyle())
        guard whole.hasSuffix("Z") else { return nil }
        let digits = String(rest)
        return "\(whole.dropLast()).\(String(repeating: "0", count: 3 - digits.count))\(digits)Z"
    }

    static func milliseconds(from string: String) -> Double? {
        guard let dot = string.firstIndex(of: ".") else {
            return StorytellerDate.parse(string).map { ($0.timeIntervalSince1970 * 1000).rounded() }
        }
        let fraction = string[string.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
        let zone = string[fraction.endIndex...]
        guard !fraction.isEmpty, let whole = StorytellerDate.parse("\(string[..<dot])\(zone)"),
              let thousandths = Int(String((fraction + "00").prefix(3)))
        else { return nil }
        return whole.timeIntervalSince1970.rounded() * 1000 + Double(thousandths)
    }
}

/// Who this app says it is when it saves a place on a Storyteller 3 server.
///
/// A name a person would know, and a number made up for the purpose the first
/// time it is asked for, which says nothing about the device. It goes to the
/// reader's own server and nowhere else (`PRIVACY.md`).
public enum ProgressDevice {
    private static let key = "progressDeviceID"
    private static let chosen = Mutex<String?>(nil)

    /// The device's own word for itself, where the system's alone will not do: an
    /// iPad runs the iPhone's app. Set once, at launch.
    public static func named(_ noun: String) { chosen.withLock { $0 = noun } }

    public static var current: ProgressDocument.Device { current(defaults: .standard) }

    static func current(defaults: UserDefaults) -> ProgressDocument.Device {
        let id: String
        if let kept = defaults.string(forKey: key), UUID(uuidString: kept) != nil {
            id = kept
        } else {
            id = UUID().uuidString.lowercased()
            defaults.set(id, forKey: key)
        }
        return .init(id: "urn:uuid:\(id)", name: "Issa Reader on \(chosen.withLock { $0 } ?? noun)")
    }

    private static var noun: String {
        #if os(watchOS)
        "Apple Watch"
        #elseif os(tvOS)
        "Apple TV"
        #elseif os(macOS)
        "Mac"
        #else
        "iPhone"
        #endif
    }
}
