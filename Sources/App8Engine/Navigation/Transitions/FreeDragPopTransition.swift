// `interactive.follow: "free"` (transitions.md, Free drag): the pop of a
// `shared` or `slide` push follows the finger on both axes. The screen shrinks
// into a card with the display's corners over the dimmed screen below; on
// release past `threshold` or `velocity` the matched elements fly to their
// counterparts while the rest of the card fades and shrinks into them, and
// otherwise the card springs back.
//
// The pop starts when the drag does, so the screen below is in place, but the
// transition's own animator never runs: this object is the interaction
// controller and animates the card itself.

import UIKit

@MainActor
final class FreeDragPopTransition: NSObject, UIViewControllerInteractiveTransitioning, UIGestureRecognizerDelegate {

    /// True from the drag's start until its transition has ended.
    private(set) var isInteracting = false

    private let resolved: DSL.Model.ScreenTransition.Resolved
    private let config: DSL.Model.ScreenTransition.InteractiveConfig
    private let begin: () -> Void
    private var pan: UIPanGestureRecognizer?
    private weak var hostView: UIView?

    /// Runs after a cancelled drag has settled.
    var onCancelled: (() -> Void)?

    private var context: UIViewControllerContextTransitioning?
    private weak var card: UIView?
    private var dim: UIView?
    private weak var bar: UIView?
    private var lastScale: CGFloat = 1
    private var started = false

    init(resolved: DSL.Model.ScreenTransition.Resolved,
         config: DSL.Model.ScreenTransition.InteractiveConfig,
         begin: @escaping () -> Void) {
        self.resolved = resolved
        self.config = config
        self.begin = begin
        super.init()
    }

    /// A pan on `view` (the navigation controller's view).
    func attach(to view: UIView, bar: UIView?) {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        self.pan = pan
        self.hostView = view
        self.bar = bar
    }

    func detach() {
        if let pan { pan.view?.removeGestureRecognizer(pan) }
        pan = nil
    }

    // MARK: - Geometry (pure, for tests)

    /// The card's scale at a progress: 1 at rest, down to `minScale`.
    nonisolated static func scale(progress: CGFloat, minScale: CGFloat) -> CGFloat {
        let p = min(max(progress, 0), 1)
        return max(minScale, 1 - p * (1 - minScale) * 1.25)
    }

    /// UIScrollView's rubber band: the offset shown for a pull of `x`.
    nonisolated static func rubberBand(_ x: CGFloat, dimension: CGFloat) -> CGFloat {
        let d = max(dimension, 1)
        let c: CGFloat = 0.55
        let r = (1 - 1 / (abs(x) * c / d + 1)) * d
        return x < 0 ? -r : r
    }

