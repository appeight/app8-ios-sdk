import UIKit

/// app.json `overlay` (navigation.md, "App overlay"): a component drawn
/// above every screen, the tab bar and modals. Its scope is the app's
/// variables. Touches pass through it to what is under it, except on its
/// parts that react to touches (a control, a view with actions or gestures).
@MainActor
final class AppOverlayView: UIView {

    /// Renders `componentId` from `components/` filling this view.
    func render(_ componentId: String, service: App8Service) {
        guard var component = service.resolveTemplate(named: componentId) else {
            service.context.logger.error("app.overlay: no component '\(componentId)'")
            return
        }
        if let resolver = service.styleResolver { component.resolveStylePointers(resolver: resolver) }
        let store = ScopedVariableStore(parent: service.appVariableStore)
        let view = service.renderComponent(component, superview: self, parentPath: "overlay", parentVariableStore: store).view
        if view.superview !== self { addSubview(view) }
        // A component without its own layout fills the overlay.
        if view.constraints.isEmpty, !constraints.contains(where: { $0.firstItem === view || $0.secondItem === view }) {
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event), hit !== self else { return nil }
        return Self.reacts(hit, below: self) ? hit : nil
    }

    /// Whether `view`, or a view between it and `root`, reacts to touches.
    static func reacts(_ view: UIView, below root: UIView) -> Bool {
        var v: UIView? = view
        while let current = v, current !== root {
            if let control = current as? UIControl, control.isEnabled { return true }
            if current.gestureRecognizers?.contains(where: { $0.isEnabled }) == true { return true }
            if current is UIScrollView { return true }
            v = current.superview
        }
        return false
    }
}

/// The window that holds the overlay above the app's window (and so above
/// its modals), below alerts. Touches it does not take go to the app.
@MainActor
final class AppOverlayWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === rootViewController?.view ? nil : hit
    }
}

/// The overlay window's controller: leaves the status bar to the app.
@MainActor
final class AppOverlayViewController: UIViewController {
    weak var appRoot: UIViewController?
    let overlayView = AppOverlayView()

    override func loadView() { view = overlayView }
    override var childForStatusBarStyle: UIViewController? { appRoot }
    override var childForStatusBarHidden: UIViewController? { appRoot }
    override var childForHomeIndicatorAutoHidden: UIViewController? { appRoot }
}
