import Compression
import Foundation
import Testing

@testable import IssaEPUB

/// Byte-level ZIP construction, because these tests are about the bytes.
///
/// The real-book fixtures prove the happy path; what they cannot prove is that
/// a *hostile* archive — every field attacker-chosen, downloaded straight from
/// whatever server the reader points the app at — throws `malformedArchive`
/// rather than trapping. A trap here is an uncatchable crash on every attempt
/// to open the book, repeated forever because the download is cached.
///
/// Internal, not private: `ArchiveBackingTests` reads the same crafted
/// archives through the other backing.
enum ZIPBytes {
    static func le16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    static func le32(_ value: UInt32) -> Data {
        Data((0 ..< 4).map { UInt8((value >> ($0 * 8)) & 0xFF) })
    }

    static func le64(_ value: UInt64) -> Data {
        Data((0 ..< 8).map { UInt8((value >> ($0 * 8)) & 0xFF) })
    }

    struct Entry {
        let name: String
        let payload: Data
        /// 0 = stored, 8 = deflate.
        var method: UInt16 = 0
        /// The size the central directory *claims*; defaults to the truth.
        var declaredUncompressedSize: UInt32?
    }

    /// A structurally valid archive built from whole cloth.
    static func archive(_ entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let uncompressed = entry.declaredUncompressedSize ?? UInt32(entry.payload.count)
            let offset = UInt32(out.count)

            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04]) // local header
            out.append(le16(20)) // version needed
            out.append(le16(0)) // flags
            out.append(le16(entry.method))
            out.append(le16(0)) // time
            out.append(le16(0)) // date
            out.append(le32(0)) // crc, unread
            out.append(le32(UInt32(entry.payload.count)))
            out.append(le32(uncompressed))
            out.append(le16(UInt16(name.count)))
            out.append(le16(0)) // extra length
            out.append(name)
            out.append(entry.payload)

            central.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            central.append(le16(20)) // version made by
            central.append(le16(20)) // version needed
            central.append(le16(0)) // flags
            central.append(le16(entry.method))
            central.append(le16(0)) // time
            central.append(le16(0)) // date
            central.append(le32(0)) // crc
            central.append(le32(UInt32(entry.payload.count)))
            central.append(le32(uncompressed))
            central.append(le16(UInt16(name.count)))
            central.append(le16(0)) // extra length
            central.append(le16(0)) // comment length
            central.append(le16(0)) // disk start
            central.append(le16(0)) // internal attributes
            central.append(le32(0)) // external attributes
            central.append(le32(offset))
            central.append(name)
        }
        let directoryOffset = UInt32(out.count)
        out.append(central)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06]) // EOCD
        out.append(le16(0))
        out.append(le16(0))
        out.append(le16(UInt16(entries.count)))
        out.append(le16(UInt16(entries.count)))
        out.append(le32(UInt32(central.count)))
        out.append(le32(directoryOffset))
        out.append(le16(0))
        return out
    }

    /// An EOCD whose count and offset saturate, plus a Zip64 locator pointing
    /// at `recordOffset` — the smallest file that reaches the Zip64 path.
    static func zip64Locator(recordOffset: UInt64, prefix: Data = Data()) -> Data {
        var out = prefix
        out.append(contentsOf: [0x50, 0x4B, 0x06, 0x07]) // locator
        out.append(le32(0)) // disk
        out.append(le64(recordOffset))
        out.append(le32(1)) // total disks
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06]) // EOCD
        out.append(le16(0))
        out.append(le16(0))
        out.append(le16(0xFFFF)) // count on disk, saturated
        out.append(le16(0xFFFF)) // total count, saturated
        out.append(le32(0)) // directory size
        out.append(le32(0xFFFF_FFFF)) // directory offset, saturated
        out.append(le16(0))
        return out
    }

    /// One central-directory entry whose 32-bit local-header offset saturates
    /// and whose Zip64 extra field carries `localOffset` as the real value.
    static func zip64ExtraArchive(localOffset: UInt64) -> Data {
        var out = Data()
        let name = Data("a".utf8)
        out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
        out.append(le16(45))
        out.append(le16(45))
        out.append(le16(0))
        out.append(le16(0)) // stored
        out.append(le16(0)) // time
        out.append(le16(0)) // date
        out.append(le32(0)) // crc
        out.append(le32(4)) // compressed
        out.append(le32(4)) // uncompressed
        out.append(le16(UInt16(name.count)))
        out.append(le16(12)) // extra length: header + one 8-byte value
        out.append(le16(0)) // comment length
        out.append(le16(0)) // disk start
        out.append(le16(0)) // internal attributes
        out.append(le32(0)) // external attributes
        out.append(le32(0xFFFF_FFFF)) // local offset, saturated
        out.append(name)
        out.append(le16(0x0001)) // Zip64 extra header
        out.append(le16(8))
        out.append(le64(localOffset))

        let directorySize = UInt32(out.count)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06]) // EOCD
        out.append(le16(0))
        out.append(le16(0))
        out.append(le16(1))
        out.append(le16(1))
        out.append(le32(directorySize))
        out.append(le32(0)) // directory at the start
        out.append(le16(0))
        return out
    }
}

@Suite("Hostile archives throw instead of trapping")
struct MalformedArchiveTests {
    /// The trap the fix removes: `Int(UInt64)` has no representable result for
    /// a locator offset with the top bit set, and aborted the process.
    /// The shape a real zip64 EPUB has: a well-formed record the parser must
    /// read rather than reject. With the wrong signature constant this threw
    /// "bad zip64 record", so every genuine zip64 archive was permanently
    /// unopenable — permanently because the download is cached.
    @Test("a well-formed zip64 record is read, not rejected")
    func acceptsARealZip64Record() throws {
        var record = Data([0x50, 0x4B, 0x06, 0x06])
        record.append(ZIPBytes.le64(44))
        record.append(ZIPBytes.le16(45))
        record.append(ZIPBytes.le16(45))
        record.append(ZIPBytes.le32(0))
        record.append(ZIPBytes.le32(0))
        record.append(ZIPBytes.le64(0))   // entries on disk
        record.append(ZIPBytes.le64(0))   // total entries
        record.append(ZIPBytes.le64(0))   // directory size
        record.append(ZIPBytes.le64(0))   // directory offset
        let data = ZIPBytes.zip64Locator(recordOffset: 0, prefix: record)
        // An empty directory: nothing to read, but the record itself parsed.
        let archive = try EPUBArchive(data: data)
        #expect(!archive.contains("anything"))
    }

    @Test("a zip64 locator offset above Int.max is a thrown error")
    func locatorOffsetAboveIntMax() {
        let data = ZIPBytes.zip64Locator(recordOffset: 0x8000_0000_0000_0000)
        #expect(throws: EPUBError.self) { try EPUBArchive(data: data) }
    }

