#if os(iOS)
import IssaRender
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// UIKit owns the fold and its gesture. Issa still owns the pages and the
/// reading position, which changes only when a swipe actually completes.
struct PageCurlView: UIViewControllerRepresentable {
    let model: ReaderModel
    let turner: PageTurner
    let page: PageTrackPage
    let key: ReaderModel.PageKey
    let allowsGestures: Bool
    let toolbar: AnyView?
    let footer: AnyView?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        // UIKit lets the ink on the front show through the back of a single leaf.
        controller.isDoubleSided = false
        controller.view.semanticContentAttribute = .forceLeftToRight
        context.coordinator.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        private struct Sheet: View {
            let page: PageTrackPage
            let toolbar: AnyView?
            let footer: AnyView?

            var body: some View {
                page.overlay(alignment: .top) {
                    toolbar
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .bottom) {
                    footer
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }

        /// Reserve the same leading strip as the other turn styles. This
        /// recognizer only makes the curl pan fail for touches in that strip.
        private final class DismissEdge: UIGestureRecognizer {
            override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
                guard let touch = touches.first else { return }
                state = touch.location(in: view).x <= PageTurn.dismissEdge ? .recognized : .failed
            }

            override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        }

        private final class Page: UIHostingController<Sheet> {
            let forward: Bool?

            init(_ content: Sheet, forward: Bool? = nil) {
                self.forward = forward
                super.init(rootView: content)
                safeAreaRegions = []
                view.backgroundColor = UIColor(content.page.paper)
                view.isAccessibilityElement = false
                view.accessibilityElementsHidden = true
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }

            func update(_ content: Sheet) {
                let paperChanged = rootView.page.paper != content.page.paper
                rootView = content
                if paperChanged { view.backgroundColor = UIColor(content.page.paper) }
            }
        }

        private struct Turn {
            let forward: Bool
            let carriesNarration: Bool
            let edgeTapDirection: Bool?
            let isRepeatedEdgeTap: Bool
            let onCommitted: (() -> Void)?
        }

        private var reader: PageCurlView
        private weak var controller: UIPageViewController?
        private var displayed: Page?
        private var displayedKey: ReaderModel.PageKey?
        private var interactiveOrigin: ReaderModel.PageKey?
        private var isTurning = false
        private var requests: [Turn] = []
        private var activeEdgeTapDirection: Bool?
        private var navigationTask: Task<Void, Never>?

        init(_ reader: PageCurlView) {
            self.reader = reader
        }

        func attach(_ controller: UIPageViewController) {
            self.controller = controller
            show(reader.page, at: reader.key)
            controller.delegate = self
            controller.dataSource = self
            let dismissEdge = DismissEdge()
            dismissEdge.cancelsTouchesInView = false
            dismissEdge.delaysTouchesEnded = false
            controller.view.addGestureRecognizer(dismissEdge)
            for gesture in controller.gestureRecognizers where gesture is UIPanGestureRecognizer {
                gesture.require(toFail: dismissEdge)
            }
            reader.turner.curl = self
            updateGestures()
        }

        func detach() {
            navigationTask?.cancel()
            if let controller { ISSASetPageCurlPaper(controller.view, nil) }
            if reader.turner.curl === self {
                let turner = reader.turner
                turner.curl = nil
                Task { @MainActor in
                    if turner.curl == nil { turner.curlIsAnimating = false }
                }
            }
            controller?.dataSource = nil
            controller?.delegate = nil
            controller = nil
        }

        func update(_ reader: PageCurlView) {
            self.reader = reader
            guard !isTurning else { return }
            show(reader.page, at: reader.key)
            updateGestures()
        }

        private func show(_ page: PageTrackPage, at key: ReaderModel.PageKey) {
            guard let controller else { return }
            let sheet = Sheet(page: page, toolbar: reader.toolbar, footer: reader.footer)
            let paper = UIColor(page.paper)
            ISSASetPageCurlPaper(controller.view, paper)
            let destination: Page
            if let displayed, displayedKey == key {
                destination = displayed
                destination.update(sheet)
            } else {
                destination = Page(sheet)
                displayed = destination
                displayedKey = key
            }
            if controller.viewControllers?.first !== destination {
                controller.setViewControllers([destination], direction: .forward, animated: false)
            }
            controller.view.backgroundColor = paper
        }

        private func updateGestures() {
            let enabled = reader.allowsGestures && !isTurning
            for gesture in controller?.gestureRecognizers ?? [] {
                // Issa already handles edge taps and double-tap to play.
                gesture.isEnabled = enabled && !(gesture is UITapGestureRecognizer)
            }
        }

        private func neighbour(of viewController: UIViewController, forward: Bool) -> UIViewController? {
            guard (!isTurning || interactiveOrigin != nil), reader.allowsGestures, viewController === displayed,
                  displayedKey == reader.model.pageKey else { return nil }
            switch reader.model.neighbourPreview(forward: forward) {
            case let .page(snapshot):
                return makePage(with: snapshot, forward: forward)
            case .pending:
                reader.model.prefetchNeighbours()
                return makePage(with: nil, forward: forward)
            case .none:
                return nil
            }
        }

        func pageViewController(
            _ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            neighbour(of: viewController, forward: false)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            neighbour(of: viewController, forward: true)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            interactiveOrigin = displayedKey
            isTurning = true
            reader.turner.curlIsAnimating = true
            reader.model.clearSelection()
        }

        func pageViewController(
            _ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController], transitionCompleted completed: Bool
        ) {
            let origin = interactiveOrigin
            interactiveOrigin = nil
            // UIKit is still delivering its delegate callback. Swap controllers
            // or launch the next queued turn once it returns to the run loop.
            navigationTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                if completed, let origin,
                   let destination = controller?.viewControllers?.first as? Page,
                   let forward = destination.forward {
                    updateGestures()
                    let advanced = await reader.turner.commitCurl(
                        from: origin, forward: forward, carriesNarration: false)
                    if advanced {
                        displayed = destination
                        displayedKey = reader.model.pageKey
                    }
                }
                finishTurn()
            }
        }

        func requestTurn(forward: Bool, carriesNarration: Bool, isEdgeTap: Bool, onCommitted: (() -> Void)?) {
            let previousEdgeTap = requests.isEmpty ? activeEdgeTapDirection : requests.last?.edgeTapDirection
            requests.append(Turn(forward: forward, carriesNarration: carriesNarration,
                                 edgeTapDirection: isEdgeTap ? forward : nil,
                                 isRepeatedEdgeTap: isEdgeTap && previousEdgeTap == forward, onCommitted: onCommitted))
            startNextTurn()
        }

        private func startNextTurn() {
            guard !isTurning, controller != nil, !requests.isEmpty else { return }
            let request = requests.removeFirst()
            isTurning = true
            activeEdgeTapDirection = request.edgeTapDirection
            updateGestures()
            navigationTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                let source = reader.model.pageKey
                show(reader.page.replacingSnapshot(with: reader.model.currentSnapshot()), at: source)
                let advanced = await reader.turner.commitCurl(
                    from: source, forward: request.forward, carriesNarration: request.carriesNarration)
                guard let controller, !Task.isCancelled else { return }
                request.onCommitted?()
                guard advanced else {
                    finishTurn()
                    return
                }
                let destination = makePage(with: reader.model.currentSnapshot())
                displayed = destination
                displayedKey = reader.model.pageKey
                reader.turner.curlIsAnimating = true
                // Keep UIKit transitions serial while letting a burst of edge taps catch up.
                ISSASetPageCurlRepeatingEdgeTap(controller.view, request.isRepeatedEdgeTap)
                controller.setViewControllers([destination], direction: request.forward ? .forward : .reverse,
                                              animated: true) { [weak self] _ in
                    Task { @MainActor in self?.finishTurn() }
                }
            }
        }

        private func finishTurn() {
            guard let controller else { return }
            ISSASetPageCurlRepeatingEdgeTap(controller.view, false)
            isTurning = false
            activeEdgeTapDirection = nil
            reader.turner.curlIsAnimating = false
            show(reader.page.replacingSnapshot(with: reader.model.currentSnapshot()), at: reader.model.pageKey)
            updateGestures()
            startNextTurn()
        }

        private func makePage(with snapshot: PageSnapshot?, forward: Bool? = nil) -> Page {
            Page(Sheet(page: reader.page.replacingSnapshot(with: snapshot), toolbar: reader.toolbar,
                       footer: reader.footer),
                 forward: forward)
        }
    }
}
#endif
