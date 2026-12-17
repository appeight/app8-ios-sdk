//
//  CScrollViewView.swift
//  App8Engine
//

import UIKit
import Combine

class CScrollViewView: App8BaseView<DSL.Model.Component.ScrollView.C>, CViewProtocol {

    private var viewModel: CScrollViewViewModel?
    weak var materialView: MaterialView?
    /// contentView is used by CViewProtocol for corner masking - contains scrollView
    let contentView = UIView()
    private let scrollView = App8ZoomingScrollView()
    /// scrollContentView is the actual container for scroll content children
    private let scrollContentView = UIView()

    // nonisolated(unsafe): a slight race in scroll-update throttling is harmless.
    nonisolated(unsafe) private static var lastUpdateTime: [ObjectIdentifier: CFTimeInterval] = [:]
    private static let updateInterval: CFTimeInterval = 0.016

    /// Last known state for the scroll threshold. Initialized to false (below threshold)
    /// so the first scroll event doesn't spuriously fire .onScrollThreshold with $crossed=false.
    /// Fires only when crossing (state changes).
    private var lastScrollThresholdCrossed: Bool = false

    // MARK: - Zoom / stretchy top

    /// Zoom on (`maximumZoomScale` > 1): `scrollContentView` is frame-laid-out
    /// (not pinned to the content guide) so the scroll view can scale it.
    private var zoomMode = false
    private var doubleTapRecognizer: UITapGestureRecognizer?
    /// Bounds size the zoom content was last laid out for (at zoom scale 1).
    private var zoomLayoutSize: CGSize = .zero
    /// The first rendered child (stretchy top).
    private weak var topChildView: UIView?
    private var lastStretch: CGFloat = 0

    private var focusCancellable: AnyCancellable?
    private var keyboardCancellable: AnyCancellable?

    // MARK: - Auto-scroll (marquee)

    private var autoScrollDisplayLink: CADisplayLink?
    /// Timestamp of the previous tick — used for deltaTime so motion is
    /// independent of refresh rate (60 / 90 / 120 Hz).
    private var autoScrollLastTimestamp: CFTimeInterval?
    /// Length of the original (un-duplicated) content along the scroll axis;
    /// the offset wraps modulo this value when `infinite` is true.
    private var autoScrollOriginalLength: CGFloat = 0
    /// Fractional marquee position along the scroll axis, owned by the view.
    /// `UIScrollView` snaps `contentOffset` to the pixel grid (0.5pt at 2x),
    /// so a sub-pixel advance read back from it is lost — e.g. 30pt/s at
    /// 120Hz is 0.25pt/frame, which rounds straight back to the previous
    /// value and the marquee never moves. Accumulate here and only write.
    private var autoScrollPosition: CGFloat = 0
    /// Main-axis offset last written to the scroll view. If the live offset
    /// drifts from it by more than the pixel-rounding slack, something else
    /// (a drag, a programmatic scroll) moved the content — resync from it.
    private var autoScrollLastWrittenOffset: CGFloat = 0
    private var autoScrollSnapshot: UIView?
    /// Whether marquee setup has run for the current configuration; resets on `configureContent`.
    private var autoScrollDidInstall: Bool = false
    private var marqueeContainer: UIView?
    /// Trailing/bottom constraint pinning the marquee container to scrollContentView.
    /// Deactivated when the snapshot is installed so the snapshot can take over the trailing edge.
    private var marqueeContainerEndConstraint: NSLayoutConstraint?

    deinit {
        Self.lastUpdateTime.removeValue(forKey: ObjectIdentifier(self))
        // The auto-scroll CADisplayLink isn't invalidated here: it retains self,
        // so deinit can only run after the link was already invalidated (via
        // willMove(toWindow: nil)). Touching it from a nonisolated deinit would
        // also break Swift 6 strict concurrency since CADisplayLink isn't Sendable.
    }

    override func setup() {
        super.setup()
        // Views added in applyStyle to ensure correct z-order after materialView.
    }

    private var isViewHierarchySetup = false

    private func setupViewHierarchyIfNeeded() {
        guard !isViewHierarchySetup else { return }
        isViewHierarchySetup = true

        addSubview(contentView)
        contentView.cMakeEqualToSuperview()

        contentView.addSubview(scrollView)
        scrollView.cMakeEqualToSuperview()
        scrollView.clipsToBounds = true
        scrollView.contentInsetAdjustmentBehavior = .automatic  // overridden per-configure
        scrollView.delegate = self

        scrollView.addSubview(scrollContentView)
    }

    /// Vertical (the default direction). Nested vertical collections size
    /// to their content instead of scrolling inside this one.
    var scrollsVertically: Bool {
        (viewModel?.component.properties.direction ?? .vertical) == .vertical
    }

    func configure(viewModel: CScrollViewViewModel, superview: UIView? = nil, animated: Bool = true) {
        self.viewModel = viewModel
        guard let superview = superview ?? self.superview else {
            return
        }
        bindLayout(viewModel.layout, in: superview, viewRegistry: viewModel.service.componentRegistry.viewRegistry, parentComponentPath: viewModel.parentPath, keyboardService: viewModel.service.context.keyboardService, animated: animated)
        bindStyle(viewModel.style, animation: viewModel.animation)
        configureContent(viewModel: viewModel, animated: animated)
        setupAutoScrollToFocus()
    }

