import CoreGraphics
import Foundation
import Testing

@testable import IssaRender

/// Three taps in two seconds, each within 44 points of the first, in the
/// middle of the page: a reader trying to play a sentence that has no voice.
///
/// The limits are tested at their edges, because that is where a detector like
/// this is wrong without anyone noticing: a burst a hair too slow that still
/// fires teaches the tip to interrupt ordinary reading.
@Suite("Frustrated tapping on the page")
struct FrustratedTapDetectorTests {
    private static let spot = CGPoint(x: 200, y: 400)

    /// Feeds taps in order and returns what each one answered.
    private func feed(
        _ taps: [(time: TimeInterval, point: CGPoint, zone: ReaderTapZone)],
        into detector: inout FrustratedTapDetector,
    ) -> [Bool] {
        taps.map { detector.tap(at: $0.point, time: $0.time, zone: $0.zone) }
    }

    private func feed(_ taps: [(time: TimeInterval, point: CGPoint, zone: ReaderTapZone)]) -> [Bool] {
        var detector = FrustratedTapDetector()
        return feed(taps, into: &detector)
    }

    @Test("three quick taps on one spot fire on the third")
    func threeTapsFire() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.4, Self.spot, .middle),
            (10.8, Self.spot, .middle),
        ]) == [false, false, true])
    }

    @Test("two taps, which is one attempted double tap, are not enough")
    func twoTapsDoNotFire() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.3, Self.spot, .middle),
        ]) == [false, false])
    }

    // MARK: - Two seconds

    @Test("a third tap exactly two seconds after the first still counts")
    func exactlyTwoSeconds() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (11.0, Self.spot, .middle),
            (12.0, Self.spot, .middle),
        ]) == [false, false, true])
    }

    @Test("a third tap just past two seconds does not")
    func justPastTwoSeconds() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (11.0, Self.spot, .middle),
            (12.001, Self.spot, .middle),
        ]) == [false, false, false])
    }

    /// The window slides: the slow first tap is dropped, and the burst is
    /// counted from the oldest tap the newest can still belong to.
    @Test("a slow first tap does not cost the three quick ones after it")
    func theWindowSlides() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (13.0, Self.spot, .middle),
            (13.5, Self.spot, .middle),
            (14.0, Self.spot, .middle),
        ]) == [false, false, false, true])
        // And a tap late for the first but in time for the second fires on
        // the next one, not at once: only two belong together so far.
        #expect(feed([
            (10.0, Self.spot, .middle),
            (11.5, Self.spot, .middle),
            (12.5, Self.spot, .middle),
            (13.0, Self.spot, .middle),
        ]) == [false, false, false, true])
    }

    @Test("taps spread over a page of reading never fire")
    func slowTapsNeverFire() {
        let taps = (0 ..< 12).map { (TimeInterval($0) * 1.5, Self.spot, ReaderTapZone.middle) }
        #expect(!feed(taps).contains(true))
    }

    // MARK: - Forty-four points

    @Test("a tap exactly 44 points from the first still counts")
    func exactlyFortyFourPoints() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.4, CGPoint(x: Self.spot.x + 44, y: Self.spot.y), .middle),
            (10.8, CGPoint(x: Self.spot.x, y: Self.spot.y - 44), .middle),
        ]) == [false, false, true])
    }

    @Test("a tap just past 44 points from the first does not")
    func justPastFortyFourPoints() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.4, Self.spot, .middle),
            (10.8, CGPoint(x: Self.spot.x + 44.5, y: Self.spot.y), .middle),
        ]) == [false, false, false])
    }

    /// Measured from the burst's first tap, not from one tap to the next: a
    /// finger walking across the page in short steps is not tapping one spot.
    @Test("each tap is measured from the first, so taps that walk away do not fire")
    func distanceIsFromTheFirst() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.3, CGPoint(x: Self.spot.x + 30, y: Self.spot.y), .middle),
            (10.6, CGPoint(x: Self.spot.x + 60, y: Self.spot.y), .middle),
            (10.9, CGPoint(x: Self.spot.x + 90, y: Self.spot.y), .middle),
            (11.2, CGPoint(x: Self.spot.x + 120, y: Self.spot.y), .middle),
        ]) == [false, false, false, false, false])
    }

    @Test("the distance is the straight line, not either axis alone")
    func distanceIsDiagonal() {
        // 40 across and 40 down is 56.6 points away.
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.4, Self.spot, .middle),
            (10.8, CGPoint(x: Self.spot.x + 40, y: Self.spot.y + 40), .middle),
        ]) == [false, false, false])
        // 30 and 30 is 42.4.
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.4, Self.spot, .middle),
            (10.8, CGPoint(x: Self.spot.x + 30, y: Self.spot.y + 30), .middle),
        ]) == [false, false, true])
    }

    @Test("a far tap starts a new burst where it landed")
    func aFarTapStartsAgain() {
        let elsewhere = CGPoint(x: Self.spot.x, y: Self.spot.y + 200)
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.3, Self.spot, .middle),
            (10.6, elsewhere, .middle),
            (10.9, elsewhere, .middle),
            (11.2, elsewhere, .middle),
        ]) == [false, false, false, false, true])
    }

    // MARK: - The page-turn edges

    @Test("taps on the page-turn edges never count, however many")
    func edgeTapsNeverCount() {
        let back = (0 ..< 6).map { (10 + TimeInterval($0) * 0.2, Self.spot, ReaderTapZone.back) }
        let forward = (0 ..< 6).map { (20 + TimeInterval($0) * 0.2, Self.spot, ReaderTapZone.forward) }
        #expect(!feed(back + forward).contains(true))
    }

    @Test("an edge tap in the middle of a burst neither counts nor breaks it")
    func edgeTapInTheMiddleOfABurst() {
        let edge = CGPoint(x: 10, y: Self.spot.y)
        // Two middle taps and an edge tap between them are still two.
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.3, edge, .back),
            (10.6, Self.spot, .middle),
        ]) == [false, false, false])
        // And the third middle tap completes the burst the edge tap fell in.
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.3, edge, .forward),
            (10.6, Self.spot, .middle),
            (10.9, Self.spot, .middle),
        ]) == [false, false, false, true])
    }

    /// The edge tap's own place is nowhere near the burst. Counted as a tap it
    /// would break it for being too far; looked at not at all, it cannot.
    @Test("an edge tap far from the burst does not start it again")
    func edgeTapDoesNotMoveTheBurst() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.2, Self.spot, .middle),
            (10.4, CGPoint(x: 2, y: 2), .back),
            (10.6, Self.spot, .middle),
        ]) == [false, false, false, true])
    }

    @Test("an edge tap does not hold the window open")
    func edgeTapDoesNotExtendTheWindow() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (11.0, Self.spot, .middle),
            (11.9, Self.spot, .back),
            (12.5, Self.spot, .middle),
        ]) == [false, false, false, false])
    }

    // MARK: - After a burst

    @Test("a burst is spent when it fires: the next needs three taps of its own")
    func aBurstIsSpent() {
        #expect(feed([
            (10.0, Self.spot, .middle),
            (10.2, Self.spot, .middle),
            (10.4, Self.spot, .middle),
            (10.6, Self.spot, .middle),
            (10.8, Self.spot, .middle),
            (11.0, Self.spot, .middle),
        ]) == [false, false, true, false, false, true])
    }

    @Test("reset forgets the burst so far")
    func resetForgets() {
        var detector = FrustratedTapDetector()
        #expect(feed([(10.0, Self.spot, .middle), (10.2, Self.spot, .middle)], into: &detector)
            == [false, false])
        detector.reset()
        #expect(feed([(10.4, Self.spot, .middle), (10.6, Self.spot, .middle)], into: &detector)
            == [false, false])
        let third = detector.tap(at: Self.spot, time: 10.8, zone: .middle)
        #expect(third)
    }

    @Test("the limits are the design's: three taps, two seconds, 44 points")
    func theLimits() {
        #expect(FrustratedTapDetector.tapsNeeded == 3)
        #expect(FrustratedTapDetector.window == 2)
        #expect(FrustratedTapDetector.radius == 44)
    }
}
