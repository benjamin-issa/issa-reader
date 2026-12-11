#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore

/// The catalogue the layout sweep lays out.
///
/// Built in Swift rather than read from a bundled JSON file. A resource added
/// to the app target ships in Release too — XcodeGen cannot condition resources
/// per configuration — and "forty kilobytes of dead JSON in the IPA" is an
/// argument that would have to be had at every release. Building the rows here
/// makes the question disappear: the whole file compiles out.
///
/// Deliberately awkward data. A layout sweep run against three tidy books
/// proves nothing; these are chosen for the shapes that have actually broken
/// this app — a title that wraps to three lines, an author list longer than the
/// cell, a description with no paragraph breaks, a book at 99%.
enum FixtureLibrary {
    /// The readalong book, whose EPUB the sweep script plants on disk — under
    /// its read-along name and its ebook name — so the reader screen opens
    /// without a download. `LayoutSweepTests.testReaderScreen` opens it.
    static let readalongUUID = "11111111-1111-4111-8111-111111111111"

    private struct Row {
        let uuid: String
        let title: String
        let author: String
        let progress: Double?
        let formats: [String]
        /// The server's shelf name. Before 1.3.0, `LibraryArrangement.stage(of:)`
        /// filed a book with none as `.toRead` whatever its position, so a
        /// fixture with no statuses put all six books on one shelf, the chips
        /// read "Reading 0 · To read 6 · Finished 0" beside a book at 99%, and
        /// the Reading tab's "Also reading" block was empty at every width. It
        /// now shelves a book with no status where the server's position rule
        /// would file it — no position unstarted, any position "Reading" up to
        /// 98% and "Read" from there — as Storyteller 3.x allows one; every
        /// book here still carries a status, so the shelves are fixed by name
        /// and the sweep does not depend on that rule.
        var status: String? = nil
        /// Drives the Recently-added rail, which filters on a non-nil value and
        /// so never rendered at all.
        var createdAt: String? = nil
        /// Two books share a series so `SeriesRail` — the only producer of the
        /// `rail.series` identifier, and the one rail with a differently shaped
        /// header — is actually on screen to be measured.
        var series: (name: String, position: Double)? = nil
        /// One book carries one, so the book screen's subtitle line is on
        /// screen to be measured at all. Every other row leaves it nil, which
        /// is the ordinary case — four of the five books in the captured
        /// server response send `null` — and the case where the line has to
        /// vanish without leaving a gap under the title.
        var subtitle: String? = nil
        /// When the book's place was written, in milliseconds. The same for
        /// every book but one: Pride and Prejudice, a minute earlier, so that
        /// the two read-alongs being read stand on Add books in the order of
        /// when they were read, and not by a tie their titles settle. A
        /// minute moves no date the app shows to another day.
        var positionTimestamp: Double = 1_756_000_000_000
    }

    private static let rows: [Row] = [
        Row(uuid: readalongUUID,
            title: "Peter and Wendy",
            author: "J. M. Barrie",
            progress: 0.51,
            formats: ["readaloud", "ebook"],
            status: "Reading",
            createdAt: "2026-08-30T09:00:00.000Z",
            // Barrie's own subtitle, and long enough to wrap: the hero column
            // beside a 130pt cover is about 212pt on a 402pt phone, so this
            // takes two lines there and one on an iPad.
            subtitle: "The Boy Who Wouldn't Grow Up"),
        Row(uuid: "22222222-2222-4222-8222-222222222222",
            // Long enough to wrap, which is the case that broke the shelf.
            title: "Frankenstein; or, the Modern Prometheus",
            author: "Mary Wollstonecraft Shelley",
            progress: 0.04,
            formats: ["ebook"],
            status: "Reading",
            createdAt: "2026-08-28T09:00:00.000Z"),
        Row(uuid: "33333333-3333-4333-8333-333333333333",
            title: "This Is How You Lose the Time War",
            // Two authors, which is what pushed a byline past its cover.
            author: "Amal El-Mohtar and Max Gladstone",
            progress: nil,
            formats: ["ebook", "audiobook"],
            status: "To read",
            createdAt: "2026-09-01T09:00:00.000Z"),
        Row(uuid: "44444444-4444-4444-8444-444444444444",
            title: "Dracula",
            author: "Bram Stoker",
            // Nearly finished: the bar at its widest, and "99%" not "100%".
            progress: 0.99,
            formats: ["ebook"],
            status: "Finished",
            createdAt: "2026-07-04T09:00:00.000Z",
            series: (name: "Gothic Horror", position: 1)),
        Row(uuid: "55555555-5555-4555-8555-555555555555",
            title: "Pride and Prejudice",
            author: "Jane Austen",
            progress: 0.33,
            formats: ["ebook", "readaloud"],
            status: "Reading",
            createdAt: "2026-08-15T09:00:00.000Z",
            positionTimestamp: 1_755_999_940_000),
        Row(uuid: "66666666-6666-4666-8666-666666666666",
            title: "The Ballad of Songbirds and Snakes",
            author: "Suzanne Collins",
            progress: nil,
            formats: ["ebook"],
            status: "To read",
            createdAt: "2026-08-20T09:00:00.000Z",
            series: (name: "Gothic Horror", position: 2)),
    ]

