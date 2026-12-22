import IssaUI
import SwiftUI
import Testing
import UIKit

/// The iPhone's dictionary in a sheet. Its close button dismisses it through
/// UIKit, which SwiftUI is not told of: left there, the sheet's binding stays
/// set and the next Look Up opens nothing.
@MainActor
@Suite("The iPhone's definition", .serialized)
struct DefinitionViewTests {
    /// What presents the sheet, as the reader does.
    @Observable final class Presenter {
        var isPresented = false
        var term = ""
        var closed = 0
    }

    struct Page: View {
        @Bindable var presenter: Presenter
        var body: some View {
            Color.clear.sheet(isPresented: $presenter.isPresented) {
                DefinitionView(term: presenter.term) {
                    presenter.closed += 1
                    presenter.isPresented = false
                }
            }
        }
    }

    /// Waits for something UIKit does in its own time.
    private func until(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0 ..< 200 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        try #require(condition(), what)
    }

    private func dictionary(under controller: UIViewController?) -> UIReferenceLibraryViewController? {
        guard let controller else { return nil }
        if let found = controller as? UIReferenceLibraryViewController { return found }
        return controller.children.lazy.compactMap { dictionary(under: $0) }.first
    }

    @Test("closing it from inside clears the sheet, and the next word opens it again")
    func closesAndOpensAgain() async throws {
        let presenter = Presenter()
        let window = try RootWindowTests.Window(Page(presenter: presenter))
        defer { window.close() }
        // A word any dictionary has, one none has, and the first again.
        for (turn, word) in ["rabbit", "uglification", "rabbit"].enumerated() {
            presenter.term = word
            presenter.isPresented = true
            try await until("turn \(turn): the sheet did not open") {
                dictionary(under: window.host.presentedViewController)?.viewIfLoaded?.window != nil
            }
            // What its close button does.
            try #require(dictionary(under: window.host.presentedViewController)).dismiss(animated: true)
            try await until("turn \(turn): the sheet did not close") { !window.isCovered }
            #expect(!presenter.isPresented, "turn \(turn)")
            #expect(presenter.closed >= turn + 1)
        }
    }

    @Test("closed by the app, it does not close the next one")
    func closedFromOutside() async throws {
        let presenter = Presenter()
        let window = try RootWindowTests.Window(Page(presenter: presenter))
        defer { window.close() }
        presenter.term = "rabbit"
        presenter.isPresented = true
        try await until("the sheet did not open") { dictionary(under: window.host.presentedViewController)?.viewIfLoaded?.window != nil }
        presenter.isPresented = false
        try await until("the sheet did not close") { !window.isCovered }
        presenter.isPresented = true
        try await until("the sheet did not open again") { dictionary(under: window.host.presentedViewController)?.viewIfLoaded?.window != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(presenter.isPresented)
        #expect(window.isCovered)
    }
}
