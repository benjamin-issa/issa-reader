import Foundation
import Testing

@testable import IssaWatchCore

#if canImport(CoreImage)
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
#endif

/// The Watch's own QR encoder.
///
/// Two kinds of proof. What the standard fixes is checked on the symbol
/// itself: its size, its finders and timing, and format information that
/// reads back as the level and mask it claims. And what cannot be checked by
/// looking, that the data is where a reader will look for it, is checked
/// against Apple's own code on the Mac these tests run on: every symbol here
/// is read back by CoreImage's detector, and compared square for square with
/// the one CoreImage's generator draws for the same bytes.
@Suite("QR codes")
struct QRCodeTests {
    /// An address of the kind the sign-in screen encodes.
    static let address = "https://library.example.com/device?device_code=3f9c1e7a5b2d4c6e8f0a1b3c5d7e9f1a"

    @Test("a symbol is 17 + 4 × version squares on a side, and the smallest version that holds the text")
    func sizes() throws {
        let short = try #require(QRCode.encode("HI"))
        #expect(short.version == 1)
        #expect(short.size == 21)
        // Version 1 holds 17 bytes at the lowest level, and 18 do not fit.
        let full = try #require(QRCode.encode(String(repeating: "a", count: 17)))
        #expect(full.version == 1)
        let over = try #require(QRCode.encode(String(repeating: "a", count: 18)))
        #expect(over.version == 2)
        let address = try #require(QRCode.encode(Self.address))
        #expect(address.size == 17 + 4 * address.version)
        #expect(Self.address.utf8.count <= QRCode.capacity(version: address.version, level: .low))
        #expect(Self.address.utf8.count > QRCode.capacity(version: address.version - 1, level: .low))
    }