    /// Where the card's centre moves for a drag of `t`: 1:1 toward the
    /// dismissal edge, rubber-banded the other way and vertically.
    nonisolated static func offset(for t: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: t.x >= 0 ? t.x : rubberBand(t.x, dimension: size.width),
                y: rubberBand(t.y, dimension: size.height))
    }

    /// The display's corner radius, from the screen's size (the phones'
    /// published values; 0 on a screen with a home button).
    static func displayCornerRadius(for view: UIView?) -> CGFloat {
        guard let window = view?.window, window.safeAreaInsets.bottom > 0 else { return 0 }
        let w = min(window.bounds.width, window.bounds.height)
        switch w {
        case ..<380: return 44
        case ..<392: return 47.33
        case ..<400: return 55
        case ..<420: return 62
        case ..<429: return 53.33
        case ..<435: return 55
        default: return 62
        }
    }

    // MARK: - Gesture

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
        let v = pan.velocity(in: view)
        let location = pan.location(in: view)
        // The leading edge always belongs to the pop.
        if location.x < 24 && v.x > 0 { return true }
        // Elsewhere a mostly horizontal drag toward the dismissal…
        guard v.x > 0, abs(v.x) > abs(v.y) * 1.2 else { return false }
        // …that no horizontal list under the finger can use.
        var hit = view.hitTest(location, with: nil)
        while let current = hit, current !== view {
            if let scroll = current as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.width > scroll.bounds.width + 1,
               scroll.contentOffset.x > -scroll.adjustedContentInset.left + 0.5 {
                return false
            }
            hit = current.superview
        }
        return true
    }

    /// Vertical scroll views wait for the free drag to fail.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer else { return false }
        return scroll.contentSize.width <= scroll.bounds.width + 1
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view else { return }
        switch gesture.state {
        case .began:
            start()
        case .changed:
            follow(translation: gesture.translation(in: view), in: view.bounds.size)
        case .ended:
            let t = gesture.translation(in: view)
            let p = view.bounds.width > 0 ? max(0, t.x) / view.bounds.width : 0
            let v = gesture.velocity(in: view).x
            release(finishing: p >= CGFloat(config.threshold) || v >= CGFloat(config.velocity))
        case .cancelled, .failed:
            release(finishing: false)
        default:
            break
        }
    }

    /// Starts the pop the drag drives (the pan's start; tests call it directly).
    func start() {
        guard !isInteracting else { return }
        isInteracting = true
        started = false
        begin()
    }

    /// The card's current transform and corner (tests).
    var cardState: (transform: CGAffineTransform, corner: CGFloat)? {
        card.map { ($0.transform, $0.layer.cornerRadius) }
    }

    // MARK: - UIViewControllerInteractiveTransitioning

    func startInteractiveTransition(_ transitionContext: UIViewControllerContextTransitioning) {
        context = transitionContext
        let container = transitionContext.containerView
        guard let fromVC = transitionContext.viewController(forKey: .from),
              let toVC = transitionContext.viewController(forKey: .to),
              let fromView = transitionContext.view(forKey: .from) ?? fromVC.view,
              let toView = transitionContext.view(forKey: .to) ?? toVC.view
        else {
            transitionContext.cancelInteractiveTransition()
            transitionContext.completeTransition(false)
            isInteracting = false
            return
        }
        toView.frame = transitionContext.finalFrame(for: toVC)
        if toView.superview == nil { container.insertSubview(toView, belowSubview: fromView) }
        // The screen below, dimmed with the transition's `dimming` (black at
        // 30% without one), lighter as the card leaves.
        let dim = UIView(frame: container.bounds)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.backgroundColor = resolved.dimming?.color ?? .black
        dim.alpha = CGFloat(resolved.dimming?.opacity ?? 0.3)
        dim.isUserInteractionEnabled = false
        container.insertSubview(dim, belowSubview: fromView)
        self.dim = dim
        container.layoutIfNeeded()
        toView.layoutIfNeeded()
        fromView.layer.cornerCurve = .continuous
        fromView.layer.cornerRadius = Self.displayCornerRadius(for: container)
        cardClips = fromView.clipsToBounds
        fromView.clipsToBounds = true
        card = fromView
        started = true
        lastScale = 1
        if let pending = pendingRelease {
            pendingRelease = nil
            release(finishing: pending)
        }
    }

    private var pendingRelease: Bool?
    private var cardClips = false

    func follow(translation t: CGPoint, in size: CGSize) {
        guard started, let card, size.width > 0 else { return }
        let progress = max(0, t.x) / size.width
        let scale = Self.scale(progress: progress, minScale: CGFloat(config.scale))
        let o = Self.offset(for: t, size: size)
        card.transform = CGAffineTransform(translationX: o.x, y: o.y).scaledBy(x: scale, y: scale)
        card.layer.cornerRadius = Self.displayCornerRadius(for: card) / scale
        lastScale = scale
        let opacity = CGFloat(resolved.dimming?.opacity ?? 0.3)
        dim?.alpha = opacity * (1 - min(progress, 1))
        bar?.alpha = max(0, 1 - progress * 4)
        context?.updateInteractiveTransition(min(progress, 1))
    }

    /// The release: what is left plays on the settle (or the transition's
    /// own animation), a spring when the settle has one.
    private func timing(defaultDuration: Double) -> (duration: Double, parameters: UITimingCurveProvider) {
        let settle = config.settle
        let duration = settle?.duration ?? defaultDuration
        if let spring = settle?.spring {
            return (duration, UISpringTimingParameters(dampingRatio: CGFloat(spring.damping)))
        }
        if let settle { return (duration, settle.timingParameters) }
        return (duration, UISpringTimingParameters(dampingRatio: 0.86))
    }

    func release(finishing: Bool) {
        guard isInteracting else { return }
        guard started, let context, let card else {
            // The transition has not started yet: decide once it does.
            pendingRelease = finishing
            return
        }
        started = false
        let dim = self.dim
        let bar = self.bar
        let container = context.containerView
        if finishing {
            context.finishInteractiveTransition()
            let t = timing(defaultDuration: max(resolved.animation.duration, 0.3))
            let animator = UIViewPropertyAnimator(duration: t.duration, timingParameters: t.parameters)
            var cleanup: () -> Void = {}
            if let fromVC = context.viewController(forKey: .from), let toVC = context.viewController(forKey: .to) {
                let shared = SharedElementTransitionAnimator(resolved: resolved, direction: .reverse)
                cleanup = shared.addFreeDragFinish(to: animator, fromVC: fromVC, toVC: toVC,
                                                   container: container, card: card, cardScale: lastScale)
            }
            animator.addAnimations { dim?.alpha = 0 }
            animator.addCompletion { [weak self] _ in
                cleanup()
                dim?.removeFromSuperview()
                Self.reset(card, clips: self?.cardClips ?? false)
                bar?.alpha = 1
                context.completeTransition(true)
                self?.ended()
            }
            animator.startAnimation()
        } else {
            context.cancelInteractiveTransition()
            let t = timing(defaultDuration: 0.42)
            let animator = UIViewPropertyAnimator(duration: t.duration, timingParameters: t.parameters)
            let radius = Self.displayCornerRadius(for: card)
            animator.addAnimations {
                card.transform = .identity
                card.layer.cornerRadius = radius
                dim?.alpha = CGFloat(self.resolved.dimming?.opacity ?? 0.3)
                bar?.alpha = 1
            }
            animator.addCompletion { [weak self] _ in
                dim?.removeFromSuperview()
                Self.reset(card, clips: self?.cardClips ?? false)
                context.completeTransition(false)
                self?.ended()
                self?.onCancelled?()
            }
            animator.startAnimation()
        }
    }

    private static func reset(_ card: UIView, clips: Bool) {
        card.transform = .identity
        card.alpha = 1
        card.layer.cornerRadius = 0
        card.clipsToBounds = clips
    }

    private func ended() {
        isInteracting = false
        context = nil
        dim = nil
    }
}
