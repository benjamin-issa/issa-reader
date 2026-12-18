import Foundation
import IssaCore
import IssaEPUB

/// "Play on iPhone": carrying a book from the wrist to the phone.
///
/// The Watch stops and saves its place first, then tells the iPhone the book
/// and the place. What the wearer is told afterwards depends on what the
/// iPhone was able to do, and the iPhone says which: an app launched by a
/// message from a Watch may or may not be allowed to start sound, and the
/// design is right either way.
public enum WatchHandoff {
    /// What the next screen says.
    public enum Outcome: Equatable, Sendable {
        /// "Playing on iPhone": the iPhone answered that the book is playing.
        case playing
        /// "Ready on iPhone": it answered that the book is open at the place
        /// and waiting for a press, or it could not be reached and the
        /// request was left for it.
        case ready
    }

    /// The message: the book, the place on the book's own clock, the exact
    /// sentence, and the timestamp of the position the Watch saved as it
    /// stopped.
    public static func payload(bookID: String, sample: PlaceSample, timestamp: Double) -> Handoff {
        Handoff(
            bookID: bookID, bookTime: sample.bookTime, anchor: sample.anchor, timestamp: timestamp)
    }

    /// Sends it, and leaves it for later when nobody answers.
    ///
    /// "Playing" is said only on the iPhone's own word. Anything else is
    /// "ready": an iPhone out of reach is handed the same request by the
    /// channel that waits for it, and has the book ready when it is next
    /// picked up.
    public static func send(_ handoff: Handoff, over link: any WatchLinkPort) async -> Outcome {
        do {
            switch try await link.handOff(handoff) {
            case .playing: return .playing
            case .ready: return .ready
            }
        } catch {
            IssaLog.info("iPhone not reached for a hand-off; left ready", ["book": handoff.bookID])
            await link.queue(.handoffReady(handoff))
            return .ready
        }
    }

    public static func heading(for outcome: Outcome) -> String {
        switch outcome {
        case .playing: WatchPlayerText.playingOnPhone
        case .ready: WatchPlayerText.readyOnPhone
        }
    }
}

/// A bookmark made on the Watch.
///
/// The same `Annotation` the iPhone makes, so a bookmark is one shape on the
/// Watch, on the link and in the iPhone's list. The Watch shows no text, so
/// it has none to quote: the excerpt is empty, and the place is said the way
/// a listening place is, as a chunk, a fraction of it and a fraction of the
/// book on the audio's clock. Where the overlay names the sentence being
/// spoken, its identifier rides along as the locator's fragment, which is
/// what lets the iPhone land the mark on that sentence's page.
public enum WatchBookmark {
    public static func annotation(
        bookID: String, sample: PlaceSample, timeline: SMILTimeline?,
        id: String = UUID().uuidString, now: Date = Date(),
    ) -> Annotation {
        var locator = sample.locator
        if let entry = timeline?.entry(inFile: sample.anchor.audioHref, at: sample.anchor.offset) {
            // The sentence: its own fragment in a book aligned by the
            // sentence, which is every book a server aligned, and the
            // sentence a word belongs to in one aligned word by word.
            locator.locations?.fragments = [entry.sentenceID ?? entry.fragmentID]
        }
        return Annotation(
            id: id, bookUUID: bookID, kind: .bookmark, locator: locator, excerpt: "",
            chapterTitle: sample.chapterTitle, createdAt: now, updatedAt: now)
    }

    /// Keeps the bookmark and leaves it for the iPhone.
    ///
    /// In the Watch's own catalogue where it has one, so the mark survives a
    /// transfer that is never delivered; and on the channel that waits for
    /// the iPhone either way. A second delivery of the same mark is the same
    /// mark: it is known by its identifier on both devices.
    ///
    /// With the library and account it was made under, signed in or not, so
    /// an iPhone signed out, or signed in as somebody else, keeps it for that
    /// account rather than losing it or giving it to another.
    public static func add(_ annotation: Annotation, ports: WatchPlayerPorts) async {
        if let library = await ports.sync.library() {
            do {
                try await library.store.save(annotation)
            } catch {
                IssaLog.failure("keep a Watch bookmark", error, ["book": annotation.bookUUID])
            }
        }
        await ports.link.queue(.bookmarkAdd(annotation, owner: await ports.sync.bookmarkOwner()))
    }
}
