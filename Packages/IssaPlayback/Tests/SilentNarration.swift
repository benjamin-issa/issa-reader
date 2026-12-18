import AVFoundation
import Foundation
import IssaEPUB
import Testing

@testable import IssaPlayback

/// Narration with nothing in it, in the shape real narration has.
///
/// `SilentAudio` is one long file of eight-bit PCM, for suites about the
/// clock. These are the files a read-along is made of: AAC in an MPEG-4
/// file, 22.05 kHz, stereo, about 64 kbps — the shape `afinfo` reports for a
/// file of an aligned book, read rather than assumed — so that what crosses
/// from one file to the next in a test goes through the decoder a listener's
/// book goes through. Encoded from silence: a suite that plays them through a
/// real engine makes no sound.
enum SilentNarration {
    static let sampleRate = 22_050.0
    static let bitRate = 64_000

    /// A directory of the test's own, for it to remove.
    static func directory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-silent-narration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// One file of silence, `seconds` long.
    static func file(seconds: TimeInterval, named name: String, in directory: URL) throws -> URL {
        let url = directory.appending(path: name)
        // In a scope of its own: the file is finished when the writer goes.
        do {
            let writer = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: bitRate,
            ])
            let format = writer.processingFormat
            let frames = AVAudioFrameCount(seconds * format.sampleRate)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            // A new buffer is not promised to be silence.
            for channel in 0 ..< Int(format.channelCount) {
                if let samples = buffer.floatChannelData?[channel] {
                    samples.update(repeating: 0, count: Int(frames))
                }
            }
            try writer.write(from: buffer)
        }
        return url
    }

    /// A read-along over `count` files of silence: one sentence and one
    /// chapter to a file, each file begun at its first second, as narration
    /// files are. The file names are the test's own, so its lines in the log
    /// can be told from every other test's.
    @MainActor
    static func book(
        files count: Int, seconds: TimeInterval, player: AudioPlayer = AudioPlayer(),
    ) throws -> (subject: ReadalongCoordinator, timeline: SMILTimeline, directory: URL, hrefs: [String]) {
        let directory = try directory()
        let run = UUID().uuidString.prefix(8)
        var files: [String: URL] = [:]
        var entries: [SMILEntry] = []
        var hrefs: [String] = []
        for index in 0 ..< count {
            let name = "narration-\(run)-\(index).m4a"
            let href = "OEBPS/Audio/\(name)"
            files[href] = try file(seconds: seconds, named: name, in: directory)
            hrefs.append(href)
            entries.append(SMILEntry(
                fragmentID: "s\(index)", textHref: "OEBPS/chapter\(index).xhtml", audioHref: href,
                start: 0, end: seconds, cumulativeEnd: seconds * Double(index + 1)))
        }
        let timeline = SMILTimeline(entries: entries)
        let subject = ReadalongCoordinator(timeline: timeline, audioFiles: files, player: player)
        return (subject, timeline, directory, hrefs)
    }
}
