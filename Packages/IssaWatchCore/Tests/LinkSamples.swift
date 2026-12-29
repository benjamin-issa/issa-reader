import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// One of every payload the link carries, with every optional part filled in,
/// and beside it the barest form each can take.
///
/// The codec tests round-trip these, and the fixture tests hold the property
/// lists a 1.11.0 build wrote for the full ones (`Fixtures/link-v1`), so a
/// later version is shown the bytes an older one will send it.
enum LinkSamples {
    /// A token no real server issued, and unlike any other text here: the
    /// tests look for it everywhere it must not be.
    static let token = "sample-token-7f3a9c"
    static let server = "https://library.example.com"
    static let user = "reader"
    /// Milliseconds since 1970, as a position's timestamp is.
    static let timestamp: Double = 1_796_500_000_123

    static var settings: WatchSettings {
        var settings = WatchSettings()
        settings.set(\.playbackSpeed, to: 1.5, at: Date(timeIntervalSince1970: 1_796_400_000), on: .watch)
        settings.set(\.speakerPolicy, to: .never, at: Date(timeIntervalSince1970: 1_796_400_100), on: .phone)
        settings.set(\.clearFinished, to: false, at: Date(timeIntervalSince1970: 1_796_400_200), on: .watch)
        settings.set(\.keepAtMostBytes, to: 4_000_000_000, at: Date(timeIntervalSince1970: 1_796_400_300), on: .phone)
        settings.set(\.doubleTap, to: .bookmark, at: Date(timeIntervalSince1970: 1_796_400_400), on: .watch)
        settings.set(\.keepCurrentBook, to: true, at: Date(timeIntervalSince1970: 1_796_400_500), on: .phone)
        return settings
    }

    static let grant = AuthGrant(server: server, token: token, user: user)

    static var phoneContext: PhoneContext {
        PhoneContext(
            auth: grant.status(epoch: 7),
            settings: settings,
            desired: DesiredBooks(
                revision: 12, books: ["book-time-machine", "book-dracula"], keepCurrent: true,
                current: "book-dracula"),
            writes: PositionWrites(["book-dracula": timestamp, "book-time-machine": 1_796_499_000_000]))
    }

    /// The iPhone's context while a book plays on it, said ten minutes
    /// before the rig's clock. Written from 1.11.0 (80) on; the builds
    /// before never said, and `phoneContext` is theirs.
    static var phoneContextNowPlaying: PhoneContext {
        var context = phoneContext
        context.nowPlaying = PhoneNowPlaying(bookID: "book-time-machine", title: "The Time Machine", at: 1_796_499_400)
        return context
    }

    /// The iPhone's context once a book has been added: each book named
    /// with the revision it was added at, Dracula added again since the
    /// Watch let it go. Written from 1.11.0 (80) on; the builds before never
    /// said, and `phoneContext` is theirs.
    static var phoneContextAdded: PhoneContext {
        var context = phoneContext
        context.desired?.added = ["book-time-machine": 9, "book-dracula": 12]
        return context
    }

    /// The iPhone's context once its sync history has been turned off and
    /// cleared. Written from 1.14.0 on; the builds before never said, and
    /// `phoneContext` is theirs.
    static var phoneContextHistory: PhoneContext {
        var context = phoneContext
        context.settings?.set(\.keepsHistory, to: false, at: Date(timeIntervalSince1970: 1_796_400_600), on: .phone)
        context.settings?.set(
            \.historyClearedAt, to: 1_796_400_700_000, at: Date(timeIntervalSince1970: 1_796_400_700), on: .phone)
        return context
    }

    static var watchStatus: WatchStatus {
        WatchStatus(
            signedIn: true,
            books: [
                WatchBookStatus(
                    id: "book-time-machine", title: "The Time Machine", bytes: 640_000_000,
                    state: .onWatch, fraction: 1),
                WatchBookStatus(
                    id: "book-dracula", title: "Dracula", bytes: 3_200_000_000,
                    state: .downloading, fraction: 0.42),
                WatchBookStatus(
                    id: "book-alice", title: "Alice’s Adventures in Wonderland", bytes: 210_000_000,
                    state: .waiting, fraction: 0),
            ],
            usedBytes: 1_500_000_000, freeBytes: 6_200_000_000)
    }

    /// A status as a 1.11.0 (80) Watch sends one while it is off Wi-Fi:
    /// its waiting book says so. Kept beside `watchStatus`, whose fixtures a
    /// 1.11.0 (79) Watch wrote with no such word.
    static var watchStatusOffWiFi: WatchStatus {
        WatchStatus(
            signedIn: true,
            books: [
                WatchBookStatus(
                    id: "book-time-machine", title: "The Time Machine", bytes: 640_000_000,
                    state: .onWatch, fraction: 1),
                WatchBookStatus(
                    id: "book-alice", title: "Alice’s Adventures in Wonderland", bytes: 210_000_000,
                    state: .waiting, fraction: 0, offWiFi: true),
            ],
            usedBytes: 640_000_000)
    }

    /// A status as a 1.11.0 (80) Watch sends one: how far it has acted on
    /// the iPhone's set. The Time Machine is on it; Dracula it fetched and
    /// has since let go. Kept beside `watchStatus`, whose fixtures a 1.11.0
    /// (79) Watch wrote with no such word.
    static var watchStatusActed: WatchStatus {
        WatchStatus(
            signedIn: true,
            books: [
                WatchBookStatus(
                    id: "book-time-machine", title: "The Time Machine", bytes: 640_000_000,
                    state: .onWatch, fraction: 1),
            ],
            usedBytes: 640_000_000,
            acted: .init(revision: 12, books: ["book-time-machine", "book-dracula"]))
    }