    /// Plants a file per book so the Reading tab's Downloaded section has
    /// something to lay out.
    ///
    /// The sweep's whole job is to measure real rows at real widths, and this
    /// fixture writes nothing to disk — so without this the only state ever
    /// measured was the empty one, and a cover, a title, a byline and a
    /// right-aligned size were never checked against the margin at any width.
    ///
    /// Deliberately more than the section's four-row cap, so the "Show all"
    /// link is on screen too.
    ///
    /// These are placeholders, not books: a sparse file of a plausible size, so
    /// the row draws "40 MB" rather than "Zero KB". Opening one in the reader
    /// fails — as it already did before this existed, because the stub answers
    /// every file request with a 404.
    ///
    /// Never the read-along book: the sweep script plants that one's real EPUB
    /// so the reader screen opens without a download, and a placeholder written
    /// over it would break the screen this is meant to help measure. Existing
    /// files are left alone for the same reason.
    static func plantDownloads() {
        var planted = 0
        let directory = BookContentService.defaultDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for row in rows where row.uuid != readalongUUID {
            guard let name = row.formats.first,
                  let format = BookContentService.Format(rawValue: name) else { continue }
            let url = BookContentService.localURL(
                in: directory, bookUUID: row.uuid, format: format)
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            // A plausible size, so the row's byte count is a real string rather
            // than "Zero KB" — sparse, so the simulator writes no megabytes.
            do {
                try Data().write(to: url)
                let handle = try FileHandle(forWritingTo: url)
                try handle.truncate(atOffset: 40_000_000)
                try handle.close()
                planted += 1
            } catch {
                IssaLog.failure("plant fixture download", error, ["book": row.title])
            }
        }
        ReadAlongOfferFixture.prepareDownloads()
        IssaLog.info("planted fixture downloads", ["count": String(planted)])
    }

    /// The catalogue with one row more, which no `Book` can be read from.
    static var booksJSONWithUnreadableRow: Data {
        var rows = (try? JSONSerialization.jsonObject(with: booksJSON)) as? [Any] ?? []
        rows.insert(["uuid": "00000000-0000-4000-8000-0000000000bd", "title": 7], at: 1)
        return (try? JSONSerialization.data(withJSONObject: rows)) ?? booksJSON
    }

    static var booksJSON: Data {
        var objects = rows.map { row -> [String: Any] in
            var book: [String: Any] = [
                "uuid": row.uuid,
                "title": row.title,
                "description": Self.description,
                // `uuid` on every one of these: `Creator` and `Tag` both
                // require it, and a nested decode failure throws the whole
                // catalogue away — which is exactly what happened the first
                // time, and exactly why the fixture answers HTTP rather than
                // handing `AppModel` a pile of ready-made values.
                "authors": [["uuid": "\(row.uuid)-aut", "name": row.author, "role": "aut"]],
                "narrators": row.formats.contains("readaloud")
                    ? [["uuid": "\(row.uuid)-nrt", "name": "A Narrator", "role": "nrt"]] : [],
                "creators": [],
                                "tags": [
                    ["uuid": "tag-classics", "name": "Classics"],
                    ["uuid": "tag-fiction", "name": "Fiction"],
                ],
                "collections": [],
                "identifiers": [],
                // Non-optional on `Book`, so it must be present even when
                // empty. Dropping it in favour of setting it only for the two
                // books that have one threw every other book's decode — and a
                // nested decode failure discards the whole catalogue, so the
                // sweep ran against an empty library and measured the empty
                // state's chrome instead of the app.
                "series": [],
            ]
            if let status = row.status {
                book["status"] = ["uuid": "status-\(status)", "name": status]
            }
            // Absent rather than empty for the five that have none, which is
            // how the server sends it and the only way the book screen's
            // "no subtitle" case is the one the sweep actually measures.
            if let subtitle = row.subtitle { book["subtitle"] = subtitle }
            if let createdAt = row.createdAt { book["createdAt"] = createdAt }
            if let series = row.series {
                book["series"] = [[
                    "uuid": "series-\(series.name)",
                    "name": series.name,
                    "position": series.position,
                ]]
            }
            // One key per format, as the server sends them — not a `formats`
            // array. `servableFormats` reads `filepath` and `missing`, and a
            // shape it does not recognise is a book with no way to open it.
            for format in row.formats {
                book[format] = [
                    "uuid": "\(row.uuid)-\(format)",
                    "filepath": "\(row.uuid)-\(format).epub",
                    "missing": false,
                    // Not optional on any of the three format structs.
                    "identifiers": [],
                ]
            }
            if let progress = row.progress {
                book["position"] = [
                    "locator": [
                        // What make-readalong-fixture.py actually writes. It was
                        // OEBPS/text/ch01.xhtml, a path in no generated archive —
                        // invisible for as long as no sweep destination opened
                        // the reader; `testReaderScreen` now does.
                        "href": "OEBPS/ch01.xhtml",
                        "type": "application/xhtml+xml",
                        "locations": ["totalProgression": progress, "progression": progress],
                    ],
                    "timestamp": row.positionTimestamp,
                ]
            }
            return book
        }
        // And the book whose read-along is still on the server, on a launch
        // that asked for it (`ReadAlongOfferFixture`).
        if let offered = ReadAlongOfferFixture.catalogueRow { objects.append(offered) }
        // And, beside a stand-in for a paired Watch, the read-alongs its Add
        // books page needs (`WatchFixture.catalogueRows`).
        if WatchFixture.isRequested { objects += WatchFixture.catalogueRows }
        return (try? JSONSerialization.data(withJSONObject: objects)) ?? Data("[]".utf8)
    }

    static let userJSON = Data("""
        {"id":"fixture-user","name":"Sweep","username":"sweep",
         "permissions":{"bookList":true,"bookDownload":true,"bookRead":true}}
        """.utf8)

    static let emptyArrayJSON = Data("[]".utf8)

    /// One long paragraph with no breaks, which is what a real catalogue is
    /// full of and what makes a detail screen's measure worth checking.
    private static let description = """
        A story about people who go somewhere and find that the place is not \
        what they were told it was, and about what they decide to do once they \
        know. It is long enough here to wrap several times at every width this \
        sweep runs at, which is the entire point of putting it in a fixture.
        """
}
#endif