    /// Just under `Int.max` survives the conversion; the old `zip64 + 56`
    /// bounds check then overflowed instead. Subtraction-side bounds throw.
    @Test("a zip64 locator offset just under Int.max is a thrown error")
    func locatorOffsetJustUnderIntMax() {
        let data = ZIPBytes.zip64Locator(recordOffset: 0x7FFF_FFFF_FFFF_FFF0)
        #expect(throws: EPUBError.self) { try EPUBArchive(data: data) }
    }

    /// A fake Zip64 EOCD record the parser accepts, whose entry count no file
    /// this size could hold — unbounded, it fed `reserveCapacity` directly.
    ///
    /// `PK\x06\x06`, the real zip64 signature. This used to be `PK\x05\x06`
    /// with a comment calling it "the signature the parser checks for" — which
    /// was true, and was the bug: the parser checked for the regular EOCD's
    /// signature, so the fixture encoded the defect rather than catching it.
    @Test("a zip64 record declaring an impossible entry count is a thrown error")
    func implausibleZip64Count() {
        var record = Data([0x50, 0x4B, 0x06, 0x06])
        record.append(ZIPBytes.le64(44)) // record size
        record.append(ZIPBytes.le16(45))
        record.append(ZIPBytes.le16(45))
        record.append(ZIPBytes.le32(0)) // disk
        record.append(ZIPBytes.le32(0)) // directory disk
        record.append(ZIPBytes.le64(0xFFFF_FFFF_FFFF)) // entries on disk
        record.append(ZIPBytes.le64(0xFFFF_FFFF_FFFF)) // total entries
        record.append(ZIPBytes.le64(46)) // directory size
        record.append(ZIPBytes.le64(0)) // directory offset
        let data = ZIPBytes.zip64Locator(recordOffset: 0, prefix: record)
        #expect(throws: EPUBError.self) { try EPUBArchive(data: data) }
    }

    /// The per-entry variant of the same trap: the Zip64 *extra field* carried
    /// the unrepresentable value, and `Int(UInt64)` aborted during open.
    @Test("a zip64 extra field above Int.max is a thrown error at open")
    func extraFieldAboveIntMax() {
        let data = ZIPBytes.zip64ExtraArchive(localOffset: 0x8000_0000_0000_0000)
        #expect(throws: EPUBError.self) { try EPUBArchive(data: data) }
    }

    /// A representable but absurd local-header offset opened fine and then
    /// trapped on `base + 30` in `extract`. It must fail as a *read* error —
    /// on the entry, when it is asked for, not the whole archive.
    @Test("an absurd zip64 local-header offset fails the read, not the process")
    func extraFieldJustUnderIntMax() throws {
        let archive = try EPUBArchive(data: ZIPBytes.zip64ExtraArchive(localOffset: 0x7FFF_FFFF_FFFF_FFF0))
        #expect(archive.contains("a"))
        #expect(throws: EPUBError.self) { try archive.read("a") }
    }

    /// The builder itself must produce archives the reader accepts, or every
    /// test above passes by failing early for the wrong reason.
    @Test("the crafted-archive builder round-trips through the reader")
    func builderRoundTrips() throws {
        let archive = try EPUBArchive(data: ZIPBytes.archive([
            .init(name: "mimetype", payload: Data("application/epub+zip".utf8)),
            .init(name: "dir/inner.txt", payload: Data("payload".utf8)),
        ]))
        #expect(String(decoding: try archive.read("mimetype"), as: UTF8.self) == "application/epub+zip")
        #expect(String(decoding: try archive.read("dir/inner.txt"), as: UTF8.self) == "payload")
        #expect(archive.size(of: "dir/inner.txt") == 7)
    }
}

@Suite("Inflate refuses implausible sizes")
struct InflateBoundsTests {
    /// Raw DEFLATE of "hello" — five bytes in, five out, a 0.7:1 ratio.
    static let helloDeflated = Data([0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x07, 0x00])

    @Test("a correct declared size still inflates")
    func inflatesWithDeclaredSize() throws {
        let inflated = try Inflate.raw(Self.helloDeflated, expectedSize: 5)
        #expect(String(decoding: inflated, as: UTF8.self) == "hello")
    }

    @Test("an unknown declared size still inflates")
    func inflatesWithUnknownSize() throws {
        let inflated = try Inflate.raw(Self.helloDeflated, expectedSize: 0)
        #expect(String(decoding: inflated, as: UTF8.self) == "hello")
    }

    /// DEFLATE cannot beat ~1032:1, so a seven-byte payload claiming
    /// gigabytes is a zip bomb. `Data(count:)` of that claim aborted the
    /// process before a single compressed byte was examined.
    @Test("a declared size no deflate stream could produce is a thrown error")
    func refusesImplausibleSize() {
        #expect(throws: EPUBError.self) { try Inflate.raw(Self.helloDeflated, expectedSize: Int.max) }
        #expect(throws: EPUBError.self) { try Inflate.raw(Self.helloDeflated, expectedSize: 1 << 40) }
    }

    /// The same bomb end-to-end: the declared size travels from the central
    /// directory through `extract`, and the first read throws.
    @Test("a zip bomb's first read throws rather than allocating its claim")
    func refusesBombInsideArchive() throws {
        let archive = try EPUBArchive(data: ZIPBytes.archive([
            .init(
                name: "bomb.xhtml", payload: Self.helloDeflated,
                method: 8, declaredUncompressedSize: 0xFFFF_FFFE,
            ),
        ]))
        #expect(throws: EPUBError.self) { try archive.read("bomb.xhtml") }
    }
}

/// Manifest hrefs are URIs: every mainstream producer writes a space as `%20`
/// and an accented letter as UTF-8 escapes, while the ZIP entry name holds the
/// raw characters. Compared byte-for-byte the two never match, and a
/// spec-conformant book was unreadable — every chapter a `missingResource`.
@Suite("Percent-encoded hrefs")
struct PercentEncodedHrefTests {
    @Test("resolve decodes the escapes producers actually write")
    func resolveDecodes() {
        #expect(EPUBPackage.resolve("Text/Chapter%201.xhtml", relativeTo: "OEBPS/content.opf")
            == "OEBPS/Text/Chapter 1.xhtml")
        #expect(EPUBPackage.resolve("Caf%C3%A9.xhtml", relativeTo: "OEBPS/content.opf")
            == "OEBPS/Café.xhtml")
        // A fragment is stripped before decoding, never decoded into the path.
        #expect(EPUBPackage.resolve("Chapter%201.xhtml#s%31", relativeTo: "OEBPS/nav.xhtml")
            == "OEBPS/Chapter 1.xhtml")
    }

    /// A bare `%` is not a legal escape; a sloppy producer that wrote one
    /// meant it literally, and decoding must not eat the whole href.
    @Test("an unencodable href is kept verbatim")
    func sloppyHrefSurvives() {
        #expect(EPUBPackage.resolve("100%.xhtml", relativeTo: "OEBPS/content.opf")
            == "OEBPS/100%.xhtml")
    }

    @Test("a book whose filenames need encoding opens end to end")
    func spacedFilenamesReadable() throws {
        let container = """
        <?xml version="1.0"?>
        <container version="1.0"><rootfiles>
        <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
        </rootfiles></container>
        """
        let opf = """
        <?xml version="1.0"?>
        <package version="3.0">
        <metadata><title>Spaced</title></metadata>
        <manifest>
        <item id="c1" href="Text/Chapter%201.xhtml" media-type="application/xhtml+xml"/>
        <item id="c2" href="Caf%C3%A9.xhtml" media-type="application/xhtml+xml"/>
        </manifest>
        <spine><itemref idref="c1"/><itemref idref="c2"/></spine>
        </package>
        """
        let chapter = "<html><body><p>Prose.</p></body></html>"
        let archive = try EPUBArchive(data: ZIPBytes.archive([
            .init(name: "mimetype", payload: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", payload: Data(container.utf8)),
            .init(name: "OEBPS/content.opf", payload: Data(opf.utf8)),
            .init(name: "OEBPS/Text/Chapter 1.xhtml", payload: Data(chapter.utf8)),
            .init(name: "OEBPS/Café.xhtml", payload: Data(chapter.utf8)),
        ]))
        let package = try EPUBPackage.open(archive: archive)

        #expect(package.spine.map(\.href) == ["OEBPS/Text/Chapter 1.xhtml", "OEBPS/Café.xhtml"])
        for item in package.spine {
            #expect(!(try package.archive.read(item.href).isEmpty), "unreadable spine item \(item.href)")
        }
        // The sizes must land too, or progress silently degrades to
        // index-weighting for exactly these books.
        #expect(package.spineWeights.allSatisfy { $0 > 0 })
    }
}