    static var watchContext: WatchContext {
        WatchContext(
            status: watchStatus,
            settings: settings,
            lastListen: LastListen(bookID: "book-time-machine", bookTime: 18_120.5, timestamp: timestamp),
            writes: PositionWrites(["book-time-machine": timestamp]))
    }

    static var handoff: Handoff {
        Handoff(
            bookID: "book-time-machine", bookTime: 18_120.5,
            anchor: AudioAnchor(audioHref: "Audio/00012.mp4", offset: 380.25, writtenAt: 1_796_500_000.123),
            timestamp: timestamp)
    }

    static var bookmark: Annotation {
        Annotation(
            id: "6F1B5E0C-0000-4000-8000-000000000015",
            bookUUID: "book-time-machine",
            kind: .bookmark,
            locator: ReadiumLocator(
                href: "OEBPS/chapter-15.xhtml", type: "application/xhtml+xml", title: "Chapter 15",
                locations: .init(progression: 0.25, totalProgression: 0.615)),
            excerpt: "",
            chapterTitle: "Chapter 15",
            createdAt: Date(timeIntervalSinceReferenceDate: 818_192_800.123456),
            updatedAt: Date(timeIntervalSinceReferenceDate: 818_192_800.123456))
    }

    /// The library and account a bookmark was made under, as a Watch from
    /// 1.12.1 (85) on says it: `BridgeRig`'s default sign-in.
    static var bookmarkOwner: BookmarkOwner {
        BookmarkOwner(server: server, account: "account-1")!
    }

    // MARK: - By channel

    /// Every payload that may rest on disk: the two contexts and each kind of
    /// transfer, by the name its fixture is filed under.
    static var resting: [(name: String, payload: any WatchLinkPayload)] {
        [
            ("phone-context", phoneContext),
            ("phone-context-now-playing", phoneContextNowPlaying),
            ("phone-context-added", phoneContextAdded),
            ("phone-context-history", phoneContextHistory),
            ("watch-context", watchContext),
            ("bookmark-add", WatchTransfer.bookmarkAdd(bookmark)),
            ("bookmark-add-owned", WatchTransfer.bookmarkAdd(bookmark, owner: bookmarkOwner)),
            ("handoff-ready", WatchTransfer.handoffReady(handoff)),
            ("command-remove", PhoneTransfer.remove(bookID: "book-dracula")),
            ("command-remove-at", PhoneTransfer.remove(bookID: "book-dracula", revision: 7)),
            ("command-sign-out", PhoneTransfer.signOut),
        ]
    }

    /// Every message and every reply.
    static var interactive: [(name: String, payload: any WatchLinkPayload)] {
        [
            ("auth-request", WatchRequest.authRequest),
            ("handoff-play", WatchRequest.handoffPlay(handoff)),
            ("status-request", PhoneRequest.statusRequest),
            ("auth-grant", AuthReply.grant(grant)),
            ("auth-none", AuthReply.notSignedIn(lastServer: server)),
            ("handoff-playing", HandoffReply.playing),
            ("handoff-ready-reply", HandoffReply.ready),
            ("status-reply", StatusReply(status: watchStatus)),
            ("status-off-wifi", StatusReply(status: watchStatusOffWiFi)),
            ("status-acted", StatusReply(status: watchStatusActed)),
        ]
    }

    static var all: [(name: String, payload: any WatchLinkPayload)] { resting + interactive }

    /// The same kinds with nothing optional in them.
    static var bare: [any WatchLinkPayload] {
        [
            PhoneContext(auth: AuthStatus(epoch: 0, state: .signedOut)),
            WatchContext(status: WatchStatus(signedIn: false)),
            WatchRequest.handoffPlay(Handoff(bookID: "book-alice", bookTime: 0, timestamp: 0)),
            AuthReply.grant(AuthGrant(server: server, token: token)),
            AuthReply.notSignedIn(lastServer: nil),
            StatusReply(status: WatchStatus(signedIn: false)),
            WatchTransfer.handoffReady(Handoff(bookID: "book-alice", bookTime: 0, timestamp: 0)),
        ]
    }
}

/// A property list as it arrives after crossing the link: serialised and read
/// back, so every value is whatever Foundation makes of it and anything that
/// is not a property list fails here, as it would in WatchConnectivity.
func crossed(_ propertyList: [String: Any]) throws -> [String: Any] {
    let data = try PropertyListSerialization.data(fromPropertyList: propertyList, format: .binary, options: 0)
    let back = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    return try #require(back as? [String: Any])
}

/// Decodes a property list as the same kind of payload as `sample`.
func decoded<Payload: WatchLinkPayload>(_ propertyList: [String: Any], like sample: Payload) throws -> Payload {
    try Payload(propertyList: propertyList)
}

/// Whether two payloads of unknown type are the same payload.
func same(_ lhs: any WatchLinkPayload, _ rhs: any WatchLinkPayload) -> Bool {
    func compare<Payload: WatchLinkPayload>(_ lhs: Payload) -> Bool { (rhs as? Payload) == lhs }
    return compare(lhs)
}
