#if canImport(CoreML) && !os(tvOS)
import CoreML
import CryptoKit
import Foundation
import IssaCore

/// Installation state of the optional on-device search model.
public enum EmbeddingModelState: Sendable, Equatable {
    case notInstalled
    case downloading(progress: Double)
    case ready
    case failed(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// On-device INT8 CoreML runner for Google's `google/embeddinggemma-2`
/// (Apache 2.0 license, upstream commit `f9972ac22e696a105c482202646979e33e4b5a1e`),
/// converted to a single 512-token Apple Neural Engine package (~307 MB / 292.5 MiB
/// text-only). The files are built by `scripts/convert-embedding-model.py` and
/// recorded in `Models/embeddinggemma-2-coreml-int8/`.
///
/// Design invariants:
/// - **Two ways in, one check:** The files come from the App Store's asset pack
///   (`packSource`) when it can supply them and otherwise from this project's
///   GitHub Release. Either way each file is held to `textManifest`'s exact
///   byte size and SHA-256 digest before the model's folder exists, and the
///   model is only ever loaded from that folder.
/// - **Pinned release + SHA-256 verification:** Every URL points at a pinned
///   GitHub Release tag (`releaseTag`) matching `textManifest`'s exact byte sizes
///   and SHA-256 digests, so a release change can never silently corrupt downloads.
///   The asset pack's ID is the same tag, for the same reason.
/// - **Chunked disk streaming:** Uses `URLSession.download(for:delegate:)` rather
///   than byte-by-byte async iteration, hashes each file in 1 MB chunks off the
///   actor, checks free space first, and sweeps orphaned `.downloading-*` folders.
/// - **A download that failed is picked up, not started again:** files are
///   staged in one folder per manifest (`stagingDirectory`), which a failure
///   leaves in place, so the next attempt fetches only what has not already
///   passed its check. The reader's own cancel, removing the model, and a week
///   without another attempt each clear it.
/// - **Outside `StorageRoot/Ask`:** Lives under `StorageRoot/AskModels/` so
///   signing out of an account (which purges `Ask/`) never deletes the shared
///   model download. Marked excluded from iCloud backup.
/// - **Bounded iPhone RAM:** Memory-maps the 134 MB INT8 token table, caches a
///   single resident 512-token CoreML model, loads the tokeniser and model off-actor
///   via async `MLModel.load`, and locks `MLMultiArray` buffers via
///   `withUnsafe[Mutable]Bytes` with explicit `strides` so ANE `IOSurface` padding
///   never misreads memory.
public actor CoreMLEmbeddingModel: EmbeddingModel {
    public enum ModelError: Error, Sendable, Equatable {
        case modelNotInstalled
        case insufficientStorage
        case corruptAsset
        case checksumMismatch
        case downloadFailed(statusCode: Int)
        case inferenceFailed

        /// Plain reader-facing message — never exposes internal filenames,
        /// paths or framework error text, matching `AskFailure.message`.
        public var userFacingMessage: String {
            switch self {
            case .modelNotInstalled:
                "The on-device search model isn't downloaded yet."
            case .insufficientStorage:
                "Not enough free storage to download the search model."
            case .corruptAsset:
                "The search model files look damaged. Try downloading them again."
            case .checksumMismatch:
                "The download didn't verify cleanly. Try again."
            case .downloadFailed:
                "Couldn't download the search model right now. Check your connection and try again."
            case .inferenceFailed:
                "Couldn't run the on-device search model."
            }
        }
    }

    public struct ManifestFile: Sendable, Equatable {
        public let relativePath: String
        public let remotePath: String
        public let sizeBytes: Int64
        public let sha256: String

        public init(
            relativePath: String,
            remotePath: String? = nil,
            sizeBytes: Int64,
            sha256: String,
        ) {
            self.relativePath = relativePath
            self.remotePath = remotePath ?? relativePath
            self.sizeBytes = sizeBytes
            self.sha256 = sha256
        }
    }

    public static let defaultModelID = "embeddinggemma-2-coreml-int8"
    /// Pinned GitHub Release tag corresponding to `textManifest`'s digests.
    public static let releaseTag = "embeddinggemma-2-coreml-int8-v2"
    public static let defaultBaseURL = URL(
        string: "https://github.com/benjamin-issa/issa-reader/releases/download/\(releaseTag)/"
    )!
    /// The App Store asset pack holding the same nine files. Named after the
    /// release, so files with other digests can never arrive under this ID.
    public static let assetPackID = releaseTag

    /// Exact pinned manifest of the 9 text-only files, as recorded in
    /// `Models/embeddinggemma-2-coreml-int8/MANIFEST.tsv`. A test holds the two
    /// to each other.
    public static let textManifest: [ManifestFile] = [
        ManifestFile(
            relativePath: "config.json",
            remotePath: "config.json",
            sizeBytes: 4_455,
            sha256: "b8f1e9931b57fbc054acdb445c41765d55b0074c58d145fa82839941ad1b5bb3",
        ),
        ManifestFile(
            relativePath: "text/EmbeddingGemma2Text.mlmodelc/analytics/coremldata.bin",
            remotePath: "analytics-coremldata.bin",
            sizeBytes: 243,
            sha256: "738bb31c8e4eb85e5037e9a6c3b647b60fe7c777ff22d30dcce379b450009867",
        ),
        ManifestFile(
            relativePath: "text/EmbeddingGemma2Text.mlmodelc/coremldata.bin",
            remotePath: "coremldata.bin",
            sizeBytes: 414,
            sha256: "076c1c0436db5ba2ea54bddfb9284b26c1465e8a94a0253c77b4f4f8830c83e2",
        ),
        ManifestFile(
            relativePath: "text/EmbeddingGemma2Text.mlmodelc/metadata.json",
            remotePath: "metadata.json",
            sizeBytes: 2_532,
            sha256: "c6adeb51c68eca642cfa0462da7e2d72194471f07808c84ec2e0fa7f488ec6c8",
        ),
        ManifestFile(
            relativePath: "text/EmbeddingGemma2Text.mlmodelc/model.mil",
            remotePath: "model.mil",
            sizeBytes: 1_616_874,
            sha256: "4b4875c4436d8a43b3401f485fa157f69e2180ab2d2eed50158458a59fa9eaa5",
        ),
        ManifestFile(
            relativePath: "text/EmbeddingGemma2Text.mlmodelc/weights/weight.bin",
            remotePath: "weight.bin",
            sizeBytes: 138_128_640,
            sha256: "0cfb447a4d8a6f35483606789467e614cd4dd18095baab43cb07b25fd471af9e",
        ),
        ManifestFile(
            relativePath: "text/embeddings.int8",
            remotePath: "embeddings.int8",
            sizeBytes: 134_217_728,
            sha256: "2c07a275aba597010b4d06ba919e863a04afa4abf283e18d765cc4dd911b8ea3",
        ),
        ManifestFile(
            relativePath: "text/embeddings.int8.scale.f16",
            remotePath: "embeddings.int8.scale.f16",
            sizeBytes: 524_288,
            sha256: "e77843e932248346050e51b00a6b9af1bfbc18ed75e4adb82d41f08c29218d25",
        ),
        ManifestFile(
            relativePath: "text/tokenizer.json",
            remotePath: "tokenizer.json",
            sizeBytes: 32_170_510,
            sha256: "4d777ef5bdc1aa36227abdfb77c3e49e7b9c892d16e1b6bda41c393504828be4",
        ),
    ]

    public static let totalDownloadBytes: Int64 = textManifest.reduce(0) { $0 + $1.sizeBytes }

    public enum Limits {
        static let vocabSize = 262_144
        static let hiddenSize = 512
        static let embeddingDim = 768
        /// Gemma multiplies input token embeddings by √(hidden_size) = √512 ≈ 22.627417.
        static let embedScale: Float = 22.627417
        static let maxSequenceLength = 512
        /// Extra headroom required beyond the raw download size so staging +
        /// atomic replace never run the device out of storage.
        static let freeSpaceHeadroomBytes: Int64 = 128 * 1_024 * 1_024
        static let hashChunkBytes = 1_048_576
    }

    /// Minimum hardware floor for the on-device CoreML search model: a 16-core+
    /// Apple Neural Engine (A14 / M1 or newer) and a 4 GB+ RAM device (3.4 GB
    /// byte threshold, since iOS reports ~3.7–3.8 GB on 4 GB hardware and
    /// ~2.8–2.9 GB on 3 GB hardware). Devices below this floor hide the search
    /// helper and stay cleanly on upstream retrieval.
    public static let minimumSupportedMemoryBytes: UInt64 = 3_400_000_000
    public static let minimumNeuralEngineCores = 16

    /// Total cores on this device's Apple Neural Engine, or `nil` when none is
    /// reported (such as simulators or hardware without an ANE).
    public nonisolated static func neuralEngineCoreCount() -> Int? {
        for device in MLComputeDevice.allComputeDevices {
            if case let .neuralEngine(engine) = device {
                return engine.totalCoreCount
            }
        }
        return nil
    }

    /// True when the current device has enough memory (4 GB+ class) and a
    /// modern 16-core+ Apple Neural Engine to run the search model reliably.
    public nonisolated static func isSupportedOnCurrentDevice(
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        neuralEngineCores: Int? = CoreMLEmbeddingModel.neuralEngineCoreCount(),
    ) -> Bool {
        guard physicalMemoryBytes >= minimumSupportedMemoryBytes else { return false }
        guard let cores = neuralEngineCores, cores >= minimumNeuralEngineCores else { return false }
        return true
    }

    private static let documentPrefix = "title: none | text: "
    private static let queryPrefix = "task: search result | query: "
    private static let stagingPrefix = ".downloading-"
    private static let installMarkerPrefix = ".manifest-"
    /// How long files staged by a download that did not finish are kept for
    /// another attempt, counted from the last one.
    static let stagingKeptFor: TimeInterval = 7 * 24 * 60 * 60
    private static let packPendingSuffix = ".pack-pending"
    /// How long a new download waits for an earlier attempt's pack to finish
    /// being dropped before it gives the store a miss.
    private static let packCleanupWait: Duration = .seconds(5)

    /// How the store's part of a download shows in the one progress figure:
    /// most of it for the bytes arriving, the rest for copying and checking.
    private enum PackProgress {
        static let arrivingShare = 0.90
        static let checkingShare = 0.09

        static func arriving(_ fraction: Double) -> Double {
            min(1, max(0, fraction)) * arrivingShare
        }

        static func checking(_ fraction: Double) -> Double {
            arrivingShare + min(1, max(0, fraction)) * checkingShare
        }
    }

    public nonisolated let modelID: String
    public nonisolated let modelDirectory: URL
    /// The empty file inside an installed model's folder that names the
    /// manifest it was checked against. See `isInstalledOnDisk()`.
    public nonisolated let installMarkerName: String
    private let baseURL: URL
    private let manifest: [ManifestFile]
    /// The session the app's own downloads and the Download button's go
    /// through: closed to Low Data Mode.
    private let session: URLSession
    private let ownsSession: Bool
    /// The session a download the reader confirmed on a metered network goes
    /// through (`.any`, "Download Now"): open to Low Data Mode, since that is
    /// one of the networks they were asked about. A session of its own,
    /// because whether a request's setting can open what its session's
    /// configuration closes is not something to depend on.
    private let confirmedSession: URLSession
    private let ownsConfirmedSession: Bool
    private let packSource: (any EmbeddingModelPackSource)?
    private let packStallTimeout: Duration
    /// The store's copy being dropped after an attempt, successful or not. A
    /// later attempt waits for it, so it cannot take that attempt's pack too.
    private var packCleanup: Task<Void, Never>?
    private var activeDownloads = 0

    /// Apple documents `MLModel` as safe for concurrent `prediction(from:)` calls;
    /// wrapped here so Swift 6 strict concurrency lets predictions suspend off
    /// this actor's executor without holding it during ANE work.
    private struct SendableMLModel: @unchecked Sendable {
        let model: MLModel
    }

    private struct LoadedWeights: Sendable {
        let tableData: Data
        let scales: [Float]
        let mlModel: SendableMLModel
    }

    // Lazily loaded runtime state.
    private var tokenizer: GemmaTokenizer?
    private var loadedWeights: LoadedWeights?

    // Single-flight async load tasks + invalidation generations so `unloadModels()`
    // / `unloadAll()` never block behind a 20–63 s cold ANE compile and an
    // obsolete load can never repopulate caches after an unload.
    private var modelUnloadGeneration: UInt64 = 0
    private var tokenizerUnloadGeneration: UInt64 = 0
    private var tokenizerLoadTask: Task<GemmaTokenizer, any Error>?
    private var weightsLoadTask: Task<LoadedWeights, any Error>?

    public init(
        modelDirectory: URL? = nil,
        modelID: String = CoreMLEmbeddingModel.defaultModelID,
        baseURL: URL = CoreMLEmbeddingModel.defaultBaseURL,
        manifest: [ManifestFile] = CoreMLEmbeddingModel.textManifest,
        session: URLSession? = nil,
        confirmedSession: URLSession? = nil,
        packSource: (any EmbeddingModelPackSource)? = nil,
        packStallTimeout: Duration = .seconds(45),
    ) {
        self.modelID = modelID
        self.modelDirectory = modelDirectory
            ?? StorageRoot.directory("AskModels").appending(path: modelID, directoryHint: .isDirectory)
        self.baseURL = baseURL
        self.manifest = manifest
        self.installMarkerName = Self.installMarkerName(for: manifest)
        self.packSource = packSource
        self.packStallTimeout = packStallTimeout
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            self.session = URLSession(configuration: Self.sessionConfiguration(allowsConstrained: false))
            self.ownsSession = true
        }
        // A test's one session serves every kind of download, unless it
        // hands over a second.
        if let confirmed = confirmedSession ?? session {
            self.confirmedSession = confirmed
            self.ownsConfirmedSession = false
        } else {
            self.confirmedSession = URLSession(configuration: Self.sessionConfiguration(allowsConstrained: true))
            self.ownsConfirmedSession = true
        }
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
        if ownsConfirmedSession {
            confirmedSession.finishTasksAndInvalidate()
        }
    }

    /// The configuration of the model's own sessions: the same timeouts for
    /// both, and Low Data Mode open only to the confirmed one's.
    static func sessionConfiguration(allowsConstrained: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 1_800
        config.allowsConstrainedNetworkAccess = allowsConstrained
        return config
    }

    /// The session a download that may use `networks` goes through.
    nonisolated func downloadSession(for networks: EmbeddingDownloadNetworks) -> URLSession {
        switch networks {
        case .unmeteredOnly, .notConstrained: session
        case .any: confirmedSession
        }
    }

    // MARK: - Installation & Storage

    /// `.manifest-` and the first 16 hex digits of a SHA-256 over the manifest's
    /// paths, sizes and digests: a name that changes whenever any pin does.
    static func installMarkerName(for manifest: [ManifestFile]) -> String {
        var hasher = SHA256()
        for item in manifest {
            hasher.update(data: Data("\(item.relativePath)\t\(item.sizeBytes)\t\(item.sha256.lowercased())\n".utf8))
        }
        let hex = hasher.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(installMarkerPrefix)\(hex)"
    }

    /// Where a download's files are put and checked before the model's folder
    /// exists: beside it, named for the manifest they are checked against.
    ///
    /// One folder per manifest, not one per attempt. Each attempt used to
    /// start an empty one and delete it on any failure, so a 307 MB download
    /// that lost its connection near the end, or was interrupted by the phone
    /// locking, began again from nothing every time.
    nonisolated var stagingDirectory: URL {
        let manifestHex = installMarkerName.dropFirst(Self.installMarkerPrefix.count)
        return modelDirectory.deletingLastPathComponent().appending(
            path: "\(modelDirectory.lastPathComponent)\(Self.stagingPrefix)\(manifestHex)",
            directoryHint: .isDirectory,
        )
    }

    /// Fast startup check verifying every manifest file exists with its exact
    /// expected byte count (full SHA-256 runs at install time; hashing ~307 MB
    /// on every launch would burn battery and stall reader open).
    ///
    /// Sizes alone cannot tell this build's files from another build's whose
    /// pins differ but whose sizes do not, so the folder must also hold the
    /// marker `downloadModel` leaves once every file has passed its SHA-256
    /// against this manifest.
    public nonisolated func isInstalledOnDisk() -> Bool {
        let fm = FileManager.default
        let marker = modelDirectory.appending(path: installMarkerName)
        guard fm.fileExists(atPath: marker.path(percentEncoded: false)) else { return false }
        for item in manifest {
            let url = modelDirectory.appending(path: item.relativePath)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path(percentEncoded: false)),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size == item.sizeBytes
            else {
                return false
            }
        }
        return true
    }

