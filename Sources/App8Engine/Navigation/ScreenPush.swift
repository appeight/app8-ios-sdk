// One push for every stack: a flow's, a tab's and a modal's (navigation.md,
// "Transitions"). The transition is the action's, else the target screen's
// `transition`, else the app's default; custom and shared ones are registered
// on the stack's coordinator so the pop runs the same transition back, with its
// interactive pop (edge or free drag).

import UIKit

@MainActor
enum ScreenPush {

    /// Precedence: action transition, target screen default, app default. nil: UIKit's push.
    static func transition(
        action: DSL.Model.ScreenTransition.Resolved?,
        screen: UIViewController,
        context: App8Context
    ) -> DSL.Model.ScreenTransition.Resolved? {
        if let action { return action }
        let animationResolver = context.animationResolver ?? { _ in nil }
        if let own = (screen as? ScreenViewController)?.ownTransition {
            return DSL.Model.ScreenTransition.resolve(own, animationResolver: animationResolver)
        }
        if let appDefault = context.appDefaultTransition {
            return DSL.Model.ScreenTransition.resolve(appDefault, animationResolver: animationResolver)
        }
        return nil
    }

    /// Pushes `screen` on `nav` with `transition`: the engine's zoom, a custom or
    /// shared transition (registered for its pop), none (at once) or UIKit's push.
    static func push(
        _ screen: UIViewController,
        on nav: UINavigationController,
        transition: DSL.Model.ScreenTransition.Resolved?,
        coordinator: App8NavTransitionCoordinator,
        animated: Bool,
        logger: A8Log?
    ) {
        switch transition?.kind {
        case .some(.nativeZoom):
            NativeZoomTransition.push(screen, on: nav, transition: transition!, coordinator: coordinator, logger: logger)
        case .some(.custom), .some(.shared):
            coordinator.register(transition, for: screen)
            nav.pushViewController(screen, animated: true)
        case .some(.none):
            nav.pushViewController(screen, animated: false)
        default:   // .some(.system) or nil: UIKit's push
            nav.pushViewController(screen, animated: animated)
        }
    }
}
