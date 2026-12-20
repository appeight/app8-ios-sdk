import UIKit
import Combine

/// What a route does, with its values resolved (routes.md, What a route does).
struct RoutePlan {
    struct Screen {
        let screenId: String
        let params: [String: Any]
        let transition: DSL.Model.ScreenTransition.Resolved?
        var overTabs = false
    }

    var tab: String?
    var popToRoot = false
    var pushes: [Screen] = []
    var present: Screen?
    var presentStyle: ModalPresentationStyle = .sheet
    var detents: [DSL.Model.Action.SheetDetent]?
    var grabber: Bool?

    var navigates: Bool { tab != nil || popToRoot || !pushes.isEmpty || present != nil }
}

/// Opens links through the app's `routes` (routes.md): matches a link,
/// checks conditions, keeps a waiting link, and hands the work to the flow.
@MainActor
final class RouteRouter {

    private let routes: [DSL.Model.Route]
    private let linkHosts: [String]
    private weak var service: App8Service?
    private let context: App8Context
    private lazy var resolver = PropertyResolver(translationStore: context.translationStore)

    /// The flow shown; nil until the app has started.
    weak var coordinator: FlowCoordinator? {
        didSet { if coordinator != nil { openLaunchLink() } }
    }

    /// A link that arrived before the app started.
    private(set) var launchLink: RouteLink?
    /// A link waiting for its route's condition (`pending`), newest only.
    private(set) var pendingLink: (link: RouteLink, routeIndex: Int, values: [String: String])?
    private var cancellables = Set<AnyCancellable>()

    /// Routes run one after another.
    private var queue: Task<Void, Never>?

    init(app: DSL.Model.App, service: App8Service, context: App8Context) {
        routes = app.routes?.elements ?? []
        linkHosts = app.linkHosts ?? []
        self.service = service
        self.context = context
        service.appVariableStore.anyVariableChanged
            .sink { [weak self] _ in self?.checkPending() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .app8FlowComplete)
            .sink { [weak self] _ in
                // The new flow is embedded after the notification.
                DispatchQueue.main.async { self?.checkPending() }
            }
            .store(in: &cancellables)
    }

    var hasRoutes: Bool { !routes.isEmpty }

    // MARK: - Entry points

    /// A link from the host (`open(link:)`): http(s) of `linkHosts`, a
    /// custom-scheme link, or a bare path. True when a route matched.
    @discardableResult
    func open(url: URL) -> Bool {
        guard let link = RouteLink(url: url, linkHosts: linkHosts, allowCustomScheme: true) else {
            context.logger.debug("route: '\(url.absoluteString)' is not a link of this app")
            return false
        }
        return open(link)
    }

    /// `openRoute`: a path from inside the app.
    @discardableResult
    func open(path: String) -> Bool {
        guard let link = RouteLink(path: path) else { return false }
        return open(link)
    }

