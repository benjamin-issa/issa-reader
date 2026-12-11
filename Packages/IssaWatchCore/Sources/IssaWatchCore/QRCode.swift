import Foundation

/// A QR code, made here.
///
/// The iPhone, the Mac and the Apple TV draw the sign-in code with CoreImage's
/// generator. The Watch has no CoreImage at all, and the server's own drawing
/// of the code is an SVG no image type on the Watch can load. So the symbol is
/// built from the standard (ISO/IEC 18004): the bytes of the address, in byte
/// mode, with Reed–Solomon error correction, laid into the smallest version
/// that holds them.
///
/// Only what the sign-in screen needs is here. One mode (bytes, which carries
/// any URL), no splitting across symbols, no ECI header: an address is ASCII.
public struct QRCode: Equatable, Sendable {
    /// How much of the symbol may be lost and still be read.
    public enum ErrorCorrection: Int, Sendable, CaseIterable {
        /// About 7%. The default for a screen, which is never torn or
        /// stained: fewer correction bytes means a smaller version, and on a
        /// Watch a smaller version is larger squares.
        case low
        /// About 15%.
        case medium
        /// About 25%.
        case quartile
        /// About 30%.
        case high

        /// The two bits the format information names the level by. Not in
        /// order: the standard numbers them M, L, H, Q.
        var formatBits: Int {
            switch self {
            case .low: 1
            case .medium: 0
            case .quartile: 3
            case .high: 2
            }
        }
    }

    /// 1 to 40. A symbol is `17 + 4 × version` squares on a side.
    public let version: Int
    public let errorCorrection: ErrorCorrection
    /// Which of the eight patterns the data was masked with, 0 to 7.
    public let mask: Int
    /// The squares along one side, without the quiet border a reader needs
    /// around them.
    public let size: Int
    /// Row by row, true for a dark square.
    private let modules: [Bool]

    public static let versions = 1 ... 40
    /// The light border a symbol must be drawn inside, in squares.
    public static let quietZone = 4

    /// Whether the square in column `x` of row `y` is dark. Anything outside
    /// the symbol is light.
    public func isDark(x: Int, y: Int) -> Bool {
        guard x >= 0, y >= 0, x < size, y < size else { return false }
        return modules[y * size + x]
    }

    /// The symbol for a piece of text, as its UTF-8 bytes.
    ///
    /// - Parameter mask: a pattern to force, for a test that compares against
    ///   another encoder's choice. Left nil, the pattern the standard's
    ///   scoring prefers is used.
    /// - Returns: nil when the text is longer than the largest symbol holds
    ///   at this level, or the mask is not one of the eight.
    public static func encode(
        _ text: String, errorCorrection: ErrorCorrection = .low, mask: Int? = nil,
    ) -> QRCode? {
        encode(bytes: Array(text.utf8), errorCorrection: errorCorrection, mask: mask)
    }

    public static func encode(
        bytes: [UInt8], errorCorrection level: ErrorCorrection = .low, mask: Int? = nil,
    ) -> QRCode? {
        if let mask, !(0 ... 7).contains(mask) { return nil }
        guard let version = versions.first(where: { capacity(version: $0, level: level) >= bytes.count })
        else { return nil }

        let codewords = interleaved(dataCodewords(bytes, version: version, level: level), version: version, level: level)
        var grid = Grid(version: version)
        grid.drawFunctionPatterns()
        grid.drawCodewords(codewords)

        let chosen: Int
        if let mask {
            chosen = mask
        } else {
            // The pattern that leaves the symbol least like its own finder
            // patterns, and least blocky: the lowest score, the first of any
            // that tie.
            var best = (mask: 0, penalty: Int.max)
            for candidate in 0 ..< 8 {
                var trial = grid
                trial.applyMask(candidate)
                trial.drawFormatBits(level: level, mask: candidate)
                let penalty = trial.penalty()
                if penalty < best.penalty { best = (candidate, penalty) }
            }
            chosen = best.mask
        }
        grid.applyMask(chosen)
        grid.drawFormatBits(level: level, mask: chosen)
        return QRCode(
            version: version, errorCorrection: level, mask: chosen, size: grid.size, modules: grid.modules)
    }

    /// How many bytes a version holds at a level, in byte mode.
    public static func capacity(version: Int, level: ErrorCorrection) -> Int {
        let bits = dataCodewordCount(version: version, level: level) * 8
        return max(0, (bits - 4 - countBits(version: version)) / 8)
    }

    // MARK: - The bit stream

    /// The width of the field that says how many bytes follow.
    private static func countBits(version: Int) -> Int { version < 10 ? 8 : 16 }

