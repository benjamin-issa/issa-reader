import Foundation

/// Which networks a download of the search model may use.
public enum EmbeddingDownloadNetworks: Hashable, Sendable {
    /// Neither an expensive network (cellular, a personal hotspot) nor one in
    /// Low Data Mode: a download the app started by itself (1.12.1), which a
    /// lost Wi-Fi connection stops rather than moving it onto cellular. The
    /// app cancels one itself when the network turns metered, so cancelling
    /// it keeps the files it had checked for the next attempt.
    case unmeteredOnly
    /// Any network but one in Low Data Mode: the Download button, as it has
    /// always been.
    case notConstrained
    /// Any network at all: the reader was told the network is metered and
    /// chose to download now.
    case any
}

/// The search model's files on this device: whether they are here, fetching
/// them, and removing them.
///
/// `CoreMLEmbeddingModel` is the one the app uses. The layout sweep and the
/// tests hand the coordinator a stand-in with no network behind it, so
/// nothing they do can fetch 307 MB.
public protocol SearchModelFiles: Sendable {
    /// Whether every file is in place and was checked.
    func isInstalledOnDisk() -> Bool

    /// Fetches and checks every file, calling `progress` with 0 to 1.
    func downloadModel(networks: EmbeddingDownloadNetworks, progress: (@Sendable (Double) -> Void)?) async throws

    /// Deletes the files, and whatever a download that did not finish had
    /// staged.
    func removeModel() async

    /// What the model takes on this device, files a download has staged
    /// included.
    func bytesOnDisk() -> Int64
}

public extension SearchModelFiles {
    /// The bytes every file under `directory` takes on disk.
    static func allocatedBytes(under directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]
        guard let walk = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in walk {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}