    /// `openURL`: true when `url` is an http(s) link of `linkHosts` that a
    /// route opens inside the app; false leaves the URL to the system.
    func openIfAppLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let link = RouteLink(url: url, linkHosts: linkHosts, allowCustomScheme: false) else { return false }
        return open(link)
    }

    // MARK: - Matching

    enum Outcome: Equatable {
        case open(routeIndex: Int, values: [String: String])
        case wait(routeIndex: Int, values: [String: String])
        case none
    }

    /// The first route for `link` whose condition holds (or that waits).
    func match(_ link: RouteLink) -> Outcome {
        for (index, route) in routes.enumerated() {
            guard let values = route.pattern?.match(link.path) else { continue }
            if applies(route, link: link, values: values) { return .open(routeIndex: index, values: values) }
            if route.pending { return .wait(routeIndex: index, values: values) }
        }
        return .none
    }

    private func applies(_ route: DSL.Model.Route, link: RouteLink, values: [String: String]) -> Bool {
        if let coordinator, coordinator.currentFlowViewController?.canShowTab(route.tab) == false { return false }
        guard let condition = route.condition else { return true }
        let raw: Any = condition.value
        let resolved: Any?
        if let text = raw as? String {
            resolved = text.contains("{{") ? (try? resolver.resolve(text, context: scope(link, values))) : text
        } else {
            resolved = raw
        }
        return BoolCoercion.coerce(resolved) ?? false
    }

    /// App variables with `route` on top. Values from the link are data:
    /// they are bound as a value, never parsed.
    private func scope(_ link: RouteLink, _ values: [String: String]) -> VariableContext {
        let base: VariableContext
        if let service { base = VariableContext(store: service.appVariableStore) } else { base = VariableContext(store: VariableStore()) }
        return base.overlaying("route", value: link.scopeValue(values: values))
    }

    private func open(_ link: RouteLink) -> Bool {
        guard coordinator != nil else {
            // Before the first screen: keep it (routes.md, Links that wait).
            launchLink = link
            pendingLink = nil
            return routes.contains { $0.pattern?.match(link.path) != nil }
        }
        switch match(link) {
        case .open(let index, let values):
            pendingLink = nil
            run(routes[index], link: link, values: values)
            return true
        case .wait(let index, let values):
            pendingLink = (link, index, values)
            context.logger.debug("route: '\(link.text)' waits for its condition")
            return true
        case .none:
            context.logger.debug("route: no route for '\(link.text)'")
            return false
        }
    }

    private func openLaunchLink() {
        guard let link = launchLink else { return }
        launchLink = nil
        _ = open(link)
    }

    /// Opens the waiting link once its route's condition holds.
    func checkPending() {
        guard let pending = pendingLink, coordinator != nil, pending.routeIndex < routes.count else { return }
        let route = routes[pending.routeIndex]
        guard applies(route, link: pending.link, values: pending.values) else { return }
        pendingLink = nil
        run(route, link: pending.link, values: pending.values)
    }

    // MARK: - Running

    private func run(_ route: DSL.Model.Route, link: RouteLink, values: [String: String]) {
        let scope = scope(link, values)
        let plan = makePlan(route, scope: scope)
        let actions = route.action?.actions ?? []
        let previous = queue
        queue = Task { @MainActor [weak self] in
            await previous?.value
            await self?.context.pendingDismissal?.value
            guard let self, let flow = self.coordinator?.currentFlowViewController else { return }
            let animated = flow.view.window != nil
            do {
                try await flow.applyRoute(plan, animated: animated)
            } catch {
                self.context.logger.error("route: '\(link.text)' failed: \(error.localizedDescription)")
            }
            guard !actions.isEmpty, let screen = flow.topScreenViewController else { return }
            for action in actions { screen.routeActionRunner?(action, scope) }
        }
    }

    /// The route with its params resolved against `scope`.
    func makePlan(_ route: DSL.Model.Route, scope: VariableContext) -> RoutePlan {
        var plan = RoutePlan()
        plan.tab = route.tab
        plan.popToRoot = route.popToRoot
        plan.pushes = route.push.map {
            RoutePlan.Screen(screenId: $0.screen, params: resolveParams($0.params, scope: scope), transition: resolveTransition($0.transition), overTabs: $0.over == "tabs")
        }
        if let present = route.present {
            let transition = resolveTransition(present.transition)
            plan.present = RoutePlan.Screen(screenId: present.screen, params: resolveParams(present.params, scope: scope), transition: transition)
            if let transition, transition.kind != .system, transition.mode == .modal, transition.isAnimated {
                plan.presentStyle = .custom
            } else {
                let style = present.presentation ?? .sheet
                plan.presentStyle = style == .push ? .sheet : style.toModalPresentationStyle
            }
            plan.detents = present.detents
            plan.grabber = present.grabber
        }
        return plan
    }

    /// Params as a `navigation` action resolves them: strings are expressions,
    /// other values pass through. The result of `{{route.x}}` is the link's text.
    private func resolveParams(_ params: [String: AnyCodableValue]?, scope: VariableContext) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in params ?? [:] {
            if let text = value.value as? String, text.contains("{{") {
                out[key] = (try? resolver.resolve(text, context: scope)) ?? text
            } else {
                out[key] = value.value
            }
        }
        return out
    }

    private func resolveTransition(_ transition: DSL.Model.ScreenTransition?) -> DSL.Model.ScreenTransition.Resolved? {
        guard let inline = transition?.inlineOrNil else { return nil }
        return DSL.Model.ScreenTransition.resolve(inline, animationResolver: context.animationResolver ?? { _ in nil })
    }
}
