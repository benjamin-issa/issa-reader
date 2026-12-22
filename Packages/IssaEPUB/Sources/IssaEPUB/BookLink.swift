import Foundation

/// Where a link in a book leads, decided from its href alone.
///
/// A book is a file from anywhere, and its links are written by whoever wrote
/// it. So this is a list of what is allowed rather than of what is not: the
/// web, an email address, and a place in the same book. Everything else is
/// refused, the app's own `issareader:` first among them, because a book that
/// could open one would be a book that could open another book, or sign the
/// reader in somewhere. A refused link is `nil`, and the page does not mark it.
public enum BookLink: Sendable, Hashable {
    /// A page on the web: `http` or `https`, with a real host and no user name.
    case web(URL)
    /// An email address, and nothing else the link carried.
    case mail(String)
    /// A place in one of the book's own chapters.
    case place(spineIndex: Int, fragment: String?)
    /// A file of the book's that is not one of its chapters: an endnotes file a
    /// publisher left out of the reading order. There is no page of it to turn
    /// to, but a note in it can still be shown. Only with an id, which is what
    /// a note is found by: a link to the file alone, as from a plate to a larger
    /// copy of it, leads to nothing this reader can show, and is refused.
    case offSpine(href: String, fragment: String)

    /// The longest web address that is followed. Browsers take more; no address
    /// printed in a book is near it, and one that is longer is carrying
    /// something other than a place.
    static let longestAddress = 2_048

    /// - Parameters:
    ///   - href: as the book wrote it.
    ///   - base: archive path of the chapter it is written in.
    ///   - spineIndex: where a file is in the reading order, if it is in it.
    ///   - exists: whether the book holds a file there that could be read. Asked
    ///     only of one that is not in the reading order. A link to one that is
    ///     not there, or is a picture, is refused, so it is not drawn as
    ///     something to tap.
    public static func resolve(
        _ href: String, relativeTo base: String,
        spineIndex: (String) -> Int?, exists: (String) -> Bool,
    ) -> BookLink? {
        let written = trimmed(href)
        guard !written.isEmpty else { return nil }
        if let scheme = scheme(of: written) {
            let rest = String(written.dropFirst(scheme.count + 1))
            switch scheme {
            case "http", "https": return webAddress(scheme: scheme, rest: rest).map { .web($0) }
            case "mailto": return mailAddress(rest).map { .mail($0) }
            default: return nil
            }
        }
        // `//example.com/x` borrows the scheme of the page it is on, and a page
        // in a book has none.
        guard !written.hasPrefix("//"), written != "#" else { return nil }
        let path = EPUBPackage.resolve(written, relativeTo: base)
        let fragment = EPUBPackage.fragmentIdentifier(of: written)
        if let index = spineIndex(path) { return .place(spineIndex: index, fragment: fragment) }
        guard let fragment, exists(path) else { return nil }
        return .offSpine(href: path, fragment: fragment)
    }

    /// The id a link's fragment names, among those that exist.
    ///
    /// Tried as written and only then decoded: `#caf%C3%A9` names the id
    /// `café`, and an id that really is written `100%25` must not be decoded
    /// away from itself.
    public static func identifier(for fragment: String, where exists: (String) -> Bool) -> String? {
        if exists(fragment) { return fragment }
        guard let decoded = fragment.removingPercentEncoding, decoded != fragment, exists(decoded)
        else { return nil }
        return decoded
    }

    // MARK: - Reading an address

    /// The scheme of an href, lowercased, or nil for a path in the book.
    ///
    /// Letters, digits, `+`, `-` and `.` up to the first colon, opening with a
    /// letter. Anything else before the colon makes it a path, which is then
    /// looked for in the book and not found.
    static func scheme(of href: String) -> String? {
        guard let colon = href.unicodeScalars.firstIndex(of: ":") else { return nil }
        let name = href.unicodeScalars[..<colon]
        guard let first = name.first, isASCIILetter(first),
              name.allSatisfy({ isASCIILetter($0) || isASCIIDigit($0) || $0 == "+" || $0 == "-" || $0 == "." })
        else { return nil }
        return String(name).lowercased()
    }

