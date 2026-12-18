import Foundation

/// Which earlier books' ebooks are fetched on their own, for "Ask across a
/// series", when a book of that series lands on the device.
///
/// Pure, so every rule the reader was promised is a test rather than a
/// reading of `AppModel`: the app hands this what it knows and carries out
/// what it says, and decides nothing of its own.
///
/// The copies it asks for are hidden (`BookContentService.seriesHiddenMarkerURL`):
/// not downloads as far as the library, the book screen, the menus or the car
/// can tell, listed only on the Downloads screen under their own heading. So
/// the rules below are about what a reader would not want fetched behind
/// their back: nothing large, nothing on a connection they asked to spare,
/// nothing they removed by hand, nothing while series Ask could not use it.
public enum SeriesEbookPlan {
    /// Under 30 MB, strictly: a plain ebook is a few megabytes, and one at the
    /// limit or over it is an illustrated edition the reader should be asked
    /// about, as the Ask sheet's card asks today.
    public static let sizeLimit: Int64 = 30_000_000

    /// Whether series Ask can work, which is the only time its books are
    /// fetched for it.
    public struct Gate: Sendable, Equatable {
        /// Ask AI is on.
        public var askOn: Bool
        /// "Ask across a series" is on.
        public var seriesOn: Bool
        /// Apple's servers, or one of the reader's own accounts, is on: the
        /// device's model answers about one book only.
        public var answererOn: Bool
        /// Signed in to a server that lets this account download.
        public var mayDownload: Bool

        public init(askOn: Bool, seriesOn: Bool, answererOn: Bool, mayDownload: Bool) {
            self.askOn = askOn
            self.seriesOn = seriesOn
            self.answererOn = answererOn
            self.mayDownload = mayDownload
        }

        public var isOpen: Bool { askOn && seriesOn && answererOn && mayDownload }

        public static let closed = Gate(askOn: false, seriesOn: false, answererOn: false, mayDownload: false)
    }

    /// What to do with one earlier book now.
    public enum Action: Sendable, Equatable {
        /// Fetch it, hidden.
        case fetch
        /// Wait: "Download over Wi-Fi only" is on and the connection is
        /// metered. Whatever the size, unlike the reader's own downloads,
        /// which that switch holds back only over
        /// `DownloadManager.meteredAllowance`: a reader who asked to spare
        /// their data did not ask for anything to be fetched for them on it.
        /// The transfer itself agrees once it is made: started without
        /// `readersOwn`, `DownloadManager.holdsForWiFi` keeps it off cellular
        /// under the switch, so one made on Wi-Fi waits if the reader moves
        /// to mobile data.
        case hold
    }

    /// One earlier book to fetch, or to wait for.
    public struct Item: Sendable, Equatable {
        public let book: Book
        public let number: Int
        public let bytes: Int64
        public let action: Action

        public init(book: Book, number: Int, bytes: Int64, action: Action) {
            self.book = book
            self.number = number
            self.bytes = bytes
            self.action = action
        }
    }

    /// Everything the rules are asked of.
    public struct Inputs: Sendable {
        /// The book that has just landed on the device, visibly.
        public var landed: Book
        /// The library: the server's books and the reader's own files.
        public var catalogue: [Book]
        /// Books whose text is on the device already, hidden copies included:
        /// nothing is fetched for a book Ask can already open.
        public var textOnDevice: Set<String>
        /// Books already waiting or on their way, so a second landing does not
        /// ask for them twice.
        public var underWay: Set<String>
        /// Books whose copy the reader removed by hand. Never fetched silently
        /// again; the Ask sheet's card still offers them.
        public var removedByHand: Set<String>
        public var gate: Gate
        /// "Download over Wi-Fi only".
        public var wifiOnly: Bool
        /// The connection is cellular, or a network in Low Data Mode.
        public var metered: Bool

        public init(
            landed: Book, catalogue: [Book], textOnDevice: Set<String>, underWay: Set<String> = [],
            removedByHand: Set<String> = [], gate: Gate, wifiOnly: Bool, metered: Bool,
        ) {
            self.landed = landed
            self.catalogue = catalogue
            self.textOnDevice = textOnDevice
            self.underWay = underWay
            self.removedByHand = removedByHand
            self.gate = gate
            self.wifiOnly = wifiOnly
            self.metered = metered
        }
    }

    /// The earlier books to fetch for `inputs.landed`, nearest first.
    ///
    /// Earlier whole-number books only, as series Ask reads them
    /// (`SeriesGroup.earlierBooks`): no prequels, no novellas, nothing later.
    /// Of those, the ones with no text on the device whose ebook the server
    /// can hand over at a size it states and under `sizeLimit`. A book with no
    /// ebook, an ebook of no stated size, or one too large is left to the Ask
    /// sheet's card, which says what it costs before anything is fetched.
    public static func items(for inputs: Inputs) -> [Item] {
        guard inputs.gate.isOpen, !inputs.landed.isLocal else { return [] }
        let earlier = SeriesGroup.earlierBooks(for: inputs.landed, in: inputs.catalogue) { book in
            inputs.textOnDevice.contains(book.uuid) ? onDevice : nil
        }
        let action = action(wifiOnly: inputs.wifiOnly, metered: inputs.metered)
        return earlier.missingBooks.reversed().compactMap { entry -> Item? in
            let book = entry.book
            guard !book.isLocal,
                  !inputs.removedByHand.contains(book.uuid),
                  !inputs.underWay.contains(book.uuid),
                  let bytes = fetchableBytes(of: book)
            else { return nil }
            return Item(book: book, number: entry.number, bytes: bytes, action: action)
        }
    }

    /// The ebook's size, when it is one this may fetch: servable, of a size
    /// the server states, and under the limit. Nil otherwise.
    public static func fetchableBytes(of book: Book) -> Int64? {
        guard !book.isLocal, book.servableFormats.contains(.ebook),
              let bytes = book.ebook?.$fileSize, bytes > 0, bytes < sizeLimit
        else { return nil }
        return bytes
    }

    /// Fetch now, or wait for an unmetered connection.
    public static func action(wifiOnly: Bool, metered: Bool) -> Action {
        wifiOnly && metered ? .hold : .fetch
    }

    /// Of `candidates`, the books some book the reader has on the device still
    /// needs: an earlier whole-number book of one of `visible`'s series.
    ///
    /// What clean-up keeps. A hidden copy goes when the last later book of its
    /// series that needed it is removed, and not before; an earlier book of
    /// two series, or of a book with two later books on the device, stays for
    /// as long as any of them does.
    ///
    /// - Parameter textOnDevice: as for `items`, so that a series with two
    ///   copies of one book in the library resolves to the copy on the device,
    ///   which is the one a question would open.
    public static func needed(
        _ candidates: Set<String>, byVisible visible: Set<String>, catalogue: [Book],
        textOnDevice: Set<String>,
    ) -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        var needed: Set<String> = []
        for book in catalogue where visible.contains(book.uuid) && !book.isLocal {
            let earlier = SeriesGroup.earlierBooks(for: book, in: catalogue) {
                textOnDevice.contains($0.uuid) ? onDevice : nil
            }
            for entry in earlier.usable where candidates.contains(entry.book.uuid) {
                needed.insert(entry.book.uuid)
            }
            for entry in earlier.missingBooks where candidates.contains(entry.book.uuid) {
                needed.insert(entry.book.uuid)
            }
            if needed == candidates { break }
        }
        return needed
    }

    /// Stands for "this book's text is on the device" in `earlierBooks`, which
    /// asks for a file and is only told whether there is one.
    private static let onDevice = URL(fileURLWithPath: "/")
}
