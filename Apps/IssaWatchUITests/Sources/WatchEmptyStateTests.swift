import XCTest

/// The Watch app's first screen, on a Watch simulator.
///
/// `@MainActor` for the reason `LayoutSweepTests` gives: XCUITest's API is not
/// Sendable-clean, and this project builds with strict concurrency complete.
@MainActor
final class WatchEmptyStateTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // One launch, every check recorded, and the screenshot attached
        // whatever failed.
        continueAfterFailure = true
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-IssaUITestFixture"]
        app.launch()
        return app
    }

    /// The tokens the app lays out with, read from the app. See
    /// `WatchLayoutProbe`: a test with its own copy of a margin is how a
    /// margin drifts from its token unnoticed.
    private func tokens(of app: XCUIApplication) throws -> (edge: CGFloat, pill: CGFloat) {
        let probe = app.otherElements["probe.layout"]
        guard probe.waitForExistence(timeout: 30), let raw = probe.value as? String else {
            throw ProbeError.missing
        }
        var fields: [String: CGFloat] = [:]
        for pair in raw.split(separator: ";") {
            let parts = pair.split(separator: "=")
            guard parts.count == 2, let value = Double(parts[1]) else { throw ProbeError.unreadable(raw) }
            fields[String(parts[0])] = CGFloat(value)
        }
        guard let edge = fields["edge"], let pill = fields["pill"] else { throw ProbeError.unreadable(raw) }
        return (edge, pill)
    }

    enum ProbeError: Error, CustomStringConvertible {
        case missing
        case unreadable(String)

        var description: String {
            switch self {
            case .missing:
                """
                The app published no probe.layout. Either -IssaUITestFixture was not \
                passed, or this build has ISSA_UITEST_FIXTURE compiled out.
                """
            case let .unreadable(raw):
                "probe.layout published \"\(raw)\", which is not edge=…;pill=… with both present."
            }
        }
    }

    func testFirstScreenWithNoBooks() throws {
        let app = launch()

        let heading = app.staticTexts["watch.empty.heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 60), "the empty state never appeared")
        XCTAssertEqual(heading.label, "No books yet")
        let body = app.staticTexts["watch.empty.body"]
        XCTAssertTrue(body.exists, "no line under the heading")
        XCTAssertEqual(body.label, "Add one to listen without your iPhone.")
        let button = app.buttons["watch.empty.getBooks"]
        XCTAssertTrue(button.exists, "no Get books button")
        XCTAssertEqual(button.label, "Get books")
        XCTAssertTrue(
            app.navigationBars["Issa Reader"].exists || app.staticTexts["Issa Reader"].exists,
            "the title bar does not say Issa Reader")

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "watch-empty-state"
        shot.lifetime = .keepAlways
        add(shot)

        // In reading order, each inside the screen's margins.
        let window = app.windows.element(boundBy: 0).frame
        let tokens = try tokens(of: app)
        XCTAssertLessThan(heading.frame.maxY, body.frame.minY + 0.5, "the heading is not above its line")
        XCTAssertLessThan(body.frame.maxY, button.frame.minY + 0.5, "the button is not below the words")
        for (name, element) in [("heading", heading), ("body", body), ("button", button)] {
            XCTAssertGreaterThanOrEqual(
                element.frame.minX, window.minX + tokens.edge - 0.5, "the \(name) crosses the leading margin")
            XCTAssertLessThanOrEqual(
                element.frame.maxX, window.maxX - tokens.edge + 0.5, "the \(name) crosses the trailing margin")
        }
        // One column: the words start where the button does.
        XCTAssertEqual(heading.frame.minX, button.frame.minX, accuracy: 0.5, "the heading and the button do not line up")
        XCTAssertEqual(body.frame.minX, button.frame.minX, accuracy: 0.5, "the line and the button do not line up")
        // A full-width pill: the same margin either side, and no shorter than
        // the design's.
        XCTAssertEqual(
            button.frame.minX - window.minX, window.maxX - button.frame.maxX, accuracy: 0.5,
            "the button is not centred in the screen")
        XCTAssertGreaterThanOrEqual(button.frame.height, tokens.pill - 0.5, "the button is shorter than a pill")

        try checkButtonColours(button, in: window)
    }

    /// The primary button is the accent, with its label in the dark ink.
    ///
    /// Nothing in the accessibility tree says what colour a button is drawn
    /// in, so this looks at the pixels. The two colours are the design's,
    /// stated here on their own account: the app's copy of them is what is
    /// being checked.
    private func checkButtonColours(_ button: XCUIElement, in window: CGRect) throws {
        let accent = [0xE2, 0x85, 0x3A]
        let ink = [0x1A, 0x12, 0x08]
        guard let image = XCUIScreen.main.screenshot().image.cgImage else {
            return XCTFail("no screenshot pixels")
        }
        // Points to pixels, from the screenshot itself.
        let scale = CGFloat(image.width) / window.width
        let frame = button.frame
        let counts = Self.pixelCounts(
            in: image,
            rect: CGRect(
                x: frame.minX * scale, y: frame.minY * scale,
                width: frame.width * scale, height: frame.height * scale),
            near: [accent, ink], tolerance: 14)
        let area = Int(frame.width * scale) * Int(frame.height * scale)
        // Most of a pill is its fill: the corners outside the capsule and the
        // label are the rest.
        XCTAssertGreaterThan(
            counts[0], area / 2,
            "the Get books button is not filled with the accent: \(counts[0]) of \(area) pixels are near it")
        XCTAssertGreaterThan(counts[1], 20, "the button's label is not drawn in the ink: \(counts[1]) pixels are near it")
    }

    /// How many pixels in `rect` lie within `tolerance` of each colour.
    private static func pixelCounts(
        in image: CGImage, rect: CGRect, near colours: [[Int]], tolerance: Int,
    ) -> [Int] {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &data, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return colours.map { _ in 0 } }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var counts = colours.map { _ in 0 }
        let minX = max(0, Int(rect.minX)), maxX = min(width, Int(rect.maxX))
        let minY = max(0, Int(rect.minY)), maxY = min(height, Int(rect.maxY))
        guard minX < maxX, minY < maxY else { return counts }
        for y in minY ..< maxY {
            for x in minX ..< maxX {
                let offset = (y * width + x) * 4
                let r = Int(data[offset]), g = Int(data[offset + 1]), b = Int(data[offset + 2])
                for (index, colour) in colours.enumerated()
                where abs(r - colour[0]) <= tolerance
                    && abs(g - colour[1]) <= tolerance
                    && abs(b - colour[2]) <= tolerance {
                    counts[index] += 1
                }
            }
        }
        return counts
    }
}
