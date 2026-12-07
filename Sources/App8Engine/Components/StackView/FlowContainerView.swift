//
//  FlowContainerView.swift
//  App8Engine
//
//  The arranged-subview host of a wrapping horizontal stack (stack-view.md,
//  "Wrapping"). UIStackView cannot wrap: this view measures each visible
//  child, breaks the children into lines (`FlowLineLayout`) and positions
//  them with constraints it owns, and reports its height for its current
//  width as its intrinsic content size so Auto Layout parents size it.
//
//  Children keep their own Auto Layout size (a chip hugs its label, the
//  label's wrap machinery keeps working); the container only adds:
//  - `left` / `top` to itself (the position, computed per layout pass,
//    right-to-left aware),
//  - `width <= inner width` on the child (an item never overflows a line),
//  - `bottom` to its line's bottom for `alignment: fill`,
//  - a priority-1 `right` so a child without any width of its own still has
//    one (its measured width).
//  The intrinsic width is the one-line width with a low horizontal
//  compression resistance, so a parent can narrow it and it wraps.
//

import UIKit

@MainActor
final class FlowContainerView: UIView {

    // MARK: - Configuration

    var spacing: CGFloat = 0 { didSet { if spacing != oldValue { contentDidChange() } } }
    var lineSpacing: CGFloat = 0 { didSet { if lineSpacing != oldValue { contentDidChange() } } }
    var itemAlignment: FlowItemAlignment = .fill { didSet { if itemAlignment != oldValue { contentDidChange() } } }
    var lineAlignment: FlowLineAlignment = .leading { didSet { if lineAlignment != oldValue { contentDidChange() } } }
    /// `style.layoutMargins`: the lines sit inside them.
    var contentInsets: NSDirectionalEdgeInsets = .zero { didSet { if contentInsets != oldValue { contentDidChange() } } }

    private(set) var arrangedSubviews: [UIView] = []

    // MARK: - Per-child constraints

    private final class Managed {
        let left: NSLayoutConstraint
        let top: NSLayoutConstraint
        let right: NSLayoutConstraint
        let cap: NSLayoutConstraint
        var fill: NSLayoutConstraint?
        var hiddenObservation: NSKeyValueObservation?

        init(left: NSLayoutConstraint, top: NSLayoutConstraint, right: NSLayoutConstraint, cap: NSLayoutConstraint) {
            self.left = left
            self.top = top
            self.right = right
            self.cap = cap
        }

        var all: [NSLayoutConstraint] { [left, top, right, cap] + (fill.map { [$0] } ?? []) }
    }

