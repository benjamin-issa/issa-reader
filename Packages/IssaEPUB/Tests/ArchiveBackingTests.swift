import Foundation
import Testing

@testable import IssaEPUB

/// What an archive answered: a value, or the error it refused with.
///
/// The two backings are held to the same answer in both halves. A book that
/// opens on the iPhone and is called damaged on the Watch, or the reverse, is
/// the failure these tests exist to rule out.
enum Outcome<Value: Equatable>: Equatable, CustomStringConvertible {
    case value(Value)
    case refused(EPUBError)
    case failed(String)

    init(_ body: () throws -> Value) {
        do {
            self = .value(try body())
        } catch let error as EPUBError {
            self = .refused(error)
        } catch {
            let error = error as NSError
            self = .failed("\(error.domain) \(error.code)")
        }
    }

    var description: String {
        switch self {
        case let .value(value): "value(\(String(describing: value).prefix(60)))"
        case let .refused(error): "refused(\(error))"
        case let .failed(reason): "failed(\(reason))"
        }
    }
}

/// A scratch folder that goes when the test does.
final class ScratchFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveBackingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// Puts bytes on disk, for the backing that reads a file.
    func file(_ data: Data, named name: String = "archive-\(UUID().uuidString).epub") throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }
}

/// Everything two archives can be asked, asked of both.
enum ArchiveParity {
    /// Opens `url` both ways and holds the two to the same answer for the
    /// directory, every entry's sizes, every entry read whole, and every
    /// entry streamed to disk.
    ///
    /// - Parameter extracting: whether to stream every entry out as well.
    ///   Off only for a caller that does it itself with other settings.
    static func expectSame(
        at url: URL, in scratch: ScratchFolder, extracting: Bool = true,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) {
        let name = url.lastPathComponent
        let mapped = Outcome { try EPUBArchive(url: url, backing: .mapped).paths.sorted() }
        let positioned = Outcome { try EPUBArchive(url: url, backing: .positioned).paths.sorted() }
        #expect(mapped == positioned, "\(name): the directory", sourceLocation: sourceLocation)
        guard case let .value(paths) = mapped,
              let one = try? EPUBArchive(url: url, backing: .mapped),
              let other = try? EPUBArchive(url: url, backing: .positioned)
        else { return }

        for path in paths {
            #expect(one.size(of: path) == other.size(of: path), "\(name): size of \(path)", sourceLocation: sourceLocation)
            #expect(
                one.extractedSize(of: path) == other.extractedSize(of: path),
                "\(name): extracted size of \(path)", sourceLocation: sourceLocation)
            let read = Outcome { try one.read(path) }
            let otherRead = Outcome { try other.read(path) }
            #expect(read == otherRead, "\(name): read of \(path)", sourceLocation: sourceLocation)
            guard extracting else { continue }
            expectSameExtraction(
                of: path, from: one, and: other, in: scratch, label: name,
                ceiling: EPUBArchive.maximumExtractedSize, sliceSize: 1 << 20, sourceLocation: sourceLocation)
        }
    }

    /// Streams one entry out of both archives and compares what landed, or
    /// what each refused with.
    static func expectSameExtraction(
        of path: String, from one: EPUBArchive, and other: EPUBArchive, in scratch: ScratchFolder,
        label: String, ceiling: Int, sliceSize: Int,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) {
        let first = scratch.url.appendingPathComponent("mapped-\(UUID().uuidString)")
        let second = scratch.url.appendingPathComponent("positioned-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let mapped = Outcome { try one.extract(path, to: first, ceiling: ceiling, sliceSize: sliceSize); return true }
        let positioned = Outcome { try other.extract(path, to: second, ceiling: ceiling, sliceSize: sliceSize); return true }
        #expect(
            mapped == positioned, "\(label): extraction of \(path) at \(sliceSize) a slice",
            sourceLocation: sourceLocation)
        let manager = FileManager.default
        #expect(
            manager.fileExists(atPath: first.path) == manager.fileExists(atPath: second.path),
            "\(label): whether \(path) was written", sourceLocation: sourceLocation)
        if manager.fileExists(atPath: first.path), manager.fileExists(atPath: second.path) {
            #expect(
                manager.contentsEqual(atPath: first.path, andPath: second.path),
                "\(label): the bytes of \(path)", sourceLocation: sourceLocation)
        }
        // A refusal leaves no half-written file beside either.
        #expect(!manager.fileExists(atPath: second.path + ".partial"), sourceLocation: sourceLocation)
    }
}