    // MARK: - Auto-scroll to Focused Input

    /// The keyboard's last end frame, in screen coordinates (zero: down).
    private var keyboardEndFrame: CGRect = .zero

    /// scroll-view.md, "The keyboard": the keyboard's room at the bottom and
    /// the focused field brought into view, on focus and on every keyboard
    /// frame change, with the keyboard's own duration and curve.
    /// The screen's focus manager, kept here: the keyboard and focus sinks run a turn
    /// later and must not reach the view model's `service` (unowned), which can be gone
    /// by then (a screen popped while the keyboard goes down).
    private weak var focusManager: FocusManager?
    private weak var keyboardSource: KeyboardHeightServiceProtocol?

    private func setupAutoScrollToFocus() {
        guard let viewModel else { return }
        focusManager = viewModel.service.context.focusManager
        keyboardSource = viewModel.service.context.keyboardService
        subscribeToKeyboardAndFocus()
    }

    /// Subscribes anew (configure, back in a window) from the weak references only.
    private func subscribeToKeyboardAndFocus() {
        focusCancellable?.cancel(); focusCancellable = nil
        keyboardCancellable?.cancel(); keyboardCancellable = nil
        guard let focusManager, let keyboard = keyboardSource else { return }
        keyboardEndFrame = keyboard.plainAnimationItem.frame
        focusCancellable = focusManager.focusChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] focusedId in
                guard let self, focusedId != nil else { return }
                self.followKeyboard(duration: 0.25, curve: .curveEaseInOut)
            }
        keyboardCancellable = keyboard.keyboardAnimationItem
            .sink { [weak self] item in
                guard let self else { return }
                self.keyboardEndFrame = item.frame
                // One turn later: a sheet takes its place for the keyboard
                // in the same notification, and its frame is read here.
                DispatchQueue.main.async { [weak self] in
                    self?.followKeyboard(duration: item.duration ?? 0.25, curve: item.curve ?? .curveEaseInOut)
                }
            }
    }

    /// The focused field when it lies inside this scroll view's content.
    private func focusedFieldInContent() -> UIView? {
        guard let view = focusManager?.focusedView,
              view.isDescendant(of: scrollContentView) else { return nil }
        return view
    }

    private func followKeyboard(duration: TimeInterval, curve: UIView.AnimationOptions) {
        guard scrollsVertically, !zoomMode, let window = scrollView.window else { return }
        let keyboardInWindow = keyboardEndFrame.height > 0
            ? window.convert(keyboardEndFrame, from: window.screen.coordinateSpace) : .zero
        let field = focusedFieldInContent()
        // The room is kept while the keyboard is up and a field of this
        // scroll view has the focus; it goes with the keyboard.
        let covered = field == nil && scrollView.keyboardRoom == 0 ? 0
            : KeyboardReveal.overlap(scrollFrame: scrollView.convert(scrollView.bounds, to: window), keyboardFrame: keyboardInWindow)
        // The safe area UIKit already adds at the bottom lies under the keyboard too.
        let systemBottom = max(0, scrollView.adjustedContentInset.bottom - scrollView.contentInset.bottom)
        let room = max(0, covered - systemBottom)
        let target: CGFloat? = field.flatMap { field in
            let frame = field.convert(field.bounds, to: scrollView)
            let others = (focusManager?.otherFocusableViews ?? [])
                .filter { $0.window != nil && !$0.isHidden && $0.isDescendant(of: scrollContentView) }
                .map { $0.convert($0.bounds, to: scrollView) }
            let gap = KeyboardReveal.gapToNext(below: frame, among: others) ?? 0
            return KeyboardReveal.offset(
                showing: frame, gapBelow: gap, offset: scrollView.contentOffset.y, height: scrollView.bounds.height,
                topInset: scrollView.adjustedContentInset.top,
                bottomInset: scrollView.adjustedContentInset.bottom - scrollView.keyboardRoom + room,
                contentHeight: scrollView.contentSize.height)
        }
        guard abs(room - scrollView.keyboardRoom) > 0.5 || target != nil else { return }
        UIView.animate(withDuration: duration, delay: 0, options: [curve, .beginFromCurrentState, .allowUserInteraction]) {
            self.scrollView.keyboardRoom = room
            if let target { self.scrollView.contentOffset.y = target }
        }
    }

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        // Set up view hierarchy after materialView is inserted.
        setupViewHierarchyIfNeeded()
    }

    private func configureContent(viewModel: CScrollViewViewModel, animated: Bool = false) {
        setupViewHierarchyIfNeeded()

        scrollContentView.subviews.forEach {
            $0.rfs(animatables: { $0?.alpha = .zero }, animated: animated)
        }

        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.deactivate(scrollContentView.constraints.filter { $0.firstItem === scrollContentView || $0.secondItem === scrollContentView })

        let direction = viewModel.component.properties.direction ?? .vertical
        let showsIndicator = viewModel.component.properties.showsIndicator ?? true
        let insetAdjustment = viewModel.component.properties.contentInsetAdjustment ?? .automatic
        // A vertical scroll view nested in the screen (not the controller's root
        // view) gets `.automatic` treated as `.scrollableAxes` by UIKit: while its
        // content is shorter than its bounds it gets no top inset and the content
        // starts under the navigation bar. `.always` keeps it below the bar at
        // rest whatever its length; it still scrolls under the bar's edge effect.
        if insetAdjustment == .automatic {
            scrollView.contentInsetAdjustmentBehavior = direction == .vertical ? .always : .automatic
        } else {
            // `never` and `bottom`: UIKit adjusts nothing; the bottom inset is
            // managed by the scroll view itself (`updateManagedBottomInset`).
            scrollView.contentInsetAdjustmentBehavior = .never
        }
        scrollView.insetAdjustmentMode = direction == .vertical ? insetAdjustment : .automatic

        let props = viewModel.component.properties
        let bounces = props.bounces ?? true
        scrollView.bounces = bounces
        // Every scrollable screen bounces, also when its content is shorter
        // than the viewport (layout.md, "Scrolling and bounce").
        scrollView.alwaysBounceVertical = bounces && direction == .vertical
        scrollView.isPagingEnabled = props.pagingEnabled ?? false
        if let dismissMode = props.keyboardDismissMode {
            scrollView.keyboardDismissMode = dismissMode.ui
        }
        if let decelerationRate = props.decelerationRate {
            scrollView.decelerationRate = decelerationRate.ui
        }

        switch direction {
        case .vertical:
            scrollView.showsVerticalScrollIndicator = showsIndicator
            scrollView.showsHorizontalScrollIndicator = false
        case .horizontal:
            scrollView.showsHorizontalScrollIndicator = showsIndicator
            scrollView.showsVerticalScrollIndicator = false
        }

        if let inset = viewModel.component.properties.contentInset {
            scrollView.contentInset = UIEdgeInsets(
                top: inset.top ?? 0,
                left: inset.left ?? 0,
                bottom: inset.bottom ?? 0,
                right: inset.right ?? 0
            )
        }
        scrollView.authoredBottomInset = viewModel.component.properties.contentInset?.bottom ?? 0

        configureZoom(props: props)

        // scrollContentView edges pinned to scrollView's content layout guide
        if zoomMode {
            // Frame layout (see `layoutZoomContentIfNeeded`). Children still use
            // Auto Layout inside scrollContentView.
            scrollContentView.translatesAutoresizingMaskIntoConstraints = true
        } else {
            scrollContentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor).isActive = true
            scrollContentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor).isActive = true
            scrollContentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor).isActive = true
            scrollContentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor).isActive = true

            // Match frame layout guide for non-scrolling axis
            switch direction {
            case .vertical:
                scrollContentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor).isActive = true
            case .horizontal:
                scrollContentView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor).isActive = true
            }
        }

        // Tear down any previous marquee state before re-rendering — clears
        // snapshot, display link, and container so the new content gets a
        // fresh setup. Idempotent: no-op when not in marquee mode.
        teardownAutoScroll()
        autoScrollDidInstall = false

        let autoScrollProps = viewModel.component.properties.autoScroll
        if autoScrollProps != nil {
            // Marquee mode: render children into a dedicated container pinned to
            // scrollContentView's leading/top/bottom and trailing (initially, so
            // layout can compute the intrinsic length). Once the snapshot installs,
            // its trailing constraint is deactivated so scrollContentView ends up
            // at exactly 2× the original length without stretching anything.
            let container = UIView()
            container.translatesAutoresizingMaskIntoConstraints = false
            scrollContentView.addSubview(container)
            let endConstraint: NSLayoutConstraint
            switch direction {
            case .horizontal:
                endConstraint = container.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor)
                NSLayoutConstraint.activate([
                    container.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor),
                    container.topAnchor.constraint(equalTo: scrollContentView.topAnchor),
                    container.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor),
                    endConstraint,
                ])
            case .vertical:
                endConstraint = container.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor)
                NSLayoutConstraint.activate([
                    container.topAnchor.constraint(equalTo: scrollContentView.topAnchor),
                    container.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor),
                    container.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor),
                    endConstraint,
                ])
            }
            marqueeContainer = container
            marqueeContainerEndConstraint = endConstraint

            viewModel.component.children.forEach { child in
                viewModel.service.renderComponent(child, superview: container, parentPath: viewModel.componentPath, parentVariableStore: viewModel.variableStore)
            }

            // Marquee: user shouldn't drag the auto-scrolling carousel.
            scrollView.isScrollEnabled = false

            // Defer snapshot creation until autolayout has measured the children —
            // we need the real intrinsic length before sizing the duplicate.
            DispatchQueue.main.async { [weak self] in
                self?.installAutoScrollIfNeeded()
            }
        } else {
            scrollView.isScrollEnabled = true
            endStretch()
            lastStretch = 0
            for (index, child) in viewModel.component.children.enumerated() {
                let result = viewModel.service.renderComponent(child, superview: scrollContentView, parentPath: viewModel.componentPath, parentVariableStore: viewModel.variableStore)
                if index == 0 { topChildView = result.view }
            }
            zoomLayoutSize = .zero
            setNeedsLayout()
        }
    }

    // MARK: - Zoom

    private func configureZoom(props: DSL.Model.Component.ScrollView.Properties) {
        zoomMode = props.zoomEnabled && props.autoScroll == nil
        scrollView.zoomScale = 1
        scrollView.minimumZoomScale = zoomMode ? (props.minimumZoomScale ?? 1) : 1
        scrollView.maximumZoomScale = zoomMode ? max(props.maximumZoomScale ?? 1, scrollView.minimumZoomScale) : 1
        scrollView.bouncesZoom = true
        scrollView.passesEdgePansToPager = zoomMode
        scrollView.claimsPullDown = props.stretchesTopChild == true && (props.direction ?? .vertical) == .vertical
        scrollView.managesBottomInset = !zoomMode
        if zoomMode {
            scrollView.contentInset = .zero
            scrollView.contentInsetAdjustmentBehavior = .never
        } else {
            scrollView.updateManagedBottomInset()
        }

        let wantsDoubleTap = zoomMode && (props.doubleTapZoom ?? true)
        if wantsDoubleTap, doubleTapRecognizer == nil {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            tap.numberOfTapsRequired = 2
            scrollView.addGestureRecognizer(tap)
            doubleTapRecognizer = tap
        }
        doubleTapRecognizer?.isEnabled = wantsDoubleTap
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomMode {
            // The scroll view is a grandchild: lay it out now so its bounds are
            // current (a cell's first pass would otherwise read a zero size and
            // never size the zoom content).
            contentView.layoutIfNeeded()
        }
        layoutZoomContentIfNeeded()
    }

    /// Sizes the zoom content to the scroll view's bounds at scale 1. A size
    /// change (rotation, a stretching parent) resets the zoom.
    private func layoutZoomContentIfNeeded() {
        guard zoomMode else { return }
        let size = scrollView.bounds.size
        guard size.width > 0, size.height > 0, size != zoomLayoutSize else { return }
        zoomLayoutSize = size
        scrollView.zoomScale = 1
        scrollContentView.transform = .identity
        scrollContentView.frame = CGRect(origin: .zero, size: size)
        scrollView.contentSize = size
        scrollView.contentOffset = .zero
        scrollContentView.layoutIfNeeded()
        if scrollView.minimumZoomScale != 1 {
            scrollView.zoomScale = max(scrollView.minimumZoomScale, min(1, scrollView.maximumZoomScale))
        }
        centerZoomedContent()
    }

    /// Keeps the zoomed content centered while it is smaller than the frame.
    private func centerZoomedContent() {
        let bounds = scrollView.bounds.size
        let content = scrollView.contentSize
        let insetX = max(0, (bounds.width - content.width) / 2)
        let insetY = max(0, (bounds.height - content.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        let minScale = scrollView.minimumZoomScale
        if scrollView.zoomScale > minScale + 0.01 {
            scrollView.setZoomScale(minScale, animated: true)
            return
        }
        let target = min(2.5, scrollView.maximumZoomScale)
        guard target > scrollView.zoomScale else { return }
        let point = recognizer.location(in: scrollContentView)
        let size = CGSize(width: scrollView.bounds.width / target, height: scrollView.bounds.height / target)
        let rect = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        scrollView.zoom(to: rect, animated: true)
    }

    // MARK: - Stretchy top

    /// Pull-down at the top (scroll-view.md, "Stretchy top"): the hero's
    /// frame grows by the pull with its top on the scroll view's top edge;
    /// only its background scales, its other children are laid out again in
    /// the taller frame (see `StretchyCoverSession`). The content below keeps
    /// its layout and moves with the pull as usual.
    private func applyStretchyTop() {
        guard let props = viewModel?.component.properties,
              props.stretchesTopChild == true,
              (props.direction ?? .vertical) == .vertical,
              !zoomMode, !measuringStretchRest,
              let child = topChildView else { return }
        let pull = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
        guard abs(pull - lastStretch) > 0.01 || (pull == 0) != (lastStretch == 0) else { return }
        lastStretch = pull
        if pull == 0 {
            endStretch()
            return
        }
        if stretchSession == nil || stretchSession?.hero.isDescendant(of: child) != true {
            endStretch()
            let hero = Self.stretchHero(from: child)
            // A hero whose height comes from its content can already have
            // lost height to this first frame of the pull (see
            // `StretchyCoverSession`): lay it out at rest first.
            if hero is CView {
                measuringStretchRest = true
                let offset = scrollView.bounds.origin
                scrollView.bounds.origin.y = -scrollView.adjustedContentInset.top
                scrollView.layoutIfNeeded()
                stretchSession = StretchyCoverSession(hero: hero)
                scrollView.bounds.origin = offset
                measuringStretchRest = false
            } else {
                stretchSession = StretchyCoverSession(hero: hero)
            }
        }
        stretchSession?.update(pull: pull)
    }

    private func endStretch() {
        stretchSession?.end()
        stretchSession = nil
    }

    /// The current pull (nil at rest).
    private var stretchSession: StretchyCoverSession?
    /// Set while the hero is laid out at rest for a new pull.
    private var measuringStretchRest = false

    /// The hero of a stretchy top: `first`, or, while it is a container whose
    /// height comes from its content (a vertical stack, or a view without a
    /// height of its own whose first child is pinned to its top), its first
    /// visible child, repeated. A view with a height of its own (`height: 400`,
    /// `height = width × 1.5`) is the hero.
    static func stretchHero(from first: UIView) -> UIView {
        var current = first
        for _ in 0..<12 {
            guard let next = heroChild(of: current) else { break }
            current = next
        }
        return current
    }

    private static func heroChild(of view: UIView) -> UIView? {
        if let stackComponent = view as? CStackViewView {
            guard !hasOwnHeight(stackComponent),
                  let stack = firstDescendant(UIStackView.self, in: stackComponent, depth: 2),
                  stack.axis == .vertical else { return nil }
            return stack.arrangedSubviews.first { !$0.isHidden }
        }
        guard view is CView, !hasOwnHeight(view) else { return nil }
        // A `view` component lays its children out in a content view filling it.
        let content = view.subviews.first { sub in sub.subviews.contains { $0.accessibilityIdentifier != nil } } ?? view
        guard let firstChild = content.subviews.first(where: { !$0.isHidden && $0.accessibilityIdentifier != nil }),
              isPinnedToTop(firstChild, in: content), isContainer(firstChild) else { return nil }
        return firstChild
    }

    /// A stack, or a `view` with children of its own: a wrapper the hero can
    /// sit in. A leaf (an image, a video, a pager, an empty view) pinned to
    /// the top is the container's background, not its hero.
    private static func isContainer(_ view: UIView) -> Bool {
        if view is CStackViewView { return true }
        guard let box = view as? CView else { return false }
        return box.contentView.subviews.contains { $0.accessibilityIdentifier != nil }
    }

    private static func firstDescendant<T: UIView>(_ type: T.Type, in view: UIView, depth: Int) -> T? {
        guard depth > 0 else { return nil }
        for sub in view.subviews {
            if let match = sub as? T { return match }
            if let match = firstDescendant(type, in: sub, depth: depth - 1) { return match }
        }
        return nil
    }

    /// Whether `view` has a required height of its own (a constant, or
    /// relative to its width or another view), not one that comes from its content.
    static func hasOwnHeight(_ view: UIView) -> Bool {
        var candidates = view.constraints
        if let superview = view.superview { candidates += superview.constraints }
        if let owner = view as? App8ConstraintOwning { candidates += owner.app8InstalledConstraints }
        return candidates.contains { c in
            guard c.isActive, c.relation == .equal, c.priority.rawValue >= 750,
                  c.firstItem === view, c.firstAttribute == .height else { return false }
            guard let other = c.secondItem as? UIView else { return true }   // a constant
            return !other.isDescendant(of: view)
        }
    }

    private static func isPinnedToTop(_ child: UIView, in parent: UIView) -> Bool {
        var candidates = parent.constraints + child.constraints
        if let owner = child as? App8ConstraintOwning { candidates += owner.app8InstalledConstraints }
        return candidates.contains { c in
            guard c.isActive, c.relation == .equal else { return false }
            // Flush with the top: a child set down from it (`constant` 40) is
            // content inside the container, not its hero.
            guard abs(c.constant) < 0.5 else { return false }
            if c.firstItem === child, c.firstAttribute == .top, c.secondItem === parent, c.secondAttribute == .top { return true }
            if c.secondItem === child, c.secondAttribute == .top, c.firstItem === parent, c.firstAttribute == .top { return true }
            return false
        }
    }

    /// Uniform scale `(h + d) / h` about the bottom edge's centre, for a view
    /// whose anchor is its centre.
    nonisolated static func stretchTransform(height h: CGFloat, pull d: CGFloat) -> CGAffineTransform {
        StretchyCoverSession.scale(height: h, pull: d)
    }

    // MARK: - Auto-scroll lifecycle

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Resume animation when reattached to a window.
        if window != nil, viewModel?.component.properties.autoScroll != nil {
            if !autoScrollDidInstall {
                DispatchQueue.main.async { [weak self] in
                    self?.installAutoScrollIfNeeded()
                }
            } else {
                startAutoScrollDisplayLink()
            }
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        // Stop the display link on detach so it doesn't keep firing or retain self.
        if newWindow == nil {
            stopAutoScrollDisplayLink()
            focusCancellable?.cancel(); focusCancellable = nil
            keyboardCancellable?.cancel(); keyboardCancellable = nil
        } else if focusCancellable == nil {
            subscribeToKeyboardAndFocus()
        }
    }

    /// Installs the duplicated marquee content (if `infinite`) and starts the
    /// display link. Safe to call multiple times — guarded by `autoScrollDidInstall`.
    ///
    /// We re-render the children into a fresh duplicate container rather than
    /// taking a `snapshotView`: a snapshot captures only what's drawn, so
    /// async-loaded images would be blank. The duplicate runs its own load
    /// lifecycle and fills in independently of the original's timing.
    private func installAutoScrollIfNeeded() {
        guard let viewModel,
              let autoScroll = viewModel.component.properties.autoScroll,
              let container = marqueeContainer,
              !autoScrollDidInstall else { return }

        scrollView.layoutIfNeeded()

        let direction = viewModel.component.properties.direction ?? .vertical
        let originalLength: CGFloat = direction == .horizontal ? container.bounds.width : container.bounds.height
        guard originalLength > 0 else { return }

        autoScrollOriginalLength = originalLength

        let infinite = autoScroll.infinite ?? true
        let loopGap = autoScroll.loopGap ?? 0
        if infinite {
            // Build the duplicate as a sibling of `container`. Detaching the
            // container's trailing/bottom constraint lets the duplicate claim
            // the trailing edge; `container.width = duplicate.width` makes
            // scrollContentView span exactly 2× the original length (+ loopGap).
            let duplicate = UIView()
            duplicate.translatesAutoresizingMaskIntoConstraints = false
            scrollContentView.addSubview(duplicate)
            autoScrollSnapshot = duplicate

            marqueeContainerEndConstraint?.isActive = false

            switch direction {
            case .horizontal:
                NSLayoutConstraint.activate([
                    duplicate.leadingAnchor.constraint(equalTo: container.trailingAnchor, constant: loopGap),
                    duplicate.topAnchor.constraint(equalTo: scrollContentView.topAnchor),
                    duplicate.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor),
                    duplicate.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor),
                    duplicate.widthAnchor.constraint(equalTo: container.widthAnchor),
                ])
            case .vertical:
                NSLayoutConstraint.activate([
                    duplicate.topAnchor.constraint(equalTo: container.bottomAnchor, constant: loopGap),
                    duplicate.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor),
                    duplicate.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor),
                    duplicate.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor),
                    duplicate.heightAnchor.constraint(equalTo: container.heightAnchor),
                ])
            }

            // Unique parentPath suffix so duplicate child paths don't collide
            // with the originals in the view registry.
            let duplicatePath = viewModel.componentPath + ".marqueeClone"
            viewModel.component.children.forEach { child in
                viewModel.service.renderComponent(
                    child,
                    superview: duplicate,
                    parentPath: duplicatePath,
                    parentVariableStore: viewModel.variableStore
                )
            }

            // Wrap cycle includes the gap so the seam stays invisible: at
            // offset (originalLength + loopGap) the viewport shows the duplicate
            // at its start, identical to resetting offset to 0.
            autoScrollOriginalLength = originalLength + loopGap
        }

        autoScrollDidInstall = true
        if window != nil {
            startAutoScrollDisplayLink()
        }
    }

    private func startAutoScrollDisplayLink() {
        guard autoScrollDisplayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(autoScrollTick(_:)))
        link.add(to: .main, forMode: .common)
        autoScrollDisplayLink = link
        autoScrollLastTimestamp = nil
        // Seed the fractional position from wherever the content currently is
        // (0 on first start, the preserved offset on a resume).
        let direction = viewModel?.component.properties.direction ?? .vertical
        autoScrollPosition = direction == .horizontal ? scrollView.contentOffset.x : scrollView.contentOffset.y
        autoScrollLastWrittenOffset = autoScrollPosition
    }

    private func stopAutoScrollDisplayLink() {
        autoScrollDisplayLink?.invalidate()
        autoScrollDisplayLink = nil
        autoScrollLastTimestamp = nil
    }

    private func teardownAutoScroll() {
        stopAutoScrollDisplayLink()
        autoScrollSnapshot?.removeFromSuperview()
        autoScrollSnapshot = nil
        marqueeContainer?.removeFromSuperview()
        marqueeContainer = nil
        marqueeContainerEndConstraint = nil
        autoScrollOriginalLength = 0
        autoScrollPosition = 0
        autoScrollLastWrittenOffset = 0
    }

    /// Per-frame tick. Advances `contentOffset` by `speed * deltaTime`; when
    /// `infinite`, wraps modulo the original content length for a seamless loop.
    @objc private func autoScrollTick(_ link: CADisplayLink) {
        guard let viewModel,
              let autoScroll = viewModel.component.properties.autoScroll else {
            stopAutoScrollDisplayLink()
            return
        }
        let now = link.timestamp
        guard let last = autoScrollLastTimestamp else {
            autoScrollLastTimestamp = now
            return
        }
        let dt = now - last
        autoScrollLastTimestamp = now

        let advance = autoScroll.speed * CGFloat(dt)
        let direction = viewModel.component.properties.direction ?? .vertical
        let infinite = autoScroll.infinite ?? true

        // Wrap length is recomputed live from the marquee container's current
        // main-axis size rather than the value measured once at install. The
        // duplicate is pinned by constraints (`duplicate.leading == container.trailing
        // + loopGap`, `duplicate.width == container.width`), so its start always
        // sits at `container.length + loopGap` from the origin. If the content
        // resizes after install (async image loads, layout compression, a corner
        // re-resolve, …) a cached length would no longer match that seam — the
        // loop would jump by the stale-vs-current delta on every wrap. Reading
        // the live container size keeps the seam exact and self-correcting.
        let containerLength: CGFloat = marqueeContainer.map {
            direction == .horizontal ? $0.bounds.width : $0.bounds.height
        } ?? 0
        let loopGap = autoScroll.loopGap ?? 0
        let length = containerLength > 0
            ? (infinite ? containerLength + loopGap : containerLength)
            : autoScrollOriginalLength

        // Never advance from the scroll view's own offset: it is pixel-snapped,
        // so a sub-pixel step would round back to where it started (see
        // `autoScrollPosition`). Only resync when the live offset has moved
        // away from what we last wrote — i.e. something external scrolled it.
        var offset = scrollView.contentOffset
        let live = direction == .horizontal ? offset.x : offset.y
        if abs(live - autoScrollLastWrittenOffset) > 1 {
            autoScrollPosition = live
        }

        autoScrollPosition += advance
        if infinite, length > 0 {
            if autoScrollPosition >= length {
                autoScrollPosition -= length
            } else if autoScrollPosition < 0 {
                autoScrollPosition += length
            }
        }
        autoScrollLastWrittenOffset = autoScrollPosition

        switch direction {
        case .horizontal: offset.x = autoScrollPosition
        case .vertical: offset.y = autoScrollPosition
        }
        scrollView.contentOffset = offset
    }
}