    /// The mode, the count and the bytes, then the terminator and the
    /// standard's two padding bytes in turn, out to the version's capacity.
    private static func dataCodewords(_ bytes: [UInt8], version: Int, level: ErrorCorrection) -> [UInt8] {
        var bits = BitBuffer()
        bits.append(0b0100, count: 4)
        bits.append(bytes.count, count: countBits(version: version))
        for byte in bytes { bits.append(Int(byte), count: 8) }

        let capacity = dataCodewordCount(version: version, level: level) * 8
        bits.append(0, count: min(4, capacity - bits.count))
        bits.append(0, count: (8 - bits.count % 8) % 8)
        var pad = 0xEC
        while bits.count < capacity {
            bits.append(pad, count: 8)
            pad ^= 0xEC ^ 0x11
        }
        return bits.bytes
    }

    /// The data cut into its blocks, each given its correction bytes, and the
    /// blocks dealt out a byte at a time, which is the order they are laid
    /// into the symbol in.
    private static func interleaved(_ data: [UInt8], version: Int, level: ErrorCorrection) -> [UInt8] {
        let blockCount = Tables.blocks[level.rawValue][version]
        let correctionLength = Tables.correctionPerBlock[level.rawValue][version]
        let total = rawModuleCount(version: version) / 8
        let shortBlocks = blockCount - total % blockCount
        let shortLength = total / blockCount
        let divisor = ReedSolomon.divisor(degree: correctionLength)

        var blocks: [[UInt8]] = []
        var offset = 0
        for index in 0 ..< blockCount {
            let length = shortLength - correctionLength + (index < shortBlocks ? 0 : 1)
            var block = Array(data[offset ..< offset + length])
            offset += length
            let correction = ReedSolomon.remainder(of: block, by: divisor)
            // A short block is one byte short of the long ones; a place is
            // kept for it so the dealing below can step over it.
            if index < shortBlocks { block.append(0) }
            blocks.append(block + correction)
        }

        var result: [UInt8] = []
        result.reserveCapacity(total)
        for position in 0 ..< blocks[0].count {
            for (index, block) in blocks.enumerated()
            where position != shortLength - correctionLength || index >= shortBlocks {
                result.append(block[position])
            }
        }
        return result
    }

    /// The squares left for data and correction once the fixed patterns are
    /// drawn.
    static func rawModuleCount(version: Int) -> Int {
        var count = (16 * version + 128) * version + 64
        if version >= 2 {
            let alignments = version / 7 + 2
            count -= (25 * alignments - 10) * alignments - 55
            if version >= 7 { count -= 36 }
        }
        return count
    }

    static func dataCodewordCount(version: Int, level: ErrorCorrection) -> Int {
        rawModuleCount(version: version) / 8
            - Tables.correctionPerBlock[level.rawValue][version] * Tables.blocks[level.rawValue][version]
    }

    private init(version: Int, errorCorrection: ErrorCorrection, mask: Int, size: Int, modules: [Bool]) {
        self.version = version
        self.errorCorrection = errorCorrection
        self.mask = mask
        self.size = size
        self.modules = modules
    }
}

// MARK: - The standard's tables

private enum Tables {
    /// Correction bytes in each block, by level (low, medium, quartile, high)
    /// and version. Index 0 is unused: there is no version 0.
    static let correctionPerBlock: [[Int]] = [
        [0, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28,
         28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26,
         26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28],
        [0, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30,
         28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [0, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28,
         30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
    ]

    /// How many blocks the data is cut into, by level and version.
    static let blocks: [[Int]] = [
        [0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8,
         8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25],
        [0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16,
         17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49],
        [0, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20,
         23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68],
        [0, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25,
         25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81],
    ]
}

// MARK: - Bits

private struct BitBuffer {
    private(set) var bits: [Bool] = []

    var count: Int { bits.count }

    /// The low `count` bits of `value`, most significant first.
    mutating func append(_ value: Int, count: Int) {
        guard count > 0 else { return }
        for shift in stride(from: count - 1, through: 0, by: -1) {
            bits.append((value >> shift) & 1 == 1)
        }
    }

    var bytes: [UInt8] {
        stride(from: 0, to: bits.count, by: 8).map { start in
            bits[start ..< min(start + 8, bits.count)].reduce(UInt8(0)) { $0 << 1 | ($1 ? 1 : 0) }
        }
    }
}

// MARK: - Reed–Solomon over GF(2^8)

private enum ReedSolomon {
    /// The product of two field elements, reduced by the code's polynomial
    /// (x^8 + x^4 + x^3 + x^2 + 1).
    static func multiply(_ x: UInt8, _ y: UInt8) -> UInt8 {
        var product = 0
        for bit in stride(from: 7, through: 0, by: -1) {
            product = (product << 1) ^ ((product >> 7) * 0x11D)
            product ^= ((Int(y) >> bit) & 1) * Int(x)
        }
        return UInt8(product & 0xFF)
    }

    /// The generator polynomial for `degree` correction bytes, without its
    /// leading 1.
    static func divisor(degree: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: degree)
        result[degree - 1] = 1
        var root: UInt8 = 1
        for _ in 0 ..< degree {
            for index in 0 ..< degree {
                result[index] = multiply(result[index], root)
                if index + 1 < degree { result[index] ^= result[index + 1] }
            }
            root = multiply(root, 0x02)
        }
        return result
    }

    /// The correction bytes for one block: what is left of it after division
    /// by the generator.
    static func remainder(of data: [UInt8], by divisor: [UInt8]) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: divisor.count)
        for byte in data {
            let factor = byte ^ result.removeFirst()
            result.append(0)
            for index in 0 ..< divisor.count {
                result[index] ^= multiply(divisor[index], factor)
            }
        }
        return result
    }
}