@Suite("An archive read a range at a time reads as the mapped one does")
struct ArchiveBackingParityTests {
    /// Every EPUB the suite has, found rather than listed, so one added
    /// later is held to this without anyone remembering to add it here.
    static var fixtures: [URL] {
        guard let folder = Bundle.module.url(forResource: "Fixtures", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == "epub" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @Test("every fixture: the same directory, sizes, reads and extractions")
    func everyFixture() throws {
        let fixtures = Self.fixtures
        // The sixteen there were when this was written. Fewer means the
        // search is broken, and a test that compared nothing would pass.
        #expect(fixtures.count >= 16, "found only \(fixtures.map(\.lastPathComponent))")
        let scratch = try ScratchFolder()
        for fixture in fixtures {
            ArchiveParity.expectSame(at: fixture, in: scratch)
        }
    }

    @Test("every fixture opens as the same book through either")
    func everyFixtureAsAPackage() throws {
        for fixture in Self.fixtures {
            let mapped = Outcome { try Self.summary(EPUBPackage.open(archive: EPUBArchive(url: fixture, backing: .mapped))) }
            let positioned = Outcome {
                try Self.summary(EPUBPackage.open(archive: EPUBArchive(url: fixture, backing: .positioned)))
            }
            #expect(mapped == positioned, "\(fixture.lastPathComponent)")
        }
    }

    /// Enough of a package to tell two readings of one book apart: its
    /// title, its spine in order, and its narration, entry by entry.
    static func summary(_ package: EPUBPackage) -> [String] {
        let timeline = SMILParser.timeline(for: package)
        return [package.metadata.title ?? "", "\(timeline.entries.count)", "\(timeline.totalDuration)"]
            + package.spine.map(\.href)
            + timeline.entries.map { "\($0.audioHref) \($0.start) \($0.end) \($0.fragmentID)" }
    }

    /// The books the servers really aligned: 79 MB of narration in one, and
    /// each generation's own way of writing an archive in the rest.
    static let alignedBooks = [RealAlignmentTests.path]
        + RealAlignmentV3Tests.pairs.flatMap { [$0.interludePath, $0.loopPath] }

    @Test(
        "the books the servers aligned: the same directory, sizes, reads and extractions",
        .enabled(if: ReleaseRun.shouldRun(needing: ArchiveBackingParityTests.alignedBooks)))
    func alignedBooksReadTheSame() throws {
        guard ReleaseRun.require(Self.alignedBooks) else { return }
        let scratch = try ScratchFolder()
        for path in Self.alignedBooks {
            ArchiveParity.expectSame(at: URL(fileURLWithPath: path), in: scratch)
        }
    }

    /// The lying members, the bomb, the undeclared size and the empty one:
    /// refused or delivered alike, at a slice small enough that both the
    /// compressed bytes and the inflated ones cross many of them.
    @Test("the hostile members are refused, and the honest ones delivered, alike")
    func hostileMembers() throws {
        let scratch = try ScratchFolder()
        let url = try scratch.file(StreamingExtractTests.bytes())
        ArchiveParity.expectSame(at: url, in: scratch)
        let mapped = try EPUBArchive(url: url, backing: .mapped)
        let positioned = try EPUBArchive(url: url, backing: .positioned)
        for path in mapped.paths.sorted() {
            for (ceiling, slice) in [(Int.max, 4096), (Int.max, 7), (100_000, 4096), (Int.max, 0)] {
                ArchiveParity.expectSameExtraction(
                    of: path, from: mapped, and: positioned, in: scratch, label: "hostile",
                    ceiling: ceiling, sliceSize: slice)
            }
            let capped = Outcome { try mapped.read(path, maximumSize: 64 * 1024) }
            let otherCapped = Outcome { try positioned.read(path, maximumSize: 64 * 1024) }
            #expect(capped == otherCapped, "capped read of \(path)")
        }
    }

    /// Crafted directories, each one a way an archive has been malformed at
    /// this parser before. Whatever the mapped reader makes of each, the
    /// positioned one makes the same.
    @Test("archives malformed in every way the suite knows are refused alike")
    func malformedArchives() throws {
        var record = Data([0x50, 0x4B, 0x06, 0x06])
        record.append(ZIPBytes.le64(44))
        record.append(ZIPBytes.le16(45))
        record.append(ZIPBytes.le16(45))
        record.append(ZIPBytes.le32(0))
        record.append(ZIPBytes.le32(0))
        record.append(ZIPBytes.le64(0))
        record.append(ZIPBytes.le64(0))
        record.append(ZIPBytes.le64(0))
        record.append(ZIPBytes.le64(0))
        let honest = ZIPBytes.archive([
            .init(name: "mimetype", payload: Data("application/epub+zip".utf8)),
            .init(name: "dir/inner.txt", payload: Data("payload".utf8)),
        ])
        let archives: [(String, Data)] = [
            ("empty", Data()),
            ("ten bytes", Data(repeating: 0x41, count: 10)),
            ("twenty-two zeros", Data(count: 22)),
            ("no directory", Data(repeating: 0x50, count: 70_000)),
            ("honest", honest),
            ("cut short", honest.prefix(honest.count - 9)),
            ("cut inside the directory", honest.prefix(honest.count - 40)),
            ("bytes after the end record", honest + Data(repeating: 0x20, count: 300)),
            ("zip64 record", ZIPBytes.zip64Locator(recordOffset: 0, prefix: record)),
            ("zip64 locator above Int.max", ZIPBytes.zip64Locator(recordOffset: 0x8000_0000_0000_0000)),
            ("zip64 locator just under Int.max", ZIPBytes.zip64Locator(recordOffset: 0x7FFF_FFFF_FFFF_FFF0)),
            ("zip64 locator to nothing", ZIPBytes.zip64Locator(recordOffset: 0)),
            ("zip64 extra above Int.max", ZIPBytes.zip64ExtraArchive(localOffset: 0x8000_0000_0000_0000)),
            ("zip64 extra just under Int.max", ZIPBytes.zip64ExtraArchive(localOffset: 0x7FFF_FFFF_FFFF_FFF0)),
            ("zip64 extra to zero", ZIPBytes.zip64ExtraArchive(localOffset: 0)),
            ("zip64 extra cut short", TruncatedZip64ExtraTests.archive(declaredFieldSize: 4)),
            ("zip64 extra whole", TruncatedZip64ExtraTests.archive(declaredFieldSize: 8)),
            ("duplicate record", DuplicateRecordTests.archive()),
        ] + WidthTests.crafted
        let scratch = try ScratchFolder()
        for (name, data) in archives {
            let url = try scratch.file(data, named: name.replacingOccurrences(of: " ", with: "-") + ".epub")
            // And against the in-memory reader the rest of the suite uses,
            // which is the mapped one with no file under it.
            let inMemory = Outcome { try EPUBArchive(data: data).paths.sorted() }
            let positioned = Outcome { try EPUBArchive(url: url, backing: .positioned).paths.sorted() }
            #expect(inMemory == positioned, "\(name): the directory")
            ArchiveParity.expectSame(at: url, in: scratch)
        }
    }
}

@Suite("An archive read a range at a time")
struct PositionedArchiveTests {
    /// Bytes deflate can do nothing with, so the compressed payload is as
    /// long as the original and crosses as many slices.
    static func noise(_ count: Int) -> Data {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        return Data((0 ..< count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 33)
        })
    }

    /// A deflate stream with a stretch in its middle overwritten: not cut
    /// short, but wrong.
    static func damaged(_ deflated: Data) -> Data {
        var damaged = deflated
        let middle = damaged.count / 2
        damaged.replaceSubrange(middle ..< middle + 16, with: Data(repeating: 0xFF, count: 16))
        return damaged
    }

    /// A deflated member whose compressed bytes are fed to the decoder in
    /// many runs is the path only this backing has: the mapped one hands the
    /// decoder the whole payload at once.
    @Test("a deflated member longer than many slices is inflated a slice of input at a time")
    func deflatedAcrossManySlices() throws {
        let original = Self.noise(300_000) + Data(StreamingExtractTests.text.utf8) + Self.noise(50_000)
        let deflated = try #require(InflateHonestyTests.deflate(original))
        #expect(deflated.count > 300_000, "the payload has to outlast the slices for this to test anything")
        // Prose, which deflate turns into codes and references back: bytes
        // overwritten in the middle of that are a stream that cannot be read,
        // where in the middle of noise they would only be different noise.
        let text = Data(StreamingExtractTests.text.utf8)
        let damaged = Self.damaged(try #require(InflateHonestyTests.deflate(text)))
        let scratch = try ScratchFolder()
        let url = try scratch.file(ZIPBytes.archive([
            .init(name: "first.txt", payload: Data("first".utf8)),
            .init(name: "Audio/track.mp3", payload: deflated, method: 8, declaredUncompressedSize: UInt32(original.count)),
            .init(name: "Audio/unknown.mp3", payload: deflated, method: 8, declaredUncompressedSize: 0),
            .init(name: "Audio/cut.mp3", payload: deflated.prefix(deflated.count / 2), method: 8,
                  declaredUncompressedSize: UInt32(original.count)),
            .init(name: "Audio/cut-unknown.mp3", payload: deflated.prefix(deflated.count / 2), method: 8,
                  declaredUncompressedSize: 0),
            .init(name: "Audio/damaged.mp3", payload: damaged, method: 8,
                  declaredUncompressedSize: UInt32(text.count)),
            .init(name: "Audio/damaged-unknown.mp3", payload: damaged, method: 8,
                  declaredUncompressedSize: 0),
            .init(name: "last.txt", payload: Data("last".utf8)),
        ]))
        let mapped = try EPUBArchive(url: url, backing: .mapped)
        let positioned = try EPUBArchive(url: url, backing: .positioned)
        for slice in [61, 4096, 65_536, 1 << 20] {
            let destination = scratch.url.appendingPathComponent("track-\(slice).mp3")
            try positioned.extract("Audio/track.mp3", to: destination, ceiling: .max, sliceSize: slice)
            #expect(try Data(contentsOf: destination) == original, "at \(slice) a slice")
            for path in [
                "Audio/unknown.mp3", "Audio/cut.mp3", "Audio/cut-unknown.mp3",
                "Audio/damaged.mp3", "Audio/damaged-unknown.mp3",
            ] {
                ArchiveParity.expectSameExtraction(
                    of: path, from: mapped, and: positioned, in: scratch, label: "noise",
                    ceiling: .max, sliceSize: slice)
            }
        }
        // And the one cut short is a thrown error through both, not a file.
        #expect(throws: EPUBError.self) {
            try positioned.extract(
                "Audio/cut.mp3", to: scratch.url.appendingPathComponent("cut.mp3"), ceiling: .max, sliceSize: 4096)
        }
        #expect(try positioned.read("Audio/track.mp3") == original)
    }

    /// The window that makes small reads cheap is one variable between every
    /// reader of the archive. Read out of order, and by many at once, each
    /// still gets its own entry's bytes.
    @Test("entries read out of order, and by many tasks at once, are each their own")
    func concurrentReads() async throws {
        let entries = (0 ..< 40).map { index in
            ZIPBytes.Entry(name: "chapter-\(index).xhtml", payload: Self.noise(900 + index * 331))
        }
        let scratch = try ScratchFolder()
        let archive = try EPUBArchive(url: try scratch.file(ZIPBytes.archive(entries)), backing: .positioned)
        for entry in entries.reversed() {
            #expect(try archive.read(entry.name) == entry.payload)
        }
        let expected = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0.payload) })
        let mismatches = await withTaskGroup(of: Int.self) { group in
            for _ in 0 ..< 8 {
                group.addTask {
                    var wrong = 0
                    for name in expected.keys.shuffled() where (try? archive.read(name)) != expected[name] {
                        wrong += 1
                    }
                    return wrong
                }
            }
            return await group.reduce(0, +)
        }
        #expect(mismatches == 0)
    }

    @Test("a file that is not there fails as the mapped reader fails")
    func missingFile() throws {
        let nowhere = URL(fileURLWithPath: "/nonexistent/issa-archive-backing.epub")
        let mapped = Outcome { try EPUBArchive(url: nowhere, backing: .mapped).paths }
        let positioned = Outcome { try EPUBArchive(url: nowhere, backing: .positioned).paths }
        #expect(mapped == positioned)
        #expect(positioned == .failed("NSCocoaErrorDomain \(CocoaError.fileReadNoSuchFile.rawValue)"))
    }

    @Test("a folder is refused, not read")
    func aFolder() throws {
        let scratch = try ScratchFolder()
        #expect(throws: (any Error).self) { try EPUBArchive(url: scratch.url, backing: .positioned) }
        #expect(throws: (any Error).self) { try EPUBArchive(url: scratch.url, backing: .mapped) }
    }

    /// The length is taken once, when the archive is opened. A file cut
    /// under it afterwards is a thrown error at the read that runs off the
    /// end, where a mapping would have been a fault.
    @Test("a file cut short after it was opened is a thrown error at the read")
    func cutAfterOpening() throws {
        let scratch = try ScratchFolder()
        let payload = Self.noise(200_000)
        let url = try scratch.file(ZIPBytes.archive([.init(name: "big.bin", payload: payload)]))
        let archive = try EPUBArchive(url: url, backing: .positioned)
        #expect(try archive.read("big.bin") == payload)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 1000)
        try handle.close()
        #expect(throws: EPUBError.self) { try archive.read("big.bin") }
        #expect(throws: EPUBError.self) {
            try archive.extract("big.bin", to: scratch.url.appendingPathComponent("big.bin"))
        }
    }

    /// The book stays readable for as long as the archive is held, as a
    /// mapping does: removing a download while it plays must not take the
    /// sentence being read with it.
    @Test("an archive whose file is removed goes on reading")
    func removedWhileOpen() throws {
        let scratch = try ScratchFolder()
        let payload = Self.noise(100_000)
        let url = try scratch.file(ZIPBytes.archive([.init(name: "kept.bin", payload: payload)]))
        let archive = try EPUBArchive(url: url, backing: .positioned)
        try FileManager.default.removeItem(at: url)
        #expect(try archive.read("kept.bin") == payload)
    }

    @Test("the platform's own choice is the mapping everywhere but the Watch")
    func platformDefault() {
        #if os(watchOS)
        #expect(EPUBArchive.Backing.platformDefault == .positioned)
        #else
        #expect(EPUBArchive.Backing.platformDefault == .mapped)
        #endif
    }

    /// Held in memory whole, so refused before it is read rather than after:
    /// the one place this backing is stricter than the mapping, which can
    /// hand the decoder a slice of any length for nothing.
    @Test("a compressed payload past the in-memory cap is refused by read before it is read")
    func compressedPastTheCap() throws {
        let original = Self.noise(200_000)
        let deflated = try #require(InflateHonestyTests.deflate(original))
        let scratch = try ScratchFolder()
        let url = try scratch.file(ZIPBytes.archive([
            .init(name: "track.mp3", payload: deflated, method: 8, declaredUncompressedSize: UInt32(original.count)),
        ]))
        let positioned = try EPUBArchive(url: url, backing: .positioned)
        #expect(throws: EPUBError.malformedArchive("entry of \(deflated.count) compressed bytes is past read's cap")) {
            try positioned.read("track.mp3", maximumSize: 100_000)
        }
        // Streamed, it is delivered whole.
        let destination = scratch.url.appendingPathComponent("track.mp3")
        try positioned.extract("track.mp3", to: destination)
        #expect(try Data(contentsOf: destination) == original)
    }
}

