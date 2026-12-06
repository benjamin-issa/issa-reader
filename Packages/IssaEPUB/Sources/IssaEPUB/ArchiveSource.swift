import Foundation
import Synchronization

/// An archive's bytes, wherever they are: in memory (a mapped file, or `Data`
/// the caller already held), or on disk behind a file handle.
///
/// `EPUBArchive` asks its questions through this, so the one parser reads
/// both. Offsets are from the start of the archive, and every caller has
/// bounded its range by `count` before asking.
enum ArchiveSource: Sendable {
    case memory(Data)
    case file(PositionedFile)

    /// The archive's length.
    var count: Int {
        switch self {
        case let .memory(data): data.count
        case let .file(file): file.count
        }
    }

    /// The bytes in `range`: a slice of the memory, not a copy of it, or one
    /// read of that many bytes.
    ///
    /// Rebased on `startIndex`, as `u16`/`u32`/`u64` are: `EPUBArchive.init(data:)`
    /// is public, so the data may itself be a slice.
    func bytes(_ range: Range<Int>) throws -> Data {
        switch self {
        case let .memory(data):
            data[data.startIndex + range.lowerBound ..< data.startIndex + range.upperBound]
        case let .file(file):
            try file.bytes(range)
        }
    }

    /// The bytes in `range` as `Data` of its own, indexed from zero, that
    /// does not keep a mapping alive.
    func copy(_ range: Range<Int>) throws -> Data {
        switch self {
        case .memory: try Data(bytes(range))
        // What a read returns is already that.
        case let .file(file): try file.bytes(range)
        }
    }

    /// A deflated payload, to be inflated in memory under `cap`.
    ///
    /// From memory it is a slice and costs nothing, so nothing is asked of
    /// its length here; `Inflate.raw` bounds what it may decode to. Read off
    /// the disk it is held whole, so one longer than the cap on what it
    /// could decode to is refused before it is read: a member like that is
    /// padding or a lie, and the Watch is the device with no memory to spend
    /// finding out which.
    func compressed(_ range: Range<Int>, cap: Int) throws -> Data {
        switch self {
        case .memory:
            return try bytes(range)
        case let .file(file):
            guard range.count <= cap else {
                throw EPUBError.malformedArchive("entry of \(range.count) compressed bytes is past read's cap")
            }
            return try file.bytes(range)
        }
    }

    func u16(_ offset: Int) throws -> UInt16 {
        switch self {
        case let .memory(data): data.u16(offset)
        case let .file(file): try file.field(at: offset, length: 2)?.u16(0) ?? 0
        }
    }

    func u32(_ offset: Int) throws -> UInt32 {
        switch self {
        case let .memory(data): data.u32(offset)
        case let .file(file): try file.field(at: offset, length: 4)?.u32(0) ?? 0
        }
    }

    func u64(_ offset: Int) throws -> UInt64 {
        switch self {
        case let .memory(data): data.u64(offset)
        case let .file(file): try file.field(at: offset, length: 8)?.u64(0) ?? 0
        }
    }
}

/// A file read a range at a time, by offset, with nothing mapped.
///
/// `pread` rather than seek-then-read: an archive is a value that several
/// tasks may read at once, and a file handle's own position is one variable
/// between them. The handle is here to own the descriptor and close it.
final class PositionedFile: Sendable {
    /// The file's length when it was opened.
    let count: Int
    private let handle: FileHandle

    /// The last small read, kept: the central directory is walked a field at
    /// a time, forwards, and a chapter's local header is read just before
    /// its payload. One window turns thousands of four-byte reads into a few
    /// of 64 KB each.
    private struct Window {
        var start = 0
        var bytes = Data()

        func covers(_ range: Range<Int>) -> Bool {
            range.lowerBound >= start && range.upperBound - start <= bytes.count
        }
    }

    private let window = Mutex(Window())
    static let windowSize = 64 * 1024

    /// - Throws: what `Data(contentsOf:)` throws for a file that is not there
    ///   or may not be read, so a caller that tells those apart does not need
    ///   to know which backing it has; `EPUBError.malformedArchive` for a
    ///   file longer than this device can read.
    init(url: URL) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.openFailure(errno, path: url.path) }
        // From here the handle owns the descriptor, and closes it on every
        // way out of this initialiser as well as when the archive goes.
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // The length by seeking to the end, not by `fstat`: the `stat` family
        // is on Apple's list of APIs an app must declare a reason for, and
        // nothing else the Watch links calls one. The position this moves is
        // never read; every read names its own offset.
        let end = lseek(descriptor, 0, SEEK_END)
        guard end >= 0 else { throw Self.openFailure(errno, path: url.path) }
        guard let length = Int(exactly: end), length <= EPUBArchive.maximumArchiveSize else {
            throw EPUBError.malformedArchive("archive of \(end) bytes is longer than this device can read")
        }
        count = length
    }

    private static func openFailure(_ code: Int32, path: String) -> CocoaError {
        let reason: CocoaError.Code = switch code {
        case ENOENT, ENOTDIR: .fileReadNoSuchFile
        case EACCES, EPERM: .fileReadNoPermission
        default: .fileReadUnknown
        }
        return CocoaError(reason, userInfo: [
            NSFilePathErrorKey: path,
            NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO),
        ])
    }

    /// The bytes in `range`, as `Data` of its own indexed from zero.
    func bytes(_ range: Range<Int>) throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= count else {
            throw EPUBError.malformedArchive("a read of \(range) runs outside the archive's \(count) bytes")
        }
        guard !range.isEmpty else { return Data() }
        guard range.count <= Self.windowSize else { return try read(range) }
        return try window.withLock { window in
            if !window.covers(range) {
                let end = range.lowerBound + min(Self.windowSize, count - range.lowerBound)
                window = Window(start: range.lowerBound, bytes: try read(range.lowerBound ..< end))
            }
            let from = range.lowerBound - window.start
            return window.bytes.subdata(in: from ..< from + range.count)
        }
    }

    /// A fixed-width field at `offset`, or nil where the archive ends before
    /// it does, which the in-memory accessors answer with zero.
    func field(at offset: Int, length: Int) throws -> Data? {
        guard offset >= 0, offset <= count - length else { return nil }
        return try bytes(offset ..< offset + length)
    }

    /// Fills `buffer` from `offset`. The caller has bounded the range.
    func read(into buffer: UnsafeMutableRawBufferPointer, at offset: Int) throws {
        guard let base = buffer.baseAddress else { return }
        var filled = 0
        while filled < buffer.count {
            let got = pread(
                handle.fileDescriptor, base + filled, buffer.count - filled, off_t(offset) + off_t(filled))
            if got > 0 {
                filled += got
            } else if got == 0 {
                // Shorter than it was when it was opened: replaced or cut
                // under the archive.
                throw EPUBError.malformedArchive("the archive ends before byte \(offset + buffer.count)")
            } else if errno != EINTR {
                throw CocoaError(.fileReadUnknown, userInfo: [
                    NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO),
                ])
            }
        }
    }

    private func read(_ range: Range<Int>) throws -> Data {
        guard let memory = malloc(range.count) else {
            throw CocoaError(.fileReadTooLarge)
        }
        do {
            try read(into: UnsafeMutableRawBufferPointer(start: memory, count: range.count), at: range.lowerBound)
        } catch {
            free(memory)
            throw error
        }
        return Data(bytesNoCopy: memory, count: range.count, deallocator: .free)
    }
}
