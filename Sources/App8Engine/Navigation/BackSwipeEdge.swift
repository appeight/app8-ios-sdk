import UIKit

/// The back swipe's edge zone (navigation.md, "Swipe back"): a drag toward
/// the trailing side that starts within `width` points of the leading screen
/// edge, on a screen that can go back, belongs to the back swipe. Content that
/// pans sideways (a rail, a pager, a scroll view, a `gestures.pan` view)
/// refuses to begin for it, so the system edge swipe takes it even when the
/// touch starts a few points from the edge.
@MainActor
enum BackSwipeEdge {
    static let width: CGFloat = 20

    /// Whether `pan`, about to begin in `view`, is the back swipe's.
    static func claims(_ pan: UIPanGestureRecognizer, in view: UIView) -> Bool {
        guard let window = view.window else { return false }
        let v = pan.velocity(in: window)
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let towardTrailing = rtl ? v.x < 0 : v.x > 0
        guard towardTrailing, abs(v.x) > abs(v.y) else { return false }
        let start = pan.location(in: window).x - pan.translation(in: window).x
        let atEdge = rtl ? start > window.bounds.width - width : start < width
        return atEdge && screenCanGoBack(view)
    }

    /// Whether the screen showing `view` can be popped or dismissed.
    static func screenCanGoBack(_ view: UIView) -> Bool {
        var responder: UIResponder? = view
        while let r = responder {
            if let vc = r as? UIViewController {
                if let nav = vc.navigationController, nav.viewControllers.count > 1, nav.topViewController === vc { return true }
                if vc.presentingViewController != nil { return true }
            }
            responder = r.next
        }
        return false
    }
}