/// The sizes and offsets a ZIP directory holds are 32 bits wide, unsigned,
/// and so run to 4 GiB. Every platform but one counts in a 64-bit `Int` that
/// holds any of them. On the Watches that run `arm64_32` an `Int` is 32 bits:
/// the top half of that range does not fit, `0xFFFF_FFFF` is not an `Int`
/// literal at all, and `Int(_:)` traps where `Int(exactly:)` returns nil.
///
/// The tests run on a Mac, where none of that can happen. What they pin is
/// the path: that the markers are recognised as the 32-bit values they are
/// read as, that every field goes through the conversion that can refuse,
/// and, with the width named as `Int32`, that it does refuse what a 32-bit
/// `Int` could not hold. What only a 32-bit run could add is that no other
/// sum on the way traps, which is what the cap on an archive's length is for.
@Suite("Sizes and offsets a 32-bit Int cannot hold")
struct WidthTests {
    /// One central-directory record and its end record, with every field
    /// that matters the caller's to choose.
    static func directory(
        compressed: UInt32 = 4, uncompressed: UInt32 = 4, localOffset: UInt32 = 0,
        method: UInt16 = 0, extra: Data = Data(), directoryOffset: UInt32 = 0,
    ) -> Data {
        var out = Data()
        let name = Data("a".utf8)
        out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
        out.append(ZIPBytes.le16(45))
        out.append(ZIPBytes.le16(45))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(method))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le32(0))
        out.append(ZIPBytes.le32(compressed))
        out.append(ZIPBytes.le32(uncompressed))
        out.append(ZIPBytes.le16(UInt16(name.count)))
        out.append(ZIPBytes.le16(UInt16(extra.count)))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le32(0))
        out.append(ZIPBytes.le32(localOffset))
        out.append(name)
        out.append(extra)

        let directorySize = UInt32(out.count)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(1))
        out.append(ZIPBytes.le16(1))
        out.append(ZIPBytes.le32(directorySize))
        out.append(ZIPBytes.le32(directoryOffset))
        out.append(ZIPBytes.le16(0))
        return out
    }

    /// A zip64 extra field holding these values, in the order the format
    /// gives them.
    static func zip64Extra(_ values: [UInt64]) -> Data {
        var out = ZIPBytes.le16(0x0001)
        out.append(ZIPBytes.le16(UInt16(values.count * 8)))
        for value in values { out.append(ZIPBytes.le64(value)) }
        return out
    }

    static let marker: UInt32 = 0xFFFF_FFFF
    static let twoGigabytes: UInt32 = 0x8000_0000

    /// Each crafted directory, for the parity test: the positioned reader
    /// has to make of every one what the mapped reader does.
    static var crafted: [(String, Data)] {
        [
            ("a size of 2 GiB", directory(uncompressed: twoGigabytes, method: 8)),
            ("a compressed size of 2 GiB", directory(compressed: twoGigabytes)),
            ("an offset of 2 GiB", directory(localOffset: twoGigabytes)),
            ("a size one below the marker", directory(compressed: marker - 1, uncompressed: marker - 1)),
            ("markers with no extra field", directory(compressed: marker, uncompressed: marker, localOffset: marker)),
            ("markers answered",
             directory(compressed: marker, uncompressed: marker, localOffset: marker, extra: zip64Extra([4, 4, 0]))),
            ("one marker answered", directory(uncompressed: marker, extra: zip64Extra([4]))),
            ("a directory offset of 2 GiB", directory(directoryOffset: twoGigabytes)),
            ("a directory offset marked with no locator", directory(directoryOffset: marker)),
        ]
    }

    @Test("a field converts where it fits and is refused where it does not, at either width")
    func conversion() throws {
        // As every platform but the older Watches reads them.
        #expect(try EPUBArchive.addressable(0) == 0)
        if MemoryLayout<Int>.size == 8 {
            #expect(try EPUBArchive.addressable(Self.twoGigabytes) == 0x8000_0000)
            #expect(try EPUBArchive.addressable(Self.marker) == 0xFFFF_FFFF)
        }
        // As an `arm64_32` Watch reads them.
        #expect(try EPUBArchive.addressable(0x7FFF_FFFF, as: Int32.self) == Int32.max)
        #expect(throws: EPUBError.self) { try EPUBArchive.addressable(Self.twoGigabytes, as: Int32.self) }
        #expect(throws: EPUBError.self) { try EPUBArchive.addressable(Self.marker - 1, as: Int32.self) }
        #expect(throws: EPUBError.self) { try EPUBArchive.addressable(Self.marker, as: Int32.self) }
    }

    @Test("the marker is the 32-bit value the fields are read as")
    func theMarker() {
        #expect(EPUBArchive.zip64Marker == UInt32.max)
        // And 4 GiB, the most an entry without zip64 sizes can declare, is
        // the ceiling wherever an `Int` can count that far.
        if MemoryLayout<Int>.size == 8 {
            #expect(EPUBArchive.maximumExtractedSize == 4 * 1024 * 1024 * 1024)
        } else {
            #expect(EPUBArchive.maximumExtractedSize == Int.max)
        }
        #expect(EPUBArchive.maximumArchiveSize < Int.max)
        #expect(EPUBArchive.maximumArchiveSize > Int.max - (1 << 25))
    }

    /// 2 GiB and up, but not the marker: a real value, read from the field
    /// itself. The entry is listed, its claim is not believed, and asking
    /// for it is a thrown error.
    @Test("a size or offset of 2 GiB or more is read from its field, and its entry fails as a read")
    func largeFields() throws {
        let sized = try EPUBArchive(data: Self.directory(uncompressed: Self.twoGigabytes, method: 8))
        #expect(sized.contains("a"))
        #expect(sized.size(of: "a") == nil, "four compressed bytes cannot be 2 GiB")
        #expect(throws: EPUBError.self) { try sized.read("a") }

        let compressed = try EPUBArchive(data: Self.directory(compressed: Self.twoGigabytes))
        #expect(compressed.contains("a"))
        #expect(compressed.size(of: "a") == nil)
        #expect(throws: EPUBError.self) { try compressed.read("a") }

        let offset = try EPUBArchive(data: Self.directory(localOffset: Self.twoGigabytes))
        #expect(offset.contains("a"))
        #expect(throws: EPUBError.malformedArchive("truncated local header")) { try offset.read("a") }
    }

    /// The comparison that did not compile for a 32-bit `Int`. A marked
    /// field takes its value from the extra field, in the format's order.
    @Test("marked fields are answered from the zip64 extra field")
    func markersAnswered() throws {
        // A local header for the entry to be read from: the directory sits
        // after it, and the extra field says where it is.
        var local = Data([0x50, 0x4B, 0x03, 0x04])
        local.append(Data(count: 22))
        local.append(ZIPBytes.le16(1))
        local.append(ZIPBytes.le16(0))
        local.append(Data("a".utf8))
        local.append(Data("book".utf8))
        let directory = Self.directory(
            compressed: Self.marker, uncompressed: Self.marker, localOffset: Self.marker,
            extra: Self.zip64Extra([4, 4, 0]), directoryOffset: UInt32(local.count))
        let archive = try EPUBArchive(data: local + directory)
        #expect(archive.size(of: "a") == 4)
        #expect(String(decoding: try archive.read("a"), as: UTF8.self) == "book")

        // Only the uncompressed size marked: only one value is taken.
        let one = try EPUBArchive(data: local + Self.directory(
            uncompressed: Self.marker, extra: Self.zip64Extra([4]), directoryOffset: UInt32(local.count)))
        #expect(String(decoding: try one.read("a"), as: UTF8.self) == "book")
    }

    /// With no extra field to answer it, a marker stays the value it is,
    /// which no bound lets through: listed, size unknown, and a thrown error
    /// when read. On a 32-bit `Int` the same archive is refused when opened,
    /// since that value has no `Int` to be.
    @Test("a marked field nothing answers keeps the marker's value, and fails as a read")
    func markersUnanswered() throws {
        let archive = try EPUBArchive(data: Self.directory(
            compressed: Self.marker, uncompressed: Self.marker, localOffset: Self.marker))
        #expect(archive.contains("a"))
        #expect(archive.size(of: "a") == nil)
        #expect(archive.extractedSize(of: "a") == nil)
        #expect(throws: EPUBError.malformedArchive("truncated local header")) { try archive.read("a") }
    }

    @Test("a directory offset the file cannot hold is out of bounds, and a marked one needs its locator")
    func directoryOffsets() {
        #expect(throws: EPUBError.malformedArchive("central directory out of bounds")) {
            try EPUBArchive(data: Self.directory(directoryOffset: Self.twoGigabytes))
        }
        #expect(throws: EPUBError.malformedArchive("zip64 locator missing")) {
            try EPUBArchive(data: Self.directory(directoryOffset: Self.marker))
        }
    }

    /// A guess at an undeclared size is eight times the payload. Past
    /// 256 MB of payload that product is more than a 32-bit `Int`; the guess
    /// now saturates, and is capped as it always was.
    @Test("an undeclared size still inflates from a guess")
    func undeclaredSizes() throws {
        let original = Data(StreamingExtractTests.text.utf8)
        let deflated = try #require(InflateHonestyTests.deflate(original))
        #expect(try Inflate.raw(deflated, expectedSize: 0) == original)
    }
}