// MARK: - StreamingUpdatable

extension CScrollViewView: StreamingUpdatable {

    @discardableResult
    func streamingUpdate(
        component: DSL.Model.Component.`Any`,
        service: ComponentService,
        parentVariableStore: VariableStoreProtocol,
        componentPath: String,
        animated: Bool
    ) -> ComponentViewModelAbstract? {
        guard let entity = component.asEntity(),
              let vm = CScrollViewViewModel(
                  component: entity,
                  service: service,
                  componentPath: componentPath,
                  parentVariableStore: parentVariableStore
              ) else { return nil }

        self.viewModel = vm
        bindStyle(vm.style, animation: vm.animation)
        configureContent(viewModel: vm, animated: animated)
        return vm
    }
}

// MARK: - UIScrollViewDelegate

extension CScrollViewView: UIScrollViewDelegate {

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        zoomMode ? scrollContentView : nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard zoomMode else { return }
        centerZoomedContent()
        updateOutputVariable(scrollView)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        applyStretchyTop()
        let props = viewModel?.component.properties
        let hasOutputVar = props?.outputVariable != nil
        let hasThreshold = props?.scrollThreshold != nil

        guard hasOutputVar || hasThreshold else { return }

        let now = CACurrentMediaTime()
        let key = ObjectIdentifier(self)
        if let lastTime = Self.lastUpdateTime[key], now - lastTime < Self.updateInterval {
            return
        }
        Self.lastUpdateTime[key] = now

