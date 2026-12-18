import Foundation

// Where the Watch app lands while something plays.
//
// A wearer who raises their wrist while a book plays wants the controls for
// it, wherever in the app they last were. So the app is routed by what is
// playing, every time it comes to the front, and not once, as a book starts:
// the Watch's own book, when it is sounding, opens its player; the iPhone's
// opens Now Playing for it. What is decided here is what counts as playing,
// when that moves the screen, and how the stack of screens is changed to
// show it. `WatchRouter` holds the little that has to be remembered between
// one moment and the next.

/// What is playing, as far as the Watch can tell.
public enum ListeningNow: Equatable, Sendable {
    /// Nothing the Watch knows of.
    case nothing
    /// The iPhone is playing a book.
    case phone
    /// The Watch's own book is sounding.
    case watch(bookID: String)
    /// The Watch's own book is about to sound, or is being handed on: a
    /// question about the speaker is up, Play is waiting on the Watch's
    /// answer about the audio, or "Play on iPhone" is waiting on the iPhone.
    /// Nothing is moved while it is: the wearer is in the middle of it.
    case watchBusy(bookID: String)

    /// How long watchOS's word that the iPhone has started audio is taken
    /// on its own. The iPhone's context follows within seconds, once the
    /// book has held (`PhoneNowPlayingTelling`), and is believed for longer;
    /// one that says nothing is playing, arriving in this time, is the
    /// iPhone not having caught up yet.
    public static let startedAudioBelievedFor: TimeInterval = 90

    /// - Parameters:
    ///   - watchBookID: the book open in the Watch's player, if any.
    ///   - watchIsSounding: that book is making sound.
    ///   - watchIsBusy: that book is about to, or is being handed on.
    ///   - phone: what the iPhone's context last said is playing on it.
    ///   - phoneStartedAudioAt: when watchOS last said the iPhone had started
    ///     audio.
    ///   - now: the Watch's time.
    public static func resolve(
        watchBookID: String?, watchIsSounding: Bool, watchIsBusy: Bool,
        phone: PhoneNowPlaying?, phoneStartedAudioAt: Date?, now: Date,
    ) -> ListeningNow {
        if let watchBookID {
            // The book in the wearer's own ears, before anything the iPhone
            // is doing.
            if watchIsSounding { return .watch(bookID: watchBookID) }
            if watchIsBusy { return .watchBusy(bookID: watchBookID) }
        }
        if PhoneNowPlayingRow.resolve(phone, now: now) != nil { return .phone }
        if isRecent(phoneStartedAudioAt, now: now) { return .phone }
        return .nothing
    }

    /// Whether watchOS's word that the iPhone started audio is recent enough
    /// to go on by itself.
    static func isRecent(_ startedAt: Date?, now: Date) -> Bool {
        guard let startedAt else { return false }
        return abs(now.timeIntervalSince(startedAt)) <= startedAudioBelievedFor
    }
}

/// Where what is playing takes the app, and when.
public enum WatchListeningRoute {
    /// The screen that shows what is playing.
    public enum Destination: Hashable, Sendable {
        /// The system's Now Playing, for the iPhone's audio.
        case phoneNowPlaying
        /// The Watch's own player, on its book.
        case watchPlayer(bookID: String)
    }

    /// What has just happened.
    public enum Moment: Equatable, Sendable {
        /// The app came to the front: launched, or the wrist raised, or back
        /// from another app.
        case activation
        /// watchOS said the iPhone has started audio, and brought the app to
        /// the front for it.
        case phoneStartedAudio
        /// What is playing changed, from this, while the app was in front.
        case change(from: ListeningNow)
    }

    /// The screen for what is playing, or nil where nothing is to be shown.
    public static func destination(for listening: ListeningNow) -> Destination? {
        switch listening {
        case .phone: .phoneNowPlaying
        case let .watch(bookID): .watchPlayer(bookID: bookID)
        case .watchBusy, .nothing: nil
        }
    }

    /// Where to go now, or nil to stay.
    ///
    /// Every return to the front goes, from whatever screen, and so does
    /// watchOS's word that the iPhone has started. A change while the app is
    /// up goes only for a wearer who has not moved since it came to the
    /// front, and only towards something playing: the iPhone stopping never
    /// takes Now Playing away, and the Watch's book stopping never moves the
    /// screen. Nothing goes in the moment after a complication's or the
    /// Smart Stack card's link: the book tapped is the book shown.
    ///
    /// - Parameters:
    ///   - wearerHasMoved: the wearer has gone to another screen, or opened
    ///     a question or a list, since the app came to the front.
    ///   - linkJustOpened: a link was opened a moment ago
    ///     (`WatchRouter.linkLatch`).
    public static func resolve(
        _ listening: ListeningNow, at moment: Moment, wearerHasMoved: Bool, linkJustOpened: Bool,
    ) -> Destination? {
        guard let destination = destination(for: listening), !linkJustOpened else { return nil }
        switch moment {
        case .activation, .phoneStartedAudio:
            return destination
        case let .change(from: before):
            guard !wearerHasMoved, before != listening else { return nil }
            switch before {
            case .nothing, .phone:
                return destination
            case let .watchBusy(bookID):
                // The book the wearer was starting has started.
                return listening == .watch(bookID: bookID) ? destination : nil
            case .watch:
                return nil
            }
        }
    }