/// `EPUBArchive.init(data:)` is public and takes any `Data` — including a
/// slice, whose indices do not start at zero. The word helpers were rebased on
/// `startIndex`; the two `subdata(in:)` calls were not, so a slice read the
/// wrong bytes for every entry name and payload.
@Suite("Archives opened from a Data slice")
struct SlicedArchiveTests {
    @Test("a slice with a non-zero startIndex reads exactly like the whole")
    func sliceReadsLikeWhole() throws {
        let whole = ZIPBytes.archive([
            .init(name: "mimetype", payload: Data("application/epub+zip".utf8)),
            .init(name: "OEBPS/ch1.xhtml", payload: Data("<html><body>one</body></html>".utf8)),
        ])
        let padded = Data([0xDE, 0xAD, 0xBE, 0xEF]) + whole
        let slice = padded[4...]
        #expect(slice.startIndex == 4)

        let archive = try EPUBArchive(data: slice)
        #expect(archive.contains("OEBPS/ch1.xhtml"))
        #expect(String(decoding: try archive.read("mimetype"), as: UTF8.self) == "application/epub+zip")
        let fromWhole = try EPUBArchive(data: whole).read("OEBPS/ch1.xhtml")
        #expect(try archive.read("OEBPS/ch1.xhtml") == fromWhole)
    }
}

/// A Zip64 extra field shorter than the values it claims. The reads were
/// bounded by the file, not by the field, so the parser carried on into the
/// next central-directory record and adopted its bytes as this entry's offset.
@Suite("Short zip64 extra fields")
struct TruncatedZip64ExtraTests {
    /// The same shape as `zip64ExtraArchive`, but the 0x0001 field declares
    /// only `declared` bytes of payload while the archive keeps eight.
    static func archive(declaredFieldSize declared: UInt16) -> Data {
        var out = Data()
        let name = Data("a".utf8)
        out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
        out.append(ZIPBytes.le16(45))
        out.append(ZIPBytes.le16(45))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le32(0))
        out.append(ZIPBytes.le32(4))
        out.append(ZIPBytes.le32(4))
        out.append(ZIPBytes.le16(UInt16(name.count)))
        out.append(ZIPBytes.le16(12)) // extra length as stored
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le32(0))
        out.append(ZIPBytes.le32(0xFFFF_FFFF)) // local offset, saturated
        out.append(name)
        out.append(ZIPBytes.le16(0x0001))
        out.append(ZIPBytes.le16(declared))
        out.append(ZIPBytes.le64(0)) // the bytes that would be read past the field

        let directorySize = UInt32(out.count)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(0))
        out.append(ZIPBytes.le16(1))
        out.append(ZIPBytes.le16(1))
        out.append(ZIPBytes.le32(directorySize))
        out.append(ZIPBytes.le32(0))
        out.append(ZIPBytes.le16(0))
        return out
    }

    @Test("a field too short for the value it must hold is a thrown error")
    func shortFieldThrows() {
        #expect(throws: EPUBError.self) { try EPUBArchive(data: Self.archive(declaredFieldSize: 4)) }
    }

    @Test("a field of the right size still reads")
    func fullFieldReads() throws {
        let archive = try EPUBArchive(data: Self.archive(declaredFieldSize: 8))
        #expect(archive.contains("a"))
    }
}

