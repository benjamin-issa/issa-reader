import SwiftUI

// A cover is anything a screen lays over itself that is not a screen of the
// stack: a question, a sheet. When the app is taken to what is playing, each
// is closed first, and the stack is changed once they say they have gone
// (`WatchRouter`): a screen pushed under a sheet on its way down can be lost,
// and a back swipe made while the two move at once can take the wearer
// further back than the screen they meant to leave. So a cover says when it
// is up and when it has gone, and closes when the app asks
// (`WatchAppModel.coverDismissals`).
//
// Said twice for a sheet: by whoever presents it, as soon as it is asked to
// open or close, and by what it shows, as that comes and, once the sheet is
// all the way down, goes.

extension View {
    /// A question or a sheet the wearer opens with `isPresented`: said to the
    /// app as up and gone, and closed when the app asks.
    func watchCover(_ id: String, isPresented: Binding<Bool>) -> some View {
        modifier(WatchCoverModifier(id: id, isOpen: isPresented.wrappedValue) {
            isPresented.wrappedValue = false
        })
    }

    /// A sheet the wearer opens for an item: said to the app as up and gone,
    /// and closed when the app asks.
    func watchCover<Item>(_ id: String, item: Binding<Item?>) -> some View {
        modifier(WatchCoverModifier(id: id, isOpen: item.wrappedValue != nil) {
            item.wrappedValue = nil
        })
    }

    /// What a sheet shows: up from when it appears to when it has gone, which
    /// is once the sheet has finished going down.
    ///
    /// - Parameter byWearer: false for the app's own sheets, which come up
    ///   without the wearer doing anything.
    func watchCoverShown(_ id: String, byWearer: Bool = true) -> some View {
        modifier(WatchCoverContentModifier(id: id, byWearer: byWearer))
    }
}

private struct WatchCoverModifier: ViewModifier {
    /// The app, where there is one: a fixture's screen stands alone.
    @Environment(WatchAppModel.self) private var model: WatchAppModel?
    let id: String
    let isOpen: Bool
    let close: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isOpen, initial: true) { _, open in
                model?.coverChanged(id, isOpen: open, byWearer: true)
            }
            .onChange(of: model?.coverDismissals) {
                if isOpen { close() }
            }
            // Gone with its screen, it is no longer up; back with it, it is.
            .onDisappear { model?.coverChanged(id, isOpen: false, byWearer: true) }
            .onAppear { if isOpen { model?.coverChanged(id, isOpen: true, byWearer: true) } }
    }
}

private struct WatchCoverContentModifier: ViewModifier {
    @Environment(WatchAppModel.self) private var model: WatchAppModel?
    let id: String
    let byWearer: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { model?.coverChanged(id, isOpen: true, byWearer: byWearer) }
            .onDisappear { model?.coverChanged(id, isOpen: false, byWearer: byWearer) }
    }
}