    /// `rest` is what follows `http:`.
    private static func webAddress(scheme: String, rest: String) -> URL? {
        guard rest.hasPrefix("//") else { return nil }
        let afterSlashes = rest.dropFirst(2)
        let end = afterSlashes.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? afterSlashes.endIndex
        var authority = afterSlashes[..<end]
        // A browser reads `\` as `/` and a parser that follows the letter does
        // not, so the two would disagree about which host this is.
        guard !authority.unicodeScalars.contains("\\") else { return nil }
        // `https://the-bank.example@elsewhere.example/` goes elsewhere. The name
        // before the `@` is there to be read, not used, so it does not leave.
        if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }

        var port = ""
        if let colon = authority.lastIndex(of: ":") {
            let digits = authority[authority.index(after: colon)...]
            guard digits.unicodeScalars.allSatisfy(isASCIIDigit) else { return nil }
            if !digits.isEmpty {
                guard let number = Int(digits), (1 ... 65_535).contains(number) else { return nil }
                port = ":\(number)"
            }
            authority = authority[..<colon]
        }
        guard let host = realHost(String(authority)) else { return nil }
        let address = "\(scheme)://\(host)\(port)\(escaped(String(afterSlashes[end...])))"
        guard address.utf8.count <= longestAddress else { return nil }
        return URL(string: address)
    }

    /// A host someone could have printed in a book: names joined by dots, the
    /// last of them not a number.
    ///
    /// So `localhost`, `192.168.1.1` and `[::1]` are refused with the empty
    /// ones. They name the reader's own machine and their own network, and a
    /// book has no business sending a browser there. Neither has it any with
    /// `x.localhost`, which a browser sends to the same place, `router.local`,
    /// or `192.168.1.0x1`, where a last name written as a hexadecimal number
    /// makes the whole of it an address.
    static func realHost(_ written: String) -> String? {
        // Composed first: `é` written as two characters is the same name.
        let host = written.precomposedStringWithCanonicalMapping.lowercased()
        // A name in another alphabet is allowed, with the marks and figures it
        // is written with, and it is the browser's to show; anything that could
        // be read as punctuation is not.
        guard host.unicodeScalars.allSatisfy({
            isASCIILetter($0) || isASCIIDigit($0) || $0 == "." || $0 == "-" || $0 == "_"
                || ($0.value > 0x7F && ($0.properties.isAlphabetic
                    || [.nonspacingMark, .spacingMark, .decimalNumber].contains($0.properties.generalCategory)))
        }) else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }),
              let last = labels.last, !isNumber(last), last != "localhost", last != "local"
        else { return nil }
        // Counted before it is spelled out as well as after. Each character
        // comes out as one or more, so none of these could fit, and spelling
        // out a name costs the square of its length: a book could stall its own
        // chapter with a few long ones.
        guard labels.allSatisfy({ $0.unicodeScalars.count <= longestLabel }) else { return nil }
        let spelled = labels.map { punycoded(String($0)) }
        guard spelled.allSatisfy({ $0.utf8.count <= longestLabel }) else { return nil }
        return spelled.joined(separator: ".")
    }

    /// The longest name DNS allows between two dots.
    private static let longestLabel = 63

    /// Whether a browser reads the last name of a host as a number, and so the
    /// host as an address: all digits, or `0x` and then only hexadecimal ones,
    /// of which there may be none.
    private static func isNumber(_ label: Substring) -> Bool {
        if label.unicodeScalars.allSatisfy(isASCIIDigit) { return true }
        return label.hasPrefix("0x")
            && label.unicodeScalars.dropFirst(2).allSatisfy { isASCIIDigit($0) || ("a" ... "f").contains($0) }
    }

    /// `rest` is what follows `mailto:`. A subject or a body the book wrote
    /// would be put in the reader's own mail for them to send, so everything
    /// from the `?` on is dropped.
    private static func mailAddress(_ rest: String) -> String? {
        let written = String(rest.prefix { $0 != "?" && $0 != "#" })
        guard let decoded = written.removingPercentEncoding else { return nil }
        let address = trimmed(decoded)
        let halves = address.split(separator: "@", omittingEmptySubsequences: false)
        guard halves.count == 2, !halves[0].isEmpty, address.utf8.count <= 254,
              halves[0].unicodeScalars.allSatisfy({
                  isASCIILetter($0) || isASCIIDigit($0) || ".!$'*+=_~-".unicodeScalars.contains($0)
              }),
              let host = realHost(String(halves[1]))
        else { return nil }
        return "\(halves[0])@\(host)"
    }

    // MARK: - Characters

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a" ... "z").contains(scalar) || ("A" ... "Z").contains(scalar)
    }

    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("0" ... "9").contains(scalar)
    }

    /// The path, query and fragment with everything a URL may not hold written
    /// as escapes: a space, an accent, a stray `%`, a second `#`. What is
    /// already escaped is left as it is.
    static func escaped(_ text: String) -> String {
        let bytes = Array(text.utf8)
        func isHex(_ index: Int) -> Bool {
            index < bytes.count && Character(Unicode.Scalar(bytes[index])).isHexDigit
        }
        var out = ""
        var inFragment = false
        for (index, byte) in bytes.enumerated() {
            let scalar = Unicode.Scalar(byte)
            var allowed = byte < 0x80 && (isASCIILetter(scalar) || isASCIIDigit(scalar)
                || "-._~:/?@!$&'()*+,;=".unicodeScalars.contains(scalar))
            if scalar == "#", !inFragment {
                inFragment = true
                allowed = true
            }
            if allowed || (scalar == "%" && isHex(index + 1) && isHex(index + 2)) {
                out.unicodeScalars.append(scalar)
            } else {
                out += "%" + String(byte >> 4, radix: 16, uppercase: true)
                    + String(byte & 0xF, radix: 16, uppercase: true)
            }
        }
        return out
    }

    /// One label of a host as DNS spells it (RFC 3492): `bücher` is
    /// `xn--bcher-kva`. Written out so that both platforms hand the browser the
    /// same address, whatever each system's own URL type makes of the original.
    static func punycoded(_ label: String) -> String {
        let scalars = label.unicodeScalars.map { Int($0.value) }
        let basic = scalars.filter { $0 < 0x80 }
        guard basic.count < scalars.count else { return label }

        var output = basic.map { Character(Unicode.Scalar(UInt8($0))) }
        if !basic.isEmpty { output.append("-") }
        var next = 0x80
        var delta = 0
        var bias = 72
        var handled = basic.count
        while handled < scalars.count {
            guard let smallest = scalars.filter({ $0 >= next }).min() else { break }
            delta += (smallest - next) * (handled + 1)
            next = smallest
            for scalar in scalars {
                if scalar < next { delta += 1 }
                guard scalar == next else { continue }
                var remaining = delta
                var step = 36
                while true {
                    let threshold = step <= bias ? 1 : (step >= bias + 26 ? 26 : step - bias)
                    if remaining < threshold { break }
                    output.append(digit(threshold + (remaining - threshold) % (36 - threshold)))
                    remaining = (remaining - threshold) / (36 - threshold)
                    step += 36
                }
                output.append(digit(remaining))
                // The bias for the next one, from how far this one was.
                var spread = handled == basic.count ? delta / 700 : delta / 2
                spread += spread / (handled + 1)
                var turns = 0
                while spread > 455 {
                    spread /= 35
                    turns += 36
                }
                bias = turns + 36 * spread / (spread + 38)
                delta = 0
                handled += 1
            }
            delta += 1
            next += 1
        }
        return "xn--" + String(output)
    }

    private static func digit(_ value: Int) -> Character {
        Character(Unicode.Scalar(UInt8(value < 26 ? value + 97 : value - 26 + 48)))
    }
}

public extension EPUBPackage {
    /// Where a link in one of this book's chapters leads, or nil when it is
    /// refused. This is what decides both whether the page marks a link and
    /// what tapping it does, so the two can never disagree.
    ///
    /// - Parameter base: archive path of the chapter the link is written in.
    func link(_ href: String, from base: String) -> BookLink? {
        BookLink.resolve(
            href, relativeTo: base,
            spineIndex: { path in spine.firstIndex { $0.href == path } },
            exists: { path in
                // What is shown of a file with no page is read out of it by
                // `NoteFinder`, and nothing can be read out of `plan.png#x`.
                archive.contains(path)
                    && manifest.values.contains { $0.href == path && $0.isDocument }
            })
    }
}