/// An EPUB 3 navigation document that is present but unparseable must not
/// cost the book its table of contents when a good NCX sits beside it.
@Suite("Navigation fallback")
struct NavigationFallbackTests {
    @Test("a broken nav document falls back to the NCX")
    func brokenNavFallsBackToNCX() throws {
        let container = """
        <?xml version="1.0"?>
        <container version="1.0"><rootfiles>
        <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
        </rootfiles></container>
        """
        let opf = """
        <?xml version="1.0"?>
        <package version="3.0">
        <metadata><title>Fallback</title></metadata>
        <manifest>
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
        </manifest>
        <spine toc="ncx"><itemref idref="c1"/></spine>
        </package>
        """
        let ncx = """
        <?xml version="1.0"?>
        <ncx version="2005-1"><navMap>
        <navPoint id="n1"><navLabel><text>Down the Rabbit-Hole</text></navLabel><content src="c1.xhtml"/></navPoint>
        </navMap></ncx>
        """
        let archive = try EPUBArchive(data: ZIPBytes.archive([
            .init(name: "mimetype", payload: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", payload: Data(container.utf8)),
            .init(name: "OEBPS/content.opf", payload: Data(opf.utf8)),
            .init(name: "OEBPS/nav.xhtml", payload: Data("<html><body><nav epub:type=\"toc\"><ol><li>".utf8)),
            .init(name: "OEBPS/toc.ncx", payload: Data(ncx.utf8)),
            .init(name: "OEBPS/c1.xhtml", payload: Data("<html><body><p>Prose.</p></body></html>".utf8)),
        ]))
        let package = try EPUBPackage.open(archive: archive)
        #expect(package.navigation.map(\.title) == ["Down the Rabbit-Hole"])
        #expect(package.navigation.first?.href == "OEBPS/c1.xhtml")
    }
}

/// The documents a book names as apparatus rather than story.
///
/// Built from bytes because neither shipped fixture has a landmarks nav at all
/// — Gutenberg writes an NCX and prints its contents inside the header page —
/// so the rule cannot be driven by a real book without adding a third one to
/// the repo. `publishedLandmarks` is written here instead, in the shape a
/// commercially produced EPUB uses.
@Suite("Front matter the book names itself")
struct FrontMatterTests {
    /// A whole small EPUB whose landmarks, guide and spine are what a test says.
    ///
    /// The paths mirror a published novel's — the package document one
    /// directory down, its content one directory below that — so every href has
    /// to be resolved against the document it appears in rather than compared.
    /// A `toc` nav sits in front of the landmarks in the same file on purpose:
    /// that is the arrangement every real book uses, and it is what makes the
    /// contents loop return before it ever reaches the landmarks.
    ///
    /// **The navigation document sits beside the content, not beside the OPF.**
    /// While the two shared a directory the landmark hrefs and the guide's were
    /// spelled identically, so resolving a landmark against the package document
    /// produced exactly the right answer and every assertion in here passed
    /// against a base that is wrong on a real book. Nested, the two bases differ:
    /// landmark hrefs are written relative to `OEBPS/xhtml/nav.xhtml` and the
    /// guide's relative to `OEBPS/content.opf`, and only reading each against the
    /// document it appears in lands both on `OEBPS/xhtml/…`.
    static func package(
        landmarks: String = "", guide: String = "", spine: [String],
        sizes: [String: Int] = [:],
    ) throws -> EPUBPackage {
        let container = """
        <?xml version="1.0"?>
        <container version="1.0"><rootfiles>
        <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
        </rootfiles></container>
        """
        let opf = """
        <?xml version="1.0"?>
        <package version="3.0">
        <metadata><title>A Novel</title></metadata>
        <manifest>
        <item id="nav" href="xhtml/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        \(spine.map {
            "<item id=\"\($0)\" href=\"xhtml/\($0).xhtml\" media-type=\"application/xhtml+xml\"/>"
        }.joined(separator: "\n"))
        </manifest>
        <spine>\(spine.map { "<itemref idref=\"\($0)\"/>" }.joined())</spine>
        \(guide)
        </package>
        """
        let nav = """
        <?xml version="1.0"?>
        <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><ol>
        <li><a href="\(spine[0]).xhtml">Beginning</a></li>
        </ol></nav>
        \(landmarks)
        </body></html>
        """
        let entries: [ZIPBytes.Entry] = [
            .init(name: "mimetype", payload: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", payload: Data(container.utf8)),
            .init(name: "OEBPS/content.opf", payload: Data(opf.utf8)),
            .init(name: "OEBPS/xhtml/nav.xhtml", payload: Data(nav.utf8)),
        ] + spine.map { name in
            .init(
                name: "OEBPS/xhtml/\(name).xhtml",
                payload: Data(Self.document(paddedTo: sizes[name]).utf8),
            )
        }
        return try EPUBPackage.open(archive: EPUBArchive(data: ZIPBytes.archive(entries)))
    }

    static func path(_ name: String) -> String { "OEBPS/xhtml/\(name).xhtml" }

    /// A chapter document, padded to a size the test chose.
    ///
    /// Padded with a comment rather than with prose, because the rule being
    /// tested reads the *uncompressed entry size* off the central directory —
    /// a byte count that knows nothing about words — and a comment says so at
    /// a glance. Entries are stored rather than deflated, so the payload's
    /// length is the size the rule sees.
    static func document(paddedTo size: Int?) -> String {
        let body = "<html><body><p>Prose.</p></body></html>"
        let comment = "<!--" + "-->"
        guard let size, size > body.utf8.count + comment.utf8.count else { return body }
        let filler = String(repeating: "x", count: size - body.utf8.count - comment.utf8.count)
        return "<!--" + filler + "-->" + body
    }

    /// A landmarks nav in the shape commercial EPUBs actually ship — fragments,
    /// ordering, `bodymatter` and all.
    ///
    /// Untidied on purpose, because the two entries that look like noise are the
    /// ones the whole design rests on. `bodymatter` points at
    /// `title.xhtml#tit` — the *title page* — so a rule that treats it as where
    /// the story starts excludes the cover and nothing else. And the entry
    /// labelled Prologue points at `fm10.xhtml`, a document whose `<body>`
    /// declares `epub:type="frontmatter"`, so a rule that reads body-level types
    /// deletes the prologue. Publishers use the broad structural tokens
    /// positionally; only the ones naming a kind of content say anything.
    static let publishedLandmarks = """
    <nav epub:type="landmarks" aria-labelledby="guide">
    <h1 id="guide">Guide</h1>
    <ol epub:type="list">
    <li><a epub:type="cover" href="cover.xhtml">Cover</a></li>
    <li><a epub:type="titlepage" href="title.xhtml">Title Page</a></li>
    <li><a epub:type="dedication" href="dedication.xhtml">Dedication</a></li>
    <li><a epub:type="acknowledgments" href="acknowledgments.xhtml">Acknowledgments</a></li>
    <li><a epub:type="prologue" href="fm10.xhtml">Prologue</a></li>
    <li><a epub:type="part" href="part1.xhtml#pt1">PART ONE: <i>The Long Road</i></a></li>
    <li><a epub:type="chapter" href="chapter1.xhtml#ch1">Chapter 1</a></li>
    <li><a epub:type="epilogue" href="epilogue.xhtml">Epilogue</a></li>
    <li><a epub:type="toc" href="contents.xhtml">Contents</a></li>
    <li><a epub:type="copyright-page" href="copyright.xhtml">Copyright</a></li>
    <li><a epub:type="bodymatter" href="title.xhtml#tit">Start of Content</a></li>
    </ol>
    </nav>
    """

    @Test("a novel's own landmarks name its apparatus and none of its story")
    func namesTheFrontMatter() throws {
        let package = try Self.package(
            landmarks: Self.publishedLandmarks,
            spine: [
                "cover", "title", "dedication", "acknowledgments", "fm10",
                "part1", "chapter1", "epilogue", "contents", "copyright",
            ],
        )
        #expect(package.frontMatter == Set([
            "cover", "title", "dedication", "acknowledgments", "contents", "copyright",
        ].map(Self.path)))
        // The four the book was measured losing: sixteen front-matter passages
        // reached the model as story, and the fix must not take the prologue
        // with them on the way out.
        for story in ["fm10", "part1", "chapter1", "epilogue"] {
            #expect(!package.frontMatter.contains(Self.path(story)), "\(story) is the book")
        }
        // `bodymatter` points here, and protected nothing: the title page is
        // still apparatus, because `titlepage` says what it holds and
        // `bodymatter` only says where to open.
        #expect(package.frontMatter.contains(Self.path("title")))
    }

    @Test("a story tag vetoes an exclusion of the same document")
    func aStoryTagVetoesAnExclusion() throws {
        // One document reached by two entries is ordinary: a combined
        // front-matter file is both the title page and the author's preface,
        // and the entry naming a kind of story is the one that wins. Deleting
        // real prose is far worse than leaving apparatus in the index.
        let landmarks = """
        <nav epub:type="landmarks"><ol>
        <li><a epub:type="titlepage" href="one.xhtml">Title Page</a></li>
        <li><a epub:type="preface" href="one.xhtml">Preface</a></li>
        <li><a epub:type="dedication" href="two.xhtml">Dedication</a></li>
        </ol></nav>
        """
        let package = try Self.package(landmarks: landmarks, spine: ["one", "two", "three"])
        #expect(package.frontMatter == [Self.path("two")])
    }

    @Test("the type may be on the list item instead of the anchor")
    func theTypeMayBeOnTheListItem() throws {
        // A common real-world variant, and reading only the anchor loses every
        // book that writes it this way.
        let landmarks = """
        <nav epub:type="landmarks"><ol>
        <li epub:type="dedication"><a href="two.xhtml">Dedication</a></li>
        <li epub:type="chapter"><a epub:type="copyright-page" href="one.xhtml">One</a></li>
        </ol></nav>
        """
        let package = try Self.package(landmarks: landmarks, spine: ["one", "two", "three"])
        // The dedication came off the `<li>`, and the `<li>`'s story tag vetoed
        // the anchor's exclusion of the other document.
        #expect(package.frontMatter == [Self.path("two")])
    }

    @Test("only a fragmentless href may exclude a document")
    func onlyAFragmentlessHrefExcludes() throws {
        // The guard the shipped Franklin fixture needs: its guide points `toc`
        // at a fragment inside the document that also holds the editor's
        // introduction and the first chapter, and `resolve` strips fragments.
        let landmarks = """
        <nav epub:type="landmarks"><ol>
        <li><a epub:type="toc" href="one.xhtml#contents">Contents</a></li>
        <li><a epub:type="cover" href="two.xhtml">Cover</a></li>
        </ol></nav>
        """
        let package = try Self.package(landmarks: landmarks, spine: ["one", "two", "three"])
        #expect(package.frontMatter == [Self.path("two")])
    }

    @Test("bodymatter and frontmatter decide nothing in either direction")
    func theBroadTokensDecideNothing() throws {
        let landmarks = """
        <nav epub:type="landmarks"><ol>
        <li><a epub:type="frontmatter" href="one.xhtml">Prologue</a></li>
        <li><a epub:type="bodymatter" href="two.xhtml">Start of Content</a></li>
        <li><a epub:type="cover" href="two.xhtml">Cover</a></li>
        </ol></nav>
        """
        let package = try Self.package(landmarks: landmarks, spine: ["one", "two", "three"])
        // `frontmatter` excluded nothing, and `bodymatter` vetoed nothing.
        #expect(package.frontMatter == [Self.path("two")])
    }

    @Test("front matter covering the whole spine is dropped")
    func coveringTheWholeSpineDropsIt() throws {
        // A mis-tagged book has to leave the bug in place rather than become
        // unanswerable: an index with no passages at all answers every question
        // with "the story hasn't reached that yet".
        let landmarks = """
        <nav epub:type="landmarks"><ol>
        <li><a epub:type="cover" href="one.xhtml">Cover</a></li>
        <li><a epub:type="titlepage" href="two.xhtml">Title Page</a></li>
        </ol></nav>
        """
        let package = try Self.package(landmarks: landmarks, spine: ["one", "two"])
        #expect(package.frontMatter.isEmpty)
    }

    @Test("the guide is consulted only when the landmarks name nothing")
    func theGuideIsOnlyTheFallback() throws {
        let guide = """
        <guide><reference type="cover" title="Cover" href="xhtml/two.xhtml"/></guide>
        """
        let landmarks = """
        <nav epub:type="landmarks"><ol>
        <li><a epub:type="dedication" href="one.xhtml">Dedication</a></li>
        </ol></nav>
        """
        let spine = ["one", "two", "three"]
        // EPUB 2's vocabulary is coarser and its `cover` reference is often the
        // whole wrapper page, so a book that says both is believed on the newer.
        let modern = try Self.package(landmarks: landmarks, guide: guide, spine: spine)
        #expect(modern.frontMatter == [Self.path("one")])
        // For a book with no landmarks the guide is the only thing there is,
        // and its hrefs resolve against the package document, not the nav.
        let older = try Self.package(guide: guide, spine: spine)
        #expect(older.frontMatter == [Self.path("two")])
    }

    // MARK: - A page list wearing the landmarks name

    /// One anchor per printed page, in the shape a real page list has: every
    /// href fragmented, because a page is a place inside a document rather than
    /// a document. The one fragmentless entry is what makes the nav dangerous —
    /// it is the only anchor in it the front-matter rule can act on, and it
    /// deletes a chapter.
    static func pageAnchors(_ count: Int) -> String {
        (1 ... count).map {
            "<li><a href=\"three.xhtml#page-\($0)\">\($0)</a></li>"
        }.joined(separator: "\n")
            + "\n<li><a epub:type=\"cover\" href=\"one.xhtml\">Cover</a></li>"
    }

    /// The guide such a book still has, naming a different document — so the
    /// assertion tells "the page list was ignored" apart from "nothing was
    /// found", which an empty result cannot.
    static let coverGuide = """
    <guide><reference type="cover" title="Cover" href="xhtml/two.xhtml"/></guide>
    """

    @Test("a page list calling itself landmarks is not read as landmarks")
    func aPageListMasqueradingAsLandmarksIsIgnored() throws {
        // The exact shape of the Gutenberg conversion: the landmarks
        // declaration, the label a reading system announces, and the class the
        // list itself carries.
        let landmarks = """
        <nav epub:type="landmarks" aria-label="Page List">
        <ol id="pages" class="pagelist">
        \(Self.pageAnchors(5))
        </ol></nav>
        """
        let package = try Self.package(
            landmarks: landmarks, guide: Self.coverGuide, spine: ["one", "two", "three"],
        )
        // Not `one`: that is the page list's single fragmentless anchor, and
        // believing it deletes a chapter. And the guide is consulted again,
        // which a page list used to short-circuit by leaving a non-empty result.
        #expect(package.frontMatter == [Self.path("two")])
    }

    @Test("a nav too long to be a landmarks list is not read as one")
    func aNavTooLongToBeLandmarksIsIgnored() throws {
        // Nothing but its length gives this one away — no label, no class, and
        // the same `landmarks` declaration. 453 is the count in the *Pride and
        // Prejudice* fixture; the vocabulary it claims to be drawn from has
        // about thirty tokens.
        let landmarks = """
        <nav epub:type="landmarks"><ol>
        \(Self.pageAnchors(453))
        </ol></nav>
        """
        let package = try Self.package(
            landmarks: landmarks, guide: Self.coverGuide, spine: ["one", "two", "three"],
        )
        #expect(package.frontMatter == [Self.path("two")])
    }

    /// The book the rule was written against, read whole.
    ///
    /// `Tools/docker/data` is git-ignored — the local test stack's library —
    /// so this file is present in a working checkout and absent from a fresh
    /// clone, and the test is gated on it rather than bundled as a resource
    /// (24 MB of readaloud EPUB). The path is built from `#filePath` the way
    /// `CustomFontsTests` builds its font directory.
    static let prideAndPrejudice = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // IssaEPUB/
        .deletingLastPathComponent()  // Packages/
        .deletingLastPathComponent()  // the repository root
        .appendingPathComponent("Tools/docker/data/storyteller/library/pride-and-prejudice.epub")

    @Test(
        "the page list that prompted the rule names no front matter at all",
        .enabled(if: FileManager.default.fileExists(
            atPath: FrontMatterTests.prideAndPrejudice.path,
        )),
    )
    func aRealPageListParsesToNothing() throws {
        let package = try EPUBPackage.open(url: Self.prideAndPrejudice)
        #expect(package.frontMatter.isEmpty)
        // And the contents nav — the other `<nav>` in the same document, and
        // the one that must still be read — is untouched by the guard.
        #expect(package.navigation.count == 63)
    }

    // MARK: - A document too long to be apparatus

    @Test("a document as long as a chapter is not apparatus, whatever it is tagged")
    func aDocumentAsLongAsAChapterIsNotApparatus() throws {
        // The shape Gutenberg's *Pride and Prejudice* has: its first document
        // is declared front matter and holds the opening chapters, 156 KB
        // against a 105 KB mean. The whole-spine guard cannot see it — it fires
        // only at 100 % of the spine — so the book loses real prose in silence.
        let landmarks = """
        <nav epub:type="landmarks"><ol>
        <li><a epub:type="dedication" href="one.xhtml">Dedication</a></li>
        <li><a epub:type="cover" href="two.xhtml">Cover</a></li>
        </ol></nav>
        """
        let spine = ["one", "two", "three"]
        let padded = try Self.package(
            landmarks: landmarks, spine: spine, sizes: ["one": 20_000],
        )
        // `one` is 20 KB against a mean of about 6.7 KB, so the dedication tag
        // loses to the byte count; `two` is the size of the rest and stays out.
        #expect(padded.frontMatter == [Self.path("two")])

        // With every document the same size the rule is strictly-greater and
        // fires on nothing, so both exclusions stand — which is also what keeps
        // every other fixture in this suite green.
        let even = try Self.package(landmarks: landmarks, spine: spine)
        #expect(even.frontMatter == Set(["one", "two"].map(Self.path)))
    }
}

