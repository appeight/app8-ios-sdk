import UIKit

/// Container view controller that manages a navigation stack for a single flow.
@MainActor
final class FlowViewController: UIViewController, UIAdaptivePresentationControllerDelegate {

    private let flow: DSL.Model.App.Navigation.Flow
    private let screenLoader: ScreenLoaderProtocol
    private let appService: App8Service
    private let context: App8Context

    private var navController: UINavigationController?

    /// Owns the navigation controller's delegate duties: custom push/pop
    /// transitions, screen-context notifications, and interactive-pop gestures.
    /// Retained here because `UINavigationController.delegate` is weak.
    private let navTransitionCoordinator = App8NavTransitionCoordinator()

    /// Set when the start screen is a tabBarScreen.
    private var tabBarScreenController: TabBarScreenViewController?

    init(flow: DSL.Model.App.Navigation.Flow, screenLoader: ScreenLoaderProtocol, appService: App8Service, context: App8Context) {
        self.flow = flow
        self.screenLoader = screenLoader
        self.appService = appService
        self.context = context

        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The top screen decides the status bar style (its `userInterfaceStyle`).
    override var childForStatusBarStyle: UIViewController? { navController ?? tabBarScreenController }
    override var childForStatusBarHidden: UIViewController? { navController ?? tabBarScreenController }

    override func viewDidLoad() {
        super.viewDidLoad()
    }

    /// Set up the flow with its start screen, choosing navigation controller vs tab bar.
    func setup(with startScreenComponent: DSL.Model.Component.`Any`) async throws {
        if case .key(.tabBarScreen) = startScreenComponent.type,
           let entity: DSL.Model.Component.TabBarScreen.Entity = startScreenComponent.asConcreteEntity() {
            let tabBarVC = TabBarScreenViewController(
                tabBarContent: DSL.Model.TabBarContent(
                    tabs: entity.content.tabs,
                    initialTab: entity.content.initialTab,
                    tintColor: entity.content.tintColor,
                    unselectedColor: entity.content.unselectedColor,
                    badgeColor: entity.content.badgeColor,
                    badgeTextColor: entity.content.badgeTextColor,
                    style: entity.content.tabBarStyle,
                    barStyle: entity.content.barStyle,
                    selectionIndicatorColor: entity.content.selectionIndicatorColor,
                    tabTransition: entity.content.tabTransition
                ),
                screenLoader: screenLoader,
                appService: appService,
                context: context
            )
            try await tabBarVC.setupTabs()
            embedTabBar(tabBarVC)
            self.tabBarScreenController = tabBarVC
        } else {
            let navController = App8NavigationController()
            navController.setNavigationBarHidden(true, animated: false)
            navTransitionCoordinator.attach(to: navController)
            embedNavigationController(navController)
            self.navController = navController

            let screenVC = await appService.renderScreen(startScreenComponent, screenId: flow.startScreen)
            navController.pushViewController(screenVC, animated: false)
        }
    }

    private func embedNavigationController(_ navController: UINavigationController) {
        addChild(navController)
        view.addSubview(navController.view)
        navController.view.frame = view.bounds
        navController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        navController.didMove(toParent: self)
    }

    private func embedTabBar(_ tabBarVC: TabBarScreenViewController) {
        addChild(tabBarVC)
        view.addSubview(tabBarVC.view)
        tabBarVC.view.frame = view.bounds
        tabBarVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tabBarVC.didMove(toParent: self)
    }

    // MARK: - Navigation API

    func pushScreen(
        id: String,
        params: [String: Any] = [:],
        transition: DSL.Model.ScreenTransition.Resolved? = nil,
        animated: Bool = true
    ) async throws {
        guard let navController = navController, !tabBarOnTop else {
            // With a tab bar on top, navigation is handled by TabBarScreenViewController.
            return
        }

        let screenComponent = try await screenLoader.loadScreen(id: id)
        let screenVC = await appService.renderScreen(screenComponent, screenId: id, params: params.isEmpty ? nil : params)

        // Precedence: action transition → target screen default → app default.
        let resolved = transition ?? resolveDefaultTransition(for: screenComponent)
        pushScreen(screenVC, on: navController, transition: resolved, animated: animated)
    }

    /// Apply the resolved transition and push. `.custom` registers an animator
    /// on the coordinator; `.none` pushes instantly; `.system`/nil use UIKit's
    /// native push.
    private func pushScreen(
        _ screenVC: UIViewController,
        on navController: UINavigationController,
        transition: DSL.Model.ScreenTransition.Resolved?,
        animated: Bool
    ) {
        switch transition?.kind {
        case .some(.nativeZoom):
            NativeZoomTransition.push(screenVC, on: navController, transition: transition!, coordinator: navTransitionCoordinator, logger: context.logger)
        case .some(.custom), .some(.shared):
            navTransitionCoordinator.register(transition, for: screenVC)
            navController.pushViewController(screenVC, animated: true)
        case .some(.none):
            navController.pushViewController(screenVC, animated: false)
        default:   // .some(.system) or nil → UIKit's native push
            navController.pushViewController(screenVC, animated: animated)
        }
    }

    /// Screen-level default → app-level default. Returns nil when neither is set
    /// (caller falls back to UIKit's native push).
    private func resolveDefaultTransition(
        for screenComponent: DSL.Model.Component.`Any`
    ) -> DSL.Model.ScreenTransition.Resolved? {
        let animationResolver = context.animationResolver ?? { _ in nil }
        let screenEntity: DSL.Model.Component.ConcreteEntity<DSL.Model.Component.View.C>? =
            screenComponent.asConcreteEntity()
        if let inline = screenEntity?.content.transition?.screenOrNil?.inlineOrNil {
            return DSL.Model.ScreenTransition.resolve(inline, animationResolver: animationResolver)
        }
        if let appDefault = context.appDefaultTransition {
            return DSL.Model.ScreenTransition.resolve(appDefault, animationResolver: animationResolver)
        }
        return nil
    }

    /// Pushes an already built screen (a context menu's) with `transition`.
    func pushBuiltScreen(_ screenVC: UIViewController, transition: DSL.Model.ScreenTransition.Resolved?) {
        guard let navController, !tabBarOnTop else { return }
        pushScreen(screenVC, on: navController, transition: transition, animated: true)
    }

    /// Pushes a screen built ahead (context menu preview tap) at once, with
    /// no transition. False when this flow has no stack of its own (a tab
    /// bar handles it) or is busy.
    func pushPrepared(_ screenVC: UIViewController) -> Bool {
        guard let navController, !tabBarOnTop, presentedModal == nil, navController.transitionCoordinator == nil else { return false }
        UIView.performWithoutAnimation { navController.pushViewController(screenVC, animated: false) }
        return true
    }

    // MARK: - Push above the tab bar

    /// True while the tab bar screen is what this flow shows (it handles
    /// pushes and pops on its tabs' stacks).
    private var tabBarOnTop: Bool {
        guard let tabBarVC = tabBarScreenController else { return false }
        return navController == nil || navController?.topViewController === tabBarVC
    }

    /// True while a screen pushed with `over: "tabs"` covers the tab bar screen.
    var coversTabBar: Bool { tabBarScreenController != nil && navController != nil && !tabBarOnTop }

    /// `over: "tabs"` (navigation.md, Push above the tab bar): the stack that
    /// holds the tab bar screen, made on the first such push (the tab bar
    /// moves into it without leaving the window). Nil without a tab bar
    /// screen, so the push goes where it always did.
    private func stackOverTabs() -> UINavigationController? {
        guard let tabBarVC = tabBarScreenController else { return nil }
        if let navController { return navController }
        let nav = App8NavigationController()
        nav.setNavigationBarHidden(true, animated: false)
        navTransitionCoordinator.attach(to: nav)
        addChild(nav)
        nav.view.frame = view.bounds
        nav.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(nav.view, aboveSubview: tabBarVC.view)
        tabBarVC.willMove(toParent: nil)
        tabBarVC.removeFromParent()
        nav.setViewControllers([tabBarVC], animated: false)
        nav.view.layoutIfNeeded()
        nav.didMove(toParent: self)
        navController = nav
        return nav
    }

    /// A push with `over: "tabs"`: on the flow's stack, over the tab bar
    /// screen; false when there is no tab bar screen (the caller pushes as usual).
    func pushOverTabs(id: String, params: [String: Any], transition: DSL.Model.ScreenTransition.Resolved?, prepared: UIViewController? = nil) async throws -> Bool {
        guard tabBarScreenController != nil else { return false }
        let screenVC: UIViewController
        var resolved = transition
        if let prepared {
            screenVC = prepared
        } else {
            let component = try await screenLoader.loadScreen(id: id)
            screenVC = await appService.renderScreen(component, screenId: id, params: params.isEmpty ? nil : params)
            resolved = transition ?? resolveDefaultTransition(for: component)
        }
        guard let nav = stackOverTabs() else { return false }
        pushScreen(screenVC, on: nav, transition: resolved, animated: true)
        return true
    }

    func popScreen(animated: Bool = true) {
        navController?.popViewController(animated: animated)
    }

    func popToRoot(animated: Bool = true) {
        navController?.popToRootViewController(animated: animated)
    }

    /// The currently visible ScreenViewController in this flow's managed hierarchy.
    var visibleScreenViewController: ScreenViewController? {
        if let tabBarVC = tabBarScreenController, !coversTabBar {
            guard tabBarVC.selectedIndex < tabBarVC.viewControllers?.count ?? 0,
                  let selectedNav = tabBarVC.viewControllers?[tabBarVC.selectedIndex] as? UINavigationController
            else { return nil }
            return selectedNav.topViewController as? ScreenViewController
        }
        return navController?.topViewController as? ScreenViewController
    }

    var stackDepth: Int {
        navController?.viewControllers.count ?? 0
    }

    // MARK: - Modal Presentation

    /// The modals presented over the flow, bottom first: a sheet, popup or
    /// full-screen modal may be presented from any modal (navigation.md,
    /// Modal over a modal). `dismiss` closes the top one; routes close all.
    private(set) var modals: [ModalViewController] = []

    /// The modal on top, if any.
    var presentedModal: ModalViewController? { modals.last }

    /// Forgets `modal` and every modal above it (they went with it). The
    /// lowest one hands its result to the action that opened it (`onResult`,
    /// navigation.md "Result from a modal"); the ones above it hand nothing.
    private func dropModal(_ modal: ModalViewController) {
        guard let i = modals.firstIndex(where: { $0 === modal }) else { return }
        let lowest = modals[i]
        modals.removeSubrange(i...)
        NotificationCenter.default.post(name: .app8ScreenContextChanged, object: nil)
        if let onResult = lowest.onResult, !lowest.closesWithoutResult {
            lowest.onResult = nil
            onResult(lowest.pendingResult)
        }
    }

    /// Where the next modal is presented from: the top modal, else the flow.
    private var modalPresenter: UIViewController { modals.last ?? self }

    func presentModal(
        screenId: String,
        params: [String: Any],
        style: ModalPresentationStyle,
        detents: [DSL.Model.Action.SheetDetent]?,
        grabber: Bool? = nil,
        appBackground: Bool = true,
        transition: DSL.Model.ScreenTransition.Resolved? = nil,
        animated: Bool = true,
        onFailure: (@MainActor () -> Void)? = nil,
        onResult: (@MainActor (Any?) -> Void)? = nil
    ) async throws {
        // An anchored popup opens only beside an anchor on screen.
        var transition = transition
        var liftedAnchor: UIView?
        if let anchor = transition?.presentation?.anchor {
            guard let frame = anchorFrame(of: anchor) else {
                context.logger.warning("presentation.anchor: \(anchor.component.map { "component '\($0)'" } ?? anchor.tab.map { "tab '\($0)'" } ?? "nothing") is not on screen; the popup does not open")
                onFailure?()
                return
            }
            transition?.presentation?.anchorFrame = frame
            if transition?.presentation?.lift == true, let lifted = liftSnapshot(of: anchor) {
                liftedAnchor = lifted.view
                transition?.presentation?.liftSnapshotFrame = lifted.frame
            }
        }
        let screenComponent = try await screenLoader.loadScreen(id: screenId)
        let screenVC = await appService.renderScreen(screenComponent, screenId: screenId, params: params.isEmpty ? nil : params)

        // Modal container with its own nav stack.
        let modalVC = ModalViewController(
            rootScreenVC: screenVC,
            screenLoader: screenLoader,
            appService: appService,
            params: params.isEmpty ? nil : params,
            context: context
        )
        modalVC.drawsAppBackground = appBackground
        modalVC.onResult = onResult

        if let transition, transition.kind == .nativeZoom, let zoom = transition.nativeZoom {
            // Native zoom out of an element on the visible screen.
            switch style {
            case .sheet, .pageSheet: modalVC.modalPresentationStyle = .pageSheet
            case .formSheet: modalVC.modalPresentationStyle = .formSheet
            default: modalVC.modalPresentationStyle = .fullScreen
            }
            let presenting = presentedModal?.topScreenViewController ?? visibleScreenViewController
            if !NativeZoomTransition.apply(to: modalVC, zoom: zoom, presentingScreen: presenting, logger: context.logger) {
                modalVC.modalTransitionStyle = .crossDissolve
            }
        } else if style == .custom, let transition, transition.isAnimated {
            // Engine-driven custom modal transition.
            let manager = App8TransitionManager(resolved: transition)
            modalVC.modalPresentationStyle = .custom
            modalVC.transitioningDelegate = manager
            modalVC.transitionManager = manager   // strong retention (delegate is weak)
            manager.requestDismiss = { [weak modalVC] in modalVC?.dismiss(animated: true) }
            manager.liftSnapshot = liftedAnchor
            manager.onDismissCompleted = { [weak self, weak modalVC] in
                guard let self, let modalVC else { return }
                self.dropModal(modalVC)
            }
            if let presentation = transition.presentation, presentation.lift, let anchor = presentation.anchor,
               let frame = presentation.anchorFrame {
                // A tap on the lifted anchor closes the popup and goes on to the anchor.
                manager.onAnchorTap = { [weak self, weak modalVC] in
                    modalVC?.dismiss(animated: true) {
                        guard let self else { return }
                        if let tab = anchor.tab {
                            self.tabBarScreenController?.tapTabFromAnchor(tab)
                        } else if let window = self.view.window {
                            PopupAnchor.forwardTap(at: CGPoint(x: frame.midX, y: frame.midY), in: window)
                        }
                    }
                }
            }
        } else {
            switch style {
            case .sheet, .pageSheet:
                modalVC.modalPresentationStyle = .pageSheet
                if let sheet = modalVC.sheetPresentationController {
                    let list = (detents?.isEmpty == false) ? detents! : [.large]
                    if list.contains(.content) {
                        let sizer = SheetContentDetent(modal: modalVC)
                        modalVC.contentDetent = sizer
                        modalVC.loadViewIfNeeded()
                        sizer.measureNow(width: (view.window ?? view).bounds.width)
                    }
                    sheet.detents = list.map { $0 == .content ? modalVC.contentDetent!.detent() : Self.uiDetent(for: $0) }
                    sheet.prefersGrabberVisible = grabber ?? true
                    // Scrolling past the top of the content grows the sheet to the
                    // next detent instead of bouncing (matches the system default,
                    // set explicitly for clarity).
                    sheet.prefersScrollingExpandsWhenScrolledToEdge = true
                }
            case .fullScreen:
                modalVC.modalPresentationStyle = .fullScreen
            case .formSheet:
                modalVC.modalPresentationStyle = .formSheet
            case .crossDissolve:
                modalVC.modalPresentationStyle = .overFullScreen
                modalVC.modalTransitionStyle = .crossDissolve
            case .custom:
                // Custom requested but no usable transition — degrade to fullScreen.
                modalVC.modalPresentationStyle = .fullScreen
            }
        }

        // A screen with its own `userInterfaceStyle` passes it to what it presents
        // (UIKit passes the presenter's traits; the engine presents from here,
        // whose style is the app's). The modal's own screens may set theirs.
        let presenter = presentedModal?.topScreenViewController ?? visibleScreenViewController
        if let style = presenter?.screenUserInterfaceStyle ?? presentedModal.flatMap({ $0.overrideUserInterfaceStyle == .unspecified ? nil : $0.overrideUserInterfaceStyle }) {
            modalVC.overrideUserInterfaceStyle = style
        }

        let presenterVC = modalPresenter
        // A presentation still in flight (one modal opened right after another):
        // UIKit refuses to present from a controller that is being presented.
        let deadline = Date().addingTimeInterval(2)
        while (presenterVC.isBeingPresented || presenterVC.presentedViewController?.isBeingDismissed == true), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        modals.append(modalVC)
        modalVC.onDidDismiss = { [weak self, weak modalVC] in
            // Covers dismissals that bypass `dismissModal` (e.g. the zoom
            // transition's interactive dismiss).
            guard let self, let modalVC else { return }
            self.dropModal(modalVC)
        }
        modalVC.presentationController?.delegate = self
        presenterVC.present(modalVC, animated: animated)
    }

    // MARK: - Routes (routes.md, What a route does)

    /// An anchored popup's anchor in window coordinates, or nil when it is
    /// not on screen (transitions.md, Anchored popup).
    func anchorFrame(of anchor: DSL.Model.ScreenTransition.ModalAnchor) -> CGRect? {
        if let tab = anchor.tab {
            return tabBarScreenController?.anchorFrame(ofTab: tab)
        }
        guard let id = anchor.component, !id.isEmpty else { return nil }
        let root: UIView = presentedModal?.view ?? view
        return PopupAnchor.componentFrame(id, in: root)
    }

    /// A lifted anchor as drawn now (its own view only) and its window frame.
    func liftSnapshot(of anchor: DSL.Model.ScreenTransition.ModalAnchor) -> (view: UIView, frame: CGRect)? {
        if let tab = anchor.tab {
            return tabBarScreenController?.liftSnapshot(ofTab: tab)
        }
        guard let id = anchor.component, !id.isEmpty else { return nil }
        let root: UIView = presentedModal?.view ?? view
        return PopupAnchor.componentView(id, in: root).flatMap(PopupAnchor.liftSnapshot(of:))
    }

    /// True when the tab bar shown has `tab` (or the route names none).
    func canShowTab(_ tab: String?) -> Bool {
        guard let tab else { return true }
        return tabBarScreenController?.hasTab(tab) ?? false
    }

    /// The screen on top of everything (a presented modal's, else the stack's).
    var topScreenViewController: ScreenViewController? {
        presentedModal?.topScreenViewController ?? visibleScreenViewController
    }

    /// Lets a tab switch or a closed modal finish before the route changes
    /// `nav`: UIKit drops a stack change made while the stack is still
    /// appearing.
    private func settleForRoute(_ nav: UINavigationController) async {
        view.layoutIfNeeded()
        // The stack's own push or pop in flight; never more than 1 s in all.
        let deadline = Date().addingTimeInterval(1)
        while let coordinator = nav.transitionCoordinator, Date() < deadline {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                var resumed = false
                let resume = { if !resumed { resumed = true; continuation.resume() } }
                if !coordinator.animate(alongsideTransition: nil, completion: { _ in resume() }) { resume() }
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow)) { resume() }
            }
            await Task.yield()
        }
        // One turn of the run loop: appearance callbacks of the switch run first.
        try? await Task.sleep(nanoseconds: 16_000_000)
    }

    /// Carries out a route: closes presented screens, selects the tab, pops to
    /// the root, pushes, presents. Only the last visible step is animated
    /// (and none when `animated` is false). A screen already on top with the
    /// same params is not opened again.
    func applyRoute(_ plan: RoutePlan, animated: Bool) async throws {
        guard plan.navigates else { return }

        // The same screen already presented with the same params: nothing to open.
        if let present = plan.present, plan.pushes.isEmpty, plan.tab == nil, !plan.popToRoot,
           presentedModal?.rootScreenViewController?.shows(screenId: present.screenId, params: present.params) == true {
            return
        }

        let opensScreen = !plan.pushes.isEmpty || plan.present != nil
        let closesModalLast = presentedModal != nil && !opensScreen
        if presentedModal != nil, opensScreen {
            await dismissAllModalsAndWait(animated: false)
        }

        // `over: "tabs"` entries (and the ones after them) go on the flow's
        // stack, over the tab bar screen; a route uncovers the tab bar first.
        var plan = plan
        var overTabs: [RoutePlan.Screen] = []
        if tabBarScreenController != nil, let first = plan.pushes.firstIndex(where: { $0.overTabs }) {
            overTabs = Array(plan.pushes[first...])
            plan.pushes = Array(plan.pushes[..<first])
        }
        let uncovers = coversTabBar

        // Steps under a modal that closes last are not seen: no animation.
        let stackAnimated = animated && !closesModalLast && plan.present == nil && overTabs.isEmpty && !uncovers

        let nav: UINavigationController?
        if let tab = plan.tab {
            nav = await tabBarScreenController?.selectTabForRoute(tab)
        } else {
            nav = tabBarScreenController?.selectedNavigationController ?? navController
        }
        if let nav {
            await settleForRoute(nav)
            let current = nav.viewControllers
            let lastPush = plan.pushes.last
            let alreadyOnTop = lastPush.map { (current.last as? ScreenViewController)?.shows(screenId: $0.screenId, params: $0.params) == true } ?? false
            if !alreadyOnTop {
                var stack = plan.popToRoot ? Array(current.prefix(1)) : current
                var pushed: [UIViewController] = []
                var lastDefault: DSL.Model.ScreenTransition.Resolved?
                for push in plan.pushes {
                    let component = try await screenLoader.loadScreen(id: push.screenId)
                    let screen = await appService.renderScreen(component, screenId: push.screenId, params: push.params.isEmpty ? nil : push.params)
                    pushed.append(screen)
                    lastDefault = resolveDefaultTransition(for: component)
                }
                stack += pushed
                if stack.map(ObjectIdentifier.init) != current.map(ObjectIdentifier.init) {
                    var animate = stackAnimated
                    if let last = pushed.last, let lastPush {
                        let transition = lastPush.transition ?? lastDefault
                        if transition?.kind == DSL.Model.ScreenTransition.Resolved.Kind.none { animate = false }
                        if animate, let transition, transition.kind == .custom || transition.kind == .shared {
                            if nav === navController {
                                navTransitionCoordinator.register(transition, for: last)
                            } else {
                                tabBarScreenController?.registerRoutePush(transition, for: last, on: nav)
                            }
                        }
                    }
                    // A stack that is not on screen yet (a tab just selected), or one
                    // still in another transition, changes without animation: UIKit
                    // drops an animated change made during a transition.
                    let animateNow = animate && nav.view.window != nil && nav.transitionCoordinator == nil
                    nav.setViewControllers(stack, animated: animateNow)
                    if nav.viewControllers.map(ObjectIdentifier.init) != stack.map(ObjectIdentifier.init) {
                        UIView.performWithoutAnimation { nav.setViewControllers(stack, animated: false) }
                    }
                    // The route's `action` runs on the screen on top once it is
                    // in place (routes.md, What a route does): wait for the push.
                    if animateNow { await settleForRoute(nav) }
                }
            }
        }

        if !overTabs.isEmpty || uncovers, let tabBarVC = tabBarScreenController {
            var screens: [UIViewController] = []
            var lastDefault: DSL.Model.ScreenTransition.Resolved?
            for push in overTabs {
                let component = try await screenLoader.loadScreen(id: push.screenId)
                screens.append(await appService.renderScreen(component, screenId: push.screenId, params: push.params.isEmpty ? nil : push.params))
                lastDefault = resolveDefaultTransition(for: component)
            }
            if let nav = screens.isEmpty ? navController : stackOverTabs() {
                await settleForRoute(nav)
                var animate = animated && !closesModalLast && plan.present == nil
                if let last = screens.last, let transition = overTabs.last?.transition ?? lastDefault {
                    if transition.kind == DSL.Model.ScreenTransition.Resolved.Kind.none { animate = false }
                    if animate, transition.kind == .custom || transition.kind == .shared { navTransitionCoordinator.register(transition, for: last) }
                }
                let stack = [tabBarVC] + screens
                let animateNow = animate && nav.view.window != nil && nav.transitionCoordinator == nil
                nav.setViewControllers(stack, animated: animateNow)
                if nav.viewControllers.map(ObjectIdentifier.init) != stack.map(ObjectIdentifier.init) {
                    UIView.performWithoutAnimation { nav.setViewControllers(stack, animated: false) }
                }
                if animateNow { await settleForRoute(nav) }
            }
        }

        if closesModalLast {
            await dismissAllModalsAndWait(animated: animated)
        }

        if let present = plan.present {
            try await presentModal(
                screenId: present.screenId,
                params: present.params,
                style: plan.presentStyle,
                detents: plan.detents,
                grabber: plan.grabber,
                transition: present.transition,
                animated: animated
            )
        }
        NotificationCenter.default.post(name: .app8ScreenContextChanged, object: nil)
    }

    // MARK: - UIAdaptivePresentationControllerDelegate

    /// Called when a modal is dismissed via swipe-down gesture.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if let modal = presentationController.presentedViewController as? ModalViewController {
            dropModal(modal)
        } else {
            modals.removeAll()
            NotificationCenter.default.post(name: .app8ScreenContextChanged, object: nil)
        }
    }

    /// Closes the top modal.
    func dismissModal(animated: Bool = true) {
        guard let top = modals.last else { return }
        (top.presentingViewController ?? self).dismiss(animated: animated) { [weak self, weak top] in
            guard let self, let top else { return }
            self.dropModal(top)
        }
    }

    /// Closes every modal (a route): one dismissal from the flow takes the
    /// whole chain, only the top one animates.
    func dismissAllModalsAndWait(animated: Bool = true) async {
        guard let bottom = modals.first else { return }
        // A route closes them: no opener hears of it (its screen is left too).
        for modal in modals { modal.closesWithoutResult = true }
        await dismissAndWait(bottom, animated: animated)
    }

    /// Dismisses the presented modal and returns once it is gone (immediately
    /// when nothing is presented). Waits for an in-flight presentation first:
    /// UIKit drops a dismissal requested mid-transition without calling its
    /// completion. Time limits keep a stuck transition from holding up
    /// navigation forever.
    func dismissModalAndWait(animated: Bool = true) async {
        guard let top = modals.last else { return }
        await dismissAndWait(top, animated: animated)
    }

    /// `dismiss` with `count` and `result`: closes the top `count` modals
    /// (all there are, at most); the lowest of them takes the result.
    func dismissModalAndWait(count: Int, result: Any?, animated: Bool = true) async {
        guard !modals.isEmpty else { return }
        let target = modals[max(0, modals.count - max(1, count))]
        target.pendingResult = result
        await dismissAndWait(target, animated: animated)
    }

    /// Dismisses `modal` (and what it presents) and returns once it is gone.
    private func dismissAndWait(_ modal: ModalViewController, animated: Bool) async {
        guard let presenter = modal.presentingViewController, presenter.presentedViewController != nil else {
            dropModal(modal)
            return
        }
        let presented = modal
        let step: UInt64 = 20_000_000
        var deadline = Date().addingTimeInterval(2)
        while presented.isBeingPresented, Date() < deadline {
            try? await Task.sleep(nanoseconds: step)
        }
        var completed = false
        presenter.dismiss(animated: animated) { completed = true }
        deadline = Date().addingTimeInterval(2)
        while !completed, presenter.presentedViewController === presented, Date() < deadline {
            try? await Task.sleep(nanoseconds: step)
        }
        if !completed, presenter.presentedViewController === presented {
            context.logger.warning("dismiss: the modal did not finish dismissing; continuing")
        }
        dropModal(modal)
    }

    /// Map a declarative `SheetDetent` to a UIKit sheet detent. `fixed`/`fraction`
    /// become custom detents (heights are clamped to the container by UIKit).
    private static func uiDetent(for detent: DSL.Model.Action.SheetDetent) -> UISheetPresentationController.Detent {
        switch detent {
        case .medium:
            return .medium()
        case .large:
            return .large()
        case .fixed(let raw):
            // A DSL height can be negative or absurd; UIKit clamps to the container.
            let height = raw.isFinite ? max(0, min(raw, 100_000)) : 0
            let id = UISheetPresentationController.Detent.Identifier("app8.fixed.\(Int(height.rounded()))")
            return .custom(identifier: id) { _ in CGFloat(height) }
        case .content:
            return .large()   // built by SheetContentDetent; here only for completeness
        case .fraction(let fraction):
            let clamped = max(0.1, min(1, fraction))
            let id = UISheetPresentationController.Detent.Identifier("app8.fraction.\(Int((clamped * 1000).rounded()))")
            return .custom(identifier: id) { context in context.maximumDetentValue * CGFloat(clamped) }
        }
    }
}