    /// The stack of screens with `destination` on top, or nil when it is on
    /// top already.
    ///
    /// Lower down, the stack is cut back to it rather than a second one
    /// pushed. The Watch's player is one player, which a book's screen asks
    /// for by its book, so another book's player left in the stack would
    /// take the player over if the wearer went back to it: going to a book's
    /// player cuts the stack below the first player of any other book.
    ///
    /// - Parameters:
    ///   - screen: what a screen in the stack shows, where it is one of the
    ///     two; any player of a book, however it was opened, shows that
    ///     book's player.
    ///   - make: the screen to push.
    public static func path<Route>(
        _ path: [Route], to destination: Destination,
        screen: (Route) -> Destination?, make: (Destination) -> Route,
    ) -> [Route]? {
        let own = path.lastIndex { screen($0) == destination }
        if case let .watchPlayer(bookID) = destination,
           let other = path.firstIndex(where: { route in
               guard case let .watchPlayer(shown)? = screen(route) else { return false }
               return shown != bookID
           }),
           own.map({ other < $0 }) ?? true
        {
            return Array(path[..<other]) + [make(destination)]
        }
        if let own {
            return own == path.count - 1 ? nil : Array(path[...own])
        }
        return path + [make(destination)]
    }
}

/// The app's own sheets, the Finished screen and the news about the
/// sign-in, while the app is routed to what is playing.
///
/// Held under it, unread: a sheet the wearer never saw is not one they have
/// read. Each comes back when the wearer leaves the screen it is held under.
/// Only the ones up as the app was routed are held: news that arrives
/// afterwards is shown as it always is.
public struct WatchHeldSheets: Equatable, Sendable {
    /// The screen they are held under, while they are.
    public private(set) var under: WatchListeningRoute.Destination?
    public private(set) var finishedBookID: String?
    public private(set) var notice: WatchNotice?

    public init() {}

    public var isHolding: Bool { under != nil }

    /// Holds whichever of the two is up, under `destination`. Nothing is
    /// held while neither is; any already held stay held.
    public mutating func hold(
        finishedBookID: String?, notice: WatchNotice?, under destination: WatchListeningRoute.Destination,
    ) {
        let finished = shownFinished(finishedBookID)
        let news = shownNotice(notice)
        guard finished != nil || news != nil || isHolding else { return }
        if let finished { self.finishedBookID = finished }
        if let news { self.notice = news }
        under = destination
    }

    /// The stack of screens changed. Once the screen they are held under is
    /// no longer in it, the wearer has left it, and they come back.
    public mutating func pathChanged(shows: (WatchListeningRoute.Destination) -> Bool) {
        guard let under, !shows(under) else { return }
        self = WatchHeldSheets()
    }

    /// The Finished screen to show: nil while it is held.
    public func shownFinished(_ bookID: String?) -> String? {
        guard let bookID, !(isHolding && bookID == finishedBookID) else { return nil }
        return bookID
    }

    /// The news to show: nil while it is held.
    public func shownNotice(_ notice: WatchNotice?) -> WatchNotice? {
        guard let notice, !(isHolding && notice == self.notice) else { return nil }
        return notice
    }
}

/// "Playing on Watch", and the book under it: Home's way back to the
/// Watch's own player while its book sounds, above everything else on it, as
/// "Playing on iPhone" is the way back to Now Playing.
public struct WatchPlayingRow: Equatable, Sendable {
    public static let title = WatchPlayerText.playingOnWatch

    public var bookID: String
    /// Nil for a book the shelf has no title for.
    public var bookTitle: String?

    public init(bookID: String, bookTitle: String?) {
        self.bookID = bookID
        self.bookTitle = bookTitle
    }

    /// Shown while the Watch's book sounds, and only then.
    ///
    /// - Parameter title: the book's title, as the shelf has it.
    public static func resolve(_ listening: ListeningNow, title: (String) -> String?) -> WatchPlayingRow? {
        guard case let .watch(bookID) = listening else { return nil }
        let name = title(bookID)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return WatchPlayingRow(bookID: bookID, bookTitle: name?.isEmpty == false ? name : nil)
    }
}