@Suite("Inflate answers honestly about what it decoded")
struct InflateHonestyTests {
    /// The canonical empty DEFLATE stream, which Python's zipfile writes for
    /// any zero-byte member. `compression_decode_buffer` returns 0 for it —
    /// indistinguishable from failure to the old loop, which retried four times
    /// and then threw, so a book with an empty stylesheet had that entry
    /// permanently unreadable.
    @Test("a valid empty entry decodes to nothing, not to an error")
    func emptyEntryIsNotAFailure() throws {
        let empty = try Inflate.raw(Data([0x03, 0x00]), expectedSize: 0)
        #expect(empty.isEmpty)
    }

    /// An entry whose declared size understates the truth used to come back
    /// silently truncated: the codec returns `dst_size` both when it filled the
    /// buffer exactly and when it had more to write, and the old code read the
    /// first as success. A chapter came back as a fragment.
    @Test("an entry that inflates past its declared size is refused, not truncated")
    func understatedSizeIsRefused() throws {
        let payload = String(repeating: "the quick brown fox ", count: 400)
        let compressed = try #require(Self.deflate(Data(payload.utf8)))
        #expect(throws: EPUBError.self) {
            try Inflate.raw(compressed, expectedSize: 16)
        }
        // …and the honest size still round-trips.
        let round = try Inflate.raw(compressed, expectedSize: payload.utf8.count)
        #expect(String(decoding: round, as: UTF8.self) == payload)
    }

    /// The other direction. The stored-entry paths refuse a payload of any
    /// length but the declared one; a deflate stream that ended short of it
    /// came back as a success, a truncated chapter or narration chunk passed
    /// off as whole.
    @Test("an entry that inflates short of its declared size is refused too")
    func overstatedSizeIsRefused() throws {
        let payload = String(repeating: "the quick brown fox ", count: 400)
        let compressed = try #require(Self.deflate(Data(payload.utf8)))
        #expect(throws: EPUBError.self) {
            try Inflate.raw(compressed, expectedSize: payload.utf8.count + 100)
        }
        // An undeclared size is not a claim, and still decodes.
        let round = try Inflate.raw(compressed, expectedSize: 0)
        #expect(String(decoding: round, as: UTF8.self) == payload)
    }

    /// The ratio ceiling bounds compression ratio, not memory. A 4 MB entry
    /// declaring 4 GB passed it and the next line asked for a 4 GB allocation.
    @Test("a declared size beyond the absolute cap is refused whatever the ratio")
    func absoluteCapIsEnforced() {
        let fourMegabytes = Data(repeating: 0x41, count: 4 * 1024 * 1024)
        #expect(throws: EPUBError.self) {
            try Inflate.raw(fourMegabytes, expectedSize: 4_000_000_000)
        }
        #expect(Inflate.maximumEntrySize < 4_000_000_000)
    }

    static func deflate(_ data: Data) -> Data? {
        let room = data.count + 1024
        var out = Data(count: room)
        let written: Int = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(
                    d, room, s, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        out.removeSubrange(written ..< out.count)
        return out
    }
}