// MARK: - The grid

/// A symbol being drawn: its squares, and which of them belong to the fixed
/// patterns and so take no data and no mask.
private struct Grid {
    let version: Int
    let size: Int
    var modules: [Bool]
    var isFunction: [Bool]

    init(version: Int) {
        self.version = version
        size = 17 + 4 * version
        modules = [Bool](repeating: false, count: size * size)
        isFunction = [Bool](repeating: false, count: size * size)
    }

    private mutating func setFunction(x: Int, y: Int, dark: Bool) {
        modules[y * size + x] = dark
        isFunction[y * size + x] = true
    }

    mutating func drawFunctionPatterns() {
        // The timing patterns: one row and one column of alternating squares.
        for index in 0 ..< size {
            setFunction(x: 6, y: index, dark: index % 2 == 0)
            setFunction(x: index, y: 6, dark: index % 2 == 0)
        }

        // The three finders, each with the light band that separates it.
        for (centreX, centreY) in [(3, 3), (size - 4, 3), (3, size - 4)] {
            for dy in -4 ... 4 {
                for dx in -4 ... 4 {
                    let x = centreX + dx, y = centreY + dy
                    guard x >= 0, x < size, y >= 0, y < size else { continue }
                    let ring = max(abs(dx), abs(dy))
                    setFunction(x: x, y: y, dark: ring != 2 && ring != 4)
                }
            }
        }

        // The alignment patterns, wherever one would not sit on a finder.
        let positions = alignmentPositions
        let last = positions.count - 1
        for (row, y) in positions.enumerated() {
            for (column, x) in positions.enumerated() {
                let onFinder = (row == 0 && column == 0) || (row == 0 && column == last)
                    || (row == last && column == 0)
                guard !onFinder else { continue }
                for dy in -2 ... 2 {
                    for dx in -2 ... 2 {
                        setFunction(x: x + dx, y: y + dy, dark: max(abs(dx), abs(dy)) != 1)
                    }
                }
            }
        }

        // The format information's squares are claimed now, with any value,
        // so the data is laid around them; the real bits go in once the mask
        // is known.
        drawFormatBits(level: .low, mask: 0)
        drawVersion()
    }

    /// Where the alignment patterns' centres fall, along either axis.
    private var alignmentPositions: [Int] {
        guard version > 1 else { return [] }
        let count = version / 7 + 2
        let step = version == 32 ? 26 : (version * 4 + count * 2 + 1) / (count * 2 - 2) * 2
        var positions = [6]
        var position = size - 7
        var rest: [Int] = []
        for _ in 0 ..< count - 1 {
            rest.insert(position, at: 0)
            position -= step
        }
        positions.append(contentsOf: rest)
        return positions
    }

    /// The level and the mask, with their own ten check bits, written twice.
    mutating func drawFormatBits(level: QRCode.ErrorCorrection, mask: Int) {
        let data = level.formatBits << 3 | mask
        var remainder = data
        for _ in 0 ..< 10 {
            remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537)
        }
        let bits = (data << 10 | remainder) ^ 0x5412
        func bit(_ index: Int) -> Bool { (bits >> index) & 1 == 1 }

        // Around the top-left finder.
        for index in 0 ... 5 { setFunction(x: 8, y: index, dark: bit(index)) }
        setFunction(x: 8, y: 7, dark: bit(6))
        setFunction(x: 8, y: 8, dark: bit(7))
        setFunction(x: 7, y: 8, dark: bit(8))
        for index in 9 ..< 15 { setFunction(x: 14 - index, y: 8, dark: bit(index)) }

