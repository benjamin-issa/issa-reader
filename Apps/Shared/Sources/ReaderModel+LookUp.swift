import Foundation
import IssaRender

/// Look Up: the word a reader pressed, and what a dictionary is asked for.
extension ReaderModel {
    /// What Look Up would ask a dictionary for, or nil where there is no one
    /// thing to ask about: nothing is selected, or a passage nobody pressed.
    var lookUpTerm: LookUpTerm? {
        guard let selection, let layout else { return nil }
        return LookUpTerm(in: layout.attributedText.string, selection: selection, pressed: selectionAnchor)
    }

    /// Settles what is looked up, and draws the selection down to it, so that
    /// the page shows which word the definition is of.
    ///
    /// A press selects the sentence round it, and a sentence is never handed to
    /// a dictionary: it is Apple's, and a sentence of the book is not its to
    /// have.
    ///
    /// - Parameter hasEntry: whether the dictionary knows a term. Asked when
    ///   the reader presses the button and not before, as it takes a moment.
    func lookUp(where hasEntry: (String) -> Bool) -> LookUpTerm.Candidate? {
        guard let found = lookUpTerm?.chosen(drawn: selectionIsDrawn, where: hasEntry) else { return nil }
        narrowSelection(to: found.range)
        return found
    }
}
