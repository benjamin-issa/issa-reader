#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore
import IssaPlayback

/// A book in the player, for the tests of the player's own controls
/// (`PlayerMenuTests`).
///
/// `-IssaUITestFixturePlayer playing` puts the fixture's first book in the mini
/// player: an hour and forty minutes of silence in two chapters, in the real
/// engine, with the player's clock at the rate a read-along runs it. That rate
/// is the point. A read-along moves the player's numbers five times a second,
/// and a control that is redrawn with them can lose the finger that is on it.
/// `paused` is the same book standing still.
///
/// The silence is written when it is asked for: a sound file in the app's
/// resources would ship in Release (`FixtureLibrary`).
///
/// Debug only, and gated the way `UITestFixture` is.
enum PlayerFixture {
    static let argument = "-IssaUITestFixturePlayer"

    /// Neither half, three quarters nor a whole hour, so that no time the
    /// player shows for the chapter can be taken for a sleep timer's.
    private static let chapterSeconds = 50 * 60

    @MainActor
    static func startIfRequested(in app: AppModel) {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: argument), arguments.indices.contains(flag + 1) else { return }
        let plays = arguments[flag + 1] == "playing"
        Task {
            // The player is told of at launch, and the book comes with the
            // stub's catalogue.
            var found: (book: Book, player: NowPlayingController)?
            while found == nil {
                try? await Task.sleep(for: .milliseconds(20))
                if let player = app.nowPlayingController,
                   let book = app.books.first(where: { $0.uuid == FixtureLibrary.readalongUUID }) {
                    found = (book, player)
                }
            }
            guard let found, let file = silence() else { return }
            let hrefs = ["one.wav", "two.wav"]
            let coordinator = AudiobookCoordinator(
                manifest: AudiobookManifest(
                    metadata: .init(title: ["und": found.book.title]),
                    readingOrder: hrefs.map {
                        .init(href: $0, type: "audio/wav", duration: Double(chapterSeconds))
                    }),
                source: .files(Dictionary(uniqueKeysWithValues: hrefs.map { ($0, file) })))
            app.installListening(coordinator, book: found.book, reading: .audiobook)
            found.player.attach(coordinator: coordinator, book: found.book)
            await coordinator.start()
            if !plays { coordinator.player.pause() }
            coordinator.player.setHighFrequencyUpdates(true)
        }
    }

    /// A WAV of nothing: unsigned eight-bit mono, two thousand samples a second.
    private static func silence() -> URL? {
        let rate = 2_000, samples = chapterSeconds * rate
        var data = Data()
        func word(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func half(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8))
        word(36 + samples)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        word(16) // the format's own length
        half(1) // PCM
        half(1) // mono
        word(rate)
        word(rate) // bytes a second
        half(1) // bytes a frame
        half(8) // bits a sample
        data.append(contentsOf: Array("data".utf8))
        word(samples)
        data.append(Data(repeating: 0x80, count: samples))
        let url = FileManager.default.temporaryDirectory.appending(path: "issa-player-fixture.wav")
        do { try data.write(to: url, options: .atomic) } catch { return nil }
        return url
    }
}
#endif