        let direction = props?.direction ?? .vertical
        // Normalize so 0 = resting position, accounting for content inset adjustment.
        let rawOffset = direction == .horizontal ? scrollView.contentOffset.x : scrollView.contentOffset.y
        let inset = direction == .horizontal ? scrollView.adjustedContentInset.left : scrollView.adjustedContentInset.top
        let offset = rawOffset + inset

        if let outputVar = props?.outputVariable {
            try? viewModel?.variableStore.setValue(name: outputVar, value: outputValue(offset: offset))
        }

        checkScrollThreshold(offset: offset)
    }

    /// Fires .onScrollThreshold action when the scroll offset crosses the configured threshold.
    /// Injects `$crossed` (true when past threshold) and `$offset` overlays into the action context.
    private func checkScrollThreshold(offset: CGFloat) {
        guard let threshold = viewModel?.component.properties.scrollThreshold,
              let viewModel = viewModel else { return }

        let crossed = offset >= threshold
        guard crossed != lastScrollThresholdCrossed else { return }
        lastScrollThresholdCrossed = crossed

        // Defer firing so sync side-effects don't interfere with the active scroll gesture.
        DispatchQueue.main.async { [weak viewModel] in
            guard let viewModel = viewModel else { return }
            let context = VariableContext(store: viewModel.variableStore)
                .overlaying("$crossed", value: crossed)
                .overlaying("$offset", value: Double(offset))
            viewModel.dispatchTrigger(.onScrollThreshold) { action in
                viewModel.executeAction(action, context: context)
            }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        updateOutputVariable(scrollView)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            updateOutputVariable(scrollView)
        }
    }

    private func updateOutputVariable(_ scrollView: UIScrollView) {
        guard let outputVar = viewModel?.component.properties.outputVariable else { return }
        let direction = viewModel?.component.properties.direction ?? .vertical
        let rawOffset = direction == .horizontal ? scrollView.contentOffset.x : scrollView.contentOffset.y
        let inset = direction == .horizontal ? scrollView.adjustedContentInset.left : scrollView.adjustedContentInset.top
        let offset = rawOffset + inset
        try? viewModel?.variableStore.setValue(name: outputVar, value: outputValue(offset: offset))
    }

    /// Plain offset, or `{ offset, zoomScale }` when zoom is on.
    private func outputValue(offset: CGFloat) -> Any {
        guard zoomMode else { return offset }
        return ["offset": Double(offset), "zoomScale": Double(scrollView.zoomScale)] as [String: Any]
    }
}

