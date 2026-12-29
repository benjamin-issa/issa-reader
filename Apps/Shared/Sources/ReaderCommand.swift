import Foundation
import Observation

/// A menu command aimed at whichever reader window is frontmost.
///
/// Posted rather than called: on the Mac several books can be open at once, and
/// a menu item has no idea which one the reader means. Each reader window
/// listens only while it is the active scene, so the frontmost book answers and
/// the others ignore it.
enum ReaderCommand: String, Sendable {
    case find
    case contents
    case marks
    /// Where the reader has been in this book, and the way back.
    case history
    case bookmark
    case nextPage
    case previousPage
    /// Type size, face and theme for this book.
    case typography
    /// The full player — the scrubber, the rate and the sleep timer. The phone
    /// swipes up on the footer strip to reach it; the Mac has no swipe, so the
    /// menu is its route.
    case player
    /// This book's level, one step at a time. Aimed like the rest: only the key
    /// window answers, so ⌘⌥↑ in the Now Playing panel and ⌘⌥↑ in a reader
    /// window both trim the book that window is about.
    case volumeUp
    case volumeDown
    /// A question about the book in front. Aimed for the same reason the level
    /// is: the answer is bounded by one book's reading position, and the menu
    /// has no idea which book the reader means.
    case ask
    /// Ask by voice: opens Ask and begins on-device speech capture.
    case askByVoice
    /// Playback › Play with no player yet: the narrated book in front starts
    /// its narration, as its page's play button would (`KeyReaderNarration`).
    case playPause
    /// Playback › Stop Narration: clears the highlight the voice left, so the
    /// next Play starts on the page the reader is on. Aimed like Play, at the
    /// key reader, since a marker belongs to one book's window.
    case stopNarration
    /// Playback › Download Read-Along, Cancel Download or Switch to Read-Along:
    /// whichever the book in front offers while its ebook is open
    /// (`KeyReaderReadAlong`). The toolbar's item does the same.
    case readAlong

    var notification: Notification.Name { Notification.Name("issa.reader.\(rawValue)") }

    func post() {
        NotificationCenter.default.post(name: notification, object: nil)
    }
}

/// Which reader window is in front with narration to play, for Playback ›
/// Play.
///
/// The menu item acted on `NowPlayingController.coordinator`, which exists only
/// once narration has been started — so in a narrated book's window, before
/// the first press of the page's play button, Play was greyed out (F10). The
/// key reader says here that it can answer, and the menu asks it to.
@MainActor
@Observable
final class KeyReaderNarration {
    static let shared = KeyReaderNarration()

    /// The reader window that is key and narrated, by a token of its own.
    private(set) var owner: UUID?

    /// Whether that window's book has a sentence marked by narration, which is
    /// what Playback › Stop Narration has to clear.
    private var ownerHasMarker = false

    var narratedReaderIsKey: Bool { owner != nil }

    /// Whether Stop Narration has anything to do: the key reader is narrated
    /// and narration has left a mark on it.
    var keyReaderHasMarker: Bool { owner != nil && ownerHasMarker }

    /// A reader window's state: whether it is key, whether its book has
    /// narration, and whether narration has left a mark on it. Windows report
    /// in any order — the one losing the key can speak after the one gaining
    /// it — so one only ever clears itself.
    func update(token: UUID, isKey: Bool, isNarrated: Bool, hasMarker: Bool = false) {
        if isKey, isNarrated {
            owner = token
            ownerHasMarker = hasMarker
        } else if owner == token {
            owner = nil
            ownerHasMarker = false
        }
    }

    /// The window has closed.
    func left(_ token: UUID) {
        if owner == token {
            owner = nil
            ownerHasMarker = false
        }
    }

    /// Play is offered with a player to toggle, or a narrated reader in front
    /// to start.
    static func playEnabled(hasCoordinator: Bool, narratedReaderIsKey: Bool) -> Bool {
        hasCoordinator || narratedReaderIsKey
    }
}

/// What the reader window in front offers about its book's read-along, for
/// the Playback menu's item.
///
/// The item's words change with the offer — Download Read-Along, Cancel
/// Download, Switch to Read-Along — and a `Commands` body cannot see a
/// window's model, so the key reader says them here, as it says whether it
/// has narration to play (`KeyReaderNarration`).
@MainActor
@Observable
final class KeyReaderReadAlong {
    static let shared = KeyReaderReadAlong()

    /// The reader window that is key and has an offer, by a token of its own.
    private(set) var owner: UUID?

    /// The item's title, or nil with nothing on offer: the book in front is
    /// open as its read-along, has none, or is not a reader at all.
    private(set) var title: String?

    /// What the item reads with nothing on offer, greyed out.
    static let idleTitle = "Download Read-Along"

    /// A reader window's state. Windows report in any order — the one losing
    /// the key can speak after the one gaining it — so one only ever clears
    /// itself.
    func update(token: UUID, isKey: Bool, title offered: String?) {
        if isKey, let offered {
            owner = token
            title = offered
        } else if owner == token {
            owner = nil
            title = nil
        }
    }

    /// The window has closed.
    func left(_ token: UUID) {
        if owner == token {
            owner = nil
            title = nil
        }
    }
}
