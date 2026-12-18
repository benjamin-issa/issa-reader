import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import IssaAsk

private final class MockDownloadURLProtocol: URLProtocol, @unchecked Sendable {
    struct Response: Sendable {
        let statusCode: Int
        let body: Data
    }

    /// Which networks a request was allowed: expensive, then constrained.
    struct Networks: Sendable, Equatable {
        let expensive: Bool
        let constrained: Bool
    }

    private static let routes = Mutex<[String: Response]>([:])
    private static let requested = Mutex<[String]>([])
    private static let requestedNetworks = Mutex<[Networks]>([])

    /// Sets what each address answers, and forgets what was asked for before.
    static func register(_ map: [String: Response]) {
        routes.withLock { $0 = map }
        requested.withLock { $0 = [] }
        requestedNetworks.withLock { $0 = [] }
    }

    /// Every address asked for since the last `register`, answered or not.
    static var requests: [String] {
        requested.withLock { $0 }
    }

    /// The networks each of those requests was allowed, in the same order.
    static var networks: [Networks] {
        requestedNetworks.withLock { $0 }
    }

    private static func response(for request: URLRequest, url: URL) -> Response? {
        requested.withLock { $0.append(url.absoluteString) }
        requestedNetworks.withLock {
            $0.append(Networks(
                expensive: request.allowsExpensiveNetworkAccess, constrained: request.allowsConstrainedNetworkAccess,
            ))
        }
        return routes.withLock { $0[url.absoluteString] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let route = Self.response(for: request, url: url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        let http = HTTPURLResponse(url: url, statusCode: route.statusCode, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: route.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Refuses every request, as a session closed to Low Data Mode does on such
/// a network.
private final class RefusingURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}

@Suite("CoreMLEmbeddingModelTests", .serialized)
struct CoreMLEmbeddingModelTests {
    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test("decodes unaligned Data slices without assuming pointer alignment")
    func unalignedFloat32Decode() {
        let original: [Float] = [0.25, -1.5, 3.14159, 0.0, 42.0]
        let encoded = EmbeddingMath.encodeFloat32(original)
        var padded = Data([0xAA])
        padded.append(encoded)
        let slice = padded.subdata(in: 1..<padded.count)
        #expect(EmbeddingMath.decodeFloat32(slice) == original)
    }

    @Test("vImage IEEE-754 half-precision conversion round-trips cleanly")
    func halfFloatRoundTrip() {
        let samples: [Float] = [0.0, -0.0, 1.0, -1.0, 0.5, 22.627417, 1e-4, -65504.0, 65504.0]
        var bits = [UInt16](repeating: 0, count: samples.count)
        samples.withUnsafeBufferPointer { src in
            bits.withUnsafeMutableBufferPointer { dst in
                EmbeddingMath.HalfFloat.fromFloats(src, into: dst.baseAddress!)
            }
        }
        let decoded = bits.withUnsafeBufferPointer { EmbeddingMath.HalfFloat.toFloats($0) }
        #expect(decoded.count == samples.count)
        for (original, back) in zip(samples, decoded) {
            #expect(abs(back - original) <= max(1e-3, abs(original) * 1e-2))
        }
        #if !arch(x86_64)
        for (index, value) in samples.enumerated() {
            #expect(bits[index] == Float16(value).bitPattern)
        }
        #endif
    }

    #if canImport(CoreML) && !os(tvOS)
    @Test("CoreML hardware gate requires 4 GB+ RAM and 16-core+ Neural Engine")
    func coreMLHardwareEligibilityGate() {
        #expect(CoreMLEmbeddingModel.isSupportedOnCurrentDevice(
            physicalMemoryBytes: 3_700_000_000, neuralEngineCores: 16,
        ))
        #expect(CoreMLEmbeddingModel.isSupportedOnCurrentDevice(
            physicalMemoryBytes: 5_800_000_000, neuralEngineCores: 16,
        ))
        #expect(CoreMLEmbeddingModel.isSupportedOnCurrentDevice(
            physicalMemoryBytes: 8_000_000_000, neuralEngineCores: 16,
        ))
        #expect(!CoreMLEmbeddingModel.isSupportedOnCurrentDevice(
            physicalMemoryBytes: 3_000_000_000, neuralEngineCores: 16,
        ))
        #expect(!CoreMLEmbeddingModel.isSupportedOnCurrentDevice(
            physicalMemoryBytes: 8_000_000_000, neuralEngineCores: 8,
        ))
        #expect(!CoreMLEmbeddingModel.isSupportedOnCurrentDevice(
            physicalMemoryBytes: 8_000_000_000, neuralEngineCores: nil,
        ))
    }

    @Test("empty model directory reports notInstalled, prewarm is a safe no-op, and embed refuses")
    func missingDirectoryRefusesEmbed() async throws {
        let dir = try AskFixture.temporaryDirectory()
        defer { AskFixture.remove(dir) }
        let model = CoreMLEmbeddingModel(modelDirectory: dir)
        #expect(!model.isInstalledOnDisk())
        #expect(!(await model.isModelResident()))
        #expect(!(await model.prewarm()))
        await #expect(throws: CoreMLEmbeddingModel.ModelError.modelNotInstalled) {
            _ = try await model.embed(["hello"], mode: .query)
        }
    }

    @Test("vector validation rejects empty, zero-norm, and non-finite vectors")
    func vectorValidation() {
        #expect(!EmbeddingMath.isValidVector([]))
        #expect(!EmbeddingMath.isValidVector([0, 0, 0]))
        #expect(!EmbeddingMath.isValidVector([1, .nan, 0]))
        #expect(!EmbeddingMath.isValidVector([1, .infinity, 0]))
        #expect(EmbeddingMath.isValidVector([0.6, 0.8]))
    }

    @Test("downloadModel verifies SHA-256, installs atomically, sweeps stale staging, and rejects corruption")
    func downloadVerificationAndFailureModes() async throws {
        let root = try AskFixture.temporaryDirectory()
        defer { AskFixture.remove(root) }
        let modelDir = root.appending(path: "test-model", directoryHint: .isDirectory)

        // Seed an orphaned staging folder to prove `downloadModel` sweeps it.
        let orphan = root.appending(path: "test-model.downloading-orphan", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)

        let payloadA = Data("config-bytes".utf8)
        let payloadB = Data(repeating: 0x42, count: 4_096)
        let baseURL = URL(string: "https://example.invalid/model/")!
        let manifest = [
            CoreMLEmbeddingModel.ManifestFile(
                relativePath: "config.json",
                sizeBytes: Int64(payloadA.count),
                sha256: Self.sha256Hex(payloadA),
            ),
            CoreMLEmbeddingModel.ManifestFile(
                relativePath: "text/weights.bin",
                remotePath: "weights-flat.bin",
                sizeBytes: Int64(payloadB.count),
                sha256: Self.sha256Hex(payloadB),
            ),
        ]

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDownloadURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let model = CoreMLEmbeddingModel(
            modelDirectory: modelDir,
            modelID: "test-model",
            baseURL: baseURL,
            manifest: manifest,
            session: session,
        )

        // 1. Checksum mismatch must fail and leave `isInstalledOnDisk() == false`.
        MockDownloadURLProtocol.register([
            baseURL.appending(path: "config.json").absoluteString: .init(statusCode: 200, body: Data("tampered!!!!".utf8)),
            baseURL.appending(path: "weights-flat.bin").absoluteString: .init(statusCode: 200, body: payloadB),
        ])
        await #expect(throws: CoreMLEmbeddingModel.ModelError.checksumMismatch) {
            try await model.downloadModel()
        }
        #expect(!model.isInstalledOnDisk())
        #expect(!FileManager.default.fileExists(atPath: orphan.path(percentEncoded: false)))

        // 2. HTTP 500 must fail with `.downloadFailed`.
        MockDownloadURLProtocol.register([
            baseURL.appending(path: "config.json").absoluteString: .init(statusCode: 500, body: Data()),
        ])
        await #expect(throws: CoreMLEmbeddingModel.ModelError.downloadFailed(statusCode: 500)) {
            try await model.downloadModel()
        }
        #expect(!model.isInstalledOnDisk())

        // 3. Valid download installs atomically and reports `isInstalledOnDisk() == true`.
        MockDownloadURLProtocol.register([
            baseURL.appending(path: "config.json").absoluteString: .init(statusCode: 200, body: payloadA),
            baseURL.appending(path: "weights-flat.bin").absoluteString: .init(statusCode: 200, body: payloadB),
        ])
        try await model.downloadModel()
        #expect(model.isInstalledOnDisk())

        // 4. `removeModel()` deletes files cleanly.
        await model.removeModel()
        #expect(!model.isInstalledOnDisk())
    }

    /// The Download button's download refuses Low Data Mode, as it always
    /// has; one the app starts by itself (1.12.1) refuses cellular too, so a
    /// lost Wi-Fi connection stops it rather than moving it onto a metered
    /// network; and the reader's Download Now on a metered network may use
    /// Low Data Mode.
    @Test("each file's request is held to the networks its download may use")
    func requestNetworks() async throws {
        let url = URL(string: "https://example.invalid/model/config.json")!
        let manual = CoreMLEmbeddingModel.fileRequest(for: url, networks: .notConstrained)
        #expect(manual.allowsExpensiveNetworkAccess)
        let automatic = CoreMLEmbeddingModel.fileRequest(for: url, networks: .unmeteredOnly)
        #expect(!automatic.allowsExpensiveNetworkAccess && !automatic.allowsConstrainedNetworkAccess)
        let confirmed = CoreMLEmbeddingModel.fileRequest(for: url, networks: .any)
        #expect(confirmed.allowsExpensiveNetworkAccess && confirmed.allowsConstrainedNetworkAccess)

        // And a download hands its requests over with them.
        let root = try AskFixture.temporaryDirectory()
        defer { AskFixture.remove(root) }
        let payload = Data("config-bytes".utf8)
        let baseURL = URL(string: "https://example.invalid/model/")!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDownloadURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let model = CoreMLEmbeddingModel(
            modelDirectory: root.appending(path: "test-model", directoryHint: .isDirectory),
            modelID: "test-model",
            baseURL: baseURL,
            manifest: [.init(relativePath: "config.json", sizeBytes: Int64(payload.count), sha256: Self.sha256Hex(payload))],
            session: session,
        )
        MockDownloadURLProtocol.register([
            baseURL.appending(path: "config.json").absoluteString: .init(statusCode: 200, body: payload),
        ])
        try await model.downloadModel(networks: .unmeteredOnly)
        #expect(model.isInstalledOnDisk())
        #expect(MockDownloadURLProtocol.networks == [.init(expensive: false, constrained: false)])
        #expect(model.bytesOnDisk() > 0, "Downloads & storage would not count the model")
        await model.removeModel()
        #expect(model.bytesOnDisk() == 0)
    }

    @Test("Download Now goes through a session open to Low Data Mode; the app's own and Download's do not")
    func sessionForEachKindOfDownload() async throws {
        let root = try AskFixture.temporaryDirectory()
        defer { AskFixture.remove(root) }

        // The model's own sessions, as the app has them.
        let own = CoreMLEmbeddingModel(
            modelDirectory: root.appending(path: "own-model", directoryHint: .isDirectory), modelID: "own-model",
        )
        for networks in [EmbeddingDownloadNetworks.unmeteredOnly, .notConstrained, .any] {
            let configuration = own.downloadSession(for: networks).configuration
            #expect(configuration.allowsConstrainedNetworkAccess == (networks == .any), "\(networks)")
            #expect(configuration.allowsExpensiveNetworkAccess, "\(networks)")
            #expect(configuration.timeoutIntervalForRequest == 60)
            #expect(configuration.timeoutIntervalForResource == 1_800)
        }
        #expect(own.downloadSession(for: .unmeteredOnly) === own.downloadSession(for: .notConstrained))

        // And each download goes through its own: here the closed session
        // refuses everything, as it would on a network in Low Data Mode.
        let payload = Data("config-bytes".utf8)
        let baseURL = URL(string: "https://example.invalid/model/")!
        let closedConfiguration = URLSessionConfiguration.ephemeral
        closedConfiguration.protocolClasses = [RefusingURLProtocol.self]
        let openConfiguration = URLSessionConfiguration.ephemeral
        openConfiguration.protocolClasses = [MockDownloadURLProtocol.self]
        let closedSession = URLSession(configuration: closedConfiguration)
        let openSession = URLSession(configuration: openConfiguration)
        defer {
            closedSession.invalidateAndCancel()
            openSession.invalidateAndCancel()
        }
        let model = CoreMLEmbeddingModel(
            modelDirectory: root.appending(path: "test-model", directoryHint: .isDirectory),
            modelID: "test-model",
            baseURL: baseURL,
            manifest: [.init(relativePath: "config.json", sizeBytes: Int64(payload.count), sha256: Self.sha256Hex(payload))],
            session: closedSession,
            confirmedSession: openSession,
        )
        MockDownloadURLProtocol.register([
            baseURL.appending(path: "config.json").absoluteString: .init(statusCode: 200, body: payload),
        ])
        for networks in [EmbeddingDownloadNetworks.unmeteredOnly, .notConstrained] {
            await #expect(throws: URLError.self, "\(networks)") {
                try await model.downloadModel(networks: networks)
            }
        }
        #expect(MockDownloadURLProtocol.requests.isEmpty)
        try await model.downloadModel(networks: .any)
        #expect(model.isInstalledOnDisk(), "Download Now was refused in Low Data Mode")
        #expect(MockDownloadURLProtocol.networks == [.init(expensive: true, constrained: true)])
    }

    // MARK: - The store's pack, tried before the download

    /// A two-file model, a session that answers from `MockDownloadURLProtocol`,
    /// and the folders a test needs, deleted by `cleanUp()`.
    private struct PackBench {
        let root: URL
        let modelDir: URL
        let packDir: URL
        let baseURL = URL(string: "https://example.invalid/model/")!
        let config = Data("config-bytes".utf8)
        let weights = Data(repeating: 0x42, count: 4_096)
        let manifest: [CoreMLEmbeddingModel.ManifestFile]
        let session: URLSession

        init() throws {
            root = try AskFixture.temporaryDirectory()
            modelDir = root.appending(path: "test-model", directoryHint: .isDirectory)
            packDir = root.appending(path: "pack", directoryHint: .isDirectory)
            manifest = [
                .init(
                    relativePath: "config.json",
                    sizeBytes: Int64(config.count),
                    sha256: CoreMLEmbeddingModelTests.sha256Hex(config),
                ),
                .init(
                    relativePath: "text/weights.bin",
                    remotePath: "weights-flat.bin",
                    sizeBytes: Int64(weights.count),
                    sha256: CoreMLEmbeddingModelTests.sha256Hex(weights),
                ),
            ]
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MockDownloadURLProtocol.self]
            session = URLSession(configuration: configuration)
        }

        func cleanUp() {
            session.invalidateAndCancel()
            AskFixture.remove(root)
        }

        func model(pack: FakePack, stallTimeout: Duration = .seconds(45)) -> CoreMLEmbeddingModel {
            CoreMLEmbeddingModel(
                modelDirectory: modelDir,
                modelID: "test-model",
                baseURL: baseURL,
                manifest: manifest,
                session: session,
                packSource: pack,
                packStallTimeout: stallTimeout,
            )
        }

        /// The download answers with the right bytes.
        func serveGoodDownload() {
            MockDownloadURLProtocol.register([
                baseURL.appending(path: "config.json").absoluteString: .init(statusCode: 200, body: config),
                baseURL.appending(path: "weights-flat.bin").absoluteString: .init(statusCode: 200, body: weights),
            ])
        }

        /// The download answers nothing, so a model that installs came from the pack.
        func serveNoDownload() {
            MockDownloadURLProtocol.register([:])
        }

        func installedBytes(_ relativePath: String) -> Data? {
            try? Data(contentsOf: modelDir.appending(path: relativePath))
        }

        var pendingMarker: URL { root.appending(path: "test-model.pack-pending") }

        var stagingFolders: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? [])
                .filter { $0.contains(".downloading-") }
        }

        /// What a download that did not finish has staged, by the model's relative path.
        func stagedBytes(_ relativePath: String, in model: CoreMLEmbeddingModel) -> Data? {
            try? Data(contentsOf: model.stagingDirectory.appending(path: relativePath))
        }

        /// The download answers the first file and fails the second.
        func serveHalfTheDownload() {
            MockDownloadURLProtocol.register([
                baseURL.appending(path: "config.json").absoluteString: .init(statusCode: 200, body: config),
                baseURL.appending(path: "weights-flat.bin").absoluteString: .init(statusCode: 500, body: Data()),
            ])
        }

        var configURL: String { baseURL.appending(path: "config.json").absoluteString }
        var weightsURL: String { baseURL.appending(path: "weights-flat.bin").absoluteString }

        /// A folder beside the model's, as an earlier attempt or build left it.
        @discardableResult
        func seedFolder(_ name: String, lastTouched: Date = Date()) throws -> URL {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("left behind".utf8).write(to: folder.appending(path: "config.json"))
            try FileManager.default.setAttributes(
                [.modificationDate: lastTouched], ofItemAtPath: folder.path(percentEncoded: false),
            )
            return folder
        }

        func exists(_ url: URL) -> Bool {
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        }
    }

    /// A store pack that does what a test tells it: supplies files, has none,
    /// or goes quiet and ignores being cancelled, as the real one has been seen to.
    private final class FakePack: EmbeddingModelPackSource, @unchecked Sendable {
        enum Behaviour {
            /// Supplies these files, by the model's relative paths.
            case supplies([String: Data])
            /// The store has no such pack.
            case unavailable
            /// Reports this much progress (nil for none), then never returns.
            case goesQuiet(after: Double?)
        }

        struct Unavailable: Error {}

        private let behaviour: Behaviour
        private let directory: URL
        private let state = Mutex<(discards: Int, asked: Int, parked: [UnsafeContinuation<Void, Never>])>((0, 0, []))

        init(_ behaviour: Behaviour, directory: URL) {
            self.behaviour = behaviour
            self.directory = directory
        }

        var discards: Int { state.withLock { $0.discards } }
        var asked: Int { state.withLock { $0.asked } }

        func makeAvailable(progress: @escaping @Sendable (Double) -> Void) async throws {
            state.withLock { $0.asked += 1 }
            switch behaviour {
            case let .supplies(files):
                progress(0.5)
                for (relativePath, bytes) in files {
                    let url = directory.appending(path: relativePath)
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                    )
                    try bytes.write(to: url)
                }
                progress(1)
            case .unavailable:
                throw Unavailable()
            case let .goesQuiet(after):
                if let after { progress(after) }
                // Parked until the test lets go, whatever happens to the task.
                await withUnsafeContinuation { continuation in
                    state.withLock { $0.parked.append(continuation) }
                }
            }
        }

        func url(forRelativePath relativePath: String) async throws -> URL {
            directory.appending(path: relativePath)
        }

        func discard() async {
            state.withLock { $0.discards += 1 }
            try? FileManager.default.removeItem(at: directory)
        }

        /// Lets every parked `makeAvailable` return, so nothing outlives the test.
        func release() {
            let parked = state.withLock { state in
                defer { state.parked = [] }
                return state.parked
            }
            for continuation in parked {
                continuation.resume()
            }
        }
    }

    /// A path nothing is at, for a pack that never supplies files.
    private static var noDirectory: URL {
        URL.temporaryDirectory.appending(path: "issa-ask-no-pack-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// Waits, for at most a few seconds, for something that happens off the
    /// test's own task. Returns whether it did.
    private static func eventually(_ condition: @Sendable () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("a pack that supplies the files installs the model with no download, then is dropped")
    func packInstallsWithoutDownloading() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        bench.serveNoDownload()
        let pack = FakePack(
            .supplies(["config.json": bench.config, "text/weights.bin": bench.weights]),
            directory: bench.packDir,
        )
        let model = bench.model(pack: pack)
        let reported = Mutex<[Double]>([])

        try await model.downloadModel { fraction in reported.withLock { $0.append(fraction) } }

        #expect(model.isInstalledOnDisk())
        #expect(MockDownloadURLProtocol.requests.isEmpty)
        #expect(bench.installedBytes("config.json") == bench.config)
        #expect(bench.installedBytes("text/weights.bin") == bench.weights)
        // The figure only ever goes up, and ends at 1.
        let progress = reported.withLock { $0 }
        #expect(progress.last == 1.0)
        #expect(progress == progress.sorted())
        // The model stands on its own once the store's copy has gone.
        #expect(await Self.eventually { pack.discards == 1 })
        #expect(await Self.eventually {
            !FileManager.default.fileExists(atPath: bench.pendingMarker.path(percentEncoded: false))
        })
        #expect(model.isInstalledOnDisk())
        #expect(bench.installedBytes("text/weights.bin") == bench.weights)
    }

    @Test("a store with no pack falls back to the download")
    func missingPackFallsBack() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        bench.serveGoodDownload()
        let pack = FakePack(.unavailable, directory: bench.packDir)
        let model = bench.model(pack: pack)

        try await model.downloadModel()

        #expect(model.isInstalledOnDisk())
        #expect(pack.asked == 1)
        #expect(MockDownloadURLProtocol.requests.count == 2)
        #expect(bench.installedBytes("config.json") == bench.config)
        #expect(await Self.eventually { pack.discards == 1 })
    }

    @Test(
        "a pack that goes quiet, and ignores being cancelled, falls back to the download",
        arguments: [nil, 0.3] as [Double?],
    )
    func quietPackFallsBack(progressBeforeQuiet: Double?) async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        bench.serveGoodDownload()
        let pack = FakePack(.goesQuiet(after: progressBeforeQuiet), directory: bench.packDir)
        defer { pack.release() }
        let model = bench.model(pack: pack, stallTimeout: .milliseconds(200))

        // Returns at all: the pack never does.
        try await model.downloadModel()

        #expect(model.isInstalledOnDisk())
        #expect(MockDownloadURLProtocol.requests.count == 2)
        #expect(bench.installedBytes("text/weights.bin") == bench.weights)
        #expect(await Self.eventually { pack.discards == 1 })
    }

    @Test("wrong bytes from the pack are refused, and the download's right ones installed")
    func wrongPackBytesFallBack() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        bench.serveGoodDownload()
        // The same size as the real file, so only the SHA-256 can tell.
        let tampered = Data(repeating: 0x43, count: bench.weights.count)
        let pack = FakePack(
            .supplies(["config.json": bench.config, "text/weights.bin": tampered]),
            directory: bench.packDir,
        )
        let model = bench.model(pack: pack)

        try await model.downloadModel()

        #expect(model.isInstalledOnDisk())
        #expect(bench.installedBytes("text/weights.bin") == bench.weights)
        #expect(bench.installedBytes("config.json") == bench.config)
        // Only the file the pack got wrong: the one that passed its check stayed.
        #expect(MockDownloadURLProtocol.requests == [bench.weightsURL])
        #expect(await Self.eventually { pack.discards == 1 })
    }

    @Test("wrong bytes from the pack and from the download install nothing")
    func wrongBytesEverywhereInstallNothing() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        let tampered = Data(repeating: 0x43, count: bench.weights.count)
        MockDownloadURLProtocol.register([
            bench.baseURL.appending(path: "config.json").absoluteString: .init(statusCode: 200, body: bench.config),
            bench.baseURL.appending(path: "weights-flat.bin").absoluteString: .init(statusCode: 200, body: tampered),
        ])
        let pack = FakePack(
            .supplies(["config.json": bench.config, "text/weights.bin": tampered]),
            directory: bench.packDir,
        )
        let model = bench.model(pack: pack)

        await #expect(throws: CoreMLEmbeddingModel.ModelError.checksumMismatch) {
            try await model.downloadModel()
        }
        #expect(!model.isInstalledOnDisk())
        #expect(!FileManager.default.fileExists(atPath: bench.modelDir.path(percentEncoded: false)))
        // Kept for the next attempt: the file that passed, and never the one that did not.
        #expect(bench.stagingFolders == [model.stagingDirectory.lastPathComponent])
        #expect(bench.stagedBytes("config.json", in: model) == bench.config)
        #expect(bench.stagedBytes("text/weights.bin", in: model) == nil)
    }

    // MARK: - A download that did not finish

    @Test("a download that failed is carried on from: the next attempt fetches only what had not been checked")
    func failedDownloadIsCarriedOnFrom() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        let model = bench.model(pack: FakePack(.unavailable, directory: bench.packDir))

        bench.serveHalfTheDownload()
        await #expect(throws: CoreMLEmbeddingModel.ModelError.downloadFailed(statusCode: 500)) {
            try await model.downloadModel()
        }
        #expect(!model.isInstalledOnDisk())
        #expect(bench.stagedBytes("config.json", in: model) == bench.config)

        bench.serveGoodDownload()
        let reported = Mutex<[Double]>([])
        try await model.downloadModel { fraction in reported.withLock { $0.append(fraction) } }

        #expect(model.isInstalledOnDisk())
        #expect(MockDownloadURLProtocol.requests == [bench.weightsURL])
        #expect(bench.installedBytes("config.json") == bench.config)
        #expect(bench.installedBytes("text/weights.bin") == bench.weights)
        #expect(bench.stagingFolders.isEmpty)
        let progress = reported.withLock { $0 }
        #expect(progress.last == 1.0)
        #expect(progress == progress.sorted())
    }

    @Test("a staged file that is no longer what the manifest says is fetched again")
    func damagedStagedFileIsFetchedAgain() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        let model = bench.model(pack: FakePack(.unavailable, directory: bench.packDir))

        bench.serveHalfTheDownload()
        await #expect(throws: CoreMLEmbeddingModel.ModelError.downloadFailed(statusCode: 500)) {
            try await model.downloadModel()
        }
        // The same size, so only the SHA-256 can tell.
        try Data(repeating: 0x21, count: bench.config.count)
            .write(to: model.stagingDirectory.appending(path: "config.json"))

        bench.serveGoodDownload()
        try await model.downloadModel()

        #expect(model.isInstalledOnDisk())
        #expect(MockDownloadURLProtocol.requests == [bench.configURL, bench.weightsURL])
        #expect(bench.installedBytes("config.json") == bench.config)
    }

    @Test("the reader's cancel leaves nothing staged, not even what an earlier failure had kept")
    func cancelClearsStaging() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        bench.serveHalfTheDownload()
        let failing = bench.model(pack: FakePack(.unavailable, directory: bench.packDir))
        await #expect(throws: CoreMLEmbeddingModel.ModelError.downloadFailed(statusCode: 500)) {
            try await failing.downloadModel()
        }
        #expect(bench.stagingFolders.count == 1)

        let pack = FakePack(.goesQuiet(after: 0.2), directory: bench.packDir)
        defer { pack.release() }
        let model = bench.model(pack: pack)
        let download = Task { try await model.downloadModel() }
        #expect(await Self.eventually { pack.asked == 1 })
        // Still there while the second attempt runs.
        #expect(bench.stagedBytes("config.json", in: model) == bench.config)
        download.cancel()
        await #expect(throws: CancellationError.self) {
            try await download.value
        }
        #expect(bench.stagingFolders.isEmpty)
    }

    @Test("a download the app started, stopped while the store's pack arrives, drops the pack and keeps what was checked")
    func automaticStopKeepsStaging() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        bench.serveHalfTheDownload()
        let failing = bench.model(pack: FakePack(.unavailable, directory: bench.packDir))
        await #expect(throws: CoreMLEmbeddingModel.ModelError.downloadFailed(statusCode: 500)) {
            try await failing.downloadModel(networks: .unmeteredOnly)
        }
        #expect(bench.stagedBytes("config.json", in: failing) == bench.config)

        // The app stops it when the network turns metered: the store's fetch,
        // which no unmetered-only request governs, is what has to stop.
        let pack = FakePack(.goesQuiet(after: 0.2), directory: bench.packDir)
        defer { pack.release() }
        let model = bench.model(pack: pack)
        let download = Task { try await model.downloadModel(networks: .unmeteredOnly) }
        #expect(await Self.eventually { pack.asked == 1 })
        download.cancel()
        await #expect(throws: CancellationError.self) {
            try await download.value
        }
        #expect(await Self.eventually { pack.discards == 1 }, "the store went on fetching")
        #expect(MockDownloadURLProtocol.requests == [bench.configURL, bench.weightsURL], "it fell back to the download")
        #expect(bench.stagedBytes("config.json", in: model) == bench.config, "the stop threw away what was checked")

        // Back on Wi-Fi it carries on from there.
        bench.serveGoodDownload()
        let resumed = bench.model(pack: FakePack(.unavailable, directory: bench.packDir))
        try await resumed.downloadModel(networks: .unmeteredOnly)
        #expect(resumed.isInstalledOnDisk())
        #expect(MockDownloadURLProtocol.requests == [bench.weightsURL])
        #expect(bench.stagingFolders.isEmpty)
    }

    @Test("staging no attempt will carry on from is swept; this manifest's recent one is kept")
    func sweepKeepsOnlyRecentStagingForThisManifest() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        let model = bench.model(pack: FakePack(.unavailable, directory: bench.packDir))
        let ours = model.stagingDirectory.lastPathComponent

        // One folder per attempt, as earlier builds made them, and one for a
        // manifest with other digests.
        let perAttempt = try bench.seedFolder("test-model.downloading-\(UUID().uuidString)")
        let otherManifest = try bench.seedFolder("test-model.downloading-0123456789abcdef")
        let recent = try bench.seedFolder(ours, lastTouched: Date().addingTimeInterval(-6 * 24 * 60 * 60))
        #expect(ours != otherManifest.lastPathComponent)

        model.sweepIncompleteDownloads()
        #expect(!bench.exists(perAttempt))
        #expect(!bench.exists(otherManifest))
        #expect(bench.exists(recent))

        // A launch keeps it too.
        await model.reconcileStorage()
        #expect(bench.exists(recent))

        // More than a week since the last attempt: nobody is coming back for it.
        try bench.seedFolder(ours, lastTouched: Date().addingTimeInterval(-8 * 24 * 60 * 60))
        model.sweepIncompleteDownloads()
        #expect(!bench.exists(recent))
        #expect(bench.stagingFolders.isEmpty)
    }

    @Test("an attempt starts the week again, and removing the model removes what was staged")
    func attemptRenewsStagingAndRemoveClearsIt() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        let model = bench.model(pack: FakePack(.unavailable, directory: bench.packDir))

        // Six days old when the next attempt begins, which fails in its turn.
        try bench.seedFolder(
            model.stagingDirectory.lastPathComponent, lastTouched: Date().addingTimeInterval(-6 * 24 * 60 * 60),
        )
        bench.serveHalfTheDownload()
        await #expect(throws: CoreMLEmbeddingModel.ModelError.downloadFailed(statusCode: 500)) {
            try await model.downloadModel()
        }
        let touched = try #require(
            try FileManager.default.attributesOfItem(
                atPath: model.stagingDirectory.path(percentEncoded: false),
            )[.modificationDate] as? Date,
        )
        #expect(Date().timeIntervalSince(touched) < 60)
        // What the earlier attempt left under the file's name was not the file.
        #expect(MockDownloadURLProtocol.requests == [bench.configURL, bench.weightsURL])
        #expect(bench.stagedBytes("config.json", in: model) == bench.config)

        await model.removeModel()
        #expect(bench.stagingFolders.isEmpty)
    }

    @Test("cancelling while the pack is being fetched stops there: no download, nothing left behind")
    func cancelDuringPackDoesNotFallBack() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        bench.serveGoodDownload()
        let pack = FakePack(.goesQuiet(after: 0.2), directory: bench.packDir)
        defer { pack.release() }
        let model = bench.model(pack: pack)

        let download = Task { try await model.downloadModel() }
        #expect(await Self.eventually { pack.asked == 1 })
        download.cancel()
        await #expect(throws: CancellationError.self) {
            try await download.value
        }

        #expect(MockDownloadURLProtocol.requests.isEmpty)
        #expect(!model.isInstalledOnDisk())
        #expect(bench.stagingFolders.isEmpty)
        #expect(await Self.eventually { pack.discards == 1 })
    }

    @Test("a launch drops a pack an earlier run left on the device")
    func launchDropsPendingPack() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        let pack = FakePack(.unavailable, directory: bench.packDir)
        let model = bench.model(pack: pack)

        // Nothing pending: the store is never touched.
        await model.reconcileStorage()
        try await Task.sleep(for: .milliseconds(50))
        #expect(pack.discards == 0)

        try Data().write(to: bench.pendingMarker)
        await model.reconcileStorage()
        #expect(await Self.eventually { pack.discards == 1 })
        #expect(await Self.eventually {
            !FileManager.default.fileExists(atPath: bench.pendingMarker.path(percentEncoded: false))
        })
    }

    @Test("a folder with the right sizes but no marker is another build's model, and is removed")
    func olderBuildsFolderIsRemoved() async throws {
        let bench = try PackBench()
        defer { bench.cleanUp() }
        bench.serveGoodDownload()
        let model = bench.model(pack: FakePack(.unavailable, directory: bench.packDir))

        // What an earlier build left: every file at its size, digests unknown.
        let text = bench.modelDir.appending(path: "text", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: text, withIntermediateDirectories: true)
        try bench.config.write(to: bench.modelDir.appending(path: "config.json"))
        try Data(repeating: 0x43, count: bench.weights.count).write(to: text.appending(path: "weights.bin"))

        #expect(!model.isInstalledOnDisk())
        #expect(model.removeStaleInstall())
        #expect(!FileManager.default.fileExists(atPath: bench.modelDir.path(percentEncoded: false)))
        #expect(!model.removeStaleInstall())

        // This build's own model is kept.
        try await model.downloadModel()
        #expect(model.isInstalledOnDisk())
        #expect(!model.removeStaleInstall())
        await model.reconcileStorage()
        #expect(model.isInstalledOnDisk())
    }

    @Test("the pins, the release tag and the pack ID are the ones recorded in Models/")
    func pinsMatchTheRecord() throws {
        // Packages/IssaAsk/Tests/<this file> is four levels below the repository.
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let record = repository.appending(path: "Models/\(CoreMLEmbeddingModel.defaultModelID)")

        let rows = try String(contentsOf: record.appending(path: "MANIFEST.tsv"), encoding: .utf8)
            .split(separator: "\n").dropFirst().map { $0.split(separator: "\t").map(String.init) }
        let recorded = try rows.map { row in
            try #require(row.count == 4)
            return CoreMLEmbeddingModel.ManifestFile(
                relativePath: row[0], remotePath: row[1], sizeBytes: try #require(Int64(row[2])), sha256: row[3],
            )
        }
        #expect(recorded == CoreMLEmbeddingModel.textManifest)
        #expect(CoreMLEmbeddingModel.totalDownloadBytes == 306_665_684)

        // The asset pack is packaged from this manifest, under the release's name.
        let pack = try JSONSerialization.jsonObject(
            with: Data(contentsOf: record.appending(path: "Manifest.json")),
        ) as? [String: Any]
        #expect(pack?["assetPackID"] as? String == CoreMLEmbeddingModel.assetPackID)
        #expect(CoreMLEmbeddingModel.assetPackID == CoreMLEmbeddingModel.releaseTag)
        #expect(CoreMLEmbeddingModel.defaultBaseURL.absoluteString
            == "https://github.com/benjamin-issa/issa-reader/releases/download/\(CoreMLEmbeddingModel.releaseTag)/")
    }

    // MARK: - StallGuard

    @Test("StallGuard hands back a result, and a failure, as they come")
    func stallGuardPassesThrough() async throws {
        let value = try await StallGuard.run(timeout: .seconds(30)) { _ in 7 }
        #expect(value == 7)
        await #expect(throws: FakePack.Unavailable.self) {
            try await StallGuard.run(timeout: .seconds(30)) { _ in throw FakePack.Unavailable() }
        }
    }

    @Test("StallGuard gives up on work that goes quiet, without waiting for it to stop")
    func stallGuardGivesUp() async throws {
        let pack = FakePack(.goesQuiet(after: nil), directory: Self.noDirectory)
        defer { pack.release() }
        await #expect(throws: StallGuard.Stalled.self) {
            try await StallGuard.run(timeout: .milliseconds(150)) { _ in
                try await pack.makeAvailable { _ in }
            }
        }
    }

    @Test("StallGuard lets slow work run for as long as it keeps reporting")
    func stallGuardHonoursHeartbeats() async throws {
        // A second and a half of work against a one-second limit.
        let beats = try await StallGuard.run(timeout: .seconds(1)) { heartbeat in
            var count = 0
            for _ in 0..<15 {
                try await Task.sleep(for: .milliseconds(100))
                heartbeat()
                count += 1
            }
            return count
        }
        #expect(beats == 15)
    }

    @Test("StallGuard releases a cancelled caller at once")
    func stallGuardCancels() async throws {
        let pack = FakePack(.goesQuiet(after: nil), directory: Self.noDirectory)
        defer { pack.release() }
        let waiting = Task {
            try await StallGuard.run(timeout: .seconds(30)) { _ in
                try await pack.makeAvailable { _ in }
            }
        }
        #expect(await Self.eventually { pack.asked == 1 })
        waiting.cancel()
        await #expect(throws: CancellationError.self) {
            try await waiting.value
        }
    }

    @Test("StallGuard does not count time the app was not running as silence")
    func stallGuardForgivesTimeAway() async throws {
        // Only a wait that came back a whole tick or more late is time away.
        #expect(StallGuard.timeAway(waitTook: .seconds(61), tick: .seconds(1)) == .seconds(60))
        #expect(StallGuard.timeAway(waitTook: .milliseconds(1_900), tick: .seconds(1)) == .zero)
        #expect(StallGuard.timeAway(waitTook: .seconds(1), tick: .seconds(1)) == .zero)

        // A watchdog whose every look comes back 600 ms late, as one does when
        // the app was suspended meanwhile: longer than the whole 400 ms limit,
        // and none of it the operation's silence. The work sends no heartbeat,
        // and ends once the watchdog has gone back to waiting a second time,
        // which it does only if its first look did not find a stall.
        let (waits, watchdog) = AsyncStream<Void>.makeStream()
        let finished = try await StallGuard.run(
            timeout: .milliseconds(400),
            sleep: { tick in
                watchdog.yield()
                try? await Task.sleep(for: tick + .milliseconds(600))
            },
        ) { _ in
            var seen = 0
            for await _ in waits {
                seen += 1
                if seen == 2 { return true }
            }
            return false
        }
        #expect(finished)

        // Silence while the app is running is still a stall.
        let pack = FakePack(.goesQuiet(after: nil), directory: Self.noDirectory)
        defer { pack.release() }
        await #expect(throws: StallGuard.Stalled.self) {
            try await StallGuard.run(
                timeout: .milliseconds(400),
                sleep: { tick in try? await Task.sleep(for: tick) },
            ) { _ in
                try await pack.makeAvailable { _ in }
            }
        }
    }

    // MARK: - Unloaded while loading

    /// A model folder that passes `isInstalledOnDisk()` and holds a tokeniser
    /// large enough to take a moment to parse, so an unload can land while it
    /// is loading. Nothing else of a model is there.
    private static func modelWithSlowTokenizer(in root: URL) throws -> CoreMLEmbeddingModel {
        var entries: [String] = [
            "\"<pad>\": 0", "\"<eos>\": 1", "\"<bos>\": 2", "\"<unk>\": 3", "\"<mask>\": 4",
        ]
        let hex = Array("0123456789ABCDEF")
        for byte in 0..<256 {
            entries.append("\"<0x\(hex[byte >> 4])\(hex[byte & 0x0F])>\": \(238 + byte)")
        }
        for filler in 0..<400_000 {
            entries.append("\"filler\(filler)\": \(1_000 + filler)")
        }
        let json = "{\"added_tokens\": [], \"model\": {\"type\": \"BPE\", "
            + "\"vocab\": {\(entries.joined(separator: ", "))}, \"merges\": []}}"
        let tokenizer = Data(json.utf8)

        let modelDir = root.appending(path: "test-model", directoryHint: .isDirectory)
        let text = modelDir.appending(path: "text", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: text, withIntermediateDirectories: true)
        try tokenizer.write(to: text.appending(path: "tokenizer.json"))
        let model = CoreMLEmbeddingModel(
            modelDirectory: modelDir,
            modelID: "test-model",
            manifest: [.init(
                relativePath: "text/tokenizer.json", sizeBytes: Int64(tokenizer.count), sha256: sha256Hex(tokenizer),
            )],
        )
        try Data().write(to: modelDir.appending(path: model.installMarkerName))
        #expect(model.isInstalledOnDisk())
        return model
    }

    /// Asks the model to embed while it is unloaded every few milliseconds,
    /// and says how the asking ended once an unload has landed while the
    /// model was loading.
    ///
    /// On a busy machine none may: the tokeniser then finishes loading and it
    /// is the weights, which are not there, that fail, with a file error.
    /// That attempt tested nothing, and is made again.
    private static func embedWhileUnloading(
        _ model: CoreMLEmbeddingModel, callerCancelled: Bool,
    ) async -> Result<[[Float]], any Error> {
        var result: Result<[[Float]], any Error> = .success([])
        for _ in 0..<20 {
            let asking = Task { try await model.embed(["Where is Alice?"], mode: .query) }
            if callerCancelled { asking.cancel() }
            let unloading = Task {
                while !Task.isCancelled {
                    await model.unloadAll()
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
            result = await asking.result
            unloading.cancel()
            await unloading.value
            guard case let .failure(error) = result, error is CocoaError else { break }
            await model.unloadAll()
        }
        return result
    }

    @Test("a model unloaded while it loads fails the question as a model, not as the reader's cancel")
    func unloadWhileLoadingIsNotACancel() async throws {
        let root = try AskFixture.temporaryDirectory()
        defer { AskFixture.remove(root) }
        let model = try Self.modelWithSlowTokenizer(in: root)

        // The caller is not cancelled: what it hears has to be something the
        // retriever falls back from, which `CancellationError` is not.
        let result = await Self.embedWhileUnloading(model, callerCancelled: false)
        #expect(throws: CoreMLEmbeddingModel.ModelError.inferenceFailed) { try result.get() }
    }

    @Test("a caller that was itself cancelled still hears a cancel when the model is unloaded under it")
    func unloadWhileLoadingKeepsACancelledCallersCancel() async throws {
        let root = try AskFixture.temporaryDirectory()
        defer { AskFixture.remove(root) }
        let model = try Self.modelWithSlowTokenizer(in: root)

        let result = await Self.embedWhileUnloading(model, callerCancelled: true)
        #expect(throws: CancellationError.self) { try result.get() }
    }
    #endif
}

#if canImport(CoreML) && !os(tvOS)
@Suite("CoreMLLiveTests", .serialized)
struct CoreMLLiveTests {
    @Test(
        "live CoreML Neural Engine download and inference",
        .enabled(if: ProcessInfo.processInfo.environment["ISSA_COREML_LIVE_TEST"] == "1"),
    )
    func liveANEInference() async throws {
        let dir = ProcessInfo.processInfo.environment["ISSA_COREML_MODEL_DIR"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory.appending(path: "issa-eg2-coreml-live", directoryHint: .isDirectory)
        let model = CoreMLEmbeddingModel(modelDirectory: dir)
        if !model.isInstalledOnDisk() {
            try await model.downloadModel()
        }
        #expect(model.isInstalledOnDisk())

        let queryVectors = try await model.embed(
            ["Where was Mollie hiding during the battle?"],
            mode: .query,
        )
        let docVectors = try await model.embed(
            [
                "Mollie was missing after the Battle of the Cowshed, and she was found hiding in her stall with her head buried among the hay in the manger.",
                "Snowball studied an old book of Julius Caesar's campaigns which he had found in the farmhouse and planned the defensive operations.",
            ],
            mode: .document,
        )
        #expect(queryVectors.count == 1)
        #expect(docVectors.count == 2)
        #expect(queryVectors[0].count == 768)

        let relevant = EmbeddingMath.cosine(queryVectors[0], docVectors[0])
        let unrelated = EmbeddingMath.cosine(queryVectors[0], docVectors[1])
        #expect(relevant > unrelated + 0.1)
        #expect(relevant > 0.4)
        await model.unloadAll()
    }
}
#endif