// MARK: - NestedScrollStateRestorable

extension CScrollViewView: NestedScrollStateRestorable {

    /// Opt out for auto-scrolling marquees: they drive their own offset.
    var nestedScrollStateId: String? {
        guard let viewModel, viewModel.component.properties.autoScroll == nil else { return nil }
        return viewModel.componentPath.split(separator: ".").last.map(String.init)
    }

    var nestedScrollOffset: CGPoint? { scrollView.contentOffset }

    func restoreNestedScrollOffset(_ offset: CGPoint?) {
        let apply = { [weak self] in
            guard let self else { return }
            self.scrollView.layoutIfNeeded()
            self.scrollView.app8SetClampedContentOffset(offset ?? self.scrollView.app8RestOffset)
        }
        apply()
        // Reparented content (labels, images) may resize on the next pass.
        DispatchQueue.main.async(execute: apply)
    }
}

// MARK: - App8ZoomingScrollView

/// A scroll view that, while zoom is on, lets a horizontal pan it cannot use
/// (at scale 1, or at a content edge) fall through to an enclosing pager, so a
/// zoomable page inside a horizontal paging collection still swipes pages.
final class App8ZoomingScrollView: UIScrollView {

    var passesEdgePansToPager = false
    /// `stretchesTopChild`: the pull-down at the top belongs to this scroll view
    /// (a zoom transition's interactive dismiss must not take it).
    var claimsPullDown = false