/// Two central-directory records for one normalised name.
///
/// `normalize` folds `./META-INF/container.xml` and `META-INF/container.xml`
/// into one key, and the first record has to win — `unzip`, epubcheck and every
/// server-side scanner take the first, so an archive whose trailing duplicate
/// points at a different OPF looked clean to all of them and loaded the second
/// here. That guard shipped as a bare `continue` above the loop's cursor
/// advance, so the one archive it existed for stalled the cursor on the
/// duplicate and lost every entry after it, throwing nothing. A book that opens
/// everywhere else became permanently unopenable, and the download is cached.
@Suite("A duplicate directory record")
struct DuplicateRecordTests {
    static let benign = "<container>benign</container>"
    static let hostile = "<container>hostile</container>"
    static let chapter = "<html>chapter one</html>"

    static func archive() -> Data {
        ZIPBytes.archive([
            .init(name: "META-INF/container.xml", payload: Data(benign.utf8)),
            .init(name: "./META-INF/container.xml", payload: Data(hostile.utf8)),
            .init(name: "OEBPS/ch1.xhtml", payload: Data(chapter.utf8)),
        ])
    }

    @Test("the first record wins")
    func firstRecordWins() throws {
        let archive = try EPUBArchive(data: Self.archive())
        let container = try archive.read("META-INF/container.xml")
        #expect(String(decoding: container, as: UTF8.self) == Self.benign,
                "the trailing duplicate shadowed the first record")
    }

    /// The regression the guard introduced: everything after the duplicate
    /// vanished. `ch1.xhtml` is the third record, behind the duplicate, and it
    /// has to still be there.
    @Test("the entries after the duplicate are still read")
    func laterEntriesSurvive() throws {
        let archive = try EPUBArchive(data: Self.archive())
        #expect(archive.contains("OEBPS/ch1.xhtml"),
                "the directory scan stalled on the duplicate and dropped what followed")
        let chapter = try archive.read("OEBPS/ch1.xhtml")
        #expect(String(decoding: chapter, as: UTF8.self) == Self.chapter)
        #expect(archive.paths.count == 2, "one key for the duplicate pair, plus the chapter")
    }
}

