import CoreGraphics
import Foundation

/// Notices a reader tapping the same spot of the page over and over.
///
/// In an ebook with no narration the double tap that plays a sentence is not
/// installed (`ReadAloudDoubleTap`), so a reader trying it sees two single
/// taps show and hide the controls, tries again, and has no way to learn that
/// the book's read-along is a download away. Three taps in two seconds, each
/// within a finger's width of the first, is that reader; this says so, and the
/// reader's tip answers.
///
/// It is fed from the single-tap handler the page already has and adds no
/// recogniser of its own, so a page turn is exactly as quick as it was.
///
/// A value with the clock handed in, so the two limits can be tested at their
/// edges.
public struct FrustratedTapDetector: Sendable, Equatable {
    /// How many taps make a burst.
    public static let tapsNeeded = 3
    /// The longest a burst may take, first tap to last, in seconds.
    public static let window: TimeInterval = 2
    /// How far from the burst's first tap each of the others may land, in
    /// points: the size of the smallest thing a finger is asked to hit.
    public static let radius: CGFloat = 44

    private struct Tap: Sendable, Equatable {
        var time: TimeInterval
        var point: CGPoint
    }

    /// The burst so far, oldest first.
    private var taps: [Tap] = []

    public init() {}

    /// Takes one single tap, and says whether it completes a burst.
    ///
    /// A tap on a page-turn edge is not looked at: it turned the page, which
    /// is a reader reading. It neither counts nor breaks a burst going on in
    /// the middle of the page.
    ///
    /// A tap too late or too far to belong to the burst so far starts a new
    /// one from the oldest tap it can still belong to, so a slow first tap
    /// does not cost the three quick ones after it.
    ///
    /// - Parameters:
    ///   - point: where the tap landed, in any one coordinate space.
    ///   - time: when, in seconds on any one clock.
    ///   - zone: what that part of the page does (`ReaderTapZone`).
    /// - Returns: true on the tap that completes a burst, which is then
    ///   forgotten: the next burst needs three taps of its own.
    public mutating func tap(at point: CGPoint, time: TimeInterval, zone: ReaderTapZone) -> Bool {
        guard zone == .middle else { return false }
        taps.append(Tap(time: time, point: point))
        while let first = taps.first, !holdsTogether(from: first) {
            taps.removeFirst()
        }
        guard taps.count >= Self.tapsNeeded else { return false }
        taps.removeAll()
        return true
    }

    /// Forgets the burst so far.
    public mutating func reset() {
        taps.removeAll()
    }

    /// Whether every tap held is within the window and the radius of `first`.
    private func holdsTogether(from first: Tap) -> Bool {
        taps.allSatisfy { tap in
            let elapsed = tap.time - first.time
            let distance = hypot(tap.point.x - first.point.x, tap.point.y - first.point.y)
            return elapsed >= 0 && elapsed <= Self.window && distance <= Self.radius
        }
    }
}
