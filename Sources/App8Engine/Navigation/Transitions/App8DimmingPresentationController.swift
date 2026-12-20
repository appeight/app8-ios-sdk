// Presentation controller for custom modal transitions.
//
// Two responsibilities beyond UIKit's default:
//   • An optional backdrop **dimming** view, faded in/out alongside the
//     transition, with configurable colour, peak opacity, and tap-to-dismiss.
//   • An optional **sized container** (`ResolvedModalPresentation`): a popup /
//     sheet laid out relatively or absolutely within the safe area, with corner
//     clipping, a drop shadow, and keyboard avoidance. Without it the modal
//     covers the whole container (and the presenter stays in the hierarchy so
//     partial-cover transitions reveal it).

import UIKit

@MainActor
final class App8DimmingPresentationController: UIPresentationController {

    private let dimming: DSL.Model.ScreenTransition.ResolvedDimming?
    /// `var`: a card sized by its content (`height: "content"`) keeps its
    /// measured height here.
    private(set) var presentation: DSL.Model.ScreenTransition.ResolvedModalPresentation?
    private let interactive: DSL.Model.ScreenTransition.InteractiveConfig?

    /// Invoked when the backdrop is tapped (only when dimming is present and
    /// `dismissOnTap` is set). Wired to dismiss the modal through the engine.
    var onBackdropTap: (() -> Void)?

    /// Invoked once the engine-owned interactive sheet dismissal has fully played
    /// out, so the presenter can tear the modal down and clear its bookkeeping.
    var onInteractiveDismiss: (() -> Void)?

    /// An anchored popup with `lift`: a tap on its anchor (closes the popup,
    /// then the anchor runs its tap).
    var onAnchorTap: (() -> Void)?

    /// The lifted anchor as drawn when the popup opened: the anchor view
    /// itself (its own shape and content, not what is behind it), in window
    /// coordinates. Drawn above the dimming.
    var liftSnapshot: UIView?

