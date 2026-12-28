import Testing

@testable import IssaReader_iOS

/// The reader's top bar never opens a menu of one row.
///
/// iOS opens a menu out of its button, so one row sits on the bar, over the
/// tools beside the button, in a glass they show through. 1.5.2's first build
/// did that whenever no sentence was lit: Find and Marks had moved into the
/// bar, Stop Narration hid itself, and Contents was left alone in the menu.
/// That the open menu reaches below the bar is
/// `LayoutSweepTests.assertEllipsisMenuHoldsContents`, which measures it.
@Suite("Reader top-bar overflow")
struct ReaderOverflowTests {
    private typealias Combination = (
        foldsFind: Bool, foldsMarks: Bool, hasNarration: Bool, offersReadAlong: Bool)

    private static let combinations: [Combination] =
        [false, true].flatMap { find in
            [false, true].flatMap { marks in
                [false, true].flatMap { narration in
                    [false, true].map { (find, marks, narration, $0) }
                }
            }
        }

    private static func overflow(_ c: Combination) -> ReaderOverflow {
        ReaderOverflow(
            foldsFind: c.foldsFind, foldsMarks: c.foldsMarks,
            hasNarration: c.hasNarration, offersReadAlong: c.offersReadAlong)
    }

    @Test("No combination makes a menu of one row")
    func neverOneRow() {
        for c in Self.combinations {
            if case .menu(let rows) = Self.overflow(c) {
                #expect(rows.count >= 2, "a one-row menu for \(c)")
            }
        }
    }

    @Test("A narrated book's menu always lists Contents, then Stop Narration")
    func narratedBookKeepsTheMenu() {
        for c in Self.combinations where c.hasNarration && !c.offersReadAlong {
            guard case .menu(let rows) = Self.overflow(c) else {
                Issue.record("no menu for \(c)")
                continue
            }
            #expect(Array(rows.suffix(2)) == [.contents, .stopNarration])
        }
        // On a phone nothing is folded, and that menu is exactly the two.
        #expect(ReaderOverflow(foldsFind: false, foldsMarks: false, hasNarration: true)
            == .menu([.contents, .stopNarration]))
    }

    @Test("A book with nothing to narrate and nothing folded has a Contents button")
    func plainBookHasContentsButton() {
        #expect(ReaderOverflow(foldsFind: false, foldsMarks: false, hasNarration: false)
            == .contentsButton)
        #expect(ReaderOverflow(
            foldsFind: false, foldsMarks: false, hasNarration: false, offersReadAlong: false)
            == .contentsButton)
    }

    @Test("Folded tools come first, in the bar's order")
    func foldedToolsComeFirst() {
        #expect(ReaderOverflow(foldsFind: true, foldsMarks: false, hasNarration: false)
            == .menu([.find, .contents]))
        #expect(ReaderOverflow(foldsFind: true, foldsMarks: true, hasNarration: true)
            == .menu([.find, .marks, .contents, .stopNarration]))
    }

    // MARK: - The read-along's row

    /// The book that had only a Contents button: an ebook, nothing folded. An
    /// offer gives it the menu, and the menu is two rows, so it opens below
    /// the bar.
    @Test("An ebook with a read-along on offer gets the menu: Contents, then the read-along")
    func anOfferMakesTheMenu() {
        #expect(ReaderOverflow(
            foldsFind: false, foldsMarks: false, hasNarration: false, offersReadAlong: true)
            == .menu([.contents, .readAlong]))
    }

    @Test("The read-along's row is directly after Contents, whatever else is in the menu")
    func theRowFollowsContents() throws {
        for c in Self.combinations where c.offersReadAlong {
            guard case .menu(let rows) = Self.overflow(c) else {
                Issue.record("no menu for \(c)")
                continue
            }
            let contents = try #require(rows.firstIndex(of: .contents))
            #expect(rows.indices.contains(contents + 1) && rows[contents + 1] == .readAlong,
                    "the read-along's row is not under Contents for \(c): \(rows)")
            #expect(rows.filter { $0 == .readAlong }.count == 1)
        }
        #expect(ReaderOverflow(
            foldsFind: true, foldsMarks: true, hasNarration: false, offersReadAlong: true)
            == .menu([.find, .marks, .contents, .readAlong]))
    }

    /// An ebook file that carries narration of its own and has a read-along
    /// on the server besides: both rows, the offer in Stop Narration's old
    /// place and Stop Narration after it.
    @Test("With narration as well, the read-along's row stands between Contents and Stop Narration")
    func theRowAndStopNarration() {
        #expect(ReaderOverflow(
            foldsFind: false, foldsMarks: false, hasNarration: true, offersReadAlong: true)
            == .menu([.contents, .readAlong, .stopNarration]))
    }

    // MARK: - Sync history

    @Test("While a history is kept, its row is last, whatever else is in the menu")
    func historyIsLast() {
        for c in Self.combinations {
            let menu = ReaderOverflow(
                foldsFind: c.foldsFind, foldsMarks: c.foldsMarks, hasNarration: c.hasNarration,
                offersReadAlong: c.offersReadAlong, keepsHistory: true)
            guard case .menu(let rows) = menu else {
                Issue.record("no menu for \(c)")
                continue
            }
            #expect(rows.last == .history)
            #expect(rows.filter { $0 == .history }.count == 1)
            // And the rest is as it was: a lone Contents is now a row.
            switch Self.overflow(c) {
            case .contentsButton: #expect(rows == [.contents, .history])
            case .menu(let without): #expect(Array(rows.dropLast()) == without)
            }
        }
    }

    @Test("With none kept there is no row")
    func noHistoryNoRow() {
        for c in Self.combinations {
            if case .menu(let rows) = Self.overflow(c) { #expect(!rows.contains(.history)) }
        }
    }

    @Test("No offer, no row")
    func noOfferNoRow() {
        for c in Self.combinations where !c.offersReadAlong {
            if case .menu(let rows) = Self.overflow(c) {
                #expect(!rows.contains(.readAlong), "a read-along row with nothing on offer for \(c)")
            }
        }
    }
}
