import CoreGraphics
import Foundation

/// Pulling a chapter that scrolls past its end, to go on to the next, or past
/// its start, to go back.
///
/// The rules and nothing else: the view says what the finger did and when, and
/// is told what that comes to. They are strict on purpose. A reader who flings
/// down a long chapter meets its end without having asked for the next, and a
/// chapter that changed under them has lost their place. So it counts only when
/// the finger went down on a page already at rest at that end, was drawn past
/// it as far as it takes, stayed there, and was lifted.
///
/// `ChapterPull.kt` in `Android/render` is the same table of rules.
public struct ChapterPull: Equatable, Sendable {
    public enum Edge: Sendable, Hashable, CaseIterable {
        /// The start of the chapter, for the one before it.
        case top
        /// The end of it, for the one after.
        case bottom

        public var isForward: Bool { self == .bottom }
    }

    /// Which chapter is on screen, and which layout of it. A pull belongs to
    /// the one it began on.
    public struct Source: Equatable, Sendable {
        public let chapter: Int
        public let revision: Int

        public init(chapter: Int, revision: Int) {
            self.chapter = chapter
            self.revision = revision
        }
    }

    public enum Phase: Equatable, Sendable {
        case idle
        /// Past an end and not far enough.
        case pulling(Edge)
        /// Far enough: letting go now changes the chapter.
        case armed(Edge)
    }

    /// How long the page has to have been still before the finger goes down.
    public static let rest: TimeInterval = 0.3
    /// How long a pull has to have been far enough when the finger lifts. A
    /// flick crosses the line and is gone again inside this.
    public static let hold: TimeInterval = 0.12
    /// How far past the end the page is drawn before it counts, on a screen
    /// tall enough for it.
    public static let distance: CGFloat = 80
    /// And as a share of the screen, on one that is not.
    public static let share: CGFloat = 0.18
    /// How far back the page has to ease before it no longer counts, so a
    /// finger trembling on the line is not a tap for every tremble.
    public static let slack: CGFloat = 16

    /// How far past the end counts, on a screen this tall.
    public static func threshold(viewport: CGFloat) -> CGFloat {
        min(distance, viewport * share)
    }

    public private(set) var phase = Phase.idle
    /// The ends this touch may pull past. Empty for one that may not at all.
    private var ends: Set<Edge> = []
    private var source: Source?
    private var armedAt: TimeInterval?

    public init() {}

    /// A finger went down.
    ///
    /// - Parameters:
    ///   - time: when.
    ///   - stillSince: when the page last moved, or nil while it is moving.
    ///   - ends: the ends of the chapter it is at that have a chapter past
    ///     them. Both, for a chapter shorter than the screen.
    ///   - source: the chapter on screen.
    public mutating func began(
        at time: TimeInterval, stillSince: TimeInterval?, ends: Set<Edge>, source: Source,
    ) {
        phase = .idle
        armedAt = nil
        self.source = source
        guard let stillSince, time - stillSince >= Self.rest else {
            self.ends = []
            return
        }
        self.ends = ends
    }

    /// The page moved under the finger.
    ///
    /// - Parameter overscroll: how far past an end it is drawn; see
    ///   `ScrollExtent.overscroll(_:)`.
    /// - Returns: true the moment it has gone far enough: one tap of the haptic
    ///   for each time it does.
    @discardableResult
    public mutating func moved(
        overscroll: CGFloat, viewport: CGFloat, at time: TimeInterval,
    ) -> Bool {
        let edge: Edge = overscroll < 0 ? .top : .bottom
        let distance = abs(overscroll)
        guard distance > 0, ends.contains(edge) else {
            phase = .idle
            armedAt = nil
            return false
        }
        let threshold = Self.threshold(viewport: viewport)
        if phase == .armed(edge) {
            if distance < threshold - Self.slack {
                phase = .pulling(edge)
                armedAt = nil
            }
            return false
        }
        guard distance >= threshold else {
            phase = .pulling(edge)
            return false
        }
        phase = .armed(edge)
        armedAt = time
        return true
    }

    /// The finger lifted.
    ///
    /// - Parameter source: the chapter on screen now. Another one, or the same
    ///   one laid out again, is not the one that was pulled.
    /// - Returns: the end to go past, or nil to spring back.
    public mutating func ended(at time: TimeInterval, source: Source) -> Edge? {
        defer { cancelled() }
        guard case let .armed(edge) = phase, let armedAt, time - armedAt >= Self.hold,
              source == self.source
        else { return nil }
        return edge
    }

    /// The touch was taken away, a second finger came down, or the page was
    /// laid out again: whatever was being pulled springs back.
    public mutating func cancelled() {
        phase = .idle
        ends = []
        source = nil
        armedAt = nil
    }
}
