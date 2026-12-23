#if os(iOS)
import SwiftUI
import UIKit

/// The system's dictionary, for the reader's Look Up, to be shown in a sheet.
///
/// It is the system's own screen, with its own button to close it, its own way
/// to Settings for a dictionary and its own words for a term it has none for. Apple
/// asks that nothing be read out of it or drawn in its place
/// (`UIReferenceLibraryViewController`), so the app only says which word.
///
/// Show it whether or not `hasEntry(for:)` finds anything: on a phone with no
/// dictionary downloaded nothing has an entry, and this screen is where one is
/// offered.
public struct DefinitionView: UIViewControllerRepresentable {
    private let term: String
    private let onDone: () -> Void

    /// - Parameters:
    ///   - term: the word or phrase.
    ///   - onDone: the screen has been closed: by its own button, by a swipe,
    ///     or by itself on the way to Settings. Clear what presents the sheet, or it will not open again.
    ///     May be called more than once for one closing.
    public init(term: String, onDone: @escaping () -> Void) {
        self.term = term
        self.onDone = onDone
    }

    /// Whether a dictionary on this device has the term. For choosing between
    /// a phrase and the word in it (`LookUpTerm.chosen(where:)`), when the
    /// reader asks and never while a view is being drawn: it reads the
    /// dictionaries.
    @MainActor
    public static func hasEntry(for term: String) -> Bool {
        UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: term)
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        Dictionary(term: term, onDone: onDone)
    }

    public func updateUIViewController(_ controller: UIViewController, context: Context) {
        (controller as? Dictionary)?.onDone = onDone
    }

    /// The system's screen, saying when it closes.
    ///
    /// Its close button dismisses it through UIKit, and SwiftUI, which put the
    /// sheet up, is not told: its binding would stay set, and setting it again
    /// for the next word would open nothing.
    private final class Dictionary: UIReferenceLibraryViewController {
        var onDone: () -> Void

        init(term: String, onDone: @escaping () -> Void) {
            self.onDone = onDone
            super.init(term: term)
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError() }

        override func dismiss(animated: Bool, completion: (() -> Void)? = nil) {
            // Something of its own is over it, and that is what is closing.
            guard presentedViewController == nil else {
                super.dismiss(animated: animated, completion: completion)
                return
            }
            onDone()
            // What it does next, which for Manage Dictionaries is to open
            // Settings, waits on this.
            completion?()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // Gone, rather than covered by a screen of its own.
            if presentedViewController == nil { onDone() }
        }
    }
}
#endif
