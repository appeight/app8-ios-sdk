import UIKit

/// A blur of a given radius without a tint, the same everywhere or tapering to
/// nothing at one edge (styles.md, "Blur Radius").
///
/// UIKit has no radius on `UIBlurEffect`: each step runs the system effect's
/// own animation up to the wanted share of it and holds it there. A taper is
/// several steps on top of each other, each reaching less far, so the blur
/// grows from one to the next.
final class RadiusBlurView: UIView {
    private let radius: CGFloat
    private let taper: DSL.Model.Style.VisualEffect.Edge?
    private var steps: [(view: UIVisualEffectView, mask: CAGradientLayer?, animator: UIViewPropertyAnimator)] = []

    /// Blur radius of `UIBlurEffect(style: .regular)`, and so the largest one here (measured: the share of the animation is exactly the share of the radius).
    private static let systemRadius: CGFloat = 30
    private static let taperSteps = 4

    init(radius: CGFloat, taper: DSL.Model.Style.VisualEffect.Edge?) {
        self.radius = min(max(0, radius), Self.systemRadius)
        self.taper = taper
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        // In the background the system drops held animations, and the full effect would show.
        NotificationCenter.default.addObserver(self, selector: #selector(build), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        MainActor.assumeIsolated { drop() }
    }

    private func drop() {
        for step in steps {
            step.animator.stopAnimation(true)
            step.view.removeFromSuperview()
        }
        steps = []
    }

    /// Each step's own radius: blurs on top of each other add up by their squares.
    static func stepRadii(_ radius: CGFloat, count: Int) -> [CGFloat] {
        (1...count).map { step in
            let reach = { (n: Int) in radius * CGFloat(n) / CGFloat(count) }
            return (reach(step) * reach(step) - reach(step - 1) * reach(step - 1)).squareRoot()
        }
    }

    /// How far along the view (0…1) the taper is down to this share of the radius: a quarter of a
    /// cosine wave, which holds the blur at first and lets go near the edge.
    static func taperPosition(_ share: CGFloat) -> CGFloat { acos(min(max(share, 0), 1)) * 2 / .pi }

    // A view outside a window jumps to the end of its animations, so the steps start here.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        // After the current pass: it may run without animations, which would also jump to the end.
        DispatchQueue.main.async { [weak self] in self?.build() }
    }

    @objc private func build() {
        drop()
        guard window != nil else { return }
        let count = taper == nil ? 1 : Self.taperSteps
        for (index, stepRadius) in Self.stepRadii(radius, count: count).enumerated() {
            let view = UIVisualEffectView(effect: nil)
            view.frame = bounds
            addSubview(view)
            let animator = UIViewPropertyAnimator(duration: 1, curve: .linear) { view.effect = UIBlurEffect(style: .regular) }
            animator.pauseAnimation()
            animator.fractionComplete = min(stepRadius / Self.systemRadius, 1)
            hideTint(of: view)
            var mask: CAGradientLayer?
            if let taper {
                // Step n is whole up to where the taper passes its radius, and gone where it reaches the step below.
                let gradient = CAGradientLayer()
                gradient.colors = [UIColor.black.cgColor, UIColor.clear.cgColor]
                gradient.locations = [Self.taperPosition(CGFloat(index + 1) / CGFloat(count)), Self.taperPosition(CGFloat(index) / CGFloat(count))].map { NSNumber(value: Double($0)) }
                (gradient.startPoint, gradient.endPoint) = taper.points
                let host = UIView(frame: bounds)
                host.layer.addSublayer(gradient)
                view.mask = host
                mask = gradient
            }
            steps.append((view, mask, animator))
        }
        setNeedsLayout()
        freeze()
    }

    /// Once the steps are on screen they are stopped where they stand, which keeps their look. A held
    /// animation never ends: UI tests would wait for it, and the background would drop it.
    private func freeze() {
        let current = steps.map { ($0.view, $0.animator) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            CATransaction.flush()
            for (view, animator) in current where animator.state == .active {
                animator.stopAnimation(true)
                self?.hideTint(of: view)
            }
        }
    }

    /// The system effect also tints what it blurs; four steps of that would show as a haze.
    private func hideTint(of view: UIVisualEffectView) {
        for tint in view.subviews.dropFirst() where tint !== view.contentView { tint.alpha = 0 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for step in steps {
            step.view.frame = bounds
            step.view.mask?.frame = bounds
            step.mask?.frame = bounds
        }
        CATransaction.commit()
    }
}

private extension DSL.Model.Style.VisualEffect.Edge {
    /// From the blurred side to the edge where the blur is gone.
    var points: (CGPoint, CGPoint) {
        switch self {
        case .bottom: return (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
        case .top: return (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0))
        case .trailing: return (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        case .leading: return (CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5))
        }
    }
}
