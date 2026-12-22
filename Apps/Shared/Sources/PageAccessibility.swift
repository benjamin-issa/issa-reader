#if os(tvOS)
// For `AccessibilityNotification.PageScrolled`: UIKit's own page-scrolled
// notification is declared for iOS and watchOS only, so the television has no
// other way to say that a page turned.
import Accessibility
#endif
import IssaCore
import IssaRender
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// What VoiceOver makes of a drawn page.
///
/// Split out because it is the whole accessible surface of the reader: a Canvas
/// is a picture, so unless the text and every action are stated here, none of
/// them exist for a reader using VoiceOver.
struct PageAccessibility: ViewModifier {
    let model: ReaderModel
    /// Makes a turn: the page turner, so a turn from the rotor is made, carried
    /// and announced like any other. See `turn(forward:)`.
    let onTurn: (Bool) -> Void
    #if !os(tvOS)
    /// Follows a link on the page, as a tap on it does.
    let onLink: (ChapterLink) -> Void
    #endif

    func body(content: Content) -> some View {
        content
            .accessibilityElement()
            .accessibilityLabel(model.spokenPageText)
            .accessibilityValue(model.spokenPagePosition)
            // Naming the rotor, because that is the gesture that actually works
            // here. An earlier version promised a vertical swipe, which turns no
            // page on any platform this ships to.
            .accessibilityHint("Use the Actions rotor to turn pages or mark this one")
            .accessibilityTextContentType(.narrative)
            // A three-finger swipe is what people try in every other paged app.
            .accessibilityScrollAction { edge in
                switch edge {
                case .top, .leading: turn(forward: false)
                default: turn(forward: true)
                }
            }
            // The canvas still carries a tap gesture for sighted readers, and
            // SwiftUI would otherwise synthesise activation from it — a
            // double-tap would start narration at the page's centre. Claiming
            // the default action makes activation mean something sensible.
            .accessibilityAction { turn(forward: true) }
            .accessibilityAction(named: "Next page") { turn(forward: true) }
            .accessibilityAction(named: "Previous page") { turn(forward: false) }
            // Named for what it will actually do, since it is a toggle: an
            // action offered as "Bookmark this page" that silently deletes the
            // bookmark already there is the worst kind of surprise.
            .accessibilityAction(named: model.isPageBookmarked ? "Remove bookmark" : "Bookmark this page") {
                model.toggleBookmark()
            }
            // Not on the television, which has no pasteboard at all — see the
            // header of `Clipboard`, where `copy` compiles to nothing. The
            // action was offered there and silently did nothing, and a rotor
            // entry that answers a deliberate double-tap with silence is worse
            // than one that was never listed.
            #if !os(tvOS)
            .accessibilityAction(named: "Copy page") {
                Clipboard.copy(model.spokenPageText)
            }
            #endif
            .accessibilityActions {
                #if !os(tvOS)
                // The page is one element, so a link in it is something nobody
                // can touch: each is named here instead, in reading order.
                ForEach(model.shownLinks) { link in
                    Button(model.spokenName(of: link)) { onLink(link) }
                }
                if let back = model.visitReturnTitle {
                    Button(back) { Task { await model.returnFromVisit() } }
                }
                #endif
                // The end of a chapter that scrolls is not gone past by reading
                // on, so the way past it has a name. The page's own actions stop
                // there.
                if model.isScrolling {
                    ForEach([true, false], id: \.self) { forward in
                        if model.hasChapter(forward: forward) {
                            Button(forward ? "Next chapter" : "Previous chapter") { turnChapter(forward: forward) }
                        }
                    }
                }
                // Selection is made with a long press and a drag, which
                // VoiceOver consumes — so highlighting, and playing a sentence,
                // are otherwise unreachable. These act on the top of the page.
                if model.hasNarration {
                    Button("Play from this page") { Task { await model.playFirstSentenceOnPage() } }
                }
                ForEach(Annotation.Tint.allCases, id: \.self) { tint in
                    Button("Highlight page in \(tint.title)") {
                        model.annotatePage(tint: tint)
                    }
                }
            }
    }

    /// Every page turn VoiceOver can make, spelled once.
    ///
    /// Each caller turns with `carriesNarration: true`, not as a tap does. On
    /// the television `TVReaderStyle` forces `followNarration` on, because
    /// there the page *is* the scrubber — so a turn that moves the page without
    /// seeking the voice is snapped straight back at the next sentence
    /// boundary, and a reader using VoiceOver could not move forward at all.
    ///
    /// It changes the phone and the Mac in exactly one case, and deliberately: a
    /// page turned from the rotor while narration is playing takes the voice
    /// with it. A tap leaves the voice behind because the phone has a scrubber
    /// and a sentence to tap, and a reader using VoiceOver has neither —
    /// selection is a long press and a drag, which VoiceOver consumes, and that
    /// is the very reason these actions exist. A paused book still turns
    /// silently, here as everywhere. See
    /// `ReaderModel.narrationTargetOnVisiblePage()`.
    private func turn(forward: Bool) {
        onTurn(forward)
    }

    private func turnChapter(forward: Bool) {
        Task {
            if await model.turnChapter(forward: forward) { Self.announcePage(model) }
        }
    }

    /// Says where the reader has landed.
    ///
    /// A label that changes under an already-focused element is not spoken —
    /// that is what `updatesFrequently` exists for — so a page turn made from
    /// the rotor would otherwise be met with silence.
    @MainActor
    static func announcePage(_ model: ReaderModel) {
        #if os(tvOS)
        // `UIAccessibilityPageScrolledNotification` is declared for iOS and
        // watchOS only, so the branch below is genuinely unavailable here and
        // every turn on the television was silent. The Accessibility
        // framework's own spelling of the same notification is on tvOS from 17,
        // and this app's floor is 26.
        AccessibilityNotification.PageScrolled(model.spokenPagePosition).post()
        #elseif canImport(UIKit)
        UIAccessibility.post(notification: .pageScrolled, argument: model.spokenPagePosition)
        #endif
    }
}