    /// Over the lifted anchor, above the dimming: takes the tap meant for it.
    private lazy var liftView: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "app8.popupAnchor"
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleAnchorTap)))
        return view
    }()

    /// Bottom overlap of the keyboard with the container, tracked for avoidance.
    private var keyboardOverlap: CGFloat = 0

    // Frame-driven sheet interaction state (bottom/top sized sheets only).
    private var sheetRestingFrame: CGRect = .zero
    private var isInteractingSheet = false
    private weak var sheetPan: UIPanGestureRecognizer?

    private lazy var dimmingView: UIView = {
        let view = UIView()
        view.accessibilityIdentifier = "app8.dimming"
        if let material = dimming?.material {
            // A material instead of the colour (0.7.27): fills, gradients, blur.
            let materialView = MaterialView()
            materialView.isUserInteractionEnabled = false
            view.addSubview(materialView)
            materialView.cMakeEqualToSuperview()
            materialView.update(material: material)
        } else {
            view.backgroundColor = dimming?.color ?? .black
        }
        view.alpha = 0
        if dimming?.dismissOnTap == true {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap))
            view.addGestureRecognizer(tap)
        }
        return view
    }()

    /// Renders the container's drop shadow. Kept separate from the presented view
    /// because corner clipping (`masksToBounds`) would otherwise clip the shadow.
    private lazy var shadowView: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }()

    init(
        presentedViewController: UIViewController,
        presenting presentingViewController: UIViewController?,
        dimming: DSL.Model.ScreenTransition.ResolvedDimming?,
        presentation: DSL.Model.ScreenTransition.ResolvedModalPresentation?,
        interactive: DSL.Model.ScreenTransition.InteractiveConfig?
    ) {
        self.dimming = dimming
        self.presentation = presentation
        self.interactive = interactive
        super.init(presentedViewController: presentedViewController, presenting: presentingViewController)
    }

    /// A bottom/top sized sheet drives its interactive dismiss/stretch from the
    /// frame here (not the generic percent-driven driver), so the rubber-band can
    /// genuinely *grow* the sheet and the drag tracks the finger 1:1.
    var usesSheetInteraction: Bool {
        guard let presentation, let interactive, interactive.enabled else { return false }
        return presentation.align == .bottom || presentation.align == .top
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Frame

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView else { return .zero }
        if let layout = anchoredLayout() { return layout.frame }
        guard let presentation else { return containerView.bounds }
        return presentation.frame(
            in: containerView.bounds,
            safeArea: containerView.safeAreaInsets,
            keyboardHeight: keyboardOverlap
        )
    }

    // MARK: - Anchored popup (AnchoredPopup.swift)

    /// The anchor's frame in the container, when the popup is anchored.
    private var anchorInContainer: CGRect? {
        guard let containerView, let frame = presentation?.anchorFrame else { return nil }
        return containerView.convert(frame, from: nil)
    }

    private func anchoredLayout() -> AnchoredPopupLayout? {
        guard let containerView, let presentation, let anchor = anchorInContainer else { return nil }
        let size = presentation.size(in: containerView.bounds, safeArea: containerView.safeAreaInsets)
        let radius = presentation.corner?.resolvedRadius(in: size) ?? 0
        return AnchoredPopupLayout.make(anchor: anchor, cardSize: size, bounds: containerView.bounds,
                                        safeArea: containerView.safeAreaInsets, presentation: presentation, cornerRadius: radius)
    }

    /// The card's outline with its pointer as the presented view's mask, and
    /// room for the pointer outside the screen's safe area.
    private func applyAnchoredChrome(_ layout: AnchoredPopupLayout) {
        guard let presentedView, let presentation else { return }
        let radius = presentation.corner?.resolvedRadius(in: layout.card.size) ?? 0
        let mask = (presentedView.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
        mask.frame = CGRect(origin: .zero, size: layout.frame.size)
        mask.path = layout.path(cornerRadius: radius, curve: presentation.corner?.curve.ca ?? .continuous).cgPath
        presentedView.layer.mask = mask
        presentedView.layer.cornerRadius = 0
        presentedView.layer.masksToBounds = false
        let ph = CGFloat(presentation.pointer?.height ?? 0)
        let insets = UIEdgeInsets(top: layout.edge == .bottom ? ph : 0, left: 0, bottom: layout.edge == .top ? ph : 0, right: 0)
        if presentedViewController.additionalSafeAreaInsets != insets { presentedViewController.additionalSafeAreaInsets = insets }
    }

    /// `lift`: the anchor view itself is drawn above the dimming (what is
    /// behind it, a bar's glass or selection, stays dimmed), and a tap on it
    /// is taken.
    private func applyLift() {
        guard presentation?.lift == true, let containerView, let anchor = anchorInContainer else { return }
        liftView.frame = anchor
        if let snapshot = liftSnapshot, snapshot.superview !== liftView {
            snapshot.isUserInteractionEnabled = false
            liftView.addSubview(snapshot)
        }
        layoutLiftSnapshot()
        if liftView.superview == nil {
            if let presented = presentedView, presented.superview === containerView {
                containerView.insertSubview(liftView, belowSubview: presented)
            } else {
                containerView.addSubview(liftView)
            }
        }
    }

    /// The snapshot keeps its window frame inside the lift view.
    private func layoutLiftSnapshot() {
        guard let snapshot = liftSnapshot, let containerView, let windowFrame = presentation?.liftSnapshotFrame else { return }
        let inContainer = containerView.convert(windowFrame, from: nil)
        snapshot.frame = inContainer.offsetBy(dx: -liftView.frame.minX, dy: -liftView.frame.minY)
    }

    @objc private func handleAnchorTap() {
        onAnchorTap?()
    }

    // MARK: - Presentation lifecycle

    override func presentationTransitionWillBegin() {
        super.presentationTransitionWillBegin()
        guard let containerView else { return }

        if dimming != nil {
            dimmingView.frame = containerView.bounds
            dimmingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            containerView.insertSubview(dimmingView, at: 0)
        }

        if presentation?.shadow != nil {
            // Above the dimming, below the presented view.
            containerView.insertSubview(shadowView, aboveSubview: dimmingView)
            applyShadowChrome()
        }
        applyContainerChrome()
        applyLift()

        if presentation?.avoidsKeyboard == true, presentation?.anchorFrame == nil {
            observeKeyboard()
        }
        measureContentHeight()

        guard let dimming else { return }
        let target = CGFloat(dimming.opacity)
        guard let coordinator = presentedViewController.transitionCoordinator else {
            dimmingView.alpha = target
            return
        }
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.dimmingView.alpha = target
        })
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        super.presentationTransitionDidEnd(completed)
        if completed { contentMayHaveChanged() }
        guard completed, usesSheetInteraction, let containerView, sheetPan == nil else { return }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSheetPan(_:)))
        containerView.addGestureRecognizer(pan)
        sheetPan = pan
    }

    override func dismissalTransitionWillBegin() {
        super.dismissalTransitionWillBegin()
        guard dimming != nil else { return }
        guard let coordinator = presentedViewController.transitionCoordinator else {
            dimmingView.alpha = 0
            return
        }
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.dimmingView.alpha = 0
        })
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        if let containerView { dimmingView.frame = containerView.bounds }
        layoutPresentedAndShadow()
        if presentation?.lift == true, let anchor = anchorInContainer {
            liftView.frame = anchor
            layoutLiftSnapshot()
        }
    }

    // MARK: - Height from the content (transitions.md, "Height from the content")

    /// The view whose constraints give the content's height: the presented
    /// screen's own view.
    private var contentRoot: UIView? {
        if let modal = presentedViewController as? ModalViewController {
            return modal.topScreenViewController?.view ?? presentedView
        }
        return presentedView
    }

    private var contentMeasureScheduled = false
    /// Scroll views whose content height is a soft height in the measure.
    private var scrollHeightConstraints: [(UIScrollView, NSLayoutConstraint, NSKeyValueObservation)] = []

    /// The presented screen laid out again (its content may have changed
    /// height): measure on the next main-queue turn, once per turn.
    func contentMayHaveChanged() {
        guard presentation?.height == .content, !contentMeasureScheduled else { return }
        contentMeasureScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.contentMeasureScheduled = false
            self.measureContentHeight(animated: self.presentedViewController.transitionCoordinator == nil)
        }
    }

    /// `height: "content"`: the content's height at the card's width, as a
    /// self-sizing list row is measured (its constraints to the bottom decide;
    /// a scroll view counts with its content's height). Moves the card to it,
    /// animated as a sheet changes detent.
    private func measureContentHeight(animated: Bool = false) {
        guard var presentation, presentation.height == .content,
              let containerView, let root = contentRoot else { return }
        let width = presentation.size(in: containerView.bounds, safeArea: containerView.safeAreaInsets).width
        guard width > 0 else { return }
        if abs(root.bounds.width - width) > 0.5 || root.bounds.height == 0 {
            root.bounds.size = CGSize(width: width, height: max(root.bounds.height, 1))
        }
        root.layoutIfNeeded()
        followScrollContentHeights(in: root)
        let fitted = root.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let scale = max(containerView.traitCollection.displayScale, 1)
        let height = (fitted * scale - 0.01).rounded(.up) / scale
        if let old = presentation.contentHeight, abs(old - height) < 0.5 { return }
        presentation.contentHeight = height
        self.presentation = presentation
        guard animated, presentedView?.window != nil else {
            containerView.setNeedsLayout()
            return
        }
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.layoutPresentedAndShadow()
            self.presentedView?.layoutIfNeeded()
        }
    }

    /// The outermost scroll views of the content get a soft height (above the
    /// fitting's, below every required constraint) that follows their
    /// content: the card grows with them up to `maxHeight`, then they scroll.
    private func followScrollContentHeights(in root: UIView) {
        var found: [UIScrollView] = []
        func visit(_ view: UIView) {
            for sub in view.subviews {
                if let scroll = sub as? UIScrollView, !(sub is UITextView) { found.append(scroll) } else { visit(sub) }
            }
        }
        visit(root)
        for scroll in found where !scrollHeightConstraints.contains(where: { $0.0 === scroll }) {
            let constraint = scroll.heightAnchor.constraint(equalToConstant: Self.contentLength(of: scroll))
            constraint.priority = UILayoutPriority(500)
            constraint.identifier = "app8.popupContentHeight"
            constraint.isActive = true
            let observation = scroll.observe(\.contentSize, options: [.new]) { [weak self] scroll, _ in
                MainActor.assumeIsolated {
                    guard let self, let entry = self.scrollHeightConstraints.first(where: { $0.0 === scroll }) else { return }
                    let length = Self.contentLength(of: scroll)
                    guard abs(entry.1.constant - length) > 0.5 else { return }
                    entry.1.constant = length
                    self.contentMayHaveChanged()
                }
            }
            scrollHeightConstraints.append((scroll, constraint, observation))
        }
    }

    private static func contentLength(of scroll: UIScrollView) -> CGFloat {
        scroll.contentSize.height + scroll.contentInset.top + scroll.contentInset.bottom
    }

    // MARK: - Chrome

    /// Corner clipping on the presented view (rounded only on the edge the card
    /// hugs, for a clean sheet).
    private func applyContainerChrome() {
        guard let presentation, let presentedView else { return }
        if let layout = anchoredLayout() {
            applyAnchoredChrome(layout)
            return
        }
        presentedView.layer.maskedCorners = maskedCorners(for: presentation.align)
        if let corner = presentation.corner {
            presentedView.layer.cornerCurve = corner.curve.ca
            presentedView.layer.cornerRadius = corner.resolvedRadius(in: presentedView.bounds.size)
            presentedView.layer.masksToBounds = true
        }
    }

    private func applyShadowChrome() {
        guard let presentation, let layer = presentation.shadow?.layers.first else { return }
        shadowView.layer.shadowColor = layer.color.ui.cgColor
        shadowView.layer.shadowRadius = layer.radius
        shadowView.layer.shadowOffset = layer.offset.cgSize
        shadowView.layer.shadowOpacity = Float(layer.opacity)
    }

    /// Reposition the presented view + shadow to the resolved resting frame —
    /// unless an interaction currently owns the card's geometry:
    ///   • A frame-driven sheet pan/animation (`isInteractingSheet`) sets the card
    ///     frame itself; re-assigning it here would fight the drag, so we bail.
    ///   • A `transform`-driven generic dismiss leaves the resting frame intact but
    ///     moves the card via transform; we only keep the shadow glued to it
    ///     (re-assigning `frame` under a non-identity transform cancels it).
    private func layoutPresentedAndShadow() {
        if isInteractingSheet { return }

        let cardTransform = presentedView?.transform ?? .identity
        if !cardTransform.isIdentity {
            if presentation?.shadow != nil { shadowView.transform = cardTransform }
            return
        }

        let frame = frameOfPresentedViewInContainerView
        presentedView?.frame = frame
        if let layout = anchoredLayout() {
            applyAnchoredChrome(layout)
            syncShadow(to: frame)
            return
        }
        if let corner = presentation?.corner {
            // Keep the card's clip radius correct under resize / keyboard.
            presentedView?.layer.cornerRadius = corner.resolvedRadius(in: frame.size)
        }
        syncShadow(to: frame)
    }

    /// Pin the shadow view to a frame (identity transform), retracing its path.
    private func syncShadow(to frame: CGRect) {
        guard let presentation, presentation.shadow != nil else { return }
        shadowView.transform = .identity
        shadowView.frame = frame
        if let layout = anchoredLayout() {
            let r = presentation.corner?.resolvedRadius(in: layout.card.size) ?? 0
            shadowView.layer.shadowPath = layout.path(cornerRadius: r).cgPath
            return
        }
        let radius = presentation.corner?.resolvedRadius(in: frame.size) ?? 0
        shadowView.layer.shadowPath = UIBezierPath(
            roundedRect: CGRect(origin: .zero, size: frame.size), cornerRadius: radius
        ).cgPath
    }

    private func maskedCorners(for align: DSL.Model.ScreenTransition.ModalAlign) -> CACornerMask {
        switch align {
        case .bottom: return [.layerMinXMinYCorner, .layerMaxXMinYCorner]   // top corners only
        case .top:    return [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]   // bottom corners only
        case .center, .leading, .trailing:
            return [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        }
    }

    // MARK: - Keyboard avoidance

    private func observeKeyboard() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil
        )
    }

    @objc private func keyboardWillChangeFrame(_ note: Notification) {
        guard let containerView,
              let info = note.userInfo,
              let endFrame = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        else { return }

        let endInContainer = containerView.convert(endFrame, from: nil)
        keyboardOverlap = max(0, containerView.bounds.maxY - endInContainer.minY)

        let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        UIView.animate(withDuration: duration) { [weak self] in
            self?.layoutPresentedAndShadow()
        }
    }

    // MARK: - Frame-driven sheet interaction

    @objc private func handleSheetPan(_ gesture: UIPanGestureRecognizer) {
        guard let containerView, let card = presentedView,
              let presentation, let interactive else { return }
        let ty = gesture.translation(in: containerView).y
        // Signed so that *positive* always means "toward dismissal", whichever
        // edge the sheet hugs (down for a bottom sheet, up for a top sheet).
        let towardDismiss = (presentation.align == .top) ? -ty : ty

        switch gesture.state {
        case .began:
            sheetRestingFrame = frameOfPresentedViewInContainerView
            isInteractingSheet = true

        case .changed:
            // swipeToDismiss false: the sheet follows the finger with resistance and springs back.
            let drag = ModalDismissBlock.blocks(presentedViewController) && towardDismiss > 0
                ? ModalDismissBlock.resistance(towardDismiss) : towardDismiss
            let frame = sheetFrame(towardDismiss: drag, align: presentation.align)
            card.frame = frame
            syncShadow(to: frame)

        case .ended, .cancelled, .failed:
            let velocity = (presentation.align == .top)
                ? -gesture.velocity(in: containerView).y
                : gesture.velocity(in: containerView).y
            let travel = dismissTravel(align: presentation.align)
            let progress = travel > 0 ? max(0, towardDismiss) / travel : 0
            let dismiss = towardDismiss > 0 && !ModalDismissBlock.blocks(presentedViewController)
                && (progress >= CGFloat(interactive.threshold) || velocity >= CGFloat(interactive.velocity))
            if dismiss {
                animateSheetDismiss(align: presentation.align)
            } else {
                animateSheetSettle()
            }

        default:
            break
        }
    }

    /// The card frame for a given drag. Toward dismissal the sheet slides 1:1
    /// (linear finger tracking); away from it the sheet **stretches** with elastic
    /// resistance, its far edge anchored, so the background fills and bottom-pinned
    /// content stays put.
    private func sheetFrame(towardDismiss drag: CGFloat, align: DSL.Model.ScreenTransition.ModalAlign) -> CGRect {
        let rest = sheetRestingFrame
        if drag >= 0 {
            let dy = (align == .top) ? -drag : drag      // slide off-edge, 1:1
            return CGRect(x: rest.minX, y: rest.minY + dy, width: rest.width, height: rest.height)
        }
        let stretch = rubberBand(-drag, dimension: rest.height)
        switch align {
        case .top:   return CGRect(x: rest.minX, y: rest.minY, width: rest.width, height: rest.height + stretch)
        default:     return CGRect(x: rest.minX, y: rest.minY - stretch, width: rest.width, height: rest.height + stretch)
        }
    }

    /// Distance the card travels from rest until it's fully off the hugged edge.
    private func dismissTravel(align: DSL.Model.ScreenTransition.ModalAlign) -> CGFloat {
        guard let containerView else { return sheetRestingFrame.height }
        switch align {
        case .top: return sheetRestingFrame.maxY
        default:   return containerView.bounds.maxY - sheetRestingFrame.minY
        }
    }

    /// Classic diminishing-returns rubber-band curve.
    private func rubberBand(_ distance: CGFloat, dimension: CGFloat) -> CGFloat {
        let d = max(dimension, 1)
        return (1 - 1 / (abs(distance) * 0.55 / d + 1)) * d
    }

    /// A sheet's release: 0.3 s (back) or 0.25 s (off) ease-in-out, or the
    /// transition's `interactive.settle` (transitions.md, Settle).
    private func settleAnimator(defaultDuration: TimeInterval, animations: @escaping () -> Void) -> UIViewPropertyAnimator {
        let settle = interactive?.settle
        let timing = settle?.timingParameters ?? UICubicTimingParameters(animationCurve: .easeInOut)
        let animator = UIViewPropertyAnimator(duration: settle?.duration ?? defaultDuration, timingParameters: timing)
        animator.addAnimations(animations)
        return animator
    }

    private func animateSheetSettle() {
        let animator = settleAnimator(defaultDuration: 0.3) { [weak self] in
            guard let self else { return }
            presentedView?.frame = sheetRestingFrame
            // The sheet's content is pinned with Auto Layout, so changing the
            // card's frame alone won't animate the constraint-driven subviews
            // (background, bottom-pinned buttons) — they'd snap to the resting
            // layout. Force a layout pass *inside* the animation so the whole
            // hierarchy resizes together.
            presentedView?.layoutIfNeeded()
            syncShadow(to: sheetRestingFrame)
        }
        animator.addCompletion { [weak self] _ in
            self?.isInteractingSheet = false
        }
        animator.startAnimation()
    }

    private func animateSheetDismiss(align: DSL.Model.ScreenTransition.ModalAlign) {
        guard let containerView, let card = presentedView else { return }
        let rest = sheetRestingFrame
        let offY = (align == .top) ? -rest.height : containerView.bounds.maxY
        let target = CGRect(x: rest.minX, y: offY, width: rest.width, height: rest.height)
        let animator = settleAnimator(defaultDuration: 0.25) { [weak self] in
            card.frame = target
            self?.dimmingView.alpha = 0
            self?.syncShadow(to: target)
        }
        animator.addCompletion { [weak self] _ in
            guard let self else { return }
            presentedViewController.dismiss(animated: false)
            onInteractiveDismiss?()
        }
        animator.startAnimation()
    }

    // MARK: - Actions

    @objc private func handleBackdropTap() {
        if ModalDismissBlock.blocks(presentedViewController) { return } // swipeToDismiss false: a tap beside it does not close it
        onBackdropTap?()
    }
}

/// DSL `swipeToDismiss: false` (screen.md, 0.7.27) on the presented screen in front:
/// `isModalInPresentation` on what was presented (set by the front screen of its stack).
enum ModalDismissBlock {
    @MainActor static func blocks(_ presented: UIViewController?) -> Bool {
        presented?.isModalInPresentation == true
    }

    /// How far a held sheet moves for a drag toward dismissal: UIKit's resistance
    /// for `isModalInPresentation`, measured on iOS 26 (fixture SwipeToDismiss:
    /// 200 pt moves a page sheet 68 pt, 400 pt 102 pt): a rubber band with c 0.51
    /// over a fixed 205 pt, whatever the sheet's height.
    nonisolated static func resistance(_ drag: CGFloat) -> CGFloat {
        let c: CGFloat = 0.51, d: CGFloat = 205, x = max(0, drag)
        return (1 - 1 / (x * c / d + 1)) * d
    }
}