/// A small EPUB built from bytes, for the suites below that need a whole
/// package rather than one entry.
private enum TinyBook {
    static let container = """
    <?xml version="1.0"?>
    <container version="1.0"><rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
    </rootfiles></container>
    """

    /// `nav` and `ncx` are added to the manifest only when given.
    static func archive(
        chapters: [ZIPBytes.Entry], nav: String? = nil, ncx: String? = nil,
    ) throws -> EPUBArchive {
        let ids = chapters.indices.map { "c\($0)" }
        let items = zip(ids, chapters).map { id, chapter in
            "<item id=\"\(id)\" href=\"\(chapter.name.dropFirst("OEBPS/".count))\" "
                + "media-type=\"application/xhtml+xml\"/>"
        }
        let navItem = nav == nil ? "" :
            "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>"
        let ncxItem = ncx == nil ? "" :
            "<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>"
        let opf = """
        <?xml version="1.0"?>
        <package version="3.0">
        <metadata><title>Tiny</title></metadata>
        <manifest>
        \(navItem)
        \(ncxItem)
        \(items.joined(separator: "\n"))
        </manifest>
        <spine>\(ids.map { "<itemref idref=\"\($0)\"/>" }.joined())</spine>
        </package>
        """
        var entries: [ZIPBytes.Entry] = [
            .init(name: "mimetype", payload: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", payload: Data(container.utf8)),
            .init(name: "OEBPS/content.opf", payload: Data(opf.utf8)),
        ]
        if let nav { entries.append(.init(name: "OEBPS/nav.xhtml", payload: Data(nav.utf8))) }
        if let ncx { entries.append(.init(name: "OEBPS/toc.ncx", payload: Data(ncx.utf8))) }
        return try EPUBArchive(data: ZIPBytes.archive(entries + chapters))
    }

    /// A stored chapter of exactly `size` bytes.
    static func chapter(_ name: String, size: Int = 400) -> ZIPBytes.Entry {
        let body = "<html><body><p>Prose.</p></body></html>"
        let padding = String(repeating: " ", count: max(0, size - body.utf8.count))
        return .init(name: "OEBPS/\(name).xhtml", payload: Data((body + padding).utf8))
    }
}

/// A central directory that lies about an entry's size.
///
/// The guard against the lie ran only when the entry was *read*, but
/// `size(of:)` handed the raw claim to `spineWeights` the moment the package
/// opened — so one ten-byte member declaring four gigabytes made every real
/// chapter's share of the book round to nothing, and the reader sat at 0%
/// from the first page to the last.
@Suite("A declared size the entry cannot have")
struct DeclaredSizeTests {
    @Test("a stored entry's size is its own, never the directory's claim")
    func storedLieIsUnknown() throws {
        let archive = try EPUBArchive(data: ZIPBytes.archive([
            .init(name: "liar.xhtml", payload: Data("ten bytes!".utf8), declaredUncompressedSize: 0xFFFF_FFFE),
            .init(name: "honest.xhtml", payload: Data("ten bytes!".utf8)),
        ]))
        #expect(archive.size(of: "liar.xhtml") == nil)
        #expect(archive.size(of: "honest.xhtml") == 10)
        #expect(throws: EPUBError.self) { try archive.read("liar.xhtml") }
    }

    @Test("a deflated entry's claim beyond what deflate can reach is unknown")
    func deflatedLieIsUnknown() throws {
        let archive = try EPUBArchive(data: ZIPBytes.archive([
            .init(name: "bomb.xhtml", payload: InflateBoundsTests.helloDeflated,
                  method: 8, declaredUncompressedSize: 0xFFFF_FFFE),
            .init(name: "hello.xhtml", payload: InflateBoundsTests.helloDeflated,
                  method: 8, declaredUncompressedSize: 5),
        ]))
        #expect(archive.size(of: "bomb.xhtml") == nil)
        #expect(archive.size(of: "hello.xhtml") == 5)
    }

    @Test("one lying chapter cannot pin the book's progress at zero")
    func spineWeightsSurviveALie() throws {
        var liar = TinyBook.chapter("c1")
        liar.declaredUncompressedSize = 0xFFFF_FFFE
        let package = try EPUBPackage.open(archive: TinyBook.archive(chapters: [
            TinyBook.chapter("c0"), liar, TinyBook.chapter("c2"),
        ]))
        #expect(package.spineWeights == [400, 0, 400])
        // The third chapter starts halfway through the book's real text.
        #expect(abs(package.bookProgress(spineIndex: 2, within: 0) - 0.5) < 0.001)
    }
}

/// A contents list is XHTML too, and it carries `&nbsp;` as often as a
/// chapter does. The navigation document and the NCX were parsed with no
/// entity substitution at all, so one `&nbsp;` in a title failed the parse and
/// the book opened with no contents.
@Suite("Named entities in the contents")
struct NavigationEntityTests {
    @Test("a nav document with HTML entities still yields its contents")
    func navWithEntities() throws {
        let nav = """
        <?xml version="1.0"?>
        <!DOCTYPE html>
        <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><ol>
        <li><a href="c0.xhtml">Chapter&nbsp;One</a></li>
        <li><a href="c1.xhtml">&there4; &mdash; Two</a></li>
        </ol></nav>
        </body></html>
        """
        let package = try EPUBPackage.open(archive: TinyBook.archive(
            chapters: [TinyBook.chapter("c0"), TinyBook.chapter("c1")], nav: nav))
        #expect(package.navigation.map(\.title) == ["Chapter\u{00A0}One", "\u{2234} \u{2014} Two"])
    }

    @Test("an NCX with HTML entities still yields its contents")
    func ncxWithEntities() throws {
        let ncx = """
        <?xml version="1.0"?>
        <ncx version="2005-1"><navMap>
        <navPoint id="n1"><navLabel><text>Down&nbsp;the Rabbit&#8209;Hole</text></navLabel>\
        <content src="c0.xhtml"/></navPoint>
        </navMap></ncx>
        """
        let package = try EPUBPackage.open(archive: TinyBook.archive(
            chapters: [TinyBook.chapter("c0")], ncx: ncx))
        #expect(package.navigation.map(\.title) == ["Down\u{00A0}the Rabbit\u{2011}Hole"])
    }

    /// The renderer's table stopped at two hundred names; these are the
    /// forty-eight it lacked, every one of which failed a chapter's parse.
    static let missingFromTheRenderer = """
    alefsym and ang asymp circ cong crarr dArr empty exist forall hArr image isin lArr lang lceil \
    lfloor nabla ni notin nsub oplus or otimes part perp piv prod prop rArr rang rceil real rfloor \
    sdot sim sub sube sum sup supe there4 thetasym tilde uArr upsih weierp
    """.split(separator: " ").map(String.init)