    /// The published capacities of four well-known versions, in bytes, at
    /// low, medium, quartile and high.
    @Test("capacities match the standard's table")
    func capacities() {
        let published: [Int: [Int]] = [
            1: [17, 14, 11, 7],
            5: [106, 84, 60, 44],
            10: [271, 213, 151, 119],
            40: [2953, 2331, 1663, 1273],
        ]
        for (version, bytes) in published {
            for level in QRCode.ErrorCorrection.allCases {
                #expect(
                    QRCode.capacity(version: version, level: level) == bytes[level.rawValue],
                    "version \(version), level \(level)")
            }
        }
    }

    @Test("text too long for the largest symbol is refused, and so is a mask that is not one")
    func refusals() {
        #expect(QRCode.encode(String(repeating: "a", count: 2954)) == nil)
        #expect(QRCode.encode(String(repeating: "a", count: 2953)) != nil)
        #expect(QRCode.encode("a", mask: 8) == nil)
        #expect(QRCode.encode("a", mask: -1) == nil)
    }

    @Test("the three finders, the timing lines and the dark square are where the standard puts them")
    func fixedPatterns() throws {
        let code = try #require(QRCode.encode(Self.address))
        let size = code.size
        for (left, top) in [(0, 0), (size - 7, 0), (0, size - 7)] {
            for y in 0 ..< 7 {
                for x in 0 ..< 7 {
                    let ring = max(abs(x - 3), abs(y - 3))
                    #expect(code.isDark(x: left + x, y: top + y) == (ring != 2), "finder at \(left),\(top): \(x),\(y)")
                }
            }
        }
        for index in 8 ..< size - 8 {
            #expect(code.isDark(x: index, y: 6) == (index % 2 == 0))
            #expect(code.isDark(x: 6, y: index) == (index % 2 == 0))
        }
        #expect(code.isDark(x: 8, y: size - 8))
        // Outside the symbol is the quiet border.
        #expect(!code.isDark(x: -1, y: 0))
        #expect(!code.isDark(x: size, y: size))
    }

    /// The fifteen format bits, read from beside the top-left finder as a
    /// reader does, unmasked, and checked against their own ten check bits.
    @Test("the format information reads back as the level and the mask", arguments: QRCode.ErrorCorrection.allCases)
    func formatInformation(_ level: QRCode.ErrorCorrection) throws {
        for mask in 0 ..< 8 {
            let code = try #require(QRCode.encode(Self.address, errorCorrection: level, mask: mask))
            #expect(code.mask == mask)
            var bits = 0
            for index in 0 ... 5 where code.isDark(x: 8, y: index) { bits |= 1 << index }
            if code.isDark(x: 8, y: 7) { bits |= 1 << 6 }
            if code.isDark(x: 8, y: 8) { bits |= 1 << 7 }
            if code.isDark(x: 7, y: 8) { bits |= 1 << 8 }
            for index in 9 ..< 15 where code.isDark(x: 14 - index, y: 8) { bits |= 1 << index }
            bits ^= 0x5412

            let data = bits >> 10
            var remainder = data
            for _ in 0 ..< 10 { remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537) }
            #expect(bits & 0x3FF == remainder, "the check bits do not match")
            #expect(data & 0b111 == mask)
            #expect(data >> 3 == level.formatBits)

            // And the second copy says the same.
            var second = 0
            for index in 0 ..< 8 where code.isDark(x: code.size - 1 - index, y: 8) { second |= 1 << index }
            for index in 8 ..< 15 where code.isDark(x: 8, y: code.size - 15 + index) { second |= 1 << index }
            #expect(second ^ 0x5412 == bits)
        }
    }

    @Test("the same text gives the same symbol, and a different mask a different one")
    func deterministic() throws {
        let first = try #require(QRCode.encode(Self.address))
        #expect(QRCode.encode(Self.address) == first)
        let other = try #require(QRCode.encode(Self.address, mask: (first.mask + 1) % 8))
        #expect(other != first)
        #expect(other.version == first.version)
    }

    #if canImport(CoreImage)
    /// Every version up to 20 at every level, each holding as much as it can:
    /// the block tables, the interleaving and the version information are
    /// all exercised, and a slip in any of them is a symbol that will not
    /// read.
    @Test("CoreImage reads back what was encoded, at every version up to 20 and every level")
    func readBack() throws {
        for level in QRCode.ErrorCorrection.allCases {
            for version in 1 ... 20 {
                let length = QRCode.capacity(version: version, level: level)
                let text = Self.text(length: length, seed: version * 4 + level.rawValue)
                let code = try #require(QRCode.encode(text, errorCorrection: level))
                #expect(code.version == version)
                #expect(Self.read(code) == text, "version \(version), level \(level) did not read back")
            }
        }
    }

    /// An address on a home network is the kind CoreImage would encode
    /// differently (see `matchesCoreImage`), so it is checked the other way:
    /// what this encoder draws for it, CoreImage reads.
    @Test("CoreImage reads back an address made mostly of digits and dots")
    func readBackLocalAddress() throws {
        let text = "http://192.168.1.10:8001/device?device_code=0123456789"
        for level in QRCode.ErrorCorrection.allCases {
            let code = try #require(QRCode.encode(text, errorCorrection: level))
            #expect(Self.read(code) == text, "level \(level) did not read back")
        }
    }

    @Test("CoreImage reads back the sign-in address under each of the eight masks")
    func readBackEveryMask() throws {
        for mask in 0 ..< 8 {
            let code = try #require(QRCode.encode(Self.address, mask: mask))
            #expect(Self.read(code) == Self.address, "mask \(mask) did not read back")
        }
    }

    /// The known matrices: CoreImage's generator, asked for the same bytes at
    /// the same level. Its choice of mask is read from its own format bits
    /// and forced here, so the comparison is of the symbol and not of two
    /// scorers' tie-breaks.
    ///
    /// The texts are ones the two encoders must agree on bit for bit: text
    /// with no long run of digits and `: / .` in it. CoreImage's generator
    /// changes mode for such a run, to save a few bits (an address like
    /// `//192.168.1.10:8001/` goes in the alphanumeric mode), and this
    /// encoder, which has the one mode, does not. Both symbols are valid
    /// and read the same; they are not the same squares.
    @Test("square for square the symbol CoreImage draws", arguments: [
        ("L", QRCode.ErrorCorrection.low), ("M", .medium), ("Q", .quartile), ("H", .high),
    ])
    func matchesCoreImage(_ name: String, _ level: QRCode.ErrorCorrection) throws {
        for text in [Self.address, "https://library.example.com/device", "issa", Self.text(length: 300, seed: 9)] {
            let reference = try #require(Self.coreImageMatrix(text, level: name), "CoreImage drew nothing")
            let size = reference.count
            // The mask is bits 10 to 12 of the format word, which lie along
            // row 8 beside the top-left finder, under the standard's own mask.
            var mask = 0
            for bit in 10 ... 12 where reference[8][14 - bit] != ((0x5412 >> bit) & 1 == 1) {
                mask |= 1 << (bit - 10)
            }
            let code = try #require(QRCode.encode(text, errorCorrection: level, mask: mask))
            try #require(code.size == size, "CoreImage chose version \((size - 17) / 4), not \(code.version)")
            var differences = 0
            for y in 0 ..< size {
                for x in 0 ..< size where code.isDark(x: x, y: y) != reference[y][x] { differences += 1 }
            }
            #expect(differences == 0, "\(differences) squares differ from CoreImage's at level \(name) for \(text.prefix(40))")
        }
    }

    /// Printable text of an exact length, different for each seed, with
    /// lower-case letters in it so that only byte mode can carry it.
    static func text(length: Int, seed: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789:/?=&.-_")
        var state = UInt64(seed) &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        var text = ""
        for _ in 0 ..< length {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            text.append(alphabet[Int(state >> 33) % alphabet.count])
        }
        return text
    }

    /// The symbol drawn as an image, black on white inside its quiet border.
    static func image(_ code: QRCode, scale: Int = 6) -> CGImage? {
        let side = (code.size + QRCode.quietZone * 2) * scale
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(gray: 0, alpha: 1)
        for y in 0 ..< code.size {
            for x in 0 ..< code.size where code.isDark(x: x, y: y) {
                // Core Graphics counts rows from the bottom.
                context.fill(CGRect(
                    x: (x + QRCode.quietZone) * scale, y: side - (y + QRCode.quietZone + 1) * scale,
                    width: scale, height: scale))
            }
        }
        return context.makeImage()
    }

    /// What CoreImage's detector reads from the symbol.
    static func read(_ code: QRCode) -> String? {
        guard let image = image(code) else { return nil }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode, context: CIContext(options: [.useSoftwareRenderer: true]),
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: CIImage(cgImage: image)) ?? []
        return features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
    }

    /// The symbol CoreImage's generator draws, row by row from the top, true
    /// for a dark square, with whatever border it adds cut away.
    static func coreImageMatrix(_ text: String, level: String) -> [[Bool]]? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = level
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard width > 0, height > 0,
              let cgImage = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: extent),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height)
        // The bitmap's first row is the image's top row.
        var rows: [[Bool]] = (0 ..< height).map { y in (0 ..< width).map { x in pixels[y * width + x] < 128 } }
        // One pixel a square, inside a light border: trim to the dark box.
        while let first = rows.first, !first.contains(true) { rows.removeFirst() }
        while let last = rows.last, !last.contains(true) { rows.removeLast() }
        guard !rows.isEmpty else { return nil }
        let left = rows.compactMap { $0.firstIndex(of: true) }.min() ?? 0
        let right = rows.compactMap { $0.lastIndex(of: true) }.max() ?? 0
        rows = rows.map { Array($0[left ... right]) }
        guard rows.count == rows[0].count, rows.count >= 21 else { return nil }
        // Upright is the way round with no finder in the bottom-right
        // corner. Whichever way a bitmap's rows run, this does not depend
        // on it.
        let size = rows.count
        func hasFinder(_ left: Int, _ top: Int) -> Bool {
            (0 ..< 7).allSatisfy { y in
                (0 ..< 7).allSatisfy { x in rows[top + y][left + x] == (max(abs(x - 3), abs(y - 3)) != 2) }
            }
        }
        if hasFinder(size - 7, size - 7), !hasFinder(size - 7, 0) { rows.reverse() }
        return rows
    }
    #endif
}
