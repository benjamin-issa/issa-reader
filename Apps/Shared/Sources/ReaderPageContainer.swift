import IssaRender
import SwiftUI

/// What the page is held in: a track that turns one page at a time, or the two
/// pages of a spread.
///
/// Only the paper. What a touch on it does, what VoiceOver makes of it and
/// what is drawn over it are attached by `ReaderView`, and are the same for
/// each. A page held some other way is another branch here.
struct ReaderPageContainer: View {
    let model: ReaderModel
    let turner: PageTurner
    /// Where the pages stand, for the spread, which draws each at its own
    /// place. The same value places the touches.
    let placement: PagePlacement
    /// One page's text, inside its margins.
    let pageSize: CGSize
    /// The whole width there is, margins included.
    let width: CGFloat
    /// The margins one page is drawn inside. A spread has the top and bottom of
    /// them; its sides are in `placement`.
    let margins: EdgeInsets
    let allowsCurlGestures: Bool
    let curlTopExtension: CGFloat
    let curlBottomExtension: CGFloat
    let curlToolbar: AnyView?
    let curlFooter: AnyView?

    var body: some View {
        if model.isScrolling {
            // Only the room for it, and what VoiceOver makes of the page, which
            // is attached to this. The chapter itself is `ReaderScrollView`,
            // which takes touches of its own and so is laid over the ones a
            // page that turns has.
            Color.clear.frame(width: width, height: pageSize.height + margins.top + margins.bottom)
        } else if let facing = placement.facingOrigin {
            // Two pages, mirrored around the fold rather than the window.
            ReaderSpreadView(
                model: model, pageSize: pageSize,
                leftX: placement.origin.x, rightX: facing.x, width: width,
                insets: EdgeInsets(top: margins.top, leading: 0, bottom: margins.bottom, trailing: 0),
            )
        } else {
            // Each page carries its margins with it, so a turning page
            // takes the whole width of the reader across rather than
            // being cut by a margin that stays put.
            //
            // And the top margin, where there is no bar standing in for it —
            // which is the Mac, and iPhone Duo's rail. It has to be drawn as
            // well as reserved: `ReaderChrome.topReserve` takes it out of the
            // page's height budget, and if nothing then puts it on screen the
            // page simply sits that much higher, back under the toolbar with
            // the space spent at the bottom instead.
            PageTrackView(
                model: model,
                turner: turner,
                pageSize: pageSize,
                insets: margins,
                allowsCurlGestures: allowsCurlGestures,
                curlTopExtension: curlTopExtension,
                curlBottomExtension: curlBottomExtension,
                curlToolbar: curlToolbar,
                curlFooter: curlFooter,
            )
        }
    }
}
