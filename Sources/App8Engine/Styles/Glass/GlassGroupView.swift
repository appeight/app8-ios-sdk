import UIKit

/// `visualEffect` `{ "glassGroup": true, "spacing": n }` (styles.md, Glass
/// that merges). Since 0.7.27.
///
/// Draws no glass of its own. On iOS 26 it is a `UIGlassContainerEffect`
/// view at the bottom of the owning view: the glass views of the owner's
/// descendants move into its `contentView`, placed over their owners on every
/// layout pass, so the system draws them together and flows them into one
/// shape when they are nearer than `spacing`. Below iOS 26 it is an empty view
/// and each glass stays with its owner.
final class GlassGroupView: UIVisualEffectView {

    /// Group views by the view that owns them (the component's view).
    private static let groups = NSMapTable<UIView, GlassGroupView>.weakToWeakObjects()

    private struct Member {
        weak var glass: UIVisualEffectView?
        weak var owner: UIView?
        /// The member's own effect, held back until the container can draw it.
        var effect: UIVisualEffect?
        var live = false
    }
    private var members: [Member] = []

    private let spacing: CGFloat

    /// The container effect is set once the group is in a window with a
    /// size, and each member's glass only after that: glass set earlier, or
    /// into a container without a size, is drawn clear (only its rim).
    init(spacing: CGFloat) {
        self.spacing = spacing
        super.init(effect: nil)
        isUserInteractionEnabled = false
    }

    private var armed = false

    private func armIfReady() -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        if !armed, window != nil, bounds.width > 0, bounds.height > 0 {
            let effect = UIGlassContainerEffect()
            effect.spacing = spacing
            self.effect = effect
            armed = true
        }
        return armed
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The component view the group belongs to: the material's owner.
    private var groupOwner: UIView? { superview?.superview }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        registerOwner()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        registerOwner()
        updateDisplayLink()
    }

    /// While members are on screen the group follows their owners every
    /// frame: they move with their parents' layout and animations, which
    /// lay out neither the owner nor the group.
    private var displayLink: CADisplayLink?

    private func updateDisplayLink() {
        let needed = window != nil && !members.isEmpty
        if needed, displayLink == nil {
            let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else if !needed {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    @MainActor private final class DisplayLinkProxy: NSObject {
        weak var group: GlassGroupView?
        init(_ group: GlassGroupView) { self.group = group }
        @objc func tick() { group?.place() }
    }

    private func registerOwner() {
        guard let owner = groupOwner else { return }
        Self.groups.setObject(self, forKey: owner)
        // Glass laid out before the group existed joins on its next pass.
        owner.setNeedsLayout()
        for view in owner.subviews { view.setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    /// The group that `glass`, owned by the material view `owner`, belongs
    /// to: the nearest ancestor with one (not the group's own material).
    static func group(for owner: UIView) -> GlassGroupView? {
        guard #available(iOS 26.0, *) else { return nil }
        var view = owner.superview?.superview
        while let current = view {
            if let group = groups.object(forKey: current), group.superview !== owner { return group }
            view = current.superview
        }
        return nil
    }

    /// Moves `glass` into the group (once) and places it over `owner`.
    func adopt(_ glass: UIVisualEffectView, owner: UIView) {
        members.removeAll { $0.glass == nil || $0.owner == nil }
        if !members.contains(where: { $0.glass === glass }) {
            members.append(Member(glass: glass, owner: owner, effect: glass.effect))
            objc_setAssociatedObject(glass, &Self.heldKey, glass.effect, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            glass.effect = nil
            glass.autoresizingMask = []
            contentView.addSubview(glass)
            updateDisplayLink()
        }
        place()
    }

    private static var heldKey: UInt8 = 0

    /// The effect a group holds back for `glass` until it can draw it (nil when none).
    static func heldEffect(of glass: UIVisualEffectView) -> UIVisualEffect? {
        objc_getAssociatedObject(glass, &heldKey) as? UIVisualEffect
    }

    /// Sets a glass view's effect; while a group holds it back, the held one
    /// changes, so a tint set then is drawn once the group shows the glass.
    static func setEffect(_ effect: UIVisualEffect?, on glass: UIVisualEffectView) {
        if heldEffect(of: glass) != nil {
            objc_setAssociatedObject(glass, &heldKey, effect, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        } else {
            glass.effect = effect
        }
    }

    /// Glass going back to its owner gets the effect a group held back.
    static func restoreHeldEffect(of glass: UIVisualEffectView) {
        guard let effect = objc_getAssociatedObject(glass, &heldKey) as? UIVisualEffect else { return }
        glass.effect = effect
        objc_setAssociatedObject(glass, &heldKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Places every member over its owner.
    func place() {
        members.removeAll { $0.glass == nil || $0.owner == nil || $0.glass?.superview !== contentView }
        for index in members.indices {
            guard let glass = members[index].glass, let owner = members[index].owner else { continue }
            place(glass, over: owner)
            if !members[index].live, !glass.isHidden, glass.bounds.width > 0, glass.bounds.height > 0, armIfReady() {
                // The effect as it is now: a tint set after the glass joined is in the held one.
                glass.effect = Self.heldEffect(of: glass) ?? members[index].effect
                objc_setAssociatedObject(glass, &Self.heldKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                members[index].live = true
            }
        }
    }

    private func place(_ glass: UIVisualEffectView, over owner: UIView) {
        guard let groupOwner else { return }
        // Hidden or faded by any view between the glass's owner and the group.
        var alpha: CGFloat = 1
        var hidden = owner.window == nil
        var view: UIView? = owner
        while let current = view, current !== groupOwner {
            if current.isHidden { hidden = true }
            alpha *= current.alpha
            view = current.superview
        }
        if view == nil { hidden = true }
        // Where the owner is drawn now: mid-animation, from what is on screen.
        var animating = false
        var layer: CALayer? = owner.layer
        while let current = layer, current !== groupOwner.layer {
            if current.animationKeys()?.isEmpty == false { animating = true; break }
            layer = current.superlayer
        }
        let rect: CGRect
        if animating, let shown = owner.layer.presentation(), let into = contentView.layer.presentation() {
            rect = shown.convert(shown.bounds, to: into)
        } else {
            rect = owner.convert(owner.bounds, to: contentView)
        }
        guard glass.frame != rect || glass.isHidden != hidden || abs(glass.alpha - alpha) > 0.001 else { return }
        UIView.performWithoutAnimation {
            glass.frame = rect
            glass.isHidden = hidden
            glass.alpha = alpha
        }
    }
}