        // Split between the other two.
        for index in 0 ..< 8 { setFunction(x: size - 1 - index, y: 8, dark: bit(index)) }
        for index in 8 ..< 15 { setFunction(x: 8, y: size - 15 + index, dark: bit(index)) }
        // The one square that is always dark.
        setFunction(x: 8, y: size - 8, dark: true)
    }

    /// From version 7, the version number with its twelve check bits, twice.
    private mutating func drawVersion() {
        guard version >= 7 else { return }
        var remainder = version
        for _ in 0 ..< 12 {
            remainder = (remainder << 1) ^ ((remainder >> 11) * 0x1F25)
        }
        let bits = version << 12 | remainder
        for index in 0 ..< 18 {
            let dark = (bits >> index) & 1 == 1
            let a = size - 11 + index % 3
            let b = index / 3
            setFunction(x: a, y: b, dark: dark)
            setFunction(x: b, y: a, dark: dark)
        }
    }

    /// Lays the bytes in, two columns at a time from the right, snaking up
    /// and down and stepping over the vertical timing column.
    mutating func drawCodewords(_ data: [UInt8]) {
        var index = 0
        var right = size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for vertical in 0 ..< size {
                for column in 0 ..< 2 {
                    let x = right - column
                    let upward = (right + 1) & 2 == 0
                    let y = upward ? size - 1 - vertical : vertical
                    guard !isFunction[y * size + x], index < data.count * 8 else { continue }
                    modules[y * size + x] = (data[index >> 3] >> (7 - (index & 7))) & 1 == 1
                    index += 1
                }
            }
            right -= 2
        }
    }

    /// Flips the data squares one of the eight patterns picks out. Applying
    /// the same pattern twice puts them back.
    mutating func applyMask(_ mask: Int) {
        for y in 0 ..< size {
            for x in 0 ..< size where !isFunction[y * size + x] {
                let flips = switch mask {
                case 0: (x + y) % 2 == 0
                case 1: y % 2 == 0
                case 2: x % 3 == 0
                case 3: (x + y) % 3 == 0
                case 4: (x / 3 + y / 2) % 2 == 0
                case 5: x * y % 2 + x * y % 3 == 0
                case 6: (x * y % 2 + x * y % 3) % 2 == 0
                default: ((x + y) % 2 + x * y % 3) % 2 == 0
                }
                if flips { modules[y * size + x].toggle() }
            }
        }
    }

    // MARK: Scoring a mask

    /// The standard's four penalties, summed: long runs, 2×2 blocks, shapes
    /// that look like a finder, and an uneven share of dark squares.
    func penalty() -> Int {
        var result = 0

        for line in 0 ..< size {
            result += runPenalty { modules[line * size + $0] }
            result += runPenalty { modules[$0 * size + line] }
        }

        for y in 0 ..< size - 1 {
            for x in 0 ..< size - 1 {
                let colour = modules[y * size + x]
                if colour == modules[y * size + x + 1], colour == modules[(y + 1) * size + x],
                   colour == modules[(y + 1) * size + x + 1] {
                    result += 3
                }
            }
        }

        let dark = modules.count(where: { $0 })
        let total = size * size
        let steps = (abs(dark * 20 - total * 10) + total - 1) / total - 1
        result += steps * 10
        return result
    }

    /// One row or column: runs of five or more, and finder-like shapes.
    private func runPenalty(_ module: (Int) -> Bool) -> Int {
        var result = 0
        var runColour = false
        var runLength = 0
        var history = [Int](repeating: 0, count: 7)

        for index in 0 ..< size {
            if module(index) == runColour {
                runLength += 1
                if runLength == 5 {
                    result += 3
                } else if runLength > 5 {
                    result += 1
                }
            } else {
                addToHistory(runLength, &history)
                if !runColour { result += finderLikePatterns(history) * 40 }
                runColour = module(index)
                runLength = 1
            }
        }

        // The end of the line, with the light border beyond it counted in.
        if runColour {
            addToHistory(runLength, &history)
            runLength = 0
        }
        runLength += size
        addToHistory(runLength, &history)
        result += finderLikePatterns(history) * 40
        return result
    }

    private func addToHistory(_ runLength: Int, _ history: inout [Int]) {
        var runLength = runLength
        // The first run of a line begins at the light border.
        if history[0] == 0 { runLength += size }
        history.removeLast()
        history.insert(runLength, at: 0)
    }

    /// Dark-light-dark-dark-dark-light-dark in the proportions 1:1:3:1:1,
    /// with four light squares on one side of it.
    private func finderLikePatterns(_ history: [Int]) -> Int {
        let unit = history[1]
        let core = unit > 0 && history[2] == unit && history[3] == unit * 3
            && history[4] == unit && history[5] == unit
        return (core && history[0] >= unit * 4 && history[6] >= unit ? 1 : 0)
            + (core && history[6] >= unit * 4 && history[0] >= unit ? 1 : 0)
    }
}
