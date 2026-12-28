/// Why the page on screen moved, said by whatever moved it.
///
/// Every move the app makes lands through `ReaderModel.land(on:at:because:)`,
/// so a rule about moving has one place to be made and one list to be made
/// from: a new reason is a new case here, and a `switch` over them says what
/// it has not thought about.
enum PageMove: String, CaseIterable, Sendable {
    /// The reader turned a page within the chapter.
    case pageTurn
    /// The reader went past the end of a chapter, to the top of the next.
    case nextChapter
    /// The reader went back past the start of a chapter, to the end of the one
    /// before.
    case previousChapter
    /// The book opened: at the place it was put down, or at the front.
    case opened
    /// Go There: the newer place another device had saved.
    case latestPlace
    /// The same place, after the chapter was laid out or set again: a turned
    /// phone, a resized window, a change of type.
    case reflow
    /// The voice went on, and the page went with it.
    case narration
    /// The page went back to the voice, for a reader who had been elsewhere:
    /// the book reopened while it played, or the car handed it over.
    case returnToVoice
    /// A chapter chosen from the contents, or from the car's list of them.
    case contents
    /// A page asked for by its number.
    case pageNumber
    /// A result of Find in Book.
    case search
    /// A passage Ask answered from.
    case askSource
    /// A highlight or a bookmark, from the list of them.
    case mark
    /// A place in the book's sync history.
    case history
    /// A link in the book's own text: a look at another place, which is not the
    /// reader's yet (`LinkVisit`).
    case link
    /// Back from where a link led.
    case linkBack

    /// Whether the page it lands on is the reader's place from then on, so that
    /// a visit is over and the page follows the voice again.
    ///
    /// A place they chose, or the voice's. Not a turn, which may be the first
    /// of the two that make it so (`ReaderModel.readerTurned`), nor a reflow,
    /// which is not a move.
    var makesPageTheReaders: Bool {
        switch self {
        case .opened, .latestPlace, .contents, .pageNumber, .search, .askSource, .mark,
             .history, .narration, .returnToVoice: true
        case .pageTurn, .nextChapter, .previousChapter, .reflow, .link, .linkBack: false
        }
    }
}

/// A page the reader was put on, and why.
struct PageLanding: Equatable, Sendable {
    let reason: PageMove
    let key: ReaderModel.PageKey
    /// The character the page was found from, in the chapter's own text: the
    /// sentence, the mark, the words looked for. Nil when the move was to a
    /// page and not to anything on it.
    ///
    /// A page needs only the page it is on. Kept because the line itself is
    /// what a page that scrolls has to be put at: landing on the top of the
    /// page the line is on would move the reader back by up to a screen.
    let offset: Int?
    /// Counts the landings of one open book, so that a second jump to the same
    /// place is a second landing and not the first one unchanged.
    let serial: Int
}