    /// Removes abandoned `.downloading-*` staging directories so disk space is
    /// never leaked: every one that is not this manifest's (an older build's,
    /// or one of the per-attempt folders earlier builds made), and this
    /// manifest's own once it has gone `stagingKeptFor` without an attempt.
    /// A recent one is kept: it is what the next attempt carries on from.
    public nonisolated func sweepIncompleteDownloads() {
        let fm = FileManager.default
        let parent = modelDirectory.deletingLastPathComponent()
        let prefix = "\(modelDirectory.lastPathComponent)\(Self.stagingPrefix)"
        guard let entries = try? fm.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: nil,
        ) else { return }
        let kept = stagingDirectory.lastPathComponent
        for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
            if entry.lastPathComponent == kept, !Self.isStale(staging: entry) { continue }
            try? fm.removeItem(at: entry)
        }
    }

    /// Whether a staging folder's last attempt was longer ago than
    /// `stagingKeptFor`. Each attempt marks the folder as it begins.
    private static func isStale(staging: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: staging.path(percentEncoded: false)),
              let lastAttempt = attributes[.modificationDate] as? Date
        else { return true }
        return Date().timeIntervalSince(lastAttempt) > stagingKeptFor
    }

    /// Deletes a model folder that is there but is not this build's model: one
    /// an earlier build installed from files with other digests. Without this
    /// it would sit unused, at about 307 MB, behind a row offering a download.
    ///
    /// Safe at any time: the folder only ever appears whole, by the swap at
    /// the end of `downloadModel`, with its marker already inside.
    @discardableResult
    public nonisolated func removeStaleInstall() -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: modelDirectory.path(percentEncoded: false)),
              !isInstalledOnDisk()
        else { return false }
        do {
            try fm.removeItem(at: modelDirectory)
        } catch {
            return false
        }
        IssaLog.info("ask embedding model stale install removed", ["model": modelID])
        return true
    }

    /// Clears what an earlier run may have left behind: staging folders no
    /// attempt will carry on from, an older build's model, and a store pack
    /// that was fetched or being fetched when the app went away. A recent
    /// download that did not finish keeps its checked files. For launch; does
    /// nothing while a download is running.
    public func reconcileStorage() {
        guard activeDownloads == 0 else { return }
        sweepIncompleteDownloads()
        removeStaleInstall()
        if let packSource, FileManager.default.fileExists(atPath: packPendingMarker.path(percentEncoded: false)) {
            discardPack(packSource)
        }
    }

    /// Downloads all text-only model files into a staging folder, from the
    /// store's pack when it can supply them and otherwise with chunked
    /// `URLSession.download`, verifies each file's SHA-256 in 1 MB chunks,
    /// excludes the folder from iCloud backup, and atomically installs it.
    ///
    /// An attempt that fails leaves the files it had checked in the staging
    /// folder, and the next fetches only the rest. One the reader cancels
    /// leaves nothing; an `.unmeteredOnly` one that is cancelled keeps them,
    /// as a failure does, since the app is what cancels those.
    ///
    /// - Parameter networks: which networks the download may use. Applied to
    ///   each request to this project's release; the store's pack is fetched
    ///   by the system, under its own rules, so the app stops an
    ///   `.unmeteredOnly` download itself when the network turns metered.
    public func downloadModel(
        networks: EmbeddingDownloadNetworks = .notConstrained,
        progress: (@Sendable (Double) -> Void)? = nil,
    ) async throws {
        activeDownloads += 1
        defer { activeDownloads -= 1 }
        sweepIncompleteDownloads()
        removeStaleInstall()

        let parent = modelDirectory.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        Self.excludeFromBackup(parent)

        let staging = stagingDirectory
        let totalBytes = max(Int64(1), manifest.reduce(0) { $0 + $1.sizeBytes })
        // What an earlier attempt staged is already on the disk, and is not
        // asked of the free space a second time.
        let stagedBytes = Self.stagedBytes(of: manifest, in: staging)
        if let freeSpace = DiskSpace.available(at: parent),
           freeSpace < totalBytes - stagedBytes + Limits.freeSpaceHeadroomBytes {
            throw ModelError.insufficientStorage
        }

        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        Self.excludeFromBackup(staging)
        // This attempt's mark: the folder is kept for `stagingKeptFor` from here.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: staging.path(percentEncoded: false))

        let fromStore: Bool
        do {
            fromStore = try await stage(into: staging, totalBytes: totalBytes, networks: networks, progress: progress)
            try Task.checkCancellation()
            // Every file has passed its SHA-256 by here, whichever way it came.
            try Data().write(to: staging.appending(path: installMarkerName))
            unloadAll()

            if fm.fileExists(atPath: modelDirectory.path(percentEncoded: false)) {
                _ = try fm.replaceItemAt(modelDirectory, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: modelDirectory)
            }
        } catch {
            // The reader's own cancel leaves nothing behind. Any other failure
            // keeps what has been checked, for the next attempt to carry on
            // from. Not while another attempt is running, though: the folder
            // is that one's now.
            //
            // A download held to unmetered networks is one the app started by
            // itself (1.12.1), and the app stops one when the network turns
            // metered, to carry on from here on Wi-Fi: its cancel keeps what
            // was checked, as a failure does. The reader's Cancel of one has
            // the app remove the files itself (`removeModel`).
            if error is CancellationError || Task.isCancelled, activeDownloads == 1, networks != .unmeteredOnly {
                try? fm.removeItem(at: staging)
            }
            throw error
        }
        Self.excludeFromBackup(modelDirectory)
        // The model is in its own folder now, so the store's copy is a second one.
        if fromStore, let packSource {
            discardPack(packSource)
        }
        progress?(1.0)
        IssaLog.info("ask embedding model installed", [
            "model": modelID,
            "via": fromStore ? "store" : "github",
        ])
    }

    /// Fills `staging` with every file, checked: from the store's pack when it
    /// can supply them, otherwise by downloading whichever are not already
    /// there. Returns whether the store supplied them.
    private func stage(
        into staging: URL,
        totalBytes: Int64,
        networks: EmbeddingDownloadNetworks,
        progress: (@Sendable (Double) -> Void)?,
    ) async throws -> Bool {
        // The store first. A miss falls through to the download, which skips
        // any file the pack did supply intact; only cancellation and a full
        // disk stop here.
        if let packSource,
           try await stageFromPack(packSource, into: staging, totalBytes: totalBytes, progress: progress) {
            return true
        }
        // Run network I/O and 1 MB SHA-256 hashing off-actor so `unloadModels()`
        // and cancellation remain immediately responsive during a ~307 MB transfer.
        try await Self.downloadManifest(
            manifest,
            baseURL: baseURL,
            into: staging,
            totalBytes: totalBytes,
            session: downloadSession(for: networks),
            networks: networks,
            progress: progress,
        )
        return false
    }

    /// The bytes of `manifest` already in `staging` at their expected sizes.
    /// By size alone: this is for the free-space sum, and each file is held to
    /// its SHA-256 before it is relied on.
    private static func stagedBytes(of manifest: [ManifestFile], in staging: URL) -> Int64 {
        let fm = FileManager.default
        return manifest.reduce(0) { sum, item in
            let path = staging.appending(path: item.relativePath).path(percentEncoded: false)
            let size = ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
            return size == item.sizeBytes ? sum + item.sizeBytes : sum
        }
    }

    // MARK: - The store's pack

    /// Beside the model's folder while the store's pack may be on the device:
    /// from just before it is asked for until it has been dropped. A launch
    /// that finds it drops the pack (`reconcileStorage`).
    private nonisolated var packPendingMarker: URL {
        modelDirectory.deletingLastPathComponent()
            .appending(path: "\(modelDirectory.lastPathComponent)\(Self.packPendingSuffix)")
    }

    /// Fills `staging` from the store's pack, with every file checked.
    ///
    /// - Returns: true when all of it is there; false when the store could not
    ///   supply it (no such pack, an error, no progress for `packStallTimeout`,
    ///   or bytes that fail their checks), in which case the pack is being
    ///   dropped. The files that passed their checks stay in `staging`, and
    ///   the download checks each again before it skips it.
    /// - Throws: `CancellationError`, and `ModelError.insufficientStorage`,
    ///   which the download could not get past either.
    private func stageFromPack(
        _ source: any EmbeddingModelPackSource,
        into staging: URL,
        totalBytes: Int64,
        progress: (@Sendable (Double) -> Void)?,
    ) async throws -> Bool {
        if let cleanup = packCleanup {
            do {
                try await StallGuard.run(timeout: Self.packCleanupWait) { _ in await cleanup.value }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                IssaLog.info("ask embedding model store route skipped", ["model": modelID])
                return false
            }
        }

        try? Data().write(to: packPendingMarker)
        do {
            progress?(0)
            try await StallGuard.run(timeout: packStallTimeout) { heartbeat in
                try await source.makeAvailable { fraction in
                    heartbeat()
                    progress?(PackProgress.arriving(fraction))
                }
            }
            try Task.checkCancellation()
            try await Self.copyFromPack(
                source,
                manifest: manifest,
                into: staging,
                totalBytes: totalBytes,
                stallTimeout: packStallTimeout,
                progress: progress,
            )
            return true
        } catch {
            discardPack(source)
            if error is CancellationError || Task.isCancelled {
                throw CancellationError()
            }
            if let modelError = error as? ModelError, modelError == .insufficientStorage {
                throw modelError
            }
            IssaLog.info("ask embedding model store route failed", [
                "model": modelID,
                "kind": String(describing: type(of: error)),
            ])
            return false
        }
    }

    /// Drops the store's copy without waiting for it: stops a fetch still
    /// running, frees its storage, and clears the pending marker once done.
    private func discardPack(_ source: any EmbeddingModelPackSource) {
        let marker = packPendingMarker
        let previous = packCleanup
        packCleanup = Task.detached(priority: .utility) {
            await previous?.value
            await source.discard()
            try? FileManager.default.removeItem(at: marker)
        }
    }

    /// Copies each file out of the pack into `staging` (a clone on the same
    /// volume, so it costs no extra space) and checks it exactly as a download is.
    private static func copyFromPack(
        _ source: any EmbeddingModelPackSource,
        manifest: [ManifestFile],
        into staging: URL,
        totalBytes: Int64,
        stallTimeout: Duration,
        progress: (@Sendable (Double) -> Void)?,
    ) async throws {
        let fm = FileManager.default
        var completedBytes: Int64 = 0

        for item in manifest {
            try Task.checkCancellation()
            let relativePath = item.relativePath
            let packURL = try await StallGuard.run(timeout: stallTimeout) { _ in
                try await source.url(forRelativePath: relativePath)
            }
            let targetURL = staging.appending(path: relativePath)
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: targetURL.path(percentEncoded: false)) {
                try fm.removeItem(at: targetURL)
            }
            do {
                try fm.copyItem(at: packURL, to: targetURL)
            } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
                throw ModelError.insufficientStorage
            }

            let verified = try verifyFile(at: targetURL, expectedSize: item.sizeBytes, expectedSHA256: item.sha256)
            guard verified else {
                // This file goes; the ones before it passed and stay, for the
                // download to skip.
                try? fm.removeItem(at: targetURL)
                throw ModelError.checksumMismatch
            }

            completedBytes += item.sizeBytes
            progress?(PackProgress.checking(Double(completedBytes) / Double(totalBytes)))
        }
    }

    /// Unloads the CoreML model and memory-mapped token table to free RAM on
    /// backgrounding, idle timeout, or memory warnings while retaining the
    /// compact scalar tokeniser (~16 MB) so returning does not re-parse 32 MB JSON.
    public func unloadModels() {
        modelUnloadGeneration &+= 1
        weightsLoadTask?.cancel()
        weightsLoadTask = nil
        loadedWeights = nil
    }

    /// Releases every cached resource, including the tokeniser.
    public func unloadAll() {
        unloadModels()
        tokenizerUnloadGeneration &+= 1
        tokenizerLoadTask?.cancel()
        tokenizerLoadTask = nil
        tokenizer = nil
    }

    /// Unloads all in-memory handles and deletes the downloaded model files.
    public func removeModel() {
        unloadAll()
        sweepIncompleteDownloads()
        // And what a download that did not finish had staged: removing the
        // model is the reader saying they do not want its files.
        try? FileManager.default.removeItem(at: stagingDirectory)
        try? FileManager.default.removeItem(at: modelDirectory)
        if let packSource, FileManager.default.fileExists(atPath: packPendingMarker.path(percentEncoded: false)) {
            discardPack(packSource)
        }
        IssaLog.info("ask embedding model removed", ["model": modelID])
    }

    /// True when the tokeniser, token table, and resident CoreML model are
    /// all currently loaded in memory.
    public func isModelResident() -> Bool {
        tokenizer != nil && loadedWeights != nil
    }

    public func isReadyForImmediateQuery() async -> Bool {
        isModelResident()
    }

    /// Asynchronously preloads the tokeniser, token table, and CoreML model
    /// off-actor so live queries do not stall on cold load/compile.
    @discardableResult
    public func prewarm() async -> Bool {
        guard isInstalledOnDisk() else { return false }
        if isModelResident() { return true }
        guard !Task.isCancelled else { return false }
        do {
            _ = try await loadTokenizer()
            guard !Task.isCancelled else { return false }
            _ = try await loadWeights()
            return isModelResident()
        } catch is CancellationError {
            return false
        } catch {
            IssaLog.info("ask embedding prewarm skipped", [
                "kind": String(describing: type(of: error)),
            ])
            return false
        }
    }

    // MARK: - EmbeddingModel

    public func embed(_ texts: [String], mode: EmbeddingMode) async throws -> [[Float]] {
        guard !texts.isEmpty else { return [] }
        guard isInstalledOnDisk() else { throw ModelError.modelNotInstalled }

        let tokenizer = try await loadTokenizer()
        let weights = try await loadWeights()
        let prefix = mode == .query ? Self.queryPrefix : Self.documentPrefix
        var results: [[Float]] = []
        results.reserveCapacity(texts.count)

        // Reuse one pair of scratch `MLMultiArray` buffers across the batch so
        // an 8-span burst doesn't allocate/zero 4 MB of transient IOSurfaces.
        var scratch = try Self.makeScratchBuffers()
        var rowFloatScratch = [Float](repeating: 0, count: Limits.hiddenSize)
        var rowHalfScratch = [UInt16](repeating: 0, count: Limits.hiddenSize)

        for text in texts {
            try Task.checkCancellation()
            let ids = tokenizer.encode(prefix + text, maxLength: Limits.maxSequenceLength)
            let vector = try await Self.runSingle(
                tokenIDs: ids,
                unkTokenID: Int(tokenizer.unkTokenID),
                scratch: &scratch,
                rowFloatScratch: &rowFloatScratch,
                rowHalfScratch: &rowHalfScratch,
                weights: weights,
            )
            results.append(vector)
        }
        return results
    }

    // MARK: - Private Runtime Helpers

    private struct ScratchBuffers {
        let embeds: MLMultiArray
        let mask: MLMultiArray
        var previousSeqLength: Int
    }

    private func loadTokenizer() async throws -> GemmaTokenizer {
        if let tokenizer { return tokenizer }
        let generation = tokenizerUnloadGeneration
        let task: Task<GemmaTokenizer, any Error>
        if let existing = tokenizerLoadTask {
            task = existing
        } else {
            let url = modelDirectory.appending(path: "text/tokenizer.json")
            let modelID = self.modelID
            let created = Task<GemmaTokenizer, any Error> {
                try Self.loadTokenizerOffActor(from: url, modelID: modelID)
            }
            tokenizerLoadTask = created
            task = created
        }
        let loaded: GemmaTokenizer
        do {
            loaded = try await task.value
        } catch {
            guard tokenizerUnloadGeneration == generation else {
                throw Self.unloadedWhileLoading()
            }
            tokenizerLoadTask = nil
            throw error
        }
        guard tokenizerUnloadGeneration == generation else {
            throw Self.unloadedWhileLoading()
        }
        tokenizer = loaded
        tokenizerLoadTask = nil
        return loaded
    }

    /// What a load throws when the model was unloaded under it: by the idle
    /// timer, a memory warning, or Remove.
    ///
    /// `CancellationError` only to a caller that was itself cancelled. It used
    /// to be thrown to every caller, and the retriever and the engine take it
    /// for the reader's own cancel: a question in flight ended with no answer
    /// and no error. To a caller still waiting, the model has failed it, and
    /// saying so is what lets the question be answered from the keyword search.
    private static func unloadedWhileLoading() -> any Error {
        Task.isCancelled ? CancellationError() : ModelError.inferenceFailed
    }

    private nonisolated static func loadTokenizerOffActor(
        from url: URL, modelID: String,
    ) throws -> GemmaTokenizer {
        let clock = ContinuousClock()
        let start = clock.now
        let parsed = try GemmaTokenizer(contentsOf: url)
        IssaLog.info("ask embedding runtime loaded", [
            "model": modelID,
            "tokenizerMs": String(EmbeddingMath.milliseconds(since: start, on: clock)),
        ])
        return parsed
    }

    private func loadWeights() async throws -> LoadedWeights {
        if let loadedWeights { return loadedWeights }
        let generation = modelUnloadGeneration
        let task: Task<LoadedWeights, any Error>
        if let existing = weightsLoadTask {
            task = existing
        } else {
            let dir = modelDirectory
            let modelID = self.modelID
            let created = Task<LoadedWeights, any Error> {
                try await Self.loadWeightsOffActor(modelDirectory: dir, modelID: modelID)
            }
            weightsLoadTask = created
            task = created
        }
        let loaded: LoadedWeights
        do {
            loaded = try await task.value
        } catch {
            guard modelUnloadGeneration == generation else {
                throw Self.unloadedWhileLoading()
            }
            weightsLoadTask = nil
            throw error
        }
        guard modelUnloadGeneration == generation else {
            throw Self.unloadedWhileLoading()
        }
        loadedWeights = loaded
        weightsLoadTask = nil
        return loaded
    }

    private nonisolated static func loadWeightsOffActor(
        modelDirectory: URL, modelID: String,
    ) async throws -> LoadedWeights {
        let clock = ContinuousClock()
        let start = clock.now
        let tableURL = modelDirectory.appending(path: "text/embeddings.int8")
        let scaleURL = modelDirectory.appending(path: "text/embeddings.int8.scale.f16")
        let compiledURL = modelDirectory.appending(
            path: "text/EmbeddingGemma2Text.mlmodelc",
            directoryHint: .isDirectory,
        )

        let mapped = try Data(contentsOf: tableURL, options: .mappedIfSafe)
        guard mapped.count == Limits.vocabSize * Limits.hiddenSize else {
            throw ModelError.corruptAsset
        }
        let rawScales = try Data(contentsOf: scaleURL)
        guard rawScales.count == Limits.vocabSize * MemoryLayout<UInt16>.size else {
            throw ModelError.corruptAsset
        }
        let halfScales = rawScales.withUnsafeBytes { raw -> [Float] in
            var bits = [UInt16](repeating: 0, count: Limits.vocabSize)
            for index in 0..<Limits.vocabSize {
                bits[index] = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
            }
            return bits.withUnsafeBufferPointer { EmbeddingMath.HalfFloat.toFloats($0) }
        }
        let scales = halfScales.map { $0 * Limits.embedScale }

        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        let loaded: MLModel
        do {
            loaded = try await MLModel.load(contentsOf: compiledURL, configuration: config)
        } catch {
            config.functionName = "embed_\(Limits.maxSequenceLength)"
            loaded = try await MLModel.load(contentsOf: compiledURL, configuration: config)
        }

        IssaLog.info("ask embedding model loaded", [
            "model": modelID,
            "ms": String(EmbeddingMath.milliseconds(since: start, on: clock)),
        ])
        return LoadedWeights(tableData: mapped, scales: scales, mlModel: SendableMLModel(model: loaded))
    }

    private nonisolated static func makeScratchBuffers() throws -> ScratchBuffers {
        let seq = Limits.maxSequenceLength
        let embeds = try MLMultiArray(
            shape: [1, NSNumber(value: seq), NSNumber(value: Limits.hiddenSize)],
            dataType: .float16,
        )
        let mask = try MLMultiArray(
            shape: [1, NSNumber(value: seq)],
            dataType: .float16,
        )
        embeds.withUnsafeMutableBytes { rawBuffer, _ in
            _ = rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
        }
        mask.withUnsafeMutableBytes { rawBuffer, _ in
            _ = rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
        }
        return ScratchBuffers(embeds: embeds, mask: mask, previousSeqLength: 0)
    }

    private nonisolated static func runSingle(
        tokenIDs: [Int32],
        unkTokenID: Int,
        scratch: inout ScratchBuffers,
        rowFloatScratch: inout [Float],
        rowHalfScratch: inout [UInt16],
        weights: LoadedWeights,
    ) async throws -> [Float] {
        let seqLength = min(tokenIDs.count, Limits.maxSequenceLength)
        let prevLength = scratch.previousSeqLength
        let oneBitPattern = EmbeddingMath.HalfFloat.oneBitPattern
        let safeUnk = (unkTokenID >= 0 && unkTokenID < Limits.vocabSize) ? unkTokenID : 0
        let hidden = Limits.hiddenSize

        // Lock underlying buffers via `withUnsafeMutableBytes` and index with
        // CoreML's reported strides so ANE IOSurface padding is always respected.
        var embedsValid = false
        scratch.embeds.withUnsafeMutableBytes { rawBuffer, strides in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt16.self),
                  strides.count >= 3
            else { return }
            let rowStride = strides[1]
            let colStride = strides[2]

            weights.tableData.withUnsafeBytes { tableRaw in
                guard let tableBase = tableRaw.baseAddress?.assumingMemoryBound(to: Int8.self) else { return }
                for pos in 0..<seqLength {
                    let rawID = Int(tokenIDs[pos])
                    let id = (rawID >= 0 && rawID < Limits.vocabSize) ? rawID : safeUnk
                    let scale = weights.scales[id]
                    let srcRow = id * hidden
                    let dstRow = pos * rowStride
                    for col in 0..<hidden {
                        rowFloatScratch[col] = Float(tableBase[srcRow + col]) * scale
                    }
                    if colStride == 1 {
                        rowFloatScratch.withUnsafeBufferPointer { src in
                            EmbeddingMath.HalfFloat.fromFloats(src, into: base.advanced(by: dstRow))
                        }
                    } else {
                        rowFloatScratch.withUnsafeBufferPointer { src in
                            rowHalfScratch.withUnsafeMutableBufferPointer { dst in
                                guard let dstBase = dst.baseAddress else { return }
                                EmbeddingMath.HalfFloat.fromFloats(src, into: dstBase)
                            }
                        }
                        for col in 0..<hidden {
                            base[dstRow + col * colStride] = rowHalfScratch[col]
                        }
                    }
                }
                if seqLength < prevLength {
                    for pos in seqLength..<prevLength {
                        let dstRow = pos * rowStride
                        for col in 0..<hidden {
                            base[dstRow + col * colStride] = 0
                        }
                    }
                }
                embedsValid = true
            }
        }
        guard embedsValid else { throw ModelError.inferenceFailed }

        var maskValid = false
        scratch.mask.withUnsafeMutableBytes { rawBuffer, strides in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt16.self),
                  strides.count >= 2
            else { return }
            let posStride = strides[1]
            for pos in 0..<seqLength {
                base[pos * posStride] = oneBitPattern
            }
            if seqLength < prevLength {
                for pos in seqLength..<prevLength {
                    base[pos * posStride] = 0
                }
            }
            maskValid = true
        }
        guard maskValid else { throw ModelError.inferenceFailed }
        scratch.previousSeqLength = seqLength

        let input = try MLDictionaryFeatureProvider(dictionary: [
            "inputs_embeds": MLFeatureValue(multiArray: scratch.embeds),
            "attention_mask": MLFeatureValue(multiArray: scratch.mask),
        ])
        let output = try await weights.mlModel.model.prediction(from: input)
        guard let embArray = output.featureValue(for: "embedding")?.multiArrayValue else {
            throw ModelError.inferenceFailed
        }

        let dim = min(Limits.embeddingDim, embArray.count)
        guard dim == Limits.embeddingDim else { throw ModelError.inferenceFailed }
        let elemStride = embArray.strides.last?.intValue ?? 1
        var rawVector = [Float](repeating: 0, count: dim)

        var outputValid = false
        embArray.withUnsafeBytes { rawBuffer in
            switch embArray.dataType {
            case .float16:
                guard let ptr = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt16.self) else { return }
                if elemStride == 1 {
                    rawVector = EmbeddingMath.HalfFloat.toFloats(UnsafeBufferPointer(start: ptr, count: dim))
                } else {
                    var packed = [UInt16](repeating: 0, count: dim)
                    for index in 0..<dim { packed[index] = ptr[index * elemStride] }
                    rawVector = packed.withUnsafeBufferPointer { EmbeddingMath.HalfFloat.toFloats($0) }
                }
                outputValid = true
            case .float32:
                guard let ptr = rawBuffer.baseAddress?.assumingMemoryBound(to: Float.self) else { return }
                for index in 0..<dim {
                    rawVector[index] = ptr[index * elemStride]
                }
                outputValid = true
            default:
                for index in 0..<dim {
                    rawVector[index] = embArray[index].floatValue
                }
                outputValid = true
            }
        }
        guard outputValid else { throw ModelError.inferenceFailed }

        let normalized = EmbeddingMath.l2Normalize(rawVector)
        guard EmbeddingMath.isValidVector(normalized) else { throw ModelError.inferenceFailed }
        return normalized
    }

    // MARK: - Off-Actor Download & Verification

    private static func downloadManifest(
        _ manifest: [ManifestFile],
        baseURL: URL,
        into staging: URL,
        totalBytes: Int64,
        session: URLSession,
        networks: EmbeddingDownloadNetworks,
        progress: (@Sendable (Double) -> Void)?,
    ) async throws {
        let fm = FileManager.default
        var completedBytes: Int64 = 0
        progress?(0)

        for item in manifest {
            try Task.checkCancellation()
            let remoteURL = baseURL.appending(path: item.remotePath)
            let targetURL = staging.appending(path: item.relativePath)
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            // Already here from an earlier attempt, or from the store's pack,
            // and still what the manifest says: not fetched again.
            if try isStaged(item, at: targetURL) {
                completedBytes += item.sizeBytes
                progress?(min(0.99, Double(completedBytes) / Double(totalBytes)))
                continue
            }

            let baseCompleted = completedBytes
            let delegate = DownloadProgressDelegate { written in
                let current = min(totalBytes, baseCompleted + written)
                progress?(min(0.99, Double(current) / Double(totalBytes)))
            }

            let request = Self.fileRequest(for: remoteURL, networks: networks)
            let (tempFileURL, response) = try await session.download(for: request, delegate: delegate)
            defer { try? fm.removeItem(at: tempFileURL) }

            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw ModelError.downloadFailed(statusCode: http.statusCode)
            }

            try Task.checkCancellation()
            let verified = try verifyFile(at: tempFileURL, expectedSize: item.sizeBytes, expectedSHA256: item.sha256)
            guard verified else {
                throw ModelError.checksumMismatch
            }

            if fm.fileExists(atPath: targetURL.path(percentEncoded: false)) {
                try fm.removeItem(at: targetURL)
            }
            try fm.moveItem(at: tempFileURL, to: targetURL)

            completedBytes += item.sizeBytes
            progress?(min(0.99, Double(completedBytes) / Double(totalBytes)))
        }
    }

    /// The request for one file, held to the networks the download may use.
    ///
    /// Read with its session (`downloadSession(for:)`): the Download button's
    /// requests set nothing, and its session refuses Low Data Mode, as it
    /// always has; a confirmed download's request and its session both allow
    /// it, so it does not matter which of the two has the last word.
    static func fileRequest(for url: URL, networks: EmbeddingDownloadNetworks) -> URLRequest {
        var request = URLRequest(url: url)
        switch networks {
        case .unmeteredOnly:
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
        case .notConstrained:
            break
        case .any:
            request.allowsConstrainedNetworkAccess = true
        }
        return request
    }

    /// Whether `item` is at `url` with its expected size and SHA-256. A file
    /// that is there and is not, or cannot be read, counts as absent: the
    /// download replaces it.
    private static func isStaged(_ item: ManifestFile, at url: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return false }
        do {
            return try verifyFile(at: url, expectedSize: item.sizeBytes, expectedSHA256: item.sha256)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return false
        }
    }

    private static func verifyFile(at url: URL, expectedSize: Int64, expectedSHA256: String) throws -> Bool {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        guard let actualSize = (attrs[.size] as? NSNumber)?.int64Value,
              actualSize == expectedSize
        else { return false }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: Limits.hashChunkBytes)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return digest == expectedSHA256.lowercased()
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}

extension CoreMLEmbeddingModel: SearchModelFiles {
    /// The whole of `AskModels/`: the model, a download's staged files, and
    /// anything an earlier build left there that a launch has not yet swept.
    public nonisolated func bytesOnDisk() -> Int64 {
        Self.allocatedBytes(under: modelDirectory.deletingLastPathComponent())
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private let onBytesWritten: @Sendable (Int64) -> Void

    init(onBytesWritten: @escaping @Sendable (Int64) -> Void) {
        self.onBytesWritten = onBytesWritten
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64,
    ) {
        onBytesWritten(totalBytesWritten)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL,
    ) {
        // Async `session.download(for:delegate:)` delivers `location` directly.
    }
}
#endif