    @Test("the table is the whole of HTML 4.01 less what XML predefines")
    func tableIsComplete() {
        let table = EPUBXML.htmlNamedEntities
        #expect(table.count == 252 - 4)
        for name in ["amp", "lt", "gt", "quot"] { #expect(table[name] == nil) }
        #expect(Self.missingFromTheRenderer.count == 48)
        for name in Self.missingFromTheRenderer { #expect(table[name] != nil, "&\(name); is missing") }
        #expect(table["nbsp"] == 0xA0)
        #expect(table["asymp"] == 0x2248)
        #expect(table["thetasym"] == 977)
        #expect(table["lang"] == 9001)
    }

    @Test("every name in the table parses, and only with substitution")
    func everyNameParses() throws {
        for (name, code) in EPUBXML.htmlNamedEntities {
            let data = Data("<p>a &\(name); b</p>".utf8)
            #expect(throws: EPUBError.self, "&\(name); parsed with no substitution") {
                try EPUBXML.parse(data, substitutingHTMLEntities: false)
            }
            let root = try EPUBXML.parse(data, substitutingHTMLEntities: true)
            let scalar = try #require(Unicode.Scalar(code))
            #expect(root.text == "a \(Character(scalar)) b", "&\(name);")
        }
    }

    @Test("what is not a named entity is left for the parser")
    func leavesTheRestAlone() {
        let text = "Tom &amp; Jerry &#8212; &#x2026; &lt;b&gt; &apos; &bogus; & &nbsp"
        let substituted = EPUBXML.substitutingHTMLEntities(in: Data(text.utf8))
        #expect(String(decoding: substituted, as: UTF8.self) == text)
    }
}

/// Members too big to hold in memory.
///
/// `read` inflates an entry whole and so caps it at `Inflate.maximumEntrySize`;
/// narration audio past that cap cost a book its narration outright.
/// `extract(_:to:)` streams to disk instead, under the same honesty checks.
@Suite("Streaming an entry to disk")
struct StreamingExtractTests {
    static let text = String(repeating: "Alice was beginning to get very tired of sitting by her sister. ", count: 5000)

    func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("StreamingExtractTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func archive() throws -> EPUBArchive {
        try EPUBArchive(data: Self.bytes())
    }

    /// The archive as bytes, so `ArchiveBackingTests` can put the same one on
    /// disk and read it a range at a time.
    static func bytes() throws -> Data {
        let original = Data(Self.text.utf8)
        let deflated = try #require(InflateHonestyTests.deflate(original))
        return ZIPBytes.archive([
            .init(name: "OEBPS/Audio/track.mp3", payload: deflated, method: 8,
                  declaredUncompressedSize: UInt32(original.count)),
            .init(name: "OEBPS/Audio/stored.mp3", payload: original),
            .init(name: "unknown.bin", payload: deflated, method: 8, declaredUncompressedSize: 0),
            .init(name: "understated.bin", payload: deflated, method: 8, declaredUncompressedSize: 16),
            .init(name: "overstated.bin", payload: deflated, method: 8,
                  declaredUncompressedSize: UInt32(original.count) + 100),
            .init(name: "bomb.bin", payload: InflateBoundsTests.helloDeflated, method: 8,
                  declaredUncompressedSize: 0xFFFF_FFFE),
            .init(name: "empty.css", payload: Data([0x03, 0x00]), method: 8, declaredUncompressedSize: 0),
            .init(name: "liar.bin", payload: Data("ten bytes!".utf8), declaredUncompressedSize: 11),
        ])
    }

    /// The point of it: past the in-memory cap, `read` refuses and `extract`
    /// still delivers every byte.
    @Test("a member past read's cap is refused by read and written whole by extract")
    func pastTheCap() throws {
        let archive = try archive()
        let original = Data(Self.text.utf8)
        let cap = 64 * 1024
        #expect(original.count > cap)
        #expect(throws: EPUBError.self) { try archive.read("OEBPS/Audio/track.mp3", maximumSize: cap) }

        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("track.mp3")
        // A slice far smaller than the entry, so the loop really loops.
        try archive.extract("OEBPS/Audio/track.mp3", to: destination, ceiling: .max, sliceSize: 4096)
        #expect(try Data(contentsOf: destination) == original)
        // And the public entry point agrees.
        try archive.extract("OEBPS/Audio/track.mp3", to: destination)
        #expect(try Data(contentsOf: destination) == original)
        #expect(!FileManager.default.fileExists(atPath: destination.path + ".partial"))
    }

    @Test("a stored member is copied out in slices")
    func storedInSlices() throws {
        let archive = try archive()
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("stored.mp3")
        try archive.extract("OEBPS/Audio/stored.mp3", to: destination, ceiling: .max, sliceSize: 1000)
        #expect(try Data(contentsOf: destination) == Data(Self.text.utf8))
    }

    @Test("an undeclared size still streams, and an empty member is an empty file")
    func unknownAndEmpty() throws {
        let archive = try archive()
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let unknown = folder.appendingPathComponent("unknown.bin")
        try archive.extract("unknown.bin", to: unknown, ceiling: .max, sliceSize: 4096)
        #expect(try Data(contentsOf: unknown) == Data(Self.text.utf8))
        let empty = folder.appendingPathComponent("empty.css")
        try archive.extract("empty.css", to: empty)
        #expect(try Data(contentsOf: empty).isEmpty)
    }

    /// Every refusal leaves nothing behind: not the destination, and not the
    /// half-written `.partial` a caller might later mistake for it.
    @Test("a lying entry is refused and leaves no file", arguments: [
        "understated.bin", "overstated.bin", "bomb.bin", "liar.bin",
    ])
    func refusals(_ name: String) throws {
        let archive = try archive()
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent(name)
        #expect(throws: EPUBError.self) {
            try archive.extract(name, to: destination, ceiling: .max, sliceSize: 4096)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(!FileManager.default.fileExists(atPath: destination.path + ".partial"))
    }

    @Test("the ceiling is enforced on a size the stream did not declare")
    func ceilingWithoutADeclaredSize() throws {
        let archive = try archive()
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("unknown.bin")
        #expect(throws: EPUBError.self) {
            try archive.extract("unknown.bin", to: destination, ceiling: 100_000, sliceSize: 4096)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path + ".partial"))
    }

    @Test("a failed extraction does not destroy the file already there")
    func failureKeepsThePrevious() throws {
        let archive = try archive()
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("track.mp3")
        try Data("previous".utf8).write(to: destination)
        #expect(throws: EPUBError.self) { try archive.extract("bomb.bin", to: destination) }
        #expect(try Data(contentsOf: destination) == Data("previous".utf8))
        // A successful one replaces it.
        try archive.extract("OEBPS/Audio/track.mp3", to: destination)
        #expect(try Data(contentsOf: destination) == Data(Self.text.utf8))
    }

    @Test("an entry that is not there is a missing resource")
    func missing() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: EPUBError.missingResource("nope.mp3")) {
            try archive().extract("nope.mp3", to: folder.appendingPathComponent("nope.mp3"))
        }
    }
}