    private var managed: [ObjectIdentifier: Managed] = [:]

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(UILayoutPriority(249), for: .horizontal)
        registerForTraitChanges([UITraitLayoutDirection.self]) { (view: FlowContainerView, _) in
            view.setNeedsLayout()
        }
    }

    // MARK: - Arranged subviews (the UIStackView vocabulary)

    func addArrangedSubview(_ view: UIView) {
        insertArrangedSubview(view, at: arrangedSubviews.count)
    }

    func insertArrangedSubview(_ view: UIView, at index: Int) {
        if let existing = arrangedSubviews.firstIndex(of: view) {
            arrangedSubviews.remove(at: existing)
        }
        if view.superview !== self { addSubview(view) }
        view.translatesAutoresizingMaskIntoConstraints = false
        arrangedSubviews.insert(view, at: min(max(0, index), arrangedSubviews.count))
        attach(view)
        contentDidChange()
    }

    /// Stops arranging `view` (it stays a subview, like UIStackView).
    func removeArrangedSubview(_ view: UIView) {
        guard let index = arrangedSubviews.firstIndex(of: view) else { return }
        arrangedSubviews.remove(at: index)
        detach(view)
        contentDidChange()
    }

    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        if let index = arrangedSubviews.firstIndex(of: subview) {
            arrangedSubviews.remove(at: index)
            detach(subview)
            contentDidChange()
        }
    }

    /// Puts a deferred child where its placeholder is, fading it in
    /// (`UIStackView.swapInDeferred`).
    func swapInDeferred(_ view: UIView, for placeholder: UIView) {
        guard let index = arrangedSubviews.firstIndex(of: placeholder) else { return }
        removeArrangedSubview(placeholder)
        placeholder.removeFromSuperview()
        insertArrangedSubview(view, at: index)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.2
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1)
        view.layer.add(fade, forKey: "app8.deferredFadeIn")
    }

    private func attach(_ view: UIView) {
        guard managed[ObjectIdentifier(view)] == nil else { return }
        let left = view.leftAnchor.constraint(equalTo: leftAnchor)
        let top = view.topAnchor.constraint(equalTo: topAnchor)
        let right = view.rightAnchor.constraint(equalTo: leftAnchor)
        right.priority = UILayoutPriority(1)
        let cap = view.widthAnchor.constraint(lessThanOrEqualToConstant: Self.noCap)
        let entry = Managed(left: left, top: top, right: right, cap: cap)
        entry.hiddenObservation = view.observe(\.isHidden, options: [.old, .new]) { [weak self] _, change in
            guard change.oldValue != change.newValue else { return }
            MainActor.assumeIsolated { self?.contentDidChange() }
        }
        managed[ObjectIdentifier(view)] = entry
        NSLayoutConstraint.activate([left, top, right, cap])
    }

    private func detach(_ view: UIView) {
        guard let entry = managed.removeValue(forKey: ObjectIdentifier(view)) else { return }
        entry.hiddenObservation?.invalidate()
        NSLayoutConstraint.deactivate(entry.all)
    }

    // MARK: - Invalidation

    /// A child appeared, disappeared, was added or removed, or a property
    /// changed: measure again and let every ancestor lay out again.
    func contentDidChange() {
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        var view: UIView? = superview
        while let current = view {
            current.setNeedsLayout()
            view = current.superview
        }
    }

    // MARK: - Measuring

    private static let noCap: CGFloat = 100_000

    private var isRightToLeft: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }

    /// Inner width for `width` (unbounded stays unbounded).
    private func innerWidth(for width: CGFloat) -> CGFloat {
        guard width.isFinite, width < .greatestFiniteMagnitude / 2 else { return .greatestFiniteMagnitude }
        return max(0, width - contentInsets.leading - contentInsets.trailing)
    }

    /// `width == container.width * m + c` held by this view (a child's
    /// fractional `width` or a width constraint relative to the stack).
    private func relativeWidth(of child: UIView, containerWidth: CGFloat) -> CGFloat? {
        guard containerWidth.isFinite, containerWidth < .greatestFiniteMagnitude / 2 else { return nil }
        for c in constraints where c.isActive && c.relation == .equal && c.priority.rawValue >= 999 {
            if c.firstItem === child, c.firstAttribute == .width, c.secondItem === self, c.secondAttribute == .width {
                return containerWidth * c.multiplier + c.constant
            }
        }
        return nil
    }

    /// Each arranged child's own size (nil: hidden): as wide as its content
    /// (or its own width), as tall as its content at that width.
    private func naturalSizes() -> [CGSize?] {
        arrangedSubviews.map { child -> CGSize? in
            guard !child.isHidden else { return nil }
            // Not rounded up: the child lays out at exactly this size (it
            // hugs its content), so a rounded width would widen the gaps.
            return child.systemLayoutSizeFitting(
                .zero,
                withHorizontalFittingPriority: .fittingSizeLevel,
                verticalFittingPriority: .fittingSizeLevel
            )
        }
    }

    /// `natural` fitted to `containerWidth`: widths relative to the stack
    /// resolved, widths over the inner width capped (and those children
    /// measured again for their height at the capped width).
    private func fittedSizes(_ natural: [CGSize?], containerWidth: CGFloat) -> [CGSize?] {
        let inner = innerWidth(for: containerWidth)
        return zip(arrangedSubviews, natural).map { child, size -> CGSize? in
            guard var size else { return nil }
            var width = size.width
            if let relative = relativeWidth(of: child, containerWidth: containerWidth) { width = relative }
            width = min(width, inner)
            if abs(width - size.width) > 0.5 {
                size = child.systemLayoutSizeFitting(
                    CGSize(width: width, height: 0),
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel
                )
                size.width = width
            }
            return size
        }
    }

    /// The size of each arranged child (nil: hidden) at `containerWidth`.
    func measuredSizes(containerWidth: CGFloat) -> [CGSize?] {
        fittedSizes(naturalSizes(), containerWidth: containerWidth)
    }

    private func flowLayout(width: CGFloat, sizes: [CGSize?]) -> FlowLineLayout.Result {
        let rtl = isRightToLeft
        let insets = (
            top: contentInsets.top,
            left: rtl ? contentInsets.trailing : contentInsets.leading,
            bottom: contentInsets.bottom,
            right: rtl ? contentInsets.leading : contentInsets.trailing
        )
        return FlowLineLayout.layout(
            sizes: sizes,
            width: width,
            insets: insets,
            spacing: spacing,
            lineSpacing: lineSpacing,
            itemAlignment: itemAlignment,
            lineAlignment: lineAlignment,
            rightToLeft: rtl
        )
    }

    // MARK: - Intrinsic size

    /// Width the last reported intrinsic height was computed for, and what
    /// was reported (a layout pass that finds otherwise invalidates).
    private var reportedForWidth: CGFloat = -1
    private var reportedSize: CGSize = .zero

    /// The one-line width (all visible items on one line) and the height of
    /// the lines at the current width (one line before the view has a width).
    override var intrinsicContentSize: CGSize {
        let natural = naturalSizes()
        let oneLine = flowLayout(width: .greatestFiniteMagnitude, sizes: natural)
        let width = bounds.width > 0.5 ? bounds.width : oneLine.size.width
        let height = flowLayout(width: width, sizes: fittedSizes(natural, containerWidth: width)).size.height
        let size = CGSize(width: ceil(oneLine.size.width), height: ceil(height))
        reportedForWidth = width
        reportedSize = size
        return size
    }

    /// Height of the lines at `width` (tests, measurement).
    func contentHeight(forWidth width: CGFloat) -> CGFloat {
        flowLayout(width: width, sizes: measuredSizes(containerWidth: width)).size.height
    }

    // MARK: - Layout

    override func layoutSubviews() {
        let width = bounds.width
        let natural = naturalSizes()
        let result = flowLayout(width: width, sizes: fittedSizes(natural, containerWidth: width))
        let inner = innerWidth(for: width)
        for (index, child) in arrangedSubviews.enumerated() {
            guard let entry = managed[ObjectIdentifier(child)] else { continue }
            set(entry.cap, inner > 0.5 ? inner : Self.noCap)
            guard let frame = result.frames[index] else {
                entry.fill?.isActive = false
                continue
            }
            set(entry.left, frame.minX)
            set(entry.top, frame.minY)
            set(entry.right, frame.maxX)
            if itemAlignment == .fill {
                if entry.fill == nil {
                    let fill = child.bottomAnchor.constraint(equalTo: topAnchor)
                    fill.priority = UILayoutPriority(999)
                    entry.fill = fill
                }
                set(entry.fill!, frame.maxY)
                entry.fill?.isActive = true
            } else {
                entry.fill?.isActive = false
            }
        }
        // Height for this width (or the one-line width) differs from what
        // the parents were told: tell them again.
        let oneLineWidth = flowLayout(width: .greatestFiniteMagnitude, sizes: natural).size.width
        if abs(reportedForWidth - width) > 0.5 && width > 0.5
            || abs(reportedSize.height - ceil(result.size.height)) > 0.5
            || abs(reportedSize.width - ceil(oneLineWidth)) > 0.5 {
            reportedForWidth = width
            reportedSize = CGSize(width: ceil(oneLineWidth), height: ceil(result.size.height))
            contentDidChange()
        }
        super.layoutSubviews()
    }

    private func set(_ constraint: NSLayoutConstraint, _ value: CGFloat) {
        if abs(constraint.constant - value) > 0.01 { constraint.constant = value }
    }
}