    // MARK: Bottom inset (scroll-view.md, "ContentInsetAdjustment Values")

    typealias InsetAdjustment = DSL.Model.Component.ScrollView.Properties.ContentInsetAdjustment

    /// `contentInsetAdjustment` of a vertical scroll view (`automatic` otherwise).
    var insetAdjustmentMode: InsetAdjustment = .automatic {
        didSet { if oldValue != insetAdjustmentMode { updateManagedBottomInset() } }
    }
    /// The authored `contentInset.bottom`.
    var authoredBottomInset: CGFloat = 0 {
        didSet { if oldValue != authoredBottomInset { updateManagedBottomInset() } }
    }
    /// Set by the screen's `bottomBar` on the main vertical scroll view it
    /// covers: with `never` it still gets the bar's height as bottom inset.
    var isUnderBottomBar = false {
        didSet { if oldValue != isUnderBottomBar { updateManagedBottomInset() } }
    }
    /// False while zoom owns the insets.
    var managesBottomInset = true

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateManagedBottomInset()
    }

    /// `contentInset.bottom` for the inset mode: `automatic` leaves the safe
    /// area to UIKit (the authored inset only), `bottom` adds the bottom safe
    /// area, and `never` adds it only under a screen `bottomBar` (whose height
    /// is part of the safe area) so the last content scrolls above the bar.
    nonisolated static func bottomContentInset(mode: InsetAdjustment, authored: CGFloat, safeAreaBottom: CGFloat, underBottomBar: Bool) -> CGFloat {
        switch mode {
        case .automatic: return authored
        case .bottom: return authored + max(0, safeAreaBottom)
        case .never: return underBottomBar ? authored + max(0, safeAreaBottom) : authored
        }
    }

    /// The part of the scroll view the keyboard covers, beyond the safe area
    /// UIKit adds (scroll-view.md, "The keyboard"): extra bottom room while a
    /// field inside has the focus and the keyboard is up.
    var keyboardRoom: CGFloat = 0 {
        didSet { if abs(oldValue - keyboardRoom) > 0.01 { updateManagedBottomInset() } }
    }

    func updateManagedBottomInset() {
        guard managesBottomInset else { return }
        // `automatic` leaves the authored inset as it is, until the keyboard needs room.
        if insetAdjustmentMode == .automatic, keyboardRoom == 0,
           abs(contentInset.bottom - authoredBottomInset) < 0.5, verticalScrollIndicatorInsets.bottom == 0 { return }
        let bottom = Self.bottomContentInset(mode: insetAdjustmentMode, authored: authoredBottomInset,
                                             safeAreaBottom: safeAreaInsets.bottom, underBottomBar: isUnderBottomBar) + keyboardRoom
        if abs(contentInset.bottom - bottom) > 0.5 { contentInset.bottom = bottom }
        let indicator = max(0, bottom - authoredBottomInset)
        if abs(verticalScrollIndicatorInsets.bottom - indicator) > 0.5 { verticalScrollIndicatorInsets.bottom = indicator }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // The back swipe's edge zone (BackSwipeEdge): a sideways scroll view leaves it alone.
        if gestureRecognizer === panGestureRecognizer, contentSize.width > bounds.width + 0.5,
           BackSwipeEdge.claims(panGestureRecognizer, in: self) { return false }
        guard passesEdgePansToPager, gestureRecognizer === panGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let velocity = panGestureRecognizer.velocity(in: self)
        if abs(velocity.x) > abs(velocity.y) {
            if zoomScale <= minimumZoomScale + 0.01 { return false }
            let minX = -adjustedContentInset.left
            let maxX = contentSize.width + adjustedContentInset.right - bounds.width
            if velocity.x > 0, contentOffset.x <= minX + 0.5 { return false }
            if velocity.x < 0, contentOffset.x >= maxX - 0.5 { return false }
        } else if zoomScale <= minimumZoomScale + 0.01 {
            // Unzoomed: a vertical pan belongs to whatever encloses us (dismissal).
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}
